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
[ -f "$FIX/.repo-context/harness-manifest.txt" ] && ok "manifest stamped" || no "manifest missing"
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
rm -rf "$AS/teach"; printf '# withdrawn units\nteach\n' > "$FIX/.repo-context/harness-retired.txt"
echo "UPSTREAM-TEACH" >> "$TS/teach/SKILL.md"; regen; update
[ ! -e "$AS/teach" ] && ok "tombstoned skill not laid again" || no "tombstoned skill resurrected"
[ ! -e "$FIX/.claude/skills/teach" ] && ok "tombstoned skill absent from the Claude view" || no "tombstoned skill in the Claude view"
grep -qx teach "$FIX/.repo-context/harness-retired.txt" && ok ".repo-context/harness-retired.txt untouched" || no ".repo-context/harness-retired.txt changed"
printf 'prototype\n' >> "$FIX/.repo-context/harness-retired.txt"; rm -rf "$TS/prototype"; regen; update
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
printf '../VICTIM.txt\t%s\n' "$(sha256sum "$WORK/VICTIM.txt"|cut -d' ' -f1)" >> "$FIX/.repo-context/harness-manifest.txt"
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
srows(){ grep "^settings-[a-z]*	$1 " "$FIX/.repo-context/harness-wiring.txt" | cut -f2 | LC_ALL=C sort; }
CT="$PC/template/claude/settings.json"; XT="$PC/template/codex/hooks.json"
SJ="$FIX/.claude/settings.json"; XJ="$FIX/.codex/hooks.json"
C_GUARD="$(tcmd "$CT" autopilot-branch-guard)"; C_MIRROR="$(tcmd "$CT" bead-mirror-session)"; X_GUARD="$(tcmd "$XT" autopilot-branch-guard)"

printf '\n== settings merge: a settings.json from before the guard and mirror gets both, once ==\n'
cp "$CT" "$SJ"; drop_hooks "$SJ" autopilot-branch-guard bead-mirror-session; add_hook "$SJ" PreToolUse ./my-own-check.sh
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["enabledPlugins"]={"mvp-plugin@mvp-harness":True}; json.dump(d,open(p,"w"),indent=2)' "$SJ"
grep -v "^settings-" "$FIX/.repo-context/harness-wiring.txt" > "$WORK/w" || true; cat "$WORK/w" > "$FIX/.repo-context/harness-wiring.txt"   # adopted before the record
update; rc=$?
[ "$rc" -eq 0 ] && [ "$(cmd_count "$SJ" "$C_GUARD")" = 1 ] && [ "$(cmd_count "$SJ" "$C_MIRROR")" = 1 ] \
  && ok "guard and mirror entries added once" || no "guard/mirror entries missing or duplicated (rc=$rc)"
[ "$(cmd_count "$SJ" ./my-own-check.sh)" = 1 ] && grep -q '"mvp-plugin@mvp-harness": true' "$SJ" \
  && ok "own hook and enabledPlugins intact" || no "own hook or enabledPlugins lost"
[ "$(srows .claude/settings.json)" = "$(printf '%s\n' ".claude/settings.json PreToolUse $C_GUARD" ".claude/settings.json SessionStart $C_MIRROR" | LC_ALL=C sort)" ] \
  && ok "wiring record lists exactly the two added entries" || no "wiring rows: $(srows .claude/settings.json)"
sb="$(sha256sum "$SJ")"; wb="$(cat "$FIX/.repo-context/harness-wiring.txt")"; update
[ "$(sha256sum "$SJ")" = "$sb" ] && [ "$(cat "$FIX/.repo-context/harness-wiring.txt")" = "$wb" ] \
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
sb="$(sha256sum "$XJ")"; wb="$(cat "$FIX/.repo-context/harness-wiring.txt")"; update
[ "$(sha256sum "$XJ")" = "$sb" ] && [ "$(cat "$FIX/.repo-context/harness-wiring.txt")" = "$wb" ] \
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

# --- U13: fork, --remove, update --all --------------------------------------------
# mkfix <dir>: a git repo with one commit and an origin.
mkfix(){ mkdir -p "$1"; git -C "$1" init -q; git -C "$1" config user.email t@t; git -C "$1" config user.name t
  printf '# demo\n' > "$1/README.md"; git -C "$1" add README.md; git -C "$1" commit -qm init; }
hs(){ CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="$1" bash "$PC/scripts/install-harness.sh" "${@:2}" >"$WORK/log" 2>&1; }
gone(){ [ ! -e "$1" ] && [ ! -L "$1" ]; }
# udigest <fix> <stamp-path-regex>: the baseline fork records (sorted stamp lines of the unit).
udigest(){ grep -E "^$2" "$1/.repo-context/harness-manifest.txt" | LC_ALL=C sort | sha256sum | cut -d' ' -f1; }

