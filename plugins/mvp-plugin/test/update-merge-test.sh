#!/usr/bin/env bash
# Update-path coverage for /mvp-plugin:update (the three-way merge). Copies the
# plugin to a scratch dir so the template can be mutated between adopt and update,
# then exercises every merge branch, beads/SSH handling, the router bump beside a
# repo's routes.md, tombstones, orphan retirement, path containment, and that
# update commits nothing. Standalone; no Claude account.
#
#   PLUGIN_DIR=mvp-harness/plugins/mvp-plugin bash <that>/test/update-merge-test.sh
set -u
SRC="${PLUGIN_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SRC="$(cd "$SRC" && pwd)"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
PC="$WORK/plugin"; FIX="$WORK/fixture"
cp -r "$SRC" "$PC"
mkdir -p "$FIX"; git -C "$FIX" init -q; git -C "$FIX" remote add origin git@github.com:acme/app.git
git -C "$FIX" config user.email t@t; git -C "$FIX" config user.name t
printf '# demo\n' > "$FIX/README.md"
git -C "$FIX" add README.md && git -C "$FIX" commit -q -m init
pass=0; fail=0
ok(){ printf '  PASS  %s\n' "$1"; pass=$((pass+1)); }
no(){ printf '  FAIL  %s\n' "$1"; fail=$((fail+1)); }
regen(){ local T="$PC/template"; { printf '# m\n'; find "$T" -type f ! -name harness-manifest.txt | sort \
  | while IFS= read -r f; do printf '%s\t%s\n' "${f#"$T"/}" "$(sha256sum "$f"|cut -d' ' -f1)"; done; } > "$T/harness-manifest.txt"; }
adopt(){ CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="$FIX" bash "$PC/scripts/install-harness.sh" >"$WORK/log" 2>&1; }
TS="$PC/template/agents/skills"; AS="$FIX/.agents/skills"

printf '\n== adopt ==\n'; adopt
[ -f "$FIX/.harness-manifest.txt" ] && ok "manifest stamped" || no "manifest missing"
if command -v bd >/dev/null 2>&1; then
  grep -q 'git+git@github.com:acme/app.git' "$FIX/.beads/config.yaml" && ok "H3: SSH remote preserved" || no "H3: SSH remote corrupted"
else
  printf '  SKIP  bd not present (H3)\n'
fi
commits="$(git -C "$FIX" rev-list --count HEAD)"

R="$AS/grilling/SKILL.md"; TR="$TS/grilling/SKILL.md"
printf '\n== three-way: untouched local + upstream change -> UPDATE ==\n'
echo "UPSTREAM-1" >> "$TR"; regen; adopt
grep -q 'UPSTREAM-1' "$R" && ok "untouched shipped file updated" || no "untouched shipped file NOT updated"

printf '\n== three-way: local edit + no upstream change -> KEEP ==\n'
echo "LOCAL-1" >> "$R"; adopt
grep -q 'LOCAL-1' "$R" && ok "local edit kept" || no "local edit clobbered"

printf '\n== three-way: local edit + upstream change -> CONFLICT (.template-new + report line) ==\n'
echo "UPSTREAM-2" >> "$TR"; regen; adopt
grep -q 'LOCAL-1' "$R" && [ -f "$R.template-new" ] && grep -q 'UPSTREAM-2' "$R.template-new" \
  && ok "conflict: local kept + .template-new has upstream" || no "conflict handling wrong"
grep -q 'agents/skills/grilling/SKILL.md (local edit kept; new version at' "$WORK/log" && grep -q '1 conflicts' "$WORK/log" \
  && ok "conflict reported" || no "conflict not reported"
rm -f "$R.template-new"

