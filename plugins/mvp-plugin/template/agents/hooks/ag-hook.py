#!/usr/bin/env python3
"""Antigravity lifecycle-hook adapter over the shared `.claude/hooks/*.sh` hooks.

Antigravity runs each command in `.agents/hooks.json` from `.agents/` through
`sh -c`, with a camelCase JSON payload on stdin. This adapter translates that
payload into the Claude Code shape the shared hook expects, runs the hook, and
translates its result back:

- SessionStart (`bd-prime`, `bead-mirror-session`): any text becomes
  `{"injectSteps": [{"systemMessage": {"systemMessage": text}}]}`; none is `{}`.
- PreToolUse (`block-dangerous-commands`, `block-generated-edits`,
  `autopilot-branch-guard`): hook exit 2 becomes
  `{"decision": "deny", "reason": ...}`; anything else is
  `{"decision": "allow"}`.

Verified on Antigravity (2026-12-12): a PreToolUse response without
`decision` (`{}`) is a hard deny ("tool call denied by pre-tool hook: "), so
every non-blocked PreToolUse path emits `{"decision": "allow"}`. The docs
disagree on what `"allow"` means: Google's public Antigravity docs distinguish
`"allow"` (continue to the next hook or the default policy) from
`"auto_approve"`, while the bundled `agy-customizations/docs/hooks.md` says
`"allow"` allows execution automatically. Verify under an explicit Ask policy,
and revisit if Antigravity adds an explicit abstain/pass decision value.

Every path prints one JSON object and exits 0. The adapter fails open: a
payload or hook it cannot read passes (`{"decision": "allow"}` for PreToolUse,
`{}` for SessionStart and unknown subcommands). So does an oversized payload
(over `MAX_STDIN_BYTES` bytes) or a hook that times out. Hook output past
`MAX_OUTPUT_BYTES` per stream is drained and discarded: an exit 2 still
denies (its reason truncated), and a hook killed at the deadline after
overflowing denies, since its verdict is lost; SessionStart drops truncated
or timed-out output.
"""

from __future__ import annotations

import json
import os
import selectors
import signal
import subprocess
import sys
import time
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
HOOKS_DIR = REPO_ROOT / ".claude" / "hooks"
TIMEOUT_SECONDS = 8
MAX_STDIN_BYTES = 16 * 1024 * 1024
MAX_OUTPUT_BYTES = 1024 * 1024
CHUNK = 65536
# Git's repository selectors and discovery controls would point a hook at
# another checkout than the one holding the edited file, or at none.
GIT_ENV_STRIP = (
    "GIT_DIR",
    "GIT_WORK_TREE",
    "GIT_COMMON_DIR",
    "GIT_INDEX_FILE",
    "GIT_OBJECT_DIRECTORY",
    "GIT_ALTERNATE_OBJECT_DIRECTORIES",
    "GIT_CEILING_DIRECTORIES",
    "GIT_DISCOVERY_ACROSS_FILESYSTEM",
    "GIT_NAMESPACE",
    "GIT_SUPER_PREFIX",
)
COMMAND_KEYS = ("CommandLine", "command", "cmd")
PATH_KEYS = ("Path", "TargetFile", "file_path", "path")
ALLOW: dict[str, Any] = {"decision": "allow"}


def emit(obj: dict[str, Any]) -> None:
    sys.stdout.write(json.dumps(obj) + "\n")


def inject(text: str) -> dict[str, Any]:
    if not text:
        return {}
    return {"injectSteps": [{"systemMessage": {"systemMessage": text}}]}


def read_payload() -> dict[str, Any] | None:
    try:
        buf = getattr(sys.stdin, "buffer", None)
        if buf is not None:
            raw = buf.read(MAX_STDIN_BYTES + 1)
        else:
            raw = sys.stdin.read(MAX_STDIN_BYTES + 1).encode("utf-8")
        if len(raw) > MAX_STDIN_BYTES:
            return None
        data = json.loads(raw.decode("utf-8"))
    except (ValueError, OSError):
        return None
    return data if isinstance(data, dict) else None


def tool_call(payload: dict[str, Any]) -> tuple[str, dict[str, Any]]:
    call = payload.get("toolCall")
    if not isinstance(call, dict):
        return "", {}
    name = call.get("name")
    args = call.get("args")
    return (
        name if isinstance(name, str) else "",
        args if isinstance(args, dict) else {},
    )


def first_string(args: dict[str, Any], keys: tuple[str, ...]) -> str:
    for key in keys:
        value = args.get(key)
        if isinstance(value, str) and value:
            return value
    return ""


