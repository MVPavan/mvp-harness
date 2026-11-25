#!/usr/bin/env bash
# test-publish-plugin.sh — behaviour test for publish-plugin.sh's copy step.
#
#   test-publish-plugin.sh [PUBLISHER] [MANIFEST] [BUILDER]
#
# Defaults: the sibling publish-plugin.sh, ../publish-manifest.txt and the sibling
# build-template.sh (run only by the U1 cases). Builds a
# synthetic Git source harness and a throwaway plugin copy under one mktemp -d
# directory, runs the publisher until it stops at the `expect` count (after the
# copy), and inspects the copy. Never touches a real plugin or source; removes
# its temp directory on exit. Exit 0 = every case passed.
#
# Covers: Git-ignored files never ship and stale copies are deleted, while
# tracked, negated and untracked-unignored files ship; Git paths are literal
# rsync rules (names holding * ? [ \ never hide a tracked file); plugin-owned
# skills survive; a non-Git source or an unrepresentable name stops the
# publish; manifest `drop`/`strip` keep root-only content out of the copy only,
# and a reworded strip line stops the publish; --check reports the same and
# audits only what would ship. Round 2 (critic 95): a strip never writes through
# a symlink into the source; a wholly ignored source dir stops the publish; two
# strips on one file are refused; a read-only source copy strips cleanly and no
# temp file is left behind. Round 3 (critic 95 r2): --check audits names rsync
# prints escaped (a literal \#123, a tab, a newline); a strip works inside a
# copied read-only directory and restores its mode. U1: the publisher and the
# template builder refuse a source in the .agents/skills layout (.claude/skills
# or one of its entries a symlink, or .agents/skills present) or an unlistable
# .claude/skills, given or found (the U3 workshop has no .claude/rules, even under
# a legacy harness), and write nothing under the plugin.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PUBLISHER="$(realpath "${1:-$HERE/publish-plugin.sh}")"
MANIFEST="$(realpath "${2:-$HERE/../publish-manifest.txt}")"
BUILDER="$(realpath "${3:-$HERE/build-template.sh}")"
GENERICIZE="$HERE/lib/genericize.sh"
COMMON="$HERE/lib/common.sh"
U1_MSG='U10, the publisher for the .agents/skills layout'   # the U1 guard's refusal names the fix

T="$(mktemp -d)"
# u+rwX: fixtures hold read-only dirs and an unlistable (mode 0100) one, which a
# failing run may copy into the plugin.
trap 'chmod -R u+rwX "$T"; rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

PASS=0; FAIL=0
check() {  # check <description> <command...>
  local d="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); printf '  ok    %s\n' "$d"
  else FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$d"; fi
}
absent()  { [ ! -e "$1" ]; }
present() { [ -e "$1" ]; }
has()     { grep -qF -- "$2" "$1"; }   # has <file> <literal text>
lacks()   { ! grep -qF -- "$2" "$1"; }
# snap <dir>: one digest over every entry under <dir>: path, type, mode, link target, file content.
snap() {
  (cd "$1" && find . -print0 | sort -z | while IFS= read -r -d '' f; do
    printf '%s\0%s\0' "$f" "$(stat -c '%F %a' -- "$f")"
    if [ -L "$f" ]; then readlink -- "$f"; elif [ -f "$f" ]; then sha256sum < "$f"; fi
  done | sha256sum)
}

ROUTER_LINE='- `playbooks/skill-curation.md`: adding, placing, reviewing, comparing, updating or retiring a skill.'

