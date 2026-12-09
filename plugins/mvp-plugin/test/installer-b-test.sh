#!/usr/bin/env bash
# Adopt-path coverage for the model-B installer: the skills land in .agents/skills
# with the Claude view of scripts/skill-layout.txt, the stubs of --list-stubs, the
# wiring record (only what the installer created), the legacy-layout moves, the
# settings append, and the preflight refusals (workshop, skill name clash ignoring
# case, linked .claude), the doctor's model-B checks, and test/bash32-guard.sh
# (no bash 4+ construct in the scripts a user runs). The update path is
# update-merge-test.sh. Standalone; no Claude account; every fixture lives in one
# mktemp directory.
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
# snap <dir>: the tree, link targets and file bytes (outside .git), and git status.
snap(){ (cd "$1" && find . -path ./.git -prune -o -printf '%p %y %l\n' | LC_ALL=C sort
  find . -path ./.git -prune -o -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum; git status --porcelain --ignored); }
# view_ok <fix> <skill>: the skill is visible through the Claude view the layout names.
view_ok(){
  if [ "$LAYOUT" = per-skill ]; then [ "$(readlink "$1/.claude/skills/$2")" = "../../.agents/skills/$2" ]
  else [ "$(readlink "$1/.claude/skills")" = ../.agents/skills ]; fi && [ -f "$1/.claude/skills/$2/SKILL.md" ]
}
STUBS="$(bash "$PC/scripts/install-harness.sh" --list-stubs)"

hdr "bash 3.2 (stock macOS): no bash 4+ construct in the user-facing scripts"
if bash "$PC/test/bash32-guard.sh" "$PC" >"$WORK/guard" 2>&1; then ok "bash32-guard"; else cat "$WORK/guard"; no "bash32-guard"; fi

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
chk ".gitignore ignores the local roster and model lists, not the committed roster" \
  'git -C "$F" check-ignore -q .delegation/roster.local.toml && git -C "$F" check-ignore -q .delegation/models/x.json && ! git -C "$F" check-ignore -q .delegation/roster.toml'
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

hdr "case-only clashes are refused before any write"
K="$WORK/case1"; mkfix "$K"; mkdir -p "$K/.claude/skills/Grilling"; printf -- '---\nname: grilling\n---\n' > "$K/.claude/skills/Grilling/SKILL.md"
before="$(snap "$K")"; adopt "$K"; rc=$?
chk "legacy Grilling vs payload grilling refused, both spellings named, tree unchanged" '[ "$rc" -ne 0 ] && grep -q "Grilling clashes with grilling" "$WORK/log" && [ "$(snap "$K")" = "$before" ]'
K="$WORK/case2"; mkfix "$K"; mkdir -p "$K/.claude/skills/OWN-X" "$K/.agents/skills/own-x"
printf 'x\n' > "$K/.claude/skills/OWN-X/SKILL.md"; printf 'y\n' > "$K/.agents/skills/own-x/SKILL.md"
before="$(snap "$K")"; adopt "$K"; rc=$?
chk "legacy OWN-X vs .agents/skills/own-x refused, tree unchanged" '[ "$rc" -ne 0 ] && grep -q "OWN-X and .agents/skills/own-x" "$WORK/log" && [ "$(snap "$K")" = "$before" ]'
# Non-ASCII letters fold too, and a tab inside a name is not a field separator.
K="$WORK/case3"; mkfix "$K"; mkdir -p "$K/.claude/skills/Équipe" "$K/.agents/skills/équipe"
printf 'x\n' > "$K/.claude/skills/Équipe/SKILL.md"; printf 'y\n' > "$K/.agents/skills/équipe/SKILL.md"
before="$(snap "$K")"; LC_ALL=C.UTF-8 adopt "$K"; rc=$?
chk "legacy Équipe vs .agents/skills/équipe refused, tree unchanged" '[ "$rc" -ne 0 ] && grep -q "Équipe and .agents/skills/équipe" "$WORK/log" && [ "$(snap "$K")" = "$before" ]'
K="$WORK/case4"; mkfix "$K"; tn="Release$(printf '\t')check"; mkdir -p "$K/.claude/skills/$tn" "$K/.agents/skills/release$(printf '\t')check"
printf 'x\n' > "$K/.claude/skills/$tn/SKILL.md"; printf 'y\n' > "$K/.agents/skills/release$(printf '\t')check/SKILL.md"
before="$(snap "$K")"; adopt "$K"; rc=$?
chk "legacy Release<TAB>check vs .agents/skills/release<TAB>check refused, tree unchanged" '[ "$rc" -ne 0 ] && grep -qF "$tn and .agents/skills/release" "$WORK/log" && [ "$(snap "$K")" = "$before" ]'

hdr "a linked .claude is refused before any write"
K="$WORK/linked-claude"; mkfix "$K"; mkdir -p "$K/config/claude/skills/own-y"; printf 'y\n' > "$K/config/claude/skills/own-y/SKILL.md"
ln -s config/claude "$K/.claude"
before="$(snap "$K")"; adopt "$K"; rc=$?
chk ".claude -> config/claude refused, tree and bytes unchanged" '[ "$rc" -ne 0 ] && grep -q "^  - .claude is a link" "$WORK/log" && [ "$(snap "$K")" = "$before" ]'
K="$WORK/linked-codex"; mkfix "$K"; mkdir -p "$K/config/codex"; ln -s config/codex "$K/.codex"
before="$(snap "$K")"; adopt "$K"; rc=$?
chk ".codex -> config/codex refused, tree and bytes unchanged" '[ "$rc" -ne 0 ] && grep -q "^  - .codex is a link" "$WORK/log" && [ "$(snap "$K")" = "$before" ]'

hdr "repo-owned is appended on its own line to a settings file without a final newline"
K="$WORK/settings-nl"; mkfix "$K"; mkdir -p "$K/.repo-context" "$K/.claude/skills/own-x"; printf 'x\n' > "$K/.claude/skills/own-x/SKILL.md"
printf 'upstream\thttps://example.invalid/upstream' > "$K/.repo-context/harness-settings.txt"
adopt "$K"; rc=$?
chk "exit 0" '[ "$rc" -eq 0 ]'
chk "upstream line intact" '[ "$(awk -F"\t" "\$1==\"upstream\"{print \$2}" "$K/.repo-context/harness-settings.txt")" = https://example.invalid/upstream ]'
chk "repo-owned own-x/ parses" '( . "$PC/scripts/lib/repo-owned.sh"; hp_read_repo_owned "$K/.repo-context/harness-settings.txt" && [ "${HP_REPO_OWNED[*]}" = own-x/ ] )'

hdr "wiring that was already there is left unclaimed"
K="$WORK/preexisting"; mkfix "$K"
if [ "$LAYOUT" = per-skill ]; then mkdir -p "$K/.claude/skills"; ln -s ../../.agents/skills/grilling "$K/.claude/skills/grilling"; vrow=".claude/skills/grilling"
else mkdir -p "$K/.claude"; ln -s ../.agents/skills "$K/.claude/skills"; vrow=".claude/skills"; fi
mkdir -p "$K/.agents/plugins"; cp "$F/.agents/plugins/marketplace.json" "$K/.agents/plugins/marketplace.json"
printf '\n# --- mvp-plugin (added by /mvp-plugin:adopt) ---\nscratchpad/\n**/scratchpad/*\n.serena/\n.codebase-memory/\n' > "$K/.gitignore"
adopt "$K"; rc=$?
chk "exit 0" '[ "$rc" -eq 0 ]'
chk "pre-existing view link, marketplace file and gitignore block not recorded" '! grep -q -e "^link	$vrow	" -e "^created	.agents/plugins/marketplace.json	" -e "^gitignore-block	" "$K/.harness-wiring.txt" 2>/dev/null'
adopt "$K"
chk "still unclaimed after a re-run" '! grep -q -e "^link	$vrow	" -e "^created	" -e "^gitignore-block	" "$K/.harness-wiring.txt" 2>/dev/null'

hdr "settings merge: a repo with its own hooks and enabledPlugins"
# tpl_rows <template> <label> [skip-command...]: the wiring identities of the
# template's hooks (kind<TAB>label event command), less the named commands.
tpl_rows(){ python3 - "$@" <<'PY'
import json, sys
t, label, skip = json.load(open(sys.argv[1])), sys.argv[2], set(sys.argv[3:])
for ev, groups in t.get("hooks", {}).items():
    for g in groups:
        for h in g["hooks"]:
            if h["command"] not in skip:
                print(f"settings-hook\t{label} {ev} {h['command']}")
for k, v in t.items():
    if k != "hooks":
        for sk in (v if isinstance(v, dict) else {}):
            print(f"settings-key\t{label} {k}.{sk}")
PY
}
# cmd_count <file> <command>: how many hook entries run exactly <command>.
cmd_count(){ python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(sum(h.get("command")==sys.argv[2] for gs in d.get("hooks",{}).values() for g in gs for h in g.get("hooks",[])))' "$1" "$2"; }
tcmd(){ python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(next(h["command"] for gs in d["hooks"].values() for g in gs for h in g["hooks"] if sys.argv[2] in h["command"]))' "$1" "$2"; }
CT="$PC/template/claude/settings.json"; XT="$PC/template/codex/hooks.json"
C_BDP="$(tcmd "$CT" bd-prime.sh)"; C_GUARD="$(tcmd "$CT" autopilot-branch-guard)"; C_MIRROR="$(tcmd "$CT" bead-mirror-session)"
X_GUARD="$(tcmd "$XT" autopilot-branch-guard)"; X_MIRROR="$(tcmd "$XT" bead-mirror-session)"
chk "fresh adopt records every template hook and key of the settings.json it created" \
  '[ "$(grep "^settings-[a-z]*	\.claude/settings\.json " "$F/.harness-wiring.txt" | cut -f1,2 | LC_ALL=C sort)" = "$(tpl_rows "$CT" .claude/settings.json | LC_ALL=C sort)" ]'
S="$WORK/own-settings"; mkfix "$S"; mkdir -p "$S/.claude" "$S/.codex"
OWN_C="$(C_BDP="$C_BDP" python3 -c 'import json,os; print(json.dumps({"enabledPlugins":{"mvp-plugin@mvp-harness":True,"other@m":False},"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"./my-own-check.sh"}]}],"SessionStart":[{"matcher":"","hooks":[{"type":"command","command":os.environ["C_BDP"]}]}]}},indent=2))')"
printf '%s\n' "$OWN_C" > "$S/.claude/settings.json"
printf '{\n  "hooks": {\n    "PreToolUse": [\n      {"matcher": "Bash", "hooks": [{"type": "command", "command": "./my-codex-check.sh"}]}\n    ]\n  }\n}\n' > "$S/.codex/hooks.json"
git -C "$S" add -A; git -C "$S" commit -qm own
adopt "$S"; rc=$?
SJ="$S/.claude/settings.json"; XJ="$S/.codex/hooks.json"
chk "exit 0" '[ "$rc" -eq 0 ]'
chk ".claude: guard and mirror entries added once" '[ "$(cmd_count "$SJ" "$C_GUARD")" = 1 ] && [ "$(cmd_count "$SJ" "$C_MIRROR")" = 1 ]'
chk ".claude: own hook kept, its bd-prime entry not duplicated" '[ "$(cmd_count "$SJ" ./my-own-check.sh)" = 1 ] && [ "$(cmd_count "$SJ" "$C_BDP")" = 1 ]'
chk ".claude: enabledPlugins intact" '[ "$(python3 -c "import json,sys; print(json.dumps(json.load(open(sys.argv[1]))[\"enabledPlugins\"],sort_keys=True))" "$SJ")" = "{\"mvp-plugin@mvp-harness\": true, \"other@m\": false}" ]'
chk ".codex: guard and mirror entries added once, own hook kept" '[ "$(cmd_count "$XJ" "$X_GUARD")" = 1 ] && [ "$(cmd_count "$XJ" "$X_MIRROR")" = 1 ] && [ "$(cmd_count "$XJ" ./my-codex-check.sh)" = 1 ]'
chk ".claude rows are exactly the added entries and keys (bd-prime was there)" \
  '[ "$(grep "^settings-[a-z]*	\.claude/settings\.json " "$S/.harness-wiring.txt" | cut -f1,2 | LC_ALL=C sort)" = "$(tpl_rows "$CT" .claude/settings.json "$C_BDP" | LC_ALL=C sort)" ]'
