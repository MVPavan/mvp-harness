#!/usr/bin/env bash
# doctor.sh — verify an mvp-cos installation (strictly read-only).
#
#   CLAUDE_PROJECT_DIR=<cos-home> CLAUDE_PLUGIN_ROOT=<plugin> bash doctor.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="${CLAUDE_PLUGIN_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
TARGET_DIR="${CLAUDE_PROJECT_DIR:-}"

pass=0; warn=0; fail=0
ok()  { printf '  PASS  %s\n' "$1"; pass=$((pass + 1)); }
wrn() { printf '  WARN  %s\n' "$1"; warn=$((warn + 1)); }
bad() { printf '  FAIL  %s\n' "$1"; fail=$((fail + 1)); }

if [ -z "$TARGET_DIR" ] || [ ! -d "$TARGET_DIR" ] || [ -L "$TARGET_DIR" ]; then
  bad "CLAUDE_PROJECT_DIR is missing or not a real directory"
  exit 1
fi
TARGET_DIR="$(cd "$TARGET_DIR" && pwd)"
if [ -d "$PLUGIN_DIR" ]; then
  PLUGIN_DIR="$(cd "$PLUGIN_DIR" && pwd)"
fi

sha_of() {
  local o; o="$(sha256sum < "$1")" || return 1
  printf '%s' "${o%% *}"
}

valid_sha() {
  [[ "$1" =~ ^[0-9a-f]{64}$ ]]
}

safe_rel() {
  local c parts
  case "$1" in ""|/*|*/|*$'\n'*|*$'\r'*|*$'\t'*) return 1 ;; esac
  IFS=/ read -ra parts <<< "$1"
  for c in "${parts[@]}"; do case "$c" in ""|.|..) return 1 ;; esac; done
}

no_symlink_components() {
  local root="$1" rel="$2" cur="$1" i last parts
  IFS=/ read -ra parts <<< "$rel"
  last=$((${#parts[@]} - 1))
  for ((i = 0; i <= last; i++)); do
    cur="$cur/${parts[i]}"
    [ ! -L "$cur" ] || return 1
    if [ "$i" -lt "$last" ] && [ -e "$cur" ] && [ ! -d "$cur" ]; then
      return 1
    fi
  done
}

printf '#### mvp-cos doctor: %s (plugin %s)\n' "$TARGET_DIR" "$PLUGIN_DIR"

# 1. Manifest stamp & expected inventory check
STAMP="$TARGET_DIR/.cos/cos-manifest.txt"
PLUGIN_MAN="$PLUGIN_DIR/template/cos-manifest.txt"
if [ ! -f "$STAMP" ] || [ -L "$STAMP" ]; then
  bad "missing .cos/cos-manifest.txt (run install-cos.sh)"
else
  declare -A STAMP_SEEN=()
  total=0; matched=0; inv_bad=0
  while IFS=$'\t' read -r rel want_sha extra || [ -n "${rel:-}" ]; do
    case "$rel" in '#'*|'') continue ;; esac
    total=$((total + 1))
    if [ -n "${extra:-}" ] || ! safe_rel "$rel" || ! valid_sha "${want_sha:-}"; then
      bad "invalid entry in .cos/cos-manifest.txt: $rel"
      inv_bad=1
      continue
    fi
    if [ -n "${STAMP_SEEN[$rel]:-}" ]; then
      bad "duplicate entry in .cos/cos-manifest.txt: $rel"
      inv_bad=1
      continue
    fi
    STAMP_SEEN["$rel"]=1
    if ! no_symlink_components "$TARGET_DIR" "$rel"; then
      bad "symlink or non-dir component in stamped path: $rel"
      inv_bad=1
      continue
    fi
    f="$TARGET_DIR/$rel"
    if [ ! -f "$f" ]; then
      bad "missing stamped file: $rel"
      inv_bad=1
      continue
    fi
    got_sha="$(sha_of "$f")"
    if [ "$got_sha" = "$want_sha" ]; then
      matched=$((matched + 1))
    else
      wrn "edited: $rel (differs from installed stamp)"
    fi
    if [ -f "$f.template-new" ] || [ -L "$f.template-new" ]; then
      wrn "unresolved update conflict: $rel.template-new (merge and remove)"
    fi
  done < "$STAMP"

  if [ "$total" -eq 0 ]; then
    bad ".cos/cos-manifest.txt is empty"
    inv_bad=1
  fi
  STAMP_META="$TARGET_DIR/.cos/cos-manifest.sha256"
  if [ -e "$STAMP_META" ] || [ -L "$STAMP_META" ]; then
    if [ ! -f "$STAMP_META" ] || [ -L "$STAMP_META" ]; then
      bad ".cos/cos-manifest.sha256 is not a regular file"
      inv_bad=1
    else
      want_msha=""; want_mcnt=""; extra_m=""
      read -r want_msha want_mcnt extra_m < "$STAMP_META" || true
      if [ -n "$extra_m" ] || ! valid_sha "${want_msha:-}" || ! [[ "${want_mcnt:-}" =~ ^[0-9]+$ ]]; then
        bad "malformed .cos/cos-manifest.sha256"
        inv_bad=1
      elif [ "$(sha_of "$STAMP")" != "$want_msha" ] || [ "$total" != "$want_mcnt" ]; then
        bad ".cos/cos-manifest.sha256 mismatch against .cos/cos-manifest.txt"
        inv_bad=1
      fi
    fi
  fi
  for req in AGENTS.md CLAUDE.md cos/profile/AGENTS.md cos/profile/index.md cos/contracts.py cos/effects.py; do
    if [ -z "${STAMP_SEEN[$req]:-}" ]; then
      bad "installed stamp is missing required COS file: $req"
      inv_bad=1
    fi
  done
  if [ -f "$PLUGIN_MAN" ] && [ ! -L "$PLUGIN_MAN" ]; then
    while IFS=$'\t' read -r prel psha _ || [ -n "${prel:-}" ]; do
      case "$prel" in '#'*|'') continue ;; esac
      if [ -z "${STAMP_SEEN[$prel]:-}" ]; then
        bad "installed stamp is missing plugin inventory file: $prel"
        inv_bad=1
      fi
    done < "$PLUGIN_MAN"
  fi
  if [ "$inv_bad" -eq 0 ]; then
    ok "$matched/$total stamped file(s) match the stamp (inventory complete)"
  fi
fi

# 2. External-index isolation: ZERO COS procedures (name/content/marker, following linked dirs & files with cycle/unreadable checks)
cos_in_skills="$(python3 -B - "$TARGET_DIR" "$PLUGIN_DIR" <<'PY'
import hashlib
import os
import re
import sys
from pathlib import Path

root = Path(sys.argv[1]).resolve()
plugin_dir = Path(sys.argv[2]).resolve()

proc_names = {"intake-and-routing.md", "lead-dispatch.md"}
proc_hashes = set()
proc_when_lines = set()
when_re = re.compile(r"^when:\s*(.+)$")

for base in (root / "cos" / "profile", plugin_dir / "template" / "cos" / "profile"):
    pdir = base / "procedures"
    if pdir.is_dir():
        for p in pdir.glob("*.md"):
            proc_names.add(p.name)
            try:
                data = p.read_bytes()
            except OSError:
                continue
            proc_hashes.add(hashlib.sha256(data).hexdigest())
            for line in data.decode("utf-8", errors="replace").splitlines()[:15]:
                m = when_re.match(line.strip())
                if m:
                    proc_when_lines.add(m.group(1).strip())
    agents_md = base / "AGENTS.md"
    if agents_md.is_file():
        try:
            proc_hashes.add(hashlib.sha256(agents_md.read_bytes()).hexdigest())
        except OSError:
            pass

hits = []

def check_file(path: Path, disp: str) -> None:
    if "mvp-cos" in path.name or path.name in proc_names:
        hits.append(f"{disp} (name)")
        return
    try:
        data = path.read_bytes()
    except OSError as exc:
        hits.append(f"{disp} (unreadable: {exc.__class__.__name__})")
        return
    if hashlib.sha256(data).hexdigest() in proc_hashes:
        hits.append(f"{disp} (exact COS content match)")
        return
    if b"\x00" not in data:
        text = data.decode("utf-8", errors="replace")
        if "GENERATED BY cos.index_gen" in text:
            hits.append(f"{disp} (COS index marker)")
            return
        for line in text.splitlines()[:15]:
            m = when_re.match(line.strip())
            if m and m.group(1).strip() in proc_when_lines:
                hits.append(f"{disp} (COS procedure when-line match)")
                return

def walk_dir(dir_path: Path, disp_prefix: str, active_ancestors: set[tuple[int, int]]) -> None:
    try:
        st = os.stat(dir_path)
    except OSError as exc:
        hits.append(f"{disp_prefix} (unreadable dir: {exc.__class__.__name__})")
        return
    key = (st.st_dev, st.st_ino)
    if key in active_ancestors:
        hits.append(f"{disp_prefix} (symlink cycle)")
        return
    next_anc = active_ancestors | {key}
    try:
        entries = sorted(os.scandir(dir_path), key=lambda e: e.name)
    except OSError as exc:
        hits.append(f"{disp_prefix} (unreadable dir listing: {exc.__class__.__name__})")
        return
    for ent in entries:
        child = Path(ent.path)
        disp = f"{disp_prefix}/{ent.name}"
        if "mvp-cos" in ent.name:
            hits.append(f"{disp} (name)")
        if ent.is_symlink():
            try:
                resolved = child.resolve(strict=True)
            except OSError:
                target = os.readlink(child)
                if "cos" in target.lower():
                    hits.append(f"{disp} (dangling symlink to {target})")
                else:
                    hits.append(f"{disp} (dangling symlink)")
                continue
            if resolved.is_dir():
                walk_dir(resolved, disp, next_anc)
            elif resolved.is_file():
                check_file(resolved, disp)
        elif ent.is_dir(follow_symlinks=False):
            walk_dir(child, disp, next_anc)
        elif ent.is_file(follow_symlinks=False):
            check_file(child, disp)

seen_roots = set()
for rel in (".agents/skills", ".claude/skills"):
    entry = root / rel
    if not entry.exists() and not entry.is_symlink():
        continue
    if entry.is_symlink():
        try:
            resolved = entry.resolve(strict=True)
        except OSError:
            target = os.readlink(entry)
            hits.append(f"{rel} (dangling symlink to {target})")
            continue
    else:
        resolved = entry.resolve()
    try:
        st = os.stat(resolved)
    except OSError as exc:
        hits.append(f"{rel} (unreadable root: {exc.__class__.__name__})")
        continue
    rkey = (st.st_dev, st.st_ino)
    if rkey in seen_roots:
        continue
    seen_roots.add(rkey)
    if resolved.is_dir():
        walk_dir(resolved, rel, set())
    else:
        hits.append(f"{rel} (not a directory)")

print("\n".join(sorted(set(hits))))
PY
)"
if [ -n "$cos_in_skills" ]; then
  bad "COS procedures or unreadable links in skills directory: $cos_in_skills"
else
  ok "zero COS procedures in .agents/skills/ or .claude/skills/"
fi

# 3. External 1-line `when` index integrity (exact UTF-8 LF byte match, no CRLF normalization)
if python3 -B - "$TARGET_DIR/cos/profile" <<'PY'
import re, sys
from pathlib import Path
profile_dir = Path(sys.argv[1])
proc_dir = profile_dir / "procedures"
index_path = profile_dir / "index.md"
if not proc_dir.is_dir() or not index_path.is_file() or index_path.is_symlink():
    sys.exit(1)
when_re = re.compile(r"^when:\s*(.+)$")
header = (
    "<!-- GENERATED BY cos.index_gen — DO NOT HAND-EDIT -->\n"
    "# mvp-cos Procedure Index\n\n"
    "Load only the procedure whose `when` line matches the current task.\n\n"
)
entries = []
for p in sorted(proc_dir.glob("*.md")):
    when_val = None
    for line in p.read_text(encoding="utf-8").splitlines()[:15]:
        m = when_re.match(line.strip())
        if m:
            when_val = m.group(1).strip()
            break
    if not when_val or len(when_val) > 220 or "\r" in when_val:
        sys.exit(1)
    entries.append(f"- `{p.relative_to(profile_dir).as_posix()}`: {when_val}")
if not entries:
    sys.exit(1)
expected = (header + "\n".join(entries) + "\n").encode("utf-8")
sys.exit(0 if index_path.read_bytes() == expected else 1)
PY
then
  ok "cos/profile/index.md matches procedures byte-for-byte"
else
  bad "cos/profile/index.md is missing, CRLF-corrupted, or out of date"
fi

# 4. Private-state .gitignore hygiene check (active rules + effective git check-ignore)
GITIGNORE="$TARGET_DIR/.gitignore"
gi_missing=""
if [ ! -f "$GITIGNORE" ] || [ -L "$GITIGNORE" ]; then
  bad ".gitignore is missing or a symlink"