# make_source <dir>: a synthetic source harness, committed, with planted
# ignored / tracked / untracked files under .claude/skills.
make_source() {
  local s="$1" k="$1/.claude/skills"
  mkdir -p "$s/.claude/rules" "$s/.claude/scripts" "$s/.claude/agents" \
    "$k/demo/scripts/__pycache__" "$k/wild/scripts" \
    "$k/mvp-mode/playbooks/skill-curation" "$k/harness-scan"
  # Stops the publisher if it ever gets past the count step.
  printf 'import sys\nsys.exit("test stub")\n' > "$s/.claude/scripts/skill-catalog.py"
  printf '# agent\n' > "$s/.claude/agents/one.md"
  printf '__pycache__/\n*.pyc\n!keep.pyc\nbuild/\n' > "$s/.gitignore"
  # Part A: ordinary ignored, negated, forced and untracked files.
  printf '# demo\n' > "$k/demo/SKILL.md"
  printf 'print(1)\n' > "$k/demo/scripts/run.py"
  printf 'x' > "$k/demo/scripts/__pycache__/run.cpython-312.pyc"
  printf 'x' > "$k/demo/stray.pyc"
  printf 'x' > "$k/demo/keep.pyc"
  printf 'x' > "$k/demo/forced.pyc"
  mkdir -p "$k/demo/build"; printf 'x' > "$k/demo/build/out.txt"
  printf 'Use the Agent tool here.\n' > "$k/demo/build/private.md"   # ignored: an audit trigger that never ships
  # Part A: ignored literal names holding rsync metacharacters, each beside a
  # tracked file that an unescaped rule would also match.
  printf '# wild\n' > "$k/wild/SKILL.md"
  printf 'scripts/run*.py\nscripts/q*.sh\nscripts/b*.sh\nscripts/back*.txt\n*.log\n' > "$k/wild/.gitignore"
  printf 'print(2)\n' > "$k/wild/scripts/run.py";      printf 'x' > "$k/wild/scripts/run*.py"
  printf 'echo\n'     > "$k/wild/scripts/qa.sh";       printf 'x' > "$k/wild/scripts/q?.sh"
  printf 'echo\n'     > "$k/wild/scripts/ba.sh";       printf 'x' > "$k/wild/scripts/b[a].sh"
  printf 'x\n'        > "$k/wild/scripts/backsl1.txt"; printf 'x' > "$k/wild/scripts/back\\sl*.txt"
  printf 'x' > "$k/wild/scripts/bs\\x.log"
  # Part B: the root-only curation playbook, its folder and its router line.
  printf '# mvp-mode\n\n- `playbooks/plan.md`: planning.\n%s\n- `playbooks/trace.md`: traces.\n' \
    "$ROUTER_LINE" > "$k/mvp-mode/SKILL.md"
  printf '# plan\n' > "$k/mvp-mode/playbooks/plan.md"
  printf '# curation\n' > "$k/mvp-mode/playbooks/skill-curation.md"
  printf '# placing\n' > "$k/mvp-mode/playbooks/skill-curation/placing.md"
  printf '# root-only\n' > "$k/harness-scan/SKILL.md"
  git -C "$s" init -q
  git -C "$s" add .gitignore .claude/rules .claude/scripts .claude/agents \
    "$k/demo/SKILL.md" "$k/demo/scripts/run.py" \
    "$k/wild/SKILL.md" "$k/wild/.gitignore" "$k/mvp-mode" "$k/harness-scan"
  # Tracked although an ignore rule matches them (the critic's case): -f.
  git -C "$s" add -f "$k/demo/forced.pyc" "$k/wild/scripts/run.py" "$k/wild/scripts/qa.sh" \
    "$k/wild/scripts/ba.sh" "$k/wild/scripts/backsl1.txt"
  git -C "$s" commit -qm fixture
  printf '# notes\n' > "$k/demo/notes.md"   # untracked, not ignored: ships
  # Benign tracked names rsync prints escaped: --check must resolve them, not stop.
  printf '# ok\n' > "$k/demo/ok\\#123.md"; printf '# ok\n' > "$k/demo/tab"$'\t'"ok.md"
  git -C "$s" add "$k/demo/ok\\#123.md" "$k/demo/tab"$'\t'"ok.md"; git -C "$s" commit -qm escaped-names
}

