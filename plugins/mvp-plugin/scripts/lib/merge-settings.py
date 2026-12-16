#!/usr/bin/env python3
"""Merge the template's hook entries and keys into a tool's settings file.

    merge-settings.py <settings-file> <template-file> <label> [<wiring-file>]

<label> is the repo path the wiring rows name (.claude/settings.json,
.codex/hooks.json or .agents/hooks.json). A missing settings file is created from
an empty object (only when something is added to it).
<wiring-file> is the repo's .repo-context/harness-wiring.txt: an entry it already records
(a settings-hook or settings-key row for this label) was added by an earlier
run, so when it is absent now the repo removed it, and it is kept removed.

Adds, never replaces or removes:
- each template hook missing from the same event, matched by its command, or by
  the hook script it runs (.claude/hooks/<f> or .codex/hooks/<f>) so a changed
  launcher for the same script is not added twice; added as a group with the
  template's matcher and only the missing hooks. A script counts only where a
  simple command of the hook runs it: as the command word, or as the script
  operand of bash, sh, python, python3 or python3.N (or a path ending in one),
  after any VAR=value words, exec and env (its options and assignments); the
  command string of sh -c / bash -c is read the same way, and python -c / -m
  run no script. The path may be quoted, nested
  (hooks/<dir>/<f>, never a "." or ".." segment) and repo-relative or start with
  an expandable (unquoted or double-quoted, never single-quoted or escaped)
  $VAR/, ${VAR}/, a default-value ${VAR:-default}/ (or ${VAR-...}, ${VAR:=...},
  ${VAR=...}, including defaults with spaces or inner quotes) or
  $(git rev-parse --show-toplevel)/. A
  mention elsewhere (echo .claude/hooks/x.sh) is not a match;
- each top-level template key other than "hooks" that is absent, or, for an
  object-valued key, each absent sub-key (the parent is created empty when
  absent, and only the sub-keys are recorded).

Antigravity's .agents/hooks.json has no "hooks" wrapper: each top-level member
is a named hook object whose members are events (flat: a list of handlers;
grouped: PreToolUse/PostToolUse, a list of {"matcher", "hooks"} groups) or keys
such as "enabled". It must pass validate_ag_doc (template and repo file alike)
(which also refuses a string holding a lone surrogate) or it is refused as
invalid. Its handlers are merged per named hook, event and,
for a grouped event, matcher: a handler under one matcher never stands in for
the same handler under another. Identities use reversible percent-encoding
(encode_ag_hook_ident / encode_ag_key: no whitespace, one ".", "@" before a
grouped event's matcher): "<name>.<event>[@<matcher>][#<n>] <command>" for a
handler, the command percent-encoded whole (quote(cmd, safe="")) and #<n>
numbering the second and later handlers with the same command under the same
name, event and matcher, so each repeat is its own row (a flat handler is
fingerprinted as itself); "<name>.<key>" for an absent non-event key. Rows are
matched one to one (ag_match_rows). Its commands run with the working directory
.agents/, so ./hooks/<f>, hooks/<f> and .agents/hooks/<f> are all
.agents/hooks/<f>, and a script answers together with its first operand
(ag-hook.py bd-prime and ag-hook.py bead-mirror-session are different hooks). A
recorded handler is kept removed under any spelling that runs the same script
and operand.

    merge-settings.py --validate <file>

exits 0 when <file> loads strictly and passes validate_ag_doc, else 1 with the
reasons on stderr.

    merge-settings.py --stage <out-file> <settings-file> <template-file> <label> [<wiring-file>]
    merge-settings.py --commit <out-file> <output-file> <settings-file> <wiring-file>

--stage merges the same way but writes the result to <out-file> (only when
something was added), never to <settings-file>. --commit publishes it: <output-file>
holds that run's output, whose rows replace the same rows of <wiring-file>. Both
new files are staged beside their destinations and flushed, then renamed back to
back, settings first; if the second rename fails the first is undone. It refuses
(exit 1, nothing changed) a settings file that changed since it was staged.
Stated limit: a process killed between the two renames leaves the settings
published without their rows.

Output, one line each, tab-separated:
    status  invalid|current|merged|created
    base    <sha256 of the settings file read, or - when absent>
    row     settings-hook|settings-key  <label> <identity>  <fingerprint>
    row     settings-owner  .agents/hooks.json file|group:<name>  <sha256 of "file"|"group">
    kept    settings-hook|settings-key  <label> <identity>   (recorded, absent, not re-added)
    note    <text>
A row's identity is "<event> <command>" for a hook and the dotted key path for a
key; its fingerprint is the sha256 of the sorted-key, whitespace-free JSON of
the added entry (a hook as a one-hook group with its matcher) or value. A
settings-owner row says the merge created .agents/hooks.json itself (file) or a
named hook that was not in it (group, the name percent-encoded): --remove deletes
only a file or an emptied named hook so recorded. The file
is written only when something was added: through a temporary file created
exclusively beside it, given the existing file's mode (a new file gets the
umask default), then renamed over it; the temporary file is removed on failure.

Refused as invalid (bytes kept, manual merge): input that is not JSON, not an
object, has duplicate object members, or uses NaN/Infinity or a number that
overflows a double (1e400). An explicit non-object
"hooks" (null included) is left alone with a note. Stated limit: a number whose
decimal form does not round-trip through a double is rewritten in the double's
shortest form.
"""
import fcntl
import hashlib
import json
import math
import os
import re
import stat
import sys
import tempfile
import urllib.parse