printf '\n== S1: CLAUDE.md (was always-preserved) now three-way merges ==\n'
echo "UPSTREAM-CLAUDE" >> "$PC/template/CLAUDE.md"; regen; adopt
grep -q 'UPSTREAM-CLAUDE' "$FIX/CLAUDE.md" && ok "untouched CLAUDE.md received upstream update" || no "CLAUDE.md still not updated (S1)"
echo "LOCAL-CLAUDE" >> "$FIX/CLAUDE.md"; echo "UPSTREAM-CLAUDE2" >> "$PC/template/CLAUDE.md"; regen; adopt
grep -q 'LOCAL-CLAUDE' "$FIX/CLAUDE.md" && [ -f "$FIX/CLAUDE.md.template-new" ] \
  && ok "edited CLAUDE.md kept + .template-new offered" || no "edited CLAUDE.md mishandled"
rm -f "$FIX/CLAUDE.md.template-new"

printf '\n== overlay stays user-owned (never touched) ==\n'
echo "MY-BRIEF" >> "$FIX/.repo-context/brief.md"; adopt
grep -q 'MY-BRIEF' "$FIX/.repo-context/brief.md" && ok "overlay preserved" || no "overlay clobbered"

printf '\n== router bump beside a routes.md line ==\n'
RT="$AS/mvp-mode/routes.md"
printf -- '- Replaces `grilling` with `my-grill` (baseline %s)\n' "$(printf x | sha256sum | cut -d' ' -f1)" >> "$RT"
rt_before="$(sha256sum < "$RT")"
echo "ROUTER-BUMP" >> "$TS/mvp-mode/SKILL.md"; regen; adopt
grep -q 'ROUTER-BUMP' "$AS/mvp-mode/SKILL.md" && ok "router updated" || no "router not updated"
[ "$(sha256sum < "$RT")" = "$rt_before" ] && ok "routes.md unchanged" || no "routes.md changed"
[ -z "$(find "$FIX" -name '*.template-new' -not -path '*/.git/*')" ] && ok "zero .template-new" || no ".template-new left by the router bump"

printf '\n== tombstone: a withdrawn skill stays absent after update ==\n'
rm -rf "$AS/teach"; printf '# withdrawn units\nteach\n' > "$FIX/.harness-retired.txt"
echo "UPSTREAM-TEACH" >> "$TS/teach/SKILL.md"; regen; adopt
[ ! -e "$AS/teach" ] && ok "tombstoned skill not laid again" || no "tombstoned skill resurrected"
[ ! -e "$FIX/.claude/skills/teach" ] && ok "tombstoned skill absent from the Claude view" || no "tombstoned skill in the Claude view"
grep -qx teach "$FIX/.harness-retired.txt" && ok ".harness-retired.txt untouched" || no ".harness-retired.txt changed"

printf '\n== orphan retire (unmodified removed) + safety (modified kept) ==\n'
rm -rf "$TS/unslop"; regen; adopt
[ ! -e "$AS/unslop" ] && ok "unmodified removed skill retired (folder gone)" || no "orphan not retired"
G="$AS/wake/SKILL.md"; echo "LOCAL-G" >> "$G"
rm -rf "$TS/wake"; regen; adopt
[ -f "$G" ] && grep -q 'LOCAL-G' "$G" && ok "modified removed file kept" || no "modified orphan destroyed"
grep -q 'agents/skills/wake/SKILL.md (removed from harness but locally modified' "$WORK/log" && ok "kept orphan reported" || no "kept orphan not reported"

printf '\n== N4: path-traversal manifest entry refused ==\n'
echo SECRET > "$WORK/VICTIM.txt"
printf '../VICTIM.txt\t%s\n' "$(sha256sum "$WORK/VICTIM.txt"|cut -d' ' -f1)" >> "$FIX/.harness-manifest.txt"
adopt
[ -f "$WORK/VICTIM.txt" ] && ok "traversal blocked (VICTIM survives)" || no "traversal deleted VICTIM"

printf '\n== idempotency ==\n'; adopt
grep -q '0 new, 0 core updated' "$WORK/log" && ok "idempotent re-run" || no "not idempotent"

printf '\n== update commits nothing ==\n'
[ "$(git -C "$FIX" rev-list --count HEAD)" -eq "$commits" ] && ok "git rev-list --count HEAD unchanged by update" || no "update made a commit"

printf '\n==== update-merge: %s passed, %s failed ====\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
