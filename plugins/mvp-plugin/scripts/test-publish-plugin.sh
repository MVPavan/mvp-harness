#!/usr/bin/env bash
# test-publish-plugin.sh — behaviour test for publish-plugin.sh (distribution
# model B) and smoke-codex.sh's parse step.
#
#   test-publish-plugin.sh [SCRIPTS_DIR]
#
# Default: this file's directory. Each case builds a synthetic workshop under one
# mktemp -d directory: a Git checkout with a real .agents/skills, the Claude view
# .claude/skills -> ../.agents/skills, .codex, AGENTS.md/CLAUDE.md, the root
# skill-catalog.py and .repo-context/harness-settings.txt, and NO .claude/rules;
# the marketplace (its own Git checkout) sits inside it at mvp-harness/, with a
# copy of the plugin scripts under test. The publisher runs as documented
# (`publish-plugin.sh --check`, then the non-check publish) with HARNESS_SRC
# unset, so it finds the workshop by the upward search. Never touches a real
# plugin or source, never calls a provider (the smoke cases use --parse-only and
# a stub codex on PATH), and removes its temp directory on exit. Exit 0 = every
# case passed.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="$(realpath "${1:-$HERE}")"
PLUG_SRC="$(cd "$SCRIPTS/.." && pwd)"
MKT_SRC="$(cd "$PLUG_SRC/../.." && pwd)"
# The root catalog generator: beside the plugin in the workshop, else the copy the
# publisher leaves in the plugin's scripts/.
CATALOG_SRC=""
for c in "$MKT_SRC/../.claude/scripts/skill-catalog.py" "$SCRIPTS/skill-catalog.py"; do
  [ -f "$c" ] && { CATALOG_SRC="$(realpath "$c")"; break; }
done
[ -n "$CATALOG_SRC" ] || { echo "FATAL: no skill-catalog.py found (workshop .claude/scripts or $SCRIPTS)"; exit 2; }

T="$(mktemp -d)"
trap 'chmod -R u+rwX "$T"; rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

PASS=0; FAIL=0
check() {  # check <description> <command...>
  local d="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); printf '  ok    %s\n' "$d"
  else FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$d"; fi
}
absent()  { [ ! -e "$1" ] && [ ! -L "$1" ]; }
present() { [ -e "$1" ]; }
has()     { grep -qF -- "$2" "$1"; }   # has <file> <literal text>
lacks()   { ! grep -qF -- "$2" "$1"; }
# empty_dir <dir>: nothing left there but the claude-<uid> cache the claude CLI keeps under TMPDIR.
empty_dir() {
  local left; left="$(ls -A "$1" | grep -vx "claude-$(id -u)" || true)"
  [ -z "$left" ] || { printf '        left: %s\n' "$(printf '%s' "$left" | tr '\n' ' ')"; return 1; }
}
rc_is()   { [ "$RC" = "$1" ] || { printf '        exit %s, want %s; last lines:\n' "$RC" "$1"; tail -n5 "$OUT" | sed 's/^/          /'; return 1; }; }
rc_fail() { [ "$RC" -ne 0 ] || { printf '        exit 0, want a failure\n'; return 1; }; }
# snap <dir>: one digest over every entry under <dir>: path, type, mode, link target, file content.
snap() {
  (cd "$1" && find . -path ./.git -prune -o -print0 | sort -z | while IFS= read -r -d '' f; do
    printf '%s\0%s\0' "$f" "$(stat -c '%F %a' -- "$f")"
    if [ -L "$f" ]; then readlink -- "$f"; elif [ -f "$f" ]; then sha256sum < "$f"; fi
  done | sha256sum)
}

skill() {  # skill <dir> <name> [slash-only]: a SKILL.md with valid frontmatter
  mkdir -p "$1/$2"
  { printf -- '---\nname: %s\ndescription: Use for %s work in this fixture.\n' "$2" "$2"
    [ -n "${3:-}" ] && printf 'disable-model-invocation: true\n'
    printf -- '---\n\n# %s\n' "$2"; } > "$1/$2/SKILL.md"
}