# make_plugin <marketplace-dir>: a throwaway plugin with the publisher under test,
# a plugin-owned skill and stale leftovers from a "past publish".
make_plugin() {
  local p="$1/plugins/mvp-plugin"
  mkdir -p "$p/scripts/lib" "$p/agents" "$p/skills/adopt" "$p/skills/demo/scripts/__pycache__" \
    "$p/skills/mvp-mode/playbooks/skill-curation"
  cp "$PUBLISHER" "$p/scripts/publish-plugin.sh"
  cp "$GENERICIZE" "$COMMON" "$p/scripts/lib/"
  cp "$MANIFEST" "$p/publish-manifest.txt"
  printf '# adopt\n' > "$p/skills/adopt/SKILL.md"
  printf 'x' > "$p/skills/demo/scripts/__pycache__/old.pyc"
  printf 'x' > "$p/skills/demo/stale.pyc"
  printf '# old\n' > "$p/skills/mvp-mode/playbooks/skill-curation/old.md"
}

# publish <case-dir> [args...]: run the publisher; output in <case-dir>/out, status in RC.
publish() {
  local c="$1"; shift
  mkdir -p "$c/tmp"   # a private TMPDIR, so leftover temp files are visible
  TMPDIR="$c/tmp" HARNESS_SRC="$c/src" bash "$c/mkt/plugins/mvp-plugin/scripts/publish-plugin.sh" --allow-dirty "$@" \
    > "$c/out" 2>&1
  RC=$?
  return 0
}

echo "#### test-publish-plugin: $PUBLISHER"
echo "     manifest: $MANIFEST"

# --- Case 1: a real run on the full fixture. ------------------------------------
C="$T/full"; make_source "$C/src"; make_plugin "$C/mkt"
SRC_SKILL_SHA="$(sha256sum < "$C/src/.claude/skills/mvp-mode/SKILL.md")"
publish "$C"
S="$C/mkt/plugins/mvp-plugin/skills"; K="$C/src/.claude/skills"
echo "-- real run (stopped at: $(grep -m1 'publish FAIL' "$C/out" || echo 'no stop line'))"
check "publisher reached the copy step and stopped at the expect count" has "$C/out" "publish FAIL: expect skills"
check "A: tracked file ships (demo/scripts/run.py)" present "$S/demo/scripts/run.py"
check "A: ignored __pycache__/ does not ship" absent "$S/demo/scripts/__pycache__/run.cpython-312.pyc"
check "A: ignored stray.pyc does not ship" absent "$S/demo/stray.pyc"
check "A: ignored build/ does not ship" absent "$S/demo/build"
check "A: stale old.pyc in the plugin copy is deleted" absent "$S/demo/scripts/__pycache__/old.pyc"
check "A: stale stale.pyc in the plugin copy is deleted" absent "$S/demo/stale.pyc"
check "A: force-added (tracked) forced.pyc ships" present "$S/demo/forced.pyc"
check "A: negated !keep.pyc ships" present "$S/demo/keep.pyc"
check "A: untracked, unignored notes.md ships" present "$S/demo/notes.md"
check "A: '*' case: ignored literal run*.py does not ship" absent "$S/wild/scripts/run*.py"
check "A: '*' case: tracked run.py beside it ships" present "$S/wild/scripts/run.py"
check "A: '?' case: ignored literal q?.sh does not ship" absent "$S/wild/scripts/q?.sh"
check "A: '?' case: tracked qa.sh beside it ships" present "$S/wild/scripts/qa.sh"
check "A: '[' case: ignored literal b[a].sh does not ship" absent "$S/wild/scripts/b[a].sh"
check "A: '[' case: tracked ba.sh beside it ships" present "$S/wild/scripts/ba.sh"
check "A: '\\' case: ignored literal back\\sl*.txt does not ship" absent "$S/wild/scripts/back\\sl*.txt"
check "A: '\\' case: tracked backsl1.txt beside it ships" present "$S/wild/scripts/backsl1.txt"
check "A: '\\' case: ignored bs\\x.log (no wildcard) does not ship" absent "$S/wild/scripts/bs\\x.log"
check "A: plugin-owned skill adopt/ survives" present "$S/adopt/SKILL.md"
check "A: excluded top-level harness-scan/ does not ship" absent "$S/harness-scan"
check "B: playbook skill-curation.md is absent from the copy" absent "$S/mvp-mode/playbooks/skill-curation.md"
check "B: folder skill-curation/ is absent (stale copy deleted)" absent "$S/mvp-mode/playbooks/skill-curation"
check "B: router line is absent from the shipped SKILL.md" lacks "$S/mvp-mode/SKILL.md" '`playbooks/skill-curation.md`'
check "B: other router lines and playbooks ship" has "$S/mvp-mode/SKILL.md" '`playbooks/trace.md`'
check "B: sibling playbook plan.md ships" present "$S/mvp-mode/playbooks/plan.md"
check "B: source keeps the playbook" present "$K/mvp-mode/playbooks/skill-curation.md"
check "B: source keeps the folder" present "$K/mvp-mode/playbooks/skill-curation/placing.md"
check "B: source SKILL.md is byte-identical (router line kept)" \
  test "$(sha256sum < "$K/mvp-mode/SKILL.md")" = "$SRC_SKILL_SHA"