printf '\n== fork an edited skill ==\n'
K1="$WORK/fork1"; mkfix "$K1"; hs "$K1"
echo "LOCAL-FORK" >> "$K1/.agents/skills/grilling/SKILL.md"
base="$(udigest "$K1" 'agents/skills/grilling/')"
hs "$K1" fork grilling as my-grill; rc=$?; N="$K1/.agents/skills/my-grill/SKILL.md"
[ "$rc" -eq 0 ] && grep -q LOCAL-FORK "$N" && ok "fork: the local edit is in the copy" || no "fork: edit missing in the copy (rc=$rc)"
fm="$(sed -n '2,/^---$/p' "$N" 2>/dev/null)"
grep -qx 'name: my-grill' <<< "$fm" && grep -q '^description: Use instead of `grilling` in this repository\. Use when' <<< "$fm" \
  && ok "fork: name and description prefix rewritten in the frontmatter" || no "fork: frontmatter not rewritten"
gone "$K1/.agents/skills/grilling" && gone "$K1/.claude/skills/grilling" && [ -f "$K1/.claude/skills/my-grill/SKILL.md" ] \
  && ok "fork: old name absent from both views, new one visible" || no "fork: old name still visible or new one not"
grep -qx grilling "$K1/.repo-context/harness-retired.txt" 2>/dev/null && grep -qxF "repo-owned	my-grill/" "$K1/.repo-context/harness-settings.txt" \
  && grep -qxF -- "- Replaces \`grilling\` with \`my-grill\` (baseline $base)" "$K1/.agents/skills/mvp-mode/routes.md" 2>/dev/null \
  && ok "fork: tombstone, repo-owned and Replaces with the stamp baseline" || no "fork: records missing or wrong baseline"

printf '\n== update to a release that changes the replaced unit: the old one stays absent ==\n'
rt="$(sha256sum < "$K1/.agents/skills/mvp-mode/routes.md")"
echo "UPSTREAM-FORKED" >> "$TS/grilling/SKILL.md"; regen; hs "$K1" --update; rc=$?
[ "$rc" -eq 0 ] && gone "$K1/.agents/skills/grilling" && gone "$K1/.claude/skills/grilling" && grep -q LOCAL-FORK "$N" \
  && [ "$(sha256sum < "$K1/.agents/skills/mvp-mode/routes.md")" = "$rt" ] \
  && ok "update after fork: grilling not laid again, the fork and routes.md untouched" || no "update after fork resurrected grilling or changed the fork (rc=$rc)"

printf '\n== fork a playbook the shipped router still names ==\n'
PB="$K1/.agents/skills/mvp-mode/playbooks"
hs "$K1" fork bug-fix as my-fix; rc=$?; fk_rc=$rc
[ "$rc" -eq 0 ] && grep -q 'my-fix/timing-flakes.md' "$PB/my-fix.md" && ! grep -q 'bug-fix/' "$PB/my-fix.md" \
  && [ -f "$PB/my-fix/hardening.md" ] && [ -f "$PB/my-fix/timing-flakes.md" ] \
  && ok "fork bug-fix: companions copied, its own references read my-fix/" || no "fork bug-fix: companions or references wrong (rc=$rc)"
gone "$PB/bug-fix.md" && gone "$PB/bug-fix" && grep -q 'playbooks/bug-fix.md' "$K1/.agents/skills/mvp-mode/SKILL.md" \
  && ok "fork bug-fix: old playbook gone while the shipped router still names it" || no "fork bug-fix: old playbook left or router changed"
PY="${PYTHON:-python3}"
if "$PY" -c 'import yaml' 2>/dev/null; then
  cat_chk(){ local r="${1:-$K1}"; PYTHONDONTWRITEBYTECODE=1 "$PY" "$PC/scripts/skill-catalog.py" --root "$r" --skills-dir "$r/.agents/skills" --pointers-only >"$WORK/cat.log" 2>&1; }
  [ "$fk_rc" -eq 0 ] && gone "$PB/bug-fix.md" && cat_chk && ok "--pointers-only resolves the router's playbooks/bug-fix.md through Replaces" || no "--pointers-only fails after the fork: $(grep -m3 FAIL "$WORK/cat.log")"
  RT="$K1/.agents/skills/mvp-mode/routes.md"; cp -p "$RT" "$WORK/routes.keep"; grep -v 'bug-fix' "$WORK/routes.keep" > "$RT"
  cat_chk && no "control: --pointers-only passes without the Replaces line" || ok "control: without the Replaces line --pointers-only fails"
  cp -p "$WORK/routes.keep" "$RT"
else
  printf '  SKIP  no PyYAML for %s (--pointers-only)\n' "$PY"
fi

