#!/usr/bin/env python3
"""Remove what the harness installed from a repo, keeping everything else.

    remove-harness.py <target-repo>
    remove-harness.py --retained-hooks <target-repo> <new-manifest>

The second form writes nothing: it prints, one per line, every stamped hook
file a config the update keeps still calls (step 2's rule, below). A config
the update keeps is every present .claude/settings.json and .agents/hooks.json
(merged files, never retired), and .codex/hooks.json unless it still matches its
stamp and is absent from <new-manifest> (then it is retired with the hooks). The installer
uses it to leave a dropped hook file in place while a kept config calls it.

Preflight, before anything is written, refuses: the workshop (the installer's
own detector, hp_is_workshop in common.sh); a repo with no
.repo-context/harness-manifest.txt; a legacy root .harness-<kind>.txt record
(update moves it into .repo-context/ first); a linked .agents, .claude, .codex
or .repo-context, a linked record or settings
file, or a link at or above a stamped path; a wiring destination that is not
repository-relative, holds `..` or sits below a linked folder (a view link may
itself be the link: it is unlinked, never followed); an invalid `repo-owned`
line (the installer's rules, hp_read_repo_owned in repo-owned.sh); a settings
file that is not a regular file (a FIFO is never read) or not a JSON object
(the merge's own reader decides) or an .agents/hooks.json that fails the
merge's validate_ag_doc; and an .agents/hooks.json wiring row that does not
decode (ms.decode_ag_hook_ident / decode_ag_key / decode_ag_owner), has extra
fields or repeats another row's kind and identity, or a settings-owner row for
any other file.

Then, in order:
1. Settings: from .claude/settings.json, .agents/hooks.json and an edited
   .codex/hooks.json (one the stamp no longer matches; a matching one is an
   ordinary file, step 3) it
   removes only the hook entries and keys whose current fingerprint equals their
   settings-hook / settings-key row in .repo-context/harness-wiring.txt (the merge's
   fingerprint: a hook as a one-hook group with its matcher, a key by its
   value). An entry whose fingerprint differs is kept and reported; the repo's
   own entries are never touched. A .claude/settings.json left as {} is deleted.
   In .agents/hooks.json a grouped handler matches only inside a group of its
   recorded matcher; a matcher group or event the removal empties goes too, but
   an emptied named hook, and a file left as {}, only when a settings-owner row
   says the installer created it. Its stamp row never counts: a file the repo
   owned before adopt stays.
2. Hooks still called: every stamped .claude/hooks/, .codex/hooks/ or
   .agents/hooks/ file a
   remaining command of a retained config names by file name is kept, however
   the command reaches it: `.claude/hooks/<name>` keeps that file; another
   spelling (`cd .claude && bash hooks/<name>`, a bare name) keeps every
   managed file of that name, since it cannot be resolved statically. Every
   stamped hook file a kept one names is kept in turn (both
   bead-mirror-session.sh launchers name bead-mirror.py), and one that names
   ag-hook.py keeps every hook the adapter can run; each is reported.
   An Antigravity command that runs ag-hook.py directly, once, with a known
   operand (`ag-hook.py <name>`, .claude/hooks/<name>.sh stamped) and no shell
   syntax that could hide another call (; & | ` $( <( >( newline) keeps
   ag-hook.py and that hook, which the adapter runs; one that names ag-hook.py
   any other way (`sh -c "... ag-hook.py ..."`, a variable, a wrapper, a second
   mention) keeps ag-hook.py and every hook the adapter can run
   (AG_ADAPTER_HOOKS). A hook file is never read through a link.
3. Files: every stamped file whose bytes still match the stamp is deleted
   (folders it empties go too), except user-owned paths, tombstoned units,
   declared `repo-owned` units and what lies beneath them, and the kept hooks;
   an edited one is kept and reported.
4. Wiring: the created file whose hash matches, the .gitignore block whose lines
   still fingerprint to the row; the Claude view links whose target is the
   recorded one, but a view link stays while the skills it shows remain
   (.agents/skills not empty for the dir layout, the skill folder for a
   per-skill link).
5. The stamp and the wiring record (.repo-context/harness-manifest.txt and
   harness-wiring.txt), last.

Never touched: the rest of .repo-context/ (harness-retired.txt,
harness-settings.txt and harness-pending.txt included),
.agents/skills/mvp-mode/routes.md, .beads/, repo-owned and other unstamped files.
"""
from __future__ import annotations

