#!/usr/bin/env python3
"""The model-B checks of doctor.sh: read-only, nothing written anywhere.

    doctor-check.py <target-repo> <plugin-dir> <layout>

<layout> is the Claude view of skill-layout.txt (dir or per-skill). Prints one
record per line, `<P|W|F|I><TAB><message>` (pass, warn, fail, info), or
`N<TAB><check><TAB><message>` for a required check that could not run
(incomplete); doctor.sh prints and counts them. A check that cannot run says
so, never a silent pass. Paths are repo-relative; nothing is opened through a
link below the repo (leaf or parent): a linked path is a failure naming it.
Run it isolated (-E -P -B, or -I -B; doctor.sh does): it imports only plugin
files.

Checks, in order:
- the installer's records live in .repo-context/ (harness-manifest.txt,
  harness-wiring.txt, harness-retired.txt): a linked .repo-context or record
  fails, unread. A legacy root .harness-<kind>.txt fails, naming it: with no
  .repo-context/harness-manifest.txt beside it, update moves it (no stamped
  file is checked until then); beside one, it is a stray copy to remove.
- the stamp (.repo-context/harness-manifest.txt): a row counts only with a safe relative
  path and a 64-hex digest (an invalid row fails naming its line); a stamp with
  no valid row fails; every
  stamped file is hashed and counted matching, listed edited (W) or missing (F); a file reached through a link is
  not hashed (F). A tombstoned unit (harness-retired.txt) is reported retired,
  never missing. .claude/settings.json and .agents/hooks.json are merged, not
  copied: their entries are the wiring record's. A stamped file that cannot be read is incomplete. Every
  `*.template-new` under .agents, .claude, .codex (and beside the root
  AGENTS.md/CLAUDE.md) is listed once, stamped or not.
- repo-owned (.repo-context/harness-settings.txt, the installer's reader
  hp_read_repo_owned): an invalid line, or a repo-owned path that is, holds or
  lies under a stamped unit, fails; so does an unstamped .agents/skills entry
  that differs from a stamped skill only in case, or an unstamped SKILL.md that
  declares a stamped one's `name:`. A linked settings file fails, unread, and
  then no collision PASS is given.
- the Claude view against <layout>: a missing, dangling, wrong or real-copy
  view fails.
- routes.md `Replaces` lines, as skill-catalog.py parses and resolves them
  (its read_routes: comments and fenced examples skipped, operands resolved by
  declared name, folder or entry point; needs PyYAML, else incomplete): a new
  unit that is not installed fails; an old unit no longer in the stamp is a
  stale mapping (W); an old unit whose stamp digest (fork's unit_digest)
  differs from the line's baseline has drifted (W).
- .claude/settings.json, .codex/hooks.json and Antigravity's
  .agents/hooks.json, loaded strictly every run: a link (checked before the
  file is stat'ed), invalid JSON (an overflowing number included), a
  non-object or a non-object `hooks` fails; .agents/hooks.json fails on every
  error of merge-settings' validate_ag_doc (named hook, enabled, event list,
  matcher group, handler command/type/timeout), and then gets no PASS; a
  Claude or Antigravity hook command with a machine-local path fails.
  Antigravity commands run in .agents/, so ./hooks/<f> is .agents/hooks/<f>.
  A script a command runs must exist, be a regular file and not be reached
  through a link. Stamped launchers and the hook scripts a command runs must
  be executable; an edited stamped launcher, or an unstamped .sh/.py one a
  command runs, must parse (bash -n, or an in-memory compile).
- .repo-context/harness-wiring.txt: missing beside a stamp, or a settings file it names
  that cannot be read, is incomplete; a malformed row, an unknown kind, an
  unsafe path, a settings file that is not a JSON object, or an
  .agents/hooks.json row that does not decode (merge-settings'
  decode_ag_hook_ident / decode_ag_key: a missing command, bad encoding, a bad
  event token, an event name as a settings-key) or repeats another row's
  identity fails naming it; its handler rows are matched one to one
  (ms.ag_match_rows), so a repeated command is checked per occurrence; a
  settings-owner row (the file, or a named hook in it, is the installer's own
  creation) holds while that file or named hook is there, whatever was added; each
  recorded link, created file, gitignore block, settings hook and key is still
  present (a link that is gone or changed
  fails; the rest warn, since a repo may remove them on purpose).
- the bead mirror: a committed .github/workflows/bead-reference-check.yml is
  compared with `bead-mirror.py print-check` of this plugin's copy, only when
  the installed .claude/hooks/bead-mirror.py is byte-identical to it (else the
  comparison is incomplete; the repo's copy is never run); a drifted workflow
  fails; the mirror's local state beside the switch
  (<git common dir>/bead-mirror/: switch.json, background.json, digest.json,
  state.json), read as files with no git write, network or gh call, reports a
  failing, stale or held mirror (only outcome "done" is finished; a
  reservation with no outcome is in progress, a WARN after a day). Git's resolved common dir is the boundary
  (linked worktrees keep working); a link at bead-mirror/ or at a state file
  beneath it fails naming the path, and that state is not read.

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


def _load(name: str, file: Path):
    spec = importlib.util.spec_from_file_location(name, file)
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod  # dataclasses look their module up here
    spec.loader.exec_module(mod)
    return mod


fu = _load("fork_unit", HERE / "fork-unit.py")
ms = _load("merge_settings", HERE / "merge-settings.py")
sc = _load("skill_catalog", HERE.parent / "skill-catalog.py")

ROUTER = fu.ROUTER
BASELINE = re.compile(r"\(baseline ([0-9a-f]{64})\)")
WORKFLOW = ".github/workflows/bead-reference-check.yml"
STALE_AFTER = 24 * 3600  # a mirror with no background run or digest for a day is stale
DIR_LINK = "../.agents/skills"
MIRROR = ".claude/hooks/bead-mirror.py"
WIRING_KINDS = ("link", "created", "gitignore-block", "settings-hook", "settings-key", "settings-owner")
DIGEST = re.compile(r"[0-9a-f]{64}")


def out(kind: str, msg: str) -> None:
    print(f"{kind}\t{msg}")


def incomplete(check: str, msg: str) -> None:
    print(f"N\t{check}\t{msg}")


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
        if rel in ("claude/settings.json", "agents/hooks.json"):
            continue  # merged, never copied: its entries are the wiring record's
        if rel.startswith("agents/skills/"):
            sub = rel[len("agents/skills/"):]
            t = under(sub, tombs)
            if t is not None:
                retired.add(t)
                continue
            if under(sub, owned) is not None:
                continue  # a repo-owned collision, reported by check_owned
        p = T / drel
        try:
            link = linked_part(T, drel)
            present, isfile = p.exists(), p.is_file()
        except OSError as e:
            incomplete("stamp", f"{drel} cannot be inspected ({e}); not hashed")
            continue
        if link is not None:
            out("F", f"{drel}: reached through the link {link}; not hashed (doctor never follows a link out of the repo)")
            continue
        if not present:
            out("F", f"missing: {drel} (stamped; run update to restore it, or tombstone its unit in .repo-context/harness-retired.txt)")
            continue
        if not isfile:
            out("F", f"{drel}: stamped as a file, found {'a directory' if p.is_dir() else 'something else'}")
            continue
        try:
            same = sha(p) == digest
        except OSError as e:
            incomplete("stamp", f"{drel} cannot be read ({e}); not hashed")
            continue
        if same:
            match += 1
        else:
            out("W", f"edited: {drel} (differs from the stamp; update keeps it and offers {drel}.template-new on an upstream change)")
    if stamp:
        out("P", f"{match} stamped file(s) match the stamp")
    for t in sorted(retired):
        out("I", f"retired: {t} (tombstoned in .repo-context/harness-retired.txt; update never lays it again)")


CONFLICT_ROOTS = (".agents", ".claude", ".codex")
CONFLICT_FILES = ("AGENTS.md", "CLAUDE.md")


def check_conflicts(T: Path) -> None:
    """Every `*.template-new` the installer may have left under its managed
    roots (and beside the root AGENTS.md/CLAUDE.md), stamped or not: a conflict
    stays visible after a release retires its entry. No link is followed."""
    found: list[str] = []
    for f in CONFLICT_FILES:
        if os.path.lexists(T / (f + ".template-new")):
            found.append(f + ".template-new")
    for r in CONFLICT_ROOTS:
        if (T / r).is_symlink() or not (T / r).is_dir():
            continue
        for top, dirs, files in os.walk(T / r, followlinks=False):
            if Path(top) == T / ".claude":
                dirs[:] = [d for d in dirs if d != "worktrees"]  # Claude Code's own checkouts, not the harness
            for n in dirs + files:
                if n.endswith(".template-new"):
                    found.append(str((Path(top) / n).relative_to(T)))
    for rel in sorted(found):
        out("W", f"unresolved update conflict: {rel} (reconcile, then delete it)")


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


def declared_name(skill_md: Path) -> str | None:
    """The `name:` a SKILL.md declares (YAML when PyYAML is there, else the
    plain `name:` line of its frontmatter), or None."""
    block = sc._frontmatter_block(skill_md.read_text(encoding="utf-8", errors="replace"))
    try:
        import yaml
        try:
            fields = yaml.safe_load(block)
        except yaml.YAMLError:
            fields = None
        name = fields.get("name") if isinstance(fields, dict) else None
        return name if isinstance(name, str) else None
    except ImportError:
        m = re.search(r"^name:[ \t]*(.*?)[ \t]*$", block, re.M)
        return m.group(1).strip("'\"") or None if m else None


def name_clashes(T: Path, AS: Path, stamp: dict[str, str], tombs: list[str]) -> int:
    """A stamped skill and an unstamped one declaring the same `name:` (the
    catalog resolves a slash call by declared name): a FAIL naming both."""
    if not AS.is_dir() or linked_part(T, ".agents/skills") is not None:
        return 0
    by_name: dict[str, list[tuple[str, bool]]] = {}
    for md in sorted(AS.glob("*/SKILL.md")):
        rel = str(md.relative_to(T))
        if linked_part(T, rel) is not None:
            continue  # a link: reported by the stamp or catalog check, never read
        srel = rel[1:]
        stamped = srel in stamp and under(md.parent.name, tombs) is None
        try:
            name = declared_name(md)
        except OSError as e:
            incomplete("name collisions", f"{rel} cannot be read ({e}); its declared name is not checked")
            continue
        if name:
            by_name.setdefault(name, []).append((rel, stamped))
    clash = 0
    for name, entries in sorted(by_name.items()):
        ours = [r for r, s in entries if s]
        theirs = [r for r, s in entries if not s]
        for o in ours:
            for t in theirs:
                out("F", f"collision: {t} declares the name `{name}` of the stamped {o}; /{name} resolves to one "
                         "of them: rename the repo skill's `name:`")
                clash += 1
    return clash


def check_owned(T: Path, AS: Path, stamp: dict[str, str], owned: list[str], tombs: list[str],
                owned_ok: bool = True) -> None:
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
    if AS.is_dir() and linked_part(T, ".agents/skills") is None:
        for e in sorted(AS.iterdir()):
            s = skills_low.get(e.name.lower())
            if e.name not in skills and s is not None and under(s, tombs) is None:
                out("F", f"collision: .agents/skills/{e.name} differs from the stamped skill {s} only in case; rename one")
                clash += 1
    clash += name_clashes(T, AS, stamp, tombs)
    if not clash and owned_ok:
        out("P", f"no repo-owned unit collides with a stamped one ({len(owned)} repo-owned)")


# --- Claude view -------------------------------------------------------------
def check_view(T: Path, AS: Path, layout: str) -> None:
    CS = T / ".claude" / "skills"
    if AS.is_symlink() or (T / ".agents").is_symlink():
        out("F", ".agents/skills is a link; it must be the repo's real skill tree")
        return
    if (T / ".claude").is_symlink():
        out("F", f".claude is a link (-> {os.readlink(T / '.claude')}); the Claude view is not checked")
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
def unit_id(unit) -> tuple[str, str]:
    """A catalog Unit (its path relative to .agents/skills) as fork-unit's
    (kind, name) for unit_digest: a playbook or principle file, else the
    skill folder it is or lies in."""
    parts = unit.rel.split("/")
    if sc.UNIT_FILE.fullmatch(unit.rel):
        return parts[1], parts[2].removesuffix(".md")
    return "skill", parts[0]


def check_routes(T: Path, AS: Path, stamp: dict[str, str], owned: list[str]) -> None:
    rel = f".agents/skills/{ROUTER}/routes.md"
    routes = AS / ROUTER / "routes.md"
    if linked_part(T, rel):
        out("F", f"{rel} is reached through the link {linked_part(T, rel)}; not read")
        return
    if not routes.is_file():
        out("I", "routes.md absent: no Replaces mapping to check")
        return
    try:
        import yaml  # noqa: F401  (the catalog's skill loader needs PyYAML)
    except ImportError:
        if any(line.startswith("- Replaces") for line in fu.read_lines(routes)):
            incomplete("routes.md Replaces", "routes.md Replaces lines not checked: skill-catalog.py needs PyYAML "
                       "for python3 to resolve them (pip install pyyaml)")
        return
    sc.contain(T, owned)
    skills = sc.load_skills(AS)
    _, replacements, _ = sc.read_routes(AS, T, skills)
    for r in replacements:
        where = f"{rel}:{r.lineno}"
        if not r.new_resolves:
            out("F", f"{where}: Replaces `{r.old}` with `{r.new}`, but {r.new} is not installed "
                     f"(.agents/skills/{r.new_unit.rel})")
        kind, name = unit_id(r.old_unit)
        exact, prefix = fu.unit_stamp_paths(kind, name)
        if not any(p == exact or p.startswith(prefix) for p in stamp):
            out("W", f"stale mapping {where}: `{r.old}` is no longer in the stamp (the release dropped it); the line can go")
            continue
        base = BASELINE.search(fu.read_lines(routes)[r.lineno - 1]).group(1)
        now = fu.unit_digest(stamp, kind, name)
        if now != base:
            out("W", f"drift {where}: `{r.old}` changed upstream since the fork (baseline {base[:12]}, stamp now {now[:12]}); "
                     f"review `{r.new}` against the new `{r.old}`, then update the baseline")
    if replacements:
        out("I", f"routes.md: {len(replacements)} Replaces line(s) checked")


# --- hook settings and launchers ---------------------------------------------
SETTINGS_FILES = (".claude/settings.json", ".codex/hooks.json", ".agents/hooks.json")
MACHINE_PATH = re.compile(r"/home/|/Users/|/data/codes")
AG_EVENTS = ms.AG_FLAT_EVENTS | ms.AG_GROUPED_EVENTS


def hook_commands(doc: dict, label: str | None = None) -> list[str]:
    """Every hook `command` string of a parsed settings document."""
    cmds: list[str] = []
    if label == ms.AG_LABEL:
        for obj in doc.values():
            for ev, entries in (obj.items() if isinstance(obj, dict) else []):
                if ev not in AG_EVENTS or not isinstance(entries, list):
                    continue
                for e in entries:
                    hs = ((e.get("hooks") if isinstance(e, dict) and isinstance(e.get("hooks"), list) else [])
                          if ev in ms.AG_GROUPED_EVENTS else [e])
                    cmds += [h["command"] for h in hs if isinstance(h, dict) and isinstance(h.get("command"), str)]
        return cmds
    hooks = doc.get("hooks")
    for groups in (hooks.values() if isinstance(hooks, dict) else []):
        for g in groups if isinstance(groups, list) else []:
            for h in (g.get("hooks") if isinstance(g, dict) and isinstance(g.get("hooks"), list) else []):
                if isinstance(h, dict) and isinstance(h.get("command"), str):
                    cmds.append(h["command"])
    return cmds


def check_settings(T: Path) -> dict[str, object]:
    """Load each present hook settings file strictly (merge-settings' loader:
    no duplicate member, no NaN), every run. Returns label -> the parsed
    object, or None when it is a link, malformed or unreadable (reported here);
    an absent file is left out."""
    docs: dict[str, object] = {}
    for label in SETTINGS_FILES:
        p = T / label
        try:
            link = linked_part(T, label)
            if link is not None:
                out("F", f"{label} is reached through the link {link}; not read (doctor never follows a link)")
                docs[label] = None
                continue
            present, isfile = os.path.lexists(p), p.is_file()
        except OSError as e:
            incomplete("hook settings", f"{label} cannot be inspected ({e}); not checked")
            docs[label] = None
            continue
        if not present:
            if label == ".claude/settings.json":
                out("W", ".claude/settings.json absent: Claude Code hooks are not wired (run update)")
            continue
        if not isfile:
            out("F", f"{label} is not a regular file; not read")
            docs[label] = None
            continue
        doc = load_json(p)
        if isinstance(doc, ValueError) or (not isinstance(doc, Exception) and not isinstance(doc, dict)):
            out("F", f"{label} is malformed ({doc if isinstance(doc, ValueError) else 'not a JSON object'}): "
                     "its hooks cannot load; repair it, then run update")
            docs[label] = None
            continue
        if isinstance(doc, Exception):
            incomplete("hook settings", f"{label} cannot be read ({doc}); not checked")
            docs[label] = None
            continue
        if label == ms.AG_LABEL:
            errs = ms.validate_ag_doc(doc)
            for err in errs:
                out("F", f"{label}: {err}; repair it, then run update")
            if errs:
                docs[label] = None  # never a PASS on a malformed file
                continue
        elif "hooks" in doc and not isinstance(doc["hooks"], dict):
            out("F", f"{label}: \"hooks\" is {json.dumps(doc['hooks'])[:40]}, not an object: no hook in it loads; "
                     "repair it, then run update")
        docs[label] = doc
    c = docs.get(".claude/settings.json")
    if isinstance(c, dict):
        bad = [cmd for cmd in hook_commands(c) if MACHINE_PATH.search(cmd)]
        for cmd in bad:
            out("F", f".claude/settings.json: hook command {cmd!r} contains a machine-local absolute path")
        if not bad:
            out("P", ".claude/settings.json hook commands are portable ($CLAUDE_PROJECT_DIR / relative)")
        ekm = c.get("extraKnownMarketplaces")
        if not (isinstance(ekm, dict) and "mvp-harness" in ekm):
            out("W", ".claude/settings.json lacks extraKnownMarketplaces.mvp-harness (run update)")
    a = docs.get(ms.AG_LABEL)
    if isinstance(a, dict):
        bad = [cmd for cmd in hook_commands(a, ms.AG_LABEL) if MACHINE_PATH.search(cmd)]
        for cmd in bad:
            out("F", f"{ms.AG_LABEL}: hook command {cmd!r} contains a machine-local absolute path")
        if not bad:
            out("P", f"{ms.AG_LABEL} hook commands are portable (relative to .agents/)")
    return docs


def parse_error(p: Path) -> str | None:
    """Why <p> (a .sh or .py launcher) does not parse, or None. Syntax only:
    `bash -n` with no rc file and a bare environment; Python is compiled in
    memory (nothing imported, no bytecode written)."""
    if p.suffix == ".py":
        try:
            compile(p.read_bytes(), str(p), "exec", dont_inherit=True)
        except (SyntaxError, ValueError) as e:
            return f"{type(e).__name__}: {e}"
        return None
    r = subprocess.run(["bash", "--norc", "--noprofile", "-n", str(p)], capture_output=True, text=True,
                       env={"PATH": os.environ.get("PATH", "/usr/bin:/bin")}, stdin=subprocess.DEVNULL, cwd="/")
    if r.returncode == 0:
        return None
    lines = r.stderr.replace(str(p) + ": ", "").strip().splitlines()
    return lines[-1] if lines else f"bash -n exit {r.returncode}"


def check_hooks(T: Path, stamp: dict[str, str], docs: dict[str, object]) -> None:
    """Stamped launchers and the hook scripts a settings command runs must be
    executable; a script a settings command runs must exist; an edited stamped
    launcher must still parse. Other files in the hooks folders (sourced
    helpers) are not checked."""
    want: dict[str, str] = {}
    runs: dict[str, tuple[str, str]] = {}  # script -> (settings file, the first command running it)
    for rel in stamp:
        if rel.startswith(("claude/hooks/", "codex/hooks/", "agents/hooks/")) and rel.endswith((".sh", ".py")):
            want[dotted(rel)] = "stamped"
    for label, doc in docs.items():
        if isinstance(doc, dict):
            base = ".agents" if label == ms.AG_LABEL else None
            for cmd in hook_commands(doc, label):
                for ref in sorted(ms.script_runs(cmd, base_dir=base)):
                    want.setdefault(ref, f"run by {label}")
                    runs.setdefault(ref, (label, cmd))
    for ref, (label, cmd) in sorted(runs.items()):
        try:
            link = linked_part(T, ref)
            if link is not None:
                if want[ref] != "stamped":  # a stamped one is named by the stamp check
                    out("F", f"{label}: hook command {cmd!r} runs {ref}, reached through the link {link}; "
                             "not checked (doctor never follows a link)")
                continue
            if not os.path.lexists(T / ref):
                out("F", f"{label}: hook command {cmd!r} runs {ref}, which does not exist: the hook fails at run time")
            elif not (T / ref).is_file():
                out("F", f"{label}: hook command {cmd!r} runs {ref}, which is not a regular file")
        except OSError as e:
            incomplete("hooks", f"{ref} cannot be inspected ({e}); not checked")
    for hd in (".claude/hooks", ".codex/hooks", ".agents/hooks"):
        try:
            link = linked_part(T, hd)
        except OSError:
            continue  # reported per file below
        if link is not None:
            out("F", f"{hd} is reached through the link {link}; its hooks are not checked")
    for drel in sorted(want):
        p = T / drel
        try:
            if linked_part(T, drel) is not None or not p.is_file():
                continue  # a link is reported above or by the stamp; a gone file by the stamp or wiring
            mode = p.stat().st_mode
        except OSError as e:
            if want[drel] != "stamped":  # a stamped one is already named by the stamp check
                incomplete("hooks", f"{drel} cannot be inspected ({e}); not checked")
            continue
        if not mode & 0o111:
            out("F", f"not executable: {drel} (chmod +x)")
        srel = drel[1:] if drel.startswith(".") else drel
        if p.suffix not in (".sh", ".py"):
            continue
        try:
            stamped = srel in stamp
            check = sha(p) != stamp[srel] if stamped else True  # edited, or unstamped and run
            why = parse_error(p) if check else None
        except OSError as e:
            incomplete("hooks", f"{drel} cannot be read ({e}); not parsed")
            continue
        if why:
            out("F", f"{drel} {'was edited and no longer parses' if stamped else 'does not parse'} ({why}): "
                     "the hook fails at run time")


# --- wiring ------------------------------------------------------------------
def load_json(p: Path):
    try:
        return ms.load(str(p))
    except (OSError, ValueError) as exc:
        return exc


def check_wiring(T: Path, stamped: bool, docs: dict[str, object]) -> None:
    WREL = fu.state_rel("wiring")
    W = T / WREL
    wlink = linked_part(T, WREL)
    if wlink is not None:
        out("F", f"{WREL} is reached through the link {wlink} (-> {os.readlink(T / wlink)}); not read")
        return
    if not W.is_file():
        if stamped:
            incomplete("wiring record", f"no {WREL} beside the stamp: what the installer wired outside the stamp "
                       "is not checked (run update)")
        else:
            out("W", f"no {WREL}: what the installer wired outside the stamp cannot be checked (run update)")
        return
    docs = dict(docs)  # check_settings' parsed documents (None: reported there)
    bad = good = 0
    ag_rows: list[tuple[str, str]] = []
    seen_ag_rows: set[tuple[str, str]] = set()
    try:
        rows = fu.read_lines(W)
    except OSError as e:
        incomplete("wiring record", f"{WREL} cannot be read ({e}); what the installer wired is not checked")
        return
    for n, line in enumerate(rows, 1):
        if not line.strip() or line.startswith("#"):
            continue
        r = line.split("\t")
        at = f"{WREL}:{n}"
        if len(r) != 3 or not r[1] or not r[2]:
            out("F", f"{at}: malformed row {line!r} (want <kind><TAB><path><TAB><value>)")
            bad += 1
            continue
        if r[0] not in WIRING_KINDS:
            out("F", f"{at}: unknown wiring kind {r[0]!r}")
            bad += 1
            continue
        kind, path, val = r[0], r[1], r[2]
        event, _, cmd = path.partition(" ")[2].partition(" ")
        if (kind != "link" and not re.fullmatch(r"[0-9a-f]{64}", val)) \
                or (kind == "settings-hook" and not (event.strip() and cmd.strip())) \
                or (kind == "settings-key" and not path.partition(" ")[2].strip()) \
                or (kind == "gitignore-block" and path != "-"):
            out("F", f"{at}: malformed {kind} row {line!r}")
            bad += 1
            continue
        if kind in ("settings-hook", "settings-key", "settings-owner"):
            label, _, rest = path.partition(" ")
            if label not in SETTINGS_FILES or (kind == "settings-owner" and label != ms.AG_LABEL):
                out("F", f"{at}: wiring row {kind} names an unknown settings file: {label!r}")
                bad += 1
                continue
            if label == ms.AG_LABEL:
                try:
                    if kind == "settings-key":
                        ms.decode_ag_key(rest)
                    elif kind == "settings-owner":
                        ms.validate_ag_owner(rest, val)
                    else:
                        ms.decode_ag_hook_ident(rest)
                except ValueError as e:
                    out("F", f"{at}: malformed {kind} row {line!r} ({e})")
                    bad += 1
                    continue
                if (kind, path) in seen_ag_rows:
                    out("F", f"{at}: duplicate {kind} row {line!r} (an identity is recorded once)")
                    bad += 1
                    continue
                seen_ag_rows.add((kind, path))
            if label not in docs:
                incomplete("wiring record", f"wiring: {label} is absent, so its settings rows are not checked")
                docs[label] = None
            doc = docs[label]
            if doc is None:
                bad += 1
                continue
            if label == ms.AG_LABEL and kind == "settings-hook":
                ag_rows.append((rest, val))  # matched together, one to one, below
                continue
            state = settings_state(doc, kind, rest, val, label)
            if state == "ok":
                good += 1
            else:
                out("W", f"wiring: {kind} {rest} in {label} {state}")
                bad += 1
            continue
        if kind == "gitignore-block":
            gi = T / ".gitignore"
            if gi.is_symlink():
                out("F", f".gitignore is a link (-> {os.readlink(gi)}); its harness block is not read")
                bad += 1
                continue
            try:
                lines = gi.read_text(encoding="utf-8", errors="replace").split("\n") if gi.is_file() else []
            except OSError as e:
                incomplete("wiring record", f"wiring: .gitignore cannot be read ({e}); its harness block is not checked")
                bad += 1
                continue
            marker = "# --- mvp-plugin (added by /mvp-plugin:adopt) ---"
            if marker not in lines:
                out("W", "wiring: the .gitignore harness block is gone")
                bad += 1
                continue
            # The block is the installer's fixed lines from the marker; a rule
            # the repo appended right after it is not part of it, so any
            # contiguous prefix (up to the first blank line) may match.
            i = lines.index(marker)
            j = i
            while j < len(lines) and lines[j] != "":
                j += 1
            fps = {hashlib.sha256(json.dumps(lines[i:k], sort_keys=True, separators=(",", ":")).encode()).hexdigest()
                   for k in range(i + 1, j + 1)}
            if val in fps:
                good += 1
            else:
                out("W", "wiring: the .gitignore harness block was edited since the installer added it")
                bad += 1
            continue
        if unsafe(path):
            out("F", f"{at}: wiring row {kind} {path!r} is not a repository-relative path")
            bad += 1
            continue
        p = T / path
        try:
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
                else:
                    try:
                        same = sha(p) == val
                    except OSError as e:
                        incomplete("wiring record", f"wiring: {path} cannot be read ({e}); not hashed")
                        bad += 1
                        continue
                    if not same:
                        out("W", f"wiring: {path} changed since the installer wrote it")
                        bad += 1
                    else:
                        good += 1
        except OSError as e:   # an entry on the way that cannot be inspected: not absent, not checked
            incomplete("wiring record", f"wiring: {path} cannot be inspected ({e}); not checked")
            bad += 1
    # .agents/hooks.json handlers: each answers at most one row, so a command
    # the template repeats is checked per occurrence.
    if ag_rows:
        for (rest, _), (state, _g, _h) in zip(ag_rows, ms.ag_match_rows(docs[ms.AG_LABEL], ag_rows)):
            if state == "ok":
                good += 1
                continue
            why = ("was edited since the installer added it" if state == "edited"
                   else "is gone (removed by the repo? update keeps it removed)")
            out("W", f"wiring: settings-hook {ms.describe_ag_ident(rest)} in {ms.AG_LABEL} {why}")
            bad += 1
    out("P" if not bad else "I", f"wiring record: {good} entr{'y' if good == 1 else 'ies'} present as recorded"
        + (f", {bad} not (above)" if bad else ""))


def settings_state(doc, kind: str, rest: str, want: str, label: str = "") -> str:
    if not isinstance(doc, dict):
        return "cannot be checked (the file is not a JSON object)"
    if label == ms.AG_LABEL:
        if kind == "settings-key":
            name, key = ms.decode_ag_key(rest)
            obj = doc.get(name)
            if not isinstance(obj, dict) or key not in obj:
                return "is gone"
            return "ok" if ms.fp(obj[key]) == want else "was edited since the installer added it"
        if kind == "settings-owner":
            name = ms.decode_ag_owner(rest)
            return "ok" if name is None or name in doc else "is gone"
        raise ValueError("settings-hook rows of .agents/hooks.json are matched by ms.ag_match_rows")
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
    installed = T / MIRROR
    check = "workflow comparison"
    if linked_part(T, WORKFLOW):
        out("F", f"{WORKFLOW} is reached through the link {linked_part(T, WORKFLOW)}; not compared")
    elif not os.path.lexists(wf):
        out("I", f"bead mirror: no {WORKFLOW} (the project has not opted in to the pull-request check)")
    elif not cmd.is_file():
        incomplete(check, f"bead mirror: cannot compare {WORKFLOW}: this plugin has no {cmd.relative_to(plugin)}")
    elif linked_part(T, MIRROR):
        out("F", f"{MIRROR} is reached through the link {linked_part(T, MIRROR)}; not read, so {WORKFLOW} is not compared")
    elif not installed.is_file() or installed.read_bytes() != cmd.read_bytes():
        incomplete(check, f"bead mirror: {WORKFLOW} not compared: installed bead-mirror.py differs from the plugin's"
                   f"{' (it is absent)' if not installed.is_file() else ''}; run `install-check` from the installed "
                   "command to compare (`python3 .claude/hooks/bead-mirror.py install-check`)")
    else:
        r = subprocess.run([sys.executable, "-I", "-B", str(cmd), "print-check"], capture_output=True,
                           cwd="/", stdin=subprocess.DEVNULL, timeout=60)
        if r.returncode != 0 or not r.stdout:
            incomplete(check, f"bead mirror: cannot compare {WORKFLOW}: `bead-mirror.py print-check` failed (exit {r.returncode})")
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
    # Git's common dir is the boundary (a linked worktree's lies outside the
    # repo); nothing at or beneath bead-mirror/ is read through a link.
    if md.is_symlink():
        out("F", f"bead mirror: {md} is a link (-> {os.readlink(md)}); its state is not read")
        return
    linked = [n for n in ("switch.json", "background.json", "digest.json", "state.json") if (md / n).is_symlink()]
    if linked:
        for n in linked:
            out("F", f"bead mirror: {md / n} is a link (-> {os.readlink(md / n)}); the mirror state is not read")
        return
    if not (md / "switch.json").is_file():
        out("I", "bead mirror: not enabled in this clone (no switch.json in the git common dir)")
        return
    src = f"read from {md}/ (background.json, digest.json, state.json; no network)"
    problems = 0
    now = time.time()
    bg = read_json(md / "background.json")
    if os.path.lexists(md / "background.json") and not isinstance(bg, dict):
        out("W", f"bead mirror: {md / 'background.json'} cannot be read — {src}")
        problems += 1
    started = parse_iso(bg.get("started")) if isinstance(bg, dict) else None
    outcome = bg.get("outcome") if isinstance(bg, dict) else None
    if isinstance(outcome, str) and outcome != "done":
        extra = f" (exit {bg['exit']})" if isinstance(bg.get("exit"), int) else ""
        out("W", f"bead mirror failing: the last background run ended {outcome}{extra}; log: {md / 'log'} — {src}")
        problems += 1
    pending = isinstance(bg, dict) and outcome is None and started is not None
    if pending:
        # The reservation the mirror writes before its worker starts: not finished.
        when = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(started))
        if time.time() - started > STALE_AFTER:
            out("W", f"bead mirror: a background run started {when}, over a day ago, never finished — {src}")
            problems += 1
        else:
            out("I", f"bead mirror: a background run is in progress (started {when}) — {src}")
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
    if not problems and outcome == "done":
        out("P", f"bead mirror: last run finished, recent, nothing held — {src}")
    elif not problems and not pending:
        out("I", f"bead mirror: no finished background run recorded; recent digest, nothing held — {src}")


def read_json(p: Path):
    if p.is_symlink():
        return None  # never opened through a link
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


def valid_stamp(p: Path) -> dict[str, str]:
    """The stamp's rows with a safe relative path and a 64-hex digest (the
    installer's hp_is_digest); every other non-comment row fails, named."""
    rows: dict[str, str] = {}
    for n, line in enumerate(fu.read_lines(p), 1):
        if not line.strip() or line.startswith("#"):
            continue
        path, tab, digest = line.partition("\t")
        if not tab or unsafe(path) or not DIGEST.fullmatch(digest):
            out("F", f"{fu.state_rel('manifest')}:{n}: invalid stamp row {line!r} (want <relative path><TAB><64-hex sha256>); not counted")
            continue
        rows[path] = digest
    return rows


