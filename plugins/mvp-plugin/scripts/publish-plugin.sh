#!/usr/bin/env bash
# publish-plugin.sh — push the source harness into this plugin.
#
# The source harness (the workshop: the real skill tree in .agents/skills, the
# .claude/.codex residue, CLAUDE.md/AGENTS.md) is the single source of truth.
# The shipped skill tree is the template PAYLOAD (template/agents/skills), which
# adopt lays into a repository's .agents/skills; the plugin's own skills/ holds
# only the plugin-owned skills. Per publish-manifest.txt this script:
#   1. stages the payload from the tracked files of .agents/skills (never an
#      untracked or Git-ignored file), never a `repo-owned` path of the
#      workshop's .repo-context/harness-settings.txt, asserts no repo-owned path
#      reached the stage and that every skill directory has its SKILL.md, then
#      refuses a top-level playbook that opens with a `---` metadata block;
#   2. regenerates the payload's router catalog and agents/openai.yaml sidecars,
#      genericises it, and proves it and the plugin-owned skills provider- and
#      project-neutral;
#   3. mirrors it into template/agents/skills, writes its payload list (final
#      bytes) and rebuilds the template residue (build-template.sh --payload-list);
#   4. checks every pointer against the staged install inventory (skill-catalog.py
#      --inventory: the template manifest paths and the overlay stubs
#      install-harness.sh --list-stubs prints), never against the workshop;
#   5. removes retired content, validates the manifests, bumps the version, copies
#      skill-catalog.py into scripts/ and stamps publish-info.txt.
# It never commits: the human commits the plugin repo and bumps the submodule pointer.
#
#   publish-plugin.sh [--check] [--allow-dirty] [--bump patch|minor|major | --version X.Y.Z] [--smoke]
#
#   --check        dry run: gates + staging + audit + what would change; writes nothing
#   --allow-dirty  proceed with uncommitted changes in the source harness / plugin
#                  repo (passed on to build-template.sh)
#   --bump / --version   new plugin version (all four manifests); default: no bump
#   --smoke        after publishing, install into a throwaway HOME with codex and
#                  assert discovery (needs `codex` on PATH; scripts/smoke-codex.sh)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
MKT_DIR="$(cd "$PLUGIN_DIR/../.." && pwd)"
MANIFEST="$PLUGIN_DIR/publish-manifest.txt"
LAYOUT_FILE="$SCRIPT_DIR/skill-layout.txt"
# shellcheck source=lib/genericize.sh
. "$SCRIPT_DIR/lib/genericize.sh"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/repo-owned.sh
. "$SCRIPT_DIR/lib/repo-owned.sh"

note() { printf '  %s\n' "$1"; }
ok()   { printf '  OK   %s\n' "$1"; }
die()  { printf 'publish FAIL: %s\n' "$1" >&2; exit 1; }

CHECK=0; ALLOW_DIRTY=0; BUMP=""; NEWVER=""; SMOKE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --check) CHECK=1 ;;
    --allow-dirty) ALLOW_DIRTY=1 ;;
    --bump)
      [ $# -ge 2 ] || die "--bump needs patch|minor|major"
      case "$2" in patch|minor|major) BUMP="$2" ;; *) die "--bump must be patch|minor|major (got '$2')" ;; esac; shift ;;
    --version)
      [ $# -ge 2 ] || die "--version needs X.Y.Z"
      printf '%s' "$2" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || die "--version must be X.Y.Z (got '$2')"; NEWVER="$2"; shift ;;
    --smoke) SMOKE=1 ;;
    -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
  shift
done