check "R5: no temp file left in TMPDIR" test -z "$(ls -A "$C/tmp")"
check "R5: no strip temp left in the plugin" test -z "$(find "$C/mkt" -name '.strip.*')"

# --- Case 2: --check on a fresh fixture reports the same, writes nothing. -------
C="$T/check"; make_source "$C/src"; make_plugin "$C/mkt"
BEFORE="$(cd "$C/mkt" && find . -print0 | sort -z | xargs -0 ls -ld --time-style=+%s | sha256sum)"
publish "$C" --check
AFTER="$(cd "$C/mkt" && find . -print0 | sort -z | xargs -0 ls -ld --time-style=+%s | sha256sum)"
echo "-- --check"
check "--check completes" has "$C/out" "publish-plugin --check done"
check "--check writes nothing to the plugin" test "$BEFORE" = "$AFTER"
check "--check lists no ignored .pyc / __pycache__ / build to copy" \
  sh -c '! grep -E "^ +>f.*(\.pyc|__pycache__|build/)" "$1" | grep -v forced.pyc | grep -v keep.pyc | grep -q .' _ "$C/out"
check "--check deletes the stale .pyc files" has "$C/out" "*deleting   demo/stale.pyc"
check "--check lists no skill-curation path to copy" \
  sh -c '! grep -E "^ +>f.*skill-curation" "$1" | grep -q .' _ "$C/out"
check "--check deletes the stale skill-curation folder" has "$C/out" "*deleting   mvp-mode/playbooks/skill-curation/"
check "--check reports the router-line strip" has "$C/out" "strip: 1 line(s) starting"
check "--check lists the tracked run.py beside run*.py" has "$C/out" "wild/scripts/run.py"
check "R3: an ignored file holding an audit trigger does not fail --check" lacks "$C/out" "NOT NEUTRAL"

# --- Case 3: a non-Git source stops the publish. --------------------------------
C="$T/nogit"; make_source "$C/src"; make_plugin "$C/mkt"
mv "$C/src/.git" "$C/src.git-moved"
publish "$C"
echo "-- non-Git source"
check "A: non-Git source stops with the error" has "$C/out" "is not a Git checkout"
check "A: non-Git source copies nothing" present "$C/mkt/plugins/mvp-plugin/skills/demo/stale.pyc"

