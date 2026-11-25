#!/usr/bin/env bash
# Full run of build-template.sh on a fixture made from the source harness's TRACKED
# files (real AGENTS.md, so the genericize rules and the leak check run for real),
# with this plugin placed inside it so the builder discovers the fixture itself.
#   bash plugins/mvp-plugin/scripts/test-build-template.sh
# SRC_ROOT overrides the source harness (default: this submodule's superproject).
# Nothing outside a mode-700 mktemp -d directory is written.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUG="$(cd "$SCRIPT_DIR/.." && pwd)"
SRC="${SRC_ROOT:-$(git -C "$PLUG" rev-parse --show-superproject-working-tree 2>/dev/null)}"
[ -n "$SRC" ] && [ -d "$SRC/.agents/skills" ] || { echo "FAIL: source harness not found (set SRC_ROOT)"; exit 1; }
command -v rsync >/dev/null 2>&1 || { echo "FAIL: rsync is required"; exit 1; }

TMP="$(mktemp -d)"; chmod 700 "$TMP"
trap 'rm -rf -- "$TMP"' EXIT
pass=0; fail=0
ok() { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
no() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }
chk() { if eval "$2"; then ok "$1"; else no "$1"; fi; }
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
G() { git -C "$FX" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }

# --- Fixture: the source's tracked inputs, committed, plus this plugin (tracked and new files).
FX="$TMP/src"; FP="$FX/mvp-harness/plugins/mvp-plugin"
mkdir -p "$FX" "$FP"
git -C "$SRC" ls-files -z -- .agents .claude .codex AGENTS.md CLAUDE.md \
  | rsync -a --from0 --files-from=- "$SRC/" "$FX/" || { echo "FAIL: fixture copy (source)"; exit 1; }
git -C "$PLUG" ls-files -z --cached --others --exclude-standard \
  | rsync -a --from0 --files-from=- "$PLUG/" "$FP/" || { echo "FAIL: fixture copy (plugin)"; exit 1; }
printf '__pycache__/\n.claude/worktrees/\n.claude/settings.local.json\n/mvp-harness/\n' > "$FX/.gitignore"
G init -q && G add -A && G commit -qm fixture || { echo "FAIL: fixture commit"; exit 1; }
# Planted ignored files: never tracked, so they must never reach the template.
mkdir -p "$FX/.claude/hooks/__pycache__" "$FX/.claude/worktrees/wt1" "$FX/.codex/hooks/__pycache__"
printf 'x' > "$FX/.claude/hooks/__pycache__/x.pyc"
printf 'x' > "$FX/.codex/hooks/__pycache__/x.pyc"
printf 'x' > "$FX/.claude/worktrees/wt1/stray.txt"
chk "planted files are ignored, fixture is clean" \
  '[ -z "$(G status --porcelain)" ] && [ -n "$(G status --porcelain --ignored)" ]'

TPL="$FP/template"; M="$TPL/harness-manifest.txt"
run_build() { (unset HARNESS_SRC; bash "$FP/scripts/build-template.sh" "$@") >"$TMP/out" 2>&1; }

# --- 1. Clean fixture: discovery through .agents/skills, full build, leak check passes.
run_build; rc=$?
chk "build exits 0 on the clean fixture" '[ "$rc" -eq 0 ]'
[ "$rc" -eq 0 ] || sed 's/^/      | /' "$TMP/out" | tail -15

chk "no __pycache__ / .pyc in template" '[ -z "$(find "$TPL" \( -name __pycache__ -o -name "*.pyc" \) 2>/dev/null)" ]'
chk "no worktrees/stray.txt in template" '[ -z "$(find "$TPL" \( -name worktrees -o -name stray.txt \) 2>/dev/null)" ]'
chk "manifest exists" '[ -f "$M" ]'
chk "no harness-manifest.txt* entry inside the manifest" '! grep -q "^harness-manifest\.txt" "$M" 2>/dev/null'
chk "no manifest temp file left in or beside the template" '[ -z "$(find "$FP" -name "*manifest*.tmp*" -o -name ".harness-manifest*" 2>/dev/null)" ]'

bad=0; n=0
while IFS="$(printf '\t')" read -r p h; do
  case "$p" in '#'*|'') continue ;; esac
  n=$((n+1))
  if [ ! -f "$TPL/$p" ] || [ "$(sha "$TPL/$p")" != "$h" ]; then bad=$((bad+1)); printf '      bad entry: %s\n' "$p"; fi
