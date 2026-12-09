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
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum < "$1" | cut -d' ' -f1; else shasum -a 256 < "$1" | cut -d' ' -f1; fi; }
G() { git -C "$FX" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }

# --- Fixture: the source's tracked inputs, committed, plus this plugin (tracked and new files).
FX="$TMP/src"; FP="$FX/mvp-harness/plugins/mvp-plugin"
mkdir -p "$FX" "$FP"
git -C "$SRC" ls-files -z -- .agents .claude .codex AGENTS.md CLAUDE.md \
  | rsync -a --from0 --files-from=- "$SRC/" "$FX/" || { echo "FAIL: fixture copy (source)"; exit 1; }
# The published payload (template/agents/skills) stays out: the residue cases
# build without one, and section F2 plants its own with a --payload-list.
git -C "$PLUG" ls-files -z --cached --others --exclude-standard \
  | { grep -zv '^template/agents/' || true; } \
  | rsync -a --from0 --files-from=- "$PLUG/" "$FP/" || { echo "FAIL: fixture copy (plugin)"; exit 1; }
# The scrub list the builders read lives in the source: its real rules, plus a
# probe token the payload case below plants (a rewrite rule and a leak rule).
SCRUB="$FX/harness_lifecycle/publish-scrub.txt"
mkdir -p "$FX/harness_lifecycle"
cp "$SRC/harness_lifecycle/publish-scrub.txt" "$SCRUB" || { echo "FAIL: fixture copy (scrub list)"; exit 1; }
printf 'rewrite\tleak-probe-token\t<probe>\nleak\tleak-probe-token\ttest probe\n' >> "$SCRUB"
printf '__pycache__/\n.claude/worktrees/\n.claude/settings.local.json\n/mvp-harness/\n' > "$FX/.gitignore"
# A committed delegation roster is the repository's own: tracked, it must never ship.
mkdir -p "$FX/.delegation"; printf '[roles.implementer]\nvendor = "t3"\nmodel = "probe-roster"\n' > "$FX/.delegation/roster.toml"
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
chk "the tracked .delegation/roster.toml never reaches template/" \
  'G ls-files --error-unmatch .delegation/roster.toml >/dev/null 2>&1 && [ -z "$(find "$TPL" -name "roster*.toml" 2>/dev/null)" ] && ! grep -rqF probe-roster "$TPL"'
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
chk "every manifest digest is 64 lowercase hex" '[ -z "$(grep -v "^#" "$M" 2>/dev/null | cut -f2 | grep -vE "^[0-9a-f]{64}$")" ]'
grep -v '^#' "$M" 2>/dev/null | cut -f1 | sort > "$TMP/mset"
(cd "$TPL" 2>/dev/null && find . -type f ! -path ./harness-manifest.txt | sed 's|^\./||' | sort) > "$TMP/tset"
chk "manifest path set equals the template's file set" 'cmp -s "$TMP/mset" "$TMP/tset"'

# Expected residue, from the fixture's tracked list: every tracked .claude/.codex file
# minus the excluded areas, dot-less, plus the two root instruction files.
G ls-files -z -- .claude .codex | tr '\0' '\n' | grep -vE '^\.(claude|codex)/(skills|project|commands|docs|scripts|README\.md|settings\.local\.json|hooks/harness-)' \
  | sed 's|^\.||' | { cat; printf 'AGENTS.md\nCLAUDE.md\n'; } | sort > "$TMP/want"
chk "template file set is exactly the tracked residue ($(wc -l < "$TMP/want" | tr -d ' ') files)" 'cmp -s "$TMP/want" "$TMP/tset"'
cmp -s "$TMP/want" "$TMP/tset" || diff "$TMP/want" "$TMP/tset" | sed 's/^/      /' | head -10
chk "tracked claude/hooks ship as residue" '[ "$(find "$TPL/claude/hooks" -type f 2>/dev/null | wc -l)" -gt 0 ]'
chk "no .agents/settings.json, beads/, claude/rules/, claude/skills in template" \
  '[ ! -e "$TPL/agents/settings.json" ] && [ ! -e "$TPL/beads" ] && [ ! -e "$TPL/claude/rules" ] && [ ! -e "$TPL/claude/skills" ]'