# --- Case 4: an ignored name holding a newline stops the publish. ---------------
C="$T/newline"; make_source "$C/src"; make_plugin "$C/mkt"
printf 'x' > "$C/src/.claude/skills/demo/bad"$'\n'"name.pyc"
publish "$C"
echo "-- newline in an ignored name"
check "A: an unrepresentable name stops with the error" has "$C/out" "newline or carriage return"

# --- Case 5: a reworded router line stops the publish. --------------------------
C="$T/reworded"; make_source "$C/src"; make_plugin "$C/mkt"
sed -i 's/^- `playbooks\/skill-curation.md`:/- `playbooks\/skill-curation.md` covers/' "$C/src/.claude/skills/mvp-mode/SKILL.md"
git -C "$C/src" commit -qam reword
publish "$C"
echo "-- reworded router line"
check "B: reworded router line stops the publish with the error" has "$C/out" "strip line not found"
check "B: reworded router line: nothing copied" absent "$C/mkt/plugins/mvp-plugin/skills/mvp-mode/SKILL.md"
publish "$C" --check
check "B: reworded router line stops --check too" has "$C/out" "strip line not found"

# --- Case 6 (R1): a strip never writes through a symlink into the source. -------
C="$T/symfile"; make_source "$C/src"; make_plugin "$C/mkt"
M="$C/src/.claude/skills/mvp-mode"
mv "$M/SKILL.md" "$M/router.md"; ln -s "$M/router.md" "$M/SKILL.md"
git -C "$C/src" add -A .claude/skills/mvp-mode; git -C "$C/src" commit -qm symlink
SHA="$(sha256sum < "$M/router.md")"
publish "$C"
echo "-- symlinked strip file"
check "R1: a symlinked strip file stops the publish" has "$C/out" "is, or sits under, a symlink in the source"
check "R1: the symlink's target in the source is unchanged" test "$(sha256sum < "$M/router.md")" = "$SHA"
# The link sits inside a real skill (a skill-level link is the U1 layout guard's case).
C="$T/symdir"; make_source "$C/src"; make_plugin "$C/mkt"
mkdir -p "$C/outside-deep"; printf '# deep\n- `x`: root-only.\n' > "$C/outside-deep/router.md"
ln -s "$C/outside-deep" "$C/src/.claude/skills/mvp-mode/deep"
git -C "$C/src" add -A .claude/skills/mvp-mode; git -C "$C/src" commit -qm symlink-dir
printf 'strip    skills/mvp-mode/deep/router.md - `x`:\n' >> "$C/mkt/plugins/mvp-plugin/publish-manifest.txt"
SHA="$(sha256sum < "$C/outside-deep/router.md")"; B="$(snap "$C/mkt")"
publish "$C"
echo "-- strip file under a symlinked directory"
check "R1: a symlinked ancestor of the strip file stops the publish" has "$C/out" "is, or sits under, a symlink in the source"
check "R1: the file behind the symlinked directory is unchanged" \
  test "$(sha256sum < "$C/outside-deep/router.md")" = "$SHA"
check "R1: the plugin is unchanged" test "$(snap "$C/mkt")" = "$B"

# --- Case 7 (R2): a wholly ignored source directory stops the publish. ----------
C="$T/ignskills"; make_source "$C/src"; make_plugin "$C/mkt"
printf '.claude/skills/\n' >> "$C/src/.gitignore"
git -C "$C/src" rm -r -q --cached .claude/skills; git -C "$C/src" commit -qam ignore-skills
publish "$C"
echo "-- whole skills/ ignored"
check "R2: an ignored skills/ source stops the publish" has "$C/out" "ignores the whole source directory .claude/skills"
check "R2: an ignored skills/ source ships no bytecode" absent "$C/mkt/plugins/mvp-plugin/skills/demo/stray.pyc"
check "R2: an ignored skills/ source stops before copying" present "$C/mkt/plugins/mvp-plugin/skills/demo/stale.pyc"
C="$T/ignagents"; make_source "$C/src"; make_plugin "$C/mkt"
printf 'x' > "$C/src/.claude/agents/stray.pyc"
printf '.claude/agents/\n' >> "$C/src/.gitignore"
git -C "$C/src" rm -r -q --cached .claude/agents; git -C "$C/src" commit -qam ignore-agents
publish "$C"
echo "-- whole agents/ ignored"
check "R2: an ignored agents/ source stops the publish" has "$C/out" "ignores the whole source directory .claude/agents"
check "R2: an ignored agents/ source ships no bytecode" absent "$C/mkt/plugins/mvp-plugin/agents/stray.pyc"
check "R2: an ignored agents/ source stops before copying any source" \
  present "$C/mkt/plugins/mvp-plugin/skills/demo/stale.pyc"

