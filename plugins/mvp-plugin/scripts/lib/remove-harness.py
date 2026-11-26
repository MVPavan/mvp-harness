#!/usr/bin/env python3
"""Remove what the harness installed from a repo, keeping everything else.

    remove-harness.py <target-repo>

Preflight, before anything is written, refuses: the workshop (the installer's
own detector, hp_is_workshop in common.sh); a repo with no
.harness-manifest.txt; a linked .agents, .claude or .codex, a linked settings
file, or a link at or above a stamped path; a wiring destination that is not
repository-relative, holds `..` or sits below a linked folder (a view link may
itself be the link: it is unlinked, never followed); an invalid `repo-owned`
line (the installer's rules, hp_read_repo_owned in repo-owned.sh); and a
settings file that is not a JSON object (the merge's own reader decides).

Then, in order:
1. Settings: from .claude/settings.json and an edited .codex/hooks.json (one the
   stamp no longer matches; a matching one is an ordinary file, step 3) it
   removes only the hook entries and keys whose current fingerprint equals their
   settings-hook / settings-key row in .harness-wiring.txt (the merge's
   fingerprint: a hook as a one-hook group with its matcher, a key by its
   value). An entry whose fingerprint differs is kept and reported; the repo's
   own entries are never touched. A .claude/settings.json left as {} is deleted.
2. Hooks still called: every stamped .claude/hooks/ or .codex/hooks/ file a
   remaining command of a retained config names by file name is kept, however
   the command reaches it: `.claude/hooks/<name>` keeps that file; another
   spelling (`cd .claude && bash hooks/<name>`, a bare name) keeps every
   managed file of that name, since it cannot be resolved statically. Every
   stamped hook file a kept one names is kept in turn (both
   bead-mirror-session.sh launchers name bead-mirror.py); each is reported.
3. Files: every stamped file whose bytes still match the stamp is deleted
   (folders it empties go too), except user-owned paths, tombstoned units,
   declared `repo-owned` units and what lies beneath them, and the kept hooks;
   an edited one is kept and reported.
4. Wiring: the created file whose hash matches, the .gitignore block whose lines
   still fingerprint to the row; the Claude view links whose target is the
   recorded one, but a view link stays while the skills it shows remain
   (.agents/skills not empty for the dir layout, the skill folder for a
   per-skill link).
5. The stamp and the wiring record, last.

Never touched: .repo-context/, .agents/skills/mvp-mode/routes.md,
.harness-retired.txt, .beads/, repo-owned and other unstamped files.
"""
from __future__ import annotations

import hashlib
import importlib.util
import json
import os
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True  # never leave __pycache__ in the plugin
_spec = importlib.util.spec_from_file_location("merge_settings", HERE / "merge-settings.py")
ms = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(ms)

LABELS = (".claude/settings.json", ".codex/hooks.json")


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


def read_lines(p: Path) -> list[str]:
    return p.read_text(encoding="utf-8", errors="replace").splitlines() if p.is_file() else []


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


