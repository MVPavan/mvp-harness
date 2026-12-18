#!/usr/bin/env bash
# install-cos.sh — install, update (with verified reversible backup), or roll back mvp-cos.
#
#   CLAUDE_PLUGIN_ROOT=<plugin> CLAUDE_PROJECT_DIR=<target> bash install-cos.sh
#   CLAUDE_PLUGIN_ROOT=<plugin> CLAUDE_PROJECT_DIR=<target> bash install-cos.sh --update
#   CLAUDE_PLUGIN_ROOT=<plugin> CLAUDE_PROJECT_DIR=<target> bash install-cos.sh --rollback <backup-dir>
#
# Guarantees:
# - Installs cos/ runtime and external 1-line `when`-indexed procedures strictly outside .agents/skills/.
# - Never commits in the target repository.
# - Rejects parent-traversal (..) and symlinked ancestors on supplied target/backup paths before resolution.
# - Preflights all paths, types, symlinks, directory search/write permissions, manifests, nested & root
#   effective gitignore coverage, tracked private-state files, and conflict sidecars BEFORE mutation.
# - Refuses fresh install if already installed or if a differing pre-existing .template-new sidecar exists.
# - Refuses --update without a verified/complete installed stamp.
# - Uses atomic stage-verify-rename writes for every target replacement and rollback so interrupted copies
#   never leave half-written destination files and remain safely recoverable via --rollback.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="${CLAUDE_PLUGIN_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
TARGET_DIR="${CLAUDE_PROJECT_DIR:-}"
MODE="install"
ROLLBACK_DIR=""

WORK_TMP=""
STAGED_TMPS=()
cleanup_all() {
  local f
  for f in "${STAGED_TMPS[@]:-}"; do
    [ -n "$f" ] && rm -f -- "$f" 2>/dev/null || true
  done
  [ -n "$WORK_TMP" ] && rm -rf -- "$WORK_TMP" 2>/dev/null || true
}
trap cleanup_all EXIT

die()  { printf 'install-cos FAIL: %s\n' "$1" >&2; exit 1; }
note() { printf '  %s\n' "$1"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --update) MODE="update" ;;
    --rollback)
      [ $# -ge 2 ] || die "--rollback requires <backup-dir>"
      MODE="rollback"; ROLLBACK_DIR="$2"; shift ;;
    --target)
      [ $# -ge 2 ] || die "--target requires <dir>"
      TARGET_DIR="$2"; shift ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
  shift
done

[ -n "$TARGET_DIR" ] || die "CLAUDE_PROJECT_DIR (or --target) is required"

# Reject parent traversal (..) and newlines BEFORE canonicalization, then verify ZERO symlinked ancestors.
resolve_strict_dir() {
  local raw="$1" label="$2" joined="" norm="" cur="" c parts
  case "$raw" in ""|*$'\n'*|*$'\r'*) die "invalid $label path" ;; esac
  IFS=/ read -ra parts <<< "$raw"
  for c in "${parts[@]}"; do
    [ "$c" != ".." ] || die "refusing $label with parent traversal (..): $raw"
  done
  if [ "${raw#/}" = "$raw" ]; then
    local lpwd
    lpwd="$(pwd -L; printf x)"
    lpwd="${lpwd%$'\nx'}"
    case "$lpwd" in ""|*$'\n'*|*$'\r'*) die "refusing $label from working directory containing newline or CR" ;; esac
    IFS=/ read -ra parts <<< "$lpwd"
    for c in "${parts[@]}"; do
      [ "$c" != ".." ] || die "refusing $label from working directory containing (..)"
    done
    joined="$lpwd/$raw"
  else
    joined="$raw"
  fi
  case "$joined" in *$'\n'*|*$'\r'*) die "invalid $label path" ;; esac
  IFS=/ read -ra parts <<< "${joined#/}"
  for c in "${parts[@]}"; do
    case "$c" in ""|.) continue ;; esac
    cur="$cur/$c"
    [ ! -L "$cur" ] || die "$label path or ancestor is a symlink: $raw"
    norm="$cur"
  done
  [ -n "$norm" ] || norm="/"
  [ -d "$norm" ] && [ ! -L "$norm" ] || die "$label directory does not exist or is a symlink: $raw"
  [ -r "$norm" ] && [ -x "$norm" ] || die "$label directory is not readable/searchable: $raw"
  printf '%s' "$norm"
}

TARGET_DIR="$(resolve_strict_dir "$TARGET_DIR" "target")"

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