# --- Case 8 (R4): two strips on one file are refused. ---------------------------
C="$T/twostrips"; make_source "$C/src"; make_plugin "$C/mkt"
printf 'strip    skills/mvp-mode/SKILL.md - `playbooks/trace.md`:\n' >> "$C/mkt/plugins/mvp-plugin/publish-manifest.txt"
publish "$C"
echo "-- two strips on one file"
check "R4: a second strip for the same file stops the publish" has "$C/out" "more than one strip for skills/mvp-mode/SKILL.md"
publish "$C" --check
check "R4: a second strip for the same file stops --check too" has "$C/out" "more than one strip for skills/mvp-mode/SKILL.md"

# --- Case 9 (R5): a read-only source file strips cleanly, no temp left. ---------
C="$T/readonly"; make_source "$C/src"; make_plugin "$C/mkt"
chmod 444 "$C/src/.claude/skills/mvp-mode/SKILL.md"
publish "$C"
S="$C/mkt/plugins/mvp-plugin/skills"
echo "-- read-only source strip file"
check "R5: a read-only strip file still reaches the count step" has "$C/out" "publish FAIL: expect skills"
check "R5: its shipped copy lacks the router line" lacks "$S/mvp-mode/SKILL.md" '`playbooks/skill-curation.md`'
check "R5: its shipped copy stays read-only" test "$(stat -c %a "$S/mvp-mode/SKILL.md")" = 444
check "R5: no temp file left in TMPDIR" test -z "$(ls -A "$C/tmp")"
check "R5: no strip temp left in the plugin" test -z "$(find "$C/mkt" -name '.strip.*')"

# --- Case 10 (N1): --check audits names rsync prints escaped. -----------------
C="$T/escaped"; make_source "$C/src"; make_plugin "$C/mkt"
D="$C/src/.claude/skills/demo"
printf 'Use the Agent tool.\n' > "$D/bad\\#123.md"
printf 'Use the Agent tool.\n' > "$D/tab"$'\t'"bad.md"
printf 'Use the Agent tool.\n' > "$D/nl"$'\n'"bad.md"
git -C "$C/src" add -A .claude/skills/demo; git -C "$C/src" commit -qm escaped-triggers
publish "$C" --check
echo "-- escaped names holding an audit trigger"
check "N1: --check fails the audit on them" has "$C/out" "provider-neutrality audit failed (source)"
check "N1: a literal \\#123 name is audited" has "$C/out" 'NOT NEUTRAL .claude/skills/demo/bad\#123.md:'
check "N1: a name with a tab is audited" has "$C/out" "NOT NEUTRAL .claude/skills/demo/tab"$'\t'"bad.md:"
check "N1: a name with a newline is audited" has "$C/out" "NOT NEUTRAL .claude/skills/demo/nl"
check "N1: exactly the three planted files fail" test "$(grep -c 'NOT NEUTRAL' "$C/out")" = 3