RELATIVE_SCRIPT_PATH = re.compile(
    r"(?:\./)?(\.(?:claude|codex|agents)/hooks(?:/[A-Za-z0-9._-]+)+)")
HOOK_TAIL = re.compile(r"\.(?:claude|codex|agents)/hooks(?:/[A-Za-z0-9._-]+)+")
PARAM_EXP_INNER = re.compile(r"[A-Za-z_][A-Za-z0-9_]*(?::?[-=].*)?", re.S)
SIMPLE_VAR = re.compile(r"\$[A-Za-z_][A-Za-z0-9_]*")
GIT_TOPLEVEL_EXP = "$(git rev-parse --show-toplevel)"
# Antigravity runs .agents/hooks.json commands with the working directory .agents/.
AG_LABEL = ".agents/hooks.json"
AG_LOCAL_PATH = re.compile(r"(?:\./)?(hooks(?:/[A-Za-z0-9._-]+)+)")
AG_FLAT_EVENTS = {"SessionStart", "PreInvocation", "PostInvocation", "Stop"}
AG_GROUPED_EVENTS = {"PreToolUse", "PostToolUse"}
_PCT = re.compile(r"%(?![0-9A-Fa-f]{2})")
_OCC = re.compile(r"[1-9][0-9]*")


def _clean_hook_path(path):
    """<path> when no segment is "." or ".." (nested hooks/<dir>/<f> allowed)."""
    return path if path and not any(x in (".", "..") for x in path.split("/")) else None


def _q(s):
    # quote() leaves "." unescaped; a token holds exactly one, so names never do.
    return urllib.parse.quote(s, safe="").replace(".", "%2E")


def _uq(s):
    """Percent-decode, refusing a stray % or bytes that are not UTF-8."""
    if _PCT.search(s):
        raise ValueError(f"malformed percent-encoding in {s!r}")
    out = urllib.parse.unquote(s, errors="strict")
    if _q(out) != s:
        raise ValueError(f"not the canonical encoding: {s!r}")
    return out


def _qc(cmd):
    """A command as one wiring field: no whitespace, tab, line or paragraph
    separator, and reversible."""
    return urllib.parse.quote(cmd, safe="")


def _uqc(s):
    if not s or _PCT.search(s):
        raise ValueError(f"malformed percent-encoded command {s!r}")
    out = urllib.parse.unquote(s, errors="strict")
    if _qc(out) != s:
        raise ValueError(f"not the canonical command encoding: {s!r}")
    if not out.strip():
        raise ValueError("empty command")
    return out


def encode_ag_hook_event(group_name, event, matcher=None, occ=0):
    """The <event> token of an .agents/hooks.json settings-hook row:
    <name>.<event>[@<matcher>][#<occ>]; occ numbers repeats of one command
    under the same name, event and matcher (0, the first, has no suffix)."""
    if not isinstance(occ, int) or isinstance(occ, bool) or occ < 0:
        raise ValueError(f"bad occurrence {occ!r}")
    suffix = f"#{occ}" if occ else ""
    if event in AG_GROUPED_EVENTS:
        if not isinstance(matcher, str):
            raise ValueError(f"{event} needs a matcher")
        return f"{_q(group_name)}.{event}@{_q(matcher)}{suffix}"
    if event not in AG_FLAT_EVENTS or matcher is not None:
        raise ValueError(f"not an Antigravity event: {event!r}")
    return f"{_q(group_name)}.{event}{suffix}"


def decode_ag_hook_event(token):
    """(group_name, event, matcher or None, occ) of an encode_ag_hook_event
    token; ValueError on anything else."""
    if not isinstance(token, str) or re.search(r"\s", token) or token.count(".") != 1 \
            or token.count("#") > 1:
        raise ValueError(f"malformed Antigravity hook token {token!r}")
    token, hash_, occ_s = token.partition("#")
    if hash_ and not _OCC.fullmatch(occ_s):
        raise ValueError(f"malformed occurrence in Antigravity hook token {token!r}#{occ_s}")
    occ = int(occ_s) if hash_ else 0
    name, rest = token.split(".")
    if rest.count("@") > 1 or name.count("@"):
        raise ValueError(f"malformed Antigravity hook token {token!r}")
    event, at, matcher = rest.partition("@")
    if at:
        if event not in AG_GROUPED_EVENTS:
            raise ValueError(f"{event!r} takes no matcher in {token!r}")
        return _uq(name), event, _uq(matcher), occ
    if event not in AG_FLAT_EVENTS:
        raise ValueError(f"{event!r} is not a flat Antigravity event in {token!r}")
    return _uq(name), event, None, occ


def encode_ag_hook_ident(group_name, event, matcher, cmd, occ=0):
    """The identity of an .agents/hooks.json settings-hook row (after the
    label): "<event token> <percent-encoded command>"."""
    if not isinstance(cmd, str) or not cmd.strip():
        raise ValueError("a handler needs a non-empty command")
    return f"{encode_ag_hook_event(group_name, event, matcher, occ)} {_qc(cmd)}"


def decode_ag_hook_ident(rest):
    """(group_name, event, matcher or None, command, occ) of an
    encode_ag_hook_ident identity; ValueError on anything else (a missing
    command, an extra field, a bad token or encoding)."""
    if not isinstance(rest, str):
        raise ValueError("not a string")
    parts = rest.split(" ")
    if len(parts) != 2 or not parts[0] or not parts[1]:
        raise ValueError(f"want '<token> <command>', got {rest!r}")
    name, event, matcher, occ = decode_ag_hook_event(parts[0])
    return name, event, matcher, _uqc(parts[1]), occ