# Ensure no component along $root/$rel is a symlink, and every existing parent dir is readable & searchable.
no_symlink_components() {
  local root="$1" rel="$2" cur="$1" i last parts
  IFS=/ read -ra parts <<< "$rel"
  last=$((${#parts[@]} - 1))
  for ((i = 0; i <= last; i++)); do
    cur="$cur/${parts[i]}"
    [ ! -L "$cur" ] || return 1
    if [ "$i" -lt "$last" ] && [ -e "$cur" ]; then
      [ -d "$cur" ] && [ -r "$cur" ] && [ -x "$cur" ] || return 1
    fi
  done
}

# Preflight writability and searchability of destination file and nearest existing ancestor directory.
check_writable_target() {
  local rel="$1" op="$2" dst="$TARGET_DIR/$1" anc
  no_symlink_components "$TARGET_DIR" "$rel" || die "target path has symlink, non-dir, or non-searchable parent: $rel"
  if [ "$op" = "write" ] && [ -e "$dst" ]; then
    [ -w "$dst" ] || die "destination file is not writable: $rel"
  fi
  anc="$(dirname "$dst")"
  while [ ! -e "$anc" ] && [ "$anc" != "$TARGET_DIR" ] && [ "$anc" != "/" ]; do
    anc="$(dirname "$anc")"
  done
  [ -d "$anc" ] && [ -w "$anc" ] && [ -x "$anc" ] && [ -r "$anc" ] || die "destination directory is not writable/searchable for: $rel"
}

# Stage copy beside destination, verify exact SHA-256, ensure recovery-compatible permissions
# when installing/updating (mode_policy="writable"), and atomically rename into place.
ATOMIC_SEQ=0
atomic_copy_verified() {
  local src="$1" dst="$2" want_sha="$3" mode_policy="${4:-writable}" dir base tmp
  dir="$(dirname "$dst")"
  base="$(basename "$dst")"
  mkdir -p "$dir"
  ATOMIC_SEQ=$((ATOMIC_SEQ + 1))
  tmp="$dir/.cos-atomic.$$.$ATOMIC_SEQ.$base"
  STAGED_TMPS+=("$tmp")
  cp -p "$src" "$tmp"
  if [ "$mode_policy" = "writable" ]; then
    chmod u+w "$tmp"
  fi
  [ "$(sha_of "$tmp")" = "$want_sha" ] || die "staged file digest mismatch before atomic install: $dst"
  mv -f "$tmp" "$dst"
}

atomic_write_text() {
  local dst="$1" text="$2" dir base tmp
  dir="$(dirname "$dst")"
  base="$(basename "$dst")"
  mkdir -p "$dir"
  ATOMIC_SEQ=$((ATOMIC_SEQ + 1))
  tmp="$dir/.cos-atomic.$$.$ATOMIC_SEQ.$base"
  STAGED_TMPS+=("$tmp")
  printf '%s' "$text" > "$tmp"
  mv -f "$tmp" "$dst"
}

REQUIRED_CORE_FILES=(
  "AGENTS.md"
  "CLAUDE.md"
  "cos/profile/AGENTS.md"
  "cos/profile/index.md"
  "cos/contracts.py"
  "cos/effects.py"
)

PRIVATE_PROBES=(
  "hub.local/probe"
  "forge-cache/probe"
  "enrollments.local.json"
  "enrollments.local.lock"
  "policy.local.yaml"
  "policy.local.lock"
  "holds.json"
  "holds.lock"
  "quarantine.json"
  "quarantine.lock"
  "attempts/probe"
  ".cos/backups/probe"
  ".cos/backups/20261218T000000Z-1/backup-manifest.sha256"
  ".cos/backups/20261218T000000Z-1/files/AGENTS.md"
  ".cos/probe.lock"
  "cos.lock"
  "hub.lock"
  "forge.lock"
  "forge-cache.lock"
  ".hub-sync.lock"
  "repairs.lock"
  "operations.lock"
)

# Unconditionally validate .cos/backups/ entries on BOTH Git and non-Git targets before mutation:
# rejects symlinks, non-regular files (e.g., FIFOs), and CR/LF in directory or file names.
validate_existing_backups() {
  local out rc=0
  out="$(python3 -B - "$TARGET_DIR" <<'PY' 2>&1
import os, sys
from pathlib import Path

target = Path(sys.argv[1])
bdir = target / ".cos" / "backups"
if bdir.is_symlink():
    sys.exit("unsupported symlink at .cos/backups")
if not bdir.exists():
    sys.exit(0)
if not bdir.is_dir():
    sys.exit(".cos/backups is not a directory")
def _on_err(exc: OSError) -> None:
    raise exc
for dirpath, dirnames, filenames in os.walk(bdir, followlinks=False, onerror=_on_err):
    dp = Path(dirpath)
    for d in sorted(dirnames):
        p = dp / d
        if "\n" in d or "\r" in d:
            sys.exit("unsupported newline/CR in .cos/backups directory name")
        if p.is_symlink() or not p.is_dir():
            sys.exit(f"unsupported symlink or non-dir inside .cos/backups: {p.relative_to(target).as_posix()}")
    for fn in sorted(filenames):
        p = dp / fn
        if "\n" in fn or "\r" in fn:
            sys.exit("unsupported newline/CR in .cos/backups filename")
        if p.is_symlink() or not p.is_file():
            sys.exit(f"unsupported symlink or non-regular entry inside .cos/backups: {p.relative_to(target).as_posix()}")
PY
  )" || rc=$?
  [ "$rc" -eq 0 ] || die "backup directory preflight failed: $out"
}

# Evaluate effective gitignore coverage in Python (NUL-safe, mirrors ALL target nested .gitignore
# files including inside .cos/backups/, preserves exact raw core.excludesFile without semantic
# path normalization, evaluates prospective excludes files affected by rollback, honors empty
# local overrides & core.ignoreCase, and fails closed on any git ls-files error or visible file).
eval_effective_gitignore() {
  local root_gi="$1" chk_dir="$2"
  shift 2
  local extra_paths=("$@") out rc=0
  UNIGNORED_OUT=""
  rm -rf -- "$chk_dir"
  mkdir -p "$chk_dir"
  out="$(python3 -B - "$TARGET_DIR" "$root_gi" "$chk_dir" "${PLANNED_BACKUP_GI_REL:-}" "${PLANNED_BACKUP_GI_SRC:-}" "${#PRIVATE_PROBES[@]}" "${PRIVATE_PROBES[@]}" "${extra_paths[@]}" <<'PY' 2>&1
import os
import shutil
import subprocess
import sys
from pathlib import Path

target = Path(sys.argv[1])
root_gi_arg = sys.argv[2]
chk_dir = Path(sys.argv[3])
planned_gi_rel = sys.argv[4]
planned_gi_src = sys.argv[5]
n_priv = int(sys.argv[6])
priv_probes = sys.argv[7 : 7 + n_priv]
extra_paths = [p for p in sys.argv[7 + n_priv :] if p]

def run_git(repo: Path, args: list[str], *, check: bool = True) -> subprocess.CompletedProcess[bytes]:
    p = subprocess.run(["git", "-C", str(repo), *args], capture_output=True, check=False)
    if check and p.returncode != 0:
        err = p.stderr.decode("utf-8", errors="replace").strip()
        raise RuntimeError(f"git {' '.join(args)} failed (rc={p.returncode}): {err}")
    return p

run_git(chk_dir, ["init", "-q"])

# Mirror target effective core.ignoreCase
p_ic = run_git(target, ["config", "--bool", "core.ignoreCase"], check=False)
if p_ic.returncode == 0:
    ic_val = p_ic.stdout.decode("utf-8", errors="replace").strip()
    if ic_val in ("true", "false"):
        run_git(chk_dir, ["config", "core.ignoreCase", ic_val])
elif p_ic.returncode != 1:
    raise RuntimeError(f"git config core.ignoreCase failed (rc={p_ic.returncode})")

# Compute worktree root & relative subdir so anchored patterns & ancestor .gitignore match actual Git
wt_root_bytes = run_git(target, ["rev-parse", "--show-toplevel"]).stdout.removesuffix(b"\n")
wt_root = Path(os.fsdecode(wt_root_bytes))
rel_sub = target.resolve().relative_to(wt_root.resolve())
chk_target = (chk_dir / rel_sub) if rel_sub != Path(".") else chk_dir
chk_target.mkdir(parents=True, exist_ok=True)

target_root_gi = target / ".gitignore"

# Copy prospective target .gitignore FIRST so any symlinked ignore file or excludesFile pointing at it uses prospective bytes
prospective_root_gi = chk_target / ".gitignore"
if root_gi_arg and Path(root_gi_arg).is_file():
    shutil.copyfile(root_gi_arg, prospective_root_gi)

def mirror_ignore_file(src: Path, dst: Path, *, follow_symlinks: bool) -> None:
    """Mirror an effective Git ignore/exclude file.

    Git follows symlinks for `.git/info/exclude` (`follow_symlinks=True`) but opens worktree
    `.gitignore` files with O_NOFOLLOW and ignores symlinked worktree `.gitignore` files
    (`follow_symlinks=False`).
    """
    if not (src.exists() or src.is_symlink()):
        return
    if src.is_symlink() and not follow_symlinks:
        # Match Git: symlinked worktree .gitignore files are NOT read by Git -> skip in mirror!
        return
    if os.path.isfile(src):
        if target_root_gi.exists() and os.path.samefile(src, target_root_gi):
            if prospective_root_gi.is_file():
                dst.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(prospective_root_gi, dst)
        else:
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(src, dst)
    elif os.path.exists(src):
        # Exists (or symlink resolves) to a non-regular file (directory, FIFO, device) -> fail closed!
        raise RuntimeError(f"refusing non-regular ignore/exclude file: {src}")

# Mirror ancestor .gitignore files between worktree root and target (worktree .gitignore: do NOT follow symlinks!)
for depth in range(len(rel_sub.parts)):
    anc_rel = Path(*rel_sub.parts[:depth]) if depth else Path(".")
    anc_gi = (wt_root / anc_rel / ".gitignore") if depth else (wt_root / ".gitignore")
    dst = (chk_dir / anc_rel / ".gitignore") if depth else (chk_dir / ".gitignore")
    mirror_ignore_file(anc_gi, dst, follow_symlinks=False)

# Mirror target effective core.excludesFile using Git's own `--path -z --get` expansion
# and resolving relative paths against the Git worktree root (matching Git's exact behavior).
p_ex = run_git(target, ["config", "--path", "-z", "--get", "core.excludesFile"], check=False)
if p_ex.returncode == 0:
    ex_bytes = p_ex.stdout.removesuffix(b"\x00")
    if ex_bytes == b"":
        # Explicitly empty local override disables any global core.excludesFile
        run_git(chk_dir, ["config", "core.excludesFile", ""])
    else:
        ex_str = os.fsdecode(ex_bytes)
        # Preserve exact unnormalized lookup (NO lexical .. collapse!); relative paths resolve against worktree root
        if os.path.isabs(ex_str):
            exact_path = ex_str
        else:
            exact_path = os.path.join(os.fsdecode(wt_root), ex_str)
        # Kernel-level regular-file check (fails on trailing newline, trailing slash, missing/../file)
        if os.path.isfile(exact_path):
            if target_root_gi.exists() and os.path.samefile(exact_path, target_root_gi):
                # Excludes file IS the target .gitignore -> evaluate using prospective content!
                if prospective_root_gi.is_file():
                    run_git(chk_dir, ["config", "core.excludesFile", str(prospective_root_gi)])
                else:
                    run_git(chk_dir, ["config", "core.excludesFile", ""])
            else:
                run_git(chk_dir, ["config", "core.excludesFile", exact_path])
        else:
            # Unreadable/non-existent/malformed excludes path -> Git ignores it; ensure scratch doesn't inherit global!
            run_git(chk_dir, ["config", "core.excludesFile", ""])
elif p_ex.returncode != 1:
    # Includes rc=128 (e.g. fatal: failed to expand user dir in ~no_such_user/...) -> fail closed!
    err = p_ex.stderr.decode("utf-8", errors="replace").strip()
    raise RuntimeError(f"git config --path core.excludesFile failed (rc={p_ex.returncode}): {err}")

# Mirror .git/info/exclude (Git DOES follow symlinks here!)
p_info_ex = run_git(target, ["rev-parse", "--git-path", "info/exclude"], check=True)
info_ex_str = os.fsdecode(p_info_ex.stdout.removesuffix(b"\n"))
info_ex = Path(info_ex_str) if os.path.isabs(info_ex_str) else (target / info_ex_str)
mirror_ignore_file(info_ex, chk_dir / ".git" / "info" / "exclude", follow_symlinks=True)

# Collect ALL existing regular files under .cos/backups/ (already validated by validate_existing_backups)
existing_backup_files: list[str] = []
bdir = target / ".cos" / "backups"
if bdir.is_dir() and not bdir.is_symlink():
    def _on_err(exc: OSError) -> None:
        raise exc
    for dirpath, dirnames, filenames in os.walk(bdir, followlinks=False, onerror=_on_err):
        dp = Path(dirpath)
        for fn in sorted(filenames):
            p = dp / fn
            existing_backup_files.append(p.relative_to(target).as_posix())

# Mirror ALL nested worktree .gitignore files from target (Git ignores symlinked .gitignore -> follow_symlinks=False)
def _on_err_walk(exc: OSError) -> None:
    raise exc
for dirpath, dirnames, filenames in os.walk(target, followlinks=False, onerror=_on_err_walk):
    dp = Path(dirpath)
    dirnames[:] = [d for d in sorted(dirnames) if d != ".git" and not (dp / d).is_symlink()]
    if ".gitignore" in filenames:
        p = dp / ".gitignore"
        rel = p.relative_to(target).as_posix()
        if rel != ".gitignore":
            mirror_ignore_file(p, chk_target / rel, follow_symlinks=False)

if planned_gi_rel and planned_gi_src and Path(planned_gi_src).is_file():
    dst = chk_target / planned_gi_rel
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(planned_gi_src, dst)

all_probes = list(dict.fromkeys([*priv_probes, *existing_backup_files, *extra_paths]))
for probe in all_probes:
    dst = chk_target / probe
    dst.parent.mkdir(parents=True, exist_ok=True)
    if not dst.exists():
        dst.write_bytes(b"")

p_ls = run_git(chk_target, ["ls-files", "-z", "--others", "--exclude-standard", "--", *all_probes])
visible = [c.decode("utf-8", errors="replace") for c in p_ls.stdout.split(b"\x00") if c]
if visible:
    print("UNIGNORED:" + ", ".join(visible))
    sys.exit(3)
sys.exit(0)
PY
  )" || rc=$?
  if [ "$rc" -eq 0 ]; then
    return 0
  elif [ "$rc" -eq 3 ]; then
    UNIGNORED_OUT="${out#UNIGNORED:}"
    return 1
  else
    die "gitignore/backup preflight failed: $out"
  fi
}

COS_TRACKED_STATE_SPECS=(
  "hub.local"
  "forge-cache"
  "enrollments.local.json"
  "enrollments.local.lock"
  "policy.local.yaml"
  "policy.local.lock"
  "holds.json"
  "holds.lock"
  "quarantine.json"
  "quarantine.lock"
  "attempts"
  ".cos/backups"
  ".cos/*.lock"
  "cos.lock"
  "hub.lock"
  "forge.lock"
  "forge-cache.lock"
  ".hub-sync.lock"
  "repairs.lock"
  "operations.lock"
)

is_git_worktree() {
  local out rc=0 cur="$TARGET_DIR" has_anc_git=0
  out="$(git -C "$TARGET_DIR" rev-parse --is-inside-work-tree 2>&1)" || rc=$?
  if [ "$rc" -eq 0 ] && [ "$out" = "true" ]; then
    return 0
  fi
  while :; do
    if [ -e "$cur/.git" ] || [ -L "$cur/.git" ]; then
      has_anc_git=1
      break
    fi
    [ "$cur" = "/" ] && break
    cur="${cur%/*}"
    [ -n "$cur" ] || cur="/"
  done
  if [ "$has_anc_git" -eq 1 ]; then
    die "target is inside a .git tree but git rev-parse failed (damaged repository or git config?): $out"
  fi
  if [ "$rc" -ne 0 ]; then
    case "$out" in
      *"not a git repository"*) return 1 ;;
      *) die "git rev-parse failed unexpectedly: $out" ;;
    esac
  fi
  return 1
}