printf '\n== fork refuses a name already in the namespace, tree unchanged ==\n'
K2="$WORK/fork2"; mkfix "$K2"; hs "$K2"
mkdir -p "$K2/.agents/skills/own-x" "$K2/.agents/skills/Team-Tool" "$WORK/home/.claude/skills/home-skill"
printf -- '---\nname: own-x\ndescription: mine\n---\n' > "$K2/.agents/skills/own-x/SKILL.md"
printf -- '---\nname: Team-Tool\ndescription: mine\n---\n' > "$K2/.agents/skills/Team-Tool/SKILL.md"
before="$(snapf "$K2")"
hs "$K2" fork grilling as own-x; rc=$?
[ "$rc" -ne 0 ] && grep -q 'own-x is taken' "$WORK/log" && [ "$(snapf "$K2")" = "$before" ] \
  && ok "fork grilling as an unstamped repo unit: refused, tree unchanged" || no "fork onto a repo unit not refused (rc=$rc)"
hs "$K2" fork grilling as team-tool; rc=$?
[ "$rc" -ne 0 ] && grep -q 'team-tool is taken' "$WORK/log" && [ "$(snapf "$K2")" = "$before" ] \
  && ok "fork refuses a name that differs only in case" || no "case-only clash not refused (rc=$rc)"
HOME="$WORK/home" hs "$K2" fork grilling as home-skill; rc=$?
[ "$rc" -ne 0 ] && grep -q '~/.claude/skills/home-skill' "$WORK/log" && [ "$(snapf "$K2")" = "$before" ] \
  && ok "fork refuses a name a ~/.claude/skills entry would shadow" || no "user-scope shadow not refused (rc=$rc)"
hs "$K2" fork own-x as own-z; rc=$?
[ "$rc" -ne 0 ] && grep -q 'not a shipped unit' "$WORK/log" && [ "$(snapf "$K2")" = "$before" ] \
  && ok "fork refuses a unit that is already the repo's own" || no "fork of a repo unit not refused (rc=$rc)"

printf '\n== fork a skill under a principle-* name: the record resolves as the skill ==\n'
K7="$WORK/fork-principle"; mkfix "$K7"; hs "$K7"
hs "$K7" fork grilling as principle-team-grill; rc=$?
[ "$rc" -eq 0 ] && grep -qF -- '- Replaces `grilling` with `principle-team-grill/SKILL.md` (baseline' "$K7/.agents/skills/mvp-mode/routes.md" \
  && ok "fork as principle-team-grill: the Replaces operand names the skill's entry point" || no "fork as principle-team-grill: bare or missing operand (rc=$rc)"
if "$PY" -c 'import yaml' 2>/dev/null; then
  [ "$rc" -eq 0 ] && cat_chk "$K7" && ok "fork as principle-team-grill: --pointers-only passes" || no "fork as principle-team-grill: --pointers-only fails: $(grep -m3 FAIL "$WORK/cat.log")"
  hs "$K7" --update; urc=$?
  [ "$urc" -eq 0 ] && gone "$K7/.agents/skills/grilling" && cat_chk "$K7" \
    && ok "fork as principle-team-grill: after update grilling stays absent and --pointers-only passes" || no "fork as principle-team-grill: update or catalog failed (rc=$urc): $(grep -m3 FAIL "$WORK/cat.log")"
else
  printf '  SKIP  no PyYAML for %s (principle-* fork catalog)\n' "$PY"
fi

# deadcmds <repo>: each hook command token naming a .sh/.py file that does not
# resolve as written: from the repo root (a `"$VAR"/`, `$top/` or `$(...)/`
# root prefix dropped), or from .claude/.codex where `cd .claude && ...` runs.
deadcmds(){ python3 - "$1" <<'PY2'
import json, os, re, sys
t = sys.argv[1]
for rel in (".claude/settings.json", ".codex/hooks.json"):
    p = os.path.join(t, rel)
    if not os.path.exists(p):
        continue
    for gs in json.load(open(p)).get("hooks", {}).values():
        for g in gs:
            for h in g["hooks"]:
                c = h.get("command", "")
                for hit in re.finditer(r"[A-Za-z0-9._/-]+\.(?:sh|py)\b", c):
                    f, pre = hit.group(0), c[:hit.start()]
                    if pre.endswith("$"):           # `$top/.codex/...`: the variable is the root
                        f = re.sub(r"^[A-Za-z_][A-Za-z0-9_]*/", "", f)
                    elif f.startswith("/") and re.search(r'(?:\$[A-Za-z_]\w*"|\$\{[A-Za-z_]\w*\}"?|\))$', pre):
                        f = f[1:]                   # `"$CLAUDE_PROJECT_DIR"/...`, `$(git ...)/...`
                    f = f.removeprefix("./")
                    if not any(os.path.isfile(os.path.join(t, b, f)) for b in ("", ".claude", ".codex")):
                        print(rel, f)
PY2
}