chk "AGENTS.md workshop-only blocks stripped, generic text kept, no marker left" \
  '! grep -qE "workflow_interpreter|wf:attention|reference_tools|harness-settings|strict subset|workshop-only" "$TPL/AGENTS.md" 2>/dev/null && grep -q "^  Submodules, if any, are read-only" "$TPL/AGENTS.md"'

# --- 2. Dirty tracked input: refused before anything is written; accepted with --allow-dirty.
before="$(sha "$M" 2>/dev/null)"
printf '# dirty\n' >> "$FX/.codex/config.toml"
run_build; rc=$?
chk "dirty fixture refused" '[ "$rc" -ne 0 ] && grep -q "uncommitted" "$TMP/out"'
chk "refusal wrote nothing" '[ "$(sha "$M" 2>/dev/null)" = "$before" ]'
run_build --allow-dirty; rc=$?
chk "dirty fixture accepted with --allow-dirty" '[ "$rc" -eq 0 ] && grep -q "^# dirty" "$TPL/codex/config.toml"'
G checkout -q -- .codex/config.toml

# --- F1. Source integrity: guides tracked, no change-hiding index flags, no symlink ancestors.
run_build >/dev/null; before="$(sha "$M" 2>/dev/null)"
G rm -q --cached AGENTS.md && G commit -qm untrack-guide
run_build; rc=$?
chk "untracked AGENTS.md refused" '[ "$rc" -ne 0 ] && grep -q "AGENTS.md" "$TMP/out" && [ "$(sha "$M" 2>/dev/null)" = "$before" ]'
G add AGENTS.md && G commit -qm retrack-guide
for flag in assume-unchanged skip-worktree; do
  before="$(sha "$M" 2>/dev/null)"
  G update-index "--$flag" .codex/config.toml
  printf '# hidden local edit\n' >> "$FX/.codex/config.toml"
  run_build; rc=$?
  chk "$flag tracked input refused" '[ "$rc" -ne 0 ] && grep -q "index flag" "$TMP/out" && [ "$(sha "$M" 2>/dev/null)" = "$before" ]'
  if [ "$flag" = assume-unchanged ]; then
    run_build --allow-dirty; rc=$?
    chk "assume-unchanged input accepted with --allow-dirty" '[ "$rc" -eq 0 ] && grep -q "^# hidden local edit" "$TPL/codex/config.toml"'
  fi
  G update-index "--no-$flag" .codex/config.toml; G checkout -q -- .codex/config.toml
done
mv "$FX/.claude/hooks" "$TMP/hooks-away" && ln -s "$TMP/hooks-away" "$FX/.claude/hooks"
run_build --allow-dirty; rc=$?
chk "symlinked ancestor of a selected file refused, even with --allow-dirty" '[ "$rc" -ne 0 ] && grep -q "symlink" "$TMP/out"'
rm -f -- "$FX/.claude/hooks" && mv "$TMP/hooks-away" "$FX/.claude/hooks"
chk "fixture clean again after F1" '[ -z "$(G status --porcelain)" ]'

# --- F2. The skill payload comes from an explicit list, never from the destination.
run_build >/dev/null; before="$(sha "$M" 2>/dev/null)"
SK="$TPL/agents/skills"; mkdir -p "$SK/local-only/__pycache__" "$SK/demo"
printf 'x' > "$SK/local-only/__pycache__/probe.pyc"
run_build; rc=$?
chk "stale template/agents/skills refused without --payload-list" '[ "$rc" -ne 0 ] && grep -q "payload-list" "$TMP/out" && [ "$(sha "$M" 2>/dev/null)" = "$before" ]'
printf 'demo\n' > "$SK/demo/SKILL.md"
PL="$TMP/payload.list"; printf 'agents/skills/demo/SKILL.md\t%s\n' "$(sha "$SK/demo/SKILL.md")" > "$PL"
run_build --payload-list "$PL"; rc=$?
chk "file not in the payload list refused" '[ "$rc" -ne 0 ] && grep -q "probe.pyc" "$TMP/out"'
rm -r -- "$SK/local-only"
run_build --payload-list "$PL"; rc=$?
chk "listed payload accepted and in the manifest" '[ "$rc" -eq 0 ] && grep -q "^agents/skills/demo/SKILL.md	" "$M"'
ln -- "$SK/demo/SKILL.md" "$TMP/demo-alias"
run_build --payload-list "$PL"; rc=$?
chk "a payload file with another hard link refused" '[ "$rc" -ne 0 ] && grep -q "hard links" "$TMP/out"'
rm -f -- "$TMP/demo-alias"
chk "the manifest keeps the listed payload digest" '[ "$(grep "^agents/skills/demo/SKILL.md	" "$M" | cut -f2)" = "$(cut -f2 "$PL")" ]'
printf 'see leak-probe-token/x\n' > "$SK/demo/SKILL.md"
printf 'agents/skills/demo/SKILL.md\t%s\n' "$(sha "$SK/demo/SKILL.md")" > "$PL"; before_demo="$(sha "$SK/demo/SKILL.md")"
run_build --payload-list "$PL"; rc=$?
chk "a listed payload is never rewritten; a leak in it fails the build" '[ "$rc" -ne 0 ] && [ "$(sha "$SK/demo/SKILL.md")" = "$before_demo" ]'
printf 'demo\n' > "$SK/demo/SKILL.md"
printf 'agents/skills/demo/SKILL.md\t%s\n' "$(sha "$SK/demo/SKILL.md")" > "$PL"
printf 'changed\n' > "$SK/demo/SKILL.md"
run_build --payload-list "$PL"; rc=$?
chk "payload file whose hash differs from the list refused" '[ "$rc" -ne 0 ]'
rm -r -- "$TPL/agents"