import hashlib
import importlib.util
import json
import os
import re
import stat
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True  # never leave __pycache__ in the plugin
_spec = importlib.util.spec_from_file_location("merge_settings", HERE / "merge-settings.py")
ms = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(ms)

LABELS = (".claude/settings.json", ".codex/hooks.json", ".agents/hooks.json")
AG = ".agents/hooks.json"
SETTINGS_KINDS = ("settings-hook", "settings-key", "settings-owner")
AG_ADAPTER = ".agents/hooks/ag-hook.py"
# The Claude hooks .agents/hooks/ag-hook.py delegates to (its SESSION_START_HANDLERS
# and PRE_TOOL_HANDLERS): `ag-hook.py <name>` runs .claude/hooks/<name>.sh.
AG_ADAPTER_HOOKS = (".claude/hooks/bd-prime.sh", ".claude/hooks/bead-mirror-session.sh",
                    ".claude/hooks/block-dangerous-commands.sh", ".claude/hooks/block-generated-edits.sh",
                    ".claude/hooks/autopilot-branch-guard.sh")


class Refuse(Exception):
    pass


def sha(p: Path) -> str:
    return hashlib.sha256(p.read_bytes()).hexdigest()


def dotted(rel: str) -> str:
    head = rel.split("/", 1)[0]
    return "." + rel if head in ("agents", "claude", "codex", "beads") else rel


def user_owned(drel: str) -> bool:
    return (drel.startswith((".repo-context/", ".claude/project/", ".codex/project/"))
            or drel in (".agents/skills/mvp-mode/routes.md", ".harness-retired.txt"))


# The installer's records (install-harness.sh state_rel / legacy_rel).
STATE_KINDS = ("manifest", "wiring", "retired", "pending")


def state_path(t: Path, kind: str) -> Path:
    return t / ".repo-context" / f"harness-{kind}.txt"


def read_lines(p: Path) -> list[str]:
    """Lines split on "\n" only (ms.read_rows: never str.splitlines, which
    also splits inside a command on U+2028 and the like)."""
    return ms.read_rows(str(p)) if p.is_file() else []


def shell(script: str, *args) -> subprocess.CompletedProcess:
    """Run <script> with bash, $1 = this lib folder, $2... = args."""
    return subprocess.run(["bash", "-c", script, "_", str(HERE), *map(str, args)],
                          capture_output=True, text=True)


def is_workshop(t: Path) -> str | None:
    """The installer's own detector (hp_is_workshop, common.sh): None outside the
    workshop, else its message (empty unless it names a reason, such as a linked
    .gitmodules)."""
    r = shell('. "$1/common.sh"; hp_is_workshop "$2"', t)
    return r.stderr.strip() if r.returncode == 0 else None


def repo_owned(settings: Path) -> list[str]:
    """The `repo-owned` paths of harness-settings.txt under the installer's own
    rules (hp_read_repo_owned, repo-owned.sh), without a trailing `/`; none
    when the file is absent. Raises Refuse on an invalid line."""
    if not os.path.lexists(settings):
        return []
    r = shell('. "$1/common.sh"; . "$1/repo-owned.sh"; hp_read_repo_owned "$2" || exit 1; '
              'for p in "${HP_REPO_OWNED[@]}"; do printf "%s\\0" "$p"; done', settings)
    if r.returncode != 0:
        raise Refuse(f"{settings.name}: {r.stderr.strip() or 'cannot read the repo-owned lines'}")
    return [p.rstrip("/") for p in r.stdout.split("\0") if p]