printf '\n== --remove keeps the repo'"'"'s own settings, hooks they call and skills ==\n'
K3="$WORK/remove"; mkfix "$K3"; mkdir -p "$K3/.claude"
USER_MIRROR='bash .claude/hooks/bead-mirror-session.sh'
printf '{"enabledPlugins": {"mvp-plugin@mvp-harness": true}}\n' > "$K3/.claude/settings.json"
add_hook "$K3/.claude/settings.json" PreToolUse ./my-own-check.sh; add_hook "$K3/.claude/settings.json" SessionStart "$USER_MIRROR"
printf '#!/bin/sh\n' > "$K3/my-own-check.sh"; git -C "$K3" add -A; git -C "$K3" commit -qm settings
hs "$K3"; SK="$K3/.claude/settings.json"
C_DANGER="$(tcmd "$CT" block-dangerous-commands)"; C_PRIME="$(tcmd "$CT" bd-prime)"
[ "$(cmd_count "$SK" "$C_MIRROR")" = 0 ] && [ "$(cmd_count "$SK" "$C_GUARD")" = 1 ] || no "setup: installer mirror entry added beside the user's, or guard missing"
python3 - "$SK" <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p))
for g in d["hooks"]["PreToolUse"]:
    if any("block-dangerous-commands" in h.get("command", "") for h in g["hooks"]):
        g["matcher"] = "Bash|Shell"   # the user edits an installer entry
json.dump(d, open(p, "w"), indent=2)
PY
add_hook "$K3/.codex/hooks.json" PreToolUse ./my-own-check.sh   # an edited codex config is retained
mkdir -p "$K3/.agents/skills/own-y"; printf -- '---\nname: own-y\ndescription: mine\n---\n' > "$K3/.agents/skills/own-y/SKILL.md"
hs "$K3" --remove; rc=$?; rm_rc=$rc
# removed: the remove run happened (exit 0, the stamp and an unedited hook gone).
removed(){ [ "$rm_rc" -eq 0 ] && gone "$K3/.repo-context/harness-manifest.txt" && gone "$K3/.claude/hooks/bd-prime.sh"; }
[ "$rc" -eq 0 ] && [ "$(cmd_count "$SK" ./my-own-check.sh)" = 1 ] && grep -q '"mvp-plugin@mvp-harness": true' "$SK" \
  && [ "$(cmd_count "$SK" "$USER_MIRROR")" = 1 ] \
  && ok "remove: user hook, enabledPlugins and the user's mirror entry survive" || no "remove: user settings lost (rc=$rc)"
removed && [ -f "$K3/.claude/hooks/bead-mirror-session.sh" ] && [ -f "$K3/.claude/hooks/bead-mirror.py" ] && [ -f "$K3/.codex/hooks/bead-mirror-session.sh" ] \
  && ok "remove: both launchers and bead-mirror.py kept" || no "remove: a launcher or bead-mirror.py deleted"
[ "$(cmd_count "$SK" "$C_GUARD")" = 0 ] && [ "$(cmd_count "$SK" "$C_PRIME")" = 0 ] && ! grep -q extraKnownMarketplaces "$SK" \
  && gone "$K3/.claude/hooks/bd-prime.sh" && gone "$K3/.agents/skills/grilling" \
  && ok "remove: installer entries, key and unedited files gone" || no "remove: installer entries or files left"
[ "$(cmd_count "$SK" "$C_DANGER")" = 1 ] && grep -qF "KEPT PreToolUse $C_DANGER in .claude/settings.json" "$WORK/log" \
  && ok "remove: an installer entry the user edited is kept and reported" || no "remove: edited installer entry dropped or unreported"
dead="$(deadcmds "$K3")"
removed && [ -f "$K3/.codex/hooks.json" ] && [ -z "$dead" ] && ok "remove: every remaining hook command in both configs names an existing file" \
  || no "remove: dead hook commands: ${dead:-codex hooks.json missing}"
removed && [ -f "$K3/.agents/skills/own-y/SKILL.md" ] && [ -f "$K3/.claude/skills/own-y/SKILL.md" ] \
  && ok "remove: the repo skill resolves in .agents/skills and the Claude view" || no "remove: repo skill or its view lost"
gone "$K3/.repo-context/harness-manifest.txt" && gone "$K3/.repo-context/harness-wiring.txt" && [ -f "$K3/.repo-context/harness-settings.txt" ] \
  && ok "remove: stamp and wiring record dropped, overlay kept" || no "remove: records left or overlay lost"

printf '\n== --remove: a hook reached by a cd, and a stamped skill declared repo-owned, both kept ==\n'
K4="$WORK/remove2"; mkfix "$K4"; mkdir -p "$K4/.claude"
ALT_MIRROR='cd .claude && bash hooks/bead-mirror-session.sh'
printf '{}\n' > "$K4/.claude/settings.json"; add_hook "$K4/.claude/settings.json" SessionStart "$ALT_MIRROR"
git -C "$K4" add -A; git -C "$K4" commit -qm settings
hs "$K4"; printf 'repo-owned\tgrilling/\n' >> "$K4/.repo-context/harness-settings.txt"
hs "$K4" --remove; rc=$?
[ "$rc" -eq 0 ] && gone "$K4/.repo-context/harness-manifest.txt" && [ "$(cmd_count "$K4/.claude/settings.json" "$ALT_MIRROR")" = 1 ] \
  && [ -f "$K4/.claude/hooks/bead-mirror-session.sh" ] && [ -f "$K4/.claude/hooks/bead-mirror.py" ] && [ -z "$(deadcmds "$K4")" ] \
  && ok "remove: a retained 'cd .claude && bash hooks/...' entry keeps its launcher and bead-mirror.py" || no "remove: the alternate hook form lost its launcher or payload (rc=$rc): $(deadcmds "$K4")"