def describe_ag_ident(rest):
    """A readable form of an .agents/hooks.json row identity, for messages."""
    try:
        name, event, matcher, cmd, occ = decode_ag_hook_ident(rest)
    except ValueError:
        try:
            name, key = decode_ag_key(rest)
            return f"{name}.{key}"
        except ValueError:
            return rest
    return (f"{name}.{event}" + (f" [{matcher}]" if matcher is not None else "")
            + (f" (#{occ})" if occ else "") + f" {cmd}")


def encode_ag_key(group_name, key):
    """The <keypath> token of an .agents/hooks.json settings-key row."""
    return f"{_q(group_name)}.{_q(key)}"


def decode_ag_key(token):
    """(group_name, key) of an encode_ag_key token; ValueError on anything else."""
    if not isinstance(token, str) or re.search(r"\s", token) or token.count(".") != 1:
        raise ValueError(f"malformed Antigravity key token {token!r}")
    name, key = token.split(".")
    name, key = _uq(name), _uq(key)
    if key in AG_FLAT_EVENTS or key in AG_GROUPED_EVENTS:
        raise ValueError(f"event name {key!r} cannot be a settings-key")
    return name, key


OWNER_FP = {kind: hashlib.sha256(kind.encode()).hexdigest() for kind in ("file", "group")}


def encode_ag_owner(group_name=None):
    """The identity (after the label) of an .agents/hooks.json settings-owner row:
    "file", or "group:<name>" for a named hook."""
    return "file" if group_name is None else f"group:{_q(group_name)}"


def decode_ag_owner(rest):
    """None for "file", the named hook for "group:<name>"; ValueError on anything else."""
    if rest == "file":
        return None
    if not isinstance(rest, str) or not rest.startswith("group:") or re.search(r"\s", rest):
        raise ValueError(f"want 'file' or 'group:<name>', got {rest!r}")
    return _uq(rest[len("group:"):])


def validate_ag_owner(rest, digest):
    """Decode a settings-owner identity and require its checksum to match its kind."""
    group_name = decode_ag_owner(rest)
    kind = "file" if group_name is None else "group"
    if digest != OWNER_FP[kind]:
        raise ValueError(f"settings-owner {kind} checksum does not match its kind")
    return group_name


def read_rows(path):
    """Lines of a record file split on "\\n" only (never str.splitlines, which
    also splits on U+2028 and other separators), each without a trailing "\\r";
    the empty piece after a final newline is dropped."""
    with open(path, encoding="utf-8", errors="replace", newline="") as fh:
        text = fh.read()
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    return [line[:-1] if line.endswith("\r") else line for line in lines]


def _handler_errors(h, at):
    if not isinstance(h, dict):
        return [f"{at} is {json.dumps(h)[:40]}, not an object"]
    errs = []
    if not isinstance(h.get("command"), str) or not h["command"].strip():
        errs.append(f"{at}.command is missing or not a non-empty string")
    if "type" in h and h["type"] != "command":
        errs.append(f'{at}.type is {json.dumps(h["type"])[:40]}, not "command"')
    t = h.get("timeout")
    if "timeout" in h and (not isinstance(t, int) or isinstance(t, bool) or t <= 0):
        errs.append(f"{at}.timeout is {json.dumps(t)[:40]}, not a positive integer")
    return errs


def _text_errors(doc):
    """Every string of <doc>, member names included, that is not encodable as
    UTF-8 (a lone surrogate such as \\ud800)."""
    errs, todo = [], [doc]
    while todo:
        v = todo.pop()
        if isinstance(v, dict):
            todo += list(v) + list(v.values())
        elif isinstance(v, list):
            todo += v
        elif isinstance(v, str):
            try:
                v.encode("utf-8")
            except UnicodeEncodeError:
                errs.append(f"the string {ascii(v)[:60]} is not valid Unicode text (a lone surrogate)")
    return errs


def _ident_errors(doc):
    """Wiring identities of a structurally valid <doc> that cannot be encoded."""
    errs = []
    for name, obj in doc.items():
        for key, val in obj.items():
            try:
                if key in AG_GROUPED_EVENTS:
                    for g in val:
                        for h in g["hooks"]:
                            encode_ag_hook_ident(name, key, g["matcher"], h["command"])
                elif key in AG_FLAT_EVENTS:
                    for h in val:
                        encode_ag_hook_ident(name, key, None, h["command"])
                else:
                    encode_ag_key(name, key)
            except ValueError as e:
                errs.append(f"{name}.{key} cannot be recorded ({e})")
    return errs