# --- Case 11 (N2): a strip inside a copied read-only directory. ---------------
C="$T/rodir"; make_source "$C/src"; make_plugin "$C/mkt"
M="$C/src/.claude/skills/mvp-mode"
SHA="$(sha256sum < "$M/SKILL.md")"
chmod 555 "$M"
publish "$C"
S="$C/mkt/plugins/mvp-plugin/skills"
echo "-- strip file (644) in a read-only (555) directory"
check "N2: the publish reaches the count step" has "$C/out" "publish FAIL: expect skills"
check "N2: the shipped copy lacks the router line" lacks "$S/mvp-mode/SKILL.md" '`playbooks/skill-curation.md`'
check "N2: the source SKILL.md is unchanged" test "$(sha256sum < "$M/SKILL.md")" = "$SHA"
check "N2: the source directory keeps mode 555" test "$(stat -c %a "$M")" = 555
check "N2: the shipped directory's mode 555 is restored" test "$(stat -c %a "$S/mvp-mode")" = 555
check "N2: the shipped copy keeps mode 644" test "$(stat -c %a "$S/mvp-mode/SKILL.md")" = 644
check "N2: no temp file left in TMPDIR" test -z "$(ls -A "$C/tmp")"
check "N2: no strip temp left in the plugin" test -z "$(find "$C/mkt" -name '.strip.*')"

# --- Case 12 (U1): the old publisher and builder refuse the .agents/skills layout.
# migrate <src> <kind>: give a fixture source one mark of the migrated layout.
migrate() {
  local s="$1"
  mkdir -p "$s/.codex" "$s/elsewhere"   # .codex: the builder's discovery marker
  case "$2" in
    dirlink)  mv "$s/.claude/skills" "$s/elsewhere/skills"; ln -s ../elsewhere/skills "$s/.claude/skills" ;;
    perskill) mv "$s/.claude/skills/demo" "$s/elsewhere/demo"; ln -s ../../elsewhere/demo "$s/.claude/skills/demo" ;;
    agents)   mkdir -p "$s/.agents/skills/demo"; printf '# demo\n' > "$s/.agents/skills/demo/SKILL.md" ;;
  esac
}
# to_workshop <src> dir|per: the U3 layout: real .agents/skills, the Claude view a
# directory link or one link per skill, no .claude/rules.
to_workshop() {
  local s="$1" n
  mkdir -p "$s/.agents" "$s/.codex"; rmdir "$s/.claude/rules"
  mv "$s/.claude/skills" "$s/.agents/skills"
  if [ "$2" = dir ]; then ln -s ../.agents/skills "$s/.claude/skills"
  else
    mkdir "$s/.claude/skills"
    for n in "$s/.agents/skills"/*/; do n="${n%/}"; n="${n##*/}"; ln -s "../../.agents/skills/$n" "$s/.claude/skills/$n"; done
  fi
}
# make_builder <plugin-dir>: a throwaway plugin holding the builder under test.
make_builder() {
  mkdir -p "$1/scripts/lib"
  cp "$BUILDER" "$1/scripts/build-template.sh"
  cp "$GENERICIZE" "$COMMON" "$1/scripts/lib/"
  cp "$HERE/template-exclude.txt" "$1/scripts/"
}
# build <case-dir> <plugin-dir> [src]: run the builder (HARNESS_SRC=<src>, unset when empty).
build() {
  if [ -n "${3:-}" ]; then HARNESS_SRC="$3" bash "$2/scripts/build-template.sh" > "$1/out" 2>&1
  else env -u HARNESS_SRC bash "$2/scripts/build-template.sh" > "$1/out" 2>&1; fi
  RC=$?
}
# found <case-dir> <plugin-dir> [args...]: run the publisher with HARNESS_SRC unset.
found() {
  local c="$1" p="$2"; shift 2
  mkdir -p "$c/tmp"
  TMPDIR="$c/tmp" env -u HARNESS_SRC bash "$p/scripts/publish-plugin.sh" --allow-dirty "$@" > "$c/out" 2>&1
  RC=$?
}
# refused <case-dir> <snapshot-before> <dir>: the last run failed, named U10, and left <dir> unchanged.
refused() {
  local named=no same=no
  has "$1/out" "$U1_MSG" && named=yes
  [ "$(snap "$3")" = "$2" ] && same=yes
  [ "$RC" -ne 0 ] && [ $named = yes ] && [ $same = yes ] && return 0
  printf '        exit %s, names U10: %s, plugin unchanged: %s, last line: %s\n' "$RC" $named $same "$(tail -n1 "$1/out")"
  return 1
}
echo "-- U1: migrated-layout sources"
for kind in dirlink perskill agents; do
  C="$T/u1-$kind"; make_source "$C/src"; make_plugin "$C/mkt"; make_builder "$C/bld"; migrate "$C/src" "$kind"
  B="$(snap "$C/mkt")"; publish "$C"
  check "U1: $kind source, HARNESS_SRC: the publisher refuses, names U10, writes nothing" refused "$C" "$B" "$C/mkt"
  if [ "$kind" = dirlink ]; then
    B="$(snap "$C/mkt")"; publish "$C" --check
    check "U1: $kind source, HARNESS_SRC: --check refuses, names U10, writes nothing" refused "$C" "$B" "$C/mkt"
  fi
  B="$(snap "$C/bld")"; build "$C" "$C/bld" "$C/src"
  check "U1: $kind source, HARNESS_SRC: the builder refuses, names U10, writes nothing" refused "$C" "$B" "$C/bld"