# make_ws <dir>: a committed workshop with the marketplace at <dir>/mvp-harness.
make_ws() {
  local w="$1" k="$1/.agents/skills" m="$1/mvp-harness" p="$1/mvp-harness/plugins/mvp-plugin" n
  mkdir -p "$k" "$w/.claude/scripts" "$w/.codex" "$w/.repo-context"
  printf '__pycache__/\n*.pyc\n!keep.pyc\n' > "$w/.gitignore"
  ln -s ../.agents/skills "$w/.claude/skills"
  cp "$CATALOG_SRC" "$w/.claude/scripts/skill-catalog.py"
  printf '{\n  "hooks": {}\n}\n' > "$w/.claude/settings.json"
  printf 'model = "x"\n' > "$w/.codex/config.toml"
  printf '# Guide\n\nShared text.\n' > "$w/CLAUDE.md"
  { printf '# Agents\n\nShared text.\n'
    for n in 1 2 3; do printf '<!-- workshop-only -->\nworkshop note %s\n<!-- /workshop-only -->\n' "$n"; done
  } > "$w/AGENTS.md"
  printf 'upstream\thttps://example.invalid/up\n' > "$w/.repo-context/harness-settings.txt"
  for n in harness-scan in-progress mvp-mode/routes.md mvp-mode/playbooks/skill-curation.md \
           mvp-mode/playbooks/skill-curation/; do
    printf 'repo-owned\t%s\n' "$n" >> "$w/.repo-context/harness-settings.txt"
  done
  printf '# unit kinds\n' > "$w/.repo-context/unit-kinds.md"
  # The scrub list genericising reads (a synthetic one: the real list stays in the workshop).
  mkdir -p "$w/harness_lifecycle"
  printf 'rewrite\t/home/fixture-user\t$HOME\nleak\tfixture-private-name\tprivate name\n' \
    > "$w/harness_lifecycle/publish-scrub.txt"
  # Skills.
  skill "$k" demo; mkdir -p "$k/demo/scripts/__pycache__"
  printf 'print(1)\n' > "$k/demo/scripts/run.py"
  printf 'x' > "$k/demo/scripts/__pycache__/y.pyc"           # ignored: never ships
  printf 'x' > "$k/demo/keep.pyc"                            # negated: ships
  skill "$k" migrate-claude-to-codex
  printf 'Links live under `.codex/skills/` in the legacy layout.\n' >> "$k/migrate-claude-to-codex/SKILL.md"
  skill "$k" harness-scan slash; skill "$k" in-progress
  skill "$k" mvp-mode
  printf 'Full list: `references/catalog.md`.\n\n## Playbooks\n\n- `playbooks/plan.md`: planning.\n\n## Principles\n\nIf `routes.md` exists in this folder, read it too.\n' \
    >> "$k/mvp-mode/SKILL.md"
  mkdir -p "$k/mvp-mode/references" "$k/mvp-mode/playbooks/skill-curation"
  printf '# Catalog\n\n<!-- generated:skill-catalog -->\n' > "$k/mvp-mode/references/catalog.md"
  printf '# plan\n' > "$k/mvp-mode/playbooks/plan.md"
  printf '# curation\n' > "$k/mvp-mode/playbooks/skill-curation.md"
  printf '# placing\n' > "$k/mvp-mode/playbooks/skill-curation/placing.md"
  printf '# routes\n\n## Playbooks\n\n- `playbooks/skill-curation.md`: curating skills.\n' > "$k/mvp-mode/routes.md"
  python3 "$w/.claude/scripts/skill-catalog.py" --root "$w" --write >/dev/null || return 1
  git -C "$w" init -q
  git -C "$w" add .gitignore .agents .claude .codex .repo-context harness_lifecycle AGENTS.md CLAUDE.md
  git -C "$w" add -f "$k/demo/keep.pyc"
  git -C "$w" commit -qm workshop
  # The marketplace: its own checkout, holding the plugin scripts under test, the
  # three plugin-owned skills, and leftovers of a model-A publish.
  mkdir -p "$m/.claude-plugin" "$m/.agents/plugins" "$p/agents" "$p/skills/old-skill"
  cp "$MKT_SRC/.claude-plugin/marketplace.json" "$m/.claude-plugin/"
  cp "$MKT_SRC/.agents/plugins/marketplace.json" "$m/.agents/plugins/"
  cp -r "$PLUG_SRC/.claude-plugin" "$PLUG_SRC/.codex-plugin" "$p/"
  rsync -a --exclude '/test-*.sh' --exclude '/skill-catalog.py' "$SCRIPTS/" "$p/scripts/"
  cp "$PLUG_SRC/publish-manifest.txt" "$p/publish-manifest.txt"
  for n in adopt doctor update; do cp -r "$PLUG_SRC/skills/$n" "$p/skills/"; done
  printf 'Use the Agent tool.\n' > "$p/skills/old-skill/SKILL.md"; printf '# agent\n' > "$p/agents/one.md"   # model A leftovers, never audited
  # The fixture's payload has 3 skills (demo, migrate-claude-to-codex, mvp-mode).
  sed -i -E 's#^expect +template/agents/skills +[0-9]+#expect   template/agents/skills 3#' "$p/publish-manifest.txt"
  git -C "$m" init -q; git -C "$m" add -A; git -C "$m" commit -qm marketplace
}

# run <case-dir> [args...]: the plugin's own publisher, HARNESS_SRC unset; output in OUT, status in RC.
run() {
  local c="$1"; shift
  mkdir -p "$c/tmp"
  OUT="$c/out"
  TMPDIR="$c/tmp" env -u HARNESS_SRC bash "$c/ws/mvp-harness/plugins/mvp-plugin/scripts/publish-plugin.sh" "$@" > "$OUT" 2>&1
  RC=$?
}
commit_ws() { git -C "$1/ws" add -A .agents .repo-context; git -C "$1/ws" commit -qm "$2"; }

echo "#### test-publish-plugin: $SCRIPTS"