def mentions(text: str, managed: set[str]) -> set[str]:
    """Managed hook files <text> names, by file name: every managed file whose
    name appears as a whole word. Which copy a shell command reaches (through a
    cd, a variable, a wrapper, an alias folder or quoting) is not decided here;
    keeping an extra file is safe, deleting the one a retained command runs is
    not. The one exception is `template_owners`. Quotes and backslashes are
    dropped first, so a name the shell joins from quoted and unquoted pieces
    (`".claude/hooks/bead-mirror-"session.sh`) is still found."""
    out = set()
    joined = re.sub(r"[\"'\\]", "", text)
    for base in {m.rsplit("/", 1)[-1] for m in managed}:
        pat = r"(?<![A-Za-z0-9._-])" + re.escape(base) + r"(?![A-Za-z0-9._-])"
        if re.search(pat, text) or re.search(pat, joined):
            out |= {m for m in managed if m.rsplit("/", 1)[-1] == base}
    return out


def template_owners(managed: set[str], template_dir: Path | None = None) -> dict[str, str]:
    """Each command of the plugin's own template configs, character for
    character, mapped to the one managed hook file of its own side it names:
    such a command is known to run that file. A template config that is absent,
    reached through a link, not a regular file or invalid is skipped (its
    commands then keep by file name), and so are all of them when the template
    folder is a link, lies below one inside the plugin, or is not a folder."""
    out = {}
    plugin = HERE.parent.parent
    tpl = template_dir or plugin / "template"
    below = plugin in tpl.parents and linked_ancestor(plugin, str(tpl.relative_to(plugin)))
    if below or tpl.is_symlink() or not tpl.is_dir():
        return out
    for rel, side in (("claude/settings.json", ".claude/hooks/"), ("codex/hooks.json", ".codex/hooks/"),
                      ("agents/hooks.json", ".agents/hooks/")):
        if not readable_file(tpl, rel):
            continue  # never opened: a FIFO would hang, a link would leave the template
        try:
            doc = ms.load(tpl / rel)
        except Exception:
            continue
        if ms.validate_ag_doc(doc) if "." + rel == AG else not hooks_doc_ok(doc):
            continue
        for c in commands(doc, "." + rel):
            own = {m for m in mentions(c, managed) if m.startswith(side)}
            if len(own) == 1:
                out[c] = own.pop()
    return out


def hooks_doc_ok(doc) -> bool:
    """<doc> has the shape of a Claude or Codex hooks document: "hooks" maps each
    event to a list of groups, each holding a "hooks" list of objects."""
    if not isinstance(doc, dict) or not isinstance(doc.get("hooks", {}), dict):
        return False
    return all(isinstance(groups, list)
               and all(isinstance(g, dict) and isinstance(g.get("hooks"), list)
                       and all(isinstance(h, dict) for h in g["hooks"]) for g in groups)
               for groups in doc.get("hooks", {}).values())


def linked_ancestor(t: Path, drel: str, leaf: bool = True) -> str | None:
    """The first linked component of <drel> below <t>; the last one only when
    <leaf>."""
    p = t
    parts = drel.split("/")
    for i, part in enumerate(parts):
        p = p / part
        if (leaf or i < len(parts) - 1) and p.is_symlink():
            return str(p.relative_to(t))
    return None


AG_HIDES = re.compile(r"[;&|`\n]|\$\(|<\(|>\(")


def ag_single_hook(c: str, label: str, managed: set[str]) -> str | None:
    """The one Claude hook <c> runs through the adapter, when that is certain:
    no shell syntax that can hide another command (; & | ` $( <( >( or a
    newline), ag-hook.py named exactly once (raw and with quotes dropped), and
    that one name a direct call (not inside sh -c) with an operand <name>
    whose .claude/hooks/<name>.sh is managed. None otherwise."""
    if AG_HIDES.search(c):
        return None
    if c.count("ag-hook.py") != 1 or re.sub(r"[\"'\\]", "", c).count("ag-hook.py") != 1:
        return None
    calls = [sub for s, sub in ms.script_calls(c, ".agents" if label == AG else None, unwrap_shell=False)
             if s == AG_ADAPTER]
    if len(calls) != 1 or not calls[0]:
        return None
    hook = f".claude/hooks/{calls[0]}.sh"
    return hook if hook in managed else None