[ "$rc" -eq 0 ] && gone "$K4/.repo-context/harness-manifest.txt" && gone "$K4/.agents/skills/mvp-mode/SKILL.md" \
  && [ -f "$K4/.agents/skills/grilling/SKILL.md" ] && [ -f "$K4/.claude/skills/grilling/SKILL.md" ] \
  && ok "remove: a stamped, unedited skill declared repo-owned stays, in both views" || no "remove: the repo-owned grilling or its Claude view deleted (rc=$rc)"

printf '\n== --remove: a hook named through an in-repo alias keeps every launcher of that name ==\n'
K8="$WORK/remove-alias"; mkfix "$K8"; mkdir -p "$K8/.claude" "$K8/aliases"; ln -s ../.codex "$K8/aliases/.claude"
ALIAS_MIRROR='bash aliases/.claude/hooks/bead-mirror-session.sh'
printf '{}\n' > "$K8/.claude/settings.json"; add_hook "$K8/.claude/settings.json" SessionStart "$ALIAS_MIRROR"
git -C "$K8" add -A; git -C "$K8" commit -qm settings
hs "$K8"; [ -f "$K8/aliases/.claude/hooks/bead-mirror-session.sh" ] || no "setup: the alias does not reach the Codex launcher"
hs "$K8" --remove; rc=$?
[ "$rc" -eq 0 ] && gone "$K8/.repo-context/harness-manifest.txt" && [ "$(cmd_count "$K8/.claude/settings.json" "$ALIAS_MIRROR")" = 1 ] \
  && [ -f "$K8/aliases/.claude/hooks/bead-mirror-session.sh" ] && [ -z "$(deadcmds "$K8")" ] \
  && ok "remove: the aliased command still names an existing launcher" || no "remove: the aliased hook command now names a missing file (rc=$rc): $(deadcmds "$K8")"

printf '\n== --remove: hooks reached through a variable, a cd, a wrapper or an alias still run (checked by the shell) ==\n'
# Each spelling in its own repo, where `aliases/.claude` and `aliases (local)/.claude` link to .codex and `aliases`
# also holds a nested git checkout; reach runs the command with `bash ` replaced by `test -f `.
L=.claude/hooks/bead-mirror-session.sh
DYN=('hook_root=aliases; bash "$hook_root"/'"$L" "cd aliases && bash $L" "bash \"aliases (local)/$L\""
  "bash -c 'cd aliases && bash $L'" 'hook_root=aliases; bash "$hook_root/"'"$L"
  'cd aliases && bash "$(git rev-parse --show-toplevel)/'"$L"'"'
  'top=$(git rev-parse --show-toplevel)/aliases && bash "$top/'"$L"'"'
  'top=$(git rev-parse --show-toplevel) && top+=/aliases && bash "$top/'"$L"'"'
  'bash ".claude/hooks/bead-mirror-"session.sh'
  'bash "${CLAUDE_PROJECT_DIR:-.}"/'"$L")
reach(){ (cd "$1" && unset CLAUDE_PROJECT_DIR && bash -c "$(sed -E 's/bash ([^-])/test -f \1/g' <<< "$2")"); }   # `bash -c` wrappers stay
i=0
for c in "${DYN[@]}"; do
  i=$((i + 1)); K12="$WORK/remove-dyn$i"; mkfix "$K12"; mkdir -p "$K12/.claude" "$K12/aliases (local)"
  git -C "$K12" init -q aliases; ln -s ../.codex "$K12/aliases/.claude"; ln -s ../.codex "$K12/aliases (local)/.claude"
  printf '{}\n' > "$K12/.claude/settings.json"; add_hook "$K12/.claude/settings.json" SessionStart "$c"
  git -C "$K12" add .claude "aliases (local)"; git -C "$K12" commit -qm settings; hs "$K12"
  reach "$K12" "$c" || no "setup: '$c' does not reach a launcher after adopt"
  hs "$K12" --remove; rc=$?
  [ "$rc" -eq 0 ] && gone "$K12/.repo-context/harness-manifest.txt" && [ "$(cmd_count "$K12/.claude/settings.json" "$c")" = 1 ] && reach "$K12" "$c" \
    && ok "remove: '$c' kept and still reaches its launcher" || no "remove: '$c' now runs a missing file (rc=$rc)"
done