# --- Locate the source harness (same rule as build-template.sh, plus the view). --
# A source has a real .agents/skills directory (no linked .agents above it) and
# .codex (build-template.sh's rule).
is_source() { [ -d "$1/.agents/skills" ] && [ ! -L "$1/.agents" ] && [ ! -L "$1/.agents/skills" ] && [ -d "$1/.codex" ]; }
[ -f "$LAYOUT_FILE" ] || die "missing $LAYOUT_FILE (the Claude view layout)"
LAYOUT="$(grep -v '^[[:space:]]*\(#\|$\)' "$LAYOUT_FILE" | head -n1 | tr -d '[:space:]')"
case "$LAYOUT" in dir|per-skill) ;; *) die "$LAYOUT_FILE names no layout (want dir or per-skill, got '$LAYOUT')" ;; esac
# view_problem <repo>: prints why .claude/skills is not the Claude view skill-layout.txt
# selects (dir: one link -> ../.agents/skills; per-skill: a real directory holding
# exactly one link <n> -> ../../.agents/skills/<n> per skill); prints nothing if it is.
view_problem() {
  local v="$1/.claude/skills" e n
  if [ "$LAYOUT" = dir ]; then
    [ -L "$v" ] && [ "$(readlink "$v")" = ../.agents/skills ] || \
      printf '.claude/skills is not a link to ../.agents/skills'
    return 0
  fi
  [ -d "$v" ] && [ ! -L "$v" ] || { printf '.claude/skills is not a real directory'; return 0; }
  for e in "$v"/* "$v"/.[!.]*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    n="${e##*/}"
    [ -L "$e" ] && [ "$(readlink "$e")" = "../../.agents/skills/$n" ] || { printf '.claude/skills/%s is not a link to ../../.agents/skills/%s' "$n" "$n"; return 0; }
  done
  for e in "$1/.agents/skills"/*/; do
    n="${e%/}"; n="${n##*/}"
    [ -L "$v/$n" ] || { printf '.agents/skills/%s has no link in .claude/skills' "$n"; return 0; }
  done
}
REPO="${HARNESS_SRC:-}"
if [ -z "$REPO" ]; then
  d="$(dirname "$PLUGIN_DIR")"
  while [ "$d" != "/" ]; do
    if [ "$d" != "$PLUGIN_DIR" ] && is_source "$d"; then REPO="$d"; break; fi
    d="$(dirname "$d")"
  done
fi
[ -n "$REPO" ] && is_source "$REPO" || \
  die "source harness not found (needs a real .agents/skills directory and .codex) — run from a checkout that contains the harness, or set HARNESS_SRC=/path/to/harness"
why="$(view_problem "$REPO")"
[ -z "$why" ] || die "the Claude view of $REPO does not match $LAYOUT_FILE ($LAYOUT): $why"
[ -f "$MANIFEST" ] || die "missing $MANIFEST"
command -v rsync >/dev/null 2>&1 || die "rsync is required"
command -v python3 >/dev/null 2>&1 || die "python3 is required"
CATALOG="$REPO/.claude/scripts/skill-catalog.py"
[ -f "$CATALOG" ] || die "missing $CATALOG (skill-catalog generator)"
SETTINGS="$REPO/.repo-context/harness-settings.txt"
# The strings genericising scrubs live in the workshop (lib/genericize.sh); no list, no publish.
hp_load_scrub "$REPO" || die "cannot scrub without the workshop's scrub list (see above)"
# Git decides which source files are ignored (__pycache__, *.pyc, …); without it
# they would ship silently.
[ "$(git -C "$REPO" rev-parse --is-inside-work-tree 2>/dev/null)" = true ] || \
  die "source harness $REPO is not a Git checkout: cannot tell its Git-ignored files from shipped ones"

printf '#### publish-plugin: %s -> %s%s\n' "$REPO" "$PLUGIN_DIR" "$([ $CHECK -eq 1 ] && printf ' (CHECK — dry run)')"

# --- 0. Gates: clean trees, source commit. ------------------------------------
# Every tracked input is gated here, before the first write to the plugin: the
# payload and residue trees, the root guides, and the settings that select the
# repo-owned paths and carry the stamped upstream. Index flags that hide a change
# from `git status` (the builder's own check, lib/common.sh) are gated alike.
SRC_COMMIT="$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo unknown)"
SRC_INPUTS=(.agents .claude .codex AGENTS.md CLAUDE.md .repo-context/harness-settings.txt)
dirty_src="$(git -C "$REPO" status --porcelain -- "${SRC_INPUTS[@]}" 2>/dev/null | grep -v '^?? ' || true)"
flagged_src="$(hp_index_flagged "$REPO" "${SRC_INPUTS[@]}")"
if [ -n "$flagged_src" ]; then
  if [ $ALLOW_DIRTY -eq 1 ]; then
    note "WARN tracked inputs with an index flag ship their working-tree bytes (allowed by --allow-dirty):"
    printf '%s\n' "$flagged_src" | sed 's/^/       source: /'
  else
    printf '%s\n' "$flagged_src" | sed 's/^/  source: /' >&2
    die "tracked inputs carry an index flag (assume-unchanged or skip-worktree) that hides local changes; clear it (git update-index --no-assume-unchanged / --no-skip-worktree) or pass --allow-dirty"
  fi