def readable_file(t: Path, rel: str) -> bool:
    """<rel> is a regular file below <t> reached through no link (lstat: a
    FIFO, socket, device or folder is not)."""
    if linked_ancestor(t, rel):
        return False
    try:
        return stat.S_ISREG(os.lstat(t / rel).st_mode)
    except OSError:
        return False


def retained_hook_files(target: Path, retained_cmds: list[tuple[str, str]], managed: set[str],
                        template_dir: Path | None = None, unresolved: bool = False) -> set[str]:
    """Managed hook files a retained command still calls, and what those name
    in turn. <retained_cmds> is (config label, command) pairs. <unresolved>: a
    retained config could not be inspected (linked, not a regular file,
    unreadable or invalid), so every managed hook file is kept."""
    owners = template_owners(managed, template_dir)
    todo: list[str] = sorted(managed) if unresolved else []
    for label, c in retained_cmds:
        named = mentions(c, managed)
        todo += [owners[c]] if c in owners else sorted(named)
        if owners.get(c) != AG_ADAPTER and AG_ADAPTER not in named:
            continue
        hook = ag_single_hook(c, label, managed)
        if hook:
            todo += [AG_ADAPTER, hook]
        else:  # reached some other way, or more than once: keep everything the adapter can run
            todo += [AG_ADAPTER] + [h for h in AG_ADAPTER_HOOKS if h in managed]
    keep: set[str] = set()
    while todo:
        m = todo.pop()
        if m in keep or m not in managed:
            continue
        keep.add(m)
        if not readable_file(target, m):
            continue  # never read through a link, nor a FIFO or folder
        try:
            text = (target / m).read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        named = mentions(text, managed)
        todo += named
        if AG_ADAPTER in named and m != AG_ADAPTER:
            # A wrapper's call is not resolved to one operand: keep all it can run,
            # whether or not a direct command already kept the adapter.
            todo += [h for h in AG_ADAPTER_HOOKS if h in managed]
    return keep


def unsafe_rel(rel: str) -> bool:
    return not rel or rel.startswith("/") or any(x in ("", ".", "..") for x in rel.split("/"))


def _drop(lst: list, item) -> None:
    """Remove <item> itself (not an equal one) from <lst>."""
    del lst[next(i for i, x in enumerate(lst) if x is item)]


def strip_ag(doc: dict, label: str, rows: list[tuple[str, str, str]]):
    """strip_settings for Antigravity's named hook objects: identities are
    ms.encode_ag_hook_ident and ms.encode_ag_key; handlers are matched one to
    one (ms.ag_match_rows), a grouped one only in a group of its matcher. A named
    hook it empties goes only when a settings-owner row records it as created."""
    removed, changed = [], []
    hook_rows = []
    own_groups = {ms.decode_ag_owner(ident[len(label) + 1:]) for kind, ident, _ in rows if kind == "settings-owner"}
    for kind, ident, want in rows:
        rest = ident[len(label) + 1:]
        if kind == "settings-owner":
            continue
        if kind == "settings-key":
            name, ev = ms.decode_ag_key(rest)
            obj = doc.get(name)
            if not isinstance(obj, dict) or ev not in obj:
                continue
            if ms.fp(obj[ev]) == want:
                del obj[ev]
                removed.append(ident)
                if not obj and name in own_groups:
                    del doc[name]
            else:
                changed.append(ident)
        else:
            hook_rows.append((ident, rest, want))
    results = ms.ag_match_rows(doc, [(rest, want) for _, rest, want in hook_rows])
    for (ident, rest, _), (state, group, h) in zip(hook_rows, results):
        if state == "edited":
            changed.append(ident)
            continue
        if state != "ok":
            continue
        name, ev, matcher, _cmd, _occ = ms.decode_ag_hook_ident(rest)
        obj = doc[name]
        entries = obj[ev]
        if group is None:
            _drop(entries, h)
        else:
            _drop(group["hooks"], h)
            if not group["hooks"]:
                _drop(entries, group)
        removed.append(ident)
        if not entries:
            del obj[ev]
            if not obj and name in own_groups:
                del doc[name]
    return removed, changed


