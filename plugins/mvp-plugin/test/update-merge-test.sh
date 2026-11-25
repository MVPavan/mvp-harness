#!/usr/bin/env bash
# Update-path coverage for /mvp-plugin:update (the three-way merge). Copies the
# plugin to a scratch dir so the template can be mutated between adopt and update,
# then exercises every merge branch, beads/SSH handling, the router bump beside a
# repo's routes.md, tombstones, orphan retirement, path containment, the refusal
# of a stamped skill relocated behind a link, and that update commits nothing (also
# on a repo adopted without beads). Standalone; no Claude account.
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
adopt(){ CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="${TGT:-$FIX}" bash "$PC/scripts/install-harness.sh" "$@" >"$WORK/log" 2>&1; }
update(){ adopt --update; }   # what the update skill runs
TS="$PC/template/agents/skills"; AS="$FIX/.agents/skills"

printf '\n== adopt ==\n'; adopt
[ -f "$FIX/.harness-manifest.txt" ] && ok "manifest stamped" || no "manifest missing"
if command -v bd >/dev/null 2>&1; then
  grep -q 'git+git@github.com:acme/app.git' "$FIX/.beads/config.yaml" && ok "H3: SSH remote preserved" || no "H3: SSH remote corrupted"
else
  printf '  SKIP  bd not present (H3)\n'
fi
commits="$(git -C "$FIX" rev-list --count HEAD)"
snapf(){ (cd "$1" && find . -path ./.git -prune -o -printf '%p %y %l\n' | LC_ALL=C sort
  find . -path ./.git -prune -o -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum); }

printf '\n== a stamped skill relocated behind a link: update refuses, writes and deletes nothing ==\n'
mkdir -p "$FIX/local-skills"; mv "$AS/grilling" "$FIX/local-skills/grilling"; ln -s ../../local-skills/grilling "$AS/grilling"
echo "UPSTREAM-0" >> "$TS/grilling/SKILL.md"; regen
before="$(snapf "$FIX")"; update; rc=$?
[ "$rc" -ne 0 ] && grep -q '.agents/skills/grilling is a link' "$WORK/log" && [ "$(snapf "$FIX")" = "$before" ] \
  && ok "upstream edit not written through the link (refused, tree unchanged)" || no "update wrote through the relocated skill link"
mv "$TS/grilling" "$WORK/grilling.tpl"; regen
before="$(snapf "$FIX")"; update; rc=$?
[ "$rc" -ne 0 ] && [ -f "$FIX/local-skills/grilling/SKILL.md" ] && [ "$(snapf "$FIX")" = "$before" ] \
  && ok "dropped skill not retired through the link (refused, tree unchanged)" || no "update retired files through the relocated skill link"
mv "$WORK/grilling.tpl" "$TS/grilling"; regen
rm "$AS/grilling"; mv "$FIX/local-skills/grilling" "$AS/grilling"; rmdir "$FIX/local-skills"

R="$AS/grilling/SKILL.md"; TR="$TS/grilling/SKILL.md"
printf '\n== three-way: untouched local + upstream change -> UPDATE ==\n'
echo "UPSTREAM-1" >> "$TR"; regen; update
grep -q 'UPSTREAM-1' "$R" && ok "untouched shipped file updated" || no "untouched shipped file NOT updated"

printf '\n== three-way: local edit + no upstream change -> KEEP ==\n'
echo "LOCAL-1" >> "$R"; update
grep -q 'LOCAL-1' "$R" && ok "local edit kept" || no "local edit clobbered"

printf '\n== three-way: local edit + upstream change -> CONFLICT (.template-new + report line) ==\n'
echo "UPSTREAM-2" >> "$TR"; regen; update
grep -q 'LOCAL-1' "$R" && [ -f "$R.template-new" ] && grep -q 'UPSTREAM-2' "$R.template-new" \
  && ok "conflict: local kept + .template-new has upstream" || no "conflict handling wrong"
grep -q 'agents/skills/grilling/SKILL.md (local edit kept; new version at' "$WORK/log" && grep -q '1 conflicts' "$WORK/log" \
  && ok "conflict reported" || no "conflict not reported"
rm -f "$R.template-new"