# --- Case 1: the documented commands on a clean workshop. -----------------------
C="$T/full"; make_ws "$C/ws"
P="$C/ws/mvp-harness/plugins/mvp-plugin"; K="$C/ws/.agents/skills"; PL="$P/template/agents/skills"
echo "-- documented commands, plugin found under the workshop"
check "fixture has no .claude/rules" absent "$C/ws/.claude/rules"
B="$(snap "$P")"; run "$C" --check
check "--check exits 0" rc_is 0
check "--check writes nothing to the plugin" test "$(snap "$P")" = "$B"
check "--check names the payload destination" has "$OUT" "template/agents/skills"
check "--check reports the old skill dir it would remove" has "$OUT" "would remove skills/old-skill"
check "--check reports the old agents/ it would remove" has "$OUT" "would remove agents"
run "$C"
check "publish exits 0" rc_is 0
check "payload: tracked file ships" present "$PL/demo/scripts/run.py"
check "payload: ignored __pycache__/y.pyc stays out" absent "$PL/demo/scripts/__pycache__"
check "payload: negated keep.pyc ships" present "$PL/demo/keep.pyc"
check "repo-owned: whole skill harness-scan stays out" absent "$PL/harness-scan"
check "repo-owned: in-progress stays out" absent "$PL/in-progress"
check "repo-owned: mvp-mode/routes.md stays out" absent "$PL/mvp-mode/routes.md"
check "repo-owned: playbook skill-curation.md stays out" absent "$PL/mvp-mode/playbooks/skill-curation.md"
check "repo-owned: folder skill-curation/ stays out" absent "$PL/mvp-mode/playbooks/skill-curation"
check "the source keeps its repo-owned units" present "$K/mvp-mode/playbooks/skill-curation/placing.md"
check "payload catalog regenerated over the payload (lists demo)" has "$PL/mvp-mode/references/catalog.md" '`demo`'
check "payload catalog drops the repo-owned skill" lacks "$PL/mvp-mode/references/catalog.md" 'harness-scan'
check "the source catalog still lists harness-scan" has "$K/mvp-mode/references/catalog.md" 'harness-scan'
check "every payload skill has its sidecar" present "$PL/demo/agents/openai.yaml"
check "plugin skills/ holds only adopt doctor update" test "$(ls "$P/skills" | tr '\n' ' ')" = "adopt doctor update "
check "the old agents/ left the plugin" absent "$P/agents"
check "template manifest lists the payload" has "$P/template/harness-manifest.txt" "agents/skills/demo/SKILL.md"
check "template manifest has no skill-curation or /harness- entry" \
  test "$(grep -cE 'skill-curation|/harness-' "$P/template/harness-manifest.txt")" = 0
check "template residue built (AGENTS.md without workshop blocks)" lacks "$P/template/AGENTS.md" "workshop note"
check "publish-info: payload-skills 3" has "$P/publish-info.txt" "payload-skills	3"
check "publish-info: skills 3" has "$P/publish-info.txt" "skills	3"
check "publish-info: upstream from the workshop settings" has "$P/publish-info.txt" "upstream	https://example.invalid/up"
check "skill-catalog.py copied into the plugin scripts" cmp -s "$P/scripts/skill-catalog.py" "$C/ws/.claude/scripts/skill-catalog.py"
check "migrate skill passes the audit under its template/ key" lacks "$OUT" "NOT NEUTRAL"
check "no temp file left in TMPDIR" empty_dir "$C/tmp"
B="$(snap "$P/template")$(snap "$P/skills")"; run "$C" --allow-dirty   # the first publish is uncommitted
check "a second publish exits 0" rc_is 0
check "a second publish leaves template/ and skills/ byte-identical" \
  test "$(snap "$P/template")$(snap "$P/skills")" = "$B"

# --- Case 2: pointers a shipped file plants into repo-owned units. -------------
for plant in '/harness-scan' '.agents/skills/harness-scan/SKILL.md'; do
  C="$T/plant-${plant//[^a-z]/}"; make_ws "$C/ws"
  printf 'Then run `%s`.\n' "$plant" >> "$C/ws/.agents/skills/demo/SKILL.md"; commit_ws "$C" plant
  run "$C"
  echo "-- a shipped file names $plant"
  check "publish fails" rc_fail
  check "the staged catalog check names it" has "$OUT" "harness-scan"
  check "the failure is the staged pointer check" has "$OUT" "skill-catalog --check failed on the staged payload"
done

# --- Case 3: the audit: migrate exempt by its new key, a planted line fails. ----
C="$T/codexline"; make_ws "$C/ws"
printf 'Copy links into `.codex/skills/` here.\n' >> "$C/ws/.agents/skills/demo/SKILL.md"; commit_ws "$C" plant
run "$C" --check
echo "-- a planted .codex/skills/ line outside the migrate skill"
check "--check fails the audit" rc_fail
check "--check names the planted file" has "$OUT" "NOT NEUTRAL template/agents/skills/demo/SKILL.md"
check "--check does not flag the migrate skill" lacks "$OUT" "migrate-claude-to-codex"
run "$C"
check "publish fails the audit too" has "$OUT" "provider-neutrality audit failed"

# --- Case 4: a missing repo-owned path stops the publish before any write. -----
C="$T/missing"; make_ws "$C/ws"; P="$C/ws/mvp-harness/plugins/mvp-plugin"
printf 'repo-owned\tharness-gone\n' >> "$C/ws/.repo-context/harness-settings.txt"; commit_ws "$C" missing
B="$(snap "$P")"; run "$C"
echo "-- a repo-owned path missing from the source"
check "publish fails naming the path" has "$OUT" "repo-owned path 'harness-gone' not found"
check "the plugin is unchanged" test "$(snap "$P")" = "$B"
run "$C" --check
check "--check fails too" has "$OUT" "repo-owned path 'harness-gone' not found"

# --- Case 4b: the scrub list lives in the workshop; without it nothing publishes.
C="$T/noscrub"; make_ws "$C/ws"; P="$C/ws/mvp-harness/plugins/mvp-plugin"
git -C "$C/ws" rm -q harness_lifecycle/publish-scrub.txt; git -C "$C/ws" commit -qm noscrub
B="$(snap "$P")"; run "$C"
echo "-- the workshop has no harness_lifecycle/publish-scrub.txt"
check "publish fails naming the scrub list" has "$OUT" "publish-scrub.txt not found"
check "the plugin is unchanged" test "$(snap "$P")" = "$B"
run "$C" --check
check "--check fails too" has "$OUT" "publish-scrub.txt not found"
C="$T/scrub"; make_ws "$C/ws"; P="$C/ws/mvp-harness/plugins/mvp-plugin"
printf 'Logs under /home/fixture-user/x.\n' >> "$C/ws/.agents/skills/demo/SKILL.md"; commit_ws "$C" rewrite
run "$C"
echo "-- the workshop list drives the sweep and the leak check"
check "publish exits 0" rc_is 0
check "a rewrite rule genericises the payload" has "$P/template/agents/skills/demo/SKILL.md" 'Logs under $HOME/x.'
printf 'Ask fixture-private-name.\n' >> "$C/ws/.agents/skills/demo/SKILL.md"; commit_ws "$C" leak
run "$C" --allow-dirty
check "a leak rule's string fails the publish" has "$OUT" "LEAK (private name)"