def strip_settings(doc: dict, label: str, rows: list[tuple[str, str, str]]):
    """Remove recorded entries whose fingerprint still matches. Returns
    (removed, kept_changed) lists of row identities."""
    if label == AG:
        return strip_ag(doc, label, rows)
    removed, changed = [], []
    hooks = doc.get("hooks") if isinstance(doc.get("hooks"), dict) else None
    for kind, ident, want in rows:
        rest = ident[len(label) + 1:]
        if kind == "settings-hook":
            event, _, cmd = rest.partition(" ")
            groups = hooks.get(event) if hooks else None
            if not isinstance(groups, list):
                continue
            found = hit = False
            for g in groups:
                if not isinstance(g, dict) or not isinstance(g.get("hooks"), list):
                    continue
                for h in list(g["hooks"]):
                    if ms.hook_ident(h) != cmd:
                        continue
                    found = True
                    if ms.fp({**g, "hooks": [h]}) == want:
                        g["hooks"].remove(h)
                        hit = True
                        break
                if hit:
                    break
            if hit:
                removed.append(ident)
                emptied = [g for g in groups if isinstance(g, dict) and g.get("hooks") == []]
                for g in emptied:
                    groups.remove(g)
                if not groups:
                    del hooks[event]
            elif found:
                changed.append(ident)
        else:
            parts = rest.split(".", 1)
            parent = doc
            if len(parts) == 2:
                parent = doc.get(parts[0])
                if not isinstance(parent, dict):
                    continue
            key = parts[-1]
            if key not in parent:
                continue
            if ms.fp(parent[key]) == want:
                del parent[key]
                removed.append(ident)
                if len(parts) == 2 and not parent:
                    del doc[parts[0]]
            else:
                changed.append(ident)
    if hooks is not None and not hooks and removed:
        del doc["hooks"]
    return removed, changed


def commands(doc, label: str | None = None) -> list[str]:
    out = []
    if label == AG:
        for obj in doc.values() if isinstance(doc, dict) else []:
            for ev, entries in obj.items() if isinstance(obj, dict) else []:
                if ev not in ms.AG_FLAT_EVENTS | ms.AG_GROUPED_EVENTS or not isinstance(entries, list):
                    continue
                for e in entries:
                    hs = (e["hooks"] if isinstance(e, dict) and isinstance(e.get("hooks"), list) else []) \
                        if ev in ms.AG_GROUPED_EVENTS else [e]
                    out += [h["command"] for h in hs if isinstance(h, dict) and isinstance(h.get("command"), str)]
        return out
    hooks = doc.get("hooks") if isinstance(doc, dict) else None
    if isinstance(hooks, dict):
        for groups in hooks.values():
            for g in groups if isinstance(groups, list) else []:
                for h in g["hooks"] if isinstance(g, dict) and isinstance(g.get("hooks"), list) else []:
                    if isinstance(h, dict) and isinstance(h.get("command"), str):
                        out.append(h["command"])
    return out