check_no_tracked_private_state() {
  if is_git_worktree; then
    local tracked rc=0
    tracked="$(git -C "$TARGET_DIR" ls-files -- "${COS_TRACKED_STATE_SPECS[@]}" 2>&1)" || rc=$?
    if [ "$rc" -ne 0 ]; then
      die "git ls-files failed (damaged Git index?): $tracked"
    fi
    [ -z "$tracked" ] || die "COS private-state file(s) are already tracked in Git index ($(printf '%s' "$tracked" | tr '\n' ' ')); untrack them first"
  fi
}

list_existing_backup_files() {
  python3 -B - "$TARGET_DIR" <<'PY'
import os, sys
from pathlib import Path
root = Path(sys.argv[1])
bdir = root / ".cos" / "backups"
def _on_err(exc):
    raise exc
if bdir.is_dir() and not bdir.is_symlink():
    for dirpath, dirnames, filenames in os.walk(bdir, followlinks=False, onerror=_on_err):
        dp = Path(dirpath)
        dirnames[:] = [d for d in sorted(dirnames) if not (dp / d).is_symlink()]
        for fn in sorted(filenames):
            p = dp / fn
            if not p.is_symlink():
                print(p.relative_to(root).as_posix())
PY
}

# --- Rollback mode ------------------------------------------------------------
if [ "$MODE" = "rollback" ]; then
  ROLLBACK_DIR="$(resolve_strict_dir "$ROLLBACK_DIR" "backup")"
  B_META="$ROLLBACK_DIR/backup-meta.sha256"
  B_MAN="$ROLLBACK_DIR/backup-manifest.sha256"
  B_POST="$ROLLBACK_DIR/post-update-state.sha256"
  B_STATUS="$ROLLBACK_DIR/update-status.txt"
  B_FILES="$ROLLBACK_DIR/files"

  [ -f "$B_META" ] && [ ! -L "$B_META" ] || die "missing backup-meta.sha256 in $ROLLBACK_DIR"
  [ -f "$B_MAN" ] && [ ! -L "$B_MAN" ] || die "missing backup-manifest.sha256 in $ROLLBACK_DIR"
  [ -f "$B_POST" ] && [ ! -L "$B_POST" ] || die "missing post-update-state.sha256 in $ROLLBACK_DIR"
  [ -d "$B_FILES" ] && [ ! -L "$B_FILES" ] || die "missing files/ dir in $ROLLBACK_DIR"
  [ -w "$ROLLBACK_DIR" ] || die "backup dir is not writable: $ROLLBACK_DIR"

  OP_STATUS="COMMITTED"
  if [ -e "$B_STATUS" ] || [ -L "$B_STATUS" ]; then
    [ -f "$B_STATUS" ] && [ ! -L "$B_STATUS" ] || die "update-status.txt is not a regular file"
    OP_STATUS="$(tr -d '\r\n' < "$B_STATUS")"
  fi
  case "$OP_STATUS" in
    COMMITTED|IN_PROGRESS|ROLLBACK_IN_PROGRESS) ;;
    ROLLED_BACK) die "backup has already been rolled back ($ROLLBACK_DIR)" ;;
    *) die "unknown update-status.txt state: $OP_STATUS" ;;
  esac

  # 1. Verify metadata digests BEFORE reading manifests
  meta_man_seen=0; meta_post_seen=0
  while IFS=$'\t' read -r mname msha extra || [ -n "${mname:-}" ]; do
    case "$mname" in '#'*|'') continue ;; esac
    [ -z "${extra:-}" ] || die "malformed row in backup-meta.sha256"
    valid_sha "${msha:-}" || die "invalid SHA-256 in backup-meta.sha256 for $mname"
    case "$mname" in
      backup-manifest.sha256)
        [ "$meta_man_seen" -eq 0 ] || die "duplicate backup-manifest.sha256 in backup-meta.sha256"
        [ "$(sha_of "$B_MAN")" = "$msha" ] || die "backup-manifest.sha256 checksum mismatch"
        meta_man_seen=1 ;;
      post-update-state.sha256)
        [ "$meta_post_seen" -eq 0 ] || die "duplicate post-update-state.sha256 in backup-meta.sha256"
        [ "$(sha_of "$B_POST")" = "$msha" ] || die "post-update-state.sha256 checksum mismatch"
        meta_post_seen=1 ;;
      *) die "unexpected entry in backup-meta.sha256: $mname" ;;
    esac
  done < "$B_META"
  [ "$meta_man_seen" -eq 1 ] && [ "$meta_post_seen" -eq 1 ] || die "incomplete backup-meta.sha256"

  # 2. Preflight EVERY backed-up file digest & path safety
  declare -A BACKUP_SHA=()
  while IFS=$'\t' read -r rel want_sha extra || [ -n "${rel:-}" ]; do
    case "$rel" in '#'*|'') continue ;; esac
    [ -z "${extra:-}" ] || die "malformed row in backup-manifest.sha256"
    safe_rel "$rel" || die "unsafe relative path in backup manifest: $rel"
    valid_sha "${want_sha:-}" || die "invalid SHA-256 in backup manifest: $rel"
    [ -z "${BACKUP_SHA[$rel]:-}" ] || die "duplicate path in backup manifest: $rel"
    no_symlink_components "$B_FILES" "$rel" || die "backup file traverses symlink: $rel"
    src="$B_FILES/$rel"
    [ -f "$src" ] && [ ! -L "$src" ] || die "backup file missing or non-regular: $rel"
    [ "$(sha_of "$src")" = "$want_sha" ] || die "backup checksum mismatch for $rel"
    no_symlink_components "$TARGET_DIR" "$rel" || die "target path traverses symlink or non-dir: $rel"
    BACKUP_SHA["$rel"]="$want_sha"
  done < "$B_MAN"
  [ "${#BACKUP_SHA[@]}" -gt 0 ] || die "backup-manifest.sha256 is empty"

  # 3. Preflight EVERY target state AND writability BEFORE mutating anything!
  declare -A POST_KIND=()
  ADDED_TO_REMOVE=()
  RESTORE_ORDER=()
  while IFS=$'\t' read -r kind rel post_sha extra || [ -n "${kind:-}" ]; do
    case "$kind" in '#'*|'') continue ;; esac
    [ -z "${extra:-}" ] || die "malformed row in post-update-state.sha256"
    safe_rel "${rel:-}" || die "unsafe relative path in post-update-state.sha256: ${rel:-}"
    [ -z "${POST_KIND[$rel]:-}" ] || die "duplicate path in post-update-state.sha256: $rel"
    no_symlink_components "$TARGET_DIR" "$rel" || die "target path traverses symlink or non-dir: $rel"
    dst="$TARGET_DIR/$rel"
    case "$kind" in
      restored)
        [ -n "${BACKUP_SHA[$rel]:-}" ] || die "post-update-state references unbacked path: $rel"
        pre_sha="${BACKUP_SHA[$rel]}"
        if [ "$OP_STATUS" = "COMMITTED" ]; then
          if [ "${post_sha:-}" = "ABSENT" ]; then
            [ ! -e "$dst" ] && [ ! -L "$dst" ] || die "refusing destructive rollback: retired file $rel was recreated after update"
          else
            valid_sha "${post_sha:-}" || die "invalid post-update SHA-256 for $rel"
            [ -f "$dst" ] && [ ! -L "$dst" ] || die "refusing destructive rollback: $rel is missing or non-regular"
            [ "$(sha_of "$dst")" = "$post_sha" ] || die "refusing destructive rollback: $rel was modified after update"
          fi
          check_writable_target "$rel" "write"
          RESTORE_ORDER+=("$rel")
        else
          if [ ! -e "$dst" ] && [ ! -L "$dst" ]; then
            [ "${post_sha:-}" = "ABSENT" ] || die "refusing recovery rollback: $rel is missing in unexpected state"
            check_writable_target "$rel" "write"
            RESTORE_ORDER+=("$rel")
          else
            [ -f "$dst" ] && [ ! -L "$dst" ] || die "refusing recovery rollback: $rel is not a regular file"
            cur="$(sha_of "$dst")"
            if [ "$cur" = "$pre_sha" ]; then
              :
            elif [ "${post_sha:-}" != "ABSENT" ] && valid_sha "${post_sha:-}" && [ "$cur" = "$post_sha" ]; then
              check_writable_target "$rel" "write"
              RESTORE_ORDER+=("$rel")
            else
              die "refusing recovery rollback: $rel has unexpected user edits"
            fi
          fi
        fi
        ;;
      added)
        [ -z "${BACKUP_SHA[$rel]:-}" ] || die "added path unexpectedly present in backup-manifest.sha256: $rel"
        valid_sha "${post_sha:-}" || die "invalid post-update SHA-256 for added file $rel"
        if [ "$OP_STATUS" = "COMMITTED" ]; then
          [ -f "$dst" ] && [ ! -L "$dst" ] || die "refusing destructive rollback: added file $rel is missing or non-regular"
          [ "$(sha_of "$dst")" = "$post_sha" ] || die "refusing destructive rollback: added file $rel was modified after update"
          check_writable_target "$rel" "remove"
          ADDED_TO_REMOVE+=("$rel")
        else
          if [ ! -e "$dst" ] && [ ! -L "$dst" ]; then
            :
          else
            [ -f "$dst" ] && [ ! -L "$dst" ] || die "refusing recovery rollback: added file $rel is non-regular"
            [ "$(sha_of "$dst")" = "$post_sha" ] || die "refusing recovery rollback: added file $rel was modified"
            check_writable_target "$rel" "remove"
            ADDED_TO_REMOVE+=("$rel")
          fi
        fi
        ;;
      *) die "unknown kind in post-update-state.sha256: $kind" ;;
    esac
    POST_KIND["$rel"]="$kind"
  done < "$B_POST"

  for rel in "${!BACKUP_SHA[@]}"; do
    [ "${POST_KIND[$rel]:-}" = "restored" ] || die "incomplete post-update-state.sha256: missing $rel"
  done

  # 3b. Unconditionally validate existing .cos/backups/ entries, root .gitignore type,
  # target Git index health, AND prospective gitignore coverage before mutating!
  validate_existing_backups
  if [ -e "$TARGET_DIR/.gitignore" ] || [ -L "$TARGET_DIR/.gitignore" ]; then
    [ -f "$TARGET_DIR/.gitignore" ] && [ ! -L "$TARGET_DIR/.gitignore" ] || die "refusing rollback: .gitignore is a symlink or non-regular file"
  fi
  check_no_tracked_private_state
  if is_git_worktree; then
    WORK_TMP="$(mktemp -d)"
    RB_EXTRA_PATHS=()
    case "$ROLLBACK_DIR" in
      "$TARGET_DIR"/*)
        rb_rel="${ROLLBACK_DIR#"$TARGET_DIR"/}"
        RB_EXTRA_PATHS+=("$rb_rel/update-status.txt")
        ;;
    esac
    prospective_gi="$TARGET_DIR/.gitignore"
    [ -n "${BACKUP_SHA[.gitignore]:-}" ] && prospective_gi="$B_FILES/.gitignore"
    if ! eval_effective_gitignore "$prospective_gi" "$WORK_TMP/gi-check-rb" "${RB_EXTRA_PATHS[@]}"; then
      die "refusing rollback: resulting .gitignore leaves private state or backups exposed ($UNIGNORED_OUT)"
    fi
  fi

  # 4. Execute atomic rollback ONLY after 100% preflight passed
  atomic_write_text "$B_STATUS" $'ROLLBACK_IN_PROGRESS\n'
  removed=0
  for rel in "${ADDED_TO_REMOVE[@]}"; do
    rm -f -- "$TARGET_DIR/$rel"
    removed=$((removed + 1))
  done

  restored=0
  for rel in "${RESTORE_ORDER[@]}"; do
    dst="$TARGET_DIR/$rel"
    atomic_copy_verified "$B_FILES/$rel" "$dst" "${BACKUP_SHA[$rel]}" "preserve"
    restored=$((restored + 1))
  done

  atomic_write_text "$B_STATUS" $'ROLLED_BACK\n'
  printf 'OK rollback complete: %s file(s) restored, %s added file(s) removed from %s\n' "$restored" "$removed" "$ROLLBACK_DIR"
  exit 0
fi

# --- Install / Update mode ----------------------------------------------------
[ -d "$PLUGIN_DIR" ] && [ ! -L "$PLUGIN_DIR" ] || die "plugin directory missing or symlink: $PLUGIN_DIR"
PLUGIN_DIR="$(cd "$PLUGIN_DIR" && pwd)"
TPL_DIR="$PLUGIN_DIR/template"
TPL_MAN="$TPL_DIR/cos-manifest.txt"
[ -f "$TPL_MAN" ] && [ ! -L "$TPL_MAN" ] || die "plugin template missing cos-manifest.txt: $TPL_MAN"
[ -f "$PLUGIN_DIR/.claude-plugin/plugin.json" ] && [ ! -L "$PLUGIN_DIR/.claude-plugin/plugin.json" ] \
  || die "plugin missing .claude-plugin/plugin.json"

VERSION="$(python3 -B -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["version"])' "$PLUGIN_DIR/.claude-plugin/plugin.json")"

STAMP_DIR="$TARGET_DIR/.cos"
STAMP_FILE="$STAMP_DIR/cos-manifest.txt"
STAMP_META="$STAMP_DIR/cos-manifest.sha256"
VER_FILE="$STAMP_DIR/cos-version.txt"
BACKUPS_ROOT="$STAMP_DIR/backups"
GITIGNORE="$TARGET_DIR/.gitignore"

# --- Complete pre-mutation preflight (ZERO writes before this completes) ------
if [ -e "$STAMP_DIR" ] || [ -L "$STAMP_DIR" ]; then
  [ -d "$STAMP_DIR" ] && [ ! -L "$STAMP_DIR" ] && [ -r "$STAMP_DIR" ] && [ -x "$STAMP_DIR" ] || die ".cos is a symlink, non-directory, or non-searchable; refusing"
fi
if [ -e "$BACKUPS_ROOT" ] || [ -L "$BACKUPS_ROOT" ]; then
  [ -d "$BACKUPS_ROOT" ] && [ ! -L "$BACKUPS_ROOT" ] && [ -r "$BACKUPS_ROOT" ] && [ -x "$BACKUPS_ROOT" ] || die ".cos/backups is a symlink, non-directory, or non-searchable; refusing"
fi
if [ -e "$STAMP_FILE" ] || [ -L "$STAMP_FILE" ]; then
  [ -f "$STAMP_FILE" ] && [ ! -L "$STAMP_FILE" ] || die ".cos/cos-manifest.txt is a symlink or non-regular file; refusing"
fi
if [ -e "$STAMP_META" ] || [ -L "$STAMP_META" ]; then
  [ -f "$STAMP_META" ] && [ ! -L "$STAMP_META" ] || die ".cos/cos-manifest.sha256 is a symlink or non-regular file; refusing"
fi
if [ -e "$VER_FILE" ] || [ -L "$VER_FILE" ]; then
  [ -f "$VER_FILE" ] && [ ! -L "$VER_FILE" ] || die ".cos/cos-version.txt is a symlink or non-regular file; refusing"
fi
if [ -e "$GITIGNORE" ] || [ -L "$GITIGNORE" ]; then
  [ -f "$GITIGNORE" ] && [ ! -L "$GITIGNORE" ] || die ".gitignore is a symlink or non-regular file; refusing"
fi

declare -A TPL_SHA=()
TPL_ORDER=()
while IFS=$'\t' read -r rel want_sha extra || [ -n "${rel:-}" ]; do
  case "$rel" in '#'*|'') continue ;; esac
  [ -z "${extra:-}" ] || die "malformed row in template manifest"
  safe_rel "$rel" || die "unsafe relative path in template manifest: $rel"
  valid_sha "${want_sha:-}" || die "invalid SHA-256 in template manifest: $rel"
  [ -z "${TPL_SHA[$rel]:-}" ] || die "duplicate path in template manifest: $rel"
  case "$rel" in .agents/skills/*|.claude/skills/*) die "refusing COS template path under skills/: $rel" ;; esac
  no_symlink_components "$TPL_DIR" "$rel" || die "template path traverses symlink: $rel"
  src="$TPL_DIR/$rel"
  [ -f "$src" ] && [ ! -L "$src" ] || die "template file missing or non-regular: $rel"
  [ "$(sha_of "$src")" = "$want_sha" ] || die "template SHA-256 mismatch: $rel"
  no_symlink_components "$TARGET_DIR" "$rel" || die "target path has symlink, non-dir, or non-searchable parent: $rel"
  dst="$TARGET_DIR/$rel"
  if [ -e "$dst" ] || [ -L "$dst" ]; then
    [ -f "$dst" ] && [ ! -L "$dst" ] || die "existing target path is not a regular file: $rel"
  fi
  TPL_SHA["$rel"]="$want_sha"
  TPL_ORDER+=("$rel")
done < "$TPL_MAN"
[ "${#TPL_ORDER[@]}" -gt 0 ] || die "plugin template cos-manifest.txt is empty"

declare -A OLD_SHA=()
if [ "$MODE" = "install" ]; then
  [ ! -e "$STAMP_FILE" ] && [ ! -L "$STAMP_FILE" ] \
    || die "mvp-cos is already installed (.cos/cos-manifest.txt exists); run with --update for a backed-up upgrade"
else
  [ -f "$STAMP_FILE" ] && [ ! -L "$STAMP_FILE" ] \
    || die "--update requires an existing .cos/cos-manifest.txt (run fresh install first)"
  if [ -f "$STAMP_META" ]; then
    read -r want_msha want_mcnt extra < "$STAMP_META" || die "unreadable .cos/cos-manifest.sha256"
    [ -z "${extra:-}" ] && valid_sha "${want_msha:-}" || die "malformed .cos/cos-manifest.sha256"
    [ "$(sha_of "$STAMP_FILE")" = "$want_msha" ] || die "installed .cos/cos-manifest.txt was truncated or modified (sha256 mismatch)"
  fi
  old_proc_count=0
  while IFS=$'\t' read -r rel h extra || [ -n "${rel:-}" ]; do
    case "$rel" in '#'*|'') continue ;; esac
    [ -z "${extra:-}" ] || die "malformed row in installed .cos/cos-manifest.txt"
    safe_rel "$rel" || die "unsafe relative path in installed .cos/cos-manifest.txt: $rel"
    valid_sha "${h:-}" || die "invalid SHA-256 in installed .cos/cos-manifest.txt: $rel"
    [ -z "${OLD_SHA[$rel]:-}" ] || die "duplicate path in installed .cos/cos-manifest.txt: $rel"
    no_symlink_components "$TARGET_DIR" "$rel" || die "installed manifest path traverses symlink or non-dir: $rel"
    dst="$TARGET_DIR/$rel"
    if [ -e "$dst" ] || [ -L "$dst" ]; then
      [ -f "$dst" ] && [ ! -L "$dst" ] || die "existing stamped target path is not a regular file: $rel"
    fi
    OLD_SHA["$rel"]="$h"
    case "$rel" in cos/profile/procedures/*.md) old_proc_count=$((old_proc_count + 1)) ;; esac
  done < "$STAMP_FILE"
  [ "${#OLD_SHA[@]}" -gt 0 ] || die "installed .cos/cos-manifest.txt is empty"
  if [ -f "$STAMP_META" ]; then
    [ "${#OLD_SHA[@]}" = "${want_mcnt:-}" ] || die "installed .cos/cos-manifest.txt row count mismatch"
  else
    # Legacy stamp without cos-manifest.sha256: fail-closed traversal requiring every on-disk cos/**/*.py and procedure *.md!
    local_disk_list="$(python3 -B - "$TARGET_DIR" <<'PY'