# --- Case 4c: a playbook's metadata lives in the registry, never in the file. ---
C="$T/meta"; make_ws "$C/ws"; P="$C/ws/mvp-harness/plugins/mvp-plugin"; K="$C/ws/.agents/skills"; PL="$P/template/agents/skills"
# The body also carries a rewrite-rule string: publish and --check both scrub
# the stage before comparing or laying it, so --check stays clean after a publish.
printf '# plan\n\nBody.\n\n---\n\nAfter a rule.\nLogs under /home/fixture-user/x.\n' > "$K/mvp-mode/playbooks/plan.md"
printf '# plan\n\nBody.\n\n---\n\nAfter a rule.\nLogs under $HOME/x.\n' > "$C/want-plan"
printf '# feature\n\nNo block.\n' > "$K/mvp-mode/playbooks/feature.md"
sed -i 's#^- `playbooks/plan.md`: planning.$#&\n- `playbooks/feature.md`: features.#' "$K/mvp-mode/SKILL.md"
mkdir -p "$K/mvp-mode/playbooks/plan"; printf -- '---\nkept: yes\n---\n\n# companion\n' > "$K/mvp-mode/playbooks/plan/notes.md"
python3 "$C/ws/.claude/scripts/skill-catalog.py" --root "$C/ws" --write >/dev/null; commit_ws "$C" meta
run "$C"
echo "-- playbooks with no metadata block ship; one with a block is refused"
check "publish exits 0" rc_is 0
check "a playbook ships with its body scrubbed and nothing else changed" cmp -s "$PL/mvp-mode/playbooks/plan.md" "$C/want-plan"
check "a clean playbook ships byte-identical" cmp -s "$PL/mvp-mode/playbooks/feature.md" "$K/mvp-mode/playbooks/feature.md"
check "a companion file under a playbook folder is left alone, its block too" cmp -s "$PL/mvp-mode/playbooks/plan/notes.md" "$K/mvp-mode/playbooks/plan/notes.md"
check "a SKILL.md keeps its frontmatter" test "$(head -n1 "$PL/mvp-mode/SKILL.md")$(sed -n 2p "$PL/mvp-mode/SKILL.md")" = "---name: mvp-mode"
run "$C" --check --allow-dirty   # the publish is uncommitted
check "--check after the publish exits 0" rc_is 0
check "--check after the publish reports no payload change" has "$OUT" "template/agents/skills: 0 file change(s)"
printf -- '---\ntrigger: Planning.\n---\n\n# feature\n\nNo block.\n' > "$K/mvp-mode/playbooks/feature.md"; commit_ws "$C" block
B="$(snap "$P")"; run "$C" --check --allow-dirty
check "--check refuses a playbook that opens with a block, naming it" has "$OUT" "metadata block, which belongs in the registry's traits/ours.yaml: mvp-mode/playbooks/feature.md"
check "--check exits non-zero" rc_fail
run "$C" --allow-dirty
check "the publish refuses it too" has "$OUT" "open with a \`---\` metadata block"
check "the publish exits non-zero" rc_fail
check "the plugin is unchanged" test "$(snap "$P")" = "$B"
# The registry's first-line rule (steps.opens_with_metadata): an opening `---`
# with trailing whitespace is a block, and a dotfile playbook is a playbook.
printf '# feature\n\nNo block.\n' > "$K/mvp-mode/playbooks/feature.md"
printf -- '--- \t\ntrigger: Planning.\n---\n\n# plan\n' > "$K/mvp-mode/playbooks/plan.md"; commit_ws "$C" spaces
B="$(snap "$P")"; run "$C" --check --allow-dirty
check "--check refuses an opening delimiter with trailing whitespace, naming it" has "$OUT" "traits/ours.yaml: mvp-mode/playbooks/plan.md"
check "--check exits non-zero on it" rc_fail
run "$C" --allow-dirty
check "the publish refuses the trailing-whitespace delimiter too" has "$OUT" "traits/ours.yaml: mvp-mode/playbooks/plan.md"
check "the plugin is unchanged by it" test "$(snap "$P")" = "$B"
cp "$C/want-plan" "$K/mvp-mode/playbooks/plan.md"
printf -- '---\ntrigger: Hidden.\n---\n\n# extra\n' > "$K/mvp-mode/playbooks/.extra.md"; commit_ws "$C" dotfile
B="$(snap "$P")"; run "$C" --check --allow-dirty
check "--check refuses a dotfile playbook with a block, naming it" has "$OUT" "traits/ours.yaml: mvp-mode/playbooks/.extra.md"
check "--check exits non-zero on the dotfile" rc_fail
run "$C" --allow-dirty
check "the publish refuses the dotfile too" has "$OUT" "traits/ours.yaml: mvp-mode/playbooks/.extra.md"
check "the plugin is unchanged by the dotfile" test "$(snap "$P")" = "$B"