fi
dirty_plg="$(git -C "$MKT_DIR" status --porcelain 2>/dev/null || true)"
if [ -n "$dirty_src" ] || [ -n "$dirty_plg" ]; then
  if [ $ALLOW_DIRTY -eq 1 ]; then
    note "WARN dirty tree(s) (allowed by --allow-dirty):"
    [ -n "$dirty_src" ] && printf '%s\n' "$dirty_src" | sed 's/^/       source: /'
    [ -n "$dirty_plg" ] && printf '%s\n' "$dirty_plg" | sed 's/^/       plugin: /'
  else
    [ -n "$dirty_src" ] && printf '%s\n' "$dirty_src" | sed 's/^/  source: /' >&2
    [ -n "$dirty_plg" ] && printf '%s\n' "$dirty_plg" | sed 's/^/  plugin: /' >&2
    die "uncommitted changes in the source harness and/or plugin repo — commit them, or pass --allow-dirty"
  fi
fi
ok "source harness @ $SRC_COMMIT"

# --- 1. Parse the manifest and the workshop's settings. -------------------------
SOURCES=(); PLUGIN_OWNED=(); RETIRES=(); EXPECTS=(); PATTERNS=(); NEUTRALS=(); SKIPS=()
while IFS= read -r line; do
  # A comment is a `#` at line start or after whitespace — never strip `#` inside a regex token.
  line="$(printf '%s' "$line" | sed -E 's/(^|[[:space:]])#.*$//; s/[[:space:]]*$//')"
  [ -z "$line" ] && continue
  kind="${line%% *}"; rest="$(printf '%s' "${line#* }" | sed 's/^[[:space:]]*//')"
  case "$kind" in
    source)  SOURCES+=("$rest") ;;
    plugin)  PLUGIN_OWNED+=("${rest%/}") ;;
    retire)  RETIRES+=("${rest%/}") ;;
    expect)  EXPECTS+=("$rest") ;;
    pattern) PATTERNS+=("$rest") ;;
    neutral) NEUTRALS+=("$rest") ;;
    skip)    SKIPS+=("${rest%/}") ;;
    *) die "manifest: unknown directive '$kind'" ;;
  esac