import os, sys
from pathlib import Path
root = Path(sys.argv[1])
cos_dir = root / "cos"
def _on_err(exc):
    raise exc
if cos_dir.is_dir() and not cos_dir.is_symlink():
    for dirpath, dirnames, filenames in os.walk(cos_dir, followlinks=False, onerror=_on_err):
        dp = Path(dirpath)
        dirnames[:] = [d for d in sorted(dirnames) if d != "__pycache__" and not (dp / d).is_symlink()]
        for fn in sorted(filenames):
            p = dp / fn
            if p.is_symlink():
                continue
            rel = p.relative_to(root).as_posix()
            if fn.endswith(".py") or (rel.startswith("cos/profile/procedures/") and fn.endswith(".md")):
                print(rel)
PY
    )" || die "failed to enumerate cos/ directory for legacy stamp verification (unreadable directory?)"
    while IFS= read -r disk_rel; do
      [ -n "$disk_rel" ] || continue
      [ -n "${OLD_SHA[$disk_rel]:-}" ] || die "legacy .cos/cos-manifest.txt is incomplete/truncated (omits on-disk file $disk_rel)"
    done <<< "$local_disk_list"
  fi
  for req in "${REQUIRED_CORE_FILES[@]}"; do
    [ -n "${OLD_SHA[$req]:-}" ] || die "installed .cos/cos-manifest.txt is incomplete (missing core entry $req)"
  done
  [ "$old_proc_count" -gt 0 ] || die "installed .cos/cos-manifest.txt is incomplete (no procedure entries)"
