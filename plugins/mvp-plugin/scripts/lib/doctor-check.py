#!/usr/bin/env python3
"""The model-B checks of doctor.sh: read-only, nothing written anywhere.

    doctor-check.py <target-repo> <plugin-dir> <layout>

<layout> is the Claude view of skill-layout.txt (dir or per-skill). Prints one
record per line, `<P|W|F|I><TAB><message>` (pass, warn, fail, info); doctor.sh
prints and counts them. A check that cannot run says so (a W naming why), never
a silent pass. Paths are repo-relative; no link is followed out of the repo.

Checks, in order:
- the stamp (.harness-manifest.txt): every stamped file is hashed and counted
  matching, listed edited (W) or missing (F); a file reached through a link is
  not hashed (F). A tombstoned unit (.harness-retired.txt) is reported retired,
  never missing. .claude/settings.json is merged, not copied: its entries are
  the wiring record's. A `<file>.template-new` beside a stamped file is listed.
- repo-owned (.repo-context/harness-settings.txt, the installer's reader
  hp_read_repo_owned): an invalid line, or a repo-owned path that is, holds or
  lies under a stamped unit, fails; so does an unstamped .agents/skills entry
  that differs from a stamped skill only in case.
- the Claude view against <layout>: a missing, dangling, wrong or real-copy
  view fails.
- routes.md `Replaces` lines: a new unit that is not installed fails; an old
  unit no longer in the stamp is a stale mapping (W); an old unit whose stamp
  digest (fork's unit_digest) differs from the line's baseline has drifted (W).
- .harness-wiring.txt: each recorded link, created file, gitignore block,
  settings hook and key is still present (a link that is gone or changed
  fails; the rest warn, since a repo may remove them on purpose).
- the bead mirror: a committed .github/workflows/bead-reference-check.yml is
  compared with `bead-mirror.py print-check` of this plugin's copy (a drifted
  workflow fails); the mirror's local state beside the switch
  (<git common dir>/bead-mirror/: switch.json, background.json, digest.json,
  state.json), read as files with no git write, network or gh call, reports a
  failing, stale or held mirror.

The stamp, tombstone, repo-owned, Replaces and workshop rules are fork-unit.py's
(and through it common.sh's and repo-owned.sh's); the settings fingerprints are
merge-settings.py's.
"""
from __future__ import annotations

import calendar
import hashlib
import importlib.util
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True  # never leave __pycache__ in the plugin
HERE = Path(__file__).resolve().parent


def _load(name: str, file: str):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


fu = _load("fork_unit", "fork-unit.py")
ms = _load("merge_settings", "merge-settings.py")

ROUTER = fu.ROUTER
BASELINE = re.compile(r"\(baseline ([0-9a-f]{64})\)")
WORKFLOW = ".github/workflows/bead-reference-check.yml"
STALE_AFTER = 24 * 3600  # a mirror with no background run or digest for a day is stale
DIR_LINK = "../.agents/skills"


def out(kind: str, msg: str) -> None:
    print(f"{kind}\t{msg}")


def sha(p: Path) -> str:
    return hashlib.sha256(p.read_bytes()).hexdigest()


def linked_part(t: Path, drel: str) -> str | None:
    """The first component of <drel> below <t> that is a link (the leaf too)."""
    p = t
    for part in drel.split("/"):
        p = p / part
        if p.is_symlink():
            return str(p.relative_to(t))
    return None


def unsafe(rel: str) -> bool:
    return not rel or rel.startswith("/") or any(x in ("", ".", "..") for x in rel.split("/"))


def under(sub: str, prefixes: list[str]) -> str | None:
    for t in prefixes:
        if sub == t or sub.startswith(t + "/"):
            return t
    return None


# --- stamp -------------------------------------------------------------------
def check_stamp(T: Path, stamp: dict[str, str], tombs: list[str], owned: list[str]) -> None:
    match = 0
    retired: set[str] = set()
    for rel, digest in sorted(stamp.items()):
        drel = dotted(rel)
        if unsafe(rel):
            out("F", f"stamp entry {rel!r} is not a repository-relative path; not checked")
            continue
        if rel == "claude/settings.json":
            continue  # merged, never copied: its entries are the wiring record's
        if rel.startswith("agents/skills/"):
            sub = rel[len("agents/skills/"):]
            t = under(sub, tombs)
            if t is not None:
                retired.add(t)
                continue
            if under(sub, owned) is not None:
                continue  # a repo-owned collision, reported by check_owned
        link = linked_part(T, drel)
        p = T / drel
        if link is not None:
            out("F", f"{drel}: reached through the link {link}; not hashed (doctor never follows a link out of the repo)")
            continue
        if not p.exists():
            out("F", f"missing: {drel} (stamped; run update to restore it, or tombstone its unit in .harness-retired.txt)")
            continue
        if not p.is_file():
            out("F", f"{drel}: stamped as a file, found {'a directory' if p.is_dir() else 'something else'}")
            continue
        if sha(p) == digest:
            match += 1
        else:
            out("W", f"edited: {drel} (differs from the stamp; update keeps it and offers {drel}.template-new on an upstream change)")
        if os.path.lexists(str(p) + ".template-new"):
            out("W", f"unresolved update conflict: {drel}.template-new (reconcile, then delete it)")
    out("P", f"{match} stamped file(s) match the stamp")
    for t in sorted(retired):
        out("I", f"retired: {t} (tombstoned in .harness-retired.txt; update never lays it again)")