def validate_ag_doc(doc):
    """Why <doc> is not a loadable Antigravity hooks document (empty: valid)."""
    if not isinstance(doc, dict):
        return ["not a JSON object"]
    errs = _text_errors(doc)
    if errs:
        return errs  # the messages below quote names, which must be printable
    for name, obj in doc.items():
        if not isinstance(obj, dict):
            errs.append(f"{name!r} is {json.dumps(obj)[:40]}, not an object: no hook in it loads")
            continue
        if "enabled" in obj and not isinstance(obj["enabled"], bool):
            errs.append(f"{name}.enabled is {json.dumps(obj['enabled'])[:40]}, not true or false")
        for ev in sorted((AG_FLAT_EVENTS | AG_GROUPED_EVENTS) & set(obj)):
            val = obj[ev]
            if not isinstance(val, list):
                errs.append(f"{name}.{ev} is {json.dumps(val)[:40]}, not a list: its hooks do not load")
                continue
            for i, e in enumerate(val):
                at = f"{name}.{ev}[{i}]"
                if ev in AG_FLAT_EVENTS:
                    errs += _handler_errors(e, at)
                    continue
                if not isinstance(e, dict):
                    errs.append(f"{at} is {json.dumps(e)[:40]}, not a matcher group")
                    continue
                if not isinstance(e.get("matcher"), str):
                    errs.append(f"{at}.matcher is missing or not a string")
                if not isinstance(e.get("hooks"), list):
                    errs.append(f"{at}.hooks is {json.dumps(e.get('hooks'))[:40]}, not a list")
                    continue
                for j, h in enumerate(e["hooks"]):
                    errs += _handler_errors(h, f"{at}.hooks[{j}]")
    return errs or _ident_errors(doc)


SHELLS = {"bash", "sh"}
PYTHON = re.compile(r"python(?:3(?:\.[0-9]+)*)?")
ASSIGN = re.compile(r"[A-Za-z_][A-Za-z0-9_]*=")


def _scan_param_exp(text, start):
    """Scan `${...}` starting at <start>, respecting nested quotes, escapes,
    `${...}` and `$(...)`. Returns (end_index, inner_text) or (None, None)."""
    if text[start:start + 2] != "${":
        return None, None
    i, n = start + 2, len(text)
    quote = None
    brace_depth = 1
    paren_depth = 0
    while i < n:
        c = text[i]
        if quote == "'":
            if c == "'":
                quote = None
            i += 1
            continue
        if c == "\\" and i + 1 < n:
            i += 2
            continue
        if quote == '"':
            if c == '"':
                quote = None
                i += 1
                continue
            if c == "$" and text[i + 1:i + 2] == "{":
                end, _ = _scan_param_exp(text, i)
                if end is None:
                    return None, None
                i = end
                continue
            i += 1
            continue
        if c in "'\"":
            quote = c
            i += 1
            continue
        if c == "$" and text[i + 1:i + 2] == "(":
            paren_depth += 1
            i += 2
            continue
        if c == ")" and paren_depth:
            paren_depth -= 1
            i += 1
            continue
        if not paren_depth:
            if c == "$" and text[i + 1:i + 2] == "{":
                brace_depth += 1
                i += 2
                continue
            if c == "}":
                brace_depth -= 1
                if brace_depth == 0:
                    return i + 1, text[start + 2:i]
        i += 1
    return None, None


def shell_split(cmd):
    """Simple commands of a shell line as lists of raw words (quotes kept).

    Splits on unquoted ; & | and newline outside $(...) and ${...}; words on
    unquoted whitespace. An unquoted # that starts a word drops the rest of its
    line. Enough to find a command word, not a full shell parser."""
    cmds, words, word, quote, depth, i = [], [], "", None, 0, 0
    while i < len(cmd):
        c = cmd[i]
        if quote:
            if quote == '"' and c == "$" and cmd[i + 1:i + 2] == "{":
                end, _ = _scan_param_exp(cmd, i)
                if end is not None:
                    word += cmd[i:end]
                    i = end
                    continue
            word += c
            if c == "\\" and quote == '"' and i + 1 < len(cmd):
                word += cmd[i + 1]; i += 1
            elif c == quote:
                quote = None
        elif c in "'\"":
            word += c; quote = c
        elif c == "\\" and i + 1 < len(cmd):
            if cmd[i + 1] != "\n":  # else a line continuation: no character at all
                word += c + cmd[i + 1]
            i += 1
        elif c == "$" and cmd[i + 1:i + 2] == "{":
            end, _ = _scan_param_exp(cmd, i)
            if end is not None:
                word += cmd[i:end]
                i = end
                continue
            word += c
        elif c == "$" and cmd[i + 1:i + 2] == "(":
            word += "$("; depth += 1; i += 1
        elif c == ")" and depth:
            word += c; depth -= 1
        elif depth:
            word += c
        elif c == "#" and not word:
            while i + 1 < len(cmd) and cmd[i + 1] != "\n":
                i += 1
        elif c in " \t":
            if word:
                words.append(word); word = ""
        elif c in ";&|\n":
            if word:
                words.append(word); word = ""
            if words:
                cmds.append(words); words = []
        else:
            word += c
        i += 1
    if word:
        words.append(word)
    if words:
        cmds.append(words)
    return cmds


def unquote(word):
    """A word with its quotes and backslash escapes removed as the shell does
    (no expansion): single quotes are literal; in double quotes a backslash
    escapes only " \\ $ ` and newline (a line continuation); outside quotes it
    escapes any character."""
    out, quote, i = "", None, 0
    while i < len(word):
        c = word[i]
        nxt = word[i + 1:i + 2]
        if quote == "'":
            if c == "'":
                quote = None
            else:
                out += c
        elif c == "\\" and nxt and (quote is None or nxt in '"\\$`\n'):
            out += "" if nxt == "\n" else nxt
            i += 1
        elif c == quote:
            quote = None
        elif quote is None and c in "'\"":
            quote = c
        else:
            out += c
        i += 1
    return out