else
  for rule in "hub.local/" "forge-cache/" "enrollments.local.json" "policy.local.yaml" "holds.json" "quarantine.json" "attempts/" ".cos/backups/" "*.lock"; do
    if ! grep -qxF -- "$rule" "$GITIGNORE"; then
      gi_missing="${gi_missing:+$gi_missing, }$rule"
    fi
  done
  if [ -n "$gi_missing" ]; then
    bad ".gitignore is missing required private-state rule(s): $gi_missing"
  else
    _dr_wt_rc=0
    _dr_wt_out="$(git -C "$TARGET_DIR" rev-parse --is-inside-work-tree 2>&1)" || _dr_wt_rc=$?
    _dr_anc_git=0
    _dr_cur="$TARGET_DIR"
    while :; do
      if [ -e "$_dr_cur/.git" ] || [ -L "$_dr_cur/.git" ]; then
        _dr_anc_git=1
        break
      fi
      [ "$_dr_cur" = "/" ] && break
      _dr_cur="${_dr_cur%/*}"
      [ -n "$_dr_cur" ] || _dr_cur="/"
    done
    if [ "$_dr_wt_rc" -eq 0 ] && [ "$_dr_wt_out" = "true" ]; then
    gi_unignored=""
    for probe in \
      "hub.local/probe" \
      "forge-cache/probe" \
      "enrollments.local.json" \
      "enrollments.local.lock" \
      "policy.local.yaml" \
      "policy.local.lock" \
      "holds.json" \
      "holds.lock" \
      "quarantine.json" \
      "quarantine.lock" \
      "attempts/probe" \
      ".cos/backups/probe" \
      ".cos/backups/20261218T000000Z-1/backup-manifest.sha256" \
      ".cos/backups/20261218T000000Z-1/files/AGENTS.md" \
      ".cos/probe.lock" \
      "cos.lock" \
      "hub.lock" \
      "forge.lock" \
      "forge-cache.lock" \
      ".hub-sync.lock" \
      "repairs.lock" \
      "operations.lock"; do
      if ! git -C "$TARGET_DIR" check-ignore -q --no-index -- "$probe" 2>/dev/null; then
        gi_unignored="${gi_unignored:+$gi_unignored, }$probe"
      fi
    done
    vb_rc=0; visible_backups=""
    if [ -d "$TARGET_DIR/.cos/backups" ]; then
      visible_backups="$(git -C "$TARGET_DIR" ls-files --others --exclude-standard -- .cos/backups 2>&1)" || vb_rc=$?
    fi
    tp_rc=0
    tracked_priv="$(git -C "$TARGET_DIR" ls-files -- \
      hub.local forge-cache enrollments.local.json enrollments.local.lock \
      policy.local.yaml policy.local.lock holds.json holds.lock \
      quarantine.json quarantine.lock attempts .cos/backups '.cos/*.lock' \
      cos.lock hub.lock forge.lock forge-cache.lock .hub-sync.lock repairs.lock operations.lock 2>&1)" || tp_rc=$?
    if [ "$vb_rc" -ne 0 ]; then
      bad "git ls-files failed while inspecting .cos/backups (damaged Git index?): $visible_backups"
    elif [ "$tp_rc" -ne 0 ]; then
      bad "git ls-files failed while checking tracked COS private state (damaged Git index?): $tracked_priv"
    elif [ -n "$gi_unignored" ]; then
      bad "git check-ignore does NOT ignore COS private-state path(s): $gi_unignored"
    elif [ -n "$visible_backups" ]; then
      bad "actual .cos/backups files are Git-visible (unignored): $(printf '%s' "$visible_backups" | tr '\n' ' ')"
    elif [ -n "$tracked_priv" ]; then
      bad "COS private-state file(s) are tracked in Git index: $(printf '%s' "$tracked_priv" | tr '\n' ' ')"
    else
      ok ".gitignore actively excludes all COS private-state categories and backups, and none are tracked"
    fi
    elif [ "$_dr_anc_git" -eq 1 ]; then
      bad "target is inside a .git tree but git rev-parse failed (damaged repository or git config?): $_dr_wt_out"
    elif [ "$_dr_wt_rc" -ne 0 ] && [[ "$_dr_wt_out" != *"not a git repository"* ]]; then
      bad "git rev-parse failed unexpectedly: $_dr_wt_out"
    else
      ok ".gitignore contains all required COS private-state rules"
    fi
  fi
fi

# 5. Complete Python runtime verification (strictly read-only, dynamic inventory, relative imports, CWD-isolated)
# 5a. Static AST + internal absolute & relative import check ALWAYS runs (even without pydantic!)
PY_BIN="python3"
[ -x "$TARGET_DIR/.venv/bin/python" ] && PY_BIN="$TARGET_DIR/.venv/bin/python"
static_rc=0
static_msg="$(cd / && HOME=/nonexistent TMPDIR=/nonexistent "$PY_BIN" -I -B - "$TARGET_DIR" "$PLUGIN_MAN" <<'PY' 2>&1
import ast
import sys
from pathlib import Path

target = Path(sys.argv[1]).resolve()
plugin_man = Path(sys.argv[2])
expected_pkg = (target / "cos").resolve()

if not expected_pkg.is_dir() or expected_pkg.is_symlink():
    print("cos/ directory missing or symlinked")
    sys.exit(2)

py_rels: set[str] = set()
for p in expected_pkg.rglob("*.py"):
    if "__pycache__" in p.parts:
        continue
    py_rels.add(p.relative_to(target).as_posix())
if plugin_man.is_file() and not plugin_man.is_symlink():
    for line in plugin_man.read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        rel_s, _ = line.split("\t", 1)
        if rel_s.startswith("cos/") and rel_s.endswith(".py"):
            py_rels.add(rel_s)

if not py_rels:
    print("no cos Python modules found")
    sys.exit(2)

def internal_module_exists(mod_name: str) -> bool:
    parts = mod_name.split(".")
    f = target.joinpath(*parts).with_suffix(".py")
    pkg = target.joinpath(*parts) / "__init__.py"
    return (f.is_file() and not f.is_symlink()) or (pkg.is_file() and not pkg.is_symlink())

parsed_trees: dict[str, tuple[str, ast.Module]] = {}
for rel_s in sorted(py_rels):
    full = target / rel_s
    if not full.is_file() or full.is_symlink():
        print(f"missing or symlinked runtime module: {rel_s}")
        sys.exit(2)
    resolved = full.resolve()
    if not resolved.is_relative_to(expected_pkg):
        print(f"module escapes target cos package: {rel_s}")
        sys.exit(2)
    try:
        tree = ast.parse(full.read_text(encoding="utf-8"), filename=rel_s)
    except (OSError, SyntaxError, UnicodeDecodeError) as exc:
        print(f"syntax/read error in {rel_s}: {exc}")
        sys.exit(2)
    rel_parts = list(Path(rel_s).with_suffix("").parts)
    mod_name = ".".join(rel_parts[:-1] if rel_parts[-1] == "__init__" else rel_parts)
    parsed_trees[mod_name] = (rel_s, tree)

def _target_names(node: ast.AST) -> set[str]:
    names: set[str] = set()
    if isinstance(node, ast.Name):
        names.add(node.id)
    elif isinstance(node, ast.Starred):
        names.update(_target_names(node.value))
    elif isinstance(node, (ast.Tuple, ast.List)):
        for elt in node.elts:
            names.update(_target_names(elt))
    return names

def resolve_relative_base(pkg_parts: list[str], level: int) -> list[str] | None:
    # level=1 stays inside pkg_parts; level > len(pkg_parts) escapes top-level package!
    if level > len(pkg_parts):
        return None
    return pkg_parts[: len(pkg_parts) - (level - 1)]

def _tc_guard_polarity(test: ast.AST, tc_names: set[str], typing_aliases: set[str]) -> int:
    """Return +1 for TYPE_CHECKING, -1 for `not TYPE_CHECKING`, 0 otherwise."""
    if isinstance(test, ast.Name) and test.id in tc_names:
        return 1
    if (
        isinstance(test, ast.Attribute)
        and isinstance(test.value, ast.Name)
        and test.value.id in typing_aliases
        and test.attr == "TYPE_CHECKING"
    ):
        return 1
    if isinstance(test, ast.UnaryOp) and isinstance(test.op, ast.Not):
        inner = _tc_guard_polarity(test.operand, tc_names, typing_aliases)
        if inner != 0:
            return -inner
    return 0

def _collect_all_bindings_in_scope(
    stmts: list[ast.AST], *, include_global_nonlocal_writes: bool = False
) -> tuple[set[str], set[str], set[str], bool]:
    """Collect (all_bound_names, global_decls, nonlocal_decls, has_wildcard_import) within one scope.

    Includes ALL Python binding constructs: assignments, starred targets, annotations, aug-assign,
    loops, with-as, except/except*-as, walrus (:=) including in nested def defaults/decorators/
    annotations and class bases, match patterns (MatchAs/MatchStar/MatchMapping), del, imports,
    wildcard imports, def/class.
    """
    bound: set[str] = set()
    g_decls: set[str] = set()
    nl_decls: set[str] = set()
    has_star = False

    def walk_pattern(pat: ast.AST) -> None:
        if isinstance(pat, ast.MatchAs) and pat.name:
            bound.add(pat.name)
        elif isinstance(pat, ast.MatchStar) and pat.name:
            bound.add(pat.name)
        elif isinstance(pat, ast.MatchMapping) and pat.rest:
            bound.add(pat.rest)
        for child in ast.iter_child_nodes(pat):
            walk_pattern(child)

    def walk_expr_for_walrus(expr: ast.AST | None) -> None:
        if expr is None:
            return
        if isinstance(expr, ast.NamedExpr):
            bound.update(_target_names(expr.target))
        if isinstance(expr, ast.Lambda):
            for d in (*expr.args.defaults, *expr.args.kw_defaults):
                walk_expr_for_walrus(d)
            return
        for child in ast.iter_child_nodes(expr):
            walk_expr_for_walrus(child)

    def walk(node: ast.AST) -> None:
        nonlocal has_star
        if isinstance(node, ast.Global):
            g_decls.update(node.names)
            return
        if isinstance(node, ast.Nonlocal):
            nl_decls.update(node.names)
            return
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            bound.add(node.name)
            # Defaults, decorators, return/arg annotations are evaluated in the ENCLOSING scope!
            for dec in node.decorator_list:
                walk_expr_for_walrus(dec)
            for d in (*node.args.defaults, *node.args.kw_defaults):
                walk_expr_for_walrus(d)
            for a in (*node.args.posonlyargs, *node.args.args, *node.args.kwonlyargs):
                walk_expr_for_walrus(a.annotation)
            if node.args.vararg:
                walk_expr_for_walrus(node.args.vararg.annotation)
            if node.args.kwarg:
                walk_expr_for_walrus(node.args.kwarg.annotation)
            walk_expr_for_walrus(node.returns)
            return
        if isinstance(node, ast.ClassDef):
            bound.add(node.name)
            for dec in node.decorator_list:
                walk_expr_for_walrus(dec)
            for b in node.bases:
                walk_expr_for_walrus(b)
            for kw in node.keywords:
                walk_expr_for_walrus(kw.value)
            return
        if isinstance(node, ast.Lambda):
            for d in (*node.args.defaults, *node.args.kw_defaults):
                walk_expr_for_walrus(d)
            return
        if isinstance(node, ast.Assign):
            for t in node.targets:
                bound.update(_target_names(t))
        elif TYPE_ALIAS_NODE is not None and isinstance(node, TYPE_ALIAS_NODE):
            if isinstance(node.name, ast.Name):
                bound.add(node.name.id)
            return
        elif isinstance(node, ast.AnnAssign):
            bound.update(_target_names(node.target))
        elif isinstance(node, ast.AugAssign):
            bound.update(_target_names(node.target))
        elif isinstance(node, (ast.For, ast.AsyncFor)):
            bound.update(_target_names(node.target))
        elif isinstance(node, (ast.With, ast.AsyncWith)):
            for item in node.items:
                if item.optional_vars is not None:
                    bound.update(_target_names(item.optional_vars))
        elif isinstance(node, ast.ExceptHandler):
            if node.name:
                bound.add(node.name)
        elif isinstance(node, ast.NamedExpr):
            bound.update(_target_names(node.target))
        elif isinstance(node, ast.Delete):
            for t in node.targets:
                bound.update(_target_names(t))
        elif isinstance(node, ast.Import):
            for a in node.names:
                bound.add(a.asname or a.name.split(".")[0])
        elif isinstance(node, ast.ImportFrom):
            for a in node.names:
                if a.name == "*":
                    has_star = True
                else:
                    bound.add(a.asname or a.name)
        elif isinstance(node, ast.match_case):
            walk_pattern(node.pattern)
        for child in ast.iter_child_nodes(node):
            walk(child)

    for s in stmts:
        walk(s)
    if include_global_nonlocal_writes:
        return bound, g_decls, nl_decls, has_star
    return bound - g_decls - nl_decls, g_decls, nl_decls, has_star

