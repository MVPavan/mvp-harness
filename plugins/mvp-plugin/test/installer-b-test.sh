#!/usr/bin/env bash
# Adopt-path coverage for the model-B installer: the skills land in .agents/skills
# with the Claude view of scripts/skill-layout.txt, the stubs of --list-stubs, the
# wiring record, the legacy-layout moves, and the preflight refusals (workshop,
# skill name clash). The update path is update-merge-test.sh. Standalone; no
# Claude account; every fixture lives in one mktemp directory.
#
#   PLUGIN_DIR=mvp-harness/plugins/mvp-plugin bash <that>/test/installer-b-test.sh
set -u
SRC="${PLUGIN_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SRC="$(cd "$SRC" && pwd)"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
PC="$WORK/plugin"; cp -r "$SRC" "$PC"
LAYOUT="$(grep -v '^[[:space:]]*\(#\|$\)' "$PC/scripts/skill-layout.txt" 2>/dev/null | head -n1 | tr -d '[:space:]')"
pass=0; fail=0
ok(){ printf '  PASS  %s\n' "$1"; pass=$((pass+1)); }
no(){ printf '  FAIL  %s\n' "$1"; fail=$((fail+1)); }
chk(){ if eval "$2"; then ok "$1"; else no "$1"; fi; }
hdr(){ printf '\n== %s ==\n' "$1"; }
mkfix(){  # mkfix <dir>: a git repo with one commit and an origin
  mkdir -p "$1"; git -C "$1" init -q; git -C "$1" config user.email t@t; git -C "$1" config user.name t
  git -C "$1" remote add origin https://github.com/example/app.git
  printf '# demo\n' > "$1/README.md"; git -C "$1" add README.md; git -C "$1" commit -qm init
}
adopt(){ CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="$1" bash "$PC/scripts/install-harness.sh" >"$WORK/log" 2>&1; }
snap(){ (cd "$1" && find . -path ./.git -prune -o -print | LC_ALL=C sort; git status --porcelain --ignored); }
# view_ok <fix> <skill>: the skill is visible through the Claude view the layout names.
view_ok(){
  if [ "$LAYOUT" = per-skill ]; then [ "$(readlink "$1/.claude/skills/$2")" = "../../.agents/skills/$2" ]
  else [ "$(readlink "$1/.claude/skills")" = ../.agents/skills ]; fi && [ -f "$1/.claude/skills/$2/SKILL.md" ]
}
STUBS="$(bash "$PC/scripts/install-harness.sh" --list-stubs)"

hdr "fresh adopt"
F="$WORK/fresh"; mkfix "$F"; adopt "$F"; rc=$?
chk "exit 0" '[ "$rc" -eq 0 ]'
if command -v bd >/dev/null 2>&1; then chk "beads initialised" '[ -f "$F/.beads/metadata.json" ]'; else printf '  SKIP  bd not present\n'; fi
want="$(find "$PC/template/agents/skills" -mindepth 1 -maxdepth 1 -type d | wc -l)"
chk "every payload skill in .agents/skills ($want)" '[ "$(find "$F/.agents/skills" -mindepth 1 -maxdepth 1 -type d | wc -l)" -eq "$want" ]'
chk "Claude view resolves ($LAYOUT)" 'view_ok "$F" grilling && view_ok "$F" mvp-mode'
chk "no agent folders, no legacy overlay or Codex links" '[ ! -e "$F/.claude/agents" ] && [ ! -e "$F/.codex/agents" ] && [ ! -e "$F/.claude/project" ] && [ ! -e "$F/.codex/project" ] && [ ! -L "$F/.codex/project" ] && [ ! -e "$F/.codex/rules/core" ] && [ ! -e "$F/.codex/rules/python" ] && [ ! -e "$F/.claude/rules" ]'
missing=""; for s in $STUBS; do [ -e "$F/$s" ] || missing="$missing $s"; done
chk "every --list-stubs path written${missing:+ (missing:$missing)}" '[ -z "$missing" ]'
chk ".repo-context holds exactly the listed stubs" '[ "$(cd "$F" && ls -A .repo-context | sed "s|^|.repo-context/|" | LC_ALL=C sort)" = "$(printf "%s\n" $STUBS | grep "^\.repo-context/" | LC_ALL=C sort)" ]'
up="$(awk -F'\t' '$1=="upstream"{print $2}' "$PC/publish-info.txt")"
chk "harness-settings.txt carries upstream from publish-info.txt" '[ -n "$up" ] && grep -qxF "upstream	$up" "$F/.repo-context/harness-settings.txt"'
chk "coding-style.md from overrides/python" 'cmp -s "$F/.repo-context/coding-style.md" "$PC/scripts/overrides/python/coding-style.md"'
chk "GLOSSARY.md stub" 'grep -q "^# Glossary" "$F/.repo-context/GLOSSARY.md"'
chk "routes.md stub has no Replaces line" '[ -f "$F/.agents/skills/mvp-mode/routes.md" ] && ! grep -q "^- Replaces" "$F/.agents/skills/mvp-mode/routes.md"'
if [ "$LAYOUT" = per-skill ]; then
  chk "wiring records the view links" 'grep -qxF "link	.claude/skills/grilling	../../.agents/skills/grilling" "$F/.harness-wiring.txt"'