def _script_of(raw_word, base_dir):
    """Extract canonical hook script path from a raw shell word, preserving
    whether a leading `$` can actually expand (unquoted or double-quoted only,
    never single-quoted or backslash-escaped)."""
    i, in_dq = 0, False
    if raw_word.startswith('"'):
        in_dq = True
        i = 1
    end = None
    if raw_word.startswith(GIT_TOPLEVEL_EXP, i):
        end = i + len(GIT_TOPLEVEL_EXP)
    elif raw_word.startswith("${", i):
        cand_end, inner = _scan_param_exp(raw_word, i)
        if cand_end is not None and inner is not None and PARAM_EXP_INNER.fullmatch(inner):
            end = cand_end
    elif raw_word[i:i + 1] == "$":
        m = SIMPLE_VAR.match(raw_word, i)
        if m:
            end = m.end()
    if end is not None:
        suffix_raw = raw_word[end:]
        suffix = unquote('"' + suffix_raw) if in_dq else unquote(suffix_raw)
        if suffix.startswith("/"):
            tail = suffix[1:]
            if HOOK_TAIL.fullmatch(tail):
                return _clean_hook_path(tail)
        return None
    word = unquote(raw_word)
    m = RELATIVE_SCRIPT_PATH.fullmatch(word)
    script = _clean_hook_path(m.group(1)) if m else None
    if script is None and base_dir == ".agents":
        m = AG_LOCAL_PATH.fullmatch(word)
        script = _clean_hook_path(".agents/" + m.group(1)) if m else None
    return script


def _unwrap_env(pairs):
    """The (raw, unquoted) pairs after an env launcher (env or a path ending in
    /env): its options (-i, -u <var>, -S <string> split into words, --) and
    VAR=value assignments dropped."""
    pairs = pairs[1:]
    while pairs:
        _, w = pairs[0]
        if w == "--":
            return pairs[1:]
        if w in ("-u", "--unset"):
            pairs = pairs[2:]
        elif w == "-S" or (w.startswith("-S") and not w.startswith("--")):
            inner = w[2:] if len(w) > 2 else (pairs[1][1] if len(pairs) > 1 else "")
            rest = pairs[1:] if len(w) > 2 else pairs[2:]
            split = shell_split(inner)
            return [(x, unquote(x)) for x in (split[0] if split else [])] + rest
        elif w.startswith("-") or ASSIGN.match(w):
            pairs = pairs[1:]
        else:
            break
    return pairs


def _python_target(args):
    """Index in <args> (the words after a python launcher) of the script it
    runs, or None for -c, -m, stdin or no script."""
    i = 0
    while i < len(args):
        w = args[i]
        if w == "--":
            i += 1
            return i if i < len(args) and args[i] != "-" else None
        if w == "-":
            return None
        if not w.startswith("-"):
            return i
        if w.startswith("--"):
            i += 2 if w == "--check-hash-based-pycs" else 1
            continue
        step = 1
        for j, c in enumerate(w[1:], 1):
            if c in "cm":
                return None  # inline code or a module name, never a path
            if c in "WX":  # its argument is the rest of the word, or the next one
                step = 1 if j < len(w) - 1 else 2
                break
        i += step
    return None


def _shell_target(args):
    """(index, is a command string) in <args> (the words after sh or bash) of
    the script it runs, or of the command string of -c; (None, False) when the
    shell reads stdin or is given neither."""
    i, inline, stdin = 0, False, False
    while i < len(args):
        w = args[i]
        if w in ("-", "--"):
            i += 1
            break
        if w[:1] not in ("-", "+"):
            break
        if w.startswith("--"):
            i += 2 if w in ("--rcfile", "--init-file") else 1
            continue
        if w[0] == "-":
            inline |= "c" in w
            stdin |= "s" in w
        i += 1 + w.count("o") + w.count("O")  # -o / -O each take the next word
    if i >= len(args) or (stdin and not inline):
        return None, False
    return i, inline


def script_calls(cmd, base_dir=None, unwrap_shell=True, _depth=0):
    """(script, first operand or None) for each hook script the command runs in an
    executable position. With base_dir ".agents", ./hooks/<f>, hooks/<f> and
    .agents/hooks/<f> are all the canonical .agents/hooks/<f>; a nested
    hooks/<dir>/<f> counts too. A launcher may be named by a full path
    (/usr/bin/python3) or follow env (/usr/bin/env, its options and assignments);
    the command string of sh -c / bash -c (-lc, -ec, ...) is parsed in turn
    unless <unwrap_shell> is false. python -c and -m run no script path."""
    calls = set()
    for raw_words in shell_split(cmd):
        pairs = [(w, unquote(w)) for w in raw_words]
        while pairs and (ASSIGN.match(pairs[0][1]) or pairs[0][1] == "exec"):
            pairs = pairs[1:]
        if pairs and os.path.basename(pairs[0][1]) == "env":
            pairs = _unwrap_env(pairs)
        if not pairs:
            continue
        launcher = os.path.basename(pairs[0][1])
        if launcher in SHELLS:
            pairs = pairs[1:]
            at, inline = _shell_target([u for _, u in pairs])
            if inline:
                if unwrap_shell and _depth < 8:
                    calls |= script_calls(pairs[at][1], base_dir, unwrap_shell, _depth + 1)
                continue
            pairs = pairs[at:] if at is not None else []
        elif PYTHON.fullmatch(launcher):
            pairs = pairs[1:]
            at = _python_target([u for _, u in pairs])
            pairs = pairs[at:] if at is not None else []
        if not pairs:
            continue
        script = _script_of(pairs[0][0], base_dir)
        if script:
            args = [u for _, u in pairs[1:] if not u.startswith("-")]
            calls.add((script, args[0] if args else None))
    return calls