printf '\n== S1: CLAUDE.md (was always-preserved) now three-way merges ==\n'
echo "UPSTREAM-CLAUDE" >> "$PC/template/CLAUDE.md"; regen; update
grep -q 'UPSTREAM-CLAUDE' "$FIX/CLAUDE.md" && ok "untouched CLAUDE.md received upstream update" || no "CLAUDE.md still not updated (S1)"
echo "LOCAL-CLAUDE" >> "$FIX/CLAUDE.md"; echo "UPSTREAM-CLAUDE2" >> "$PC/template/CLAUDE.md"; regen; update
grep -q 'LOCAL-CLAUDE' "$FIX/CLAUDE.md" && [ -f "$FIX/CLAUDE.md.template-new" ] \
  && ok "edited CLAUDE.md kept + .template-new offered" || no "edited CLAUDE.md mishandled"
rm -f "$FIX/CLAUDE.md.template-new"

printf '\n== overlay stays user-owned (never touched) ==\n'
echo "MY-BRIEF" >> "$FIX/.repo-context/brief.md"; update
grep -q 'MY-BRIEF' "$FIX/.repo-context/brief.md" && ok "overlay preserved" || no "overlay clobbered"

printf '\n== router bump beside a routes.md line ==\n'
RT="$AS/mvp-mode/routes.md"
printf -- '- Replaces `grilling` with `my-grill` (baseline %s)\n' "$(printf x | sha256sum | cut -d' ' -f1)" >> "$RT"
rt_before="$(sha256sum < "$RT")"
echo "ROUTER-BUMP" >> "$TS/mvp-mode/SKILL.md"; regen; update
grep -q 'ROUTER-BUMP' "$AS/mvp-mode/SKILL.md" && ok "router updated" || no "router not updated"
[ "$(sha256sum < "$RT")" = "$rt_before" ] && ok "routes.md unchanged" || no "routes.md changed"
[ -z "$(find "$FIX" -name '*.template-new' -not -path '*/.git/*')" ] && ok "zero .template-new" || no ".template-new left by the router bump"

printf '\n== tombstone: a withdrawn skill stays absent after update ==\n'
rm -rf "$AS/teach"; printf '# withdrawn units\nteach\n' > "$FIX/.harness-retired.txt"
echo "UPSTREAM-TEACH" >> "$TS/teach/SKILL.md"; regen; update
[ ! -e "$AS/teach" ] && ok "tombstoned skill not laid again" || no "tombstoned skill resurrected"
[ ! -e "$FIX/.claude/skills/teach" ] && ok "tombstoned skill absent from the Claude view" || no "tombstoned skill in the Claude view"
grep -qx teach "$FIX/.harness-retired.txt" && ok ".harness-retired.txt untouched" || no ".harness-retired.txt changed"
printf 'prototype\n' >> "$FIX/.harness-retired.txt"; rm -rf "$TS/prototype"; regen; update
[ -f "$AS/prototype/SKILL.md" ] && ok "a tombstoned skill kept on disk survives its removal from the payload" || no "tombstoned skill retired"

printf '\n== orphan retire (unmodified removed) + safety (modified kept) ==\n'
rm -rf "$TS/unslop"; regen; update
[ ! -e "$AS/unslop" ] && ok "unmodified removed skill retired (folder gone)" || no "orphan not retired"
G="$AS/wake/SKILL.md"; echo "LOCAL-G" >> "$G"
rm -rf "$TS/wake"; regen; update
[ -f "$G" ] && grep -q 'LOCAL-G' "$G" && ok "modified removed file kept" || no "modified orphan destroyed"
grep -q 'agents/skills/wake/SKILL.md (removed from harness but locally modified' "$WORK/log" && ok "kept orphan reported" || no "kept orphan not reported"

printf '\n== N4: path-traversal manifest entry refused ==\n'
echo SECRET > "$WORK/VICTIM.txt"
printf '../VICTIM.txt\t%s\n' "$(sha256sum "$WORK/VICTIM.txt"|cut -d' ' -f1)" >> "$FIX/.harness-manifest.txt"
update
[ -f "$WORK/VICTIM.txt" ] && ok "traversal blocked (VICTIM survives)" || no "traversal deleted VICTIM"

printf '\n== idempotency ==\n'; update
grep -q '0 new, 0 core updated' "$WORK/log" && ok "idempotent re-run" || no "not idempotent"

printf '\n== update commits nothing ==\n'
[ "$(git -C "$FIX" rev-list --count HEAD)" -eq "$commits" ] && ok "git rev-list --count HEAD unchanged by update" || no "update made a commit"