def _collect_nested_global_and_nonlocal_writes(stmts: list[ast.AST]) -> tuple[set[str], set[str]]:
    """Find names declared `global`/`nonlocal` AND actually written/deleted inside descendant scopes."""
    globals_written: set[str] = set()
    nonlocals_written: set[str] = set()

    def scan_nested(node: ast.AST) -> None:
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            all_b, g_d, nl_d, _ = _collect_all_bindings_in_scope(node.body, include_global_nonlocal_writes=True)
            globals_written.update(all_b & g_d)
            nonlocals_written.update(all_b & nl_d)
            for child in node.body:
                scan_nested(child)
            return
        for child in ast.iter_child_nodes(node):
            scan_nested(child)

    for s in stmts:
        scan_nested(s)
    return globals_written, nonlocals_written

def _sound_scope_typing_aliases(
    stmts: list[ast.AST], *, extra_forbidden: set[str] = frozenset()
) -> tuple[set[str], set[str], dict[str, int]]:
    """Soundly determine unconditional typing aliases in one scope (module or function).

    A name `X` is a sound TYPE_CHECKING (or typing) alias ONLY IF:
    - No wildcard import (`from ... import *`) exists in this scope, AND
    - It is bound unconditionally in `stmts` via `from typing import TYPE_CHECKING as X`
      (or `import typing as Y`) — duplicate identical typing imports are allowed, AND
    - It has ZERO non-typing bindings, reassignments, starred targets, deletions, walrus
      targets (including in defaults/decorators/annotations/bases), loop/except/except*/match
      bindings, or global/nonlocal writes anywhere in this scope!
    """
    tc_candidates: set[str] = set()
    ta_candidates: set[str] = set()
    first_idx: dict[str, int] = {}
    tainted: set[str] = set(extra_forbidden)
    has_star = False

    for idx, stmt in enumerate(stmts):
        if isinstance(stmt, ast.Import):
            for a in stmt.names:
                nm = a.asname or a.name.split(".")[0]
                if a.name == "typing":
                    if nm in tc_candidates:
                        tainted.add(nm)
                    else:
                        ta_candidates.add(nm)
                        first_idx.setdefault(nm, idx)
                else:
                    tainted.add(nm)
        elif isinstance(stmt, ast.ImportFrom):
            for a in stmt.names:
                if a.name == "*":
                    has_star = True
                    continue
                nm = a.asname or a.name
                if stmt.level == 0 and stmt.module == "typing" and a.name == "TYPE_CHECKING":
                    if nm in ta_candidates:
                        tainted.add(nm)
                    else:
                        tc_candidates.add(nm)
                        first_idx.setdefault(nm, idx)
                else:
                    tainted.add(nm)
        else:
            b, _, _, s_star = _collect_all_bindings_in_scope([stmt], include_global_nonlocal_writes=True)
            tainted.update(b)
            if s_star:
                has_star = True

    if has_star:
        return set(), set(), {}
    sound_tc = tc_candidates - tainted
    sound_ta = ta_candidates - tainted
    return sound_tc, sound_ta, first_idx

TRY_NODES = (ast.Try, ast.TryStar) if hasattr(ast, "TryStar") else (ast.Try,)
TYPE_ALIAS_NODE = getattr(ast, "TypeAlias", None)

def _module_mutates_type_checking_attr(tree: ast.AST) -> bool:
    """Return True if any AST node in the module writes/deletes `.TYPE_CHECKING` (or dynamic setattr/delattr)."""
    for node in ast.walk(tree):
        if isinstance(node, ast.Attribute) and node.attr == "TYPE_CHECKING" and isinstance(node.ctx, (ast.Store, ast.Del)):
            return True
        if isinstance(node, ast.Subscript) and isinstance(node.ctx, (ast.Store, ast.Del)):
            sl = node.slice
            if isinstance(sl, ast.Constant) and sl.value == "TYPE_CHECKING":
                return True
        if isinstance(node, ast.Call):
            fn = node.func
            fn_name = fn.id if isinstance(fn, ast.Name) else (fn.attr if isinstance(fn, ast.Attribute) else None)
            if fn_name in ("setattr", "delattr"):
                if len(node.args) >= 2:
                    arg1 = node.args[1]
                    if not (isinstance(arg1, ast.Constant) and isinstance(arg1.value, str) and arg1.value != "TYPE_CHECKING"):
                        return True
                else:
                    return True
    return False

def _collect_scope_global_deletes(body: list[ast.AST]) -> set[str]:
    """Collect names BOTH declared `global` AND deleted (or used as except/except* target) directly in `body`."""
    g_decls: set[str] = set()
    stack: list[ast.AST] = list(body)
    while stack:
        cur = stack.pop()
        if isinstance(cur, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef, ast.Lambda)):
            continue
        if isinstance(cur, ast.Global):
            g_decls.update(cur.names)
        else:
            stack.extend(ast.iter_child_nodes(cur))
    if not g_decls:
        return set()
    dels: set[str] = set()
    stack = list(body)
    while stack:
        cur = stack.pop()
        if isinstance(cur, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef, ast.Lambda)):
            continue
        if isinstance(cur, ast.Delete):
            for t in cur.targets:
                dels.update(_target_names(t) & g_decls)
        elif isinstance(cur, ast.ExceptHandler):
            if cur.name and cur.name in g_decls:
                dels.add(cur.name)
        stack.extend(ast.iter_child_nodes(cur))
    return dels

SAFE_BUILTIN_DECORATORS = frozenset({"staticmethod", "classmethod", "property"})
SAFE_IMPORTED_DECORATORS: dict[str, frozenset[str]] = {
    "functools": frozenset({"lru_cache", "cache", "wraps", "total_ordering"}),
    "dataclasses": frozenset({"dataclass"}),
    "typing": frozenset({"overload", "final", "override", "runtime_checkable"}),
    "abc": frozenset({"abstractmethod"}),
    "pydantic": frozenset({"field_validator", "model_validator", "computed_field"}),
}
# Builtins that never invoke user dunders on arguments (unless the builtin name itself is shadowed/rebound).
SAFE_STRICT_BUILTINS = frozenset({
    "staticmethod", "classmethod", "property", "object", "id",
    "slice", "ord", "super",
})
# Builtins that may invoke dunder protocols (__len__, __length_hint__, __iter__, __repr__, __bool__, etc.)
# on arbitrary arguments: ONLY exempted when the module defines/binds ZERO non-metadata dunders,
# the builtin name is not rebound/shadowed, and no callback or unpacked kwargs (`key=`, `**kw`) are passed!
SAFE_NO_DUNDER_BUILTINS = frozenset({
    "len", "bool", "str", "repr", "ascii", "int", "float", "hash", "abs", "round",
    "bin", "oct", "hex", "print", "list", "tuple", "set", "frozenset", "dict",
    "bytes", "bytearray", "sum", "min", "max", "any", "all", "enumerate", "zip",
    "reversed", "isinstance", "issubclass", "range", "chr", "type",
    "ValueError", "TypeError", "RuntimeError", "KeyError", "IndexError",
    "AttributeError", "OSError", "Exception", "ExceptionGroup",
})
ITER_CONSUMING_BUILTINS = frozenset({
    "list", "tuple", "set", "frozenset", "dict", "bytes", "bytearray",
    "sum", "min", "max", "any", "all",
})
METADATA_ONLY_DUNDERS = frozenset({
    "__all__", "__doc__", "__slots__", "__annotations__", "__match_args__", "__future__", "__init__",
})

def _collect_immediate_nested_class_global_deletes(body: list[ast.AST]) -> set[str]:
    """Collect `global` deletions inside ClassDef bodies that execute immediately within `body`
    (never descending into FunctionDef/AsyncFunctionDef/Lambda bodies)."""
    dels: set[str] = set()
    stack: list[ast.AST] = list(body)
    while stack:
        cur = stack.pop()
        if isinstance(cur, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)):
            continue
        if isinstance(cur, ast.ClassDef):
            dels.update(_collect_scope_global_deletes(cur.body))
            stack.extend(cur.body)
            continue
        stack.extend(ast.iter_child_nodes(cur))
    return dels

def _may_delete_immediately(stmts: list[ast.AST]) -> set[str]:
    """Collect module-level names that may be deleted IMMEDIATELY while executing `stmts`
    (direct module-level deletes/except targets and immediate ClassDef-body `global` deletes;
    NEVER conflating uncalled FunctionDef/AsyncFunctionDef bodies with immediate execution)."""
    dels: set[str] = set()

    def walk(node: ast.AST, *, in_class: bool) -> None:
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)):
            return
        if isinstance(node, ast.ClassDef):
            dels.update(_collect_scope_global_deletes(node.body))
            for child in node.body:
                walk(child, in_class=True)
            return
        if not in_class:
            if isinstance(node, ast.Delete):
                for t in node.targets:
                    dels.update(_target_names(t))
            elif isinstance(node, ast.ExceptHandler):
                if node.name:
                    dels.add(node.name)
        for child in ast.iter_child_nodes(node):
            walk(child, in_class=in_class)

    for s in stmts:
        walk(s, in_class=False)
    return dels

def _collect_local_scope_shadowed(node: ast.FunctionDef | ast.AsyncFunctionDef | ast.ClassDef) -> frozenset[str]:
    """Return names bound locally inside `node` (excluding `global` declarations), including params & type_params."""
    local_b, _, _, _ = _collect_all_bindings_in_scope(node.body, include_global_nonlocal_writes=False)
    shadowed: set[str] = set(local_b)
    for tp in getattr(node, "type_params", ()):
        if getattr(tp, "name", None):
            shadowed.add(tp.name)
    if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
        for a in (*node.args.posonlyargs, *node.args.args, *node.args.kwonlyargs):
            shadowed.add(a.arg)
        if node.args.vararg:
            shadowed.add(node.args.vararg.arg)
        if node.args.kwarg:
            shadowed.add(node.args.kwarg.arg)
    return frozenset(shadowed)

DYNAMIC_MUTATION_NAMES = frozenset({
    "setattr", "delattr", "globals", "locals", "vars", "exec", "eval",
    "builtins", "__builtins__", "getattr", "importlib", "__import__",
})
DYNAMIC_MUTATION_ATTRS = frozenset({
    "setattr", "delattr", "__dict__", "modules",
    "__code__", "__globals__", "__closure__", "__func__", "__defaults__",
    "__kwdefaults__", "__builtins__", "__class__",
})

def _collect_mutated_attrs(tree: ast.AST) -> tuple[set[str], bool]:
    """Collect attribute names written/deleted anywhere in `tree`, plus whether dynamic, aliased,
    or imported reflective mutation (`setattr`/`delattr`/`globals`/`locals`/`vars`/`exec`/`eval`/
    `__dict__`/`__code__`/`sys.modules`/`from builtins import ...`) occurs."""
    attrs: set[str] = set()
    dyn = False
    direct_literal_setter_funcs: set[int] = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Attribute) and isinstance(node.ctx, (ast.Store, ast.Del)):
            attrs.add(node.attr)
            if node.attr in DYNAMIC_MUTATION_ATTRS:
                dyn = True
        elif isinstance(node, ast.Attribute) and node.attr in DYNAMIC_MUTATION_ATTRS:
            dyn = True
        elif isinstance(node, ast.ImportFrom):
            if node.module in ("builtins", "__builtins__", "importlib", "types"):
                dyn = True
            for a in node.names:
                if a.name in DYNAMIC_MUTATION_NAMES:
                    dyn = True
        elif isinstance(node, ast.Import):
            for a in node.names:
                if a.name.split(".")[0] in ("builtins", "__builtins__", "importlib"):
                    dyn = True
        elif isinstance(node, ast.Call):
            fn = node.func
            fn_nm = fn.id if isinstance(fn, ast.Name) else (fn.attr if isinstance(fn, ast.Attribute) else None)
            if fn_nm in ("setattr", "delattr"):
                if len(node.args) >= 2 and isinstance(node.args[1], ast.Constant) and isinstance(node.args[1].value, str):
                    attrs.add(node.args[1].value)
                    direct_literal_setter_funcs.add(id(fn))
                else:
                    dyn = True
    for node in ast.walk(tree):
        if isinstance(node, ast.Name) and node.id in DYNAMIC_MUTATION_NAMES:
            if id(node) not in direct_literal_setter_funcs:
                dyn = True
    return attrs, dyn