def main(target: str) -> int:
    T = Path(target)
    STAMP, WIRING = state_path(T, "manifest"), state_path(T, "wiring")
    try:
        why = is_workshop(T)
        if why is not None:
            raise Refuse(why or f"{T} is the workshop: --remove refuses to run here")
        if (T / ".repo-context").is_symlink():
            raise Refuse(".repo-context is a link; --remove follows no link out of the repo")
        legacy = [f".harness-{k}.txt" for k in STATE_KINDS if os.path.lexists(T / f".harness-{k}.txt")]
        if legacy:
            raise Refuse(f"legacy root harness record(s) {', '.join(legacy)} found: run update first, "
                         "which moves them into .repo-context/")
        if not STAMP.is_file() or STAMP.is_symlink():
            raise Refuse("no .repo-context/harness-manifest.txt: nothing recorded as installed here")
        for d in (".agents", ".claude", ".codex", ".repo-context/harness-wiring.txt",
                  ".repo-context/harness-retired.txt", ".gitignore"):
            if (T / d).is_symlink():
                raise Refuse(f"{d} is a link; --remove follows no link out of the repo")
        stamp = {}
        for line in read_lines(STAMP):
            if not line or line.startswith("#") or "\t" not in line:
                continue
            rel, digest = line.split("\t", 1)
            if rel.startswith("/") or ".." in rel.split("/"):
                print(f"  WARN manifest path skipped (unsafe: {rel})")
                continue
            stamp[rel] = digest
            bad = linked_ancestor(T, dotted(rel))
            if bad:
                raise Refuse(f"{bad} is a link (it holds or is the stamped {dotted(rel)})")
        tombs = []
        for t in read_lines(state_path(T, "retired")):
            t = t.rstrip("\r").rstrip("/")
            if t and not t.startswith("#") and not t.startswith("/") and ".." not in t:
                tombs.append(t)
        wiring = [line.split("\t") for line in read_lines(WIRING)]
        # Every .agents/hooks.json row must decode (ms.decode_ag_hook_ident /
        # decode_ag_key) and be the only one of its identity (the installer
        # replaces a row, never repeats it): else refused, never dropped.
        seen_ag_rows: set[tuple[str, str]] = set()
        for r in wiring:
            if r[0] not in SETTINGS_KINDS or (r[0] != "settings-owner" and (len(r) < 2 or r[1].split(" ", 1)[0] != AG)):
                continue
            try:
                if len(r) != 3 or not re.fullmatch(r"[0-9a-f]{64}", r[2]):
                    raise ValueError("want <kind><TAB><identity><TAB><sha256>")
                rest = r[1][len(AG) + 1:]
                if r[0] == "settings-owner":
                    if not r[1].startswith(AG + " "):
                        raise ValueError(f"only {AG} has settings-owner rows")
                    ms.validate_ag_owner(rest, r[2])
                elif r[0] == "settings-key":
                    ms.decode_ag_key(rest)
                else:
                    ms.decode_ag_hook_ident(rest)
            except ValueError as e:
                raise Refuse(f"wiring row {r[0]} {r[1:2]} is malformed ({e}); repair .repo-context/harness-wiring.txt")
            if (r[0], r[1]) in seen_ag_rows:
                raise Refuse(f"duplicate wiring row {r[0]} {r[1]!r}; repair .repo-context/harness-wiring.txt")
            seen_ag_rows.add((r[0], r[1]))
        wiring = [r for r in wiring if len(r) >= 3]
        # Every destination a wiring row lets --remove touch stays in the repo:
        # repository-relative, no `..`, no linked folder on the way; a view link
        # may itself be the link (it is unlinked, never followed). A `created` row
        # may only name the file the installer actually creates (never protected
        # `.repo-context/` or user-owned files).
        created_allow = {".agents/plugins/marketplace.json"}
        for r in wiring:
            if r[0] not in ("created", "link", "gitignore-block"):
                continue
            dest = ".gitignore" if r[0] == "gitignore-block" else r[1]
            if unsafe_rel(dest):
                raise Refuse(f"wiring row {r[0]} {r[1]!r} is not a repository-relative path")
            if dest == ".repo-context" or dest.startswith(".repo-context/") or user_owned(dest):
                raise Refuse(f"wiring row {r[0]} {dest!r} targets protected repo-owned path; repair .repo-context/harness-wiring.txt")
            if r[0] == "created" and dest not in created_allow:
                raise Refuse(f"wiring row created {dest!r} is not an installer-created path; repair .repo-context/harness-wiring.txt")
            bad = linked_ancestor(T, dest, leaf=r[0] != "link")
            if bad:
                raise Refuse(f"{bad} is a link (on the way to the recorded {dest}); --remove follows no link")
        owned = repo_owned(T / ".repo-context" / "harness-settings.txt")
        # Settings plan.
        docs = {}
        for label in LABELS:
            p = T / label
            if not os.path.lexists(p):
                continue
            if p.is_symlink():
                raise Refuse(f"{label} is a link; --remove writes no file through a link")
            if not stat.S_ISREG(os.lstat(p).st_mode):
                raise Refuse(f"{label} is not a regular file; --remove reads and writes only regular files")
            if label == ".codex/hooks.json" and stamp.get(label[1:]) == sha(p):
                continue  # untouched copy: an ordinary stamped file (step 3)
            try:
                doc = ms.load(p)
            except Exception:
                doc = None
            if not isinstance(doc, dict):
                raise Refuse(f"{label} is not a JSON object (or has duplicate members, NaN/Infinity or an "
                             "overflowing number); fix it, then re-run")
            errs = ms.validate_ag_doc(doc) if label == AG else []
            if errs:
                raise Refuse(f"{label} is not a valid Antigravity hooks file ({'; '.join(errs[:3])}); fix it, then re-run")
            docs[label] = doc
    except Refuse as e:
        print(f"harness FAIL: --remove refused; nothing was changed: {e}", file=sys.stderr)
        return 1

    print(f"#### Removing the harness from {T}")
    kept = 0
    removed_n = 0
    retained_cmds = []
    for label, doc in docs.items():
        before = json.dumps(doc, sort_keys=True)
        rows = [(r[0], r[1], r[2]) for r in wiring if r[0] in SETTINGS_KINDS and r[1].startswith(label + " ")]
        removed, changed = strip_settings(doc, label, rows)
        for ident in changed:
            what = ident[len(label) + 1:]
            print(f"  KEPT {ms.describe_ag_ident(what) if label == AG else what} in {label} (edited since the installer added it)")
            kept += 1
        p = T / label
        own_file = any(r[0] == "settings-owner" and r[1] == f"{AG} file" for r in rows)
        if (label == ".claude/settings.json" or (label == AG and removed and own_file)) and doc == {}:
            p.unlink()
            print(f"  OK   {label} removed (nothing of the repo's own was left in it)")
            continue
        if json.dumps(doc, sort_keys=True) != before:
            ms.write_atomic(str(p), doc)
        if removed:
            print(f"  OK   {label}: {len(removed)} harness entr{'y' if len(removed) == 1 else 'ies'} removed, the rest kept")
        if label in (".codex/hooks.json", AG):
            print(f"  KEPT {label} " + ("(the repo's own entries stay)" if label == AG
                                        else "(edited by the repo; its own entries stay)"))
            kept += 1
        retained_cmds += [(label, c) for c in commands(doc, label)]

    # Hooks a retained config still calls, and what those name in turn.
    keep = retained_hook_files(T, retained_cmds, managed_hooks(stamp))
    for m in sorted(keep):
        if (T / m).is_file():
            print(f"  KEPT {m} (a remaining hook entry calls it)")
            kept += 1

    # Stamped files.
    for rel, digest in sorted(stamp.items()):
        drel = dotted(rel)
        if user_owned(drel) or drel in keep or drel in docs:
            continue
        if rel.startswith("agents/skills/"):
            sub = rel[len("agents/skills/"):]
            if any(sub == t or sub.startswith(t + "/") for t in tombs + owned):
                continue
        p = T / drel
        if not p.is_file():
            continue
        if sha(p) == digest:
            p.unlink()
            removed_n += 1
            d = p.parent
            while d != T:
                try:
                    d.rmdir()
                except OSError:
                    break
                d = d.parent
        else:
            print(f"  KEPT {drel} (edited)")
            kept += 1

    # Wiring rows other than settings.
    AS = T / ".agents" / "skills"
    for r in wiring:
        kind, path, val = r[0], r[1], r[2]
        p = T / path
        if kind == "created":
            if p.is_file() and not p.is_symlink() and sha(p) == val:
                p.unlink()
                d = p.parent
                while d != T:
                    try:
                        d.rmdir()
                    except OSError:
                        break
                    d = d.parent
                print(f"  OK   {path} removed")
            elif os.path.lexists(p):
                print(f"  KEPT {path} (changed since the installer wrote it)")
                kept += 1
        elif kind == "gitignore-block":
            gi = T / ".gitignore"
            lines = gi.read_text(encoding="utf-8").split("\n") if gi.is_file() else []
            marker = "# --- mvp-plugin (added by /mvp-plugin:adopt) ---"
            if marker not in lines:
                continue
            i = lines.index(marker)
            j = i
            while j < len(lines) and lines[j] != "":
                j += 1
            block = lines[i:j]
            if hashlib.sha256(json.dumps(block, sort_keys=True, separators=(",", ":")).encode()).hexdigest() == val:
                start = i - 1 if i > 0 and lines[i - 1] == "" else i
                rest = lines[:start] + lines[j:]
                text = "\n".join(rest)
                if text.strip() == "":
                    gi.unlink()
                else:
                    tmp_doc = text if text.endswith("\n") else text + "\n"
                    write_text_atomic(gi, tmp_doc)
                print("  OK   .gitignore harness block removed")
            else:
                print("  KEPT .gitignore harness block (edited)")
                kept += 1
    for r in wiring:
        kind, path, val = r[0], r[1], r[2]
        if kind != "link":
            continue
        p = T / path
        if not p.is_symlink() or os.readlink(p) != val:
            continue
        if path == ".claude/skills":
            if any(AS.glob("*/SKILL.md")):
                print("  KEPT .claude/skills -> ../.agents/skills (skills remain in .agents/skills)")
                kept += 1
                continue
        elif (p / "SKILL.md").exists():
            print(f"  KEPT {path} (its skill remains)")
            kept += 1
            continue
        p.unlink()
    cs = T / ".claude" / "skills"
    for d in (cs, T / ".claude", T / ".codex", AS, T / ".agents"):
        if d.is_dir() and not d.is_symlink():
            try:
                d.rmdir()
            except OSError:
                pass

    STAMP.unlink()
    if WIRING.is_file():
        WIRING.unlink()
    print(f"#### remove done: {removed_n} harness files removed, {kept} kept (listed above); "
          "the rest of .repo-context/ (harness-retired.txt and harness-settings.txt included), routes.md and beads "
          "are left in place")
    return 0