fi

# Plan exact operations & preflight every conflict sidecar and destination writability
declare -A PLANNED_ACTION=()
for rel in "${TPL_ORDER[@]}"; do
  want_sha="${TPL_SHA[$rel]}"
  dst="$TARGET_DIR/$rel"
  if [ ! -e "$dst" ] && [ ! -L "$dst" ]; then
    PLANNED_ACTION["$rel"]="add"
    check_writable_target "$rel" "write"
  else
    cur_sha="$(sha_of "$dst")"
    if [ "$cur_sha" = "$want_sha" ]; then
      PLANNED_ACTION["$rel"]="noop"
    elif [ "$MODE" = "update" ] && [ -n "${OLD_SHA[$rel]:-}" ] && [ "$cur_sha" = "${OLD_SHA[$rel]}" ]; then
      PLANNED_ACTION["$rel"]="update"
      check_writable_target "$rel" "write"
    else
      no_symlink_components "$TARGET_DIR" "$rel.template-new" || die "conflict path traverses symlink or non-dir: $rel.template-new"
      if [ -e "$dst.template-new" ] || [ -L "$dst.template-new" ]; then
        [ -f "$dst.template-new" ] && [ ! -L "$dst.template-new" ] || die "cannot write conflict file $rel.template-new (not a regular file)"
        if [ "$(sha_of "$dst.template-new")" = "$want_sha" ]; then
          PLANNED_ACTION["$rel"]="conflict-noop"
        elif [ "$MODE" = "install" ]; then
          die "refusing fresh install: pre-existing differing conflict sidecar $rel.template-new exists; inspect or remove it first"
        else
          PLANNED_ACTION["$rel"]="conflict-overwrite"
          check_writable_target "$rel.template-new" "write"
        fi
      else
        PLANNED_ACTION["$rel"]="conflict-new"
        check_writable_target "$rel.template-new" "write"
      fi
    fi
  fi