# cmd_count <file> <command>: how many hook entries run exactly <command>.
cmd_count(){ python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(sum(h.get("command")==sys.argv[2] for gs in d.get("hooks",{}).values() for g in gs for h in g.get("hooks",[])))' "$1" "$2"; }
tcmd(){ python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(next(h["command"] for gs in d["hooks"].values() for g in gs for h in g["hooks"] if sys.argv[2] in h["command"]))' "$1" "$2"; }
# drop_hooks <file> <substring>...: remove every hook entry whose command holds a substring.
drop_hooks(){ python3 - "$@" <<'PY'
import json, sys
p, subs = sys.argv[1], sys.argv[2:]
d = json.load(open(p))
for ev, gs in d["hooks"].items():
    for g in gs:
        g["hooks"] = [h for h in g["hooks"] if not any(s in h.get("command", "") for s in subs)]
    d["hooks"][ev] = [g for g in gs if g["hooks"]]
json.dump(d, open(p, "w"), indent=2)
PY
}
# add_hook <file> <event> <command>: append a one-hook group.
add_hook(){ python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d.setdefault("hooks",{}).setdefault(sys.argv[2],[]).append({"matcher":"","hooks":[{"type":"command","command":sys.argv[3]}]}); json.dump(d,open(p,"w"),indent=2)' "$@"; }
srows(){ grep "^settings-[a-z]*	$1 " "$FIX/.harness-wiring.txt" | cut -f2 | LC_ALL=C sort; }
CT="$PC/template/claude/settings.json"; XT="$PC/template/codex/hooks.json"
SJ="$FIX/.claude/settings.json"; XJ="$FIX/.codex/hooks.json"
C_GUARD="$(tcmd "$CT" autopilot-branch-guard)"; C_MIRROR="$(tcmd "$CT" bead-mirror-session)"; X_GUARD="$(tcmd "$XT" autopilot-branch-guard)"

printf '\n== settings merge: a settings.json from before the guard and mirror gets both, once ==\n'
cp "$CT" "$SJ"; drop_hooks "$SJ" autopilot-branch-guard bead-mirror-session; add_hook "$SJ" PreToolUse ./my-own-check.sh
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["enabledPlugins"]={"mvp-plugin@mvp-harness":True}; json.dump(d,open(p,"w"),indent=2)' "$SJ"
grep -v "^settings-" "$FIX/.harness-wiring.txt" > "$WORK/w" || true; cat "$WORK/w" > "$FIX/.harness-wiring.txt"   # adopted before the record
update; rc=$?
[ "$rc" -eq 0 ] && [ "$(cmd_count "$SJ" "$C_GUARD")" = 1 ] && [ "$(cmd_count "$SJ" "$C_MIRROR")" = 1 ] \
  && ok "guard and mirror entries added once" || no "guard/mirror entries missing or duplicated (rc=$rc)"
[ "$(cmd_count "$SJ" ./my-own-check.sh)" = 1 ] && grep -q '"mvp-plugin@mvp-harness": true' "$SJ" \
  && ok "own hook and enabledPlugins intact" || no "own hook or enabledPlugins lost"
[ "$(srows .claude/settings.json)" = "$(printf '%s\n' ".claude/settings.json PreToolUse $C_GUARD" ".claude/settings.json SessionStart $C_MIRROR" | LC_ALL=C sort)" ] \
  && ok "wiring record lists exactly the two added entries" || no "wiring rows: $(srows .claude/settings.json)"
sb="$(sha256sum "$SJ")"; wb="$(cat "$FIX/.harness-wiring.txt")"; update
[ "$(sha256sum "$SJ")" = "$sb" ] && [ "$(cat "$FIX/.harness-wiring.txt")" = "$wb" ] \
  && ok "re-run adds nothing" || no "re-run changed settings.json or the wiring record"

printf '\n== settings merge: a recorded harness hook or key the repo removed stays removed ==\n'
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d.pop("extraKnownMarketplaces",None); json.dump(d,open(p,"w"),indent=2)' "$SJ"
update; KROW=".claude/settings.json extraKnownMarketplaces.mvp-harness"
srows .claude/settings.json | grep -qxF "$KROW" || no "setup: marketplace key not added and recorded"
drop_hooks "$SJ" autopilot-branch-guard
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d.pop("extraKnownMarketplaces",None); json.dump(d,open(p,"w"),indent=2)' "$SJ"
cp "$CT" "$WORK/settings.json.tpl"; CNEW='bash "$(git rev-parse --show-toplevel)/.claude/hooks/new-claude-hook.sh"'
add_hook "$CT" SessionStart "$CNEW"; regen; wb="$(srows .claude/settings.json)"; update; rc=$?
[ "$rc" -eq 0 ] && [ "$(cmd_count "$SJ" "$C_GUARD")" = 0 ] && ! grep -q extraKnownMarketplaces "$SJ" \
  && ok "removed guard hook and marketplace key not added back" || no "a removed harness hook or key came back (rc=$rc)"
srows .claude/settings.json | grep -qxF ".claude/settings.json PreToolUse $C_GUARD" && srows .claude/settings.json | grep -qxF "$KROW" \
  && ok "their wiring rows remain" || no "wiring rows for removed entries dropped"
[ "$(cmd_count "$SJ" "$CNEW")" = 1 ] && [ "$(srows .claude/settings.json)" = "$(printf '%s\n' "$wb" ".claude/settings.json SessionStart $CNEW" | LC_ALL=C sort)" ] \
  && ok "a template hook new in this payload is still added and recorded" || no "new template hook not added once / rows wrong"
cp "$WORK/settings.json.tpl" "$CT"; regen

printf '\n== settings merge: .codex/hooks.json edited by the repo ==\n'
drop_hooks "$XJ" autopilot-branch-guard; add_hook "$XJ" PreToolUse ./my-codex-check.sh; update
[ "$(cmd_count "$XJ" "$X_GUARD")" = 0 ] && [ -z "$(srows .codex/hooks.json)" ] \
  && ok "template unchanged: a hook the repo removed is not added back" || no "removed codex hook re-added with no template change"
cp "$XT" "$WORK/hooks.json.tpl"; add_hook "$XT" SessionStart 'bash "$(git rev-parse --show-toplevel)/.codex/hooks/new-hook.sh"'; regen; update
NEWH='bash "$(git rev-parse --show-toplevel)/.codex/hooks/new-hook.sh"'
[ "$(cmd_count "$XJ" "$NEWH")" = 1 ] && [ "$(cmd_count "$XJ" ./my-codex-check.sh)" = 1 ] && [ -f "$XJ.template-new" ] \
  && srows .codex/hooks.json | grep -qxF ".codex/hooks.json SessionStart $NEWH" \
  && ok "template change: new hook added once and recorded, own hook kept, .template-new written" || no "codex hooks.json merge on a template change"
sb="$(sha256sum "$XJ")"; wb="$(cat "$FIX/.harness-wiring.txt")"; update
[ "$(sha256sum "$XJ")" = "$sb" ] && [ "$(cat "$FIX/.harness-wiring.txt")" = "$wb" ] \
  && ok "re-run adds nothing to .codex/hooks.json" || no "re-run changed .codex/hooks.json or the wiring record"
cp "$WORK/hooks.json.tpl" "$XT"; regen

printf '\n== update on a repo adopted without beads runs no bd init and makes no commit ==\n'
if command -v bd >/dev/null 2>&1; then
  # A PATH without bd: each PATH directory that holds bd is replaced by a shim
  # directory linking its other entries.
  nobd=""; i=0; IFS=: read -r -a pdirs <<< "$PATH"
  for d in "${pdirs[@]}"; do
    if [ -n "$d" ] && [ -x "$d/bd" ]; then
      i=$((i+1)); sh="$WORK/shim$i"; mkdir -p "$sh"
      for e in "$d"/* "$d"/.[!.]*; do [ -e "$e" ] && [ "${e##*/}" != bd ] && ln -s "$e" "$sh/${e##*/}"; done
      d="$sh"
    fi
    nobd="${nobd:+$nobd:}$d"
  done
  NB="$WORK/nobeads"; mkdir -p "$NB"; git -C "$NB" init -q; git -C "$NB" config user.email t@t; git -C "$NB" config user.name t
  printf '# demo\n' > "$NB/README.md"; git -C "$NB" add README.md; git -C "$NB" commit -qm init
  PATH="$nobd" TGT="$NB" adopt
  git -C "$NB" add -A >/dev/null 2>&1; git -C "$NB" commit -qm adopted
  head_before="$(git -C "$NB" rev-parse HEAD)"; TGT="$NB" update; rc=$?
  [ "$rc" -eq 0 ] && [ "$(git -C "$NB" rev-parse HEAD)" = "$head_before" ] && [ ! -e "$NB/.beads/metadata.json" ] \
    && ok "update with bd visible: exit 0, HEAD unchanged, no bd init" || no "update ran bd init or made a commit"
else
  printf '  SKIP  bd not present (update without beads)\n'
fi

printf '\n==== update-merge: %s passed, %s failed ====\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