printf '\n== --remove refuses a wiring destination behind a directory link ==\n'
K5="$WORK/remove3"; mkfix "$K5"; hs "$K5"
mv "$K5/.agents/plugins" "$K5/ext-plugins"; ln -s ../ext-plugins "$K5/.agents/plugins"
[ -f "$K5/ext-plugins/marketplace.json" ] || no "setup: no marketplace file to relocate"
before="$(snapf "$K5")"; hs "$K5" --remove; rc=$?
[ "$rc" -ne 0 ] && grep -q '.agents/plugins is a link' "$WORK/log" && [ -f "$K5/ext-plugins/marketplace.json" ] && [ "$(snapf "$K5")" = "$before" ] \
  && ok "remove: refused, the linked-to marketplace file survives, tree unchanged" || no "remove followed the linked plugins folder (rc=$rc)"

printf '\n== a quoted .gitmodules path is the workshop for update, fork and --remove ==\n'
K6="$WORK/quoted"; mkfix "$K6"; hs "$K6"
printf '[submodule "h"]\n\tpath = "mvp-harness" # a quoted value\n\turl = https://example.invalid/h.git\n' > "$K6/.gitmodules"
[ "$(git config -f "$K6/.gitmodules" --get submodule.h.path)" = mvp-harness ] || no "setup: git does not read the quoted path"
before="$(snapf "$K6")"
for mode in "--update" "fork grilling as quoted-grill" "--remove"; do
  # shellcheck disable=SC2086
  hs "$K6" $mode; rc=$?
  [ "$rc" -ne 0 ] && grep -q 'workshop' "$WORK/log" && [ "$(snapf "$K6")" = "$before" ] \
    && ok "quoted .gitmodules: $mode refused, nothing written" || no "quoted .gitmodules: $mode not refused (rc=$rc)"
done

printf '\n== the workshop check reads every .gitmodules value whole ==\n'
K9="$WORK/early"; mkfix "$K9"; hs "$K9"
{ printf '[submodule "h"]\n\tpath = mvp-harness\n'
  for i in $(seq 1 15000); do printf '[submodule "s%s"]\n\tpath = sub/s%s\n' "$i" "$i"; done; } > "$K9/.gitmodules"
before="$(snapf "$K9")"
for mode in "--update" "fork grilling as early-grill" "--remove"; do
  # shellcheck disable=SC2086
  hs "$K9" $mode; rc=$?
  [ "$rc" -ne 0 ] && grep -q 'workshop' "$WORK/log" && [ "$(snapf "$K9")" = "$before" ] \
    && ok "first of 15000 submodules is mvp-harness: $mode refused, nothing written" || no "early-match .gitmodules: $mode not refused (rc=$rc)"
done
K10="$WORK/spaces"; mkfix "$K10"; hs "$K10"
printf '[submodule "h"]\n\tpath = "mvp-harness backup"\n' > "$K10/.gitmodules"
hs "$K10" --update; rc=$?
[ "$rc" -eq 0 ] && ok "a submodule path 'mvp-harness backup' is not the workshop" || no "a path with a space read as the workshop (rc=$rc)"
printf '[submodule "mvp harness"]\n\tpath = "mvp-harness"\n' > "$K10/.gitmodules"
hs "$K10" --update; rc=$?
[ "$rc" -ne 0 ] && grep -q 'workshop' "$WORK/log" && ok "submodule name with a space, path mvp-harness: the workshop" || no "the spaced name hid the workshop path (rc=$rc)"

printf '\n== fork refuses the router folder names playbooks and principles ==\n'
K11="$WORK/fork-reserved"; mkfix "$K11"; hs "$K11"; before="$(snapf "$K11")"
for nm in playbooks principles; do
  hs "$K11" fork grilling as "$nm"; rc=$?
  [ "$rc" -ne 0 ] && grep -q 'router folder' "$WORK/log" && [ "$(snapf "$K11")" = "$before" ] \
    && ok "fork grilling as $nm: refused, nothing written" || no "fork grilling as $nm not refused (rc=$rc)"
done

printf '\n== .gitignore block: the local roster is ignored; an older block is never rewritten ==\n'
K12="$WORK/gitignore"; mkfix "$K12"; hs "$K12"
git -C "$K12" check-ignore -q .delegation/roster.local.toml && git -C "$K12" check-ignore -q .delegation/councils.local.toml \
  && ! git -C "$K12" check-ignore -q .delegation/roster.toml && ! git -C "$K12" check-ignore -q .delegation/councils.toml \
  && ok "adopt ignores .delegation/{roster,councils}.local.toml, not the committed ones" || no "adopt's .gitignore block mis-ignores the roster or councils"