def managed_hooks(stamp) -> set[str]:
    return {dotted(r) for r in stamp if r.startswith(("claude/hooks/", "codex/hooks/", "agents/hooks/"))}


def read_stamp(p: Path) -> dict[str, str]:
    out = {}
    for line in read_lines(p):
        if line and not line.startswith("#") and "\t" in line:
            rel, digest = line.split("\t", 1)
            if not unsafe_rel(rel):
                out[rel] = digest
    return out


def retained_hooks_main(target: str, new_manifest: str) -> int:
    """--retained-hooks: the stamped hook files a config the update keeps still
    calls, one per line. Writes nothing and reads through no link. A config
    that cannot be inspected (linked, not a regular file, unreadable, invalid)
    keeps every stamped hook file."""
    T = Path(target)
    stamp = read_stamp(state_path(T, "manifest"))
    new = read_stamp(Path(new_manifest))
    managed = managed_hooks(stamp)
    cmds: list[tuple[str, str]] = []
    unresolved = False
    for label in LABELS:
        p = T / label
        if linked_ancestor(T, label):
            unresolved = True
            continue
        if not os.path.lexists(p):
            continue
        try:
            regular = stat.S_ISREG(os.lstat(p).st_mode)
        except OSError:
            regular = False
        if not regular:
            unresolved = True
            continue
        rel = label[1:]
        try:
            if label == ".codex/hooks.json" and rel in stamp and rel not in new and sha(p) == stamp[rel]:
                continue  # retired together with the hooks
            doc = ms.load(p)
        except Exception:
            doc = None
        if not isinstance(doc, dict) or (label == AG and ms.validate_ag_doc(doc)):
            unresolved = True
            continue
        cmds += [(label, c) for c in commands(doc, label)]
    for m in sorted(retained_hook_files(T, cmds, managed, unresolved=unresolved)):
        print(m)
    return 0


def write_text_atomic(path: Path, text: str) -> None:
    import stat
    import tempfile
    mode = stat.S_IMODE(path.stat().st_mode)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix="." + path.name + ".")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass
        raise


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "--retained-hooks":
        raise SystemExit(retained_hooks_main(sys.argv[2], sys.argv[3]))
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        raise SystemExit(2)
    raise SystemExit(main(sys.argv[1]))