# --- Case 4d: the generated catalog is swept too. ------------------------------
# The catalog generator reflows a description, which can spell a rewrite rule's
# string the source text did not (two spaces collapse to one).
C="$T/regen"; make_ws "$C/ws"; P="$C/ws/mvp-harness/plugins/mvp-plugin"
printf 'rewrite\tfixture wording\tgeneric wording\n' >> "$C/ws/harness_lifecycle/publish-scrub.txt"
# Slash-only, so the catalog lists its description.
sed -i 's/^description: .*/description: Use fixture  wording for demos.\ndisable-model-invocation: true/' "$C/ws/.agents/skills/demo/SKILL.md"
python3 "$C/ws/.claude/scripts/skill-catalog.py" --root "$C/ws" --write >/dev/null
git -C "$C/ws" add -A harness_lifecycle; commit_ws "$C" regen
B="$(snap "$P")"; run "$C"
echo "-- a rewrite rule matches text only the catalog generator writes"
check "publish fails naming the generated text" has "$OUT" "spell a rewrite rule's string the source does not"
check "publish exits non-zero" test "$RC" != 0
check "nothing is laid" test "$(snap "$P")" = "$B"

# --- Case 5 (R4): no canonical path resolves against the workshop. -------------
C="$T/r4"; make_ws "$C/ws"
printf 'Read `.repo-context/unit-kinds.md` first.\n' >> "$C/ws/.agents/skills/demo/SKILL.md"; commit_ws "$C" r4
run "$C"
echo "-- a shipped file names .repo-context/unit-kinds.md (present in the workshop)"
check "the workshop has the file" present "$C/ws/.repo-context/unit-kinds.md"
check "publish fails" rc_fail
check "the staged check names the path" has "$OUT" ".repo-context/unit-kinds.md"
C="$T/r4ok"; make_ws "$C/ws"
printf 'Read `.repo-context/repo-map.md` and `.agents/skills/mvp-mode/routes.md` (if present).\n' >> "$C/ws/.agents/skills/demo/SKILL.md"; commit_ws "$C" r4ok
run "$C"
check "an overlay stub path (install-harness.sh --list-stubs) resolves" rc_is 0

# --- Case 6: the repo-owned boundary assertion (lib/repo-owned.sh). ------------
echo "-- the staging boundary asserts every repo-owned path is absent"
# shellcheck source=lib/repo-owned.sh
. "$SCRIPTS/lib/repo-owned.sh"
C="$T/leak"; mkdir -p "$C/stage/mvp-mode/playbooks/skill-curation" "$C/stage/harness-scan" "$C/stage/demo"
printf 'repo-owned\tharness-scan\nrepo-owned\tmvp-mode/playbooks/skill-curation/\nrepo-owned\tmvp-mode/routes.md\n' > "$C/settings"
hp_read_repo_owned "$C/settings"
check "the settings yield three repo-owned paths" test "${#HP_REPO_OWNED[@]}" = 3
printf '# placing\n' > "$C/stage/mvp-mode/playbooks/skill-curation/placing.md"
printf '# scan\n' > "$C/stage/harness-scan/SKILL.md"
hp_repo_owned_leaks "$C/stage" > "$C/leaks"; RC=$?
check "a leaked nested companion and a leaked skill dir fail" test "$RC" -ne 0
check "it names the nested companion" has "$C/leaks" "mvp-mode/playbooks/skill-curation/"
check "it names the whole skill dir" has "$C/leaks" "harness-scan"
check "it does not name an absent path" lacks "$C/leaks" "routes.md"
rm -rf "${C:?}/stage/harness-scan" "${C:?}/stage/mvp-mode/playbooks/skill-curation"
hp_repo_owned_leaks "$C/stage" > "$C/leaks"; RC=$?
check "a clean stage passes" test "$RC" -eq 0
printf 'repo-owned\t../escape\n' > "$C/bad"
check "a path leaving .agents/skills is refused" bash -c '. "$1"; ! hp_read_repo_owned "$2" 2>/dev/null' _ "$SCRIPTS/lib/repo-owned.sh" "$C/bad"

# --- Case 7: discovery: .claude/rules is not needed; the Claude view is. --------
C="$T/view"; make_ws "$C/ws"; P="$C/ws/mvp-harness/plugins/mvp-plugin"
rm "$C/ws/.claude/skills"; mkdir "$C/ws/.claude/skills"
B="$(snap "$P")"; run "$C" --check
echo "-- the Claude view does not match skill-layout.txt"
check "the publisher refuses" rc_fail
check "it names the Claude view" has "$OUT" "Claude view"
check "it writes nothing" test "$(snap "$P")" = "$B"
C="$T/legacy"; make_ws "$C/ws"; P="$C/ws/mvp-harness/plugins/mvp-plugin"
rm "$C/ws/.claude/skills"; mv "$C/ws/.agents/skills" "$C/ws/.claude/skills"; mkdir -p "$C/ws/.claude/rules"
run "$C" --check
echo "-- a legacy harness (real .claude/skills and .claude/rules) is no source"
check "the publisher refuses" has "$OUT" "source harness not found"

# --- Case 8: gates: .codex is gated; --allow-dirty reaches the builder. --------
C="$T/dirty"; make_ws "$C/ws"; P="$C/ws/mvp-harness/plugins/mvp-plugin"
printf 'model = "y"\n' > "$C/ws/.codex/config.toml"
B="$(snap "$P")"; run "$C"
echo "-- a modified tracked .codex file"
check "publish refuses without --allow-dirty" has "$OUT" "uncommitted changes"
check "it names .codex/config.toml" has "$OUT" ".codex/config.toml"
check "it writes nothing" test "$(snap "$P")" = "$B"
run "$C" --allow-dirty
check "with --allow-dirty the publish (builder included) exits 0" rc_is 0