chk ".codex rows are exactly the added entries" \
  '[ "$(grep "^settings-[a-z]*	\.codex/hooks\.json " "$S/.harness-wiring.txt" | cut -f1,2 | LC_ALL=C sort)" = "$(tpl_rows "$XT" .codex/hooks.json | LC_ALL=C sort)" ]'
gfp="$(python3 -c 'import hashlib,json,sys; t=json.load(open(sys.argv[1])); g=next(g for gs in t["hooks"].values() for g in gs if g["hooks"][0]["command"]==sys.argv[2]); print(hashlib.sha256(json.dumps(g,sort_keys=True,separators=(",",":")).encode()).hexdigest())' "$CT" "$C_GUARD")"
chk "the guard row carries the fingerprint of the added entry" 'grep -qxF "settings-hook	.claude/settings.json PreToolUse $C_GUARD	$gfp" "$S/.harness-wiring.txt"'
sb="$(sha256sum "$SJ" "$XJ")"; wb="$(cat "$S/.harness-wiring.txt")"; adopt "$S"; rc=$?
chk "re-run: exit 0, both settings files and the wiring record unchanged" '[ "$rc" -eq 0 ] && [ "$(sha256sum "$SJ" "$XJ")" = "$sb" ] && [ "$(cat "$S/.harness-wiring.txt")" = "$wb" ]'

hdr "settings merge: a removed .codex/hooks.json keeps its recorded removals"
# S recorded the five .codex harness hooks it added; the repo then deletes the file.
xrows(){ grep "^settings-[a-z]*	\.codex/hooks\.json " "$S/.harness-wiring.txt" | LC_ALL=C sort; }
wb="$(xrows)"; rm "$XJ"; adopt "$S"; rc=$?
chk "exit 0, no recorded harness hook brought back, rows kept" \
  '[ "$rc" -eq 0 ] && { [ ! -e "$XJ" ] || [ "$(cmd_count "$XJ" "$X_GUARD")" = 0 ]; } && [ "$(xrows)" = "$wb" ]'
cp "$XT" "$WORK/hooks.json.tpl"; XNEW='bash "$(git rev-parse --show-toplevel)/.codex/hooks/new-x.sh"'
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["hooks"]["SessionStart"].append({"matcher":"","hooks":[{"type":"command","command":sys.argv[2]}]}); json.dump(d,open(p,"w"),indent=2)' "$XT" "$XNEW"
adopt "$S"; rc=$?
chk "a hook new in the template recreates the file with only that hook, recorded" \
  '[ "$rc" -eq 0 ] && [ "$(cmd_count "$XJ" "$XNEW")" = 1 ] && [ "$(python3 -c "import json,sys; print(sum(len(g[\"hooks\"]) for gs in json.load(open(sys.argv[1]))[\"hooks\"].values() for g in gs))" "$XJ")" = 1 ] && grep -qF "settings-hook	.codex/hooks.json SessionStart $XNEW	" "$S/.harness-wiring.txt"'
cp "$WORK/hooks.json.tpl" "$XT"
rm "$F/.codex/hooks.json"; adopt "$F"
chk "without settings rows a removed .codex/hooks.json is copied back verbatim" 'cmp -s "$F/.codex/hooks.json" "$XT"'

hdr "settings merge: a hook script counts only where it is run"
L="$WORK/launch"; mkfix "$L"; mkdir -p "$L/.claude" "$L/.codex"
C_BLOCK="$(tcmd "$CT" block-dangerous-commands)"
python3 -c 'import json,sys; print(json.dumps({"hooks":{"PreToolUse":[
  {"matcher":"Edit|Write|MultiEdit|NotebookEdit","hooks":[{"type":"command","command":"echo .claude/hooks/autopilot-branch-guard.sh"}]},
  {"matcher":"Bash","hooks":[{"type":"command","command":"bash .claude/hooks/block-dangerous-commands.sh"}]}]}},indent=2))' > "$L/.claude/settings.json"
printf '{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "./mine.sh"}]}]}}\n' > "$L/.codex/hooks.json"
printf 'user data 1\n' > "$L/.claude/settings.json.tmp"; printf 'user data 2\n' > "$L/.codex/hooks.json.tmp"
printf 'user data 3\n' > "$L/.harness-wiring.txt.tmp"
chmod 600 "$L/.claude/settings.json" "$L/.codex/hooks.json"
git -C "$L" add -A; git -C "$L" commit -qm own
adopt "$L"; rc=$?
chk "exit 0" '[ "$rc" -eq 0 ]'
chk "a mention-only entry does not stand in for the guard (guard added, mention kept)" \
  '[ "$(cmd_count "$L/.claude/settings.json" "$C_GUARD")" = 1 ] && [ "$(cmd_count "$L/.claude/settings.json" "echo .claude/hooks/autopilot-branch-guard.sh")" = 1 ]'
chk "a launcher change that runs the same script adds no duplicate" \
  '[ "$(cmd_count "$L/.claude/settings.json" "$C_BLOCK")" = 0 ] && ! grep -qF "PreToolUse $C_BLOCK" "$L/.harness-wiring.txt"'
chk "sibling .tmp files with user data survive byte-identical" \
  '[ "$(cat "$L/.claude/settings.json.tmp")" = "user data 1" ] && [ "$(cat "$L/.codex/hooks.json.tmp")" = "user data 2" ] && [ "$(cat "$L/.harness-wiring.txt.tmp")" = "user data 3" ]'
chk "the wiring record is written and not left half-named" '[ -s "$L/.harness-wiring.txt" ] && [ -z "$(find "$L" -maxdepth 1 -name ".harness-wiring.txt.??????")" ]'
chk "0600 settings files stay 0600 after the merge wrote them" \
  '[ "$(stat -c %a "$L/.claude/settings.json" "$L/.codex/hooks.json" | tr "\n" " ")" = "600 600 " ] && [ "$(cmd_count "$L/.codex/hooks.json" "$X_GUARD")" = 1 ]'
chk "no temporary file left beside them" '[ -z "$(find "$L/.claude" "$L/.codex" -maxdepth 1 -name ".*.tmp")" ]'

hdr "settings merge: explicit null hooks and ambiguous JSON are left alone"
N="$WORK/nulls"; mkfix "$N"; mkdir -p "$N/.claude" "$N/.codex"
printf '{"hooks": null, "enabledPlugins": {}}\n' > "$N/.claude/settings.json"
printf '{"hooks": {}, "hooks": {"PreToolUse": []}}\n' > "$N/.codex/hooks.json"
git -C "$N" add -A; git -C "$N" commit -qm own
xb="$(sha256sum < "$N/.codex/hooks.json")"; adopt "$N"; rc=$?
chk "explicit \"hooks\": null kept null, with the manual-merge warning, no hook rows" \
  '[ "$rc" -eq 0 ] && [ "$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))[\"hooks\"])" "$N/.claude/settings.json")" = None ] && grep -q "\"hooks\" is not an object" "$WORK/log" && ! grep -q "^settings-hook	\.claude/" "$N/.harness-wiring.txt"'
chk "duplicate members: bytes kept, manual-merge warning" \
  '[ "$(sha256sum < "$N/.codex/hooks.json")" = "$xb" ] && grep -q "\.codex/hooks\.json: not a JSON object" "$WORK/log"'
printf '{"limit": NaN}\n' > "$N/.claude/settings.json"; cb="$(sha256sum < "$N/.claude/settings.json")"; adopt "$N"
chk "NaN: bytes kept, manual-merge warning" \
  '[ "$(sha256sum < "$N/.claude/settings.json")" = "$cb" ] && grep -q "\.claude/settings\.json: not a JSON object" "$WORK/log"'