done
# A real .claude/skills that cannot be listed is refused, not taken as link-free.
C="$T/u1-locked"; make_source "$C/src"; make_plugin "$C/mkt"; make_builder "$C/bld"; migrate "$C/src" perskill
chmod 0100 "$C/src/.claude/skills"   # restored below and by the trap
if ls "$C/src/.claude/skills" >/dev/null 2>&1; then
  echo "  skip  U1: unlistable skills dir (this runner can list a mode-0100 directory)"
else
  B="$(snap "$C/mkt")"; publish "$C"
  check "U1: unlistable skills dir, HARNESS_SRC: the publisher refuses, names U10, writes nothing" refused "$C" "$B" "$C/mkt"
  check "U1: unlistable skills dir: the publisher names the listing error" has "$C/out" "cannot list"
  B="$(snap "$C/bld")"; build "$C" "$C/bld" "$C/src"
  check "U1: unlistable skills dir, HARNESS_SRC: the builder refuses, names U10, writes nothing" refused "$C" "$B" "$C/bld"
  check "U1: unlistable skills dir: the builder names the listing error" has "$C/out" "cannot list"
fi
chmod 755 "$C/src/.claude/skills"
# Found by the upward search: the U3 workshop (no .claude/rules), alone or inside a legacy harness.
for layout in dir per; do
  for anc in alone legacy; do
    C="$T/u1-found-$layout-$anc"; W="$C/ws"
    if [ "$anc" = legacy ]; then make_source "$C/legacy"; mkdir -p "$C/legacy/.codex"; W="$C/legacy/ws"; fi
    make_source "$W"; to_workshop "$W" "$layout"
    make_plugin "$W/mkt"; make_builder "$W/bld"   # inside the workshop
    P="$W/mkt/plugins/mvp-plugin"; d="U1: $layout-link workshop, $anc, found"
    B="$(snap "$W/mkt")"; found "$C" "$P"
    check "$d: the publisher refuses, names U10, writes nothing" refused "$C" "$B" "$W/mkt"
    B="$(snap "$W/mkt")"; found "$C" "$P" --check
    check "$d: --check refuses, names U10, writes nothing" refused "$C" "$B" "$W/mkt"
    B="$(snap "$W/bld")"; build "$C" "$W/bld"
    check "$d: the builder refuses, names U10, writes nothing" refused "$C" "$B" "$W/bld"
  done
done

echo "#### $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
