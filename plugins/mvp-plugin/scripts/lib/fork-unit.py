#!/usr/bin/env python3
"""Fork a shipped unit into a repo-owned variant under a new name.

    fork-unit.py <target-repo> <template-dir> <layout> <unit> <new>

<unit> is a shipped skill (its name), or a playbook or principle (its bare name,
`playbooks/<n>.md`, `principles/<n>.md` or `principle-<n>`); <new> is a bare
kebab-case name of the same kind. <layout> is the Claude view of
skill-layout.txt (dir or per-skill).

Preflight, before anything is written, refuses: the workshop (the installer's
own detector, hp_is_workshop in common.sh); an invalid `repo-owned` line; a linked .agents,
.agents/skills, .claude, .repo-context or written record; a legacy root
.harness-<kind>.txt record (update moves it into .repo-context/ first); a unit that is not stamped, is
tombstoned or already replaced; a link inside the unit; and a <new> already used
anywhere in its namespace (case-insensitively): .agents/skills entries (the
repo's unstamped units too), a real .claude/skills entry, the stamp, the
incoming payload, tombstones, `repo-owned` entries, `routes.md` operands and,
for a skill, ~/.claude/skills on this machine.

Then the unit is copied into a fresh sibling staging folder with its companions
(a playbook's or principle's `<old>/` folder), and rewritten: a skill's
frontmatter `name` becomes <new> and its description gains the prefix
"Use instead of `<old>` in this repository. "; a playbook's or principle's own
`<old>/` references read `<new>/`. The staged copy is compared with the source
line by line, and every difference must be exactly one of those rewrites (so a
local edit survives and nothing else changes); file sets, types and modes must
match. Only then is it renamed into place and the old entry point withdrawn:
tombstoned in .repo-context/harness-retired.txt, its files deleted, the Claude view updated;
then `repo-owned` <new> goes to .repo-context/harness-settings.txt and
`- Replaces `<old>` with `<new>` (baseline <sha256>)` to mvp-mode/routes.md (a
skill operand is written `<name>/SKILL.md` when its bare name would read as a
principle, `principle-*`; operand_id reads both forms as the skill).

The baseline is unit_digest(): the sha256 of the unit's stamp lines
(`<path>\\t<sha256>\\n`, byte-sorted) as .repo-context/harness-manifest.txt
holds them at fork
time. Each record is rewritten through a fresh sibling temporary file renamed
over it, keeping its mode.
"""
from __future__ import annotations

import hashlib
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
NAME = re.compile(r"[a-z0-9][a-z0-9-]*")
KINDS = ("playbooks", "principles")
ROUTER = "mvp-mode"


class Refuse(Exception):
    pass


# The installer's records, in .repo-context/ (state_rel); releases up to 1.1 kept
# them in the repo root (legacy_rel), and update moves them.
STATE_KINDS = ("manifest", "wiring", "retired", "pending")


def state_rel(kind: str) -> str:
    return f".repo-context/harness-{kind}.txt"


def legacy_rel(kind: str) -> str:
    return f".harness-{kind}.txt"


def legacy_state(t: Path) -> list[str]:
    """The legacy root records present in <t> (a link counts), repo-relative."""
    return [legacy_rel(k) for k in STATE_KINDS if os.path.lexists(t / legacy_rel(k))]


def prefix_text(old_label: str) -> str:
    return f"Use instead of `{old_label}` in this repository. "


# --- records -----------------------------------------------------------------
def read_lines(p: Path) -> list[str]:
    if not p.exists():
        return []
    # Split on "\n" only: str.splitlines also splits on U+2028 and the like,
    # which a wiring row's command may hold.
    with open(p, encoding="utf-8", errors="replace", newline="") as fh:
        lines = fh.read().split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    return [line[:-1] if line.endswith("\r") else line for line in lines]


def stamp_entries(stamp: Path) -> dict[str, str]:
    out = {}
    for line in read_lines(stamp):
        if not line or line.startswith("#") or "\t" not in line:
            continue
        path, digest = line.split("\t", 1)
        out[path] = digest
    return out


def unit_stamp_paths(kind: str, name: str) -> tuple[str, str]:
    """(exact entry, folder prefix) of a unit's files in the stamp (dot-less)."""
    if kind == "skill":
        return "", f"agents/skills/{name}/"
    base = f"agents/skills/{ROUTER}/{kind}/{name}"
    return base + ".md", base + "/"