hdr "record and config writes: no empty record on a failed read, umask and links respected"
# sol-U12-2: a wiring rewrite whose read fails must not publish an empty record.
R="$WORK/wiring-ro"; mkfix "$R"; adopt "$R"; rb="$(cat "$R/.harness-wiring.txt")"
rm "$R/.agents/plugins/marketplace.json"; chmod 000 "$R/.harness-wiring.txt"; adopt "$R"; chmod 644 "$R/.harness-wiring.txt"
chk "an unreadable record is not replaced by an empty one" '[ -n "$rb" ] && [ "$(cat "$R/.harness-wiring.txt")" = "$rb" ]'
U="$WORK/umask"; mkfix "$U"; ( umask 077; adopt "$U" )
chk "a new record follows the umask (077 -> 600)" '[ "$(stat -c %a "$U/.harness-wiring.txt")" = 600 ]'
# A linked .beads/config.yaml is left to whatever it points at (bd stubbed out).
Y="$WORK/linked-yaml"; mkfix "$Y"; mkdir -p "$Y/.beads" "$WORK/bdstub"; : > "$Y/.beads/metadata.json"
# The stub writes through the link the way bd config set does, so the test sees it.
printf '#!/bin/sh\n[ "$1 $2" = "config set" ] && printf "%%s: %%s\\n" "$3" "$4" >> .beads/config.yaml\nexit 0\n' > "$WORK/bdstub/bd"; chmod +x "$WORK/bdstub/bd"
printf 'shared: true\n' > "$WORK/shared-config.yaml"; ln -s ../../shared-config.yaml "$Y/.beads/config.yaml"
git -C "$Y" add -A; git -C "$Y" commit -qm beads
( PATH="$WORK/bdstub:$PATH"; adopt "$Y" ); rc=$?
chk "a linked beads config is left as-is, with a warning and no sync.remote claim" \
  '[ "$rc" -eq 0 ] && [ "$(cat "$WORK/shared-config.yaml")" = "shared: true" ] && [ -L "$Y/.beads/config.yaml" ] && grep -q "config.yaml is a link" "$WORK/log" && ! grep -q "beads sync.remote ->" "$WORK/log"'

# --- U14: doctor ------------------------------------------------------------------
# The doctor runs read-only against each fixture, with HOME at a fixture (no
# ~/.claude of this machine) and the plugin copy's template manifest regenerated,
# so a clean adopt stamps exactly the payload's bytes.
regen(){ local T="$PC/template"; { printf '# m\n'; find "$T" -type f ! -name harness-manifest.txt | LC_ALL=C sort \
  | while IFS= read -r f; do printf '%s\t%s\n' "${f#"$T"/}" "$(sha256sum < "$f" | cut -d' ' -f1)"; done; } > "$T/harness-manifest.txt"; }
DHOME="$WORK/doctor-home"; mkdir -p "$DHOME"
doc(){ HOME="$DHOME" CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="$1" bash "$PC/scripts/doctor.sh" >"$WORK/dlog" 2>&1; }
has(){ grep -qF -- "$1" "$WORK/dlog"; }
# fullsnap <dir>: every path, type, link target, mode and file hash, .git included.
fullsnap(){ (cd "$1" && find . -printf '%p %y %l %m\n' | LC_ALL=C sort; find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum); }
# writes <dir> <cmd...>: run <cmd> while inotify watches every directory under
# <dir> (.git included, no link followed) for create, delete, modify, move,
# attribute change and close-after-write; print the event count, or
# "unavailable" (Linux only; the command runs either way). Events go to stderr.
writes(){ python3 -I - "$@" <<'PY'
import ctypes, os, select, subprocess, sys
MASK = 0x2 | 0x4 | 0x8 | 0x40 | 0x80 | 0x100 | 0x200
names = {}
try:
    libc = ctypes.CDLL(None, use_errno=True)
    fd = libc.inotify_init1(os.O_NONBLOCK)
    ok = fd >= 0
    for top, _, _ in os.walk(sys.argv[1], followlinks=False):
        wd = libc.inotify_add_watch(fd, top.encode(), MASK) if ok else -1
        ok = wd >= 0
        names[wd] = top
except (AttributeError, OSError):
    ok = False
subprocess.run(sys.argv[2:])
if not ok:
    print("unavailable"); sys.exit(0)
n = 0
while select.select([fd], [], [], 0.2)[0]:
    try:
        buf = os.read(fd, 65536)
    except BlockingIOError:
        break
    i = 0
    while i < len(buf):
        wd = int.from_bytes(buf[i:i + 4], "little", signed=True); mask = int.from_bytes(buf[i + 4:i + 8], "little")
        ln = int.from_bytes(buf[i + 12:i + 16], "little")
        if mask & MASK:
            n += 1
            print(f"event {mask:#x} {names.get(wd, '?')}/{buf[i + 16:i + 16 + ln].rstrip(bytes(1)).decode(errors='replace')}", file=sys.stderr)
        i += 16 + ln
print(n)
PY
}
# docw <fix>: doc under writes; $seen holds the event count, the status is doctor's.
docw(){ seen="$(writes "$1" bash -c 'HOME="$1" CLAUDE_PLUGIN_ROOT="$2" CLAUDE_PROJECT_DIR="$3" bash "$2/scripts/doctor.sh" >"$4" 2>&1; echo $? >"$4.rc"' _ "$DHOME" "$PC" "$1" "$WORK/dlog" 2>"$WORK/wlog")"
  return "$(cat "$WORK/dlog.rc")"; }
# no_writes <label>: the event count of the last docw is zero (or a SKIP without inotify).
no_writes(){ if [ "$seen" = unavailable ]; then printf '  SKIP  inotify unavailable (%s)\n' "$1"
  else chk "$1 (inotify: $seen write events)" '[ "$seen" = 0 ]'; fi; }
# own_skill <fix> <name> <body-line>: a repo-owned skill, visible in the Claude view.
own_skill(){ mkdir -p "$1/.agents/skills/$2"; printf -- '---\nname: %s\ndescription: Use when testing the doctor.\n---\n\n%s\n' "$2" "$3" > "$1/.agents/skills/$2/SKILL.md"
  printf 'repo-owned\t%s/\n' "$2" >> "$1/.repo-context/harness-settings.txt"
  if [ "$LAYOUT" = per-skill ]; then ln -s "../../.agents/skills/$2" "$1/.claude/skills/$2"; fi; }
hs_in(){ CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="$1" bash "$PC/scripts/install-harness.sh" "${@:2}" >"$WORK/log" 2>&1; }
regen
HAVE_YAML=0; python3 -c 'import yaml' 2>/dev/null && HAVE_YAML=1

hdr "doctor: a clean adopt exits 0 and writes nothing"
DR="$WORK/doctor"; mkfix "$DR"; adopt "$DR"
before="$(fullsnap "$DR")"; docw "$DR"; rc=$?
chk "clean fixture: exit 0, no FAIL, no edited file" '[ "$rc" -eq 0 ] && ! grep -q "  FAIL  " "$WORK/dlog" && ! has "edited:"'
# Every stamp row is hashed but the merged settings file (the wiring record's).
nstamp="$(awk -F'\t' 'NF == 2 && $1 !~ /^#/ && $1 != "claude/settings.json"' "$DR/.harness-manifest.txt" | wc -l)"
chk "every stamped file hashed and matching (exactly $nstamp)" 'has "PASS  $nstamp stamped file(s) match the stamp"'
chk "the Claude view matches skill-layout.txt ($LAYOUT)" 'has "PASS  Claude view:"'
chk "doctor wrote nothing in the fixture (.git included)" '[ "$(fullsnap "$DR")" = "$before" ]'
no_writes "doctor made no transient write in the fixture (.git included)"
if [ "$HAVE_YAML" -eq 1 ]; then chk "skill pointers checked and resolving" 'has "PASS  skill pointers in .agents/skills resolve"'; else printf '  SKIP  no PyYAML (skill pointers)\n'; fi

hdr "doctor: the delegation roster (missing WARN with the fix, invalid FAIL)"
doc "$DR"; rc=$?
chk "no roster: WARN naming the fix, exit 0" '[ "$rc" -eq 0 ] && has "WARN  no committed delegation roster" && has "roster.example.toml"'
# The doctor judges with its plugin's shipped models.py, which only a publish
# refreshes. These cases run against a scratch plugin whose template carries the
# current one: the workshop's copy when this plugin sits in a workshop, else the
# template's own. The stale-template outcome has its own plugin below.
WS="$(git -C "$SRC" rev-parse --show-superproject-working-tree 2>/dev/null)"
CUR="$WS/.agents/skills/delegation/scripts/models.py"
[ -n "$WS" ] && [ -f "$CUR" ] || CUR="$PC/template/agents/skills/delegation/scripts/models.py"
PCR="$WORK/plugin-roster"; cp -r "$PC" "$PCR"
cp "$CUR" "$PCR/template/agents/skills/delegation/scripts/models.py"
docr(){ HOME="$DHOME" CLAUDE_PLUGIN_ROOT="${2:-$PCR}" CLAUDE_PROJECT_DIR="$1" bash "${2:-$PCR}/scripts/doctor.sh" >"$WORK/dlog" 2>&1; }
ROW='[roles.implementer]\nvendor = "t3"\nmodel = "m"\n'
RD="$DR/.delegation"
# roster <committed> [<local>]: printf formats for the two files; empty writes none.
roster(){ rm -rf -- "$RD"; mkdir -p "$RD"
  if [ -n "$1" ]; then printf "$1" > "$RD/roster.toml"; fi
  if [ -n "${2:-}" ]; then printf "$2" > "$RD/roster.local.toml"; fi; }
chk "the current models.py supports roster --shape" 'grep -q -- "--shape" "$CUR"'
roster "$ROW"; docr "$DR"; rc=$?
chk "valid roster: PASS, exit 0" '[ "$rc" -eq 0 ] && has "PASS  delegation roster valid"'
roster "${ROW}api_key = \"x\"\n"; docr "$DR"; rc=$?
chk "credential in the roster: FAIL naming it, exit 1" '[ "$rc" -eq 1 ] && has "FAIL  delegation roster: " && has "credential-like key"'
roster "$ROW" "same_family_review = \"yes\"\n$ROW"; docr "$DR"; rc=$?
chk "invalid local override: FAIL, exit 1" '[ "$rc" -eq 1 ] && has "same_family_review must be"'
roster "" "$ROW"; docr "$DR"; rc=$?
chk "local override alone: the missing-roster WARN, no PASS" '[ "$rc" -eq 0 ] && has "WARN  no committed delegation roster (.delegation/roster.local.toml alone is not one)" && ! has "PASS  delegation roster"'
roster '[roles.implementer]\nvendor = "t3"\nmodel = false\n' "$ROW"; docr "$DR"; rc=$?
chk "broken committed roster behind a valid local one: FAIL, exit 1" '[ "$rc" -eq 1 ] && has "FAIL  delegation roster: implementer (in .delegation/roster.toml): FAIL: "'
roster ""; mkdir "$RD/roster.toml"; docr "$DR"; rc=$?
chk "roster.toml a directory: FAIL naming it, exit 1" '[ "$rc" -eq 1 ] && has "FAIL  delegation roster: .delegation/roster.toml is not a regular file"'
roster '[roles.x]\nvendor = "\377"\n'; docr "$DR"; rc=$?
chk "non-UTF-8 roster: FAIL naming it, exit 1, no traceback" '[ "$rc" -eq 1 ] && has "is not valid UTF-8" && ! has "Traceback"'
roster '[roles."bad:role"]\nvendor = "t3"\nmodel = "m"\n'; docr "$DR"; rc=$?
chk "a role name holding a colon: FAIL, not INCOMPLETE, exit 1" '[ "$rc" -eq 1 ] && has "FAIL  delegation roster: bad:role: FAIL: " && ! has "INCOMPLETE"'
if [ "$(id -u)" -ne 0 ]; then
  roster "$ROW"; chmod 000 "$RD"; docr "$DR"; rc=$?; chmod 755 "$RD"
  chk "an unsearchable .delegation: FAIL naming it, not the missing WARN, exit 1" '[ "$rc" -eq 1 ] && has "FAIL  delegation roster: .delegation cannot be inspected" && ! has "no committed delegation roster"'