done

RETIRE_LIST=()
if [ "$MODE" = "update" ]; then
  for rel in "${!OLD_SHA[@]}"; do
    [ -n "${TPL_SHA[$rel]:-}" ] && continue
    dst="$TARGET_DIR/$rel"
    [ -f "$dst" ] && [ ! -L "$dst" ] || continue
    if [ "$(sha_of "$dst")" = "${OLD_SHA[$rel]}" ]; then
      check_writable_target "$rel" "remove"
      RETIRE_LIST+=("$rel")
    fi
  done
fi

# Preflight stamp & version writability
check_writable_target ".cos/cos-manifest.txt" "write"
check_writable_target ".cos/cos-manifest.sha256" "write"
check_writable_target ".cos/cos-version.txt" "write"

# Stage temporary metadata & reconciled .gitignore BEFORE mutating anything
WORK_TMP="$(mktemp -d)"
TMP_GI="$WORK_TMP/gitignore"
TMP_VER="$WORK_TMP/cos-version.txt"
TMP_MAN_META="$WORK_TMP/cos-manifest.sha256"
printf '%s\n' "$VERSION" > "$TMP_VER"
printf '%s\t%s\n' "$(sha_of "$TPL_MAN")" "${#TPL_ORDER[@]}" > "$TMP_MAN_META"