def dotted(rel: str) -> str:
    head = rel.split("/", 1)[0]
    return "." + rel if head in ("agents", "claude", "codex", "beads") else rel


# --- repo-owned --------------------------------------------------------------
def stamped_units(stamp: dict[str, str]) -> set[str]:
    """Every path (relative to .agents/skills) of a stamped file and its parents."""
    units: set[str] = set()
    for rel in stamp:
        if rel.startswith("agents/skills/"):
            parts = rel[len("agents/skills/"):].split("/")
            for i in range(1, len(parts) + 1):
                units.add("/".join(parts[:i]))
    return units


def check_owned(T: Path, AS: Path, stamp: dict[str, str], owned: list[str], tombs: list[str]) -> None:
    units = stamped_units(stamp)
    low = {u.lower(): u for u in units}
    clash = 0
    for o in owned:
        ol = o.lower()
        hit = low.get(ol)
        if hit is None:
            hit = next((u for u in sorted(units) if u.lower().startswith(ol + "/")), None)
        if hit is not None and under(hit, tombs) is None:
            out("F", f"collision: repo-owned {o} (.repo-context/harness-settings.txt) is the stamped unit .agents/skills/{hit}; "
                     "update would overwrite it: rename the repo unit (fork) or drop the repo-owned line")
            clash += 1
    skills = {p.split("/")[2] for p in stamp if p.startswith("agents/skills/") and p.count("/") >= 3}
    skills_low = {s.lower(): s for s in skills}
    if AS.is_dir() and not AS.is_symlink():
        for e in sorted(AS.iterdir()):
            s = skills_low.get(e.name.lower())
            if e.name not in skills and s is not None and under(s, tombs) is None:
                out("F", f"collision: .agents/skills/{e.name} differs from the stamped skill {s} only in case; rename one")
                clash += 1
    if not clash:
        out("P", f"no repo-owned unit collides with a stamped one ({len(owned)} repo-owned)")


# --- Claude view -------------------------------------------------------------
def check_view(T: Path, AS: Path, layout: str) -> None:
    CS = T / ".claude" / "skills"
    if AS.is_symlink() or (T / ".agents").is_symlink():
        out("F", ".agents/skills is a link; it must be the repo's real skill tree")
        return
    if layout == "dir":
        if not CS.is_symlink():
            what = "a real directory (a second copy)" if CS.is_dir() else "absent"
            out("F", f"Claude view: .claude/skills is {what}; skill-layout.txt says dir (.claude/skills -> {DIR_LINK}): run update")
        elif os.readlink(CS) != DIR_LINK:
            out("F", f"Claude view: .claude/skills -> {os.readlink(CS)}, not {DIR_LINK} (skill-layout.txt: dir)")
        elif not CS.exists():
            out("F", f"dangling link: .claude/skills -> {DIR_LINK} (.agents/skills is missing)")
        else:
            out("P", f"Claude view: .claude/skills -> {DIR_LINK} (dir)")
        return
    if CS.is_symlink():
        out("F", f"Claude view: .claude/skills is a link to {os.readlink(CS)}; skill-layout.txt says per-skill (one link per skill): run update")
        return
    if not CS.is_dir():
        out("F", "Claude view: .claude/skills is absent; skill-layout.txt says per-skill: run update")
        return
    bad = 0
    for e in sorted(CS.iterdir()):
        want = f"../../.agents/skills/{e.name}"
        if not e.is_symlink():
            out("F", f"Claude view: .claude/skills/{e.name} is a real entry (a second copy); move it into .agents/skills")
            bad += 1
        elif os.readlink(e) != want:
            out("F", f"Claude view: .claude/skills/{e.name} -> {os.readlink(e)}, not {want}")
            bad += 1
        elif not e.exists():
            out("F", f"dangling link: .claude/skills/{e.name} -> {want}")
            bad += 1
    n = 0
    if AS.is_dir():
        for d in sorted(AS.iterdir()):
            if d.is_dir() and not d.is_symlink() and (d / "SKILL.md").is_file():
                n += 1
                if not os.path.lexists(CS / d.name):
                    out("F", f"Claude view: .claude/skills/{d.name} missing (skill-layout.txt: per-skill): run update")
                    bad += 1
    if not bad:
        out("P", f"Claude view: {n} per-skill link(s) under .claude/skills")