else printf '  SKIP  unsearchable .delegation (running as root)\n'; fi
rm -rf -- "$RD"; mkdir -p "$WORK/roster-elsewhere"; ln -s "$WORK/roster-elsewhere" "$RD"; docr "$DR"; rc=$?
chk ".delegation a link with no roster in it: FAIL naming the link, exit 1" '[ "$rc" -eq 1 ] && has "FAIL  .delegation/roster.toml is reached through the link .delegation "'
rm -f -- "$RD"
# A plugin build from before `roster --shape`: INCOMPLETE, never PASS or FAIL.
PCS="$WORK/plugin-stale"; cp -r "$PC" "$PCS"
printf 'import sys\nsys.exit("models.py: error: unrecognized arguments: --shape")\n' > "$PCS/template/agents/skills/delegation/scripts/models.py"
roster "$ROW"; docr "$DR" "$PCS"; rc=$?
chk "stale template models.py: INCOMPLETE, exit 3" '[ "$rc" -eq 3 ] && has "INCOMPLETE  delegation roster not validated: models.py roster --shape exited 1"'
# No python3 on PATH, roster present: the roster is among the skipped checks.
NOPY="$WORK/nopy"; mkdir -p "$NOPY"
IFS=: read -r -a pdirs <<< "$PATH"
for d in "${pdirs[@]}"; do for f in "$d"/*; do
  n="${f##*/}"; case "$n" in python*) continue ;; esac
  if [ -x "$f" ] && [ ! -e "$NOPY/$n" ]; then ln -s "$f" "$NOPY/$n"; fi
done; done
( PATH="$NOPY"; docr "$DR" ); rc=$?
chk "no python3, roster present: INCOMPLETE lists the roster, exit 3" '[ "$rc" -eq 3 ] && grep -q "^#### INCOMPLETE: .*delegation roster" "$WORK/dlog"'
rm -rf -- "$RD"

hdr "doctor: deleted, edited, conflicted and tombstoned files"
rm "$DR/.codex/rules/default.rules"; doc "$DR"; rc=$?
chk "a deleted stamped file fails, naming its path" '[ "$rc" -ne 0 ] && has "FAIL  missing: .codex/rules/default.rules"'
cp -p "$PC/template/codex/rules/default.rules" "$DR/.codex/rules/default.rules"
echo "LOCAL-DOCTOR" >> "$DR/.agents/skills/grilling/SKILL.md"; : > "$DR/.agents/skills/grilling/SKILL.md.template-new"; doc "$DR"; rc=$?
chk "an edited shipped file is listed (a WARN, exit 0)" '[ "$rc" -eq 0 ] && has "WARN  edited: .agents/skills/grilling/SKILL.md"'
chk "its .template-new leftover is listed" 'has "unresolved update conflict: .agents/skills/grilling/SKILL.md.template-new"'
cp -p "$PC/template/agents/skills/grilling/SKILL.md" "$DR/.agents/skills/grilling/SKILL.md"; rm "$DR/.agents/skills/grilling/SKILL.md.template-new"
mv "$DR/.agents/skills/teach" "$WORK/teach.keep"; doc "$DR"; rc=$?
chk "control: an untombstoned removed skill fails as missing" '[ "$rc" -ne 0 ] && has "FAIL  missing: .agents/skills/teach/SKILL.md"'
printf 'teach\n' > "$DR/.harness-retired.txt"; doc "$DR"; rc=$?
# (Shipped text that still calls /teach is a broken pointer, which is right: only a
# fork's Replaces line redirects it.)
chk "a tombstoned skill is reported retired, not missing" 'has "INFO  retired: teach" && ! has "missing: .agents/skills/teach"'
rm "$DR/.harness-retired.txt"; mv "$WORK/teach.keep" "$DR/.agents/skills/teach"

hdr "doctor: repo-owned collision, Claude view, wiring, DUPLICATE"
cp -p "$DR/.repo-context/harness-settings.txt" "$WORK/settings.keep"
printf 'repo-owned\tgrilling/\n' >> "$DR/.repo-context/harness-settings.txt"; doc "$DR"; rc=$?
chk "a repo-owned name colliding with a stamped unit fails" '[ "$rc" -ne 0 ] && has "FAIL  collision: repo-owned grilling (.repo-context/harness-settings.txt) is the stamped unit .agents/skills/grilling"'
cp -p "$WORK/settings.keep" "$DR/.repo-context/harness-settings.txt"
if [ "$LAYOUT" = per-skill ]; then rm "$DR/.claude/skills/grilling"; vwant="FAIL  Claude view: .claude/skills/grilling missing"
else rm "$DR/.claude/skills"; mkdir "$DR/.claude/skills"; vwant="FAIL  Claude view: .claude/skills is a real directory"; fi
doc "$DR"; rc=$?
chk "a Claude view that differs from skill-layout.txt fails" '[ "$rc" -ne 0 ] && has "$vwant"'
if [ "$LAYOUT" = per-skill ]; then ln -s ../../.agents/skills/grilling "$DR/.claude/skills/grilling"; else rmdir "$DR/.claude/skills"; ln -s ../.agents/skills "$DR/.claude/skills"; fi
mv "$DR/.agents/plugins/marketplace.json" "$WORK/market.keep"; doc "$DR"
chk "a recorded created file that is gone is reported" 'has "WARN  wiring: .agents/plugins/marketplace.json (written by the installer) is gone"'
mv "$WORK/market.keep" "$DR/.agents/plugins/marketplace.json"
mkdir -p "$DHOME/.claude/skills/Grilling"; doc "$DR"
chk "a ~/.claude/skills name shadowing a repo skill warns DUPLICATE, this machine only" 'has "WARN  DUPLICATE: ~/.claude/skills/Grilling shadows" && has "(this machine only)"'
rmdir "$DHOME/.claude/skills/Grilling"

hdr "doctor: the bead mirror's workflow and local state"
mkdir -p "$DR/.github/workflows"; WF="$DR/.github/workflows/bead-reference-check.yml"
python3 -I -B "$PC/template/claude/hooks/bead-mirror.py" print-check > "$WF"; doc "$DR"; rc=$?
chk "a workflow equal to the command's copy passes" '[ "$rc" -eq 0 ] && has "PASS  bead mirror: .github/workflows/bead-reference-check.yml matches"'
echo "# local edit" >> "$WF"; doc "$DR"; rc=$?
chk "a drifted workflow is flagged" '[ "$rc" -ne 0 ] && has "FAIL  drifted: .github/workflows/bead-reference-check.yml"'
rm "$WF"; rmdir "$DR/.github/workflows" "$DR/.github"
MD="$DR/.git/bead-mirror"; mkdir -p "$MD"; printf '{}\n' > "$MD/switch.json"
printf '{"started": "2000-01-01T00:00:00Z", "outcome": "failed", "exit": 5}\n' > "$MD/background.json"
printf '{"holds": {"app-1": {"kind": "screen", "reason": "x", "since": "2000-01-01T00:00:00Z"}}}\n' > "$MD/state.json"
before="$(fullsnap "$DR")"; docw "$DR"
chk "a failing, stale and held mirror is reported from its local state" 'has "WARN  bead mirror failing: the last background run ended failed (exit 5)" && has "WARN  bead mirror stale:" && has "WARN  bead mirror held: 1 bead(s) held: app-1 (screen)" && has "read from $MD/"'
chk "reading the mirror state wrote nothing (.git included)" '[ "$(fullsnap "$DR")" = "$before" ]'
no_writes "reading the mirror state made no transient write (.git included)"
printf '{"started": "%s", "outcome": "done"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$MD/background.json"; printf '{"holds": {}}\n' > "$MD/state.json"; doc "$DR"
chk "a recent, finished, unheld mirror passes" 'has "PASS  bead mirror: last run finished, recent, nothing held"'
rm "$MD/switch.json" "$MD/background.json" "$MD/state.json"; rmdir "$MD"

hdr "doctor: routes.md Replaces lines and broken callers"
own_skill "$DR" own-ok 'Nothing to call.'
Z="$(printf '%064d' 0)"; RT="$DR/.agents/skills/mvp-mode/routes.md"; cp -p "$RT" "$WORK/routes.keep"
printf -- '- Replaces `gone-skill` with `own-ok` (baseline %s)\n- Replaces `grilling` with `own-ok` (baseline %s)\n' "$Z" "$Z" >> "$RT"
n_stale="$(grep -n 'gone-skill' "$RT" | cut -d: -f1)"; n_drift="$(grep -n '`grilling` with' "$RT" | cut -d: -f1)"
doc "$DR"
chk "a stale Replaces line (old unit not stamped) is reported with file:line" 'has "WARN  stale mapping .agents/skills/mvp-mode/routes.md:$n_stale: \`gone-skill\`"'
chk "a Replaces line whose baseline differs from the stamp digest is reported as drift" 'has "WARN  drift .agents/skills/mvp-mode/routes.md:$n_drift: \`grilling\` changed upstream"'
printf -- '- Replaces `teach` with `no-such-new` (baseline %s)\n' "$Z" >> "$RT"; doc "$DR"; rc=$?
chk "a Replaces line whose new unit is missing fails" '[ "$rc" -ne 0 ] && has "but no-such-new is not installed"'
cp -p "$WORK/routes.keep" "$RT"
own_skill "$DR" own-dead 'Then run `/no-such-skill` now.'
doc "$DR"; rc=$?
if [ "$HAVE_YAML" -eq 1 ]; then
  chk "a dead /x in a repo skill fails naming file:line" '[ "$rc" -ne 0 ] && has "FAIL  broken pointer: dead slash pointer /no-such-skill at .agents/skills/own-dead/SKILL.md:6"'