def _collect_genexps_with_scope(tree: ast.AST, *, has_future_annotations: bool) -> list[tuple[ast.GeneratorExp, frozenset[str]]]:
    """Collect every GeneratorExp in `tree` (including eager function annotations and comprehension
    target expressions) paired with its enclosing lexical shadow set."""
    found: list[tuple[ast.GeneratorExp, frozenset[str]]] = []

    def walk_target(tgt: ast.AST, cur_shadow: frozenset[str]) -> frozenset[str]:
        if isinstance(tgt, ast.Name):
            return cur_shadow | frozenset({tgt.id})
        if isinstance(tgt, ast.Starred):
            return walk_target(tgt.value, cur_shadow)
        if isinstance(tgt, (ast.Tuple, ast.List)):
            for elt in tgt.elts:
                cur_shadow = walk_target(elt, cur_shadow)
            return cur_shadow
        walk(tgt, cur_shadow)
        return cur_shadow

    def walk(node: ast.AST, shadow: frozenset[str]) -> None:
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            for dec in node.decorator_list:
                walk(dec, shadow)
            for d in (*node.args.defaults, *(x for x in node.args.kw_defaults if x is not None)):
                walk(d, shadow)
            if not has_future_annotations:
                for a in (*node.args.posonlyargs, *node.args.args, *node.args.kwonlyargs):
                    if a.annotation is not None:
                        walk(a.annotation, shadow)
                if node.args.vararg and node.args.vararg.annotation is not None:
                    walk(node.args.vararg.annotation, shadow)
                if node.args.kwarg and node.args.kwarg.annotation is not None:
                    walk(node.args.kwarg.annotation, shadow)
                if node.returns is not None:
                    walk(node.returns, shadow)
            inner_shadow = shadow | _collect_local_scope_shadowed(node)
            for s in node.body:
                walk(s, inner_shadow)
            return
        if isinstance(node, ast.ClassDef):
            for dec in node.decorator_list:
                walk(dec, shadow)
            for b in node.bases:
                walk(b, shadow)
            for kw in node.keywords:
                walk(kw.value, shadow)
            inner_shadow = shadow | _collect_local_scope_shadowed(node)
            for s in node.body:
                walk(s, inner_shadow)
            return
        if isinstance(node, ast.Lambda):
            for d in (*node.args.defaults, *(x for x in node.args.kw_defaults if x is not None)):
                walk(d, shadow)
            lparams: set[str] = {a.arg for a in (*node.args.posonlyargs, *node.args.args, *node.args.kwonlyargs)}
            if node.args.vararg:
                lparams.add(node.args.vararg.arg)
            if node.args.kwarg:
                lparams.add(node.args.kwarg.arg)
            walk(node.body, shadow | frozenset(lparams))
            return
        if isinstance(node, ast.GeneratorExp):
            found.append((node, shadow))
            comp_shadow = shadow
            for gen in node.generators:
                walk(gen.iter, comp_shadow)
                comp_shadow = walk_target(gen.target, comp_shadow)
                for cond in gen.ifs:
                    walk(cond, comp_shadow)
            walk(node.elt, comp_shadow)
            return
        if isinstance(node, (ast.ListComp, ast.SetComp, ast.DictComp)):
            comp_shadow = shadow
            for gen in node.generators:
                walk(gen.iter, comp_shadow)
                comp_shadow = walk_target(gen.target, comp_shadow)
                for cond in gen.ifs:
                    walk(cond, comp_shadow)
            if isinstance(node, ast.DictComp):
                walk(node.key, comp_shadow)
                walk(node.value, comp_shadow)
            else:
                walk(node.elt, comp_shadow)
            return
        for child in ast.iter_child_nodes(node):
            walk(child, shadow)

    walk(tree, frozenset())
    return found