# --- Case 8b (sol-U10 F2): index flags and the settings file gate before any write.
for flag in assume-unchanged skip-worktree; do
  C="$T/flag-$flag"; make_ws "$C/ws"; P="$C/ws/mvp-harness/plugins/mvp-plugin"
  git -C "$C/ws" update-index "--$flag" .agents/skills/mvp-mode/SKILL.md
  printf 'hidden local edit\n' >> "$C/ws/.agents/skills/mvp-mode/SKILL.md"
  B="$(snap "$P")"; run "$C"
  echo "-- a $flag tracked payload file with a hidden edit"
  check "publish refuses ($flag)" rc_fail
  check "it names the index flag ($flag)" has "$OUT" "index flag"
  check "it writes nothing to the plugin ($flag)" test "$(snap "$P")" = "$B"
done
C="$T/settings-dirty"; make_ws "$C/ws"; P="$C/ws/mvp-harness/plugins/mvp-plugin"
printf 'upstream\thttps://example.invalid/uncommitted\n' > "$C/ws/.repo-context/harness-settings.txt"
B="$(snap "$P")"; run "$C"
echo "-- an uncommitted change to .repo-context/harness-settings.txt"
check "publish refuses without --allow-dirty" has "$OUT" "uncommitted changes"
check "it names harness-settings.txt" has "$OUT" ".repo-context/harness-settings.txt"
check "it writes nothing" test "$(snap "$P")" = "$B"

# --- Case 8c (sol-U10 F1): only tracked payload files ship. ---------------------
C="$T/untracked"; make_ws "$C/ws"; P="$C/ws/mvp-harness/plugins/mvp-plugin"; PL="$P/template/agents/skills"
mkdir -p "$C/ws/.agents/skills/mvp-mode/__pycache__"
printf 'local draft\n' > "$C/ws/.agents/skills/mvp-mode/u10-local-only.txt"
printf 'x' > "$C/ws/.agents/skills/mvp-mode/__pycache__/u10-ignored.pyc"
run "$C"
echo "-- an untracked and an ignored file inside a shipped skill"
check "publish exits 0" rc_is 0
check "the untracked file stays out of the payload" absent "$PL/mvp-mode/u10-local-only.txt"
check "the ignored file stays out of the payload" absent "$PL/mvp-mode/__pycache__"
check "the template manifest does not list the untracked file" lacks "$P/template/harness-manifest.txt" "u10-local-only"
# sol-U10-2 F1: a tracked skill directory replaced by a link to an untracked copy.
C="$T/linked-parent"; make_ws "$C/ws"; P="$C/ws/mvp-harness/plugins/mvp-plugin"
mv "$C/ws/.agents/skills/demo" "$C/ws/local-demo"
printf 'edited outside the skill tree\n' >> "$C/ws/local-demo/SKILL.md"
ln -s ../../local-demo "$C/ws/.agents/skills/demo"
B="$(snap "$P")"
echo "-- a payload skill directory linked to an untracked copy (--allow-dirty)"
for mode in --check ""; do
  run "$C" --allow-dirty $mode
  check "publish ${mode:-(real)} fails" rc_fail
  check "it names the linked directory ${mode:-(real)}" has "$OUT" "demo is a symlink"
  check "it writes nothing ${mode:-(real)}" test "$(snap "$P")" = "$B"
done
# sol-U10-3 note: the whole .agents linked to an untracked copy.
C="$T/linked-agents"; make_ws "$C/ws"; P="$C/ws/mvp-harness/plugins/mvp-plugin"
mv "$C/ws/.agents" "$C/ws/local-agents"
printf 'edited outside the skill tree\n' >> "$C/ws/local-agents/skills/demo/SKILL.md"
ln -s local-agents "$C/ws/.agents"
B="$(snap "$P")"
echo "-- a linked .agents above the payload (--allow-dirty)"
for mode in --check ""; do
  run "$C" --allow-dirty $mode
  check "publish ${mode:-(real)} fails" rc_fail
  check "it writes nothing ${mode:-(real)}" test "$(snap "$P")" = "$B"
done
# A tracked link companion and a tracked tab-named file: the builder refuses both,
# so the dry run does too, before any write.
for bad in link tab; do
  C="$T/bad-$bad"; make_ws "$C/ws"; P="$C/ws/mvp-harness/plugins/mvp-plugin"
  case $bad in
    link) ln -s run.py "$C/ws/.agents/skills/demo/scripts/alias.py"; want="not a regular file" ;;
    tab)  printf 'x\n' > "$C/ws/.agents/skills/demo/a"$'\t'"b.md"; want="newline or tab" ;;
  esac
  commit_ws "$C" "$bad"; B="$(snap "$P")"
  run "$C" --check
  echo "-- a tracked payload $bad"
  check "--check fails ($bad)" rc_fail
  check "it says why ($bad)" has "$OUT" "$want"
  check "it writes nothing ($bad)" test "$(snap "$P")" = "$B"
done
# A tracked companion deleted from the working tree is still omitted under --allow-dirty.
C="$T/deleted"; make_ws "$C/ws"; P="$C/ws/mvp-harness/plugins/mvp-plugin"
rm "$C/ws/.agents/skills/demo/scripts/run.py"
run "$C" --allow-dirty
echo "-- a tracked payload file deleted from the working tree (--allow-dirty)"
check "publish exits 0" rc_is 0
check "the deleted file stays out of the payload" absent "$P/template/agents/skills/demo/scripts/run.py"