else printf '  SKIP  no PyYAML (dead /x)\n'; fi

hdr "doctor: drift against the baseline after fork, then update (from U13)"
K="$WORK/doctor-fork"; mkfix "$K"; adopt "$K"
hs_in "$K" fork grilling as my-grill; frc=$?
doc "$K"; rc=$?
chk "after the fork: exit 0, grilling retired, no drift yet" '[ "$frc" -eq 0 ] && [ "$rc" -eq 0 ] && has "INFO  retired: grilling" && ! has "drift "'
cp -rp "$PC/template/agents/skills/grilling" "$WORK/grilling.tpl"
echo "UPSTREAM-AFTER-FORK" >> "$PC/template/agents/skills/grilling/SKILL.md"; regen
hs_in "$K" --update; urc=$?
doc "$K"
chk "a release that changes the replaced unit: drift reported against the fork's baseline" '[ "$urc" -eq 0 ] && has "WARN  drift .agents/skills/mvp-mode/routes.md:" && has "\`grilling\` changed upstream since the fork" && ! has "missing: .agents/skills/grilling"'
mv "$PC/template/agents/skills/grilling" "$WORK/grilling.changed"; regen
hs_in "$K" --update; urc=$?
doc "$K"
chk "a release that drops the replaced unit: the mapping is reported stale" '[ "$urc" -eq 0 ] && has "WARN  stale mapping .agents/skills/mvp-mode/routes.md:" && has "\`grilling\` is no longer in the stamp"'
mv "$WORK/grilling.tpl" "$PC/template/agents/skills/grilling"; regen

hdr "doctor: a release renames a skill a repo-owned unit calls (from U13)"
N="$WORK/doctor-rename"; mkfix "$N"; adopt "$N"
own_skill "$N" own-caller 'First run `/teach` on it.'
mv "$PC/template/agents/skills/teach" "$PC/template/agents/skills/teach-next"
sed -i 's/^name: teach$/name: teach-next/' "$PC/template/agents/skills/teach-next/SKILL.md"; regen
hs_in "$N" --update; urc=$?
doc "$N"; rc=$?
if [ "$HAVE_YAML" -eq 1 ]; then
  chk "the repo-owned caller of the renamed skill is named file:line" '[ "$urc" -eq 0 ] && [ "$rc" -ne 0 ] && has "FAIL  broken pointer: dead slash pointer /teach at .agents/skills/own-caller/SKILL.md:6"'
else printf '  SKIP  no PyYAML (renamed callee)\n'; fi
sed -i 's/^name: teach-next$/name: teach/' "$PC/template/agents/skills/teach-next/SKILL.md"
mv "$PC/template/agents/skills/teach-next" "$PC/template/agents/skills/teach"; regen

# --- U14 round 2 (sol-U14): isolation, containment, workflow oracle, exit codes, Replaces as the catalog reads it
D2="$WORK/doctor2"; mkfix "$D2"; adopt "$D2"

hdr "doctor: no repository code runs and no bytecode is written (from the target's own directory)"
printf 'import os\nopen(os.path.join(os.environ["HOME"], "yaml-ran"), "w").close()\n' > "$D2/yaml.py"
( cd "$D2" && unset PYTHONDONTWRITEBYTECODE && doc "$D2" ); rc=$?
chk "a repo-root yaml.py is never imported (no marker under HOME)" '[ ! -e "$DHOME/yaml-ran" ]'
chk "no __pycache__ anywhere in the target" '[ -z "$(find "$D2" -name __pycache__ -print -quit)" ]'
if [ "$HAVE_YAML" -eq 1 ]; then chk "the installed PyYAML is still found: exit 0, pointers checked" '[ "$rc" -eq 0 ] && has "PASS  skill pointers in .agents/skills resolve"'; fi
rm -f "$D2/yaml.py" "$DHOME/yaml-ran"

hdr "doctor: nothing is read through a link that leaves the repo"
GS="$D2/.agents/skills/grilling/SKILL.md"; cp -p "$GS" "$WORK/grilling.real"
{ cat "$WORK/grilling.real"; printf '\nThen run `/sibling-planted-caller` now.\n'; } > "$WORK/sibling-grilling.md"; rm "$GS"; ln -s "$WORK/sibling-grilling.md" "$GS"
CS="$D2/.claude/settings.json"; cp -p "$CS" "$WORK/settings.real"
printf '{"planted": "/home/planted-unportable"}\n' > "$WORK/sibling-settings.json"; rm "$CS"; ln -s "$WORK/sibling-settings.json" "$CS"
RM="$D2/.repo-context/repo-map.md"; cp -p "$RM" "$WORK/repomap.real"; printf 'planted overlay\n' > "$WORK/sibling-map.md"; rm "$RM"; ln -s "$WORK/sibling-map.md" "$RM"
doc "$D2"; rc=$?
chk "the linked stamped skill file fails, named" '[ "$rc" -eq 1 ] && has "FAIL  .agents/skills/grilling/SKILL.md: reached through the link .agents/skills/grilling/SKILL.md"'
if [ "$HAVE_YAML" -eq 1 ]; then
  chk "the catalog names the linked entry and never reads it" 'has "linked entry .agents/skills/grilling/SKILL.md" && ! has "sibling-planted-caller"'
fi
chk "the linked settings file fails, named, and is never read" 'has "FAIL  .claude/settings.json is reached through the link .claude/settings.json" && ! has "machine-local absolute path" && ! has "paths are portable" && ! has "lacks extraKnownMarketplaces"'
chk "a linked overlay file fails, named" 'has "FAIL  .repo-context/repo-map.md is reached through the link"'
rm "$GS" "$CS" "$RM"; cp -p "$WORK/grilling.real" "$GS"; cp -p "$WORK/settings.real" "$CS"; cp -p "$WORK/repomap.real" "$RM"
doc "$D2"; rc=$?
chk "control: restored, exit 0" '[ "$rc" -eq 0 ]'

hdr "doctor: the workflow is compared only through an installed command equal to the plugin's"
mkdir -p "$D2/.github/workflows"; WF2="$D2/.github/workflows/bead-reference-check.yml"
python3 -I -B "$PC/template/claude/hooks/bead-mirror.py" print-check > "$WF2"
git -C "$D2" add .github; git -C "$D2" commit -qm workflow
MC="$D2/.claude/hooks/bead-mirror.py"; cp -p "$MC" "$WORK/mirror.real"
sed -i '0,/^"""/s//"""local edit: renders another workflow\n/' "$MC"
doc "$D2"; rc=$?
chk "an edited installed command: no 'matches', the comparison incomplete, exit 3" '[ "$rc" -eq 3 ] && ! has "matches the command" && has "installed bead-mirror.py differs from the plugin" && has "#### INCOMPLETE: workflow comparison did not run"'
cp -p "$WORK/mirror.real" "$MC"
mv "$PC/template/claude/hooks/bead-mirror.py" "$WORK/mirror.tpl"; doc "$D2"; rc=$?
chk "a present workflow with the plugin's renderer unavailable: exit 3, INCOMPLETE" '[ "$rc" -eq 3 ] && has "INCOMPLETE  bead mirror: cannot compare" && has "#### INCOMPLETE: workflow comparison did not run"'
mv "$WORK/mirror.tpl" "$PC/template/claude/hooks/bead-mirror.py"
git -C "$D2" rm -q .github/workflows/bead-reference-check.yml; git -C "$D2" commit -qm 'drop workflow'

hdr "doctor: exit codes (an empty stamp or bad wiring row fails; a check that cannot run is 3)"
ST="$D2/.harness-manifest.txt"; cp -p "$ST" "$WORK/stamp.real"; printf '# comments only\n' > "$ST"; doc "$D2"; rc=$?
chk "a comment-only stamp exits 1" '[ "$rc" -eq 1 ] && has "FAIL  .harness-manifest.txt holds no"'
cp -p "$WORK/stamp.real" "$ST"
WR="$D2/.harness-wiring.txt"; cp -p "$WR" "$WORK/wiring.real"; printf 'bogus\tx\ty\n' >> "$WR"; nb="$(wc -l < "$WR")"; doc "$D2"; rc=$?
chk "an unknown-kind wiring row exits 1, naming the line" '[ "$rc" -eq 1 ] && has "FAIL  .harness-wiring.txt:$nb: unknown wiring kind"'
cp -p "$WORK/wiring.real" "$WR"; printf 'link\tonly-two\n' >> "$WR"; nb="$(wc -l < "$WR")"; doc "$D2"; rc=$?
chk "a malformed wiring row exits 1, naming the line" '[ "$rc" -eq 1 ] && has "FAIL  .harness-wiring.txt:$nb: malformed row"'
cp -p "$WORK/wiring.real" "$WR"
REALPY="$(command -v python3)"; mkdir -p "$WORK/noyaml"; printf '#!/bin/sh\nexec %s -S "$@"\n' "$REALPY" > "$WORK/noyaml/python3"; chmod +x "$WORK/noyaml/python3"
( PATH="$WORK/noyaml:$PATH"; doc "$D2" ); rc=$?
chk "no PyYAML (a shim): exit 3 with the INCOMPLETE line" '[ "$rc" -eq 3 ] && has "INCOMPLETE  skill pointers not checked" && has "#### INCOMPLETE: skill pointers did not run"'
doc "$D2"; rc=$?
chk "control: no workflow, every check ran: exit 0, no INCOMPLETE" '[ "$rc" -eq 0 ] && ! has "INCOMPLETE"'