K13="$WORK/gitignore-old"; mkfix "$K13"; hs "$K13"
python3 - "$K13/.gitignore" <<'PY'
import sys
p = sys.argv[1]
old = [l for l in open(p).read().split("\n") if not l.startswith(".delegation/")]
open(p, "w").write("\n".join(old))
PY
cp "$K13/.gitignore" "$WORK/gi.old"; hs "$K13" --update; rc=$?
[ "$rc" -eq 0 ] && cmp -s "$K13/.gitignore" "$WORK/gi.old" \
  && ok "update keeps an older .gitignore block byte for byte (no rewrite, no second block)" || no "update rewrote or duplicated an older .gitignore block (rc=$rc)"

printf '\n== update --all over three repos, one broken ==\n'
A1="$WORK/all1"; A2="$WORK/all2"; A3="$WORK/all3"
for a in "$A1" "$A2" "$A3"; do mkfix "$a"; hs "$a"; done
mkdir -p "$A2/mvp-harness"; : > "$A2/mvp-harness/.git"   # workshop-shaped: update refuses
TMPDIR="$WORK" CLAUDE_PLUGIN_ROOT="$PC" bash "$PC/scripts/install-harness.sh" --update --all "$A1" "$A2" "$A3" >"$WORK/log" 2>&1; rc=$?
# Columns are spaces (column -t) or tabs (update-all.sh's fallback where column is absent).
rows="$(grep -cE "^($A1|$A2|$A3)[[:space:]]" "$WORK/log")"
[ "$rc" -eq 1 ] && [ "$rows" -eq 3 ] && grep -qE "^repo[[:space:]]+new[[:space:]]+updated[[:space:]]+kept[[:space:]]+conflicts[[:space:]]+retired[[:space:]]+status" "$WORK/log" \
  && grep -E "^$A2[[:space:]]" "$WORK/log" | grep -q failed && [ "$(grep -E "^($A1|$A3)[[:space:]]" "$WORK/log" | grep -cE '[[:space:]]ok')" -eq 2 ] \
  && ok "--all: one table, three rows, the broken one failed, exit 1" || no "--all table or exit wrong (rc=$rc, rows=$rows)"

printf '\n== settings merge: a hook run through ${VAR:-default}/ is the same hook (#32) ==\n'
# Each existing launcher runs a template script through an expandable default-value
# expansion (:-, -, :=, =, including defaults with spaces or inner quotes); the
# template's "$CLAUDE_PROJECT_DIR"/ spelling is not added again and the original
# launcher survives. Single-quoted/escaped dollars and echo-only mentions do not
# match, so the template hook is still added.
DV="$WORK/default-var"; mkdir -p "$DV"; printf '{}\n' > "$DV/settings.json"
add_hook "$DV/settings.json" SessionStart '"${CLAUDE_PROJECT_DIR:-"my dir"}"/.claude/hooks/bd-prime.sh'
add_hook "$DV/settings.json" SessionStart '${CLAUDE_PROJECT_DIR:=my dir}/.claude/hooks/bead-mirror-session.sh'
add_hook "$DV/settings.json" PreToolUse '${CLAUDE_PROJECT_DIR=.}/.claude/hooks/block-dangerous-commands.sh'
add_hook "$DV/settings.json" PreToolUse 'bash "${CLAUDE_PROJECT_DIR-.}/.claude/hooks/block-generated-edits.sh"'
add_hook "$DV/settings.json" PreToolUse '$CLAUDE_PROJECT_DIR"/.claude/hooks/autopilot-branch-guard.sh"'
python3 -B "$PC/scripts/lib/merge-settings.py" "$DV/settings.json" "$CT" .claude/settings.json >"$WORK/log" 2>&1; rc=$?
dup=""
for f in bd-prime bead-mirror-session block-dangerous-commands block-generated-edits autopilot-branch-guard; do
  [ "$(cmd_count "$DV/settings.json" "\"\$CLAUDE_PROJECT_DIR\"/.claude/hooks/$f.sh")" = 0 ] || dup="$dup $f"
done
[ "$rc" -eq 0 ] && [ -z "$dup" ] \
  && [ "$(cmd_count "$DV/settings.json" '"${CLAUDE_PROJECT_DIR:-"my dir"}"/.claude/hooks/bd-prime.sh')" = 1 ] \
  && [ "$(cmd_count "$DV/settings.json" '${CLAUDE_PROJECT_DIR:=my dir}/.claude/hooks/bead-mirror-session.sh')" = 1 ] \
  && [ "$(cmd_count "$DV/settings.json" '${CLAUDE_PROJECT_DIR=.}/.claude/hooks/block-dangerous-commands.sh')" = 1 ] \
  && [ "$(cmd_count "$DV/settings.json" 'bash "${CLAUDE_PROJECT_DIR-.}/.claude/hooks/block-generated-edits.sh"')" = 1 ] \
  && [ "$(cmd_count "$DV/settings.json" '$CLAUDE_PROJECT_DIR"/.claude/hooks/autopilot-branch-guard.sh"')" = 1 ] \
  && ok "expandable :-/-/=/ := and quoted-suffix launchers (including spaces & inner quotes): all originals kept, no duplicate" \
  || no "an expandable default-value or quoted-suffix launcher was duplicated or dropped (rc=$rc):$dup"