def unit_digest(stamp: dict[str, str], kind: str, name: str) -> str:
    exact, prefix = unit_stamp_paths(kind, name)
    lines = sorted(
        f"{p}\t{d}\n" for p, d in stamp.items() if p == exact or p.startswith(prefix)
    )
    return hashlib.sha256("".join(lines).encode()).hexdigest()


def tombstones(retired: Path) -> list[str]:
    out = []
    for t in read_lines(retired):
        t = t.rstrip("\r").rstrip("/")
        if not t or t.startswith("#") or t.startswith("/") or ".." in t:
            continue
        out.append(t)
    return out


def shell(script: str, *args) -> subprocess.CompletedProcess:
    """Run <script> with bash, $1 = this lib folder, $2... = args."""
    return subprocess.run(["bash", "-c", script, "_", str(HERE), *map(str, args)],
                          capture_output=True, text=True)


def repo_owned(settings: Path) -> list[str]:
    """The `repo-owned` paths under the installer's own rules
    (hp_read_repo_owned, repo-owned.sh), without a trailing `/`. Raises Refuse
    on an invalid line."""
    r = shell('. "$1/common.sh"; . "$1/repo-owned.sh"; hp_read_repo_owned "$2" || exit 1; '
              'for p in "${HP_REPO_OWNED[@]}"; do printf "%s\\0" "$p"; done', settings)
    if r.returncode != 0:
        raise Refuse(f"{settings.name}: {r.stderr.strip() or 'cannot read the repo-owned lines'}")
    return [p.rstrip("/") for p in r.stdout.split("\0") if p]


def skill_operand(name: str) -> str:
    """A skill as a `Replaces` operand the catalog reads as that skill: the bare
    name, or `<name>/SKILL.md` when the bare form would read as a principle."""
    return f"{name}/SKILL.md" if name.startswith("principle-") else name


REPLACES = re.compile(r"^- Replaces `([^`]+)` with `([^`]+)`")


def operand_id(op: str) -> tuple[str, str]:
    """A `Replaces` operand as (kind, lower-case name)."""
    op = op.strip().rstrip("/")
    for pre in (".agents/skills/", ".claude/skills/"):
        if op.startswith(pre):
            op = op[len(pre):]
    if op.startswith(ROUTER + "/"):
        op = op[len(ROUTER) + 1:]
    if "/" not in op and op.startswith("principle-"):
        return "principles", op[len("principle-"):].lower()
    parts = op.split("/")
    if parts[0] in KINDS and len(parts) >= 2:
        return parts[0], parts[1].removesuffix(".md").lower()
    if len(parts) == 2 and parts[1] == "SKILL.md":
        op = parts[0]
    return "skill", op.split("/")[0].lower()


def write_atomic(path: Path, text: str) -> None:
    try:
        mode = stat.S_IMODE(path.stat().st_mode)
    except FileNotFoundError:
        umask = os.umask(0)
        os.umask(umask)
        mode = 0o666 & ~umask
    path.parent.mkdir(parents=True, exist_ok=True)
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


def append_lines(path: Path, header: str, lines: list[str]) -> None:
    text = path.read_text(encoding="utf-8") if path.exists() else header
    if text and not text.endswith("\n"):
        text += "\n"
    write_atomic(path, text + "".join(line + "\n" for line in lines))


# --- rewrites ----------------------------------------------------------------
def frontmatter_span(lines: list[str]) -> tuple[int, int] | None:
    """(first, last) line indexes inside the leading --- block."""
    if not lines or lines[0].rstrip("\r\n") != "---":
        return None
    for i in range(1, len(lines)):
        if lines[i].rstrip("\r\n") == "---":
            return 1, i
    return None


def described(line: str, prefix: str) -> str | None:
    """The description line with the prefix inserted, or None if unsupported."""
    head = "description: "
    if not line.startswith(head):
        return None
    val = line[len(head):]
    if not val.strip():
        return None
    if val[0] in "\"'":
        return head + val[0] + prefix + val[1:]
    if val[0] in ">|&*!%@`[{#-?:,":
        return None
    return head + prefix + val