if [ "$HAVE_YAML" -eq 1 ]; then
hdr "doctor: Replaces lines as the catalog parses and resolves them"
mkdir -p "$D2/.agents/skills/repo-alias"
printf -- '---\nname: repo-declared\ndescription: Use when testing the doctor.\n---\n\nNothing to call.\n' > "$D2/.agents/skills/repo-alias/SKILL.md"
printf 'repo-owned\trepo-alias/\n' >> "$D2/.repo-context/harness-settings.txt"
if [ "$LAYOUT" = per-skill ]; then ln -s ../../.agents/skills/repo-alias "$D2/.claude/skills/repo-alias"; fi
G="$(grep '^agents/skills/grilling/' "$ST" | LC_ALL=C sort | sha256sum | cut -d' ' -f1)"
RT2="$D2/.agents/skills/mvp-mode/routes.md"; cp -p "$RT2" "$WORK/routes2.real"
{ cat "$WORK/routes2.real"; printf -- '- Replaces `grilling` with `repo-declared` (baseline %s)\n' "$G"; } > "$RT2"; doc "$D2"; rc=$?
chk "a bare operand naming a skill by its declared name in another folder passes" '[ "$rc" -eq 0 ] && ! has "not installed" && ! has "drift "'
{ cat "$WORK/routes2.real"; printf -- '- Replaces `grilling` with `repo-declared` (baseline %s)\n' "$Z"; } > "$RT2"; doc "$D2"; rcA=$?; cp "$WORK/dlog" "$WORK/dlogA"
{ cat "$WORK/routes2.real"; printf -- '- Replaces `.agents/skills/grilling/SKILL.md` with `repo-alias/SKILL.md` (baseline %s)\n' "$Z"; } > "$RT2"; doc "$D2"; rcB=$?
chk "both operand spellings of one mapping give the same result (drift, exit 0)" '[ "$rcA" -eq 0 ] && [ "$rcB" -eq 0 ] && grep -qF "WARN  drift .agents/skills/mvp-mode/routes.md:" "$WORK/dlogA" && has "WARN  drift .agents/skills/mvp-mode/routes.md:" && ! has "not installed" && ! grep -qF "not installed" "$WORK/dlogA"'
{ cat "$WORK/routes2.real"; printf -- '\n```text\n- Replaces `teach` with `no-such-fenced` (baseline %s)\n```\n' "$Z"; } > "$RT2"; doc "$D2"; rc=$?
chk "a fenced example Replaces line is ignored" '[ "$rc" -eq 0 ] && ! has "no-such-fenced"'
cp -p "$WORK/routes2.real" "$RT2"
fi

# --- U14 round 3 (sol-U14-2): no inherited search path, no read through a link, no dropped failure
hdr "doctor: an inherited PYTHONPATH never puts the target on the import path"
printf 'import os\nopen(os.path.join(os.environ["HOME"], "yaml-ran"), "w").close()\n' > "$D2/yaml.py"
for pp in . "$D2" ""; do
  ( cd "$D2" && unset PYTHONDONTWRITEBYTECODE && if [ -n "$pp" ]; then export PYTHONPATH="$pp"; else unset PYTHONPATH; fi && doc "$D2" ); rc=$?
  chk "PYTHONPATH=${pp:-<unset>}: yaml.py never runs (no marker), no __pycache__" '[ ! -e "$DHOME/yaml-ran" ] && [ -z "$(find "$D2" -name __pycache__ -print -quit)" ]'
  if [ "$HAVE_YAML" -eq 1 ]; then chk "PYTHONPATH=${pp:-<unset>}: exit 0, pointers checked" '[ "$rc" -eq 0 ] && has "PASS  skill pointers in .agents/skills resolve"'; fi
  rm -f "$DHOME/yaml-ran"
done
rm -f "$D2/yaml.py"

hdr "a linked .gitmodules is never parsed: adopt, update, fork and --remove refuse; doctor fails"
D3="$WORK/doctor3"; mkfix "$D3"; adopt "$D3"
printf '[submodule "x"]\n\tpath = vendor/x\n' > "$WORK/sibling-gitmodules"; ln -s "$WORK/sibling-gitmodules" "$D3/.gitmodules"
before="$(snap "$D3")"
for mode in "" "--update" "fork grilling as gm-grill" "--remove"; do
  # shellcheck disable=SC2086
  hs_in "$D3" $mode; rc=$?
  chk "linked .gitmodules: ${mode:-adopt} refused, nothing written" '[ "$rc" -ne 0 ] && grep -q workshop "$WORK/log" && [ "$(snap "$D3")" = "$before" ]'
done
hs_in "$D3" --update
chk "the install refusal names the link" 'grep -qF "$D3/.gitmodules is a link (-> $WORK/sibling-gitmodules)" "$WORK/log"'
for mode in "fork grilling as gm-grill" "--remove"; do
  # shellcheck disable=SC2086
  hs_in "$D3" $mode
  chk "the ${mode%% *} refusal names the link" 'grep -qF "$D3/.gitmodules is a link (-> $WORK/sibling-gitmodules)" "$WORK/log"'
done
doc "$D3"; rc=$?
chk "doctor: a FAIL naming the link, not the workshop skip (exit 1)" '[ "$rc" -eq 1 ] && has "FAIL  .gitmodules is a link (-> $WORK/sibling-gitmodules)" && ! has "SKIP"'
mkdir -p "$D3/mvp-harness"; : > "$D3/mvp-harness/.git"   # a second workshop marker beside the link
for mode in "" "--update" "fork grilling as gm-grill" "--remove"; do
  # shellcheck disable=SC2086
  hs_in "$D3" $mode
  chk "a second marker: ${mode:-adopt} still names the link" 'grep -qF "$D3/.gitmodules is a link (-> $WORK/sibling-gitmodules)" "$WORK/log"'
done
doc "$D3"; rc=$?
chk "a second marker: doctor still fails naming the link (exit 1)" '[ "$rc" -eq 1 ] && has "FAIL  .gitmodules is a link (-> $WORK/sibling-gitmodules)"'
rm "$D3/mvp-harness/.git"; rmdir "$D3/mvp-harness"
rm "$D3/.gitmodules"; doc "$D3"; rc=$?
chk "control: no .gitmodules, exit 0" '[ "$rc" -eq 0 ]'

hdr "doctor: a linked overlay entry is checked before anything opens it"
mkdir -p "$WORK/sibling-dir"; : > "$WORK/sibling-dir/planted-overlay-marker.md"   # readable: an open would succeed
ln -s "$WORK/sibling-dir" "$D2/.repo-context/example.md"
# opens <dir> <cmd...>: run <cmd> while inotify watches <dir>; print how many times it was opened (Linux only).
opens(){ python3 -I - "$@" <<'PY'
import ctypes, os, select, subprocess, sys
try:
    libc = ctypes.CDLL(None, use_errno=True)
    fd = libc.inotify_init1(os.O_NONBLOCK)
    ok = fd >= 0 and libc.inotify_add_watch(fd, sys.argv[1].encode(), 0x20) >= 0   # IN_OPEN
except (AttributeError, OSError):
    ok = False
subprocess.run(sys.argv[2:])          # the command runs either way; only the count needs inotify
if not ok:
    print("unavailable"); sys.exit(0)
n = 0
while select.select([fd], [], [], 0.2)[0]:
    try:
        buf = os.read(fd, 65536)
    except BlockingIOError:
        break
    i = 0
    while i < len(buf):
        n += 1; i += 16 + int.from_bytes(buf[i + 12:i + 16], "little")
print(n)
PY
}
seen="$(opens "$WORK/sibling-dir" bash -c 'HOME="$1" CLAUDE_PLUGIN_ROOT="$2" CLAUDE_PROJECT_DIR="$3" bash "$2/scripts/doctor.sh" >"$4" 2>&1; echo $? >"$4.rc"' _ "$DHOME" "$PC" "$D2" "$WORK/dlog")"
rc="$(cat "$WORK/dlog.rc")"
chk "a linked directory as .repo-context/example.md: named, the overlay still read" '[ "$rc" -eq 1 ] && has "FAIL  .repo-context/example.md is reached through the link .repo-context/example.md" && ! has "planted-overlay-marker" && ! has "project overlay absent"'
if [ "$seen" = unavailable ]; then printf '  SKIP  inotify unavailable (open count)\n'
else chk "the linked directory is never opened (inotify: $seen opens)" '[ "$seen" = 0 ]'; fi
rm "$D2/.repo-context/example.md"