done < "${M:-/dev/null}" 2>/dev/null
chk "every manifest entry ($n) exists with a matching sha256" '[ "$n" -gt 0 ] && [ "$bad" -eq 0 ]'
grep -v '^#' "$M" 2>/dev/null | cut -f1 | sort > "$TMP/mset"
(cd "$TPL" 2>/dev/null && find . -type f ! -path ./harness-manifest.txt | sed 's|^\./||' | sort) > "$TMP/tset"
chk "manifest path set equals the template's file set" 'cmp -s "$TMP/mset" "$TMP/tset"'

# Expected residue, from the fixture's tracked list: every tracked .claude/.codex file
# minus the excluded areas, dot-less, plus the two root instruction files.
G ls-files -- .claude .codex | grep -vE '^\.(claude|codex)/(skills|project|commands|docs|scripts|README\.md|settings\.local\.json|hooks/harness-)' \
  | sed 's|^\.||' | { cat; printf 'AGENTS.md\nCLAUDE.md\n'; } | sort > "$TMP/want"
chk "template file set is exactly the tracked residue ($(wc -l < "$TMP/want" | tr -d ' ') files)" 'cmp -s "$TMP/want" "$TMP/tset"'
cmp -s "$TMP/want" "$TMP/tset" || diff "$TMP/want" "$TMP/tset" | sed 's/^/      /' | head -10
chk "claude/agents/*.md ships as residue" '[ "$(find "$TPL/claude/agents" -name "*.md" 2>/dev/null | wc -l)" -gt 0 ]'
chk "no .agents/settings.json, beads/, claude/rules/, claude/skills in template" \
  '[ ! -e "$TPL/agents/settings.json" ] && [ ! -e "$TPL/beads" ] && [ ! -e "$TPL/claude/rules" ] && [ ! -e "$TPL/claude/skills" ]'
chk "AGENTS.md workshop-only lines genericized" \
  '! grep -qE "workflow_interpreter|wf:attention|reference_tools|harness-settings|strict subset" "$TPL/AGENTS.md" 2>/dev/null && grep -q "read-only" "$TPL/AGENTS.md"'

# --- 2. Dirty tracked input: refused before anything is written; accepted with --allow-dirty.
before="$(sha "$M" 2>/dev/null)"
printf '# dirty\n' >> "$FX/.codex/config.toml"
run_build; rc=$?
chk "dirty fixture refused" '[ "$rc" -ne 0 ] && grep -q "uncommitted" "$TMP/out"'
chk "refusal wrote nothing" '[ "$(sha "$M" 2>/dev/null)" = "$before" ]'
run_build --allow-dirty; rc=$?
chk "dirty fixture accepted with --allow-dirty" '[ "$rc" -eq 0 ] && grep -q "^# dirty" "$TPL/codex/config.toml"'
G checkout -q -- .codex/config.toml

# --- 3. The manifest writer refuses a template whose file set differs from the expected list.
MT="$TMP/mt"; mkdir -p "$MT/tpl/a"; printf 'x' > "$MT/tpl/a/f"; printf 'a/f\n' > "$MT/want"
mrun() { (. "$FP/scripts/lib/common.sh"; . "$FP/scripts/lib/manifest.sh"; hp_write_manifest "$MT/tpl" "$MT/want") >/dev/null 2>&1; }
chk "manifest writer accepts the exact set" 'mrun && [ -f "$MT/tpl/harness-manifest.txt" ]'
printf 'y' > "$MT/tpl/a/extra"
chk "manifest writer refuses an unexpected file" '! mrun'
printf 'a/extra\na/gone\n' >> "$MT/want"
chk "manifest writer refuses a missing file" '! mrun'
chk "manifest writer leaves no temp file" '[ -z "$(find "$MT" -name "tpl.manifest.*")" ]'

# --- 4. A source whose .agents/skills is a link is not a source harness.
L="$TMP/linked"; mkdir -p "$L/.codex" "$L/.agents" "$L/real/skills"; ln -s ../real/skills "$L/.agents/skills"
(cd "$L" && git init -q)
(HARNESS_SRC="$L" bash "$FP/scripts/build-template.sh") >"$TMP/out" 2>&1; rc=$?
chk "HARNESS_SRC without a real .agents/skills refused" '[ "$rc" -ne 0 ]'

printf 'test-build-template: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