def template_owners(managed: set[str]) -> dict[str, str]:
    """Each command of the plugin's own template configs, character for
    character, mapped to the one managed hook file of its own side it names:
    such a command is known to run that file. Empty when the template is not
    beside this script (every retained command then keeps by file name)."""
    out = {}
    tpl = HERE.parent.parent / "template"
    for rel, side in (("claude/settings.json", ".claude/hooks/"), ("codex/hooks.json", ".codex/hooks/")):
        try:
            doc = json.loads((tpl / rel).read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        for c in commands(doc):
            own = {m for m in mentions(c, managed) if m.startswith(side)}
            if len(own) == 1:
                out[c] = own.pop()
    return out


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


def unsafe_rel(rel: str) -> bool:
    return not rel or rel.startswith("/") or any(x in ("", ".", "..") for x in rel.split("/"))


def strip_settings(doc: dict, label: str, rows: list[tuple[str, str, str]]):
    """Remove recorded entries whose fingerprint still matches. Returns
    (removed, kept_changed) lists of row identities."""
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


def commands(doc) -> list[str]:
    out = []
    hooks = doc.get("hooks") if isinstance(doc, dict) else None
    if isinstance(hooks, dict):
        for groups in hooks.values():
            for g in groups if isinstance(groups, list) else []:
                for h in (g.get("hooks") or []) if isinstance(g, dict) else []:
                    if isinstance(h, dict) and isinstance(h.get("command"), str):
                        out.append(h["command"])
    return out


def main(target: str) -> int:
    T = Path(target)
    STAMP, WIRING = T / ".harness-manifest.txt", T / ".harness-wiring.txt"
    try:
        why = is_workshop(T)
        if why is not None:
            raise Refuse(why or f"{T} is the workshop: --remove refuses to run here")
        if not STAMP.is_file() or STAMP.is_symlink():
            raise Refuse("no .harness-manifest.txt: nothing recorded as installed here")
        for d in (".agents", ".claude", ".codex", ".harness-wiring.txt", ".gitignore"):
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
        for t in read_lines(T / ".harness-retired.txt"):
            t = t.rstrip("\r").rstrip("/")
            if t and not t.startswith("#") and not t.startswith("/") and ".." not in t:
                tombs.append(t)
        wiring = [line.split("\t") for line in read_lines(WIRING)]
        wiring = [r for r in wiring if len(r) >= 3]
        # Every destination a wiring row lets --remove touch stays in the repo:
        # repository-relative, no `..`, no linked folder on the way; a view link
        # may itself be the link (it is unlinked, never followed).
        for r in wiring:
            if r[0] not in ("created", "link", "gitignore-block"):
                continue
            dest = ".gitignore" if r[0] == "gitignore-block" else r[1]
            if unsafe_rel(dest):
                raise Refuse(f"wiring row {r[0]} {r[1]!r} is not a repository-relative path")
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
            if label == ".codex/hooks.json" and stamp.get("codex/hooks.json") == sha(p):
                continue  # untouched copy: an ordinary stamped file (step 3)
            try:
                doc = ms.load(p)
            except Exception:
                doc = None
            if not isinstance(doc, dict):
                raise Refuse(f"{label} is not a JSON object (or has duplicate members or NaN/Infinity); fix it, then re-run")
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
        rows = [(r[0], r[1], r[2]) for r in wiring if r[0] in ("settings-hook", "settings-key") and r[1].startswith(label + " ")]
        removed, changed = strip_settings(doc, label, rows)
        for ident in changed:
            print(f"  KEPT {ident[len(label) + 1:]} in {label} (edited since the installer added it)")
            kept += 1
        p = T / label
        if label == ".claude/settings.json" and doc == {}:
            p.unlink()
            print(f"  OK   {label} removed (nothing of the repo's own was left in it)")
            continue
        if json.dumps(doc, sort_keys=True) != before:
            ms.write_atomic(str(p), doc)
        if removed:
            print(f"  OK   {label}: {len(removed)} harness entr{'y' if len(removed) == 1 else 'ies'} removed, the rest kept")
        if label == ".codex/hooks.json":
            print(f"  KEPT {label} (edited by the repo; its own entries stay)")
            kept += 1
        retained_cmds += commands(doc)

    # Hooks a retained config still calls, and what those name in turn.
    managed = {dotted(r) for r in stamp if r.startswith(("claude/hooks/", "codex/hooks/"))}
    keep = set()
    owners = template_owners(managed)
    todo = [m for c in retained_cmds for m in ({owners[c]} if c in owners else mentions(c, managed))]
    while todo:
        m = todo.pop()
        if m in keep:
            continue
        keep.add(m)
        f = T / m
        if f.is_file():
            todo += mentions(f.read_text(encoding="utf-8", errors="replace"), managed)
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
          "the overlay, routes.md, .harness-retired.txt and beads are left in place")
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
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        raise SystemExit(2)
    raise SystemExit(main(sys.argv[1]))