def script_runs(cmd, base_dir=None):
    """Hook scripts the command runs in an executable position."""
    return {s for s, _ in script_calls(cmd, base_dir)}


def fp(value):
    blob = json.dumps(value, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(blob.encode()).hexdigest()


def hook_keys(hook, label=None):
    """Identities a hook answers to: its command and the hook script it runs. In
    .agents/hooks.json one script serves several hooks, so there the script
    answers together with its first operand."""
    if isinstance(hook, dict) and isinstance(hook.get("command"), str):
        cmd = hook["command"]
        if label == AG_LABEL:
            return {("cmd", cmd)} | {("ref", s, sub) for s, sub in script_calls(cmd, ".agents")}
        return {("cmd", cmd)} | {("ref", r) for r in script_runs(cmd)}
    return {("json", json.dumps(hook, sort_keys=True))}


def hook_ident(hook):
    ident = hook.get("command") if isinstance(hook, dict) else None
    if not isinstance(ident, str) or "\t" in ident or "\n" in ident:
        ident = json.dumps(hook, sort_keys=True, separators=(",", ":"))
    return ident


def recorded_rows(wiring):
    """(kind, path) of every settings row in the wiring record."""
    out = set()
    if wiring and os.path.isfile(wiring):
        for line in read_rows(wiring):
            parts = line.split("\t")
            if len(parts) >= 2 and parts[0] in ("settings-hook", "settings-key"):
                out.add((parts[0], parts[1]))
    return out


def strict_pairs(pairs):
    out = {}
    for k, v in pairs:
        if k in out:
            raise ValueError(f"duplicate member {k!r}")
        out[k] = v
    return out


def no_constant(name):
    raise ValueError(f"non-JSON constant {name}")


def strict_float(s):
    v = float(s)
    if math.isinf(v) or math.isnan(v):
        raise ValueError(f"float overflow: {s}")
    return v


def load(p):
    with open(p, encoding="utf-8") as fh:
        return json.load(fh, object_pairs_hook=strict_pairs, parse_constant=no_constant,
                         parse_float=strict_float)


def dump_doc(doc):
    return (json.dumps(doc, indent=2, allow_nan=False) + "\n").encode("utf-8")


def unlink_quietly(path):
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass


def stage_beside(path, data):
    """An exclusively created sibling temporary file of <path> holding <data>,
    flushed to disk, with the mode <path> has (a new file's otherwise)."""
    d = os.path.dirname(path) or "."
    os.makedirs(d, exist_ok=True)
    try:
        mode = stat.S_IMODE(os.stat(path).st_mode)
    except FileNotFoundError:
        umask = os.umask(0)
        os.umask(umask)
        mode = 0o666 & ~umask
    fd, tmp = tempfile.mkstemp(dir=d, prefix="." + os.path.basename(path) + ".", suffix=".tmp")
    try:
        with os.fdopen(fd, "wb") as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp, mode)
    except BaseException:
        unlink_quietly(tmp)
        raise
    return tmp


def write_atomic(path, doc):
    """Replace path through an exclusively created sibling temporary file."""
    tmp = stage_beside(path, dump_doc(doc))
    try:
        os.replace(tmp, path)  # never leave a truncated settings file behind
    except BaseException:
        unlink_quietly(tmp)
        raise


def read_bytes(path):
    with open(path, "rb") as fh:
        return fh.read()


def base_digest(path):
    """sha256 of the settings file's bytes, or "-" when there is none."""
    return hashlib.sha256(read_bytes(path)).hexdigest() if os.path.exists(path) else "-"


def commit_main(staged, output, path, wiring):
    """--commit: publish a staged merge and its wiring rows together."""
    rows, base = [], None
    for line in read_bytes(output).split(b"\n"):
        if line.startswith(b"row\t"):
            kind, _, rest = line[len(b"row\t"):].partition(b"\t")
            rows.append((kind, rest.rpartition(b"\t")[0], rest))
        elif line.startswith(b"base\t"):
            base = line[len(b"base\t"):].decode()
    lock_dir = os.path.dirname(os.path.abspath(wiring)) or "."
    os.makedirs(lock_dir, exist_ok=True)
    lock_fd = os.open(lock_dir, os.O_RDONLY)
    tmps, undo = [], None
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
        if base_digest(path) != base:
            print(f"{path}: changed while the installer ran", file=sys.stderr)
            return 1
        wiring_base = base_digest(wiring)
        new = {(kind, ident) for kind, ident, _ in rows}
        old = read_bytes(wiring).split(b"\n") if os.path.isfile(wiring) else []
        if old and old[-1] == b"":
            old.pop()
        lines = [x for x in old if tuple((x.split(b"\t") + [b""])[:2]) not in new]
        lines += [kind + b"\t" + rest for kind, _, rest in rows]
        tmps.append(stage_beside(path, read_bytes(staged)))
        tmps.append(stage_beside(wiring, b"\n".join(lines) + b"\n"))
        if base != "-":
            undo = stage_beside(path, read_bytes(path))
            tmps.append(undo)
        # Revalidate both destinations immediately before the first rename so an
        # edit that landed while preparing the sibling temp files is never clobbered.
        if base_digest(path) != base:
            print(f"{path}: changed before commit", file=sys.stderr)
            return 1
        if base_digest(wiring) != wiring_base:
            print(f"{wiring}: changed before commit", file=sys.stderr)
            return 1
        os.replace(tmps[0], path)
        try:
            os.replace(tmps[1], wiring)
        except BaseException:
            if undo:
                os.replace(undo, path)
            else:
                os.unlink(path)
            raise
    finally:
        for tmp in tmps:
            unlink_quietly(tmp)
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_UN)
        finally:
            os.close(lock_fd)
    return 0