def rewrite_skill_md(text: str, new: str, prefix: str) -> str:
    lines = text.splitlines(keepends=True)
    span = frontmatter_span(lines)
    if span is None:
        raise Refuse("SKILL.md has no frontmatter")
    names = [i for i in range(*span) if lines[i].startswith("name:")]
    descs = [i for i in range(*span) if lines[i].startswith("description:")]
    if len(names) != 1 or len(descs) != 1:
        raise Refuse("SKILL.md frontmatter needs exactly one name and one description line")
    eol = lines[names[0]][len(lines[names[0]].rstrip("\r\n")):]
    lines[names[0]] = f"name: {new}{eol}"
    d = described(lines[descs[0]], prefix)
    if d is None:
        raise Refuse("SKILL.md description is not a one-line plain or quoted scalar; fork it by hand")
    lines[descs[0]] = d
    return "".join(lines)


def companion_sub(old: str, new: str):
    pat = re.compile(r"(?<![A-Za-z0-9_.-])" + re.escape(old) + "/")
    return lambda s: pat.sub(new + "/", s)


# --- verify ------------------------------------------------------------------
def tree(root: Path) -> dict[str, os.stat_result]:
    out = {"": root.lstat()}
    if root.is_dir():
        for dirpath, dirnames, filenames in os.walk(root):
            for n in dirnames + filenames:
                p = Path(dirpath) / n
                out[str(p.relative_to(root))] = p.lstat()
    return out


def verify(pairs, kind, old, new, prefix) -> list[str]:
    """pairs: [(source path, staged path)] of unit roots. Every difference
    must be one allowed rewrite."""
    problems = []
    sub = companion_sub(old, new)
    seen_name = seen_desc = 0
    for src, dst in pairs:
        a, b = tree(src), tree(dst)
        if set(a) != set(b):
            problems.append(f"{dst}: file set differs from {src}")
            continue
        for rel, sa in a.items():
            sb = b[rel]
            if stat.S_IFMT(sa.st_mode) != stat.S_IFMT(sb.st_mode) or stat.S_IMODE(sa.st_mode) != stat.S_IMODE(sb.st_mode):
                problems.append(f"{dst}/{rel}: type or mode differs")
                continue
            if not stat.S_ISREG(sa.st_mode):
                continue
            fa, fb = (src / rel if rel else src), (dst / rel if rel else dst)
            ba, bb = fa.read_bytes(), fb.read_bytes()
            if ba == bb:
                continue
            try:
                la = ba.decode("utf-8").splitlines(keepends=True)
                lb = bb.decode("utf-8").splitlines(keepends=True)
            except UnicodeDecodeError:
                problems.append(f"{fb}: binary file changed")
                continue
            if len(la) != len(lb):
                problems.append(f"{fb}: line count changed")
                continue
            span = frontmatter_span(la) if kind == "skill" and fa.name == "SKILL.md" and rel == "SKILL.md" else None
            for i, (x, y) in enumerate(zip(la, lb)):
                if x == y:
                    continue
                in_fm = span is not None and span[0] <= i < span[1]
                eol = x[len(x.rstrip("\r\n")):]
                if in_fm and x.startswith("name:") and y == f"name: {new}{eol}":
                    seen_name += 1
                elif in_fm and x.startswith("description:") and y == described(x, prefix):
                    seen_desc += 1
                elif kind != "skill" and y == sub(x):
                    pass
                else:
                    problems.append(f"{fb}:{i + 1}: change is not an allowed rewrite")
    if kind == "skill" and (seen_name, seen_desc) != (1, 1):
        problems.append(f"expected one name and one description rewrite, saw {seen_name} and {seen_desc}")
    return problems


def copy_unit(src: Path, dst: Path) -> None:
    if src.is_dir():
        shutil.copytree(src, dst, symlinks=True, copy_function=shutil.copy2)
    else:
        shutil.copy2(src, dst)


def text_files(root: Path):
    if root.is_file():
        yield root
    else:
        for p in sorted(root.rglob("*")):
            if p.is_file() and not p.is_symlink():
                yield p


# --- main --------------------------------------------------------------------
def is_workshop(t: Path) -> str | None:
    """The installer's own detector (hp_is_workshop, common.sh): None outside the
    workshop, else its message (empty unless it names a reason, such as a linked
    .gitmodules)."""
    r = shell('. "$1/common.sh"; hp_is_workshop "$2"', t)
    return r.stderr.strip() if r.returncode == 0 else None