def _analyze_module_callables(tree: ast.Module, *, has_future_annotations: bool) -> dict[str, object]:
    """Build sound callable deletion & identity metadata for a module:
    - `top_fn_dels`: non-method callable name -> globals it can delete
    - `method_dels`: `(ClassName, method_name)` -> globals that specific method can delete
    - `attr_dels`: method/attr name -> union of globals any method with that name can delete
    - `safe_fns`: single-bound module-level functions with only verified non-replacing decorators proven not to delete globals
    - `safe_methods`: `(ClassName, method_name)` on single-bound base-less classes with unmutated attr & verified decorators
    - `rebound_names`: all names bound anywhere in module top-level scope
    - `safe_imported_decs` / `safe_imported_mod_decs`: single-bound non-rebound stdlib/pydantic decorator imports
    """
    rebound_names, _, _, mod_star = _collect_all_bindings_in_scope(tree.body, include_global_nonlocal_writes=True)
    nested_g_writes, _ = _collect_nested_global_and_nonlocal_writes(tree.body)
    rebound_names |= nested_g_writes
    mutated_attrs, has_dyn_setattr = _collect_mutated_attrs(tree)

    bind_counts: dict[str, int] = {}
    top_fns: dict[str, ast.FunctionDef | ast.AsyncFunctionDef] = {}
    top_classes: dict[str, ast.ClassDef] = {}
    imp_dec_cand: set[str] = set()
    imp_mod_cand: dict[str, str] = {}

    if not mod_star:
        for s in tree.body:
            b, _, _, _ = _collect_all_bindings_in_scope([s], include_global_nonlocal_writes=True)
            for nm in b:
                bind_counts[nm] = bind_counts.get(nm, 0) + 1
            if isinstance(s, (ast.FunctionDef, ast.AsyncFunctionDef)):
                top_fns[s.name] = s
            elif isinstance(s, ast.ClassDef):
                top_classes[s.name] = s
            elif isinstance(s, ast.Import):
                for a in s.names:
                    nm = a.asname or a.name.split(".")[0]
                    if a.name in SAFE_IMPORTED_DECORATORS:
                        imp_mod_cand[nm] = a.name
            elif isinstance(s, ast.ImportFrom):
                if s.level == 0 and s.module in SAFE_IMPORTED_DECORATORS:
                    allowed = SAFE_IMPORTED_DECORATORS[s.module]
                    for a in s.names:
                        if a.name in allowed and a.name not in mutated_attrs:
                            imp_dec_cand.add(a.asname or a.name)

    safe_imported_decs = {
        nm for nm in imp_dec_cand if bind_counts.get(nm, 0) == 1 and nm not in nested_g_writes
    }
    safe_imported_mod_decs = {
        nm: mod for nm, mod in imp_mod_cand.items() if bind_counts.get(nm, 0) == 1 and nm not in nested_g_writes
    }

    def is_verified_nonreplacing_decorator(dec: ast.AST, scope_shadowed: frozenset[str]) -> bool:
        if has_dyn_setattr:
            return False
        if isinstance(dec, ast.Name):
            if dec.id in scope_shadowed or dec.id in mutated_attrs:
                return False
            if dec.id in SAFE_BUILTIN_DECORATORS and dec.id not in rebound_names:
                return True
            return dec.id in safe_imported_decs
        if isinstance(dec, ast.Attribute):
            if (
                isinstance(dec.value, ast.Name)
                and dec.value.id not in scope_shadowed
                and dec.value.id not in mutated_attrs
                and dec.attr not in mutated_attrs
                and dec.value.id in safe_imported_mod_decs
            ):
                return dec.attr in SAFE_IMPORTED_DECORATORS[safe_imported_mod_decs[dec.value.id]]
            return False
        if isinstance(dec, ast.Call):
            fn = dec.func
            if isinstance(fn, ast.Name):
                return fn.id not in scope_shadowed and fn.id not in mutated_attrs and fn.id in safe_imported_decs
            if isinstance(fn, ast.Attribute) and isinstance(fn.value, ast.Name):
                return (
                    fn.value.id not in scope_shadowed
                    and fn.value.id not in mutated_attrs
                    and fn.attr not in mutated_attrs
                    and fn.value.id in safe_imported_mod_decs
                    and fn.attr in SAFE_IMPORTED_DECORATORS[safe_imported_mod_decs[fn.value.id]]
                )
            return False
        return False

    # Enumerate ALL functions/methods with kind & proven-identity flag (`qual_ok`):
    # - `("top", None, top_qual_ok, fn)` for direct module-level functions in `tree.body`
    # - `("method", cls_name, method_qual_ok, fn)` for direct methods of a ClassDef
    # - `("nested", None, False, fn)` for nested functions inside another function/block
    all_fn_entries: list[tuple[str, str | None, bool, ast.FunctionDef | ast.AsyncFunctionDef]] = []
    seen_fn_ids: set[int] = set()
    unambiguous_classes: set[str] = {
        cname for cname, cnode in top_classes.items()
        if bind_counts.get(cname, 0) == 1
        and cname not in nested_g_writes
        and not has_dyn_setattr
        and cname not in mutated_attrs
        and not cnode.bases
        and not cnode.keywords
        and all(is_verified_nonreplacing_decorator(d, frozenset()) for d in cnode.decorator_list)
    }
    for s in tree.body:
        if isinstance(s, (ast.FunctionDef, ast.AsyncFunctionDef)) and id(s) not in seen_fn_ids:
            top_qual_ok = (
                bind_counts.get(s.name, 0) == 1
                and s.name not in nested_g_writes
                and not has_dyn_setattr
                and s.name not in mutated_attrs
                and all(is_verified_nonreplacing_decorator(d, frozenset()) for d in s.decorator_list)
            )
            all_fn_entries.append(("top", None, top_qual_ok, s))
            seen_fn_ids.add(id(s))
    for node in ast.walk(tree):
        if isinstance(node, ast.ClassDef):
            is_unambig_top = node.name in unambiguous_classes and top_classes.get(node.name) is node
            cls_shadow = _collect_local_scope_shadowed(node)
            cls_method_counts: dict[str, int] = {}
            for s in node.body:
                b, _, _, _ = _collect_all_bindings_in_scope([s], include_global_nonlocal_writes=True)
                for nm in b:
                    cls_method_counts[nm] = cls_method_counts.get(nm, 0) + 1
            for s in node.body:
                if isinstance(s, (ast.FunctionDef, ast.AsyncFunctionDef)) and id(s) not in seen_fn_ids:
                    qual_ok = (
                        is_unambig_top
                        and cls_method_counts.get(s.name, 0) == 1
                        and not has_dyn_setattr
                        and s.name not in mutated_attrs
                        and all(is_verified_nonreplacing_decorator(d, cls_shadow) for d in s.decorator_list)
                    )
                    all_fn_entries.append(("method", node.name, qual_ok, s))
                    seen_fn_ids.add(id(s))
    for node in ast.walk(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and id(node) not in seen_fn_ids:
            all_fn_entries.append(("nested", None, False, node))
            seen_fn_ids.add(id(node))

    # ONLY store precise deletion sets for callables with PROVEN binding identity (`qual_ok=True`)!
    # Unproven callables still contribute to `any_dels` so calling them falls back conservatively to `any_dels`.
    module_fn_dels: dict[str, set[str]] = {}
    method_dels: dict[tuple[str, str], set[str]] = {}
    any_dels: set[str] = set()
    fn_dels_by_id: dict[int, set[str]] = {}

    for kind, owner_cls, qual_ok, fn in all_fn_entries:
        d = _collect_scope_global_deletes(fn.body) | _collect_immediate_nested_class_global_deletes(fn.body)
        if d:
            fn_dels_by_id[id(fn)] = set(d)
            any_dels.update(d)
            if qual_ok:
                if kind == "top":
                    module_fn_dels.setdefault(fn.name, set()).update(d)
                elif kind == "method" and owner_cls is not None:
                    method_dels.setdefault((owner_cls, fn.name), set()).update(d)

    def _is_protocol_dunder(nm: str) -> bool:
        return nm.startswith("__") and nm.endswith("__") and nm not in METADATA_ONLY_DUNDERS

    # Detect ANY non-metadata dunder bound anywhere in the module via ANY syntax
    # (deleting def, unverified-decorator def, ClassDef, TypeAlias, Name Store/Del from Assign/AnnAssign/For/With/NamedExpr/comp,
    # MatchAs/MatchStar/MatchMapping, ExceptHandler, Import/ImportFrom, Attribute Store/Del, setattr/delattr)!
    def _has_dunder_binding() -> bool:
        if has_dyn_setattr:
            return True
        for attr in mutated_attrs:
            if _is_protocol_dunder(attr):
                return True
        fn_qual_map = {id(fn): qual_ok for _k, _oc, qual_ok, fn in all_fn_entries}
        for node in ast.walk(tree):
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                if _is_protocol_dunder(node.name):
                    if id(node) in fn_dels_by_id or not fn_qual_map.get(id(node), False):
                        return True
            elif isinstance(node, ast.ClassDef):
                if _is_protocol_dunder(node.name):
                    return True
            elif TYPE_ALIAS_NODE is not None and isinstance(node, TYPE_ALIAS_NODE):
                if isinstance(node.name, ast.Name) and _is_protocol_dunder(node.name.id):
                    return True
            elif isinstance(node, ast.Name) and isinstance(node.ctx, (ast.Store, ast.Del)):
                if _is_protocol_dunder(node.id):
                    return True
            elif isinstance(node, ast.ExceptHandler) and node.name:
                if _is_protocol_dunder(node.name):
                    return True
            elif isinstance(node, ast.MatchAs) and node.name:
                if _is_protocol_dunder(node.name):
                    return True
            elif isinstance(node, ast.MatchStar) and node.name:
                if _is_protocol_dunder(node.name):
                    return True
            elif isinstance(node, ast.MatchMapping) and node.rest:
                if _is_protocol_dunder(node.rest):
                    return True
            elif isinstance(node, ast.Import):
                for a in node.names:
                    if _is_protocol_dunder(a.asname or a.name.split(".")[0]):
                        return True
            elif isinstance(node, ast.ImportFrom):
                for a in node.names:
                    if a.name != "*" and _is_protocol_dunder(a.asname or a.name):
                        return True
        return False

    gen_exps = _collect_genexps_with_scope(tree, has_future_annotations=has_future_annotations)

    info: dict[str, object] = {
        "module_fn_dels": module_fn_dels,
        "method_dels": method_dels,
        "any_dels": any_dels,
        "safe_fns": set(),
        "safe_methods": set(),
        "rebound_names": rebound_names,
        "mutated_attrs": mutated_attrs,
        "has_dyn_setattr": has_dyn_setattr,
        "safe_imported_decs": safe_imported_decs,
        "safe_imported_mod_decs": safe_imported_mod_decs,
        "has_future_annotations": has_future_annotations,
        "has_dunder_deleter": _has_dunder_binding(),
        "has_deleting_genexp": False,
    }

    if not any_dels:
        return info

    cand_safe_fns: set[str] = {
        fn.name for kind, _oc, qual_ok, fn in all_fn_entries
        if kind == "top" and qual_ok and id(fn) not in fn_dels_by_id
    }
    cand_safe_methods: set[tuple[str, str]] = {
        (owner_cls, fn.name) for kind, owner_cls, qual_ok, fn in all_fn_entries
        if kind == "method" and owner_cls is not None and qual_ok and id(fn) not in fn_dels_by_id
    }
    info["safe_fns"] = cand_safe_fns
    info["safe_methods"] = cand_safe_methods

    def _refresh_genexp_flag() -> bool:
        for ge, ge_shadow in gen_exps:
            if _node_invoked_global_dels(ge, info, consume_root_genexp=True, root_shadow=ge_shadow):
                return True
        return False

    changed = True
    while changed:
        changed = False
        info["has_dunder_deleter"] = _has_dunder_binding()
        new_ge = _refresh_genexp_flag()
        if new_ge != info["has_deleting_genexp"]:
            info["has_deleting_genexp"] = new_ge
            changed = True
        for kind, owner_cls, qual_ok, fn in all_fn_entries:
            extra = _node_invoked_global_dels(fn, info, descend_root_fn=True)
            prev = fn_dels_by_id.get(id(fn), set())
            if extra and not extra.issubset(prev):
                fn_dels_by_id.setdefault(id(fn), set()).update(extra)
                any_dels.update(extra)
                if qual_ok:
                    if kind == "top":
                        module_fn_dels.setdefault(fn.name, set()).update(extra)
                        cand_safe_fns.discard(fn.name)
                    elif kind == "method" and owner_cls is not None:
                        method_dels.setdefault((owner_cls, fn.name), set()).update(extra)
                        cand_safe_methods.discard((owner_cls, fn.name))
                changed = True
    info["has_dunder_deleter"] = _has_dunder_binding()
    info["has_deleting_genexp"] = _refresh_genexp_flag()
    return info

def _node_invoked_global_dels(
    root_node: ast.AST,
    info: dict[str, object],
    *,
    descend_root_fn: bool = False,
    consume_root_genexp: bool = False,
    root_shadow: frozenset[str] = frozenset(),
) -> set[str]:
    """Return module-level names that executing `root_node` may delete by invoking callables
    in `info`. Fails closed to `any_dels` on any unproven/unresolved callable identity,
    tracking function/class/comprehension shadowing, generator creation vs consumption,
    compound target binding order, and Python's annotation-evaluation rules."""
    any_dels: set[str] = info["any_dels"]  # type: ignore[assignment]
    if not any_dels:
        return set()
    module_fn_dels: dict[str, set[str]] = info["module_fn_dels"]  # type: ignore[assignment]
    method_dels: dict[tuple[str, str], set[str]] = info["method_dels"]  # type: ignore[assignment]
    safe_fns: set[str] = info["safe_fns"]  # type: ignore[assignment]
    safe_methods: set[tuple[str, str]] = info["safe_methods"]  # type: ignore[assignment]
    rebound_names: set[str] = info["rebound_names"]  # type: ignore[assignment]
    mutated_attrs: set[str] = info["mutated_attrs"]  # type: ignore[assignment]
    has_dyn_setattr: bool = info["has_dyn_setattr"]  # type: ignore[assignment]
    safe_imported_decs: set[str] = info["safe_imported_decs"]  # type: ignore[assignment]
    safe_imported_mod_decs: dict[str, str] = info["safe_imported_mod_decs"]  # type: ignore[assignment]
    has_future_annotations: bool = info["has_future_annotations"]  # type: ignore[assignment]
    has_dunder_deleter: bool = info["has_dunder_deleter"]  # type: ignore[assignment]
    has_deleting_genexp: bool = info["has_deleting_genexp"]  # type: ignore[assignment]

    invoked: set[str] = set()
    stack: list[tuple[ast.AST, bool, frozenset[str]]] = []

    def walk_target_in_order(tgt: ast.AST, in_fn: bool, cur_shadow: frozenset[str]) -> frozenset[str]:
        """Process compound assignment/loop/comprehension targets left-to-right so Name bindings
        shadow immediately for subsequent Subscript/Attribute expressions in the same target."""
        if isinstance(tgt, ast.Name):
            return cur_shadow | frozenset({tgt.id})
        if isinstance(tgt, ast.Starred):
            return walk_target_in_order(tgt.value, in_fn, cur_shadow)
        if isinstance(tgt, (ast.Tuple, ast.List)):
            for elt in tgt.elts:
                cur_shadow = walk_target_in_order(elt, in_fn, cur_shadow)
            return cur_shadow
        stack.append((tgt, in_fn, cur_shadow))
        return cur_shadow

    def _genexp_elt_shadow(ge: ast.GeneratorExp, base_shadow: frozenset[str]) -> frozenset[str]:
        s = base_shadow
        for gen in ge.generators:
            s = s | _target_names(gen.target)
        return s

    def consume_iter_expr(
        iter_expr: ast.AST,
        in_fn: bool,
        cur_shadow: frozenset[str],
        target: ast.AST | None = None,
    ) -> None:
        """Consume an iterable expression (in a loop, comprehension, or consumed generator):
        recursively consumes nested literal GeneratorExp with exact deletion sets, accounts for
        unpacking of yielded elements into compound `target`s (`for x, in [...]`), and fails
        closed to `any_dels` on non-literal iterables when a dunder deleter or deleting generator exists."""
        if isinstance(iter_expr, ast.GeneratorExp):
            invoked.update(_node_invoked_global_dels(iter_expr, info, consume_root_genexp=True, root_shadow=cur_shadow))
            if target is not None:
                check_unpack_pair(target, iter_expr.elt, _genexp_elt_shadow(iter_expr, cur_shadow))
        elif isinstance(iter_expr, (ast.List, ast.Tuple, ast.Set)):
            stack.append((iter_expr, in_fn, cur_shadow))
            if target is not None:
                for elt in iter_expr.elts:
                    if isinstance(elt, ast.Starred):
                        check_unpack_pair(target, None, cur_shadow)
                    else:
                        check_unpack_pair(target, elt, cur_shadow)
        else:
            stack.append((iter_expr, in_fn, cur_shadow))
            if has_dunder_deleter or has_deleting_genexp:
                invoked.update(any_dels)

    def check_unpack_pair(tgt: ast.AST, val: ast.AST | None, shadow: frozenset[str]) -> None:
        """Recursively check iterable unpacking (including nested `(x,), y = ((gen), 2)`,
        nested unpacking of generator-produced elements `(x,), = ((gen) for ...)`, iteration
        target unpacking `for x, in [(gen)]:`, and statically matched starred targets):
        consumes literal GeneratorExp precisely without false rejection from unrelated generators."""
        if isinstance(tgt, ast.Starred):
            check_unpack_pair(tgt.value, None, shadow)
            return
        if not isinstance(tgt, (ast.Tuple, ast.List)):
            return
        if val is not None and isinstance(val, (ast.Tuple, ast.List)) and not any(isinstance(e, ast.Starred) for e in val.elts):
            star_indices = [i for i, e in enumerate(tgt.elts) if isinstance(e, ast.Starred)]
            if not star_indices and len(tgt.elts) == len(val.elts):
                for t_elt, v_elt in zip(tgt.elts, val.elts):
                    check_unpack_pair(t_elt, v_elt, shadow)
                return
            if len(star_indices) == 1 and len(val.elts) >= len(tgt.elts) - 1:
                si = star_indices[0]
                suffix_len = len(tgt.elts) - 1 - si
                for i in range(si):
                    check_unpack_pair(tgt.elts[i], val.elts[i], shadow)
                if suffix_len > 0:
                    for j in range(suffix_len):
                        check_unpack_pair(tgt.elts[si + 1 + j], val.elts[len(val.elts) - suffix_len + j], shadow)
                star_node = tgt.elts[si]
                assert isinstance(star_node, ast.Starred)
                mid_vals = val.elts[si : len(val.elts) - suffix_len]
                if isinstance(star_node.value, (ast.Tuple, ast.List)):
                    check_unpack_pair(star_node.value, ast.List(elts=mid_vals, ctx=ast.Load()), shadow)
                return
        if isinstance(val, ast.GeneratorExp):
            invoked.update(_node_invoked_global_dels(val, info, consume_root_genexp=True, root_shadow=shadow))
            elt_shadow = _genexp_elt_shadow(val, shadow)
            for t_elt in tgt.elts:
                if isinstance(t_elt, ast.Starred):
                    check_unpack_pair(t_elt.value, None, shadow)
                else:
                    check_unpack_pair(t_elt, val.elt, elt_shadow)
            return
        if has_dunder_deleter or has_deleting_genexp:
            invoked.update(any_dels)
        for t_elt in tgt.elts:
            check_unpack_pair(t_elt, None, shadow)

    # Stack items are `(node, in_fn_body, local_shadowed)`
    if descend_root_fn and isinstance(root_node, (ast.FunctionDef, ast.AsyncFunctionDef)):
        fn_shadow = root_shadow | _collect_local_scope_shadowed(root_node)
        stack = [(s, True, fn_shadow) for s in root_node.body]
    elif consume_root_genexp and isinstance(root_node, ast.GeneratorExp):
        comp_shadow: frozenset[str] = root_shadow
        for gen in root_node.generators:
            consume_iter_expr(gen.iter, False, comp_shadow, target=gen.target)
            comp_shadow = walk_target_in_order(gen.target, False, comp_shadow)
            for cond in gen.ifs:
                stack.append((cond, False, comp_shadow))
        stack.append((root_node.elt, False, comp_shadow))
    else:
        stack = [(root_node, False, root_shadow)]

    def is_literal_genexp_iter_builtin(nm: str, call_node: ast.Call, shadow: frozenset[str]) -> bool:
        if not (
            nm in ITER_CONSUMING_BUILTINS
            and not has_dyn_setattr
            and not has_dunder_deleter
            and nm not in shadow
            and nm not in rebound_names
            and nm not in mutated_attrs
            and nm not in module_fn_dels
            and len(call_node.args) == 1
            and isinstance(call_node.args[0], ast.GeneratorExp)
            and not any(kw.arg is None or kw.arg == "key" for kw in call_node.keywords)
        ):
            return False
        if nm == "dict":
            # `dict(genexp)` unpacks each yielded element as a 2-item iterable `(k, v)`:
            # ONLY use the exact fast path when `genexp.elt` is a literal 2-element Tuple/List without Starred!
            elt = call_node.args[0].elt
            return (
                isinstance(elt, (ast.Tuple, ast.List))
                and len(elt.elts) == 2
                and not any(isinstance(e, ast.Starred) for e in elt.elts)
            )
        return True

    def is_safe_builtin_call(nm: str, call_node: ast.Call, shadow: frozenset[str]) -> bool:
        if has_dyn_setattr or nm in shadow or nm in rebound_names or nm in mutated_attrs or nm in module_fn_dels:
            return False
        if nm in SAFE_STRICT_BUILTINS:
            return True
        if nm in SAFE_NO_DUNDER_BUILTINS:
            if has_dunder_deleter:
                return False
            # Refuse callback kwargs (`key=`) AND unpacked `**kwargs` (`kw.arg is None`)!
            if any(kw.arg is None or kw.arg == "key" for kw in call_node.keywords):
                return False
            if has_deleting_genexp and nm in ITER_CONSUMING_BUILTINS:
                return False
            return True
        return False

    def check_decorator(dec: ast.AST, in_fn: bool, shadow: frozenset[str]) -> None:
        if has_dyn_setattr:
            stack.append((dec, in_fn, shadow))
            invoked.update(any_dels)
            return
        if isinstance(dec, ast.Name):
            if dec.id in shadow or dec.id in mutated_attrs:
                invoked.update(any_dels)
            elif dec.id in safe_fns or dec.id in safe_imported_decs:
                pass
            elif dec.id in SAFE_BUILTIN_DECORATORS and dec.id not in rebound_names:
                pass
            elif dec.id in module_fn_dels:
                invoked.update(module_fn_dels[dec.id])
            else:
                invoked.update(any_dels)
        elif isinstance(dec, ast.Attribute):
            stack.append((dec.value, in_fn, shadow))
            if (
                isinstance(dec.value, ast.Name)
                and dec.value.id not in shadow
                and dec.value.id not in mutated_attrs
                and dec.attr not in mutated_attrs
            ):
                if dec.value.id in safe_imported_mod_decs and dec.attr in SAFE_IMPORTED_DECORATORS[safe_imported_mod_decs[dec.value.id]]:
                    return
                if (dec.value.id, dec.attr) in safe_methods:
                    return
                if (dec.value.id, dec.attr) in method_dels:
                    invoked.update(method_dels[(dec.value.id, dec.attr)])
                    return
            invoked.update(any_dels)
        elif isinstance(dec, ast.Call):
            for a in dec.args:
                stack.append((a, in_fn, shadow))
            for kw in dec.keywords:
                stack.append((kw.value, in_fn, shadow))
            fn = dec.func
            if isinstance(fn, ast.Name):
                if fn.id in shadow or fn.id in mutated_attrs:
                    invoked.update(any_dels)
                elif fn.id in safe_imported_decs:
                    pass
                elif fn.id in module_fn_dels:
                    invoked.update(module_fn_dels[fn.id])
                else:
                    invoked.update(any_dels)
            elif isinstance(fn, ast.Attribute):
                stack.append((fn.value, in_fn, shadow))
                if (
                    isinstance(fn.value, ast.Name)
                    and fn.value.id not in shadow
                    and fn.value.id not in mutated_attrs
                    and fn.attr not in mutated_attrs
                    and fn.value.id in safe_imported_mod_decs
                ):
                    if fn.attr in SAFE_IMPORTED_DECORATORS[safe_imported_mod_decs[fn.value.id]]:
                        return
                invoked.update(any_dels)
            else:
                stack.append((fn, in_fn, shadow))
                invoked.update(any_dels)
        else:
            stack.append((dec, in_fn, shadow))
            invoked.update(any_dels)

    while stack:
        cur, in_fn, shadow = stack.pop()
        if isinstance(cur, ast.Assign):
            stack.append((cur.value, in_fn, shadow))
            for t in cur.targets:
                check_unpack_pair(t, cur.value, shadow)
                walk_target_in_order(t, in_fn, shadow)
            continue
        if isinstance(cur, ast.Starred):
            if not isinstance(cur.ctx, (ast.Store, ast.Del)):
                if isinstance(cur.value, ast.GeneratorExp):
                    invoked.update(_node_invoked_global_dels(cur.value, info, consume_root_genexp=True, root_shadow=shadow))
                elif not isinstance(cur.value, (ast.Tuple, ast.List, ast.Set)) and (has_dunder_deleter or has_deleting_genexp):
                    invoked.update(any_dels)
            stack.append((cur.value, in_fn, shadow))
            continue
        if isinstance(cur, ast.AnnAssign):
            stack.append((cur.target, in_fn, shadow))
            if cur.value is not None:
                stack.append((cur.value, in_fn, shadow))
            if not in_fn and not has_future_annotations:
                stack.append((cur.annotation, in_fn, shadow))
            continue
        if isinstance(cur, ast.GeneratorExp):
            # Creating a generator expression ONLY evaluates the outermost iterator eagerly (and calls iter() on it);
            # its target/ifs/later generators/elt are deferred until consumed!
            if cur.generators:
                stack.append((cur.generators[0].iter, in_fn, shadow))
            if has_dunder_deleter:
                invoked.update(any_dels)
            continue
        if isinstance(cur, (ast.ListComp, ast.SetComp, ast.DictComp)):
            # Eager comprehensions consume every generator iterator recursively (including target unpacking)
            # and execute target subexpressions in binding order!
            comp_shadow = shadow
            for gen in cur.generators:
                consume_iter_expr(gen.iter, in_fn, comp_shadow, target=gen.target)
                comp_shadow = walk_target_in_order(gen.target, in_fn, comp_shadow)
                for cond in gen.ifs:
                    stack.append((cond, in_fn, comp_shadow))
            if isinstance(cur, ast.DictComp):
                stack.append((cur.key, in_fn, comp_shadow))
                stack.append((cur.value, in_fn, comp_shadow))
            else:
                stack.append((cur.elt, in_fn, comp_shadow))
            continue
        if isinstance(cur, (ast.FunctionDef, ast.AsyncFunctionDef)):
            for dec in cur.decorator_list:
                check_decorator(dec, in_fn, shadow)
            for d in cur.args.defaults:
                stack.append((d, in_fn, shadow))
            for d in cur.args.kw_defaults:
                if d is not None:
                    stack.append((d, in_fn, shadow))
            if not has_future_annotations:
                for a in (*cur.args.posonlyargs, *cur.args.args, *cur.args.kwonlyargs):
                    if a.annotation is not None:
                        stack.append((a.annotation, in_fn, shadow))
                if cur.args.vararg and cur.args.vararg.annotation is not None:
                    stack.append((cur.args.vararg.annotation, in_fn, shadow))
                if cur.args.kwarg and cur.args.kwarg.annotation is not None:
                    stack.append((cur.args.kwarg.annotation, in_fn, shadow))
                if cur.returns is not None:
                    stack.append((cur.returns, in_fn, shadow))
            continue
        if isinstance(cur, ast.Lambda):
            for d in cur.args.defaults:
                stack.append((d, in_fn, shadow))
            for d in cur.args.kw_defaults:
                if d is not None:
                    stack.append((d, in_fn, shadow))
            continue
        if isinstance(cur, ast.ClassDef):
            for dec in cur.decorator_list:
                check_decorator(dec, in_fn, shadow)
            for b in cur.bases:
                stack.append((b, in_fn, shadow))
            for kw in cur.keywords:
                stack.append((kw.value, in_fn, shadow))
            if (cur.bases or cur.keywords) and has_dunder_deleter:
                invoked.update(any_dels)
            cls_shadow = shadow | _collect_local_scope_shadowed(cur)
            for s in cur.body:
                stack.append((s, False, cls_shadow))
            continue
        if isinstance(cur, ast.Call):
            fn = cur.func
            if isinstance(fn, ast.Name) and is_literal_genexp_iter_builtin(fn.id, cur, shadow):
                # Evaluate the exact literal GeneratorExp being consumed (preserving its exact deletion set!)
                for kw in cur.keywords:
                    stack.append((kw.value, in_fn, shadow))
                invoked.update(
                    _node_invoked_global_dels(cur.args[0], info, consume_root_genexp=True, root_shadow=shadow)
                )
                continue
            for a in cur.args:
                stack.append((a, in_fn, shadow))
            for kw in cur.keywords:
                stack.append((kw.value, in_fn, shadow))
            if isinstance(fn, ast.Name):
                if fn.id in shadow:
                    invoked.update(any_dels)
                elif fn.id in safe_fns or is_safe_builtin_call(fn.id, cur, shadow):
                    pass
                elif fn.id in module_fn_dels:
                    invoked.update(module_fn_dels[fn.id])
                else:
                    invoked.update(any_dels)
            elif isinstance(fn, ast.Attribute):
                stack.append((fn.value, in_fn, shadow))
                if isinstance(fn.value, ast.Name) and fn.value.id not in shadow:
                    if (fn.value.id, fn.attr) in safe_methods:
                        continue
                    if (fn.value.id, fn.attr) in method_dels:
                        invoked.update(method_dels[(fn.value.id, fn.attr)])
                        continue
                invoked.update(any_dels)
            else:
                stack.append((fn, in_fn, shadow))
                invoked.update(any_dels)
            continue
        if isinstance(cur, (ast.With, ast.AsyncWith)) and has_dunder_deleter:
            invoked.update(any_dels)
        elif isinstance(cur, (ast.For, ast.AsyncFor)):
            consume_iter_expr(cur.iter, in_fn, shadow, target=cur.target)
            loop_shadow = walk_target_in_order(cur.target, in_fn, shadow)
            for s in cur.body:
                stack.append((s, in_fn, loop_shadow))
            for s in cur.orelse:
                stack.append((s, in_fn, loop_shadow))
            continue
        for child in ast.iter_child_nodes(cur):
            stack.append((child, in_fn, shadow))
    return invoked

exported_cache: dict[tuple[str, bool], set[str]] = {}
def exported_names(mod_name: str, *, include_tc: bool = False, visiting: frozenset[str] = frozenset()) -> set[str]:
    cache_key = (mod_name, include_tc)
    if cache_key in exported_cache:
        return exported_cache[cache_key]
    if mod_name in visiting or mod_name not in parsed_trees:
        return set()
    rel_s, tree = parsed_trees[mod_name]
    rel_parts = list(Path(rel_s).with_suffix("").parts)
    pkg_parts = rel_parts[:-1]
    has_future_annotations = any(
        isinstance(s, ast.ImportFrom)
        and s.level == 0
        and s.module == "__future__"
        and any(a.name == "annotations" for a in s.names)
        for s in tree.body
    )
    if _module_mutates_type_checking_attr(tree):
        sound_tc, sound_ta, def_idx = set(), set(), {}
    else:
        nested_globals, _ = _collect_nested_global_and_nonlocal_writes(tree.body)
        sound_tc, sound_ta, def_idx = _sound_scope_typing_aliases(tree.body, extra_forbidden=nested_globals)
    call_info = _analyze_module_callables(tree, has_future_annotations=has_future_annotations)
    has_callable_dels = bool(call_info["any_dels"])
    next_visiting = visiting | {mod_name}

    def may_delete_during(stmts_block: list[ast.AST]) -> set[str]:
        res = _may_delete_immediately(stmts_block)
        if has_callable_dels:
            for s in stmts_block:
                res |= _node_invoked_global_dels(s, call_info)
        return res

    def collect_into(
        stmts: list[ast.AST],
        target_set: set[str],
        in_tc: bool,
        top_level: bool,
        enclosing_tc: set[str] = frozenset(),
        enclosing_ta: set[str] = frozenset(),
    ) -> None:
        for idx, stmt in enumerate(stmts):
            if top_level:
                active_tc = {n for n in sound_tc if def_idx[n] < idx}
                active_ta = {n for n in sound_ta if def_idx[n] < idx}
            else:
                active_tc, active_ta = set(enclosing_tc), set(enclosing_ta)
            if isinstance(stmt, ast.Assign):
                # Evaluate RHS first, then process each target LEFT-TO-RIGHT so `token, arr[drop()] = (1, 2)`
                # deletes `token` AFTER binding `token` (matching Python's exact evaluation order)!
                if not include_tc and has_callable_dels:
                    target_set.difference_update(_node_invoked_global_dels(stmt.value, call_info))

                def _apply_assign_target(tgt: ast.AST, val: ast.AST | None, cur_shadow: frozenset[str]) -> frozenset[str]:
                    if isinstance(tgt, ast.Name):
                        target_set.add(tgt.id)
                        return cur_shadow | frozenset({tgt.id})
                    if isinstance(tgt, ast.Starred):
                        return _apply_assign_target(tgt.value, None, cur_shadow)
                    if isinstance(tgt, (ast.Tuple, ast.List)):
                        if val is not None and isinstance(val, (ast.Tuple, ast.List)) and not any(isinstance(e, ast.Starred) for e in val.elts):
                            star_indices = [i for i, e in enumerate(tgt.elts) if isinstance(e, ast.Starred)]
                            if not star_indices and len(tgt.elts) == len(val.elts):
                                for t_elt, v_elt in zip(tgt.elts, val.elts):
                                    cur_shadow = _apply_assign_target(t_elt, v_elt, cur_shadow)
                                return cur_shadow
                            if len(star_indices) == 1 and len(val.elts) >= len(tgt.elts) - 1:
                                si = star_indices[0]
                                suffix_len = len(tgt.elts) - 1 - si
                                for i in range(si):
                                    cur_shadow = _apply_assign_target(tgt.elts[i], val.elts[i], cur_shadow)
                                star_node = tgt.elts[si]
                                assert isinstance(star_node, ast.Starred)
                                mid_vals = val.elts[si : len(val.elts) - suffix_len]
                                cur_shadow = _apply_assign_target(star_node.value, ast.List(elts=mid_vals, ctx=ast.Load()), cur_shadow)
                                for j in range(suffix_len):
                                    cur_shadow = _apply_assign_target(tgt.elts[si + 1 + j], val.elts[len(val.elts) - suffix_len + j], cur_shadow)
                                return cur_shadow
                        if not include_tc and has_callable_dels:
                            if isinstance(val, ast.GeneratorExp):
                                target_set.difference_update(
                                    _node_invoked_global_dels(val, call_info, consume_root_genexp=True, root_shadow=cur_shadow)
                                )
                            elif call_info["has_dunder_deleter"] or call_info["has_deleting_genexp"]:
                                target_set.difference_update(call_info["any_dels"])  # type: ignore[arg-type]
                        for t_elt in tgt.elts:
                            cur_shadow = _apply_assign_target(t_elt, None, cur_shadow)
                        return cur_shadow
                    if not include_tc and has_callable_dels:
                        target_set.difference_update(_node_invoked_global_dels(tgt, call_info, root_shadow=cur_shadow))
                    return cur_shadow

                for t in stmt.targets:
                    _apply_assign_target(t, stmt.value, frozenset())
                continue
            if isinstance(stmt, ast.AnnAssign):
                if not include_tc and has_callable_dels:
                    if stmt.value is not None:
                        target_set.difference_update(_node_invoked_global_dels(stmt.value, call_info))
                    target_set.difference_update(_node_invoked_global_dels(stmt.target, call_info))
                if stmt.value is not None:
                    target_set.update(_target_names(stmt.target))
                if not include_tc and has_callable_dels and not has_future_annotations:
                    # Without `from __future__ import annotations`, Python evaluates the annotation AFTER binding target!
                    target_set.difference_update(_node_invoked_global_dels(stmt.annotation, call_info))
                continue
            if not include_tc and has_callable_dels:
                target_set.difference_update(_node_invoked_global_dels(stmt, call_info))
            if isinstance(stmt, ast.ClassDef):
                if not include_tc:
                    target_set.difference_update(_may_delete_immediately([stmt]))
                target_set.add(stmt.name)
            elif isinstance(stmt, (ast.FunctionDef, ast.AsyncFunctionDef)):
                target_set.add(stmt.name)
            elif TYPE_ALIAS_NODE is not None and isinstance(stmt, TYPE_ALIAS_NODE):
                if isinstance(stmt.name, ast.Name):
                    target_set.add(stmt.name.id)
            elif isinstance(stmt, ast.Delete):
                for t in stmt.targets:
                    for del_name in _target_names(t):
                        target_set.discard(del_name)
            elif isinstance(stmt, ast.Import):
                for a in stmt.names:
                    top = a.name.split(".")[0]
                    if top == "cos":
                        if internal_module_exists(a.name):
                            target_set.add(a.asname or top)
                    else:
                        target_set.add(a.asname or top)
            elif isinstance(stmt, ast.ImportFrom):
                if stmt.level > 0:
                    base = resolve_relative_base(pkg_parts, stmt.level)
                    if base is not None:
                        src_mod = ".".join(base + stmt.module.split(".")) if stmt.module else ".".join(base)
                        if internal_module_exists(src_mod):
                            for a in stmt.names:
                                if a.name == "*":
                                    continue
                                sub_cand = f"{src_mod}.{a.name}"
                                if internal_module_exists(sub_cand) or (src_mod != mod_name and a.name in exported_names(src_mod, include_tc=in_tc, visiting=next_visiting)):
                                    target_set.add(a.asname or a.name)
                elif stmt.module and (stmt.module == "cos" or stmt.module.startswith("cos.")):
                    if internal_module_exists(stmt.module):
                        for a in stmt.names:
                            if a.name == "*":
                                continue
                            sub_cand = f"{stmt.module}.{a.name}"
                            if internal_module_exists(sub_cand) or (stmt.module != mod_name and a.name in exported_names(stmt.module, include_tc=in_tc, visiting=next_visiting)):
                                target_set.add(a.asname or a.name)
                else:
                    for a in stmt.names:
                        if a.name != "*":
                            target_set.add(a.asname or a.name)
            elif isinstance(stmt, ast.If):
                pol = _tc_guard_polarity(stmt.test, active_tc, active_ta)
                if pol == 1:
                    if include_tc:
                        collect_into(stmt.body, target_set, True, False, active_tc, active_ta)
                    collect_into(stmt.orelse, target_set, in_tc, False, active_tc, active_ta)
                elif pol == -1:
                    collect_into(stmt.body, target_set, in_tc, False, active_tc, active_ta)
                    if include_tc:
                        collect_into(stmt.orelse, target_set, True, False, active_tc, active_ta)
                else:
                    # Producer soundness: losing certainty about a guard NEVER promotes a single-branch
                    # conditional declaration into a guaranteed runtime export!
                    if include_tc:
                        collect_into(stmt.body, target_set, in_tc, False, active_tc, active_ta)
                        collect_into(stmt.orelse, target_set, in_tc, False, active_tc, active_ta)
                    else:
                        b_set = set(target_set)
                        e_set = set(target_set)
                        collect_into(stmt.body, b_set, False, False, active_tc, active_ta)
                        collect_into(stmt.orelse, e_set, False, False, active_tc, active_ta)
                        target_set.clear()
                        target_set.update(b_set & e_set)
            elif isinstance(stmt, TRY_NODES):
                if include_tc:
                    for field in ("body", "orelse", "finalbody"):
                        collect_into(getattr(stmt, field, ()), target_set, in_tc, False, active_tc, active_ta)
                    for h in getattr(stmt, "handlers", ()):
                        collect_into(h.body, target_set, in_tc, False, active_tc, active_ta)
                else:
                    # Runtime try/except/except*: account for ANY possible deletion inside try.body
                    # before an exception jumps to a handler, AND Python's implicit `del <name>`
                    # executed at the end of every `except ... as <name>:` / `except* ... as <name>:`.
                    pre_set = set(target_set)
                    may_del_try = may_delete_during(stmt.body)
                    ok_set = set(pre_set)
                    collect_into(stmt.body, ok_set, False, False, active_tc, active_ta)
                    collect_into(stmt.orelse, ok_set, False, False, active_tc, active_ta)
                    if stmt.handlers:
                        common = set(ok_set)
                        for h in stmt.handlers:
                            h_set = pre_set - may_del_try
                            if h.name:
                                h_set.add(h.name)
                            collect_into(h.body, h_set, False, False, active_tc, active_ta)
                            if h.name:
                                h_set.discard(h.name)
                            common &= h_set
                        target_set.clear()
                        target_set.update(common)
                    else:
                        target_set.clear()
                        target_set.update(ok_set)
                    collect_into(stmt.finalbody, target_set, False, False, active_tc, active_ta)
            elif isinstance(stmt, (ast.With, ast.AsyncWith)):
                if include_tc:
                    collect_into(stmt.body, target_set, in_tc, False, active_tc, active_ta)
                else:
                    # A context manager (__exit__) can suppress an exception at any point in stmt.body,
                    # so body bindings are not guaranteed runtime exports while deletions inside may have run.
                    target_set.difference_update(may_delete_during([stmt]))
            elif isinstance(stmt, (ast.For, ast.AsyncFor, ast.While)):
                if include_tc:
                    collect_into(stmt.body, target_set, in_tc, False, active_tc, active_ta)
                    collect_into(stmt.orelse, target_set, in_tc, False, active_tc, active_ta)
                else:
                    target_set.difference_update(may_delete_during([stmt]))
            elif isinstance(stmt, ast.Match):
                if include_tc:
                    for case in stmt.cases:
                        collect_into(case.body, target_set, in_tc, False, active_tc, active_ta)
                else:
                    target_set.difference_update(may_delete_during([stmt]))

    names: set[str] = set()
    collect_into(tree.body, names, False, True)
    if not visiting:
        exported_cache[cache_key] = names
    return names

def _check_stmt_list(
    stmts: list[ast.AST],
    *,
    rel_s: str,
    pkg_parts: list[str],
    active_tc: set[str],
    active_ta: set[str],
    scope_tc: set[str],
    scope_ta: set[str],
    scope_def_idx: dict[str, int] | None,
    in_tc: bool,
    outer_fn_tc: set[str],
    outer_fn_ta: set[str],
    mod_tc: set[str],
    mod_ta: set[str],
    tc_attr_mutated: bool = False,
) -> None:
    for idx, stmt in enumerate(stmts):
        cur_tc = set(active_tc)
        cur_ta = set(active_ta)
        if scope_def_idx is not None:
            cur_tc |= {n for n in scope_tc if scope_def_idx[n] < idx}
            cur_ta |= {n for n in scope_ta if scope_def_idx[n] < idx}
        _check_stmt(
            stmt,
            rel_s=rel_s,
            pkg_parts=pkg_parts,
            active_tc=cur_tc,
            active_ta=cur_ta,
            in_tc=in_tc,
            outer_fn_tc=outer_fn_tc,
            outer_fn_ta=outer_fn_ta,
            mod_tc=mod_tc,
            mod_ta=mod_ta,
            tc_attr_mutated=tc_attr_mutated,
        )

def _check_stmt(
    stmt: ast.AST,
    *,
    rel_s: str,
    pkg_parts: list[str],
    active_tc: set[str],
    active_ta: set[str],
    in_tc: bool,
    outer_fn_tc: set[str],
    outer_fn_ta: set[str],
    mod_tc: set[str],
    mod_ta: set[str],
    tc_attr_mutated: bool = False,
) -> None:
    if isinstance(stmt, ast.Import):
        for alias in stmt.names:
            if alias.name == "cos" or alias.name.startswith("cos."):
                if not internal_module_exists(alias.name):
                    print(f"unresolved internal import {alias.name} in {rel_s}")
                    sys.exit(2)
        return
    if isinstance(stmt, ast.ImportFrom):
        if stmt.level > 0:
            base_parts = resolve_relative_base(pkg_parts, stmt.level)
            if base_parts is None:
                print(f"relative import beyond top-level package in {rel_s}")
                sys.exit(2)
            src_mod = ".".join(base_parts + stmt.module.split(".")) if stmt.module else ".".join(base_parts)
            if not internal_module_exists(src_mod):
                print(f"unresolved relative module {'.' * stmt.level}{stmt.module or ''} -> {src_mod} in {rel_s}")
                sys.exit(2)
            for alias in stmt.names:
                if alias.name == "*":
                    continue
                sub_cand = f"{src_mod}.{alias.name}"
                if not internal_module_exists(sub_cand) and alias.name not in exported_names(src_mod, include_tc=in_tc):
                    print(f"unresolved relative member {alias.name} from {src_mod} in {rel_s}")
                    sys.exit(2)
        elif stmt.module and (stmt.module == "cos" or stmt.module.startswith("cos.")):
            if not internal_module_exists(stmt.module):
                print(f"unresolved internal module {stmt.module} in {rel_s}")
                sys.exit(2)
            for alias in stmt.names:
                if alias.name == "*":
                    continue
                sub_cand = f"{stmt.module}.{alias.name}"
                if not internal_module_exists(sub_cand) and alias.name not in exported_names(stmt.module, include_tc=in_tc):
                    print(f"unresolved internal member {alias.name} from {stmt.module} in {rel_s}")
                    sys.exit(2)
        return
    if isinstance(stmt, (ast.FunctionDef, ast.AsyncFunctionDef)):
        param_names: set[str] = {
            tp.name for tp in getattr(stmt, "type_params", ()) if getattr(tp, "name", None)
        }
        for a in (*stmt.args.posonlyargs, *stmt.args.args, *stmt.args.kwonlyargs):
            param_names.add(a.arg)
        if stmt.args.vararg:
            param_names.add(stmt.args.vararg.arg)
        if stmt.args.kwarg:
            param_names.add(stmt.args.kwarg.arg)
        local_bound, g_decls, _, fn_star = _collect_all_bindings_in_scope(stmt.body)
        _, nested_nonlocals = _collect_nested_global_and_nonlocal_writes(stmt.body)
        if fn_star or tc_attr_mutated:
            fn_local_tc, fn_local_ta, fn_def_idx = set(), set(), {}
            inherited_tc, inherited_ta = set(), set()
        else:
            fn_local_tc, fn_local_ta, fn_def_idx = _sound_scope_typing_aliases(
                stmt.body, extra_forbidden=param_names | g_decls | nested_nonlocals
            )
            # Names declared `global` resolve strictly against module globals (mod_tc/mod_ta), NEVER enclosing function locals!
            inherited_tc = (set(outer_fn_tc) - (param_names | local_bound | g_decls)) | (g_decls & mod_tc)
            inherited_ta = (set(outer_fn_ta) - (param_names | local_bound | g_decls)) | (g_decls & mod_ta)
        fn_for_nested_tc = inherited_tc | fn_local_tc
        fn_for_nested_ta = inherited_ta | fn_local_ta
        _check_stmt_list(
            stmt.body,
            rel_s=rel_s,
            pkg_parts=pkg_parts,
            active_tc=inherited_tc,
            active_ta=inherited_ta,
            scope_tc=fn_local_tc,
            scope_ta=fn_local_ta,
            scope_def_idx=fn_def_idx,
            in_tc=in_tc,
            outer_fn_tc=fn_for_nested_tc,
            outer_fn_ta=fn_for_nested_ta,
            mod_tc=mod_tc,
            mod_ta=mod_ta,
            tc_attr_mutated=tc_attr_mutated,
        )
        return
    if isinstance(stmt, ast.ClassDef):
        # In Python, a class body NEVER creates a lexically visible scope for nested classes OR methods,
        # EXCEPT PEP 695 generic `type_params` (`class C[TC]:`), which DO shadow outer names in BOTH
        # the class body AND methods/nested classes inside it!
        cls_tp_names: set[str] = {
            tp.name for tp in getattr(stmt, "type_params", ()) if getattr(tp, "name", None)
        }
        cls_outer_tc = set(outer_fn_tc) - cls_tp_names
        cls_outer_ta = set(outer_fn_ta) - cls_tp_names
        cls_bound, g_decls, _, cls_star = _collect_all_bindings_in_scope(stmt.body)
        if cls_star or tc_attr_mutated:
            cls_local_tc, cls_local_ta, cls_def_idx = set(), set(), {}
            cls_inherited_tc, cls_inherited_ta = set(), set()
        else:
            cls_local_tc, cls_local_ta, cls_def_idx = _sound_scope_typing_aliases(stmt.body, extra_forbidden=g_decls)
            cls_inherited_tc = (cls_outer_tc - (cls_bound | g_decls)) | (g_decls & mod_tc)
            cls_inherited_ta = (cls_outer_ta - (cls_bound | g_decls)) | (g_decls & mod_ta)
        _check_stmt_list(
            stmt.body,
            rel_s=rel_s,
            pkg_parts=pkg_parts,
            active_tc=cls_inherited_tc,
            active_ta=cls_inherited_ta,
            scope_tc=cls_local_tc,
            scope_ta=cls_local_ta,
            scope_def_idx=cls_def_idx,
            in_tc=in_tc,
            outer_fn_tc=cls_outer_tc,
            outer_fn_ta=cls_outer_ta,
            mod_tc=mod_tc,
            mod_ta=mod_ta,
            tc_attr_mutated=tc_attr_mutated,
        )
        return
    if isinstance(stmt, ast.If):
        pol = _tc_guard_polarity(stmt.test, active_tc, active_ta)
        if pol == 1:
            _check_stmt_list(stmt.body, rel_s=rel_s, pkg_parts=pkg_parts, active_tc=active_tc, active_ta=active_ta, scope_tc=set(), scope_ta=set(), scope_def_idx=None, in_tc=True, outer_fn_tc=outer_fn_tc, outer_fn_ta=outer_fn_ta, mod_tc=mod_tc, mod_ta=mod_ta, tc_attr_mutated=tc_attr_mutated)
            _check_stmt_list(stmt.orelse, rel_s=rel_s, pkg_parts=pkg_parts, active_tc=active_tc, active_ta=active_ta, scope_tc=set(), scope_ta=set(), scope_def_idx=None, in_tc=in_tc, outer_fn_tc=outer_fn_tc, outer_fn_ta=outer_fn_ta, mod_tc=mod_tc, mod_ta=mod_ta, tc_attr_mutated=tc_attr_mutated)
        elif pol == -1:
            _check_stmt_list(stmt.body, rel_s=rel_s, pkg_parts=pkg_parts, active_tc=active_tc, active_ta=active_ta, scope_tc=set(), scope_ta=set(), scope_def_idx=None, in_tc=in_tc, outer_fn_tc=outer_fn_tc, outer_fn_ta=outer_fn_ta, mod_tc=mod_tc, mod_ta=mod_ta, tc_attr_mutated=tc_attr_mutated)
            _check_stmt_list(stmt.orelse, rel_s=rel_s, pkg_parts=pkg_parts, active_tc=active_tc, active_ta=active_ta, scope_tc=set(), scope_ta=set(), scope_def_idx=None, in_tc=True, outer_fn_tc=outer_fn_tc, outer_fn_ta=outer_fn_ta, mod_tc=mod_tc, mod_ta=mod_ta, tc_attr_mutated=tc_attr_mutated)
        else:
            _check_stmt_list(stmt.body, rel_s=rel_s, pkg_parts=pkg_parts, active_tc=active_tc, active_ta=active_ta, scope_tc=set(), scope_ta=set(), scope_def_idx=None, in_tc=in_tc, outer_fn_tc=outer_fn_tc, outer_fn_ta=outer_fn_ta, mod_tc=mod_tc, mod_ta=mod_ta, tc_attr_mutated=tc_attr_mutated)
            _check_stmt_list(stmt.orelse, rel_s=rel_s, pkg_parts=pkg_parts, active_tc=active_tc, active_ta=active_ta, scope_tc=set(), scope_ta=set(), scope_def_idx=None, in_tc=in_tc, outer_fn_tc=outer_fn_tc, outer_fn_ta=outer_fn_ta, mod_tc=mod_tc, mod_ta=mod_ta, tc_attr_mutated=tc_attr_mutated)
        return
    if isinstance(stmt, ast.Match):
        for case in stmt.cases:
            _check_stmt_list(case.body, rel_s=rel_s, pkg_parts=pkg_parts, active_tc=active_tc, active_ta=active_ta, scope_tc=set(), scope_ta=set(), scope_def_idx=None, in_tc=in_tc, outer_fn_tc=outer_fn_tc, outer_fn_ta=outer_fn_ta, mod_tc=mod_tc, mod_ta=mod_ta, tc_attr_mutated=tc_attr_mutated)
        return
    if isinstance(stmt, (ast.For, ast.AsyncFor, ast.While, ast.With, ast.AsyncWith, *TRY_NODES)):
        for field in ("body", "orelse", "finalbody"):
            sub_list = getattr(stmt, field, None)
            if sub_list:
                _check_stmt_list(sub_list, rel_s=rel_s, pkg_parts=pkg_parts, active_tc=active_tc, active_ta=active_ta, scope_tc=set(), scope_ta=set(), scope_def_idx=None, in_tc=in_tc, outer_fn_tc=outer_fn_tc, outer_fn_ta=outer_fn_ta, mod_tc=mod_tc, mod_ta=mod_ta, tc_attr_mutated=tc_attr_mutated)
        for h in getattr(stmt, "handlers", ()):
            _check_stmt_list(h.body, rel_s=rel_s, pkg_parts=pkg_parts, active_tc=active_tc, active_ta=active_ta, scope_tc=set(), scope_ta=set(), scope_def_idx=None, in_tc=in_tc, outer_fn_tc=outer_fn_tc, outer_fn_ta=outer_fn_ta, mod_tc=mod_tc, mod_ta=mod_ta, tc_attr_mutated=tc_attr_mutated)
        return

for mod_name, (rel_s, tree) in sorted(parsed_trees.items()):
    rel_parts = list(Path(rel_s).with_suffix("").parts)
    pkg_parts = rel_parts[:-1]
    tc_attr_mutated = _module_mutates_type_checking_attr(tree)
    if tc_attr_mutated:
        sound_mod_tc, sound_mod_ta, mod_def_idx = set(), set(), {}
    else:
        nested_globals, _ = _collect_nested_global_and_nonlocal_writes(tree.body)
        sound_mod_tc, sound_mod_ta, mod_def_idx = _sound_scope_typing_aliases(tree.body, extra_forbidden=nested_globals)
    _check_stmt_list(
        tree.body,
        rel_s=rel_s,
        pkg_parts=pkg_parts,
        active_tc=set(),
        active_ta=set(),
        scope_tc=sound_mod_tc,
        scope_ta=sound_mod_ta,
        scope_def_idx=mod_def_idx,
        in_tc=False,
        outer_fn_tc=sound_mod_tc,
        outer_fn_ta=sound_mod_ta,
        mod_tc=sound_mod_tc,
        mod_ta=sound_mod_ta,
        tc_attr_mutated=tc_attr_mutated,
    )
print(len(py_rels))
PY
)" || static_rc=$?
if [ "$static_rc" -eq 0 ]; then
  ok "static Python AST & internal/relative import check passed ($static_msg module(s))"