GI_EXISTED=0
[ -f "$GITIGNORE" ] && GI_EXISTED=1
GI_NEEDS_WRITE="$(python3 -B - "$GITIGNORE" "$TMP_GI" <<'PY'
import sys
from pathlib import Path

gi_path = Path(sys.argv[1])
out_path = Path(sys.argv[2])

START = "# >>> mvp-cos private state (managed)"
END = "# <<< mvp-cos private state"
REQUIRED = [
    "hub.local/",
    "forge-cache/",
    "enrollments.local.json",
    "policy.local.yaml",
    "holds.json",
    "quarantine.json",
    "attempts/",
    ".cos/backups/",
    "*.lock",
]
BLOCK = START + "\n" + "\n".join(REQUIRED) + "\n" + END + "\n"

existing = gi_path.read_text(encoding="utf-8") if gi_path.exists() else ""
lines = existing.splitlines(keepends=True)

start_idx = next((i for i, l in enumerate(lines) if l.rstrip("\r\n") == START), None)
end_idx = (
    next((i for i in range(start_idx + 1, len(lines)) if lines[i].rstrip("\r\n") == END), None)
    if start_idx is not None
    else None
)

if start_idx is not None and end_idx is not None:
    prefix = "".join(lines[:start_idx])
    suffix = "".join(lines[end_idx + 1 :])
    new_text = prefix + BLOCK + suffix
elif start_idx is not None:
    prefix = "".join(lines[:start_idx])
    tail = "".join(lines[start_idx + 1 :])
    sep = "" if (not prefix or prefix.endswith("\n")) else "\n"
    tail_sep = "" if (not tail or tail.endswith("\n")) else "\n"
    new_text = prefix + sep + tail + tail_sep + ("\n" if (prefix or tail) else "") + BLOCK
else:
    sep = "" if not existing else ("\n" if existing.endswith("\n") else "\n\n")
    new_text = existing + sep + BLOCK

out_path.write_bytes(new_text.encode("utf-8"))
print("1" if (not gi_path.exists() or gi_path.read_bytes() != new_text.encode("utf-8")) else "0")
PY
)"

if [ "$GI_NEEDS_WRITE" = "1" ]; then
  check_writable_target ".gitignore" "write"
fi

# Unconditionally validate existing .cos/backups/ (BOTH Git and non-Git targets!) BEFORE mutating!
validate_existing_backups
# Preflight tracked private state AND effective nested+root gitignore coverage over the COMPLETE
# planned backup inventory + all existing backup files BEFORE mutating anything!
check_no_tracked_private_state
PLANNED_TS="$(date -u +%Y%m%dT%H%M%SZ)-$$"
PLANNED_BACKUP_PATHS=()
if [ "$MODE" = "update" ]; then
  PLANNED_BACKUP_PATHS+=(
    ".cos/backups/$PLANNED_TS/backup-manifest.sha256"
    ".cos/backups/$PLANNED_TS/post-update-state.sha256"
    ".cos/backups/$PLANNED_TS/backup-meta.sha256"
    ".cos/backups/$PLANNED_TS/update-status.txt"
    ".cos/backups/$PLANNED_TS/files/.cos/cos-manifest.txt"
  )
  [ -f "$STAMP_META" ] && PLANNED_BACKUP_PATHS+=(".cos/backups/$PLANNED_TS/files/.cos/cos-manifest.sha256")
  [ -f "$VER_FILE" ] && PLANNED_BACKUP_PATHS+=(".cos/backups/$PLANNED_TS/files/.cos/cos-version.txt")
  [ "$GI_NEEDS_WRITE" = "1" ] && [ "$GI_EXISTED" -eq 1 ] && PLANNED_BACKUP_PATHS+=(".cos/backups/$PLANNED_TS/files/.gitignore")
  for rel in "${TPL_ORDER[@]}"; do
    case "${PLANNED_ACTION[$rel]}" in
      update) PLANNED_BACKUP_PATHS+=(".cos/backups/$PLANNED_TS/files/$rel") ;;
      conflict-overwrite) PLANNED_BACKUP_PATHS+=(".cos/backups/$PLANNED_TS/files/$rel.template-new") ;;
    esac
  done
  for rel in "${RETIRE_LIST[@]}"; do
    PLANNED_BACKUP_PATHS+=(".cos/backups/$PLANNED_TS/files/$rel")
  done
fi

GI_PRE_SAFE=0
if is_git_worktree; then
  PLANNED_BACKUP_GI_REL="" PLANNED_BACKUP_GI_SRC=""
  if [ "$MODE" = "update" ] && [ "$GI_NEEDS_WRITE" = "1" ] && [ "$GI_EXISTED" -eq 1 ]; then
    PLANNED_BACKUP_GI_REL=".cos/backups/$PLANNED_TS/files/.gitignore"
    PLANNED_BACKUP_GI_SRC="$GITIGNORE"
  fi
  if ! eval_effective_gitignore "$TMP_GI" "$WORK_TMP/gi-check-new" "${PLANNED_BACKUP_PATHS[@]}"; then
    die "effective .gitignore leaves COS private state or backups exposed ($UNIGNORED_OUT); remove conflicting negation rules"
  fi
  if [ "$GI_EXISTED" -eq 1 ] && eval_effective_gitignore "$GITIGNORE" "$WORK_TMP/gi-check-pre" "${PLANNED_BACKUP_PATHS[@]}"; then
    GI_PRE_SAFE=1
  fi
  PLANNED_BACKUP_GI_REL="" PLANNED_BACKUP_GI_SRC=""
fi

# --- Durable pre-apply backup & planned-state record (--update ONLY) ----------
BACKUP_DIR=""
declare -A BACKED_UP=()
RESTORED_RELS=()
ADDED_RELS=()
declare -A PLANNED_POST_SHA=()