def ag_recorded_norm(recorded):
    """(name, event, matcher, occ, key) for every hook_keys key of each recorded
    .agents/hooks.json settings-hook row, so a recorded handler the repo removed
    stays removed under another spelling of the same command."""
    out = set()
    for kind, path in recorded:
        if kind != "settings-hook" or not path.startswith(AG_LABEL + " "):
            continue
        try:
            name, event, matcher, cmd, occ = decode_ag_hook_ident(path[len(AG_LABEL) + 1:])
        except ValueError:
            continue
        for k in hook_keys({"command": cmd}, AG_LABEL):
            out.add((name, event, matcher, occ, k))
    return out


def ag_scope(doc, name, event, matcher):
    """[(group or None, handler)] of <doc> under one named hook, event and, for
    a grouped event, matcher, in document order."""
    obj = doc.get(name) if isinstance(doc, dict) else None
    entries = obj.get(event) if isinstance(obj, dict) else None
    out = []
    for e in entries if isinstance(entries, list) else []:
        if matcher is None:
            out.append((None, e))
        elif isinstance(e, dict) and e.get("matcher") == matcher and isinstance(e.get("hooks"), list):
            out += [(e, h) for h in e["hooks"]]
    return out


def ag_entry_fp(group, h):
    """A handler's fingerprint: a grouped one as its one-hook group."""
    return fp(h) if group is None else fp({**group, "hooks": [h]})


def ag_match_rows(doc, rows):
    """Match .agents/hooks.json settings-hook rows [(identity after the label,
    fingerprint)] against <doc> one to one: a handler answers at most one row,
    so repeats of a command keep their multiplicity. Returns, per row,
    ("ok", group, handler) for a handler with the recorded fingerprint,
    ("edited", None, None) when only a handler of that command with another
    fingerprint is left, ("gone", None, None) otherwise. Every identity must
    decode (decode_ag_hook_ident)."""
    results = [None] * len(rows)
    by = {}
    for i, (rest, _) in enumerate(rows):
        name, event, matcher, cmd, _occ = decode_ag_hook_ident(rest)
        by.setdefault((name, event, matcher, cmd), []).append(i)
    for (name, event, matcher, cmd), idx in by.items():
        cands = [(g, h) for g, h in ag_scope(doc, name, event, matcher)
                 if isinstance(h, dict) and h.get("command") == cmd]
        used = set()
        for i in idx:
            j = next((j for j, (g, h) in enumerate(cands)
                      if j not in used and ag_entry_fp(g, h) == rows[i][1]), None)
            if j is not None:
                used.add(j)
                results[i] = ("ok",) + cands[j]
        for i in idx:
            if results[i] is None:
                j = next((j for j in range(len(cands)) if j not in used), None)
                if j is not None:
                    used.add(j)
                results[i] = ("edited" if j is not None else "gone", None, None)
    return results


def validate_main(path):
    """--validate <file>: exit 0 when it loads strictly and passes validate_ag_doc."""
    try:
        doc = load(path)
    except Exception as e:  # noqa: BLE001 - any read or parse failure is invalid
        print(f"{path}: {e}", file=sys.stderr)
        return 1
    errs = validate_ag_doc(doc)
    for e in errs:
        print(f"{path}: {e}", file=sys.stderr)
    return 1 if errs else 0