done < "$MANIFEST"
[ ${#SOURCES[@]} -eq 1 ] || die "manifest needs exactly one 'source' line (the skill payload), found ${#SOURCES[@]}"
SRC_REL="${SOURCES[0]%% -> *}"; DEST="${SOURCES[0]##* -> }"
[ "$SRC_REL" != "${SOURCES[0]}" ] && [ -n "$DEST" ] || die "manifest: source needs '<src> -> <dest>' (got '${SOURCES[0]}')"
for r in "${PLUGIN_OWNED[@]}" "${RETIRES[@]}" "$DEST"; do
  case "/$r/" in *//*|*/./*|*/../*) die "manifest: '$r' is not a clean plugin-relative path" ;; esac
done
[ -d "$REPO/$SRC_REL" ] && [ ! -L "$REPO/$SRC_REL" ] || die "manifest: source $SRC_REL is not a real directory in $REPO"
ok "manifest: $SRC_REL -> $DEST, ${#PLUGIN_OWNED[@]} plugin-owned, ${#RETIRES[@]} retired, ${#PATTERNS[@]} audit patterns"

msg="$(hp_read_repo_owned "$SETTINGS" 2>&1)" || die "$SETTINGS: $msg"
hp_read_repo_owned "$SETTINGS"
for p in "${HP_REPO_OWNED[@]}"; do
  f="$REPO/$SRC_REL/${p%/}"
  [ -e "$f" ] || [ -L "$f" ] || die "repo-owned path '$p' not found in $SRC_REL ($SETTINGS): renamed or removed? fix the settings"
  case "$p" in */) [ -d "$f" ] || die "repo-owned path '$p' is not a directory in $SRC_REL" ;; esac
done
UPSTREAM="$(awk -F'\t' '$1 == "upstream" { print $2; exit }' "$SETTINGS" | tr -d '\r')"
[ -n "$UPSTREAM" ] || die "$SETTINGS has no 'upstream<TAB><url>' line (publish-info.txt carries it to adopted repos)"
ok "settings: ${#HP_REPO_OWNED[@]} repo-owned path(s) stay in the workshop; upstream $UPSTREAM"

# Every temp file and dir is removed on exit, whatever the exit path.
STAGE="$(mktemp -d)"
trap 'rm -rf -- "$STAGE"' EXIT
PAYLOAD="$STAGE/payload"   # the staged payload, mirrored into $DEST

# --- 2. Stage the payload: the TRACKED files of $SRC_REL, minus repo-owned. -----
# Git's NUL-delimited list decides what ships: an untracked or ignored file
# inside a skill never does. A tracked file ships its working-tree bytes (the
# gate above refused a change unless --allow-dirty); one deleted in the working
# tree is left out. What the builder refuses in the payload is refused here,
# before rsync or the catalog reads it, so --check and the publish agree: a path
# read through a linked directory below $SRC_REL, a selected entry that is not a
# regular file, a name with a newline or tab.
git -C "$REPO" ls-files -z -- "$SRC_REL" > "$STAGE/tracked" || die "cannot list the tracked files under $SRC_REL"
: > "$STAGE/files"
while IFS= read -r -d '' p; do
  rel="${p#"$SRC_REL"/}"
  hp_is_repo_owned "$rel" && continue
  d="${rel%/*}"; c="$rel"
  while [ "$d" != "$c" ] && [ -n "$d" ]; do
    [ ! -L "$REPO/$SRC_REL/$d" ] || die "$SRC_REL/$d is a symlink; a selected file ($p) would be read through it"
    c="$d"; d="${d%/*}"
  done
  [ -e "$REPO/$p" ] || [ -L "$REPO/$p" ] || continue
  [ -f "$REPO/$p" ] && [ ! -L "$REPO/$p" ] || die "payload entry $p is not a regular file"
  case "$rel" in *$'\n'*|*$'\t'*) die "payload name contains a newline or tab: $(printf '%q' "$p")" ;; esac
  printf '%s\0' "$rel" >> "$STAGE/files"
done < "$STAGE/tracked"
[ -s "$STAGE/files" ] || die "no tracked file under $SRC_REL to ship: track the skill tree in the source harness, or fix the manifest's 'source' line"
mkdir -p "$PAYLOAD"
rsync -a --from0 --files-from="$STAGE/files" "$REPO/$SRC_REL/" "$PAYLOAD/" || die "cannot stage $SRC_REL"
# The boundary: whatever the filters did, no repo-owned path is in the stage.
if leaks="$(hp_repo_owned_leaks "$PAYLOAD")"; then :; else
  die "repo-owned path(s) reached the staged payload: $(printf '%s' "$leaks" | tr '\n' ' ')"
fi
# Every top-level entry is a skill directory with a regular SKILL.md: the counts
# (the manifest's `expect`, publish-info.txt) are of this validated set.
SKILL_COUNT=0
while IFS= read -r -d '' e; do
  n="${e##*/}"
  [ -d "$e" ] && [ ! -L "$e" ] || die "staged payload entry '$n' is not a skill directory"
  [ -f "$e/SKILL.md" ] && [ ! -L "$e/SKILL.md" ] || die "payload skill directory '$n' has no regular SKILL.md (its entry point)"
  SKILL_COUNT=$((SKILL_COUNT + 1))
done < <(find "$PAYLOAD" -mindepth 1 -maxdepth 1 -print0)
ok "staged $SRC_REL: $SKILL_COUNT skill dirs, each with its SKILL.md, no repo-owned path"