DM="$WORK/default-var-mention"; mkdir -p "$DM"; printf '{}\n' > "$DM/settings.json"
add_hook "$DM/settings.json" PreToolUse 'echo "${CLAUDE_PROJECT_DIR:-.}"/.claude/hooks/autopilot-branch-guard.sh'
python3 -B "$PC/scripts/lib/merge-settings.py" "$DM/settings.json" "$CT" .claude/settings.json >"$WORK/log" 2>&1
[ "$(cmd_count "$DM/settings.json" '"$CLAUDE_PROJECT_DIR"/.claude/hooks/autopilot-branch-guard.sh')" = 1 ] \
  && ok "a script only mentioned through \${VAR:-default}/ is still added" || no "a mentioned-only script was not added"

# Literal dollar forms (single-quoted, backslash-escaped, double-quoted escaped)
# do NOT expand in bash and must NOT suppress real template hooks (M5).
LD="$WORK/literal-dollar"; mkdir -p "$LD"; printf '{}\n' > "$LD/settings.json"
add_hook "$LD/settings.json" SessionStart \''${CLAUDE_PROJECT_DIR:-.}'\'/.claude/hooks/bd-prime.sh
add_hook "$LD/settings.json" SessionStart '\${CLAUDE_PROJECT_DIR:-.}/.claude/hooks/bead-mirror-session.sh'
add_hook "$LD/settings.json" PreToolUse '"\${CLAUDE_PROJECT_DIR:-.}"/.claude/hooks/block-dangerous-commands.sh'
python3 -B "$PC/scripts/lib/merge-settings.py" "$LD/settings.json" "$CT" .claude/settings.json >"$WORK/log" 2>&1; rc=$?
[ "$rc" -eq 0 ] \
  && [ "$(cmd_count "$LD/settings.json" '"$CLAUDE_PROJECT_DIR"/.claude/hooks/bd-prime.sh')" = 1 ] \
  && [ "$(cmd_count "$LD/settings.json" '"$CLAUDE_PROJECT_DIR"/.claude/hooks/bead-mirror-session.sh')" = 1 ] \
  && [ "$(cmd_count "$LD/settings.json" '"$CLAUDE_PROJECT_DIR"/.claude/hooks/block-dangerous-commands.sh')" = 1 ] \
  && ok "single-quoted and escaped-dollar launchers do not suppress template hooks (M5)" \
  || no "a literal-dollar launcher wrongly suppressed a template hook (rc=$rc)"

# Doctor integration: script_calls finds missing scripts under spaces/inner quotes,
# and ignores literal-dollar non-expansions.
python3 - "$PC/scripts/lib/merge-settings.py" <<'PY' && ok "script_calls handles spaces/inner quotes and rejects literal dollars (M5/M6)" || no "script_calls mismatch on M5/M6"
import importlib.util, sys
spec = importlib.util.spec_from_file_location("ms", sys.argv[1])
ms = importlib.util.module_from_spec(spec); spec.loader.exec_module(ms)
assert ms.script_runs('"${CLAUDE_PROJECT_DIR:-"my dir"}"/.claude/hooks/bd-prime.sh') == {".claude/hooks/bd-prime.sh"}
assert ms.script_runs('${CLAUDE_PROJECT_DIR:-my dir}/.claude/hooks/bd-prime.sh') == {".claude/hooks/bd-prime.sh"}
assert ms.script_runs('$CLAUDE_PROJECT_DIR"/.claude/hooks/bd-prime.sh"') == {".claude/hooks/bd-prime.sh"}
assert ms.script_runs("'${CLAUDE_PROJECT_DIR:-.}'/.claude/hooks/bd-prime.sh") == set()
assert ms.script_runs(r"\${CLAUDE_PROJECT_DIR:-.}/.claude/hooks/bd-prime.sh") == set()
assert ms.script_runs(r'"\${CLAUDE_PROJECT_DIR:-.}"/.claude/hooks/bd-prime.sh') == set()
PY

printf '\n== hp_version_max orders versions without sort -V (not POSIX) ==\n'
vm(){ ( . "$PC/scripts/lib/common.sh"; printf '%s\n' "$@" | hp_version_max ); }
[ "$(vm 0.9.0 0.10.0 0.2.9)" = 0.10.0 ] && [ "$(vm 1.10 1.1)" = 1.10 ] && [ "$(vm 0.3 0.3.0)" = 0.3.0 ] \
  && [ "$(vm 0.3.0-rc10 0.3.0-rc2)" = 0.3.0-rc10 ] && [ "$(vm 1.1 1.1)" = 1.1 ] \
  && ok "numeric components, a shorter version lower, pre-release numbers, a tie" || no "hp_version_max misorders versions"

printf '\n==== update-merge: %s passed, %s failed ====\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