# --- F3. A directory where the manifest goes fails the build; nothing is moved into it.
rm -f -- "$M"; mkdir "$M"
run_build; rc=$?
chk "directory at harness-manifest.txt fails the build, left empty" '[ "$rc" -ne 0 ] && [ -d "$M" ] && [ -z "$(ls -A "$M")" ]'
rm -r -- "$M"

# --- F4. Names with backslashes: raw staged names, digests of contents, 64 hex.
printf 'a\n' > "$FX/.claude/hooks/ok\file.md"; printf 'b\n' > "$FX/.claude/hooks/ok\#123.md"
G add -- '.claude/hooks/ok\file.md' '.claude/hooks/ok\#123.md' && G commit -qm backslash
run_build; rc=$?
chk "build with backslash-named tracked files exits 0" '[ "$rc" -eq 0 ]'
[ "$rc" -eq 0 ] || sed 's/^/      | /' "$TMP/out" | tail -8
chk "backslash names listed raw with their content digests" \
  'grep -qxF "claude/hooks/ok\file.md	$(sha "$FX/.claude/hooks/ok\file.md")" "$M" && grep -qxF "claude/hooks/ok\#123.md	$(sha "$FX/.claude/hooks/ok\#123.md")" "$M"'
chk "every digest still 64 lowercase hex" '[ -z "$(grep -v "^#" "$M" 2>/dev/null | cut -f2 | grep -vE "^[0-9a-f]{64}$")" ]'
G rm -q -- '.claude/hooks/ok\file.md' '.claude/hooks/ok\#123.md' && G commit -qm unbackslash
NL=$'.claude/docs/a\nS decoy.md'; mkdir -p "$FX/.claude/docs"; printf 'n\n' > "$FX/$NL"
G add -- "$NL" && G commit -qm newline-name
run_build; rc=$?
chk "a newline in a tracked name is not read as an index flag" '[ "$rc" -eq 0 ] && [ ! -e "$TPL/claude/docs" ]'
G rm -q -- "$NL" && G commit -qm unnewline

# --- F5. Workshop-only blocks: stripped by marker, whatever they say; markers counted.
cp "$FX/AGENTS.md" "$TMP/AGENTS.orig"
perl -0pi -e 's{^- This repo also holds the first-party .*?by hand\.\n}{- The interpreter in this checkout runs its Python gate locally. It owns a tracker\n  label that must stay under its control.\n}ms' "$FX/AGENTS.md"
G commit -qam reword
run_build; rc=$?
chk "reworded workshop-only block stripped" '[ "$rc" -eq 0 ] && ! grep -q "interpreter in this checkout" "$TPL/AGENTS.md"'
cp "$TMP/AGENTS.orig" "$FX/AGENTS.md"
perl -0pi -e 's{^<!-- /workshop-only -->\n}{}m' "$FX/AGENTS.md"
G commit -qam drop-close-marker
run_build; rc=$?
chk "missing closing marker fails the build" '[ "$rc" -ne 0 ] && grep -q "marker" "$TMP/out"'
cp "$TMP/AGENTS.orig" "$FX/AGENTS.md"
perl -0pi -e 's{^<!-- workshop-only -->\n- The plugin.*?<!-- /workshop-only -->\n}{}ms' "$FX/AGENTS.md"
G commit -qam drop-block
run_build; rc=$?
chk "wrong workshop-only block count fails the build" '[ "$rc" -ne 0 ] && grep -q "marker" "$TMP/out"'
cp "$TMP/AGENTS.orig" "$FX/AGENTS.md"; G commit -qam restore-guide