# A playbook's trigger, traits and steps live in the workshop's curation registry
# (harness_lifecycle/registry/traits/ours.yaml), never in the playbook file, and
# nothing in an adopted repo reads them. So a staged top-level playbook that opens
# with a `---` metadata block is refused, by --check as by the publish, before
# anything is laid. Only the top-level playbook files: a skill's SKILL.md
# frontmatter is how it loads, and a companion file under playbooks/<name>/ is the
# playbook's own.
PLAYBOOKS_REL="mvp-mode/playbooks"
# Every direct regular *.md file, dotfiles included, by the registry's own
# first-line rule (curation/registry/steps.py opens_with_metadata): the text read
# with universal newlines, its first line right-stripped, equal to `---`.
meta_playbooks=()
while IFS= read -r -d '' f; do
  meta_playbooks+=("$PLAYBOOKS_REL/$f")
done < <(python3 - "$PAYLOAD/$PLAYBOOKS_REL" <<'PY'
import os, sys
folder = sys.argv[1]
names = sorted(os.listdir(folder)) if os.path.isdir(folder) else []
for name in names:
    path = os.path.join(folder, name)
    if not name.endswith(".md") or os.path.islink(path) or not os.path.isfile(path):
        continue
    with open(path, encoding="utf-8", errors="surrogateescape") as fh:
        text = fh.read()
    if text.split("\n", 1)[0].rstrip() == "---":
        sys.stdout.write(name + "\0")
PY
)
[ "${#meta_playbooks[@]}" -eq 0 ] || die "staged playbook(s) open with a \`---\` metadata block, which belongs in the registry's traits/ours.yaml: ${meta_playbooks[*]}"
ok "no staged $PLAYBOOKS_REL file opens with a metadata block"
# Genericise the stage here, before --check compares it, so --check and the
# publish compare and lay the same bytes. The catalog --write below reads this
# swept stage, and the leak check after it proves nothing it generates leaks.
# Each file keeps its source mtime, as every staged file does, so a rewritten but
# unchanged file is no change to --check or to the laid payload.
stage_mtimes() {  # $1 = save|restore: the staged files' mtimes, to or from $STAGE/mtimes
  python3 - "$1" "$PAYLOAD" "$STAGE/mtimes" <<'PY'
import json, os, sys
mode, root, store = sys.argv[1:4]
if mode == "save":
    times = {}
    for d, _, files in os.walk(root):
        for n in files:
            f = os.path.join(d, n)
            if not os.path.islink(f):
                st = os.stat(f)
                times[f] = [st.st_atime_ns, st.st_mtime_ns]
    with open(store, "w") as fh:
        json.dump(times, fh)
else:
    with open(store) as fh:
        for f, ns in json.load(fh).items():
            os.utime(f, ns=tuple(ns))
PY
}
stage_mtimes save || die "cannot record the staged files' mtimes"
hp_sweep_tree "$PAYLOAD" || die "genericising the staged payload failed"
stage_mtimes restore || die "cannot restore the staged files' mtimes"

