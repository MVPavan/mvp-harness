#!/usr/bin/env python3
"""Merge the template's hook entries and keys into a tool's settings file.

    merge-settings.py <settings-file> <template-file> <label> [<wiring-file>]

<label> is the repo path the wiring rows name (.claude/settings.json or
.codex/hooks.json). A missing settings file is created from an empty object
(only when something is added to it).
<wiring-file> is the repo's .harness-wiring.txt: an entry it already records
(a settings-hook or settings-key row for this label) was added by an earlier
run, so when it is absent now the repo removed it, and it is kept removed.

Adds, never replaces or removes:
- each template hook missing from the same event, matched by its command, or by
  the hook script it runs (.claude/hooks/<f> or .codex/hooks/<f>) so a changed
  launcher for the same script is not added twice; added as a group with the
  template's matcher and only the missing hooks. A script counts only where a
  simple command of the hook runs it: as the command word, or as the first operand
  of bash, sh, python3 or python, after any VAR=value words and exec. The path may
  be quoted and repo-relative or start with $VAR/, ${VAR}/ or
  $(git rev-parse --show-toplevel)/. A mention elsewhere (echo .claude/hooks/x.sh)
  is not a match;
- each top-level template key other than "hooks" that is absent, or, for an
  object-valued key, each absent sub-key (the parent is created empty when
  absent, and only the sub-keys are recorded).

Output, one line each, tab-separated:
    status  invalid|current|merged|created
    row     settings-hook|settings-key  <label> <identity>  <fingerprint>
    kept    settings-hook|settings-key  <label> <identity>   (recorded, absent, not re-added)
    note    <text>
A row's identity is "<event> <command>" for a hook and the dotted key path for a
key; its fingerprint is the sha256 of the sorted-key, whitespace-free JSON of
the added entry (a hook as a one-hook group with its matcher) or value. The file
is written only when something was added: through a temporary file created
exclusively beside it, given the existing file's mode (a new file gets the
umask default), then renamed over it; the temporary file is removed on failure.

Refused as invalid (bytes kept, manual merge): input that is not JSON, not an
object, has duplicate object members, or uses NaN/Infinity. An explicit non-object
"hooks" (null included) is left alone with a note. Stated limit: a number whose
decimal form does not round-trip through a double is rewritten in the double's
shortest form.
"""
import hashlib
import json
import os
import re
import stat
import sys
import tempfile

SCRIPT_PATH = re.compile(
    r"(?:(?:\$[A-Za-z_][A-Za-z0-9_]*|\$\{[A-Za-z_][A-Za-z0-9_]*\}"
    r"|\$\(git rev-parse --show-toplevel\))/|\./)?"
    r"(\.(?:claude|codex)/hooks/[A-Za-z0-9._-]+)")
LAUNCHERS = {"bash", "sh", "python3", "python"}
ASSIGN = re.compile(r"[A-Za-z_][A-Za-z0-9_]*=")


def shell_split(cmd):
    """Simple commands of a shell line as lists of raw words (quotes kept).

    Splits on unquoted ; & | and newline outside $(...); words on unquoted
    whitespace. Enough to find a command word, not a full shell parser."""
    cmds, words, word, quote, depth, i = [], [], "", None, 0, 0
    while i < len(cmd):
        c = cmd[i]
        if quote:
            word += c
            if c == "\\" and quote == '"' and i + 1 < len(cmd):
                word += cmd[i + 1]; i += 1
            elif c == quote:
                quote = None
        elif c in "'\"":
            word += c; quote = c
        elif c == "\\" and i + 1 < len(cmd):
            word += c + cmd[i + 1]; i += 1
        elif c == "$" and cmd[i + 1:i + 2] == "(":
            word += "$("; depth += 1; i += 1
        elif c == ")" and depth:
            word += c; depth -= 1
        elif depth:
            word += c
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
    """A word with its quote characters removed (no expansion)."""
    out, quote = "", None
    for c in word:
        if quote:
            if c == quote:
                quote = None
            else:
                out += c
        elif c in "'\"":
            quote = c
        else:
            out += c
    return out


def script_runs(cmd):
    """Hook scripts the command runs in an executable position."""
    refs = set()
    for words in shell_split(cmd):
        words = [unquote(w) for w in words]
        while words and (ASSIGN.match(words[0]) or words[0] == "exec"):
            words = words[1:]
        if words and words[0] in LAUNCHERS:
            words = [w for w in words[1:] if not w.startswith("-")]
        m = SCRIPT_PATH.fullmatch(words[0]) if words else None
        if m:
            refs.add(m.group(1))
    return refs


def fp(value):
    blob = json.dumps(value, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(blob.encode()).hexdigest()


def hook_keys(hook):
    """Identities a hook answers to: its command and the hook script it runs."""
    if isinstance(hook, dict) and isinstance(hook.get("command"), str):
        cmd = hook["command"]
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
        for line in open(wiring, encoding="utf-8", errors="replace"):
            parts = line.rstrip("\n").split("\t")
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


def load(p):
    with open(p, encoding="utf-8") as fh:
        return json.load(fh, object_pairs_hook=strict_pairs, parse_constant=no_constant)


def write_atomic(path, doc):
    """Replace path through an exclusively created sibling temporary file."""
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
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(doc, fh, indent=2, allow_nan=False)
            fh.write("\n")
        os.chmod(tmp, mode)
        os.replace(tmp, path)  # never leave a truncated settings file behind
    except BaseException:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass
        raise


def main():
    path, tpl_path, label = sys.argv[1:4]
    recorded = recorded_rows(sys.argv[4] if len(sys.argv) > 4 else None)
    created = not os.path.exists(path)
    try:
        tpl = load(tpl_path)
        doc = {} if created else load(path)
    except Exception:
        print("status\tinvalid")
        return
    if not isinstance(doc, dict):
        print("status\tinvalid")
        return
    rows, notes, kept = [], [], []

    def removed(kind, ident):
        """A recorded entry that is absent: the repo removed it; keep it removed."""
        if (kind, f"{label} {ident}") in recorded:
            kept.append((kind, f"{label} {ident}"))
            return True
        return False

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

    if rows:
        write_atomic(path, doc)
    print("status\t" + (("created" if created else "merged") if rows else "current"))
    for kind, ident, value in rows:
        print(f"row\t{kind}\t{ident}\t{value}")
    for kind, ident in kept:
        print(f"kept\t{kind}\t{ident}")
    for n in notes:
        print(f"note\t{n}")


if __name__ == "__main__":
    main()