def resolve_unit(AS: Path, unit: str) -> tuple[str, str]:
    u = unit.strip().rstrip("/")
    for pre in (".agents/skills/", ".claude/skills/"):
        if u.startswith(pre):
            u = u[len(pre):]
    if u.startswith(ROUTER + "/"):
        u = u[len(ROUTER) + 1:]
    if "/" not in u and u.startswith("principle-") and (AS / ROUTER / "principles" / (u[10:] + ".md")).is_file():
        return "principles", u[10:]
    parts = u.split("/")
    if len(parts) == 2 and parts[0] in KINDS and parts[1].endswith(".md"):
        return parts[0], parts[1][:-3]
    if len(parts) == 1 and NAME.fullmatch(u):
        if (AS / u).is_dir() and not (AS / u).is_symlink():
            return "skill", u
        for k in KINDS:
            if (AS / ROUTER / k / (u + ".md")).is_file():
                return k, u
    raise Refuse(f"{unit}: no installed skill, playbook or principle by that name")


def main(argv: list[str]) -> int:
    target, tpl, layout, unit, new = argv
    T = Path(target)
    AS = T / ".agents" / "skills"
    CS = T / ".claude" / "skills"
    STAMP, RETIRED = T / state_rel("manifest"), T / state_rel("retired")
    SETTINGS = T / ".repo-context" / "harness-settings.txt"
    ROUTES = AS / ROUTER / "routes.md"
    WIRING = T / state_rel("wiring")
    try:
        why = is_workshop(T)
        if why is not None:
            raise Refuse(why or f"{T} is the workshop: fork refuses to run here")
        for p in (T / ".agents", AS, T / ".claude", T / ".repo-context", STAMP, RETIRED, SETTINGS, ROUTES, WIRING):
            if p.is_symlink():
                raise Refuse(f"{p.relative_to(T)} is a link; fork writes only real paths in this repo")
        legacy = legacy_state(T)
        if legacy:
            raise Refuse(f"legacy root harness record(s) {', '.join(legacy)} found: run update first, "
                         "which moves them into .repo-context/")
        if not AS.is_dir():
            raise Refuse(".agents/skills not found: adopt first")
        if not STAMP.is_file():
            raise Refuse(".repo-context/harness-manifest.txt not found: adopt first")
        if not SETTINGS.is_file():
            raise Refuse(".repo-context/harness-settings.txt not found: run update first")
        if not (AS / ROUTER).is_dir() or (AS / ROUTER).is_symlink():
            raise Refuse(".agents/skills/mvp-mode (the router that reads routes.md) is not installed")
        new = new.strip().rstrip("/")
        kind, old = resolve_unit(AS, unit)
        if kind != "skill":
            m = re.fullmatch(rf"(?:{ROUTER}/)?(?:{kind}/)?([a-z0-9][a-z0-9-]*?)(?:\.md)?", new)
            new = m.group(1) if m else new
        if not NAME.fullmatch(new):
            raise Refuse(f"{new}: a new name is lower-case letters, digits and hyphens")
        if kind == "skill" and new in ("playbooks", "principles"):
            raise Refuse(f"{new}: the name of a router folder; a forked skill needs another name")
        if new == old:
            raise Refuse("the new name equals the old one")
        stamp = stamp_entries(STAMP)
        exact, prefix = unit_stamp_paths(kind, old)
        if not any(p == exact or p.startswith(prefix) for p in stamp):
            raise Refuse(f"{unit} is not a shipped unit (not in .repo-context/harness-manifest.txt); it is already the repo's own")
        if kind == "skill":
            old_rel, label = old, old
            srcs = [(AS / old, AS / new)]
            tomb_lines = [old]
            owned_lines = [new + "/"]
        else:
            base = AS / ROUTER / kind
            old_rel, label = f"{ROUTER}/{kind}/{old}.md", f"{kind}/{old}.md"
            srcs = [(base / f"{old}.md", base / f"{new}.md")]
            if (base / old).is_dir() or (base / old).is_symlink():
                srcs.append((base / old, base / new))
            tomb_lines = [f"{ROUTER}/{kind}/{old}.md", f"{ROUTER}/{kind}/{old}"]
            owned_lines = [f"{ROUTER}/{kind}/{new}.md"] + ([f"{ROUTER}/{kind}/{new}/"] if len(srcs) > 1 else [])
        tombs = tombstones(RETIRED)
        for t in tombs:
            if old_rel == t or old_rel.startswith(t + "/"):
                raise Refuse(f"{unit} is tombstoned in .repo-context/harness-retired.txt")
        routes = read_lines(ROUTES)
        ids = []
        for line in routes:
            m = REPLACES.match(line)
            if m:
                ids.append((operand_id(m.group(1)), operand_id(m.group(2))))
        if any(o == (kind, old.lower()) for o, _ in ids):
            raise Refuse(f"{unit} is already replaced in routes.md")
        # Links: never follow one out of the repo.
        for src, _ in srcs:
            if src.is_symlink():
                raise Refuse(f"{src.relative_to(T)} is a link")
            if src.is_dir():
                for p in src.rglob("*"):
                    if p.is_symlink():
                        raise Refuse(f"{p.relative_to(T)} is a link; a forked unit must hold no links")
        # Destination namespace, case-insensitively.
        nl = new.lower()
        clash = []

        def names(d: Path) -> list[str]:
            return [e.name for e in d.iterdir()] if d.is_dir() and not d.is_symlink() else []

        if kind == "skill":
            if any(n.lower() == nl for n in names(AS)):
                clash.append(f".agents/skills/{new} (an entry of that name exists)")
            if CS.is_dir() and not CS.is_symlink() and any(
                n.lower() == nl and not (CS / n).is_symlink() for n in names(CS)
            ):
                clash.append(f".claude/skills/{new} (a real entry)")
            stamped = {p.split("/")[2].lower() for p in stamp if p.startswith("agents/skills/") and p.count("/") >= 3}
            if nl in stamped:
                clash.append(f"{new} (a stamped skill)")
            if any(n.lower() == nl for n in names(Path(tpl) / "agents" / "skills")):
                clash.append(f"{new} (a skill in the incoming payload)")
            home = Path(os.environ.get("HOME", "~")).expanduser() / ".claude" / "skills"
            if any(n.lower() == nl for n in names(home)):
                clash.append(f"~/.claude/skills/{new} (a user skill on this machine shadows it)")
            dest_rel = new
        else:
            d = AS / ROUTER / kind
            if any(n.lower() in (nl, nl + ".md") for n in names(d)):
                clash.append(f".agents/skills/{ROUTER}/{kind}/{new}(.md) (exists)")
            pre = f"agents/skills/{ROUTER}/{kind}/"
            if any(p.startswith(pre) and p[len(pre):].split("/")[0].removesuffix(".md").lower() == nl for p in stamp):
                clash.append(f"{kind}/{new} (stamped)")
            if any(n.lower() in (nl, nl + ".md") for n in names(Path(tpl) / "agents" / "skills" / ROUTER / kind)):
                clash.append(f"{kind}/{new} (in the incoming payload)")
            dest_rel = f"{ROUTER}/{kind}/{new}"
        for t in tombs:
            tl = t.lower()
            if tl.removesuffix(".md") == dest_rel.lower() or tl.startswith(dest_rel.lower() + "/") or dest_rel.lower().startswith(tl + "/"):
                clash.append(f"{t} (tombstoned)")
        for o in repo_owned(SETTINGS):
            ol = o.lower().removesuffix(".md")
            if ol == dest_rel.lower() or ol.startswith(dest_rel.lower() + "/") or dest_rel.lower().startswith(ol + "/"):
                clash.append(f"{o} (repo-owned in harness-settings.txt)")
        for o, n in ids:
            if (kind, nl) in (o, n):
                clash.append(f"{new} (named by a Replaces line in routes.md)")
        if kind == "skill" and layout == "per-skill" and CS.is_symlink():
            raise Refuse(".claude/skills is a link but the layout is per-skill; run update first")
        if kind == "skill" and layout == "per-skill" and (CS / old).exists() and not (CS / old).is_symlink():
            raise Refuse(f".claude/skills/{old} is a real entry; run update first")
        if clash:
            raise Refuse(f"{new} is taken: " + "; ".join(dict.fromkeys(clash)))
        pre_text = prefix_text(label if kind != "skill" else old)
        if kind == "skill":
            md = AS / old / "SKILL.md"
            if not md.is_file():
                raise Refuse(f".agents/skills/{old}/SKILL.md not found")
            rewrite_skill_md(md.read_text(encoding="utf-8"), new, pre_text)  # refuses unsupported forms
    except Refuse as e:
        print(f"harness FAIL: fork refused; nothing was changed: {e}", file=sys.stderr)
        return 1

    # --- stage, rewrite, verify ------------------------------------------------
    parent = srcs[0][1].parent
    stage = Path(tempfile.mkdtemp(prefix=f".{new}.fork.", dir=parent))
    try:
        staged = []
        for src, dst in srcs:
            s = stage / dst.name
            copy_unit(src, s)
            staged.append((src, s, dst))
        if kind == "skill":
            md = stage / new / "SKILL.md"
            mode = stat.S_IMODE(md.stat().st_mode)
            md.write_text(rewrite_skill_md(md.read_text(encoding="utf-8"), new, pre_text), encoding="utf-8")
            os.chmod(md, mode)
        else:
            sub = companion_sub(old, new)
            for _, s, _ in staged:
                for f in text_files(s):
                    try:
                        text = f.read_bytes().decode("utf-8")
                    except UnicodeDecodeError:
                        continue
                    out = sub(text)
                    if out != text:
                        mode = stat.S_IMODE(f.stat().st_mode)
                        f.write_bytes(out.encode("utf-8"))
                        os.chmod(f, mode)
        problems = verify([(src, s) for src, s, _ in staged], kind, old, new, pre_text)
        if problems:
            print("harness FAIL: fork refused; the staged copy differs from the source beyond the rewrites:", file=sys.stderr)
            for p in problems:
                print(f"  - {p}", file=sys.stderr)
            return 1
        for _, s, dst in staged:
            if os.path.lexists(dst):
                print(f"harness FAIL: {dst} appeared during the fork; nothing published", file=sys.stderr)
                return 1
        for _, s, dst in staged:
            os.rename(s, dst)
    finally:
        shutil.rmtree(stage, ignore_errors=True)
    print(f"  OK   {', '.join(str(d.relative_to(T)) for _, _, d in staged)} (copy of {unit}, verified)")

    # --- withdraw the old entry point -----------------------------------------
    have = set(tombs)
    append_lines(RETIRED, "# units this repo withdrew (paths relative to .agents/skills); update never lays them again\n",
                 [t for t in tomb_lines if t not in have])
    for src, _ in srcs:
        if src.is_dir():
            shutil.rmtree(src)
        else:
            src.unlink()
    print(f"  OK   {old_rel} tombstoned and removed")
    if kind == "skill" and layout == "per-skill":
        view = lambda n: f"../../.agents/skills/{n}"  # noqa: E731
        CS.mkdir(parents=True, exist_ok=True)
        if (CS / old).is_symlink() and os.readlink(CS / old) == view(old):
            (CS / old).unlink()
        if not os.path.lexists(CS / new):
            os.symlink(view(new), CS / new)
        rows = [r for r in read_lines(WIRING) if r.split("\t")[:2] not in (["link", f".claude/skills/{old}"], ["link", f".claude/skills/{new}"])]
        rows.append(f"link\t.claude/skills/{new}\t{view(new)}")
        write_atomic(WIRING, "".join(r + "\n" for r in rows))
        print(f"  OK   Claude view: .claude/skills/{new} (was {old})")
    append_lines(SETTINGS, "", [f"repo-owned\t{o}" for o in owned_lines])
    digest = unit_digest(stamp, kind, old)
    if kind == "skill":
        line = f"- Replaces `{skill_operand(old)}` with `{skill_operand(new)}` (baseline {digest})"
    else:
        line = f"- Replaces `{kind}/{old}.md` with `{kind}/{new}.md` (baseline {digest})"
    append_lines(ROUTES, "# Routes\n\n", [line])
    print(f"  OK   routes.md: {line}")
    print(f"#### fork done: {old_rel} -> {dest_rel}{'' if kind == 'skill' else '.md'} (repo-owned; review and commit)")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 6:
        print(__doc__, file=sys.stderr)
        raise SystemExit(2)
    raise SystemExit(main(sys.argv[1:]))