def main():
    if sys.argv[1:2] == ["--validate"] and len(sys.argv) == 3:
        sys.exit(validate_main(sys.argv[2]))
    if sys.argv[1:2] == ["--commit"] and len(sys.argv) == 6:
        sys.exit(commit_main(*sys.argv[2:]))
    args, stage = sys.argv[1:], None
    if args[:1] == ["--stage"]:
        stage, args = args[1], args[2:]
    path, tpl_path, label = args[:3]
    recorded = recorded_rows(args[3] if len(args) > 3 else None)
    created = not os.path.exists(path)
    try:
        base = base_digest(path)
        tpl = load(tpl_path)
        doc = {} if created else load(path)
    except Exception:
        print("status\tinvalid")
        return
    if not isinstance(doc, dict) or (label == AG_LABEL and (validate_ag_doc(doc) or validate_ag_doc(tpl))):
        print("status\tinvalid")
        return
    rows, notes, kept = [], [], []

    def removed(kind, ident):
        """A recorded entry that is absent: the repo removed it; keep it removed."""
        if (kind, f"{label} {ident}") in recorded:
            kept.append((kind, f"{label} {ident}"))
            return True
        return False

    if label == AG_LABEL:
        merge_ag(doc, tpl, label, recorded, kept, rows)
        if created and rows:
            rows.append(("settings-owner", f"{label} {encode_ag_owner()}", OWNER_FP["file"]))
        finish(stage or path, doc, created, base, rows, kept, notes)
        return

    t_hooks = tpl.get("hooks") or {}
    hooks = doc.get("hooks", {})  # an explicit null is the repo's value: left alone
    if t_hooks and not isinstance(hooks, dict):
        notes.append('"hooks" is not an object: harness hooks not merged; add them by hand')
        t_hooks = {}
    for event, t_groups in t_hooks.items():
        groups = hooks.get(event, [])
        if not isinstance(groups, list):
            notes.append(f'hooks.{event} is not a list: its harness hooks not merged; add them by hand')
            continue
        have = set()
        for g in groups:
            for h in (g.get("hooks") or []) if isinstance(g, dict) else []:
                have |= hook_keys(h)
        for t_group in t_groups:
            missing = [h for h in t_group.get("hooks", []) if not (hook_keys(h) & have)
                       and not removed("settings-hook", f"{event} {hook_ident(h)}")]
            if not missing:
                continue
            groups.append({**t_group, "hooks": missing})
            hooks[event] = groups  # the event only when a hook goes in
            doc["hooks"] = hooks
            for h in missing:
                have |= hook_keys(h)
                rows.append(("settings-hook", f"{label} {event} {hook_ident(h)}", fp({**t_group, "hooks": [h]})))

    for key, val in tpl.items():
        if key == "hooks":
            continue
        if key not in doc and not isinstance(val, dict):
            if removed("settings-key", key):
                continue
            doc[key] = val
            rows.append(("settings-key", f"{label} {key}", fp(val)))
            continue
        if not isinstance(val, dict):
            continue
        if not isinstance(doc.get(key, {}), dict):
            notes.append(f'"{key}" is not an object: its harness keys not merged; add them by hand')
            continue
        for sub, sval in val.items():
            if sub not in doc.get(key, {}) and not removed("settings-key", f"{key}.{sub}"):
                doc.setdefault(key, {})[sub] = sval  # the parent only when a sub-key goes in
                rows.append(("settings-key", f"{label} {key}.{sub}", fp(sval)))

    finish(stage or path, doc, created, base, rows, kept, notes)


def merge_ag(doc, tpl, label, recorded, kept, rows):
    """Antigravity: named hook objects at the top level, merged member by member;
    a grouped event's handlers per matcher. Both documents passed validate_ag_doc.
    Template handlers are matched one to one against the file's (by hook_keys),
    so a command the template repeats is added as many times as it is missing;
    each repeat is its own row (occ)."""
    norm = ag_recorded_norm(recorded)

    def removed(kind, rest, h=None, scope=None, occ=0):
        ident = f"{label} {rest}"
        if (kind, ident) in recorded:
            kept.append((kind, ident))
            return True
        if h is not None and any(scope + (occ, k) in norm for k in hook_keys(h, label)):
            kept.append((kind, ident))
            return True
        return False

    for name, t_obj in tpl.items():
        own = name not in doc
        obj = doc.get(name, {})
        for event, t_val in t_obj.items():
            grouped = event in AG_GROUPED_EVENTS
            if not grouped and event not in AG_FLAT_EVENTS:
                if event not in obj:
                    token = encode_ag_key(name, event)
                    if removed("settings-key", token):
                        continue
                    obj[event] = t_val
                    doc[name] = obj
                    rows.append(("settings-key", f"{label} {token}", fp(t_val)))
                continue
            entries = obj.get(event, [])
            pool = {}  # matcher -> hook_keys of the file's handlers not yet answered
            for e in entries:
                if grouped:
                    pool.setdefault(e["matcher"], []).extend(hook_keys(h, label) for h in e["hooks"])
                else:
                    pool.setdefault(None, []).append(hook_keys(e, label))
            occs, adds = {}, []  # adds: (template group or None, [(handler, occ)])
            for t_g in (t_val if grouped else [None]):
                m = t_g["matcher"] if grouped else None
                missing = []
                for h in (t_g["hooks"] if grouped else t_val):
                    occ = occs.get((m, h["command"]), 0)
                    occs[(m, h["command"])] = occ + 1
                    keys = hook_keys(h, label)
                    have = pool.setdefault(m, [])
                    j = next((j for j, ks in enumerate(have) if ks & keys), None)
                    if j is not None:
                        have.pop(j)
                        continue
                    rest = encode_ag_hook_ident(name, event, m, h["command"], occ)
                    if removed("settings-hook", rest, h, (name, event, m), occ):
                        continue
                    missing.append((h, occ))
                if missing:
                    adds.append((t_g, missing))
            for t_g, missing in adds:
                if grouped:
                    entries.append({**t_g, "hooks": [h for h, _ in missing]})
                else:
                    entries += [h for h, _ in missing]
                obj[event] = entries  # the event only when a hook goes in
                doc[name] = obj
                for h, occ in missing:
                    rest = encode_ag_hook_ident(name, event, t_g["matcher"] if grouped else None, h["command"], occ)
                    rows.append(("settings-hook", f"{label} {rest}", ag_entry_fp(t_g, h)))
        if own and name in doc:
            rows.append(("settings-owner", f"{label} {encode_ag_owner(name)}", OWNER_FP["group"]))


def finish(path, doc, created, base, rows, kept, notes):
    if rows:
        write_atomic(path, doc)
    print("status\t" + (("created" if created else "merged") if rows else "current"))
    print(f"base\t{base}")
    for kind, ident, value in rows:
        print(f"row\t{kind}\t{ident}\t{value}")
    for kind, ident in kept:
        print(f"kept\t{kind}\t{ident}")
    for n in notes:
        print(f"note\t{n}")


if __name__ == "__main__":
    main()