# --- Case 8d (sol-U10 F3): every payload skill directory has its SKILL.md. ------
C="$T/noentry"; make_ws "$C/ws"; P="$C/ws/mvp-harness/plugins/mvp-plugin"
git -C "$C/ws" rm -q .agents/skills/demo/SKILL.md; git -C "$C/ws" commit -qm no-entry
check "the fixture keeps demo's sidecar" present "$C/ws/.agents/skills/demo/agents/openai.yaml"
B="$(snap "$P")"; run "$C"
echo "-- a payload skill directory without SKILL.md"
check "publish fails" rc_fail
check "it names the directory" has "$OUT" "demo"
check "it names the missing SKILL.md" has "$OUT" "SKILL.md"
check "it writes nothing" test "$(snap "$P")" = "$B"

# --- Case 8e (sol-U10 F4): planted pointers the install does not hold. ----------
for plant in '.agents/skills/../inventory' '.codex/README.md'; do
  C="$T/inv-${plant//[^a-zA-Z]/}"; make_ws "$C/ws"
  printf '# readme\n' > "$C/ws/.codex/README.md"; git -C "$C/ws" add .codex/README.md
  printf 'See `%s`.\n' "$plant" >> "$C/ws/.agents/skills/mvp-mode/SKILL.md"; commit_ws "$C" plant
  run "$C"
  echo "-- a shipped file names $plant"
  check "publish fails ($plant)" rc_fail
  check "the staged pointer check names it ($plant)" has "$OUT" "dead path $plant"
done
# sol-U10-2 F3: the migrate skill's foreign-repo examples are its own allowance.
C="$T/inv-scoped"; make_ws "$C/ws"
printf 'Read `.codex/agents` in this repository before starting.\n' >> "$C/ws/.agents/skills/demo/SKILL.md"; commit_ws "$C" scoped
run "$C"
echo "-- an ordinary skill names the migrate skill's foreign-repo path"
check "publish fails" rc_fail
check "the pointer check names it in demo" has "$OUT" "dead path .codex/agents at"
check "the migrate skill's own .codex/skills/ example still resolves" lacks "$OUT" "dead path .codex/skills/"
# sol-U10-2 F4: a `./`-prefixed pointer is the same path.
C="$T/inv-dot"; make_ws "$C/ws"
printf 'See `./.codex/README.md` and `./.codex/config.toml`.\n' >> "$C/ws/.agents/skills/mvp-mode/SKILL.md"; commit_ws "$C" dot
run "$C"
echo "-- a shipped file names ./.codex/README.md"
check "publish fails" rc_fail
check "the pointer check names it as .codex/README.md" has "$OUT" "dead path .codex/README.md"
check "the existing ./.codex/config.toml resolves" lacks "$OUT" "dead path .codex/config.toml"

# --- Case 9: Git: ignored newline names, a wholly ignored tree, no Git. --------
C="$T/newline"; make_ws "$C/ws"
printf 'x' > "$C/ws/.agents/skills/demo/bad"$'\n'"name.pyc"
run "$C"
echo "-- Git-ignored edge cases"
check "an ignored name with a newline does not stop the publish" rc_is 0
check "and stays out of the payload" absent "$C/ws/mvp-harness/plugins/mvp-plugin/template/agents/skills/demo/bad"$'\n'"name.pyc"
C="$T/ignall"; make_ws "$C/ws"; P="$C/ws/mvp-harness/plugins/mvp-plugin"
printf '.agents/skills/\n' >> "$C/ws/.gitignore"
git -C "$C/ws" rm -r -q --cached .agents/skills; git -C "$C/ws" commit -qam ignore-all
B="$(snap "$P")"; run "$C"
check "a wholly ignored .agents/skills stops the publish" has "$OUT" "no tracked file under .agents/skills"
check "and writes nothing" test "$(snap "$P")" = "$B"
C="$T/nogit"; make_ws "$C/ws"
mv "$C/ws/.git" "$C/ws.git-moved"
run "$C"
check "a non-Git workshop stops the publish" rc_fail

# --- Case 10 (P3): --check skips the generated catalog, not skill-router. -------
C="$T/p3"; make_ws "$C/ws"
printf -- '- `stale`: Use the Agent tool.\n' >> "$C/ws/.agents/skills/mvp-mode/references/catalog.md"; commit_ws "$C" p3
run "$C" --check
echo "-- an audit trigger in the source's generated catalog"
check "--check passes (the catalog is regenerated at publish)" rc_is 0

# --- Case 11: smoke-codex.sh parse step and failure controls (R1, Q2). ---------
SMOKE="$SCRIPTS/smoke-codex.sh"
C="$T/smoke"; mkdir -p "$C"
M="$T/full/ws/mvp-harness"   # published by case 1: adopt/doctor/update, all slash-only
pi() {  # pi <file> <entries>: a canned prompt-input with one skills block
  python3 - "$@" <<'PY'
import json, sys
out, entries = sys.argv[1], sys.argv[2].split()
rows = "".join("- %s: Skill %s. (file: %s)\n" % (e.split("=")[0], e.split("=")[0], e.split("=")[1]) for e in entries)
block = ("<skills_instructions>\n## Skills\n### Skill roots\n- `r0` = `/h/.codex/skills`\n"
         "### Available skills\n%s</skills_instructions>" % rows)
json.dump([{"type": "message", "role": "developer", "content": [{"type": "input_text", "text": block}]},
           {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "list skills"}]}],
          open(out, "w"))