def _raw_cwd(payload: dict[str, Any] | None) -> str:
    """The session's working directory, absolute but with `..` not yet collapsed.

    Collapsing `..` before resolving symlinks would drop a symlink's target
    (`link/..` is the target's parent, not the link's), so callers resolve
    this with `os.path.realpath` before, or instead of, `os.path.normpath`.
    """
    raw = (payload or {}).get("cwd")
    if not isinstance(raw, str) or not raw:
        return str(REPO_ROOT)
    return raw if os.path.isabs(raw) else os.path.join(str(REPO_ROOT), raw)


@dataclass(frozen=True)
class HookResult:
    """A finished hook run. `returncode` is None when the hook was killed."""

    returncode: int | None
    stdout: str
    stderr: str
    truncated: bool
    timed_out: bool


def _kill_group(proc: subprocess.Popen[bytes]) -> None:
    """Kill the hook and every process it started (it leads its own session)."""
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except OSError:
        pass


def run_hook(name: str, stdin: str = "", cwd: str | None = None) -> HookResult | None:
    """Run a shared hook within TIMEOUT_SECONDS; None when it cannot start.

    One thread owns all three pipes through a selector, non-blocking, so no
    close can wait on a reader. Each output stream keeps MAX_OUTPUT_BYTES and
    drains the rest to EOF, so an overflowing hook still exits with its own
    verdict. At the deadline the remaining pipes are closed (a process that
    left the hook's group may still hold them) and a running hook is killed.
    """
    env = {k: v for k, v in os.environ.items() if k not in GIT_ENV_STRIP}
    env["CLAUDE_PROJECT_DIR"] = str(REPO_ROOT)
    args = ["bash", str(HOOKS_DIR / f"{name}.sh")]
    deadline = time.monotonic() + TIMEOUT_SECONDS
    try:
        proc = subprocess.Popen(
            args,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            cwd=cwd if cwd and Path(cwd).is_dir() else str(REPO_ROOT),
            env=env,
            start_new_session=True,
        )
    except OSError:
        return None
    data = stdin.encode()
    pos = 0
    bufs = {"stdout": bytearray(), "stderr": bytearray()}
    truncated = timed_out = False
    streams = {"stdin": proc.stdin, "stdout": proc.stdout, "stderr": proc.stderr}
    selector = selectors.DefaultSelector()

    def close(key: str) -> None:
        stream = streams.pop(key, None)
        if stream is None:
            return
        try:
            selector.unregister(stream)
        except (KeyError, ValueError):
            pass
        try:
            stream.close()
        except OSError:
            pass

    try:
        for key, stream in list(streams.items()):
            if stream is None:
                streams.pop(key)
                continue
            if key == "stdin" and not data:
                close(key)
                continue
            os.set_blocking(stream.fileno(), False)
            event = selectors.EVENT_WRITE if key == "stdin" else selectors.EVENT_READ
            selector.register(stream, event, key)
        while selector.get_map():
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                timed_out = True
                break
            events = selector.select(timeout=remaining)
            if not events:
                timed_out = True
                break
            for ready, _ in events:
                key = ready.data
                if key == "stdin":
                    try:
                        pos += os.write(ready.fd, data[pos : pos + CHUNK])
                    except BlockingIOError:
                        continue
                    except OSError:  # includes BrokenPipeError: the hook exited
                        close(key)
                        continue
                    if pos >= len(data):
                        close(key)
                    continue
                try:
                    chunk = os.read(ready.fd, CHUNK)
                except BlockingIOError:
                    continue
                except OSError:
                    close(key)
                    continue
                if not chunk:
                    close(key)
                    continue
                buf = bufs[key]
                room = MAX_OUTPUT_BYTES - len(buf)
                if len(chunk) > room:
                    truncated = True
                if room > 0:
                    buf += chunk[:room]
    finally:
        for key in list(streams):
            close(key)
        selector.close()
    returncode: int | None = None
    if not timed_out:
        try:
            returncode = proc.wait(timeout=max(0.0, deadline - time.monotonic()))
        except subprocess.TimeoutExpired:
            timed_out = True
    if timed_out:
        returncode = proc.poll()
        _kill_group(proc)
        if returncode is None:
            try:
                proc.wait(timeout=0.2)
            except subprocess.TimeoutExpired:
                pass
    text = {k: bytes(v).decode("utf-8", "replace") for k, v in bufs.items()}
    return HookResult(returncode, text["stdout"], text["stderr"], truncated, timed_out)