# --- 3. Provider-neutrality audit. -------------------------------------------
# Every shipped text line matching an audit pattern must also match a neutral
# pattern (an explicit "Claude Code: … / Codex: …" two-branch phrase) — a bare
# Claude-only instruction would dead-end on Codex, which reads the same file.
# The real publish audits the staged payload after its router is regenerated;
# --check audits the stage as copied, minus the catalog the publish regenerates.
CATALOG_MD="mvp-mode/references/catalog.md"
PAT_RE="$(IFS='|'; printf '%s' "${PATTERNS[*]}")"
NEU_RE="$(IFS='|'; printf '%s' "${NEUTRALS[*]}")"
is_skipped() {  # $1 = path relative to the plugin root (dest form)
  local rel="$1" sk
  for sk in "${SKIPS[@]}"; do case "$rel" in "$sk"/*|"$sk") return 0 ;; esac; done
  return 1
}
# audit_tree <abs-dir> <rel-prefix-in-dest-form> [<rel-in-dir to skip>]
audit_tree() {
  local dir="$1" prefix="$2" omit="${3:-}" fail=0 f rel hits
  while IFS= read -r -d '' f; do
    rel="${f#"$dir"/}"
    [ "$rel" != "$omit" ] || continue
    is_skipped "$prefix/$rel" && continue
    hits="$(grep -nE -- "$PAT_RE" "$f" 2>/dev/null | grep -vE -- "$NEU_RE" || true)"
    [ -z "$hits" ] && continue
    printf 'NOT NEUTRAL %s:\n%s\n' "$prefix/$rel" "$hits" | sed 's/^/  /' >&2
    fail=1
  done < <(find "$dir" -type f \( -name '*.md' -o -name '*.sh' -o -name '*.py' -o -name '*.yaml' -o -name '*.yml' \) -print0)
  return $fail
}
audit_all() {  # $1 = rel path inside the payload to leave out, or empty; plugin-owned entries too
  local fail=0 p
  audit_tree "$PAYLOAD" "$DEST" "$1" || fail=1
  for p in "${PLUGIN_OWNED[@]}"; do audit_tree "$PLUGIN_DIR/$p" "$p" || fail=1; done
  return $fail
}
# owned <rel>: is it a plugin-owned entry?
owned() { local p; for p in "${PLUGIN_OWNED[@]}"; do [ "$p" = "$1" ] && return 0; done; return 1; }
stale_entries() {  # prints each plugin-relative entry beside a plugin-owned one that is not owned, then each retired path present
  local p parent e seen=" "
  for p in "${PLUGIN_OWNED[@]}"; do
    parent="${p%/*}"; [ "$parent" != "$p" ] || continue
    case "$seen" in *" $parent "*) continue ;; esac; seen+="$parent "
    [ -d "$PLUGIN_DIR/$parent" ] || continue
    while IFS= read -r -d '' e; do
      owned "$parent/${e##*/}" || printf '%s\n' "$parent/${e##*/}"
    done < <(find "$PLUGIN_DIR/$parent" -mindepth 1 -maxdepth 1 -print0 | sort -z)
  done
  for p in "${RETIRES[@]}"; do [ -e "$PLUGIN_DIR/$p" ] || [ -L "$PLUGIN_DIR/$p" ] && printf '%s\n' "$p"; done
  return 0
}

if [ $CHECK -eq 1 ]; then
  audit_all "$CATALOG_MD" || die "provider-neutrality audit failed (source) — two-branch the lines above or fix the source"
  ok "provider-neutrality audit clean (staged source payload minus $CATALOG_MD, and the plugin-owned skills)"
  changes="$(rsync -a --delete --checksum --dry-run --itemize-changes "$PAYLOAD/" "$PLUGIN_DIR/$DEST/" 2>/dev/null \
    | grep -v '^\.d' | grep -v " $CATALOG_MD\$" || true)"
  n="$(printf '%s' "$changes" | grep -c . || true)"
  note "$SRC_REL -> $DEST: $n file change(s) would be applied ($CATALOG_MD and the sidecars are regenerated at publish)"
  [ "$n" -gt 0 ] && printf '%s\n' "$changes" | head -40 | sed 's/^/       /'
  while IFS= read -r e; do [ -n "$e" ] && note "would remove $e"; done < <(stale_entries)
  printf '#### publish-plugin --check done (nothing written)\n'
  exit 0
fi

# --- 4. Payload router catalog + sidecars, audits, leak check. ----------------
# The generated section lists only shipped skills (the source router also lists
# the repo-owned ones), and every payload skill needs its Codex policy sidecar.
python3 "$CATALOG" --root "$REPO" --skills-dir "$PAYLOAD" --write | sed 's/^/  /' \
  || die "skill-catalog --write failed on the staged payload"
# The catalog and sidecars just generated can spell a rewrite rule's string the
# source did not (the generator reflows a description). Rewriting them would
# leave them out of step with the catalog check below, so such a stage fails
# here, before anything is laid: a sweep must change nothing.
stage_sum() { (cd "$PAYLOAD" && find . -type f -print0 | sort -z | xargs -0 sha256sum) | sha256sum; }
before_sweep="$(stage_sum)"
hp_sweep_tree "$PAYLOAD" || die "genericising the generated catalog and sidecars failed"
[ "$(stage_sum)" = "$before_sweep" ] \
  || die "the generated catalog or sidecars spell a rewrite rule's string the source does not; reword that source text"
audit_all "" || die "provider-neutrality audit failed — two-branch the lines above (Claude Code: … / Codex: …) in the source, then re-publish"
ok "provider-neutrality audit clean (staged payload and the plugin-owned skills)"
hp_leak_check "$PAYLOAD" || die "project/machine-specific strings in the payload (see LEAK lines)"
for p in "${PLUGIN_OWNED[@]}"; do
  hp_leak_check "$PLUGIN_DIR/$p" || die "project/machine-specific strings in plugin-owned $p (see LEAK lines)"