backup_one() {
  local rel="$1" post_sha="$2"
  [ -z "${BACKED_UP[$rel]:-}" ] || return 0
  [ -f "$TARGET_DIR/$rel" ] && [ ! -L "$TARGET_DIR/$rel" ] || die "expected file for backup missing: $rel"
  mkdir -p "$BACKUP_DIR/files/$(dirname "$rel")"
  cp -p "$TARGET_DIR/$rel" "$BACKUP_DIR/files/$rel"
  printf '%s\t%s\n' "$rel" "$(sha_of "$BACKUP_DIR/files/$rel")" >> "$BACKUP_DIR/backup-manifest.sha256"
  BACKED_UP["$rel"]=1
  RESTORED_RELS+=("$rel")
  PLANNED_POST_SHA["$rel"]="$post_sha"
}

if [ "$MODE" = "update" ]; then
  check_writable_target ".cos/backups/.probe" "write"
  # Reconcile .gitignore FIRST if pre-update .gitignore did NOT protect .cos/backups/,
  # so neither the backup creation nor a subsequent rollback ever exposes .cos/backups/ to Git!
  if [ "$GI_NEEDS_WRITE" = "1" ] && [ "$GI_PRE_SAFE" -eq 0 ]; then
    atomic_copy_verified "$TMP_GI" "$GITIGNORE" "$(sha_of "$TMP_GI")"
    GI_NEEDS_WRITE="0"
  fi

  ts="$PLANNED_TS"
  BACKUP_DIR="$BACKUPS_ROOT/$ts"
  mkdir -p "$BACKUP_DIR/files"
  printf '# backup-manifest.sha256 — created before mvp-cos --update\n' > "$BACKUP_DIR/backup-manifest.sha256"

  backup_one ".cos/cos-manifest.txt" "$(sha_of "$TPL_MAN")"
  if [ -f "$STAMP_META" ]; then
    backup_one ".cos/cos-manifest.sha256" "$(sha_of "$TMP_MAN_META")"
  else
    ADDED_RELS+=(".cos/cos-manifest.sha256")
    PLANNED_POST_SHA[".cos/cos-manifest.sha256"]="$(sha_of "$TMP_MAN_META")"
  fi
  if [ -f "$VER_FILE" ]; then
    backup_one ".cos/cos-version.txt" "$(sha_of "$TMP_VER")"
  else
    ADDED_RELS+=(".cos/cos-version.txt")
    PLANNED_POST_SHA[".cos/cos-version.txt"]="$(sha_of "$TMP_VER")"
  fi
  if [ "$GI_NEEDS_WRITE" = "1" ] && [ "$GI_PRE_SAFE" -eq 1 ]; then
    backup_one ".gitignore" "$(sha_of "$TMP_GI")"
  fi
  for rel in "${TPL_ORDER[@]}"; do
    case "${PLANNED_ACTION[$rel]}" in
      update) backup_one "$rel" "${TPL_SHA[$rel]}" ;;
      add)
        ADDED_RELS+=("$rel")
        PLANNED_POST_SHA["$rel"]="${TPL_SHA[$rel]}" ;;
      conflict-overwrite) backup_one "$rel.template-new" "${TPL_SHA[$rel]}" ;;
      conflict-new)
        ADDED_RELS+=("$rel.template-new")
        PLANNED_POST_SHA["$rel.template-new"]="${TPL_SHA[$rel]}" ;;
    esac
  done
  for rel in "${RETIRE_LIST[@]}"; do
    backup_one "$rel" "ABSENT"
  done

  POST_FILE="$BACKUP_DIR/post-update-state.sha256"
  printf '# post-update-state.sha256 — planned target digests for mvp-cos --update\n' > "$POST_FILE"
  for rel in "${RESTORED_RELS[@]}"; do
    printf 'restored\t%s\t%s\n' "$rel" "${PLANNED_POST_SHA[$rel]}" >> "$POST_FILE"
  done
  for rel in "${ADDED_RELS[@]}"; do
    printf 'added\t%s\t%s\n' "$rel" "${PLANNED_POST_SHA[$rel]}" >> "$POST_FILE"
  done
  {
    printf '# backup-meta.sha256 — integrity digests for backup manifests\n'
    printf 'backup-manifest.sha256\t%s\n' "$(sha_of "$BACKUP_DIR/backup-manifest.sha256")"
    printf 'post-update-state.sha256\t%s\n' "$(sha_of "$POST_FILE")"
  } > "$BACKUP_DIR/backup-meta.sha256"
  atomic_write_text "$BACKUP_DIR/update-status.txt" $'IN_PROGRESS\n'
  printf 'BACKUP_DIR=%s\n' "$BACKUP_DIR"
fi

# --- Atomic apply phase -------------------------------------------------------
installed=0; updated=0; conflicts=0
for rel in "${TPL_ORDER[@]}"; do
  src="$TPL_DIR/$rel"
  dst="$TARGET_DIR/$rel"
  want_sha="${TPL_SHA[$rel]}"
  case "${PLANNED_ACTION[$rel]}" in
    add)
      atomic_copy_verified "$src" "$dst" "$want_sha"
      installed=$((installed + 1)) ;;
    update)
      atomic_copy_verified "$src" "$dst" "$want_sha"
      updated=$((updated + 1)) ;;
    conflict-new|conflict-overwrite)
      atomic_copy_verified "$src" "$dst.template-new" "$want_sha"
      conflicts=$((conflicts + 1))
      note "WARN preserved locally edited $rel (wrote $rel.template-new)" ;;
    conflict-noop)
      conflicts=$((conflicts + 1))
      note "WARN preserved locally edited $rel ($rel.template-new already current)" ;;
    noop) ;;
  esac
done

if [ "$MODE" = "update" ]; then
  for rel in "${RETIRE_LIST[@]}"; do
    rm -f -- "$TARGET_DIR/$rel"
    note "retired untouched $rel"
  done
  for rel in "${!OLD_SHA[@]}"; do
    [ -n "${TPL_SHA[$rel]:-}" ] && continue
    dst="$TARGET_DIR/$rel"
    if [ -f "$dst" ] && [ ! -L "$dst" ]; then
      note "WARN $rel (removed from mvp-cos but locally modified — kept)"
    fi
  done
fi

mkdir -p "$STAMP_DIR"
atomic_copy_verified "$TPL_MAN" "$STAMP_FILE" "$(sha_of "$TPL_MAN")"
atomic_copy_verified "$TMP_MAN_META" "$STAMP_META" "$(sha_of "$TMP_MAN_META")"
atomic_copy_verified "$TMP_VER" "$VER_FILE" "$(sha_of "$TMP_VER")"

if [ "$GI_NEEDS_WRITE" = "1" ]; then
  atomic_copy_verified "$TMP_GI" "$GITIGNORE" "$(sha_of "$TMP_GI")"
fi

if [ -n "$BACKUP_DIR" ]; then
  atomic_write_text "$BACKUP_DIR/update-status.txt" $'COMMITTED\n'
fi

if command -v bd >/dev/null 2>&1; then
  note "bd found: $(bd version 2>&1 | head -n1)"
else
  note "WARN bd not found on PATH — install Beads CLI with: npm install -g @beads/bd"
fi

printf 'OK mvp-cos v%s %s complete (installed=%s, updated=%s, preserved_conflicts=%s)\n' \
  "$VERSION" "$MODE" "$installed" "$updated" "$conflicts"