else
  chk "wiring records the view link" 'grep -qxF "link	.claude/skills	../.agents/skills" "$F/.harness-wiring.txt"'
fi
chk "wiring records the marketplace file" 'grep -qxF "created	.agents/plugins/marketplace.json	$(sha256sum < "$F/.agents/plugins/marketplace.json" | cut -d" " -f1)" "$F/.harness-wiring.txt"'
chk "wiring records the gitignore block" 'grep -q "^gitignore-block	-	[0-9a-f]\{64\}$" "$F/.harness-wiring.txt"'
CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="$F" bash "$PC/scripts/install-harness.sh" --fork-skills >/dev/null 2>&1; rc=$?
chk "--fork-skills is gone (unknown option, exit 2)" '[ "$rc" -eq 2 ]'

hdr "customised .repo-context/repo-map.md survives update"
echo "MY-REPO-MAP" >> "$F/.repo-context/repo-map.md"; wiring_before="$(cat "$F/.harness-wiring.txt")"; adopt "$F"
chk "repo-map edit kept" 'grep -q MY-REPO-MAP "$F/.repo-context/repo-map.md"'
chk "update creates no .claude/project, .codex/project, .codex/rules links" '[ ! -e "$F/.claude/project" ] && [ ! -L "$F/.codex/project" ] && [ ! -L "$F/.codex/rules/core" ] && [ ! -L "$F/.codex/rules/python" ]'
chk "wiring record stable on re-run" '[ "$(cat "$F/.harness-wiring.txt")" = "$wiring_before" ]'

hdr "legacy layout: D2 moves only where absent, old links removed only on exact target"
L="$WORK/legacy"; mkfix "$L"
mkdir -p "$L/.claude/project" "$L/.repo-context" "$L/.codex/rules" "$L/.claude/rules/core"
echo "OLD-BRIEF" > "$L/.claude/project/brief.md"; echo "OLD-MAP" > "$L/.claude/project/repo-map.md"
echo "NEW-MAP" > "$L/.repo-context/repo-map.md"
ln -s ../.claude/project "$L/.codex/project"; ln -s ../../.claude/rules/core "$L/.codex/rules/core"
ln -s ../../elsewhere/python "$L/.codex/rules/python"
echo "A" > "$L/.claude/rules/core/a.md"; echo "B" > "$L/.claude/rules/core/b.md"
{ printf '# old stamp\n'; printf 'claude/rules/core/a.md\t%s\n' "$(sha256sum < "$L/.claude/rules/core/a.md" | cut -d' ' -f1)"
  printf 'claude/rules/core/b.md\t%s\n' "$(sha256sum < "$L/.claude/rules/core/b.md" | cut -d' ' -f1)"; } > "$L/.harness-manifest.txt"