done
ok "no project/machine-specific strings in the payload or the plugin-owned skills"

# --- 5. Lay the payload, remove retired content, assert counts. -----------------
mkdir -p "$PLUGIN_DIR/$DEST"
rsync -a --delete --checksum "$PAYLOAD/" "$PLUGIN_DIR/$DEST/"
ok "payload -> $DEST"
while IFS= read -r e; do
  [ -n "$e" ] || continue
  rm -rf -- "${PLUGIN_DIR:?}/$e"; ok "removed $e (no longer shipped)"
done < <(stale_entries)
for e in "${EXPECTS[@]}"; do
  rel="${e%% *}"; want="$(printf '%s' "${e#* }" | tr -d ' ')"
  if [ "$rel" = "$DEST" ]; then got="$SKILL_COUNT"
  else got="$(find "$PLUGIN_DIR/$rel" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')"; fi
  [ "$got" = "$want" ] || die "expect $rel $want, found $got — update publish-manifest.txt if the change is intended"
  ok "$rel: $got entries (as expected)"
done

# --- 6. Payload list (final bytes) and the template residue. --------------------
PAYLOAD_LIST="$STAGE/payload-list"
python3 - "$PLUGIN_DIR/template" "${DEST#template/}" "$PAYLOAD_LIST" <<'PY' || die "cannot write the payload list"
import hashlib, os, sys
tpl, sub, out = sys.argv[1:4]
rows = []
for d, dirs, files in os.walk(os.path.join(tpl, sub)):
    for n in files:
        full = os.path.join(d, n)
        rel = os.path.relpath(full, tpl).replace(os.sep, "/")
        with open(full, "rb") as fh:
            rows.append(f"{rel}\t{hashlib.sha256(fh.read()).hexdigest()}\n")
with open(out, "w", encoding="utf-8", newline="\n") as fh:
    fh.writelines(sorted(rows))
PY
build_args=(--payload-list "$PAYLOAD_LIST")
[ $ALLOW_DIRTY -eq 1 ] && build_args+=(--allow-dirty)
HARNESS_SRC="$REPO" bash "$SCRIPT_DIR/build-template.sh" "${build_args[@]}" | sed 's/^/  /' \
  || die "build-template.sh failed (see above)"
ok "template/ rebuilt with the payload"

# --- 7. Staged pointer check against the install inventory. ---------------------
# Tokens outside the skill tree resolve against what an adopted repo holds: the
# template manifest's paths (dotted), the stubs the installer lays, and the
# records it keeps in .repo-context/ (install-harness.sh STATE_KINDS).
INVENTORY="$STAGE/inventory"
{ while IFS=$'\t' read -r p _; do
    case "$p" in '#'*|'') continue ;; esac
    hp_to_dotted "$p"; printf '\n'
  done < "$PLUGIN_DIR/template/harness-manifest.txt"
} > "$INVENTORY" || die "cannot build the install inventory"
bash "$SCRIPT_DIR/install-harness.sh" --list-stubs >> "$INVENTORY" \
  || die "install-harness.sh --list-stubs failed while building the install inventory"
printf '.repo-context/harness-%s.txt\n' manifest wiring retired pending >> "$INVENTORY" \
  || die "cannot append harness record paths to the install inventory"
python3 "$CATALOG" --check --root "$REPO" --skills-dir "$PAYLOAD" --inventory "$INVENTORY" | sed 's/^/  /' \
  || die "skill-catalog --check failed on the staged payload (pointers resolve against the install inventory, not the workshop)"
# The plugin-owned skills point into the payload: their references resolve
# against payload + skills/ together.
mkdir -p "$STAGE/all"
cp -R "$PAYLOAD/." "$STAGE/all/"
for p in "${PLUGIN_OWNED[@]}"; do cp -R "$PLUGIN_DIR/$p" "$STAGE/all/"; done
python3 "$CATALOG" --check --pointers-only --root "$REPO" --skills-dir "$STAGE/all" --inventory "$INVENTORY" | sed 's/^/  /' \
  || die "skill-catalog --check --pointers-only failed on the plugin-owned skills"