# --- routes.md ---------------------------------------------------------------
def operand_path(op: str) -> str:
    """The installed entry point (relative to .agents/skills) a `Replaces`
    operand names, read as fork-unit's operand_id reads it, case kept."""
    o = op.strip().rstrip("/")
    for pre in (".agents/skills/", ".claude/skills/"):
        if o.startswith(pre):
            o = o[len(pre):]
    if o.startswith(ROUTER + "/"):
        o = o[len(ROUTER) + 1:]
    if "/" not in o and o.startswith("principle-"):
        return f"{ROUTER}/principles/{o[len('principle-'):]}.md"
    parts = o.split("/")
    if parts[0] in fu.KINDS and len(parts) >= 2:
        name = parts[1].removesuffix(".md")
        return f"{ROUTER}/{parts[0]}/{name}.md"
    return f"{parts[0]}/SKILL.md"


def check_routes(T: Path, AS: Path, stamp: dict[str, str]) -> None:
    routes = AS / ROUTER / "routes.md"
    if not routes.is_file():
        out("I", "routes.md absent: no Replaces mapping to check")
        return
    if linked_part(T, f".agents/skills/{ROUTER}/routes.md"):
        out("F", "routes.md is reached through a link; not read")
        return
    n = 0
    for i, line in enumerate(routes.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
        m = fu.REPLACES.match(line)
        if not m:
            continue
        n += 1
        old, new = m.group(1), m.group(2)
        where = f".agents/skills/{ROUTER}/routes.md:{i}"
        newp = operand_path(new)
        if not (AS / newp).is_file() or linked_part(T, f".agents/skills/{newp}"):
            out("F", f"{where}: Replaces `{old}` with `{new}`, but {new} is not installed (.agents/skills/{newp})")
        kind, name = fu.operand_id(old)  # name lower-cased
        exact, prefix = fu.unit_stamp_paths(kind, name)
        hits = [p for p in stamp if p.lower() == exact or p.lower().startswith(prefix)]
        if not hits:
            out("W", f"stale mapping {where}: `{old}` is no longer in the stamp (the release dropped it); the line can go")
            continue
        b = BASELINE.search(line[m.end():])
        if b is None:
            out("W", f"{where}: no `(baseline <sha256>)`; drift of `{old}` cannot be checked")
            continue
        # The stamp's own spelling of the name, so the digest is fork's exactly.
        depth = 2 if kind == "skill" else 4
        real = hits[0].split("/")[depth].removesuffix(".md")
        now = fu.unit_digest(stamp, kind, real)
        if now != b.group(1):
            out("W", f"drift {where}: `{old}` changed upstream since the fork (baseline {b.group(1)[:12]}, stamp now {now[:12]}); "
                     f"review `{new}` against the new `{old}`, then update the baseline")
    if n:
        out("I", f"routes.md: {n} Replaces line(s) checked")


# --- wiring ------------------------------------------------------------------
def load_json(p: Path):
    try:
        return ms.load(str(p))
    except (OSError, ValueError) as exc:
        return exc


def check_wiring(T: Path) -> None:
    W = T / ".harness-wiring.txt"
    if not W.is_file():
        out("W", "no .harness-wiring.txt: what the installer wired outside the stamp cannot be checked (run update)")
        return
    rows = [r.split("\t") for r in fu.read_lines(W)]
    docs: dict[str, object] = {}
    bad = good = 0
    for r in rows:
        if len(r) < 3:
            continue
        kind, path, val = r[0], r[1], r[2]
        if kind in ("settings-hook", "settings-key"):
            label, _, rest = path.partition(" ")
            if label not in (".claude/settings.json", ".codex/hooks.json"):
                out("F", f"wiring row {kind} names an unknown settings file: {label!r}")
                bad += 1
                continue
            if label not in docs:
                p = T / label
                docs[label] = (FileNotFoundError(label) if not p.is_file()
                               else ValueError(f"{label} is reached through a link") if linked_part(T, label)
                               else load_json(p))
            doc = docs[label]
            if isinstance(doc, Exception):
                out("W", f"wiring: {label} cannot be read ({doc}); its {kind} rows are not checked")
                bad += 1
                continue
            state = settings_state(doc, kind, rest, val)
            if state == "ok":
                good += 1
            else:
                out("W", f"wiring: {kind} {rest} in {label} {state}")
                bad += 1
            continue
        if kind == "gitignore-block":
            gi = T / ".gitignore"
            lines = gi.read_text(encoding="utf-8", errors="replace").split("\n") if gi.is_file() and not gi.is_symlink() else []
            marker = "# --- mvp-plugin (added by /mvp-plugin:adopt) ---"
            if marker not in lines:
                out("W", "wiring: the .gitignore harness block is gone")
                bad += 1
                continue
            i = lines.index(marker)
            j = i
            while j < len(lines) and lines[j] != "":
                j += 1
            fp = hashlib.sha256(json.dumps(lines[i:j], sort_keys=True, separators=(",", ":")).encode()).hexdigest()
            if fp == val:
                good += 1
            else:
                out("W", "wiring: the .gitignore harness block was edited since the installer added it")
                bad += 1
            continue
        if unsafe(path):
            out("F", f"wiring row {kind} {path!r} is not a repository-relative path")
            bad += 1
            continue
        p = T / path
        if kind == "link":
            above = linked_part(T, path.rsplit("/", 1)[0]) if "/" in path else None
            if above is not None:
                out("F", f"wiring: link {path} sits below the link {above}; not checked")
                bad += 1
            elif not p.is_symlink():
                out("F", f"wiring: link {path} -> {val} is gone{' (a real entry is there)' if p.exists() else ''}: run update")
                bad += 1
            elif os.readlink(p) != val:
                out("F", f"wiring: link {path} -> {os.readlink(p)}, recorded -> {val}")
                bad += 1
            else:
                good += 1
        elif kind == "created":
            link = linked_part(T, path)
            if link is not None:
                out("F", f"wiring: {path} is reached through the link {link}; not hashed")
                bad += 1
            elif not p.is_file():
                out("W", f"wiring: {path} (written by the installer) is gone")
                bad += 1
            elif sha(p) != val:
                out("W", f"wiring: {path} changed since the installer wrote it")
                bad += 1
            else:
                good += 1
    out("P" if not bad else "I", f"wiring record: {good} entr{'y' if good == 1 else 'ies'} present as recorded"
        + (f", {bad} not (above)" if bad else ""))


def settings_state(doc, kind: str, rest: str, want: str) -> str:
    if not isinstance(doc, dict):
        return "cannot be checked (the file is not a JSON object)"
    if kind == "settings-hook":
        event, _, cmd = rest.partition(" ")
        hooks = doc.get("hooks")
        groups = hooks.get(event) if isinstance(hooks, dict) else None
        found = False
        for g in groups if isinstance(groups, list) else []:
            if not isinstance(g, dict) or not isinstance(g.get("hooks"), list):
                continue
            for h in g["hooks"]:
                if ms.hook_ident(h) == cmd:
                    found = True
                    if ms.fp({**g, "hooks": [h]}) == want:
                        return "ok"
        return "was edited since the installer added it" if found else "is gone (removed by the repo? update keeps it removed)"
    parts = rest.split(".", 1)
    parent = doc if len(parts) == 1 else doc.get(parts[0])
    if not isinstance(parent, dict) or parts[-1] not in parent:
        return "is gone"
    return "ok" if ms.fp(parent[parts[-1]]) == want else "was edited since the installer added it"


# --- bead mirror -------------------------------------------------------------
def check_mirror(T: Path, plugin: Path) -> None:
    wf = T / WORKFLOW
    cmd = plugin / "template" / "claude" / "hooks" / "bead-mirror.py"
    if not os.path.lexists(wf):
        out("I", f"bead mirror: no {WORKFLOW} (the project has not opted in to the pull-request check)")
    elif linked_part(T, WORKFLOW):
        out("F", f"{WORKFLOW} is reached through a link; not compared")
    elif not cmd.is_file():
        out("W", f"bead mirror: cannot compare {WORKFLOW}: this plugin has no {cmd.relative_to(plugin)}")
    else:
        r = subprocess.run([sys.executable, "-I", "-B", str(cmd), "print-check"], capture_output=True,
                           cwd="/", stdin=subprocess.DEVNULL, timeout=60)
        if r.returncode != 0 or not r.stdout:
            out("W", f"bead mirror: cannot compare {WORKFLOW}: `bead-mirror.py print-check` failed (exit {r.returncode})")
        elif wf.read_bytes() == r.stdout:
            out("P", f"bead mirror: {WORKFLOW} matches the command's copy")
        else:
            out("F", f"drifted: {WORKFLOW} differs from the mirror command's workflow "
                     "(update, then `python3 .claude/hooks/bead-mirror.py install-check --force`, review and commit)")
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env["GIT_OPTIONAL_LOCKS"] = "0"
    r = subprocess.run(["git", "-C", str(T), "rev-parse", "--path-format=absolute", "--git-common-dir"],
                       capture_output=True, text=True, env=env, stdin=subprocess.DEVNULL)
    if r.returncode != 0 or not r.stdout.strip():
        out("I", "bead mirror: not a Git repository, so no mirror state to read")
        return
    md = Path(r.stdout.strip()) / "bead-mirror"
    if not (md / "switch.json").is_file():
        out("I", "bead mirror: not enabled in this clone (no switch.json in the git common dir)")
        return
    src = f"read from {md}/ (background.json, digest.json, state.json; no network)"
    problems = 0
    now = time.time()
    bg = read_json(md / "background.json")
    started = parse_iso(bg.get("started")) if isinstance(bg, dict) else None
    outcome = bg.get("outcome") if isinstance(bg, dict) else None
    if isinstance(outcome, str) and outcome != "done":
        extra = f" (exit {bg['exit']})" if isinstance(bg.get("exit"), int) else ""
        out("W", f"bead mirror failing: the last background run ended {outcome}{extra}; log: {md / 'log'} — {src}")
        problems += 1
    digest = read_json(md / "digest.json")
    dtime = parse_iso(digest.get("time")) if isinstance(digest, dict) else None
    last = max([x for x in (started, dtime) if x is not None], default=None)
    if last is None:
        out("W", f"bead mirror stale: no background run or digest recorded yet — {src}")
        problems += 1
    elif now - last > STALE_AFTER:
        out("W", f"bead mirror stale: last run or digest {time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(last))}, "
                 f"over a day ago — {src}")
        problems += 1
    state = read_json(md / "state.json")
    if os.path.lexists(md / "state.json") and not isinstance(state, dict):
        out("W", f"bead mirror: state.json cannot be read — {src}")
        problems += 1
    holds = state.get("holds") if isinstance(state, dict) else None
    if isinstance(holds, dict) and holds:
        shown = ", ".join(f"{b} ({h.get('kind', '?') if isinstance(h, dict) else '?'})" for b, h in sorted(holds.items())[:5])
        more = f" and {len(holds) - 5} more" if len(holds) > 5 else ""
        out("W", f"bead mirror held: {len(holds)} bead(s) held: {shown}{more} (see `bead-mirror.py map` and digest.md) — {src}")
        problems += 1
    if not problems:
        out("P", f"bead mirror: last run finished, recent, nothing held — {src}")


def read_json(p: Path):
    try:
        with open(p, encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return None


def parse_iso(v) -> float | None:
    if not isinstance(v, str):
        return None
    try:
        return float(calendar.timegm(time.strptime(v, "%Y-%m-%dT%H:%M:%SZ")))
    except ValueError:
        return None


# --- main --------------------------------------------------------------------
def main(target: str, plugin: str, layout: str) -> int:
    T, P = Path(target), Path(plugin)
    AS = T / ".agents" / "skills"
    STAMP = T / ".harness-manifest.txt"
    SETTINGS = T / ".repo-context" / "harness-settings.txt"
    tombs = fu.tombstones(T / ".harness-retired.txt") if not (T / ".harness-retired.txt").is_symlink() else []
    owned: list[str] = []
    if SETTINGS.is_file() and not linked_part(T, ".repo-context/harness-settings.txt"):
        try:
            owned = fu.repo_owned(SETTINGS)
        except fu.Refuse as e:
            out("F", f".repo-context/harness-settings.txt: {e}; the repo-owned checks use no entries")
    else:
        out("W", ".repo-context/harness-settings.txt absent (or a link): no repo-owned units known (run update)")
    if not STAMP.is_file() or STAMP.is_symlink():
        out("F", "no .harness-manifest.txt (or it is a link): adopt has not run here, so no stamped file can be checked (run adopt)")
        stamp: dict[str, str] = {}
    else:
        stamp = fu.stamp_entries(STAMP)
        check_stamp(T, stamp, tombs, owned)
    check_owned(T, AS, stamp, owned, tombs)
    check_view(T, AS, layout)
    if stamp:
        check_routes(T, AS, stamp)
    check_wiring(T)
    check_mirror(T, P)
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 4:
        print(__doc__, file=sys.stderr)
        raise SystemExit(2)
    raise SystemExit(main(*sys.argv[1:]))
