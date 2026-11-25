#!/usr/bin/env python3
"""Merge the template's hook entries and keys into a tool's settings file.

    merge-settings.py <settings-file> <template-file> <label> [<wiring-file>]

<label> is the repo path the wiring rows name (.claude/settings.json or
.codex/hooks.json). A missing settings file is created from an empty object.
<wiring-file> is the repo's .harness-wiring.txt: an entry it already records
(a settings-hook or settings-key row for this label) was added by an earlier
run, so when it is absent now the repo removed it, and it is kept removed.

Adds, never replaces or removes:
- each template hook missing from the same event, matched by its command, or by
  the hook script it runs (.claude/hooks/<f> or .codex/hooks/<f>) so a changed
  launcher for the same script is not added twice; added as a group with the
  template's matcher and only the missing hooks;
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
is written atomically, and only when something was added.
"""
import hashlib
import json
import os
import re
import sys

SCRIPT_REF = re.compile(r"\.(?:claude|codex)/hooks/[A-Za-z0-9._-]+")


def fp(value):
    blob = json.dumps(value, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(blob.encode()).hexdigest()


def hook_keys(hook):
    """Identities a hook answers to: its command and the hook script it runs."""
    if isinstance(hook, dict) and isinstance(hook.get("command"), str):
        cmd = hook["command"]
        return {("cmd", cmd)} | {("ref", r) for r in SCRIPT_REF.findall(cmd)}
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


def main():
    path, tpl_path, label = sys.argv[1:4]
    recorded = recorded_rows(sys.argv[4] if len(sys.argv) > 4 else None)
    created = not os.path.exists(path)
    try:
        tpl = json.load(open(tpl_path))
        doc = {} if created else json.load(open(path))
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
    hooks = doc.get("hooks")
    if t_hooks and hooks is None:
        hooks = doc["hooks"] = {}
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

    if rows or created:
        os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
        tmp = path + ".tmp"
        with open(tmp, "w") as fh:
            json.dump(doc, fh, indent=2)
            fh.write("\n")
        os.replace(tmp, path)  # never leave a truncated settings file behind
    print("status\t" + ("created" if created else "merged" if rows else "current"))
    for kind, ident, value in rows:
        print(f"row\t{kind}\t{ident}\t{value}")
    for kind, ident in kept:
        print(f"kept\t{kind}\t{ident}")
    for n in notes:
        print(f"note\t{n}")


if __name__ == "__main__":
    main()