ok "staged payload and plugin skills: every pointer resolves in the install inventory"

# --- 8. Manifest validation. --------------------------------------------------
for j in "$PLUGIN_DIR/.claude-plugin/plugin.json" "$PLUGIN_DIR/.codex-plugin/plugin.json" \
         "$MKT_DIR/.claude-plugin/marketplace.json" "$MKT_DIR/.agents/plugins/marketplace.json"; do
  python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$j" || die "invalid JSON: $j"
done
ok "four manifests parse"
for j in "$PLUGIN_DIR/.claude-plugin/plugin.json" "$PLUGIN_DIR/.codex-plugin/plugin.json" \
         "$MKT_DIR/.claude-plugin/marketplace.json" "$MKT_DIR/.agents/plugins/marketplace.json"; do
  hp_leak_check "$j" || die "project/machine-specific string in $j"
done
ok "no project/machine-specific strings in the manifests"
if command -v claude >/dev/null 2>&1; then
  claude plugin validate "$PLUGIN_DIR" >/dev/null 2>&1 && ok "claude plugin validate" || die "claude plugin validate failed: run 'claude plugin validate $PLUGIN_DIR'"
else
  note "WARN claude CLI not on PATH — skipped 'claude plugin validate'"
fi

# --- 9. Version bump (all four manifests, atomically via python). ---------------
if [ -n "$BUMP$NEWVER" ]; then
  NEWVER="$(python3 - "$PLUGIN_DIR" "$MKT_DIR" "$BUMP" "$NEWVER" <<'PY'
import json, sys
plugin, mkt, bump, explicit = sys.argv[1:5]
files = [f"{plugin}/.claude-plugin/plugin.json", f"{plugin}/.codex-plugin/plugin.json",
         f"{mkt}/.claude-plugin/marketplace.json", f"{mkt}/.agents/plugins/marketplace.json"]
cur = json.load(open(files[0]))["version"]
if explicit:
    new = explicit
else:
    major, minor, patch = (int(x) for x in cur.split("."))
    new = {"major": f"{major+1}.0.0", "minor": f"{major}.{minor+1}.0", "patch": f"{major}.{minor}.{patch+1}"}[bump]
datas = [json.load(open(f)) for f in files]
for f, d in zip(files, datas):
    if "plugins" in d:
        for p in d["plugins"]:
            if p["name"] == "mvp-plugin":
                p["version"] = new
    else:
        d["version"] = new
for f, d in zip(files, datas):  # write only after every file parsed and mutated
    with open(f, "w") as fh:
        json.dump(d, fh, indent=2, ensure_ascii=False); fh.write("\n")
print(new)
PY
)"
  ok "version -> $NEWVER (plugin.json x2, marketplace.json x2)"
fi
VERSION="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$PLUGIN_DIR/.claude-plugin/plugin.json")"

# --- 10. The catalog checker ships with the plugin; provenance stamp. -----------
if ! cmp -s "$CATALOG" "$SCRIPT_DIR/skill-catalog.py"; then
  cp "$CATALOG" "$SCRIPT_DIR/skill-catalog.py"
fi
ok "scripts/skill-catalog.py matches the source's"
{
  printf '# publish-info — written by scripts/publish-plugin.sh; do not edit.\n'
  printf 'plugin-version\t%s\n' "$VERSION"
  printf 'source-commit\t%s\n' "$SRC_COMMIT"
  printf 'published-at\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf 'skills\t%s\n' "$(find "$PLUGIN_DIR/skills" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
  printf 'payload-skills\t%s\n' "$SKILL_COUNT"
  printf 'upstream\t%s\n' "$UPSTREAM"
} > "$PLUGIN_DIR/publish-info.txt"
ok "publish-info.txt stamped (source $SRC_COMMIT, v$VERSION)"

# --- 11. Optional Codex smoke in a throwaway HOME. ------------------------------
if [ $SMOKE -eq 1 ]; then
  bash "$SCRIPT_DIR/smoke-codex.sh" "$MKT_DIR" | sed 's/^/  /' || die "codex smoke failed"
fi

printf '#### publish-plugin done — v%s from %s. Review `git -C %s status`, commit the plugin repo, then bump the submodule pointer.\n' "$VERSION" "$SRC_COMMIT" "$MKT_DIR"