echo "EDITED" >> "$L/.claude/rules/core/b.md"
adopt "$L"; rc=$?
chk "exit 0" '[ "$rc" -eq 0 ]'
chk "brief.md moved (absent in .repo-context)" 'grep -qx OLD-BRIEF "$L/.repo-context/brief.md" && [ ! -e "$L/.claude/project/brief.md" ]'
chk "repo-map.md not moved (present in .repo-context)" 'grep -qx NEW-MAP "$L/.repo-context/repo-map.md" && grep -qx OLD-MAP "$L/.claude/project/repo-map.md"'
chk "old links with the installer's exact target removed" '[ ! -L "$L/.codex/project" ] && [ ! -L "$L/.codex/rules/core" ]'
chk "a link with another target kept" '[ "$(readlink "$L/.codex/rules/python")" = ../../elsewhere/python ]'
chk "untouched old rule retired, edited one kept in the Claude tree" '[ ! -e "$L/.claude/rules/core/a.md" ] && grep -q EDITED "$L/.claude/rules/core/b.md"'

hdr "workshop-shaped fixture is refused and nothing is written"
W="$WORK/workshop"; mkfix "$W"
mkdir -p "$W/mvp-harness/plugins/mvp-plugin"; : > "$W/mvp-harness/plugins/mvp-plugin/publish-manifest.txt"
printf '[submodule "mvp-harness"]\n\tpath = mvp-harness\n\turl = https://example.invalid/mvp-harness.git\n' > "$W/.gitmodules"
before="$(snap "$W")"; adopt "$W"; rc=$?
chk "exit non-zero" '[ "$rc" -ne 0 ] && grep -q workshop "$WORK/log"'
chk "tree unchanged (no .beads, no stub, no link)" '[ "$(snap "$W")" = "$before" ] && [ ! -e "$W/.beads" ]'

hdr "a non-colliding legacy .claude/skills/own-x moves to .agents/skills"
O="$WORK/own"; mkfix "$O"; mkdir -p "$O/.claude/skills/own-x"; printf -- '---\nname: own-x\n---\n' > "$O/.claude/skills/own-x/SKILL.md"
adopt "$O"; rc=$?
chk "exit 0" '[ "$rc" -eq 0 ]'
chk "own-x now in .agents/skills" '[ -f "$O/.agents/skills/own-x/SKILL.md" ] && [ ! -L "$O/.agents/skills/own-x" ]'
chk "own-x listed repo-owned" 'grep -qxF "repo-owned	own-x/" "$O/.repo-context/harness-settings.txt"'
chk "own-x visible in the Claude view" 'view_ok "$O" own-x'
adopt "$O"
chk "re-run lists own-x once" '[ "$(grep -c "^repo-owned	own-x/$" "$O/.repo-context/harness-settings.txt")" -eq 1 ]'

hdr "dual copy (.claude/skills/grilling and .agents/skills/grilling) is refused before any write"
D="$WORK/dual"; mkfix "$D"
for t in .claude .agents; do mkdir -p "$D/$t/skills/grilling"; printf -- '---\nname: grilling\n---\n' > "$D/$t/skills/grilling/SKILL.md"; done
before="$(snap "$D")"; adopt "$D"; rc=$?
chk "exit non-zero, clash named" '[ "$rc" -ne 0 ] && grep -q "grilling is in both" "$WORK/log"'
chk "no move, no stub, no .beads, tree unchanged" '[ -f "$D/.claude/skills/grilling/SKILL.md" ] && [ ! -e "$D/.repo-context" ] && [ ! -e "$D/.beads" ] && [ "$(snap "$D")" = "$before" ]'
C="$WORK/clash"; mkfix "$C"; mkdir -p "$C/.claude/skills/grilling"; printf 'x\n' > "$C/.claude/skills/grilling/SKILL.md"
before="$(snap "$C")"; adopt "$C"; rc=$?
chk "a legacy skill named like a payload skill is refused, tree unchanged" '[ "$rc" -ne 0 ] && [ "$(snap "$C")" = "$before" ]'

printf '\n==== installer-b: %s passed, %s failed ====\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