else
  bad "static Python AST/import check failed: $static_msg"
fi

# 5b. External dependency + live isolated import check (manifest-verified modules only, preserving read-only safety)
if "$PY_BIN" -I -B -c "import pydantic" >/dev/null 2>&1; then
  py_rc=0
  py_msg="$(cd / && HOME=/nonexistent TMPDIR=/nonexistent "$PY_BIN" -I -B - "$TARGET_DIR" "$PLUGIN_MAN" <<'PY' 2>&1
import ast
import hashlib
import importlib
import importlib.util
import sys
from pathlib import Path

target = Path(sys.argv[1]).resolve()
plugin_man = Path(sys.argv[2])
expected_pkg = (target / "cos").resolve()

py_rels: set[str] = set()
for p in expected_pkg.rglob("*.py"):
    if "__pycache__" in p.parts:
        continue
    py_rels.add(p.relative_to(target).as_posix())

expected_py: dict[str, str] = {}
if plugin_man.is_file() and not plugin_man.is_symlink():
    for line in plugin_man.read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        rel_s, sha_s = line.split("\t", 1)
        if rel_s.startswith("cos/") and rel_s.endswith(".py"):
            expected_py[rel_s] = sha_s
            py_rels.add(rel_s)

# Verify external imports statically first
for rel_s in sorted(py_rels):
    full = target / rel_s
    if not full.is_file() or full.is_symlink():
        print(f"missing runtime module: {rel_s}")
        sys.exit(2)
    try:
        tree = ast.parse(full.read_text(encoding="utf-8"), filename=rel_s)
    except (OSError, SyntaxError, UnicodeDecodeError) as exc:
        print(f"syntax error in {rel_s}: {exc}")
        sys.exit(2)
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                top = alias.name.split(".")[0]
                if top != "cos" and importlib.util.find_spec(top) is None:
                    print(f"unresolved external import {alias.name} in {rel_s}")
                    sys.exit(2)
        elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
            top = node.module.split(".")[0]
            if top != "cos" and importlib.util.find_spec(top) is None:
                print(f"unresolved external import {node.module} in {rel_s}")
                sys.exit(2)