PY
}
echo "-- smoke-codex.sh"
pi "$C/none.json" "imagegen=r0/imagegen/SKILL.md"
bash "$SMOKE" --parse-only "$C/none.json" "$M" > "$C/out" 2>&1; RC=$?; OUT="$C/out"
check "--parse-only: a successful prompt listing no plugin skill passes (all slash-only)" rc_is 0
pi "$C/adopt.json" "imagegen=r0/imagegen/SKILL.md adopt=/h/.codex/plugins/cache/mvp-harness/mvp-plugin/0.3.0/skills/adopt/SKILL.md"
bash "$SMOKE" --parse-only "$C/adopt.json" "$M" > "$C/out" 2>&1; RC=$?
check "--parse-only: listing .../skills/adopt/SKILL.md fails" rc_fail
check "--parse-only: it names the slash-only skill" has "$OUT" "adopt"
pi "$C/adopt-alias.json" "imagegen=r0/imagegen/SKILL.md adopt=r1/adopt/SKILL.md"
sed -i 's#- `r0` = `/h/.codex/skills`#&\\n- `r1` = `/h/.codex/plugins/cache/mvp-harness/mvp-plugin/0.3.0/skills`#' "$C/adopt-alias.json"
bash "$SMOKE" --parse-only "$C/adopt-alias.json" "$M" > "$C/out" 2>&1; RC=$?
check "--parse-only: an aliased r1/adopt/SKILL.md row (r1 = the plugin skills/) fails" rc_fail
check "--parse-only: it names the aliased slash-only skill" has "$OUT" "slash-only skill(s) implicitly listed: adopt"
mkdir -p "$C/mkt/plugins/mvp-plugin"; cp -r "$M/plugins/mvp-plugin/skills" "$C/mkt/plugins/mvp-plugin/"
rm "$C/mkt/plugins/mvp-plugin/skills/adopt/agents/openai.yaml"
bash "$SMOKE" --parse-only "$C/none.json" "$C/mkt" > "$C/out" 2>&1; RC=$?
check "--parse-only: zero matches with a missing adopt sidecar fails" rc_fail
check "--parse-only: it names the skill without a policy" has "$OUT" "adopt"
# sol-U10-2 F2: a plugin-namespaced row (`mvp-plugin:adopt`) is classified too.
pi "$C/adopt-ns.json" "imagegen=r0/imagegen/SKILL.md mvp-plugin:adopt=r1/adopt/SKILL.md"
sed -i 's#- `r0` = `/h/.codex/skills`#&\\n- `r1` = `/h/.codex/plugins/cache/mvp-harness/mvp-plugin/0.3.0/skills`#' "$C/adopt-ns.json"
bash "$SMOKE" --parse-only "$C/adopt-ns.json" "$M" > "$C/out" 2>&1; RC=$?
check "--parse-only: a namespaced mvp-plugin:adopt row (slash-only) fails" rc_fail
check "--parse-only: it names the namespaced slash-only skill" has "$OUT" "slash-only skill(s) implicitly listed: adopt"
mkdir -p "$C/mkt-true/plugins/mvp-plugin"; cp -r "$M/plugins/mvp-plugin/skills" "$C/mkt-true/plugins/mvp-plugin/"
sed -i -E 's/^(\s*allow_implicit_invocation:\s*)false\s*$/\1true/' "$C/mkt-true/plugins/mvp-plugin/skills/adopt/agents/openai.yaml"
bash "$SMOKE" --parse-only "$C/adopt-ns.json" "$C/mkt-true" > "$C/out" 2>&1; RC=$?
check "--parse-only: the namespaced adopt row passes when adopt is implicit" rc_is 0
printf 'not json\n' > "$C/junk.json"
bash "$SMOKE" --parse-only "$C/junk.json" "$M" > "$C/out" 2>&1; RC=$?
check "--parse-only: an unrecognizable prompt result fails" rc_fail
# The full smoke, with a stub codex on PATH and a stub prompt command that fails.
mkdir -p "$C/bin" "$C/home"
cat > "$C/bin/codex" <<'SH'
#!/usr/bin/env bash
case "$*" in
  "plugin marketplace add"*|"plugin add"*) exit 0 ;;
  "plugin list --json") printf '{"installed": [{"name": "mvp-plugin"}]}\n' ;;
  *) echo "stub codex: unexpected: $*" >&2; exit 9 ;;
esac
SH
printf '#!/bin/sh\nexit 7\n' > "$C/bin/prompt-fail"
chmod +x "$C/bin/codex" "$C/bin/prompt-fail"
HOME="$C/home" PATH="$C/bin:$PATH" SMOKE_PROMPT_CMD="$C/bin/prompt-fail" bash "$SMOKE" "$M" > "$C/out" 2>&1; RC=$?
check "smoke: a prompt command that exits nonzero fails the smoke" rc_fail
check "smoke: it fails on the exit status, before parsing" has "$OUT" "prompt-input exited 7"
check "smoke: the parse step never ran" lacks "$OUT" "implicit"
pi "$C/home/ok.json" "imagegen=r0/imagegen/SKILL.md"
printf '#!/bin/sh\ncat "%s"\n' "$C/home/ok.json" > "$C/bin/prompt-ok"; chmod +x "$C/bin/prompt-ok"
HOME="$C/home" PATH="$C/bin:$PATH" SMOKE_PROMPT_CMD="$C/bin/prompt-ok" bash "$SMOKE" "$M" > "$C/out" 2>&1; RC=$?
check "smoke: install, listing and a clean prompt pass" rc_is 0

echo "#### $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
