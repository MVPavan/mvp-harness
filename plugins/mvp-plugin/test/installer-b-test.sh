#!/usr/bin/env bash
# Adopt-path coverage for the model-B installer: the skills land in .agents/skills
# with the Claude view of scripts/skill-layout.txt, the stubs of --list-stubs, the
# wiring record (only what the installer created), the legacy-layout moves, the
# settings append, and the preflight refusals (workshop, skill name clash ignoring
# case, linked .claude). The update path is update-merge-test.sh. Standalone; no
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
# snap <dir>: the tree, link targets and file bytes (outside .git), and git status.
snap(){ (cd "$1" && find . -path ./.git -prune -o -printf '%p %y %l\n' | LC_ALL=C sort
  find . -path ./.git -prune -o -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum; git status --porcelain --ignored); }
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

hdr "case-only clashes are refused before any write"
K="$WORK/case1"; mkfix "$K"; mkdir -p "$K/.claude/skills/Grilling"; printf -- '---\nname: grilling\n---\n' > "$K/.claude/skills/Grilling/SKILL.md"
before="$(snap "$K")"; adopt "$K"; rc=$?
chk "legacy Grilling vs payload grilling refused, both spellings named, tree unchanged" '[ "$rc" -ne 0 ] && grep -q "Grilling clashes with grilling" "$WORK/log" && [ "$(snap "$K")" = "$before" ]'
K="$WORK/case2"; mkfix "$K"; mkdir -p "$K/.claude/skills/OWN-X" "$K/.agents/skills/own-x"
printf 'x\n' > "$K/.claude/skills/OWN-X/SKILL.md"; printf 'y\n' > "$K/.agents/skills/own-x/SKILL.md"
before="$(snap "$K")"; adopt "$K"; rc=$?
chk "legacy OWN-X vs .agents/skills/own-x refused, tree unchanged" '[ "$rc" -ne 0 ] && grep -q "OWN-X and .agents/skills/own-x" "$WORK/log" && [ "$(snap "$K")" = "$before" ]'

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

printf '\n==== installer-b: %s passed, %s failed ====\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