# --- main --------------------------------------------------------------------
def main(target: str, plugin: str, layout: str) -> int:
    T, P = Path(target), Path(plugin)
    AS = T / ".agents" / "skills"
    SREL, RREL, PREL = fu.state_rel("manifest"), fu.state_rel("retired"), fu.state_rel("pending")
    STAMP = T / SREL
    SETTINGS = T / ".repo-context" / "harness-settings.txt"
    slink_stamp = linked_part(T, SREL)
    stamp_ok = slink_stamp is None and STAMP.is_file()
    legacy = fu.legacy_state(T)
    plink = linked_part(T, PREL)
    if plink is not None:
        out("F", f"{PREL} is reached through the link {plink} (-> {os.readlink(T / plink)}); not read")
    elif os.path.lexists(T / PREL) and not (T / PREL).is_file():
        out("F", f"{PREL} is not a regular file; move or remove it")
    tombs: list[str] = []
    rlink = linked_part(T, RREL)
    if rlink is not None:
        out("F", f"{RREL} is reached through the link {rlink} (-> {os.readlink(T / rlink)}); not read, "
                 "so no unit counts as retired")
    else:
        tombs = fu.tombstones(T / RREL)
    owned: list[str] = []
    owned_ok = True
    slink = linked_part(T, ".repo-context/harness-settings.txt")
    if slink is not None:
        out("F", f".repo-context/harness-settings.txt is reached through the link {slink} (-> {os.readlink(T / slink)}); "
                 "not read, so the repo-owned collision check did not run")
        owned_ok = False
    elif SETTINGS.is_file():
        try:
            owned = fu.repo_owned(SETTINGS)
        except fu.Refuse as e:
            out("F", f".repo-context/harness-settings.txt: {e}; the repo-owned checks use no entries")
    else:
        out("W", ".repo-context/harness-settings.txt absent: no repo-owned units known (run update)")
    stamp: dict[str, str] = {}
    if slink_stamp is not None:
        out("F", f"{SREL} is reached through the link {slink_stamp} (-> {os.readlink(T / slink_stamp)}); "
                 "not read, so no stamped file can be checked")
    elif not stamp_ok and fu.legacy_rel("manifest") in legacy:
        out("F", f"legacy root harness record(s) {', '.join(legacy)} and no {SREL}: run update, which moves "
                 "them into .repo-context/; no stamped file is checked until then")
    elif not stamp_ok:
        out("F", f"no {SREL}: adopt has not run here, so no stamped file can be checked (run adopt)")
    else:
        stamp = valid_stamp(STAMP)
        if not stamp:
            out("F", f"{SREL} holds no `<path><TAB><sha256>` entry: no stamped file can be checked (run update)")
        check_stamp(T, stamp, tombs, owned)
    if legacy and (stamp_ok or fu.legacy_rel("manifest") not in legacy):
        out("F", f"stray legacy root harness record(s) {', '.join(legacy)}: the records now live in .repo-context/; "
                 "run update to move each one that has no .repo-context/ copy, and delete a root copy that has one "
                 "(after merging any entries it alone holds)")
    check_conflicts(T)
    check_owned(T, AS, stamp, owned, tombs, owned_ok)
    check_view(T, AS, layout)
    if stamp:
        check_routes(T, AS, stamp, owned)
    docs = check_settings(T)
    check_hooks(T, stamp, docs)
    check_wiring(T, stamp_ok, docs)
    check_mirror(T, P)
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 4:
        print(__doc__, file=sys.stderr)
        raise SystemExit(2)
    raise SystemExit(main(*sys.argv[1:]))