# --- 3. The manifest writer refuses a template whose file set differs from the expected list.
MT="$TMP/mt"; mkdir -p "$MT/tpl/a"; printf 'x' > "$MT/tpl/a/f"; printf 'a/f\n' > "$MT/want"
mrun() { (. "$FP/scripts/lib/common.sh"; . "$FP/scripts/lib/manifest.sh"; hp_write_manifest "$MT/tpl" "$MT/want") >/dev/null 2>&1; }
chk "manifest writer accepts the exact set" 'mrun && [ -f "$MT/tpl/harness-manifest.txt" ]'
printf 'y' > "$MT/tpl/a/extra"
chk "manifest writer refuses an unexpected file" '! mrun'
printf 'a/extra\na/gone\n' >> "$MT/want"
chk "manifest writer refuses a missing file" '! mrun'
chk "manifest writer leaves no temp file" '[ -z "$(find "$MT" -name "tpl.manifest.*")" ]'

# --- 3b. The sweep applies the list's rewrites literally and writes only changed files.
SW="$TMP/sweep"; mkdir -p "$SW/src/harness_lifecycle" "$SW/t"
printf 'rewrite\tprobe-(path)\t$HOME\\1\nrewrite\tcaseprobe\tX\ti\nleak\tprobe-path\tprobe\n' > "$SW/src/harness_lifecycle/publish-scrub.txt"
printf 'a probe-path and CaseProbe\n' > "$SW/t/a.md"; printf 'untouched\n' > "$SW/t/b.md"; touch -d '2000-01-01' "$SW/t/b.md"
(. "$FP/scripts/lib/genericize.sh"; hp_load_scrub "$SW/src" && hp_sweep_tree "$SW/t" && hp_leak_check "$SW/t") >"$TMP/out" 2>&1; rc=$?
chk "sweep rewrites by the list, replacement literal, case-blind on i" '[ "$rc" -eq 0 ] && [ "$(cat "$SW/t/a.md")" = "a \$HOME\\1 and X" ]'
chk "sweep leaves an unchanged file's mtime alone" '[ "$(stat -c %Y "$SW/t/b.md")" = "$(date -d 2000-01-01 +%s)" ]'
(. "$FP/scripts/lib/genericize.sh"; hp_sweep_tree "$SW/t") >"$TMP/out" 2>&1; rc=$?
chk "sweep refuses to run with no list loaded" '[ "$rc" -ne 0 ] && grep -q "no scrub list loaded" "$TMP/out"'

# --- 4a. No scrub list in the source: the build fails before writing anything.
mv -- "$SCRUB" "$TMP/scrub.saved"
before_m="$(sha "$M" 2>/dev/null)"
run_build; rc=$?
chk "a source without its scrub list fails the build, template untouched" '[ "$rc" -ne 0 ] && grep -q "scrub list" "$TMP/out" && [ "$(sha "$M" 2>/dev/null)" = "$before_m" ]'
printf 'rewrite\tx\ty\n' > "$SCRUB"
run_build; rc=$?
chk "a scrub list with no leak rule fails the build" '[ "$rc" -ne 0 ] && grep -q "no leak rule" "$TMP/out"'
mv -- "$TMP/scrub.saved" "$SCRUB"

# --- 4. A source whose .agents/skills is a link is not a source harness.
L="$TMP/linked"; mkdir -p "$L/.codex" "$L/.agents" "$L/real/skills"; ln -s ../real/skills "$L/.agents/skills"
(cd "$L" && git init -q)
(HARNESS_SRC="$L" bash "$FP/scripts/build-template.sh") >"$TMP/out" 2>&1; rc=$?
chk "HARNESS_SRC without a real .agents/skills refused" '[ "$rc" -ne 0 ]'

printf 'test-build-template: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