# Only execute live module imports if every cos/*.py matches trusted plugin manifest
trusted = bool(expected_py) and (set(expected_py.keys()) == py_rels)
if trusted:
    for rel_s, want_sha in expected_py.items():
        f = target / rel_s
        if not f.is_file() or f.is_symlink() or hashlib.sha256(f.read_bytes()).hexdigest() != want_sha:
            trusted = False
            break

if not trusted:
    print("UNTRUSTED_EDITED_PY")
    sys.exit(3)

sys.path.insert(0, str(target))
modules = []
for rel_s in sorted(py_rels):
    parts = list(Path(rel_s).with_suffix("").parts)
    if parts[-1] == "__init__":
        parts = parts[:-1]
    modules.append(".".join(parts))

for name in modules:
    mod = importlib.import_module(name)
    mod_file = getattr(mod, "__file__", None)
    if not mod_file:
        print(f"module {name} has no __file__")
        sys.exit(2)
    resolved = Path(mod_file).resolve()
    if not resolved.is_relative_to(expected_pkg):
        print(f"module {name} resolved outside target installation: {resolved}")
        sys.exit(2)
print(len(modules))
PY
  )" || py_rc=$?
  if [ "$py_rc" -eq 0 ]; then
    ok "live isolated import check passed for $py_msg manifest-verified module(s) ($PY_BIN)"
  elif [ "$py_rc" -eq 3 ]; then
    wrn "cos/*.py differs from plugin manifest — live import execution skipped to stay read-only"
  else
    bad "live Python runtime verification failed ($PY_BIN): $py_msg"
  fi
else
  wrn "pydantic not installed in $PY_BIN — skipped live Python runtime import check"
fi

# 6. Beads CLI check
if command -v bd >/dev/null 2>&1; then
  ok "bd CLI available: $(bd version 2>&1 | head -n1)"
else
  wrn "bd not found on PATH — install with: npm install -g @beads/bd"
fi

printf '==== mvp-cos doctor RESULT: %s passed, %s warnings, %s failed ====\n' "$pass" "$warn" "$fail"
[ "$fail" -eq 0 ]