hdr "doctor: mirror state is read below Git's common dir, never through a link"
MD="$D2/.git/bead-mirror"; SM="$WORK/sibling-mirror"; mkdir -p "$SM"
echo '{}' > "$SM/switch.json"; echo '{}' > "$SM/state.json"
printf '{"started": "%s", "outcome": "done"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$SM/background.json"
ln -s "$SM" "$MD"; doc "$D2"; rc=$?
chk "a linked bead-mirror/: a FAIL naming it, the state not read (exit 1)" '[ "$rc" -eq 1 ] && has "FAIL  bead mirror: $MD is a link" && ! has "last run finished"'
rm "$MD"; mkdir "$MD"; cp "$SM/switch.json" "$SM/background.json" "$MD/"; ln -s "$SM/state.json" "$MD/state.json"; doc "$D2"; rc=$?
chk "a linked state file beneath it: a FAIL naming it (exit 1)" '[ "$rc" -eq 1 ] && has "FAIL  bead mirror: $MD/state.json is a link" && ! has "last run finished"'
rm "$MD/state.json"; cp "$SM/state.json" "$MD/state.json"
git -C "$D2" ls-files -z -o -m --exclude-standard | xargs -0 git -C "$D2" add -- ; git -C "$D2" commit -qm harness >/dev/null 2>&1
git -C "$D2" worktree add -q "$WORK/doctor2-wt" 2>/dev/null
doc "$WORK/doctor2-wt"; rc=$?
chk "control: a linked worktree reads the common dir's real mirror state (exit 0)" '[ "$rc" -eq 0 ] && has "PASS  bead mirror: last run finished" && has "$MD/"'
git -C "$D2" worktree remove --force "$WORK/doctor2-wt"; rm "$MD"/*.json; rmdir "$MD"

hdr "doctor: no dropped failure, no false success"
mkdir -p "$WORK/sibling-md"; printf 'Then run `/planted-mixed-caller`.\n' > "$WORK/sibling-md/extra.md"
ln -s "$WORK/sibling-md/extra.md" "$D2/.agents/skills/grilling/extra.md"
( PATH="$WORK/noyaml:$PATH"; doc "$D2" ); rc=$?
chk "a linked unstamped file with no PyYAML: the catalog FAIL counts (exit 1, still INCOMPLETE)" '[ "$rc" -eq 1 ] && has "FAIL  linked entry .agents/skills/grilling/extra.md" && has "#### INCOMPLETE: skill pointers did not run"'
rm "$D2/.agents/skills/grilling/extra.md"
printf 'AGENTS.md\tinvalid-digest\n' > "$ST"; doc "$D2"; rc=$?
chk "a stamp of only an invalid-digest row exits 1, naming the line" '[ "$rc" -eq 1 ] && has "FAIL  .harness-manifest.txt:1: invalid stamp row" && has "FAIL  .harness-manifest.txt holds no" && ! has "0 stamped file(s) match"'
cp -p "$WORK/stamp.real" "$ST"
mv "$WR" "$WORK/wiring.moved"; doc "$D2"; rc=$?
chk "a deleted wiring record beside the stamp: exit 3, INCOMPLETE" '[ "$rc" -eq 3 ] && has "INCOMPLETE  no .harness-wiring.txt beside the stamp" && has "#### INCOMPLETE: wiring record did not run"'
mv "$WORK/wiring.moved" "$WR"
cp -p "$CS" "$WORK/settings.real2"; printf '{"hooks": \n' > "$CS"; doc "$D2"; rc=$?
chk "a malformed .claude/settings.json named by the wiring record exits 1" '[ "$rc" -eq 1 ] && has "FAIL  .claude/settings.json is malformed"'
cp -p "$WORK/settings.real2" "$CS"
cp -p "$WR" "$WORK/wiring.real3"; printf 'settings-hook\t.claude/settings.json\t%064d\n' 0 >> "$WR"; nw="$(wc -l < "$WR")"; doc "$D2"; rc=$?
chk "a settings-hook row with no event or command exits 1, naming the line" '[ "$rc" -eq 1 ] && has "FAIL  .harness-wiring.txt:$nw: malformed settings-hook row"'
cp -p "$WORK/wiring.real3" "$WR"
GFP="$(awk -F'\t' '$1 == "gitignore-block" {print $3}' "$WR")"
for row in "settings-hook	.claude/settings.json SessionStart   	$(printf '%064d' 0)" \
           "settings-key	.claude/settings.json   	$(printf '%064d' 0)" \
           "gitignore-block	../outside	$GFP"; do
  cp -p "$WORK/wiring.real3" "$WR"; printf '%s\n' "$row" >> "$WR"; nw="$(wc -l < "$WR")"; doc "$D2"; rc=$?
  chk "a blank or wrong identity (${row%%	*}) exits 1, naming the line" '[ "$rc" -eq 1 ] && has "FAIL  .harness-wiring.txt:$nw: malformed ${row%%	*} row"'
done
cp -p "$WORK/wiring.real3" "$WR"
if [ "$(id -u)" -ne 0 ]; then
  PD="$D2/.agents/plugins"; chmod 000 "$PD"; doc "$D2"; rc=$?; chmod 755 "$PD"
  chk "an inaccessible folder on a recorded path: exit 3, INCOMPLETE naming it, the mirror still checked" '[ "$rc" -eq 3 ] && has "INCOMPLETE  wiring: .agents/plugins/marketplace.json cannot be inspected" && has "bead mirror" && ! has "Traceback"'
  chmod 000 "$WR"; doc "$D2"; rc=$?; chmod 644 "$WR"
  chk "an unreadable wiring record: exit 3, INCOMPLETE, later checks still run" '[ "$rc" -eq 3 ] && has "INCOMPLETE  .harness-wiring.txt cannot be read" && has "bead mirror" && ! has "Traceback"'
  MJ="$D2/.agents/plugins/marketplace.json"; chmod 000 "$MJ"; doc "$D2"; rc=$?; chmod 644 "$MJ"
  chk "an unreadable recorded file: exit 3, INCOMPLETE naming it" '[ "$rc" -eq 3 ] && has "INCOMPLETE  wiring: .agents/plugins/marketplace.json cannot be read" && ! has "Traceback"'
else
  printf '  SKIP  unreadable-file cases (running as root)\n'
fi
doc "$D2"; rc=$?
chk "control: restored, exit 0" '[ "$rc" -eq 0 ] && ! has "INCOMPLETE"'

# --- U14 round 6 (sol-U14-5): settings load strictly, launchers parse, declared names, links, mirror reservation
D4="$WORK/doctor4"; mkfix "$D4"; adopt "$D4"
S4="$D4/.repo-context/harness-settings.txt"; cp -p "$S4" "$WORK/settings4.real"

hdr "doctor: the hook settings files load strictly on every run (C2)"
cp -p "$D4/.codex/hooks.json" "$WORK/x4.real"; printf '{"hooks":\n' > "$D4/.codex/hooks.json"; doc "$D4"; rc=$?
chk "a truncated .codex/hooks.json the record has no rows for fails, named" '[ "$rc" -eq 1 ] && has "FAIL  .codex/hooks.json is malformed"'
cp -p "$WORK/x4.real" "$D4/.codex/hooks.json"
N4="$WORK/doctor-nulls"; mkfix "$N4"; mkdir -p "$N4/.claude" "$N4/.codex"
printf '{"hooks": null, "enabledPlugins": {}}\n' > "$N4/.claude/settings.json"
printf '{"hooks": {}, "hooks": {"PreToolUse": []}}\n' > "$N4/.codex/hooks.json"
git -C "$N4" add -A; git -C "$N4" commit -qm own; adopt "$N4"; doc "$N4"; rc=$?
chk "a null hooks value and duplicate members fail, each named" '[ "$rc" -eq 1 ] && has "FAIL  .claude/settings.json: \"hooks\" is null, not an object" && has "FAIL  .codex/hooks.json is malformed (duplicate member"'

hdr "doctor: an edited stamped launcher must still parse (C3)"
BP="$D4/.claude/hooks/bd-prime.sh"; GP="$D4/.codex/hooks/autopilot-branch-guard.py"; cp -p "$BP" "$WORK/bp.real"; cp -p "$GP" "$WORK/gp.real"
printf 'if\n' >> "$BP"; printf 'x = (\n' >> "$GP"; doc "$D4"; rc=$?
chk "an edited shell and Python launcher that no longer parse fail, named" '[ "$rc" -eq 1 ] && has "FAIL  .claude/hooks/bd-prime.sh was edited and no longer parses" && has "FAIL  .codex/hooks/autopilot-branch-guard.py was edited and no longer parses"'
cp -p "$WORK/bp.real" "$BP"; cp -p "$WORK/gp.real" "$GP"; printf '# local note\n' >> "$BP"; doc "$D4"; rc=$?
chk "control: an edit that parses stays a WARN (exit 0)" '[ "$rc" -eq 0 ] && has "WARN  edited: .claude/hooks/bd-prime.sh" && ! has "no longer parses"'
cp -p "$WORK/bp.real" "$BP"

hdr "doctor: a repo skill declaring a stamped skill's name fails (C4)"
mkdir -p "$D4/.agents/skills/own-note"; printf -- '---\nname: grilling\ndescription: A repo note.\n---\n' > "$D4/.agents/skills/own-note/SKILL.md"
printf 'repo-owned\town-note\n' >> "$S4"; if [ "$LAYOUT" = per-skill ]; then ln -s ../../.agents/skills/own-note "$D4/.claude/skills/own-note"; fi
doc "$D4"; rc=$?
chk "both paths named, no collision PASS (exit 1)" '[ "$rc" -eq 1 ] && has "FAIL  collision: .agents/skills/own-note/SKILL.md declares the name \`grilling\` of the stamped .agents/skills/grilling/SKILL.md" && ! has "no repo-owned unit collides"'
rm -r "$D4/.agents/skills/own-note"; rm -f "$D4/.claude/skills/own-note"; cp -p "$WORK/settings4.real" "$S4"

hdr "doctor: a linked ownership or tombstone file fails, unread (C5, minor 1)"
printf 'repo-owned\tgrilling\n' >> "$S4"; mv "$S4" "$WORK/linked-settings.txt"; ln -s "$WORK/linked-settings.txt" "$S4"; doc "$D4"; rc=$?
chk "a linked harness-settings.txt: a FAIL naming the link, no collision PASS" '[ "$rc" -eq 1 ] && has "FAIL  .repo-context/harness-settings.txt is reached through the link .repo-context/harness-settings.txt" && ! has "no repo-owned unit collides"'
rm "$S4"; cp -p "$WORK/settings4.real" "$S4"
printf 'teach\n' > "$WORK/linked-retired.txt"; ln -s "$WORK/linked-retired.txt" "$D4/.harness-retired.txt"; doc "$D4"; rc=$?
chk "a linked .harness-retired.txt: a FAIL naming the link" '[ "$rc" -eq 1 ] && has "FAIL  .harness-retired.txt is a link (-> $WORK/linked-retired.txt)"'
rm "$D4/.harness-retired.txt"

if [ "$HAVE_YAML" -eq 1 ]; then
hdr "doctor: a repo-owned skill may link inside the repo (M1)"
own_skill "$D4" own-ref 'Nothing to call.'; mkdir -p "$D4/.agents/skills/own-ref/references" "$D4/docs"; printf '# Shared note\n' > "$D4/docs/note.md"
ln -s ../../../../docs/note.md "$D4/.agents/skills/own-ref/references/note.md"; doc "$D4"; rc=$?
chk "an in-repo link under a repo-owned skill passes (exit 0)" '[ "$rc" -eq 0 ] && ! has "linked entry"'
printf '# outside\n' > "$WORK/outside-note.md"; ln -sfn "$WORK/outside-note.md" "$D4/.agents/skills/own-ref/references/note.md"; doc "$D4"; rc=$?
chk "control: a link leaving the repo still fails, named" '[ "$rc" -eq 1 ] && has "FAIL  linked entry .agents/skills/own-ref/references/note.md"'
rm -r "$D4/.agents/skills/own-ref" "$D4/docs"; rm -f "$D4/.claude/skills/own-ref"; cp -p "$WORK/settings4.real" "$S4"
fi

hdr "doctor: only hook commands are checked for machine paths (M2)"
CS4="$D4/.claude/settings.json"; cp -p "$CS4" "$WORK/cs4.real"
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["permissions"]={"deny":["Read(/home/*/.ssh/**)"]}; json.dump(d,open(p,"w"),indent=2)' "$CS4"; doc "$D4"; rc=$?
chk "a permission rule naming /home/ passes (exit 0)" '[ "$rc" -eq 0 ] && has "PASS  .claude/settings.json hook commands are portable" && ! has "machine-local"'
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["hooks"]["SessionStart"].append({"matcher":"","hooks":[{"type":"command","command":"/home/me/x.sh"}]}); json.dump(d,open(p,"w"),indent=2)' "$CS4"; doc "$D4"; rc=$?
chk "control: a hook command with /home/ fails" '[ "$rc" -eq 1 ] && has "contains a machine-local absolute path"'
cp -p "$WORK/cs4.real" "$CS4"

hdr "doctor: a reserved background run is not a finished one (M3)"
MD4="$D4/.git/bead-mirror"; mkdir -p "$MD4"; printf '{}\n' > "$MD4/switch.json"; NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf '{"started":"%s","supervisor":123,"outcome":null,"run":"sample"}\n' "$NOW" > "$MD4/background.json"; doc "$D4"
chk "a fresh reservation: in progress, not finished" 'has "INFO  bead mirror: a background run is in progress (started $NOW)" && ! has "last run finished"'
printf '{"started":"2000-01-01T00:00:00Z","outcome":null}\n' > "$MD4/background.json"; doc "$D4"
chk "a day-old reservation warns" 'has "WARN  bead mirror: a background run started 2000-01-01T00:00:00Z, over a day ago, never finished"'
printf '{broken\n' > "$MD4/background.json"; printf '{"time":"%s"}\n' "$NOW" > "$MD4/digest.json"; doc "$D4"
chk "an unreadable background.json warns, named, no finished PASS" 'has "WARN  bead mirror: $MD4/background.json cannot be read" && ! has "last run finished"'
rm "$MD4"/*.json; rmdir "$MD4"

hdr "doctor: a rule appended after the ignore block is not an edit of it (M5)"
cp -p "$D4/.gitignore" "$WORK/gi4.real"; printf 'my-local-build/\n' >> "$D4/.gitignore"; doc "$D4"; rc=$?
chk "an appended rule: exit 0, the block matches" '[ "$rc" -eq 0 ] && ! has "harness block was edited" && has "PASS  wiring record:"'
cp -p "$WORK/gi4.real" "$D4/.gitignore"; sed -i '/^\.serena\/$/d' "$D4/.gitignore"; doc "$D4"
chk "control: a line removed from the block is an edit" 'has "WARN  wiring: the .gitignore harness block was edited"'
cp -p "$WORK/gi4.real" "$D4/.gitignore"

hdr "doctor: a conflict file stays visible after its entry is retired (M6)"
K6="$WORK/doctor-conflict"; mkfix "$K6"; adopt "$K6"; GT="$PC/template/agents/skills/grilling/SKILL.md"; cp -p "$GT" "$WORK/grilling-skill.tpl"
printf '\nLocal note.\n' >> "$K6/.agents/skills/grilling/SKILL.md"; printf '\nUpstream note.\n' >> "$GT"; regen; hs_in "$K6" --update; doc "$K6"
chk "the conflict is listed once while its entry is stamped" '[ -f "$K6/.agents/skills/grilling/SKILL.md.template-new" ] && [ "$(grep -c "unresolved update conflict: .agents/skills/grilling/SKILL.md.template-new" "$WORK/dlog")" -eq 1 ]'
rm "$GT"; regen; hs_in "$K6" --update; doc "$K6"
chk "after the release drops the entry: still listed, once" '[ -f "$K6/.agents/skills/grilling/SKILL.md.template-new" ] && [ "$(grep -c "WARN  unresolved update conflict: .agents/skills/grilling/SKILL.md.template-new" "$WORK/dlog")" -eq 1 ]'
cp -p "$WORK/grilling-skill.tpl" "$GT"; regen

hdr "doctor: Codex trust counts only the current hook identities (M8)"
mkdir -p "$WORK/codexstub" "$WORK/codexhome"; printf '#!/bin/sh\nprintf "[]\\n"\n' > "$WORK/codexstub/codex"; chmod +x "$WORK/codexstub/codex"
trustcfg(){ python3 - "$D4" "$1" > "$WORK/codexhome/config.toml" <<'PY'
import json, sys
t, mode = sys.argv[1], sys.argv[2]
h = json.load(open(t + "/.codex/hooks.json"))["hooks"]
ids = [f"{ev}:{i}:{j}" for ev, gs in h.items() for i, g in enumerate(gs) for j, _ in enumerate(g["hooks"])]
if mode == "old":
    ids = [f"OldEvent:0:{k}" for k in range(len(ids))]
print(f'[projects."{t}"]\ntrust_level = "trusted"\n')
for x in ids:
    print(f'[hooks.state."{t}/.codex/hooks.json:{x}"]\ntrusted_hash = "x"\n')
PY
}
trustcfg old; ( PATH="$WORK/codexstub:$PATH" CODEX_HOME="$WORK/codexhome" doc "$D4" ); rc=$?
chk "obsolete approvals do not count: not live" 'has "PASS  codex: project trust_level=trusted" && has "WARN  codex: 0/5 repo hooks approved" && ! has "hooks.json is live"'
trustcfg now; ( PATH="$WORK/codexstub:$PATH" CODEX_HOME="$WORK/codexhome" doc "$D4" ); rc=$?
chk "control: the current identities approved, hashes stated unverified" 'has "PASS  codex: 5/5 current repo hook identities approved (hooks.state; hashes not verified)"'

hdr "doctor: the execute bit is required only of launchers (M9)"
printf 'helper() { :; }\n' > "$D4/.claude/hooks/helper.sh"; doc "$D4"; rc=$?
chk "an unwired, non-executable helper passes (exit 0)" '[ "$rc" -eq 0 ] && ! has "not executable"'
chmod -x "$D4/.claude/hooks/bd-prime.sh"; doc "$D4"; rc=$?; chmod +x "$D4/.claude/hooks/bd-prime.sh"
chk "control: a stamped launcher without it fails" '[ "$rc" -eq 1 ] && has "FAIL  not executable: .claude/hooks/bd-prime.sh"'
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["hooks"]["SessionStart"].append({"matcher":"","hooks":[{"type":"command","command":"\"$CLAUDE_PROJECT_DIR\"/.claude/hooks/helper.sh"}]}); json.dump(d,open(p,"w"),indent=2)' "$CS4"; doc "$D4"; rc=$?
chk "a repo script a settings hook runs needs it" '[ "$rc" -eq 1 ] && has "FAIL  not executable: .claude/hooks/helper.sh"'
cp -p "$WORK/cs4.real" "$CS4"; rm "$D4/.claude/hooks/helper.sh"

hdr "doctor: a script a settings hook command runs must exist (U15 C10)"
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["hooks"]["SessionStart"].append({"matcher":"","hooks":[{"type":"command","command":"\"$CLAUDE_PROJECT_DIR\"/.claude/hooks/no-such-hook.sh"}]}); json.dump(d,open(p,"w"),indent=2)' "$CS4"; doc "$D4"; rc=$?
MISSING_MSG='FAIL  .claude/settings.json: hook command '"'"'"$CLAUDE_PROJECT_DIR"/.claude/hooks/no-such-hook.sh'"'"' runs .claude/hooks/no-such-hook.sh, which does not exist'
chk "a hook command running a missing script fails, naming the command" '[ "$rc" -eq 1 ] && has "$MISSING_MSG"'
cp -p "$WORK/cs4.real" "$CS4"; doc "$D4"; rc=$?
chk "control: restored, exit 0" '[ "$rc" -eq 0 ] && ! has "which does not exist"'

hdr "doctor: a linked .github fails before the workflow lookup (minor 2)"
mkdir -p "$WORK/gh-outside"; ln -s "$WORK/gh-outside" "$D4/.github"; doc "$D4"; rc=$?
chk "a linked .github with no workflow behind it: a FAIL naming the link" '[ "$rc" -eq 1 ] && has "FAIL  .github/workflows/bead-reference-check.yml is reached through the link .github" && ! has "has not opted in"'
rm "$D4/.github"

if [ "$(id -u)" -ne 0 ]; then
hdr "doctor: an unreadable stamped file or settings parent is incomplete (minor 4)"
chmod 000 "$D4/.codex/rules/default.rules"; doc "$D4"; rc=$?; chmod 644 "$D4/.codex/rules/default.rules"
chk "an unreadable stamped file: exit 3, INCOMPLETE naming it, later checks run" '[ "$rc" -eq 3 ] && has "INCOMPLETE  .codex/rules/default.rules cannot be read" && has "wiring record:" && ! has "Traceback"'
chmod 000 "$D4/.codex"; doc "$D4"; rc=$?; chmod 755 "$D4/.codex"
# (exit 1, not 3: skill-catalog.py also fails resolving pointers into the unreadable tree.)
chk "an inaccessible settings parent: INCOMPLETE naming it, the mirror still checked" '[ "$rc" -ne 0 ] && has "INCOMPLETE  .codex/hooks.json cannot be inspected" && has "bead mirror" && ! has "Traceback"'
fi

if [ -f "$D4/.beads/config.yaml" ]; then
hdr "doctor: a bare sync.remote: is not set (minor 5)"
doc "$D4"
chk "the quoted value the installer writes counts as set" 'grep -q "^sync\.remote: \"" "$D4/.beads/config.yaml" && has "PASS  beads sync.remote set"'
cp -p "$D4/.beads/config.yaml" "$WORK/bc4.real"; grep -v '^sync\.remote:' "$WORK/bc4.real" > "$D4/.beads/config.yaml"; printf 'sync.remote:\n' >> "$D4/.beads/config.yaml"; doc "$D4"
chk "an empty value: not set (the repo has an origin)" 'has "WARN  beads sync.remote not set although the repo has an origin" && ! has "PASS  beads sync.remote set"'
printf 'sync.remote: ""\n' >> "$D4/.beads/config.yaml"; doc "$D4"
chk "an empty quoted value: not set" '! has "PASS  beads sync.remote set"'
cp -p "$WORK/bc4.real" "$D4/.beads/config.yaml"
fi
doc "$D4"; rc=$?
chk "control: the round-6 fixture restored, exit 0" '[ "$rc" -eq 0 ] && ! has "INCOMPLETE"'

hdr "doctor: the workshop is not checked"
doc "$W"; rc=$?
chk "the workshop: exit 2, says it cannot run there" '[ "$rc" -eq 2 ] && has "is the workshop"'

printf '\n==== installer-b: %s passed, %s failed ====\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