def decide(
    name: str, hook_input: dict[str, Any], cwd: str | None = None
) -> dict[str, Any]:
    res = run_hook(name, json.dumps(hook_input, separators=(",", ":")), cwd)
    if res is None:
        return dict(ALLOW)
    if res.returncode == 2:
        reason = res.stderr.strip() or res.stdout.strip() or f"Blocked by {name}."
        if res.truncated:
            reason += " [truncated]"
        return {"decision": "deny", "reason": reason}
    if res.returncode is None and res.truncated:
        reason = f"Blocked by {name}: hook output exceeded limit before exiting."
        return {"decision": "deny", "reason": reason}
    return dict(ALLOW)


def _startup_text(res: HookResult | None) -> str | None:
    """A SessionStart hook's stdout, or None when it is missing, hung or truncated."""
    if res is None or res.timed_out or res.truncated:
        return None
    return res.stdout.strip()


def bd_prime(payload: dict[str, Any] | None) -> dict[str, Any]:
    # Always this repository's Beads: a multi-workspace session's cwd may be
    # another repository, whose PRIME.md must not reach this one's agent.
    out = _startup_text(run_hook("bd-prime", cwd=str(REPO_ROOT)))
    if out is None:
        return {}
    try:
        data = json.loads(out)
    except ValueError:
        data = None
    if isinstance(data, dict) and "hookSpecificOutput" in data:
        spec = data.get("hookSpecificOutput")
        text = spec.get("additionalContext") if isinstance(spec, dict) else None
        return inject(text) if isinstance(text, str) and text.strip() else {}
    return inject(out)


def bead_mirror_session(payload: dict[str, Any] | None) -> dict[str, Any]:
    out = _startup_text(run_hook("bead-mirror-session"))
    return inject(out) if out else {}


def block_dangerous_commands(payload: dict[str, Any] | None) -> dict[str, Any]:
    if payload is None:
        return dict(ALLOW)
    command = first_string(tool_call(payload)[1], COMMAND_KEYS)
    if not command:
        return dict(ALLOW)
    return decide("block-dangerous-commands", {"tool_input": {"command": command}})


def block_generated_edits(payload: dict[str, Any] | None) -> dict[str, Any]:
    if payload is None:
        return dict(ALLOW)
    path = first_string(tool_call(payload)[1], PATH_KEYS)
    if not path:
        return dict(ALLOW)
    # The shared hook matches the path's text, so give it the target as an
    # absolute normalized path, and also the symlink-resolved target. Resolve
    # the raw join: collapsing `..` first would skip a symlink before it.
    raw = path if os.path.isabs(path) else os.path.join(_raw_cwd(payload), path)
    lexical = os.path.normpath(raw)
    resolved = os.path.realpath(raw)
    result = decide("block-generated-edits", {"tool_input": {"file_path": lexical}})
    if result["decision"] == "deny" or resolved == lexical:
        return result
    return decide("block-generated-edits", {"tool_input": {"file_path": resolved}})


def autopilot_branch_guard(payload: dict[str, Any] | None) -> dict[str, Any]:
    if payload is None:
        return dict(ALLOW)
    tool_name, args = tool_call(payload)
    path = first_string(args, PATH_KEYS)
    if not path:
        return dict(ALLOW)
    # Antigravity runs hooks from `.agents/`; a relative path must resolve
    # against the session's working directory, else the repository root,
    # with symlinks resolved before `..` as the kernel would.
    cwd = os.path.realpath(_raw_cwd(payload))
    hook_input = {"tool_name": tool_name, "tool_input": {"file_path": path}, "cwd": cwd}
    return decide("autopilot-branch-guard", hook_input, cwd)


Handler = Callable[[dict[str, Any] | None], dict[str, Any]]

SESSION_START_HANDLERS: dict[str, Handler] = {
    "bd-prime": bd_prime,
    "bead-mirror-session": bead_mirror_session,
}
PRE_TOOL_HANDLERS: dict[str, Handler] = {
    "block-dangerous-commands": block_dangerous_commands,
    "block-generated-edits": block_generated_edits,
    "autopilot-branch-guard": autopilot_branch_guard,
}


def main(argv: list[str]) -> int:
    sub = argv[1] if len(argv) > 1 else ""
    handler: Handler | None = None
    fallback: dict[str, Any] = {}
    if sub in PRE_TOOL_HANDLERS:
        handler, fallback = PRE_TOOL_HANDLERS[sub], dict(ALLOW)
    elif sub in SESSION_START_HANDLERS:
        handler = SESSION_START_HANDLERS[sub]
    result = fallback
    if handler is not None:
        try:
            result = handler(read_payload())
        except Exception:  # noqa: BLE001 - a hook must fail open, never trace back
            result = fallback
    emit(result)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
