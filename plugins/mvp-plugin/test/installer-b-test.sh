#!/usr/bin/env bash
# Adopt-path coverage for the model-B installer: the skills land in .agents/skills
# with the Claude view of scripts/skill-layout.txt, the stubs of --list-stubs, the
# wiring record (only what the installer created), the legacy-layout moves, the
# settings append, and the preflight refusals (workshop, skill name clash ignoring
# case, linked .claude), the doctor's model-B checks, and test/bash32-guard.sh
# (no bash 4+ or GNU-only construct in the scripts a user runs). The update path is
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

hdr "stock macOS (bash 3.2, BSD userland): no bash 4+ or GNU-only construct in the user-facing scripts"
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
chk ".repo-context holds exactly the listed stubs and the installer's records" '[ "$(cd "$F" && ls -A .repo-context | sed "s|^|.repo-context/|" | LC_ALL=C sort)" = "$({ printf "%s\n" $STUBS | grep "^\.repo-context/"; printf ".repo-context/harness-%s.txt\n" manifest wiring; } | LC_ALL=C sort)" ]'
chk "the stamp and wiring record are in .repo-context/; no .harness-*.txt in the repo root" '[ -f "$F/.repo-context/harness-manifest.txt" ] && [ -f "$F/.repo-context/harness-wiring.txt" ] && [ -z "$(cd "$F" && ls -A | grep "^\.harness-")" ]'
up="$(awk -F'\t' '$1=="upstream"{print $2}' "$PC/publish-info.txt")"
chk "harness-settings.txt carries upstream from publish-info.txt" '[ -n "$up" ] && grep -qxF "upstream	$up" "$F/.repo-context/harness-settings.txt"'
chk "coding-style.md from overrides/python" 'cmp -s "$F/.repo-context/coding-style.md" "$PC/scripts/overrides/python/coding-style.md"'
chk "GLOSSARY.md stub" 'grep -q "^# Glossary" "$F/.repo-context/GLOSSARY.md"'
chk "routes.md stub has no Replaces line" '[ -f "$F/.agents/skills/mvp-mode/routes.md" ] && ! grep -q "^- Replaces" "$F/.agents/skills/mvp-mode/routes.md"'
if [ "$LAYOUT" = per-skill ]; then
  chk "wiring records the view links" 'grep -qxF "link	.claude/skills/grilling	../../.agents/skills/grilling" "$F/.repo-context/harness-wiring.txt"'
else
  chk "wiring records the view link" 'grep -qxF "link	.claude/skills	../.agents/skills" "$F/.repo-context/harness-wiring.txt"'
fi
chk "wiring records the marketplace file" 'grep -qxF "created	.agents/plugins/marketplace.json	$(sha256sum < "$F/.agents/plugins/marketplace.json" | cut -d" " -f1)" "$F/.repo-context/harness-wiring.txt"'
chk "wiring records the gitignore block" 'grep -q "^gitignore-block	-	[0-9a-f]\{64\}$" "$F/.repo-context/harness-wiring.txt"'
chk ".gitignore ignores the local roster, local councils and model lists, not the committed ones" \
  'git -C "$F" check-ignore -q .delegation/roster.local.toml && git -C "$F" check-ignore -q .delegation/councils.local.toml && git -C "$F" check-ignore -q .delegation/models/x.json && ! git -C "$F" check-ignore -q .delegation/roster.toml && ! git -C "$F" check-ignore -q .delegation/councils.toml'
CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="$F" bash "$PC/scripts/install-harness.sh" --fork-skills >/dev/null 2>&1; rc=$?
chk "--fork-skills is gone (unknown option, exit 2)" '[ "$rc" -eq 2 ]'

hdr "customised .repo-context/repo-map.md survives update"
echo "MY-REPO-MAP" >> "$F/.repo-context/repo-map.md"; wiring_before="$(cat "$F/.repo-context/harness-wiring.txt")"; adopt "$F"
chk "repo-map edit kept" 'grep -q MY-REPO-MAP "$F/.repo-context/repo-map.md"'
chk "update creates no .claude/project, .codex/project, .codex/rules links" '[ ! -e "$F/.claude/project" ] && [ ! -L "$F/.codex/project" ] && [ ! -L "$F/.codex/rules/core" ] && [ ! -L "$F/.codex/rules/python" ]'
chk "wiring record stable on re-run" '[ "$(cat "$F/.repo-context/harness-wiring.txt")" = "$wiring_before" ]'

hdr "legacy layout: D2 moves only where absent, old links removed only on exact target"
L="$WORK/legacy"; mkfix "$L"
mkdir -p "$L/.claude/project" "$L/.repo-context" "$L/.codex/rules" "$L/.claude/rules/core"
echo "OLD-BRIEF" > "$L/.claude/project/brief.md"; echo "OLD-MAP" > "$L/.claude/project/repo-map.md"
echo "NEW-MAP" > "$L/.repo-context/repo-map.md"
ln -s ../.claude/project "$L/.codex/project"; ln -s ../../.claude/rules/core "$L/.codex/rules/core"
ln -s ../../elsewhere/python "$L/.codex/rules/python"
echo "A" > "$L/.claude/rules/core/a.md"; echo "B" > "$L/.claude/rules/core/b.md"
{ printf '# old stamp\n'; printf 'claude/rules/core/a.md\t%s\n' "$(sha256sum < "$L/.claude/rules/core/a.md" | cut -d' ' -f1)"
  printf 'claude/rules/core/b.md\t%s\n' "$(sha256sum < "$L/.claude/rules/core/b.md" | cut -d' ' -f1)"; } > "$L/.repo-context/harness-manifest.txt"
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

hdr "a .claude, .codex or .agents that is not a directory is refused before any write (#34)"
for d in .codex .agents .claude; do
  K="$WORK/file${d}"; mkfix "$K"; printf 'not a dir\n' > "$K/$d"
  # A legacy overlay and legacy skills the installer would otherwise move first.
  if [ "$d" != .claude ]; then mkdir -p "$K/.claude/project" "$K/.claude/skills/own-z"
    printf 'g\n' > "$K/.claude/project/GLOSSARY.md"; printf 'z\n' > "$K/.claude/skills/own-z/SKILL.md"; fi
  git -C "$K" add -A; git -C "$K" commit -qm "$d file"
  before="$(snap "$K")"; adopt "$K"; rc=$?
  chk "a regular file at $d: refused in preflight naming it, tree and bytes unchanged" \
    '[ "$rc" -ne 0 ] && grep -q "preflight refused" "$WORK/log" && grep -qF "  - $d exists and is not a directory" "$WORK/log" && [ "$(snap "$K")" = "$before" ]'
done
K="$WORK/fifo-codex"; mkfix "$K"; mkfifo "$K/.codex"; before="$(snap "$K")"; adopt "$K"; rc=$?
chk "a FIFO at .codex: refused in preflight, tree unchanged" '[ "$rc" -ne 0 ] && grep -qF "  - .codex exists and is not a directory" "$WORK/log" && [ "$(snap "$K")" = "$before" ]'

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
chk "pre-existing view link, marketplace file and gitignore block not recorded" '! grep -q -e "^link	$vrow	" -e "^created	.agents/plugins/marketplace.json	" -e "^gitignore-block	" "$K/.repo-context/harness-wiring.txt" 2>/dev/null'
adopt "$K"
chk "still unclaimed after a re-run" '! grep -q -e "^link	$vrow	" -e "^created	" -e "^gitignore-block	" "$K/.repo-context/harness-wiring.txt" 2>/dev/null'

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
  '[ "$(grep "^settings-[a-z]*	\.claude/settings\.json " "$F/.repo-context/harness-wiring.txt" | cut -f1,2 | LC_ALL=C sort)" = "$(tpl_rows "$CT" .claude/settings.json | LC_ALL=C sort)" ]'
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
  '[ "$(grep "^settings-[a-z]*	\.claude/settings\.json " "$S/.repo-context/harness-wiring.txt" | cut -f1,2 | LC_ALL=C sort)" = "$(tpl_rows "$CT" .claude/settings.json "$C_BDP" | LC_ALL=C sort)" ]'
chk ".codex rows are exactly the added entries" \
  '[ "$(grep "^settings-[a-z]*	\.codex/hooks\.json " "$S/.repo-context/harness-wiring.txt" | cut -f1,2 | LC_ALL=C sort)" = "$(tpl_rows "$XT" .codex/hooks.json | LC_ALL=C sort)" ]'
gfp="$(python3 -c 'import hashlib,json,sys; t=json.load(open(sys.argv[1])); g=next(g for gs in t["hooks"].values() for g in gs if g["hooks"][0]["command"]==sys.argv[2]); print(hashlib.sha256(json.dumps(g,sort_keys=True,separators=(",",":")).encode()).hexdigest())' "$CT" "$C_GUARD")"
chk "the guard row carries the fingerprint of the added entry" 'grep -qxF "settings-hook	.claude/settings.json PreToolUse $C_GUARD	$gfp" "$S/.repo-context/harness-wiring.txt"'
sb="$(sha256sum "$SJ" "$XJ")"; wb="$(cat "$S/.repo-context/harness-wiring.txt")"; adopt "$S"; rc=$?
chk "re-run: exit 0, both settings files and the wiring record unchanged" '[ "$rc" -eq 0 ] && [ "$(sha256sum "$SJ" "$XJ")" = "$sb" ] && [ "$(cat "$S/.repo-context/harness-wiring.txt")" = "$wb" ]'

hdr "settings merge: a removed .codex/hooks.json keeps its recorded removals"
# S recorded the five .codex harness hooks it added; the repo then deletes the file.
xrows(){ grep "^settings-[a-z]*	\.codex/hooks\.json " "$S/.repo-context/harness-wiring.txt" | LC_ALL=C sort; }
wb="$(xrows)"; rm "$XJ"; adopt "$S"; rc=$?
chk "exit 0, no recorded harness hook brought back, rows kept" \
  '[ "$rc" -eq 0 ] && { [ ! -e "$XJ" ] || [ "$(cmd_count "$XJ" "$X_GUARD")" = 0 ]; } && [ "$(xrows)" = "$wb" ]'
cp "$XT" "$WORK/hooks.json.tpl"; XNEW='bash "$(git rev-parse --show-toplevel)/.codex/hooks/new-x.sh"'
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["hooks"]["SessionStart"].append({"matcher":"","hooks":[{"type":"command","command":sys.argv[2]}]}); json.dump(d,open(p,"w"),indent=2)' "$XT" "$XNEW"
adopt "$S"; rc=$?
chk "a hook new in the template recreates the file with only that hook, recorded" \
  '[ "$rc" -eq 0 ] && [ "$(cmd_count "$XJ" "$XNEW")" = 1 ] && [ "$(python3 -c "import json,sys; print(sum(len(g[\"hooks\"]) for gs in json.load(open(sys.argv[1]))[\"hooks\"].values() for g in gs))" "$XJ")" = 1 ] && grep -qF "settings-hook	.codex/hooks.json SessionStart $XNEW	" "$S/.repo-context/harness-wiring.txt"'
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
mkdir -p "$L/.repo-context"; printf 'user data 3\n' > "$L/.repo-context/harness-wiring.txt.tmp"
chmod 600 "$L/.claude/settings.json" "$L/.codex/hooks.json"
git -C "$L" add -A; git -C "$L" commit -qm own
adopt "$L"; rc=$?
chk "exit 0" '[ "$rc" -eq 0 ]'
chk "a mention-only entry does not stand in for the guard (guard added, mention kept)" \
  '[ "$(cmd_count "$L/.claude/settings.json" "$C_GUARD")" = 1 ] && [ "$(cmd_count "$L/.claude/settings.json" "echo .claude/hooks/autopilot-branch-guard.sh")" = 1 ]'
chk "a launcher change that runs the same script adds no duplicate" \
  '[ "$(cmd_count "$L/.claude/settings.json" "$C_BLOCK")" = 0 ] && ! grep -qF "PreToolUse $C_BLOCK" "$L/.repo-context/harness-wiring.txt"'
chk "sibling .tmp files with user data survive byte-identical" \
  '[ "$(cat "$L/.claude/settings.json.tmp")" = "user data 1" ] && [ "$(cat "$L/.codex/hooks.json.tmp")" = "user data 2" ] && [ "$(cat "$L/.repo-context/harness-wiring.txt.tmp")" = "user data 3" ]'
chk "the wiring record is written and not left half-named" '[ -s "$L/.repo-context/harness-wiring.txt" ] && [ -z "$(find "$L/.repo-context" -maxdepth 1 -name "harness-wiring.txt.??????")" ]'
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
  '[ "$rc" -eq 0 ] && [ "$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))[\"hooks\"])" "$N/.claude/settings.json")" = None ] && grep -q "\"hooks\" is not an object" "$WORK/log" && ! grep -q "^settings-hook	\.claude/" "$N/.repo-context/harness-wiring.txt"'
chk "duplicate members: bytes kept, manual-merge warning" \
  '[ "$(sha256sum < "$N/.codex/hooks.json")" = "$xb" ] && grep -q "\.codex/hooks\.json: not a JSON object" "$WORK/log"'
printf '{"limit": NaN}\n' > "$N/.claude/settings.json"; cb="$(sha256sum < "$N/.claude/settings.json")"; adopt "$N"
chk "NaN: bytes kept, manual-merge warning" \
  '[ "$(sha256sum < "$N/.claude/settings.json")" = "$cb" ] && grep -q "\.claude/settings\.json: not a JSON object" "$WORK/log"'

hdr "record and config writes: no empty record on a failed read, umask and links respected"
# sol-U12-2: a wiring rewrite whose read fails must not publish an empty record.
R="$WORK/wiring-ro"; mkfix "$R"; adopt "$R"; rb="$(cat "$R/.repo-context/harness-wiring.txt")"
rm "$R/.agents/plugins/marketplace.json"; chmod 000 "$R/.repo-context/harness-wiring.txt"; adopt "$R"; chmod 644 "$R/.repo-context/harness-wiring.txt"
chk "an unreadable record is not replaced by an empty one" '[ -n "$rb" ] && [ "$(cat "$R/.repo-context/harness-wiring.txt")" = "$rb" ]'
U="$WORK/umask"; mkfix "$U"; ( umask 077; adopt "$U" )
chk "a new record follows the umask (077 -> 600)" '[ "$(stat -c %a "$U/.repo-context/harness-wiring.txt")" = 600 ]'
# A linked .beads/config.yaml is left to whatever it points at (bd stubbed out).
Y="$WORK/linked-yaml"; mkfix "$Y"; mkdir -p "$Y/.beads" "$WORK/bdstub"; : > "$Y/.beads/metadata.json"
# The stub writes through the link the way bd config set does, so the test sees it.
printf '#!/bin/sh\n[ "$1 $2" = "config set" ] && printf "%%s: %%s\\n" "$3" "$4" >> .beads/config.yaml\nexit 0\n' > "$WORK/bdstub/bd"; chmod +x "$WORK/bdstub/bd"
printf 'shared: true\n' > "$WORK/shared-config.yaml"; ln -s ../../shared-config.yaml "$Y/.beads/config.yaml"
git -C "$Y" add -A; git -C "$Y" commit -qm beads
( PATH="$WORK/bdstub:$PATH"; adopt "$Y" ); rc=$?
chk "a linked beads config is left as-is, with a warning and no sync.remote claim" \
  '[ "$rc" -eq 0 ] && [ "$(cat "$WORK/shared-config.yaml")" = "shared: true" ] && [ -L "$Y/.beads/config.yaml" ] && grep -q "config.yaml is a link" "$WORK/log" && ! grep -q "beads sync.remote ->" "$WORK/log"'

# A sync remote already set in nested YAML is that setting: one after adopt and
# after --update, rewritten in place; a remote: under another block is not it (#33).
remotes(){ grep -cE '^(sync\.remote:|[[:space:]]+remote:)' "$1"; }
mkdir -p "$WORK/bdnoop"; printf '#!/bin/sh\nexit 0\n' > "$WORK/bdnoop/bd"; chmod +x "$WORK/bdnoop/bd"   # bd config set writes nothing
Y=0
for body in 'sync:\n  remote: "git+https://old.invalid/r.git"\n' \
            '# beads\nsync:  # where to sync\n    mode: git\n\n    # the remote\n    remote: git+https://old.invalid/r.git # old\nexport:\n    auto: true\n'; do
  Y=$((Y + 1)); N="$WORK/nested-yaml$Y"; mkfix "$N"; mkdir -p "$N/.beads"; : > "$N/.beads/metadata.json"
  printf "$body" > "$N/.beads/config.yaml"; git -C "$N" add -A; git -C "$N" commit -qm beads
  ( PATH="$WORK/bdnoop:$PATH"; adopt "$N" ); rc=$?
  chk "nested sync.remote ($Y): one setting after adopt, updated in place" \
    '[ "$rc" -eq 0 ] && [ "$(remotes "$N/.beads/config.yaml")" -eq 1 ] && ! grep -q "^sync\.remote:" "$N/.beads/config.yaml" && grep -qE "^ +remote: \"git\+https://github.com/example/app.git\"([[:space:]]+#.*)?$" "$N/.beads/config.yaml"'
  cp "$N/.beads/config.yaml" "$WORK/nested-after"
  ( PATH="$WORK/bdnoop:$PATH"; CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="$N" bash "$PC/scripts/install-harness.sh" --update >"$WORK/log" 2>&1 ); rc=$?
  chk "nested sync.remote ($Y): --update leaves it byte for byte" '[ "$rc" -eq 0 ] && cmp -s "$N/.beads/config.yaml" "$WORK/nested-after"'
done
grep -q "^export:" "$N/.beads/config.yaml" && grep -q "^    mode: git" "$N/.beads/config.yaml" && grep -q "# old$" "$N/.beads/config.yaml" && ok "nested sync.remote: siblings, next block, and inline comment kept" || no "nested sync.remote: a sibling, next block, or inline comment lost"

# M1: CRLF nested sync: / remote: updated in place without flat duplicate, preserving CRLF
CR="$WORK/nested-crlf"; mkfix "$CR"; mkdir -p "$CR/.beads"; : > "$CR/.beads/metadata.json"
printf 'sync:\r\n  remote: old\r\n' > "$CR/.beads/config.yaml"; git -C "$CR" add -A; git -C "$CR" commit -qm beads
( PATH="$WORK/bdnoop:$PATH"; adopt "$CR" ); rc=$?
chk "CRLF nested sync.remote: one setting, CRLF preserved (M1)" \
  '[ "$rc" -eq 0 ] && [ "$(remotes "$CR/.beads/config.yaml")" -eq 1 ] && ! grep -q "^sync\.remote:" "$CR/.beads/config.yaml" && python3 -c "import sys; b=open(sys.argv[1],\"rb\").read(); assert b\"\\r\\n\" in b and b\"\\n\" not in b.replace(b\"\\r\\n\", b\"\")" "$CR/.beads/config.yaml"'

# M2: mixed flat + nested duplicates (both orders) consolidated to one; repeated sync: blocks refused
for ord in 1 2; do
  MX="$WORK/mixed-yaml-$ord"; mkfix "$MX"; mkdir -p "$MX/.beads"; : > "$MX/.beads/metadata.json"
  if [ "$ord" -eq 1 ]; then
    printf 'sync:\n  remote: "git+https://old.invalid/r.git"\nsync.remote: "git+https://old.invalid/r.git"\n' > "$MX/.beads/config.yaml"
  else
    printf 'sync.remote: "git+https://old.invalid/r.git"\nsync:\n  remote: "git+https://old.invalid/r.git"\n' > "$MX/.beads/config.yaml"
  fi
  git -C "$MX" add -A; git -C "$MX" commit -qm beads
  ( PATH="$WORK/bdnoop:$PATH"; adopt "$MX" ); rc=$?
  chk "mixed flat+nested ($ord): consolidated into one nested remote (M2)" \
    '[ "$rc" -eq 0 ] && [ "$(remotes "$MX/.beads/config.yaml")" -eq 1 ] && ! grep -q "^sync\.remote:" "$MX/.beads/config.yaml"'
done
RB="$WORK/dup-sync-blocks"; mkfix "$RB"; mkdir -p "$RB/.beads"; : > "$RB/.beads/metadata.json"
printf 'sync:\n  mode: git\nsync:\n  remote: old\n' > "$RB/.beads/config.yaml"; cp "$RB/.beads/config.yaml" "$WORK/rb.orig"
git -C "$RB" add -A; git -C "$RB" commit -qm beads
( PATH="$WORK/bdnoop:$PATH"; adopt "$RB" ); rc=$?
chk "repeated sync: blocks: warned and original file left untouched (M2)" \
  'cmp -s "$RB/.beads/config.yaml" "$WORK/rb.orig" && grep -q "multiple top-level" "$WORK/log"'

# M3: multiline block scalar (>-) and multiline quoted scalar replaced completely, valid YAML
for ml in 1 2; do
  ML="$WORK/multiline-yaml-$ml"; mkfix "$ML"; mkdir -p "$ML/.beads"; : > "$ML/.beads/metadata.json"
  if [ "$ml" -eq 1 ]; then
    printf 'sync:\n  remote: >-\n    git+https://old.invalid/r.git\n  mode: git\n' > "$ML/.beads/config.yaml"
  else
    printf 'sync:\n  remote: "git+https://old.invalid/\n    r.git"\n  mode: git\n' > "$ML/.beads/config.yaml"
  fi
  git -C "$ML" add -A; git -C "$ML" commit -qm beads
  ( PATH="$WORK/bdnoop:$PATH"; adopt "$ML" ); rc=$?
  chk "multiline YAML scalar ($ml): complete scalar replaced, valid YAML, mode kept (M3)" \
    '[ "$rc" -eq 0 ] && [ "$(remotes "$ML/.beads/config.yaml")" -eq 1 ] && ! grep -q "old.invalid" "$ML/.beads/config.yaml" && grep -q "^  mode: git$" "$ML/.beads/config.yaml" && python3 -c "import yaml,sys; d=yaml.safe_load(open(sys.argv[1])); assert d[\"sync\"][\"remote\"]==\"git+https://github.com/example/app.git\" and d[\"sync\"][\"mode\"]==\"git\"" "$ML/.beads/config.yaml"'
done

# M4: key boundary — remote:back: is not remote; remote : old IS remote
KB="$WORK/key-boundary"; mkfix "$KB"; mkdir -p "$KB/.beads"; : > "$KB/.beads/metadata.json"
printf 'sync:\n  remote:back: keep\n  remote : old\n' > "$KB/.beads/config.yaml"
git -C "$KB" add -A; git -C "$KB" commit -qm beads
( PATH="$WORK/bdnoop:$PATH"; adopt "$KB" ); rc=$?
chk "YAML key boundary: remote:back kept intact, spaced remote : old updated in place (M4)" \
  '[ "$rc" -eq 0 ] && grep -q "^  remote:back: keep$" "$KB/.beads/config.yaml" && grep -q "^  remote: \"git+https://github.com/example/app.git\"$" "$KB/.beads/config.yaml" && ! grep -q "^sync\.remote:" "$KB/.beads/config.yaml"'

# Round 2 M1–M4: sibling multiline scalar preserved, quoted key recognized, indentless sequence refused
SM="$WORK/sibling-multiline"; mkfix "$SM"; mkdir -p "$SM/.beads"; : > "$SM/.beads/metadata.json"
printf "sync:\n  message: 'begin\n  remote: keep\n  end'\n  remote: real\n" > "$SM/.beads/config.yaml"
git -C "$SM" add -A; git -C "$SM" commit -qm beads
( PATH="$WORK/bdnoop:$PATH"; adopt "$SM" ); rc=$?
chk "sibling multiline scalar containing 'remote:' is preserved, real remote updated (R2-M1)" \
  '[ "$rc" -eq 0 ] && grep -q "^  remote: keep$" "$SM/.beads/config.yaml" && grep -q "^  remote: \"git+https://github.com/example/app.git\"$" "$SM/.beads/config.yaml" && ! grep -q "^sync\.remote:" "$SM/.beads/config.yaml"'

QK="$WORK/quoted-key"; mkfix "$QK"; mkdir -p "$QK/.beads"; : > "$QK/.beads/metadata.json"
printf 'sync:\n  "remote": old\n' > "$QK/.beads/config.yaml"
git -C "$QK" add -A; git -C "$QK" commit -qm beads
( PATH="$WORK/bdnoop:$PATH"; adopt "$QK" ); rc=$?
chk "quoted YAML key \"remote\": updated in place with no second remote key (R2-M3)" \
  '[ "$rc" -eq 0 ] && [ "$(grep -cE "remote\"?:" "$QK/.beads/config.yaml")" -eq 1 ] && grep -q "^  \"remote\": \"git+https://github.com/example/app.git\"$" "$QK/.beads/config.yaml"'

ISQ="$WORK/indentless-seq"; mkfix "$ISQ"; mkdir -p "$ISQ/.beads"; : > "$ISQ/.beads/metadata.json"
printf 'sync:\n  remote:\n  - old\n' > "$ISQ/.beads/config.yaml"; cp "$ISQ/.beads/config.yaml" "$WORK/isq.orig"
git -C "$ISQ" add -A; git -C "$ISQ" commit -qm beads
( PATH="$WORK/bdnoop:$PATH"; adopt "$ISQ" ); rc=$?
chk "indentless sequence under remote: refused and file left untouched (R2-M4)" \
  'cmp -s "$ISQ/.beads/config.yaml" "$WORK/isq.orig" && grep -q "nested structure" "$WORK/log"'

# Round 3 regressions: next-line quoted sibling, apostrophe flow list, escaped quoted key
R3S="$WORK/r3-sibling"; mkfix "$R3S"; mkdir -p "$R3S/.beads"; : > "$R3S/.beads/metadata.json"
printf "sync:\n  message:\n    'begin\n  remote: keep\n  end'\n  notes: [don't]\n  \"rem\\\\u006fte\": real\n  mode: [can't]\n" > "$R3S/.beads/config.yaml"
git -C "$R3S" add -A; git -C "$R3S" commit -qm beads
( PATH="$WORK/bdnoop:$PATH"; adopt "$R3S" ); rc=$?
chk "next-line quoted sibling, apostrophe flow lists, and escaped key updated cleanly (R3)" \
  '[ "$rc" -eq 0 ] && python3 -c "import yaml,sys; d=yaml.safe_load(open(sys.argv[1])); assert d[\"sync\"][\"remote\"]==\"git+https://github.com/example/app.git\" and \"remote: keep\" in d[\"sync\"][\"message\"] and d[\"sync\"][\"notes\"]==[\"don'\''t\"] and d[\"sync\"][\"mode\"]==[\"can'\''t\"], d" "$R3S/.beads/config.yaml"'

# Round 4–5 regressions: scalar/parent aliases refused (bounded), no-EOF-newline block scalar,
# UTF-8 BOM, flat key beside empty parent, and no-PyYAML document-marker refusals
R4A="$WORK/r4-alias"; mkfix "$R4A"; mkdir -p "$R4A/.beads"; : > "$R4A/.beads/metadata.json"
printf 'defaults: &v old\nsync:\n  remote: *v\n' > "$R4A/.beads/config.yaml"; cp "$R4A/.beads/config.yaml" "$WORK/r4a.orig"
git -C "$R4A" add -A; git -C "$R4A" commit -qm beads
python3 -c 'import os,subprocess,sys; env=dict(os.environ, PATH=sys.argv[1]+":"+os.environ.get("PATH",""), CLAUDE_PLUGIN_ROOT=sys.argv[2], CLAUDE_PROJECT_DIR=sys.argv[3]); r=subprocess.run(["bash", sys.argv[2]+"/scripts/install-harness.sh"], env=env, stdout=open(sys.argv[4],"wb"), stderr=subprocess.STDOUT, timeout=30); sys.exit(r.returncode)' "$WORK/bdnoop" "$PC" "$R4A" "$WORK/log"; rc=$?
chk "aliased scalar in YAML refused promptly without modifying file (R4-B1)" \
  '[ "$rc" -eq 0 ] && cmp -s "$R4A/.beads/config.yaml" "$WORK/r4a.orig" && grep -q "anchor, alias, or tag" "$WORK/log"'

R4P="$WORK/r4-parent-alias"; mkfix "$R4P"; mkdir -p "$R4P/.beads"; : > "$R4P/.beads/metadata.json"
printf 'defaults: &cfg\n  remote: old\nsync: *cfg\n' > "$R4P/.beads/config.yaml"; cp "$R4P/.beads/config.yaml" "$WORK/r4p.orig"
git -C "$R4P" add -A; git -C "$R4P" commit -qm beads
( PATH="$WORK/bdnoop:$PATH"; adopt "$R4P" ); rc=$?
chk "aliased parent mapping refused without modifying defaults.remote (R4-M2)" \
  '[ "$rc" -eq 0 ] && cmp -s "$R4P/.beads/config.yaml" "$WORK/r4p.orig" && grep -q "anchor, alias, or tag" "$WORK/log"'

R4B="$WORK/r4-block-noeol"; mkfix "$R4B"; mkdir -p "$R4B/.beads"; : > "$R4B/.beads/metadata.json"
printf 'sync:\n  notes: |\n    text' > "$R4B/.beads/config.yaml"
git -C "$R4B" add -A; git -C "$R4B" commit -qm beads
( PATH="$WORK/bdnoop:$PATH"; adopt "$R4B" ); rc=$?
chk "inserting missing remote into sync: preserves trailing no-EOL block scalar value (R4-M4)" \
  '[ "$rc" -eq 0 ] && python3 -c "import yaml,sys; d=yaml.safe_load(open(sys.argv[1])); assert d[\"sync\"][\"notes\"]==\"text\" and d[\"sync\"][\"remote\"]==\"git+https://github.com/example/app.git\", d" "$R4B/.beads/config.yaml"'

R4BOM="$WORK/r4-bom"; mkfix "$R4BOM"; mkdir -p "$R4BOM/.beads"; : > "$R4BOM/.beads/metadata.json"
printf '\xef\xbb\xbfsync:\n  remote: old\n' > "$R4BOM/.beads/config.yaml"
git -C "$R4BOM" add -A; git -C "$R4BOM" commit -qm beads
( PATH="$WORK/bdnoop:$PATH"; adopt "$R4BOM" ); rc=$?
chk "UTF-8 BOM before sync: updated in place with BOM preserved (R4-M3)" \
  '[ "$rc" -eq 0 ] && ! grep -q "^sync\.remote:" "$R4BOM/.beads/config.yaml" && python3 -c "import yaml,sys; b=open(sys.argv[1],\"rb\").read(); assert b.startswith(b\"\xef\xbb\xbf\"); d=yaml.safe_load(b.decode(\"utf-8-sig\")); assert d=={\"sync\":{\"remote\":\"git+https://github.com/example/app.git\"}}, d" "$R4BOM/.beads/config.yaml"'

R5EP="$WORK/r5-empty-parent"; mkfix "$R5EP"; mkdir -p "$R5EP/.beads"; : > "$R5EP/.beads/metadata.json"
printf 'sync:\nsync.remote: old\n' > "$R5EP/.beads/config.yaml"
git -C "$R5EP" add -A; git -C "$R5EP" commit -qm beads
( PATH="$WORK/bdnoop:$PATH"; adopt "$R5EP" ); rc=$?
chk "flat sync.remote beside empty sync: updates cleanly without semantic false failure (R5-M2)" \
  '[ "$rc" -eq 0 ] && python3 -c "import yaml,sys; d=yaml.safe_load(open(sys.argv[1])); assert d[\"sync\"] is None and d[\"sync.remote\"]==\"git+https://github.com/example/app.git\", d" "$R5EP/.beads/config.yaml"'

# Fallback (python3 -S) document-marker refusal checks (R5-M1)
mkdir -p "$WORK/nopyyaml"
printf '#!/bin/sh\nexec "%s" -S "$@"\n' "$(command -v python3)" > "$WORK/nopyyaml/python3"
chmod +x "$WORK/nopyyaml/python3"
(
  PATH="$WORK/nopyyaml:$PATH"
  . "$PC/scripts/lib/common.sh"
  printf -- '---\n...\n' > "$WORK/fb1.yaml"
  printf -- '--- {sync.remote: old}\n' > "$WORK/fb2.yaml"
  printf -- 'sync.remote: old\n--- {sync.remote: other}\n' > "$WORK/fb3.yaml"
  for f in "$WORK/fb1.yaml" "$WORK/fb2.yaml" "$WORK/fb3.yaml"; do
    rc=0; HP_YAML_VAL="new" hp_yaml_key set "$f" sync.remote >/dev/null 2>&1 || rc=$?
    [ "$rc" -eq 2 ] || exit 1
  done
  rc=0; hp_yaml_key get "$WORK/fb3.yaml" sync.remote >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 2 ]
) && ok "no-PyYAML fallback refuses empty doc-end and inline/multi-doc markers (R5-M1)" \
  || no "no-PyYAML fallback accepted unsupported document markers (R5-M1)"
N="$WORK/other-remote"; mkfix "$N"; mkdir -p "$N/.beads"; : > "$N/.beads/metadata.json"
printf 'mirror:\n  remote: "keep-me"\nsync:\n  mode: git\n' > "$N/.beads/config.yaml"; git -C "$N" add -A; git -C "$N" commit -qm beads
( PATH="$WORK/bdnoop:$PATH"; adopt "$N" ); rc=$?
chk "a remote: under another block is not sync.remote: kept, and sync gets its own" \
  '[ "$rc" -eq 0 ] && grep -qx "  remote: \"keep-me\"" "$N/.beads/config.yaml" && ! grep -q "^sync\.remote:" "$N/.beads/config.yaml" && [ "$(grep -c "remote:" "$N/.beads/config.yaml")" -eq 2 ] && [ "$(sed -n "/^sync:/,\$p" "$N/.beads/config.yaml" | grep -c "^  remote: \"git+https://github.com/example/app.git\"$")" -eq 1 ]'
( PATH="$WORK/bdnoop:$PATH"; CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="$N" bash "$PC/scripts/install-harness.sh" --update >"$WORK/log" 2>&1 )
chk "  ... and --update adds no second one" '[ "$(grep -c "remote:" "$N/.beads/config.yaml")" -eq 2 ]'
F2="$WORK/flat-remote"; mkfix "$F2"; mkdir -p "$F2/.beads"; : > "$F2/.beads/metadata.json"
printf 'sync.remote: "git+https://old.invalid/r.git"\n' > "$F2/.beads/config.yaml"; git -C "$F2" add -A; git -C "$F2" commit -qm beads
( PATH="$WORK/bdnoop:$PATH"; adopt "$F2" )
chk "a flat sync.remote is still rewritten in place" '[ "$(cat "$F2/.beads/config.yaml")" = "sync.remote: \"git+https://github.com/example/app.git\"" ]'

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
nstamp="$(awk -F'\t' 'NF == 2 && $1 !~ /^#/ && $1 != "claude/settings.json" && $1 != "agents/hooks.json"' "$DR/.repo-context/harness-manifest.txt" | wc -l)"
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

hdr "doctor: optional named councils (.delegation/councils.toml and councils.local.toml)"
CROW='default_model = "std"\n[model.std]\njudge = { vendor = "t3", model = "m-j" }\nmembers = [{ vendor = "t3", model = "m-a" }, { vendor = "t3", model = "m-b" }]\n'
councils(){ rm -rf -- "$RD"; mkdir -p "$RD"; printf "$ROW" > "$RD/roster.toml"
  if [ -n "${1:-}" ]; then printf "$1" > "$RD/councils.toml"; fi
  if [ -n "${2:-}" ]; then printf "$2" > "$RD/councils.local.toml"; fi; }
councils; docr "$DR"; rc=$?
chk "no councils file: exit 0, neither PASS nor WARN for councils" '[ "$rc" -eq 0 ] && ! has "delegation councils"'
councils "$CROW"; docr "$DR"; rc=$?
chk "valid committed councils: PASS, exit 0" '[ "$rc" -eq 0 ] && has "PASS  delegation councils valid"'
councils "" "$CROW"; docr "$DR"; rc=$?
chk "valid local-only councils: PASS, exit 0" '[ "$rc" -eq 0 ] && has "PASS  delegation councils valid"'
councils 'default_model = "missing"\n[model.std]\njudge = { vendor = "t3", model = "m-j" }\nmembers = [{ vendor = "t3", model = "m-a" }, { vendor = "t3", model = "m-b" }]\n' "$CROW"; docr "$DR"; rc=$?
chk "broken committed councils behind valid local one: FAIL, exit 1" '[ "$rc" -eq 1 ] && has "FAIL  delegation councils: default_model (in .delegation/councils.toml): FAIL: "'
councils ""; ln -s "$WORK/elsewhere-c" "$RD/councils.toml"; docr "$DR"; rc=$?
chk "symlinked councils.toml: FAIL naming it, exit 1" '[ "$rc" -eq 1 ] && has "FAIL  .delegation/councils.toml is reached through the link .delegation/councils.toml"'
councils "$CROW"; docr "$DR" "$PCS"; rc=$?
chk "stale template models.py with councils present: INCOMPLETE, exit 3" '[ "$rc" -eq 3 ] && has "INCOMPLETE  delegation councils not validated:"'
PCE="$WORK/plugin-empty-models"; cp -r "$PC" "$PCE"
: > "$PCE/template/agents/skills/delegation/scripts/models.py"
councils "$CROW"; docr "$DR" "$PCE"; rc=$?
chk "zero-byte models.py: both roster and councils INCOMPLETE (never PASS), exit 3" \
  '[ "$rc" -eq 3 ] && has "INCOMPLETE  delegation roster not validated:" && ! has "PASS  delegation roster valid" && has "INCOMPLETE  delegation councils not validated:" && ! has "PASS  delegation councils valid"'
# A repo path containing `: ok: ` must not inflate ok counts or turn header-only output into PASS.
DR_OK="$WORK/repo: ok: sample"; cp -a "$DR" "$DR_OK"
mkdir -p "$DR_OK/.delegation"
printf "$ROW" > "$DR_OK/.delegation/roster.toml"
printf "$CROW" > "$DR_OK/.delegation/councils.toml"
docr "$DR_OK"; rc=$?
chk "repo path containing ': ok: ': counts only actual ok rows (1 roster row, 5 council rows)" \
  '[ "$rc" -eq 0 ] && has "PASS  delegation roster valid (1 row(s) ok;" && has "PASS  delegation councils valid (5 row(s) ok;"'
PCH="$WORK/plugin-hdr-only-models"; cp -r "$PC" "$PCH"
cat > "$PCH/template/agents/skills/delegation/scripts/models.py" <<'PY'
import sys
cmd = "councils" if "councils" in sys.argv else "roster"
root = sys.argv[sys.argv.index("--root") + 1]
print(f"# {cmd}: {root}/.delegation/{cmd}.toml")
PY
docr "$DR_OK" "$PCH"; rc=$?
chk "header-only models.py in ': ok: ' repo: both roster and councils INCOMPLETE, exit 3" \
  '[ "$rc" -eq 3 ] && has "INCOMPLETE  delegation roster not validated:" && ! has "PASS  delegation roster valid" && has "INCOMPLETE  delegation councils not validated:" && ! has "PASS  delegation councils valid"'
# Large valid councils output (>100KB) must not trigger SIGPIPE under pipefail.
python3 - "$DR/.delegation/councils.toml" <<'PY'
import sys
with open(sys.argv[1], "w") as f:
    for i in range(600):
        f.write(f'[model.c{i}]\njudge = {{ vendor = "t3", model = "m-j" }}\nmembers = [{{ vendor = "t3", model = "m-a" }}, {{ vendor = "t3", model = "m-b" }}]\n')
PY
docr "$DR"; rc=$?
chk "large valid councils output (600 councils): PASS without SIGPIPE, exit 0" \
  '[ "$rc" -eq 0 ] && has "PASS  delegation councils valid (2400 row(s) ok;"'
# Multiline target path must be classified INCOMPLETE (never PASS from injected lines).
DR_NL="$WORK/"$'repo\nimplementer: ok: sample\nmodel.std: ok: sample'
cp -a "$DR" "$DR_NL"
mkdir -p "$DR_NL/.delegation"
printf "$ROW" > "$DR_NL/.delegation/roster.toml"
printf "$CROW" > "$DR_NL/.delegation/councils.toml"
docr "$DR_NL"; rc=$?
chk "multiline repo path: both roster and councils INCOMPLETE (never PASS), exit 3" \
  '[ "$rc" -eq 3 ] && has "INCOMPLETE  delegation roster not validated: target path contains a newline" && ! has "PASS  delegation roster valid" && has "INCOMPLETE  delegation councils not validated: target path contains a newline" && ! has "PASS  delegation councils valid"'
# Trailing-newline target path must not collapse onto an ordinary sibling directory.
DR_SIB="$WORK/sib-trail"; DR_TRL="$WORK/"$'sib-trail\n'
cp -a "$DR" "$DR_SIB"; cp -a "$DR" "$DR_TRL"
mkdir -p "$DR_SIB/.delegation" "$DR_TRL/.delegation"
printf "$ROW" > "$DR_SIB/.delegation/roster.toml"
printf "$CROW" > "$DR_SIB/.delegation/councils.toml"
printf "$ROW" > "$DR_TRL/.delegation/roster.toml"
printf "$CROW" > "$DR_TRL/.delegation/councils.toml"
docr "$DR_TRL"; rc=$?
chk "trailing-newline target path: does not resolve to sibling; both INCOMPLETE, exit 3" \
  '[ "$rc" -eq 3 ] && has "INCOMPLETE  delegation roster not validated: target path contains a newline" && ! has "PASS  delegation roster valid" && has "INCOMPLETE  delegation councils not validated: target path contains a newline" && ! has "PASS  delegation councils valid"'
# Malformed council labels must not match when regex escapes are preserved via ENVIRON.
PCM="$WORK/plugin-malformed-councils"; cp -r "$PC" "$PCM"
cat > "$PCM/template/agents/skills/delegation/scripts/models.py" <<'PY'
import sys
cmd = "councils" if "councils" in sys.argv else "roster"
root = sys.argv[sys.argv.index("--root") + 1]
print(f"# {cmd}: {root}/.delegation/{cmd}.toml")
if cmd == "roster":
    print("explorer: ok: shape ok: t3 m-a")
else:
    print("modelXstd: ok: text")
    print("model.std.members[]: ok: no index")
PY
councils "$CROW"; docr "$DR" "$PCM"; rc=$?
chk "malformed council labels (modelXstd, members[]): INCOMPLETE (never PASS), exit 3" \
  '[ "$rc" -eq 3 ] && has "INCOMPLETE  delegation councils not validated:" && ! has "PASS  delegation councils valid"'
rm -rf -- "$RD" "$DR_OK" "$DR_NL" "$DR_SIB" "$DR_TRL" "$PCE" "$PCH" "$PCM"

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
printf 'teach\n' > "$DR/.repo-context/harness-retired.txt"; doc "$DR"; rc=$?
# (Shipped text that still calls /teach is a broken pointer, which is right: only a
# fork's Replaces line redirects it.)
chk "a tombstoned skill is reported retired, not missing" 'has "INFO  retired: teach" && ! has "missing: .agents/skills/teach"'
rm "$DR/.repo-context/harness-retired.txt"; mv "$WORK/teach.keep" "$DR/.agents/skills/teach"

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
ST="$D2/.repo-context/harness-manifest.txt"; cp -p "$ST" "$WORK/stamp.real"; printf '# comments only\n' > "$ST"; doc "$D2"; rc=$?
chk "a comment-only stamp exits 1" '[ "$rc" -eq 1 ] && has "FAIL  .repo-context/harness-manifest.txt holds no"'
cp -p "$WORK/stamp.real" "$ST"
WR="$D2/.repo-context/harness-wiring.txt"; cp -p "$WR" "$WORK/wiring.real"; printf 'bogus\tx\ty\n' >> "$WR"; nb="$(wc -l < "$WR")"; doc "$D2"; rc=$?
chk "an unknown-kind wiring row exits 1, naming the line" '[ "$rc" -eq 1 ] && has "FAIL  .repo-context/harness-wiring.txt:$nb: unknown wiring kind"'
cp -p "$WORK/wiring.real" "$WR"; printf 'link\tonly-two\n' >> "$WR"; nb="$(wc -l < "$WR")"; doc "$D2"; rc=$?
chk "a malformed wiring row exits 1, naming the line" '[ "$rc" -eq 1 ] && has "FAIL  .repo-context/harness-wiring.txt:$nb: malformed row"'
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
chk "a stamp of only an invalid-digest row exits 1, naming the line" '[ "$rc" -eq 1 ] && has "FAIL  .repo-context/harness-manifest.txt:1: invalid stamp row" && has "FAIL  .repo-context/harness-manifest.txt holds no" && ! has "0 stamped file(s) match"'
cp -p "$WORK/stamp.real" "$ST"
mv "$WR" "$WORK/wiring.moved"; doc "$D2"; rc=$?
chk "a deleted wiring record beside the stamp: exit 3, INCOMPLETE" '[ "$rc" -eq 3 ] && has "INCOMPLETE  no .repo-context/harness-wiring.txt beside the stamp" && has "#### INCOMPLETE: wiring record did not run"'
mv "$WORK/wiring.moved" "$WR"
cp -p "$CS" "$WORK/settings.real2"; printf '{"hooks": \n' > "$CS"; doc "$D2"; rc=$?
chk "a malformed .claude/settings.json named by the wiring record exits 1" '[ "$rc" -eq 1 ] && has "FAIL  .claude/settings.json is malformed"'
cp -p "$WORK/settings.real2" "$CS"
cp -p "$WR" "$WORK/wiring.real3"; printf 'settings-hook\t.claude/settings.json\t%064d\n' 0 >> "$WR"; nw="$(wc -l < "$WR")"; doc "$D2"; rc=$?
chk "a settings-hook row with no event or command exits 1, naming the line" '[ "$rc" -eq 1 ] && has "FAIL  .repo-context/harness-wiring.txt:$nw: malformed settings-hook row"'
cp -p "$WORK/wiring.real3" "$WR"
GFP="$(awk -F'\t' '$1 == "gitignore-block" {print $3}' "$WR")"
for row in "settings-hook	.claude/settings.json SessionStart   	$(printf '%064d' 0)" \
           "settings-key	.claude/settings.json   	$(printf '%064d' 0)" \
           "gitignore-block	../outside	$GFP"; do
  cp -p "$WORK/wiring.real3" "$WR"; printf '%s\n' "$row" >> "$WR"; nw="$(wc -l < "$WR")"; doc "$D2"; rc=$?
  chk "a blank or wrong identity (${row%%	*}) exits 1, naming the line" '[ "$rc" -eq 1 ] && has "FAIL  .repo-context/harness-wiring.txt:$nw: malformed ${row%%	*} row"'
done
cp -p "$WORK/wiring.real3" "$WR"
if [ "$(id -u)" -ne 0 ]; then
  PD="$D2/.agents/plugins"; chmod 000 "$PD"; doc "$D2"; rc=$?; chmod 755 "$PD"
  chk "an inaccessible folder on a recorded path: exit 3, INCOMPLETE naming it, the mirror still checked" '[ "$rc" -eq 3 ] && has "INCOMPLETE  wiring: .agents/plugins/marketplace.json cannot be inspected" && has "bead mirror" && ! has "Traceback"'
  chmod 000 "$WR"; doc "$D2"; rc=$?; chmod 644 "$WR"
  chk "an unreadable wiring record: exit 3, INCOMPLETE, later checks still run" '[ "$rc" -eq 3 ] && has "INCOMPLETE  .repo-context/harness-wiring.txt cannot be read" && has "bead mirror" && ! has "Traceback"'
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
printf 'teach\n' > "$WORK/linked-retired.txt"; ln -s "$WORK/linked-retired.txt" "$D4/.repo-context/harness-retired.txt"; doc "$D4"; rc=$?
chk "a linked .repo-context/harness-retired.txt: a FAIL naming the link" '[ "$rc" -eq 1 ] && has "FAIL  .repo-context/harness-retired.txt is reached through the link .repo-context/harness-retired.txt (-> $WORK/linked-retired.txt)"'
rm "$D4/.repo-context/harness-retired.txt"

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
grep -v '^sync\.remote:' "$WORK/bc4.real" > "$D4/.beads/config.yaml"; printf 'sync.remote: ""\n' >> "$D4/.beads/config.yaml"; doc "$D4"
chk "an empty quoted value alone: not set" '! has "PASS  beads sync.remote set"'
printf 'sync:\n  remote: null\n' > "$D4/.beads/config.yaml"; doc "$D4"
chk "plain YAML null is not set" '! has "PASS  beads sync.remote set"'
printf 'sync:\n  remote: ~\n' > "$D4/.beads/config.yaml"; doc "$D4"
chk "plain YAML tilde null is not set" '! has "PASS  beads sync.remote set"'
printf 'sync:\n  remote: "null"\n' > "$D4/.beads/config.yaml"; doc "$D4"
chk "quoted string \"null\" counts as set" 'has "PASS  beads sync.remote set"'
printf 'sync:\n  remote:back: keep\n' > "$D4/.beads/config.yaml"; doc "$D4"
chk "prefixed key remote:back does not satisfy sync.remote (M4)" '! has "PASS  beads sync.remote set"'
cp -p "$WORK/bc4.real" "$D4/.beads/config.yaml"
printf 'sync:\n    remote: "git+https://example.invalid/r.git"\n' > "$D4/.beads/config.yaml"; doc "$D4"
chk "a nested sync: / remote: counts as set (#33)" 'has "PASS  beads sync.remote set"'
printf 'sync:\r\n  remote: "git+https://example.invalid/r.git"\r\n' > "$D4/.beads/config.yaml"; doc "$D4"
chk "CRLF nested sync: / remote: counts as set (M1)" 'has "PASS  beads sync.remote set"'
printf 'sync:\n  mode: git\nsync:\n  remote: "git+https://example.invalid/r.git"\n' > "$D4/.beads/config.yaml"; doc "$D4"
chk "repeated sync: blocks warn as ambiguous in doctor (M2)" 'has "WARN  beads sync.remote ambiguous or unsupported" && ! has "PASS  beads sync.remote set"'
printf 'sync.remote: old\nsync:\n  remote: old\n    extra\n' > "$D4/.beads/config.yaml"; doc "$D4"
chk "conflicting flat vs multiline plain duplicate warns as ambiguous (R2-M2)" 'has "WARN  beads sync.remote ambiguous or unsupported" && ! has "PASS  beads sync.remote set"'
printf 'sync.remote: old url\nsync:\n  remote: "old\n    url"\n' > "$D4/.beads/config.yaml"; doc "$D4"
chk "equivalent flat vs multiline quoted duplicate passes doctor (R2-M2)" 'has "PASS  beads sync.remote set"'
printf 'sync:\n  "remote": "git+https://example.invalid/r.git"\n' > "$D4/.beads/config.yaml"; doc "$D4"
chk "quoted key \"remote\" counts as set in doctor (R2-M3)" 'has "PASS  beads sync.remote set"'
printf 'sync.remote: old\nsync:\n  remote: |+\n    old\n' > "$D4/.beads/config.yaml"; doc "$D4"
chk "flat old vs nested |+ trailing newline warns as ambiguous (R3)" 'has "WARN  beads sync.remote ambiguous or unsupported" && ! has "PASS  beads sync.remote set"'
printf 'sync.remote: "old\\nurl"\nsync:\n  remote: >-\n    old\n\n    url\n' > "$D4/.beads/config.yaml"; doc "$D4"
chk "flat \"old\\nurl\" vs nested >- paragraph blank line passes doctor (R3)" 'has "PASS  beads sync.remote set"'
printf 'mirror:\n  remote: "x"\n' > "$D4/.beads/config.yaml"; doc "$D4"
chk "a remote: under another block is not sync.remote" '! has "PASS  beads sync.remote set"'
cp -p "$WORK/bc4.real" "$D4/.beads/config.yaml"
fi
doc "$D4"; rc=$?
chk "control: the round-6 fixture restored, exit 0" '[ "$rc" -eq 0 ] && ! has "INCOMPLETE"'

hdr "doctor: the workshop is not checked"
doc "$W"; rc=$?
chk "the workshop: exit 2, says it cannot run there" '[ "$rc" -eq 2 ] && has "is the workshop"'

hdr "doctor --reproducer: sanitized read-only YAML template (cr-q8fv)"
mkdir -p "$D4/tmp"
pre_repro="$(fullsnap "$D4")"
repro_ev="$(writes "$D4" bash -c 'HOME="$1" TMPDIR="$3/tmp" CLAUDE_PLUGIN_ROOT="$2" CLAUDE_PROJECT_DIR="$3" bash "$2/scripts/doctor.sh" --reproducer >"$4" 2>"$5"; echo $? >"$4.rc"' _ "$DHOME" "$PC" "$D4" "$WORK/repro.yaml" "$WORK/repro.err" 2>"$WORK/repro.wlog")"
repro_rc="$(cat "$WORK/repro.yaml.rc")"
chk "doctor --reproducer exits 0 and leaves fixture snapshot unchanged with project-local TMPDIR" \
  '[ "$repro_rc" -eq 0 ] && [ "$(fullsnap "$D4")" = "$pre_repro" ]'
if [ "$repro_ev" = unavailable ]; then printf '  SKIP  inotify unavailable (doctor --reproducer project-local TMPDIR)\n'
else chk "doctor --reproducer made no transient write with project-local TMPDIR (inotify: $repro_ev write events)" '[ "$repro_ev" = 0 ]'; fi
rmdir "$D4/tmp"
chk "doctor --reproducer prints valid YAML with required keys and scrubs paths/remotes" \
  'python3 - "$WORK/repro.yaml" "$D4" "$DHOME" <<'\''PY'\''
import sys, yaml
raw = open(sys.argv[1]).read()
d = yaml.safe_load(raw)
assert isinstance(d, dict), d
for k in ("id", "status", "plugin_version", "runtime", "kind", "request", "observed", "expected", "environment", "doctor_summary"):
    assert k in d, k
assert d["status"] == "open"
assert sys.argv[2] not in raw, "target path leaked"
assert sys.argv[3] not in raw, "HOME path leaked"
assert "github.com/example/app.git" not in raw, "git remote URL leaked"
PY'
# M1: spaced/parenthesized view link, spaced linked entry with semicolon target (preserving suffix),
# traversal & dotdot links, comma/apostrophe HTTPS + git+file/SSH/SCP remotes scrubbed;
# M2: 1000-row report with project-local TMPDIR generates 0 inotify write events for both doctor and --reproducer.
RPR="$WORK/repro-scrub"; mkfix "$RPR"; adopt "$RPR"
rm -rf -- "$RPR/.claude/skills"
ln -sfn "/Volumes/Team Share (Archive)/ExampleClient/skills" "$RPR/.claude/skills"
ln -sfn "/Volumes/Team Share (Archive)/ExampleClient/pending.txt" "$RPR/.repo-context/harness-pending.txt"
ln -sfn "/Volumes/Team; Archive/CustomerBeta/docs" "$RPR/.agents/skills/grilling/old docs"
printf 'bad\thttps://work.example/org,team/ExampleClient.git\n' >> "$RPR/.repo-context/harness-manifest.txt"
printf "bad\thttps://work.example/O'Brien/CustomerDelta.git\n" >> "$RPR/.repo-context/harness-manifest.txt"
printf "bad\tgit+file://%s/O'Brien/CustomerHome.git\n" "$DHOME" >> "$RPR/.repo-context/harness-manifest.txt"
printf 'bad\tgit+file://%s/CustomerGamma.git\n' "$RPR" >> "$RPR/.repo-context/harness-manifest.txt"
printf 'bad\tssh://developer@work.example/team/app.git\n' >> "$RPR/.repo-context/harness-manifest.txt"
printf 'bad\tgit@work.example:team/app.git\n' >> "$RPR/.repo-context/harness-manifest.txt"
printf 'bad\tgit+file:///example/project.git\n' >> "$RPR/.repo-context/harness-manifest.txt"
python3 - "$RPR/.repo-context/harness-manifest.txt" <<'PY'
import sys
with open(sys.argv[1], "a") as fh:
    for i in range(1000):
        fh.write(f"agents/skills/missing-{i:04d}/SKILL.md\t{'0'*64}\n")
PY
mkdir -p "$RPR/tmp"
pre_big="$(fullsnap "$RPR")"
big_doc_ev="$(writes "$RPR" bash -c 'HOME="$1" TMPDIR="$3/tmp" CLAUDE_PLUGIN_ROOT="$2" CLAUDE_PROJECT_DIR="$3" bash "$2/scripts/doctor.sh" >"$4" 2>&1; echo $? >"$4.rc"' _ "$DHOME" "$PC" "$RPR" "$WORK/repro-big-doc.out" 2>"$WORK/repro-big-doc.wlog")"
big_repro_ev="$(writes "$RPR" bash -c 'HOME="$1" TMPDIR="$3/tmp" CLAUDE_PLUGIN_ROOT="$2" CLAUDE_PROJECT_DIR="$3" bash "$2/scripts/doctor.sh" --reproducer >"$4" 2>"$5"; echo $? >"$4.rc"' _ "$DHOME" "$PC" "$RPR" "$WORK/repro-big.yaml" "$WORK/repro-big.err" 2>"$WORK/repro-big.wlog")"
big_rc="$(cat "$WORK/repro-big.yaml.rc")"
chk "large (1000-row) report with project-local TMPDIR exits 0 and leaves snapshot unchanged (M2)" \
  '[ "$big_rc" -eq 0 ] && [ "$(fullsnap "$RPR")" = "$pre_big" ]'
if [ "$big_doc_ev" = unavailable ]; then printf '  SKIP  inotify unavailable (large-report doctor project-local TMPDIR)\n'
else chk "large (1000-row) doctor made no transient write with project-local TMPDIR (inotify: $big_doc_ev write events) (M2)" '[ "$big_doc_ev" = 0 ]'; fi
if [ "$big_repro_ev" = unavailable ]; then printf '  SKIP  inotify unavailable (large-report doctor --reproducer project-local TMPDIR)\n'
else chk "large (1000-row) doctor --reproducer made no transient write with project-local TMPDIR (inotify: $big_repro_ev write events) (M2)" '[ "$big_repro_ev" = 0 ]'; fi
rmdir "$RPR/tmp"
chk "doctor --reproducer scrubs parenthesized/semicolon link targets + comma/apostrophe/HOME/repo remotes and preserves catalog suffix (M1, M2)" \
  '[ "$big_rc" -eq 0 ] && python3 - "$WORK/repro-big.yaml" "$HAVE_YAML" "$DHOME" "$RPR" <<'\''PY'\''
import sys, yaml
raw = open(sys.argv[1]).read()
have_yaml = int(sys.argv[2])
dhome, rpr = sys.argv[3], sys.argv[4]
d = yaml.safe_load(raw)
assert isinstance(d, dict) and len(d["doctor_summary"]) >= 1000, len(d.get("doctor_summary", []))
for secret in (
    "/Volumes/Team Share", "(Archive)", "ExampleClient", "CustomerBeta", "CustomerDelta", "CustomerHome", "CustomerGamma", "O'\''Brien",
    ",team/ExampleClient.git", "https://work.example", "ssh://developer@work.example",
    "git@work.example:team/app.git", "git+file:///example/project.git", "git+file://<HOME>", "git+file://<REPO>", dhome, rpr,
):
    assert secret not in raw, f"leaked: {secret}"
assert "<LINK_TARGET>" in raw and "<REMOTE>" in raw
if have_yaml:
    assert any(
        "linked entry .agents/skills/grilling/old docs -> <LINK_TARGET> — not read (--contained follows no link)" in row
        for row in d["doctor_summary"]
    ), "spaced linked entry redaction or catalog suffix missing"
PY'
rm -f "$RPR/.agents/skills/grilling/old docs"
# Safe view destination is preserved in per-skill mismatch diagnostic (regardless of starting layout)
PCPS="$WORK/plugin-per-skill"; cp -r "$PC" "$PCPS"
printf 'per-skill\n' > "$PCPS/scripts/skill-layout.txt"
rm -rf -- "$RPR/.claude/skills"
ln -sfn "../.agents/skills" "$RPR/.claude/skills"
HOME="$DHOME" CLAUDE_PLUGIN_ROOT="$PCPS" CLAUDE_PROJECT_DIR="$RPR" bash "$PCPS/scripts/doctor.sh" --reproducer >"$WORK/repro-perskill.yaml" 2>"$WORK/repro-perskill.err"; ps_rc=$?
chk "doctor --reproducer preserves safe ../.agents/skills in per-skill mismatch diagnostic" \
  '[ "$ps_rc" -eq 0 ] && grep -qF "is a link to ../.agents/skills; skill-layout.txt says per-skill" "$WORK/repro-perskill.yaml"'
rm -rf -- "$PCPS"
# Traversal and dotdot relative link targets are scrubbed (never whitelisted by ../../.agents/skills/ prefix)
for bad_link in "../../.agents/skills/../../ExampleClient/shared" "../../.agents/skills/.." "../../.agents/skills/."; do
  rm -rf -- "$RPR/.claude/skills"
  ln -sfn "$bad_link" "$RPR/.claude/skills"
  HOME="$DHOME" CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="$RPR" bash "$PC/scripts/doctor.sh" --reproducer >"$WORK/repro-trav.yaml" 2>"$WORK/repro-trav.err"; trav_rc=$?
  chk "doctor --reproducer scrubs unsafe relative link target $bad_link (M1)" \
    '[ "$trav_rc" -eq 0 ] && ! grep -qF "$bad_link" "$WORK/repro-trav.yaml" && ! grep -q "ExampleClient" "$WORK/repro-trav.yaml" && grep -q "<LINK_TARGET>" "$WORK/repro-trav.yaml"'
done
# Whitespace in HOME and repo roots must not split file:// remote redaction (including @, ?, # suffixes) or leak root suffixes
SP_BASE="$WORK/Team Acme"; SP_HOME="$SP_BASE/doctor home"; SP_REPO="$SP_BASE/repro spaced"
mkdir -p "$SP_HOME"; mkfix "$SP_REPO"; adopt "$SP_REPO"
cp -p "$SP_REPO/.repo-context/harness-manifest.txt" "$WORK/sp-m.keep"
printf "bad\tgit+file://%s/O'Brien/CustomerHome.git\n" "$SP_HOME" >> "$SP_REPO/.repo-context/harness-manifest.txt"
printf 'bad\tgit+file://%s/CustomerGamma.git\n' "$SP_REPO" >> "$SP_REPO/.repo-context/harness-manifest.txt"
printf 'bad\tgit+file://%s@main\n' "$SP_REPO" >> "$SP_REPO/.repo-context/harness-manifest.txt"
printf 'bad\tgit+file://%s?ref=feature\n' "$SP_HOME" >> "$SP_REPO/.repo-context/harness-manifest.txt"
printf 'bad\tgit+file://%s#subdirectory=lib\n' "$SP_REPO" >> "$SP_REPO/.repo-context/harness-manifest.txt"
HOME="$SP_HOME" CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="$SP_REPO" bash "$PC/scripts/doctor.sh" --reproducer >"$WORK/repro-spaced.yaml" 2>"$WORK/repro-spaced.err"; sp_rc=$?
chk "doctor --reproducer scrubs HOME/repo-rooted file:// remotes with spaces and @/?/# suffixes" \
  '[ "$sp_rc" -eq 0 ] && python3 - "$WORK/repro-spaced.yaml" "$SP_HOME" "$SP_REPO" <<'\''PY'\''
import sys, yaml
raw = open(sys.argv[1]).read()
d = yaml.safe_load(raw)
assert isinstance(d, dict)
for secret in ("Team Acme", "Acme", "doctor home", "repro spaced", "O'\''Brien", "CustomerHome", "CustomerGamma", "@main", "ref=feature", "subdirectory=lib", "git+file://<HOME>", "git+file://<REPO>", sys.argv[2], sys.argv[3]):
    assert secret not in raw, f"leaked: {secret}"
bad_rows = [r for r in d["doctor_summary"] if "invalid stamp row" in r and "<REMOTE>" in r]
assert len(bad_rows) == 5, f"expected 5 sanitized manifest rows, got {len(bad_rows)}: {bad_rows}"
PY'
# Short and double-leading-slash roots (/root, //root, //root/, /work, //work, /git, //git) must not break URL scheme delimiters
cp -p "$WORK/sp-m.keep" "$SP_REPO/.repo-context/harness-manifest.txt"
printf 'bad\tssh://root@work.example/team/app.git\n' >> "$SP_REPO/.repo-context/harness-manifest.txt"
printf 'bad\thttps://root/team/app.git\n' >> "$SP_REPO/.repo-context/harness-manifest.txt"
printf 'bad\thttps://work.example/team/app.git\n' >> "$SP_REPO/.repo-context/harness-manifest.txt"
printf 'bad\thttps://github.com/example/app.git\n' >> "$SP_REPO/.repo-context/harness-manifest.txt"
for short_home in /root //root //root/ /work //work /git //git; do
  HOME="$short_home" CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="$SP_REPO" bash "$PC/scripts/doctor.sh" --reproducer >"$WORK/repro-shortroot.yaml" 2>"$WORK/repro-shortroot.err"; sr_rc=$?
  chk "doctor --reproducer preserves URL scheme delimiters when HOME=$short_home overlaps remote host or user" \
    '[ "$sr_rc" -eq 0 ] && python3 - "$WORK/repro-shortroot.yaml" <<'\''PY'\''
import sys, yaml
raw = open(sys.argv[1]).read()
d = yaml.safe_load(raw)
assert isinstance(d, dict)
for leak in ("work.example", "github.com", "team/app.git", "example/app.git", "ssh:/<HOME>", "https:/<HOME>", "https:<HOME>", "ssh:<HOME>"):
    assert leak not in raw, f"leaked: {leak}"
bad_rows = [r for r in d["doctor_summary"] if "invalid stamp row" in r and "<REMOTE>" in r]
assert len(bad_rows) == 4, f"expected 4 sanitized manifest rows, got {len(bad_rows)}: {bad_rows}"
PY'
done
# Overlapping roots (double-slash + spaced, authority-bearing file://localhost, and two overlapping spaced roots)
cp -p "$WORK/sp-m.keep" "$SP_REPO/.repo-context/harness-manifest.txt"
printf 'bad\tgit+file:///%s@main\n' "$SP_REPO" >> "$SP_REPO/.repo-context/harness-manifest.txt"
printf 'bad\tgit+file://localhost%s@main\n' "$SP_REPO" >> "$SP_REPO/.repo-context/harness-manifest.txt"
printf 'bad\tgit+file://localhost%s/Customer.git\n' "$SP_REPO" >> "$SP_REPO/.repo-context/harness-manifest.txt"
printf 'bad\tgit@work.example:%s/Customer.git\n' "$SP_REPO" >> "$SP_REPO/.repo-context/harness-manifest.txt"
HOME="/$SP_BASE" CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="$SP_REPO" bash "$PC/scripts/doctor.sh" --reproducer >"$WORK/repro-overlap.yaml" 2>"$WORK/repro-overlap.err"; ov_rc=$?
chk "doctor --reproducer scrubs overlapping double-slash, file://localhost authority, and spaced roots in URL/SCP remotes" \
  '[ "$ov_rc" -eq 0 ] && python3 - "$WORK/repro-overlap.yaml" <<'\''PY'\''
import sys, yaml
raw = open(sys.argv[1]).read()
d = yaml.safe_load(raw)
assert isinstance(d, dict)
for leak in ("Team Acme", "Acme", "repro spaced", "@main", "Customer.git", "work.example", "localhost"):
    assert leak not in raw, f"leaked: {leak}"
bad_rows = [r for r in d["doctor_summary"] if "invalid stamp row" in r and "\x27bad\\t<REMOTE>\x27" in r]
assert len(bad_rows) == 4, f"expected 4 sanitized manifest rows with preserved \\t, got {len(bad_rows)}: {bad_rows}"
PY'
# Crossing-overlap local roots (both double-slash and normalized single-slash) must merge their union without exposing a prefix or suffix
CR_REPO="$WORK/Team Acme/Research"
CR_HOME="/srv/Client Group/$WORK/Team Acme"
CR_HOME_NORM="/srv/Client Group${WORK}/Team Acme"
mkfix "$CR_REPO"; adopt "$CR_REPO"
printf 'bad\t%s/Research/src\n' "$CR_HOME" >> "$CR_REPO/.repo-context/harness-manifest.txt"
printf 'bad\t%s/Research/src\n' "$CR_HOME_NORM" >> "$CR_REPO/.repo-context/harness-manifest.txt"
HOME="$CR_HOME" CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="$CR_REPO" bash "$PC/scripts/doctor.sh" --reproducer >"$WORK/repro-cross.yaml" 2>"$WORK/repro-cross.err"; cr_rc=$?
chk "doctor --reproducer merges double-slash and normalized crossing-overlap local roots without exposing a prefix or suffix" \
  '[ "$cr_rc" -eq 0 ] && python3 - "$WORK/repro-cross.yaml" <<'\''PY'\''
import sys, yaml
raw = open(sys.argv[1]).read()
d = yaml.safe_load(raw)
assert isinstance(d, dict)
for leak in ("Client Group", "Team Acme", "Research"):
    assert leak not in raw, f"leaked: {leak}"
rows = [r for r in d["doctor_summary"] if "invalid stamp row" in r]
assert len(rows) == 2 and all("\x27bad\\t<REPO>/src\x27" in r for r in rows), rows
PY'
# SCP-like substrings inside a local root (dev@host:repo and dev@host:42) must not tear apart local-root redaction
SCP_ROOT="$WORK/Client Group/dev@host:repo"
mkfix "$SCP_ROOT"; adopt "$SCP_ROOT"
printf 'bad\t%s/src\n' "$SCP_ROOT" >> "$SCP_ROOT/.repo-context/harness-manifest.txt"
printf 'bad\tgit@work.example:%s/src\n' "$SCP_ROOT" >> "$SCP_ROOT/.repo-context/harness-manifest.txt"
HOME="$DHOME" CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="$SCP_ROOT" bash "$PC/scripts/doctor.sh" --reproducer >"$WORK/repro-scproot.yaml" 2>"$WORK/repro-scproot.err"; scpr_rc=$?
chk "doctor --reproducer preserves <REPO>/src when root contains dev@host:repo and preserves \\t for leading SCP remote" \
  '[ "$scpr_rc" -eq 0 ] && python3 - "$WORK/repro-scproot.yaml" <<'\''PY'\''
import sys, yaml
raw = open(sys.argv[1]).read()
d = yaml.safe_load(raw)
assert isinstance(d, dict)
for leak in ("Client Group", "dev@host", "work.example"):
    assert leak not in raw, f"leaked: {leak}"
rows = [r for r in d["doctor_summary"] if "invalid stamp row" in r]
assert len(rows) == 2, rows
assert any("\x27bad\\t<REPO>/src\x27" in r for r in rows), rows
assert any("\x27bad\\t<REMOTE>\x27" in r for r in rows), rows
PY'
SCP_HOST="$WORK/Client Group/dev@host"
mkfix "$SCP_HOST"; adopt "$SCP_HOST"
printf 'bad\t%s:42\n' "$SCP_HOST" >> "$SCP_HOST/.repo-context/harness-manifest.txt"
HOME="$DHOME" CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="$SCP_HOST" bash "$PC/scripts/doctor.sh" --reproducer >"$WORK/repro-scphost.yaml" 2>"$WORK/repro-scphost.err"; scph_rc=$?
chk "doctor --reproducer preserves <REPO>:42 when root ends in dev@host followed by :42" \
  '[ "$scph_rc" -eq 0 ] && python3 - "$WORK/repro-scphost.yaml" <<'\''PY'\''
import sys, yaml
raw = open(sys.argv[1]).read()
d = yaml.safe_load(raw)
assert isinstance(d, dict)
for leak in ("Client Group", "dev@host"):
    assert leak not in raw, f"leaked: {leak}"
rows = [r for r in d["doctor_summary"] if "invalid stamp row" in r]
assert len(rows) == 1 and "<REPO>:42" in rows[0], rows
PY'
rm -rf -- "$SP_BASE" "$WORK/sp-m.keep" "$WORK/Client Group"
HOME="$DHOME" CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="$W" bash "$PC/scripts/doctor.sh" --reproducer >"$WORK/repro-w.out" 2>"$WORK/repro-w.err"; w_rc=$?
chk "doctor --reproducer refuses in the workshop (exit 2)" '[ "$w_rc" -eq 2 ] && grep -q "is the workshop" "$WORK/repro-w.err"'
HOME="$DHOME" CLAUDE_PLUGIN_ROOT="$PC" CLAUDE_PROJECT_DIR="$D4" bash "$PC/scripts/doctor.sh" --bogus >"$WORK/repro-b.out" 2>"$WORK/repro-b.err"; b_rc=$?
chk "doctor refuses unknown flag (exit 2)" '[ "$b_rc" -eq 2 ] && grep -q "usage: doctor.sh" "$WORK/repro-b.err"'

# --- Antigravity hooks: .agents/hooks.json + .agents/hooks/ag-hook.py --------------
# Run against a plugin copy whose template carries them: the shipped template's
# own when a publish has laid them, else the workshop's tracked copies (the
# template gains them only at the next publish), else a self-contained inline
# fixture, so these cases run in a clean room too.
AGS=""
if [ -f "$PC/template/agents/hooks.json" ] && [ -f "$PC/template/agents/hooks/ag-hook.py" ]; then AGS="$PC/template/agents"
elif [ -n "$WS" ] && [ -f "$WS/.agents/hooks.json" ] && [ -f "$WS/.agents/hooks/ag-hook.py" ]; then AGS="$WS/.agents"
else
  AGS="$WORK/ag-inline"; mkdir -p "$AGS/hooks"
  cat > "$AGS/hooks.json" <<'JSON'
{
  "mvp-harness": {
    "SessionStart": [
      {"type": "command", "command": "python3 ./hooks/ag-hook.py bd-prime", "timeout": 10},
      {"type": "command", "command": "python3 ./hooks/ag-hook.py bead-mirror-session", "timeout": 10}
    ],
    "PreToolUse": [
      {"matcher": "run_command", "hooks": [
        {"type": "command", "command": "python3 ./hooks/ag-hook.py block-dangerous-commands", "timeout": 10}]},
      {"matcher": "write_file|edit_file|write_to_file|replace_file_content|multi_replace_file_content", "hooks": [
        {"type": "command", "command": "python3 ./hooks/ag-hook.py block-generated-edits", "timeout": 10},
        {"type": "command", "command": "python3 ./hooks/ag-hook.py autopilot-branch-guard", "timeout": 10}]}
    ]
  }
}
JSON
  printf '#!/usr/bin/env python3\n"""Inline test stand-in for the Antigravity adapter."""\nprint("{}")\n' > "$AGS/hooks/ag-hook.py"
  chmod +x "$AGS/hooks/ag-hook.py"
fi
PAG="$WORK/plugin-ag"; cp -r "$PC" "$PAG"; AT="$PAG/template/agents/hooks.json"
if [ "$AGS" != "$PC/template/agents" ]; then
  mkdir -p "$PAG/template/agents/hooks"; cp "$AGS/hooks.json" "$AT"; cp -p "$AGS/hooks/ag-hook.py" "$PAG/template/agents/hooks/ag-hook.py"
fi
PC="$PAG" regen
agopt(){ CLAUDE_PLUGIN_ROOT="$PAG" CLAUDE_PROJECT_DIR="$1" bash "$PAG/scripts/install-harness.sh" "${@:2}" >"$WORK/log" 2>&1; }
agdoc(){ HOME="$DHOME" CLAUDE_PLUGIN_ROOT="$PAG" CLAUDE_PROJECT_DIR="$1" bash "$PAG/scripts/doctor.sh" >"$WORK/dlog" 2>&1; }
# ag_cmds <file>: every handler command, one per line, as "<name>.<event> <command>".
ag_cmds(){ python3 - "$1" <<'PY'
import json, sys
for name, obj in json.load(open(sys.argv[1])).items():
    for ev, entries in obj.items() if isinstance(obj, dict) else []:
        if not isinstance(entries, list):
            continue
        for e in entries:
            for h in (e.get("hooks", []) if ev in ("PreToolUse", "PostToolUse") else [e]):
                print(f"{name}.{ev} {h['command']}")
PY
}
ag_count(){ ag_cmds "$1" | grep -cxF -- "$2"; }
ag_sub(){ printf 'python3 ./hooks/ag-hook.py %s' "$1"; }
ag_edit(){ python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); exec(sys.argv[2]); json.dump(d,open(p,"w"),indent=2)' "$@"; }
# agrows <fix>: its recorded handlers and keys (the settings-owner rows have their own cases).
agrows(){ grep -E "^settings-(hook|key)	\.agents/hooks\.json " "$1/.repo-context/harness-wiring.txt" | LC_ALL=C sort; }
SUBS="bd-prime bead-mirror-session block-dangerous-commands block-generated-edits autopilot-branch-guard"
# agid <name> <event> <matcher or ""> <command> [<occ>]: a settings-hook row's
# identity after the label, as merge-settings encodes it.
agid(){ python3 -B - "$PAG/scripts/lib/merge-settings.py" "$@" <<'PY'
import importlib.util, sys
sp = importlib.util.spec_from_file_location("ms", sys.argv[1]); ms = importlib.util.module_from_spec(sp); sp.loader.exec_module(ms)
a = sys.argv[2:]
print(ms.encode_ag_hook_ident(a[0], a[1], a[2] or None, a[3], int(a[4]) if len(a) > 4 else 0))
PY
}
# The template's write/edit matcher (block-generated-edits and autopilot-branch-guard).
WM="$(python3 -c 'import json,sys; print(next(g["matcher"] for g in json.load(open(sys.argv[1]))["mvp-harness"]["PreToolUse"] if any(h["command"].endswith("autopilot-branch-guard") for h in g["hooks"])))' "$AT")"
NH="$(ag_cmds "$AT" | wc -l | tr -d ' ')"   # handlers in the template

hdr "Antigravity hooks: a fresh adopt lays, stamps and passes the doctor"
A1="$WORK/ag-fresh"; mkfix "$A1"; agopt "$A1"; rc=$?
same_json(){ python3 -c 'import json,sys; sys.exit(json.load(open(sys.argv[1])) != json.load(open(sys.argv[2])))' "$1" "$2"; }
chk "exit 0; .agents/hooks.json holds the template's entries, .agents/hooks/ag-hook.py executable" \
  '[ "$rc" -eq 0 ] && same_json "$A1/.agents/hooks.json" "$AT" && [ -x "$A1/.agents/hooks/ag-hook.py" ]'
chk "both are stamped" 'grep -q "^agents/hooks.json	" "$A1/.repo-context/harness-manifest.txt" && grep -q "^agents/hooks/ag-hook.py	" "$A1/.repo-context/harness-manifest.txt"'
chk "the file the merge creates is recorded entry by entry: one row per template handler ($NH)" \
  '[ "$(agrows "$A1" | grep -c "^settings-hook")" = "$NH" ] && agrows "$A1" | grep -qF "settings-hook	.agents/hooks.json $(agid mvp-harness PreToolUse run_command "$(ag_sub block-dangerous-commands)")	"'
agdoc "$A1"; rc=$?
chk "doctor: exit 0, no FAIL, .agents/hooks.json commands portable, every wiring row present" \
  '[ "$rc" -eq 0 ] && ! grep -q "  FAIL  " "$WORK/dlog" && has "PASS  .agents/hooks.json hook commands are portable" && has "PASS  wiring record: " && ! has "wiring: settings-"'

hdr "Antigravity hooks: a repo's own .agents/hooks.json is merged, not replaced"
A2="$WORK/ag-own"; mkfix "$A2"; mkdir -p "$A2/.agents"
cat > "$A2/.agents/hooks.json" <<'JSON'
{
  "my-lint": {
    "enabled": true,
    "PreToolUse": [{"matcher": "run_command", "hooks": [{"type": "command", "command": "./my-lint.sh"}]}]
  },
  "mvp-harness": {
    "SessionStart": [{"type": "command", "command": "python3 ./hooks/ag-hook.py bd-prime", "timeout": 10}]
  }
}
JSON
git -C "$A2" add -A; git -C "$A2" commit -qm own; agopt "$A2"; rc=$?; AJ="$A2/.agents/hooks.json"
chk "exit 0; the repo's own named hook kept as it was" \
  '[ "$rc" -eq 0 ] && [ "$(python3 -c "import json,sys; print(json.dumps(json.load(open(sys.argv[1]))[\"my-lint\"],sort_keys=True))" "$AJ")" = "{\"PreToolUse\": [{\"hooks\": [{\"command\": \"./my-lint.sh\", \"type\": \"command\"}], \"matcher\": \"run_command\"}], \"enabled\": true}" ]'
miss=""; for s in $SUBS; do [ "$(ag_cmds "$AJ" | grep -c " $(ag_sub "$s")\$")" = 1 ] || miss="$miss $s"; done
chk "every ag-hook.py subcommand present exactly once (none collapsed, bd-prime not duplicated)${miss:+ (wrong:$miss)}" '[ -z "$miss" ]'
want_rows="$(printf 'settings-hook\t.agents/hooks.json %s\n' "$(agid mvp-harness SessionStart "" "$(ag_sub bead-mirror-session)")"
  printf 'settings-hook\t.agents/hooks.json %s\n' "$(agid mvp-harness PreToolUse run_command "$(ag_sub block-dangerous-commands)")"
  for s in block-generated-edits autopilot-branch-guard; do printf 'settings-hook\t.agents/hooks.json %s\n' "$(agid mvp-harness PreToolUse "$WM" "$(ag_sub "$s")")"; done)"
chk "wiring rows are exactly the four added handlers" '[ "$(agrows "$A2" | cut -f1,2 | LC_ALL=C sort)" = "$(printf "%s\n" "$want_rows" | LC_ALL=C sort)" ]'
agfp="$(python3 -c 'import hashlib,json,sys; t=json.load(open(sys.argv[1]))["mvp-harness"]; g=next(g for g in t["PreToolUse"] if any(h["command"]==sys.argv[2] for h in g["hooks"])); g={**g,"hooks":[h for h in g["hooks"] if h["command"]==sys.argv[2]]}; print(hashlib.sha256(json.dumps(g,sort_keys=True,separators=(",",":")).encode()).hexdigest())' "$AT" "$(ag_sub block-dangerous-commands)")"
sfp="$(python3 -c 'import hashlib,json,sys; t=json.load(open(sys.argv[1]))["mvp-harness"]; h=next(h for h in t["SessionStart"] if h["command"]==sys.argv[2]); print(hashlib.sha256(json.dumps(h,sort_keys=True,separators=(",",":")).encode()).hexdigest())' "$AT" "$(ag_sub bead-mirror-session)")"
chk "rows carry fingerprints: a grouped handler as its one-hook group, a flat one as itself" \
  'grep -qxF "settings-hook	.agents/hooks.json $(agid mvp-harness PreToolUse run_command "$(ag_sub block-dangerous-commands)")	$agfp" "$A2/.repo-context/harness-wiring.txt" && grep -qxF "settings-hook	.agents/hooks.json $(agid mvp-harness SessionStart "" "$(ag_sub bead-mirror-session)")	$sfp" "$A2/.repo-context/harness-wiring.txt"'
sb="$(sha256sum "$AJ")"; wb="$(cat "$A2/.repo-context/harness-wiring.txt")"; agopt "$A2"; rc=$?
chk "re-run: exit 0, .agents/hooks.json and the wiring record unchanged" '[ "$rc" -eq 0 ] && [ "$(sha256sum "$AJ")" = "$sb" ] && [ "$(cat "$A2/.repo-context/harness-wiring.txt")" = "$wb" ]'
agdoc "$A2"
chk "doctor: every recorded .agents/hooks.json row present as recorded" '! has "wiring: settings-hook" && ! grep -q "  FAIL  .agents/hooks.json" "$WORK/dlog"'

hdr "Antigravity hooks: a removed .agents/hooks.json keeps its recorded removals"
wb="$(agrows "$A2")"; rm "$AJ"; agopt "$A2"; rc=$?
back=0; for s in bead-mirror-session block-dangerous-commands block-generated-edits autopilot-branch-guard; do
  [ -f "$AJ" ] && [ "$(ag_cmds "$AJ" | grep -c " $(ag_sub "$s")\$")" != 0 ] && back=1; done
chk "exit 0, no recorded handler brought back, its rows kept" \
  '[ "$rc" -eq 0 ] && [ "$back" = 0 ] && [ -z "$(comm -23 <(printf "%s\n" "$wb") <(agrows "$A2"))" ]'
rm -f "$AJ"; cp "$AT" "$WORK/ag-hooks.tpl"
ag_edit "$AT" 'd["mvp-harness"]["SessionStart"].append({"type": "command", "command": "python3 ./hooks/ag-hook.py new-probe", "timeout": 10})'
PC="$PAG" regen; agopt "$A2"; rc=$?
chk "a handler new in the template recreates the file with only that handler, recorded" \
  '[ "$rc" -eq 0 ] && [ "$(ag_cmds "$AJ")" = "mvp-harness.SessionStart $(ag_sub new-probe)" ] && grep -qF "settings-hook	.agents/hooks.json $(agid mvp-harness SessionStart "" "$(ag_sub new-probe)")	" "$A2/.repo-context/harness-wiring.txt"'
cp "$WORK/ag-hooks.tpl" "$AT"; PC="$PAG" regen

hdr "Antigravity hooks: the doctor checks .agents/hooks.json and ag-hook.py"
AH1="$A1/.agents/hooks.json"; AG1="$A1/.agents/hooks/ag-hook.py"; cp -p "$AH1" "$WORK/ah1.real"; cp -p "$AG1" "$WORK/ag1.real"
printf '{"mvp-harness":\n' > "$AH1"; agdoc "$A1"; rc=$?
chk "a malformed .agents/hooks.json fails, named" '[ "$rc" -eq 1 ] && has "FAIL  .agents/hooks.json is malformed"'
cp -p "$WORK/ah1.real" "$AH1"
ag_edit "$AH1" 'd["mvp-harness"]["SessionStart"][0]["command"] = "python3 /home/someone/app/.agents/hooks/ag-hook.py bd-prime"'; agdoc "$A1"; rc=$?
chk "a machine-local path in a command fails" '[ "$rc" -eq 1 ] && has "FAIL  .agents/hooks.json: hook command" && has "machine-local absolute path"'
cp -p "$WORK/ah1.real" "$AH1"
ag_edit "$AH1" 'd["mvp-harness"]["enabled"] = "yes"; d["mvp-harness"]["Stop"] = {}; d["broken"] = []'; agdoc "$A1"; rc=$?
chk "a non-object named hook, a non-boolean enabled and a non-list event fail" \
  '[ "$rc" -eq 1 ] && has "FAIL  .agents/hooks.json: '"'"'broken'"'"' is [], not an object" && has "FAIL  .agents/hooks.json: mvp-harness.enabled is \"yes\"" && has "FAIL  .agents/hooks.json: mvp-harness.Stop is {}, not a list"'
cp -p "$WORK/ah1.real" "$AH1"
ag_edit "$AH1" 'd["mvp-harness"]["Stop"] = [{"type": "command", "command": "python3 ./hooks/no-such-hook.py"}]'; agdoc "$A1"; rc=$?
chk "a command running a missing script fails, resolved below .agents/" '[ "$rc" -eq 1 ] && has "runs .agents/hooks/no-such-hook.py, which does not exist"'
cp -p "$WORK/ah1.real" "$AH1"
chmod -x "$AG1"; agdoc "$A1"; rc=$?; chmod +x "$AG1"
chk "a non-executable .agents/hooks/ag-hook.py fails" '[ "$rc" -eq 1 ] && has "FAIL  not executable: .agents/hooks/ag-hook.py"'
printf 'x = (\n' >> "$AG1"; agdoc "$A1"; rc=$?
chk "an edited ag-hook.py that no longer parses fails" '[ "$rc" -eq 1 ] && has "FAIL  .agents/hooks/ag-hook.py was edited and no longer parses"'
cp -p "$WORK/ag1.real" "$AG1"; agdoc "$A1"; rc=$?
chk "control: restored, exit 0" '[ "$rc" -eq 0 ] && ! grep -q "  FAIL  " "$WORK/dlog"'
# An unstamped script a command runs: it must parse, be a regular file and not be linked.
ag_edit "$AH1" 'd["mvp-harness"]["Stop"] = [{"type": "command", "command": "python3 ./hooks/local.py"}]'
L1="$A1/.agents/hooks/local.py"
printf 'x = (\n' > "$L1"; chmod +x "$L1"; agdoc "$A1"; rc=$?
chk "an unstamped script that does not parse fails" '[ "$rc" -eq 1 ] && has "FAIL  .agents/hooks/local.py does not parse"'
rm -f "$L1"; mkdir "$L1"; agdoc "$A1"; rc=$?
chk "a directory where the script goes fails" '[ "$rc" -eq 1 ] && has "runs .agents/hooks/local.py, which is not a regular file"'
rmdir "$L1"; printf 'print(1)\n' > "$WORK/local-real.py"; chmod +x "$WORK/local-real.py"; ln -s "$WORK/local-real.py" "$L1"; agdoc "$A1"; rc=$?
chk "a linked unstamped script fails, naming the link" '[ "$rc" -eq 1 ] && has "runs .agents/hooks/local.py, reached through the link .agents/hooks/local.py"'
rm -f "$L1"; printf 'print(1)\n' > "$L1"; chmod +x "$L1"; agdoc "$A1"; rc=$?
chk "control: an executable unstamped script that parses passes" '[ "$rc" -eq 0 ] && ! grep -q "  FAIL  " "$WORK/dlog"'
rm -f "$L1"; cp -p "$WORK/ah1.real" "$AH1"

hdr "Antigravity hooks: --remove"
A3="$WORK/ag-rm"; mkfix "$A3"; agopt "$A3"; agopt "$A3" --remove; rc=$?
chk "untouched .agents/hooks.json and ag-hook.py are deleted" '[ "$rc" -eq 0 ] && [ ! -e "$A3/.agents/hooks.json" ] && [ ! -e "$A3/.agents/hooks" ]'
A4="$WORK/ag-rm-edited"; mkfix "$A4"; mkdir -p "$A4/.agents"
printf '{"my-lint": {"Stop": [{"type": "command", "command": "./my-lint.sh"}]}}\n' > "$A4/.agents/hooks.json"
git -C "$A4" add -A; git -C "$A4" commit -qm own; agopt "$A4"; AJ4="$A4/.agents/hooks.json"
ag_edit "$AJ4" 'next(h for h in d["mvp-harness"]["SessionStart"] if h["command"].endswith("bead-mirror-session"))["timeout"] = 30'
agopt "$A4" --remove; rc=$?
chk "exit 0; the repo's own hook and the edited harness handler stay, unedited harness handlers go" \
  '[ "$rc" -eq 0 ] && [ "$(ag_cmds "$AJ4" | LC_ALL=C sort)" = "$(printf "my-lint.Stop ./my-lint.sh\nmvp-harness.SessionStart %s\n" "$(ag_sub bead-mirror-session)" | LC_ALL=C sort)" ]'
chk "the edited handler is reported kept" 'grep -qF "KEPT mvp-harness.SessionStart $(ag_sub bead-mirror-session) in .agents/hooks.json" "$WORK/log"'
chk "the kept handler keeps ag-hook.py, .claude/hooks/bead-mirror-session.sh and bead-mirror.py" \
  '[ -f "$A4/.agents/hooks/ag-hook.py" ] && [ -f "$A4/.claude/hooks/bead-mirror-session.sh" ] && [ -f "$A4/.claude/hooks/bead-mirror.py" ]'
chk "control: hooks no remaining command reaches are deleted" '[ ! -e "$A4/.claude/hooks/bd-prime.sh" ] && [ ! -e "$A4/.claude/hooks/block-dangerous-commands.sh" ] && [ ! -e "$A4/.repo-context/harness-manifest.txt" ]'

hdr "Antigravity hooks: --remove after a fresh adopt and one edited handler"
A11="$WORK/ag-rm-one"; mkfix "$A11"; agopt "$A11"; AJ11="$A11/.agents/hooks.json"
ag_edit "$AJ11" 'next(h for g in d["mvp-harness"]["PreToolUse"] for h in g["hooks"] if h["command"].endswith("block-dangerous-commands"))["timeout"] = 30'
agopt "$A11" --remove; rc=$?
chk "exit 0; the other harness handlers are stripped, only the edited one is left" \
  '[ "$rc" -eq 0 ] && [ "$(ag_cmds "$AJ11")" = "mvp-harness.PreToolUse $(ag_sub block-dangerous-commands)" ]'
chk "it keeps ag-hook.py and block-dangerous-commands.sh; the other adapter hooks go" \
  '[ -f "$A11/.agents/hooks/ag-hook.py" ] && [ -f "$A11/.claude/hooks/block-dangerous-commands.sh" ] && [ ! -e "$A11/.claude/hooks/bd-prime.sh" ] && [ ! -e "$A11/.claude/hooks/bead-mirror-session.sh" ] && [ ! -e "$A11/.claude/hooks/block-generated-edits.sh" ] && [ ! -e "$A11/.claude/hooks/autopilot-branch-guard.sh" ]'

hdr "Antigravity hooks: --remove keeps what an indirect ag-hook.py call may run"
A6="$WORK/ag-indirect"; mkfix "$A6"; agopt "$A6"
ag_edit "$A6/.agents/hooks.json" 'next(h for h in d["mvp-harness"]["SessionStart"] if h["command"].endswith("bead-mirror-session"))["command"] = "sh -c \"cd . && python3 ./hooks/ag-hook.py bead-mirror-session\""'
agopt "$A6" --remove; rc=$?
chk "exit 0; the edited sh -c handler keeps ag-hook.py, bead-mirror-session.sh and bead-mirror.py" \
  '[ "$rc" -eq 0 ] && ag_cmds "$A6/.agents/hooks.json" | grep -qF "sh -c" && [ -f "$A6/.agents/hooks/ag-hook.py" ] && [ -f "$A6/.claude/hooks/bead-mirror-session.sh" ] && [ -f "$A6/.claude/hooks/bead-mirror.py" ]'

hdr "Antigravity hooks: preflight refuses a linked or mistyped hook destination before writing"
OUTSIDE="$WORK/ag-outside"; mkdir -p "$OUTSIDE/d"; printf '{}\n' > "$OUTSIDE/f.json"
outside(){ (cd "$OUTSIDE" && find . -printf '%p %y %s\n' | LC_ALL=C sort && cat f.json); }
i=0
for case in hooks.json-link hooks-link ag-hook.py-link template-new-link hooks.json-dir; do
  i=$((i+1)); P="$WORK/ag-pre$i"; mkfix "$P"; mkdir -p "$P/.agents"
  case "$case" in
    hooks.json-link) ln -s "$OUTSIDE/f.json" "$P/.agents/hooks.json" ;;
    hooks-link) ln -s "$OUTSIDE/d" "$P/.agents/hooks" ;;
    ag-hook.py-link) mkdir -p "$P/.agents/hooks"; ln -s "$OUTSIDE/f.json" "$P/.agents/hooks/ag-hook.py" ;;
    template-new-link) ln -s "$OUTSIDE/f.json" "$P/.agents/hooks.json.template-new" ;;
    hooks.json-dir) mkdir -p "$P/.agents/hooks.json" ;;
  esac
  before="$(snap "$P")"; ob="$(outside)"
  agopt "$P"; rc=$?
  chk "$case: refused (exit 1) before any write, in the repo or through the link" \
    '[ "$rc" -eq 1 ] && grep -q "preflight refused" "$WORK/log" && grep -qE "is a link|is not a regular file" "$WORK/log" && [ "$(snap "$P")" = "$before" ] && [ "$(outside)" = "$ob" ]'
done

hdr "Antigravity hooks: a handler under one matcher does not stand in for it under another"
A5="$WORK/ag-matcher"; mkfix "$A5"; mkdir -p "$A5/.agents"
cat > "$A5/.agents/hooks.json" <<'JSON'
{"mvp-harness": {"PreToolUse": [{"matcher": "write_file", "hooks": [{"type": "command", "command": "python3 ./hooks/ag-hook.py autopilot-branch-guard", "timeout": 10}]}]}}
JSON
git -C "$A5" add -A; git -C "$A5" commit -qm own; agopt "$A5"; rc=$?
in_matcher(){ python3 - "$1" "$2" "$3" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))["mvp-harness"]
print(sum(h["command"] == sys.argv[3] for g in d.get("PreToolUse", []) if g["matcher"] == sys.argv[2] for h in g["hooks"]))
PY
}
chk "autopilot-branch-guard added under the template's matcher, the repo's write_file one kept" \
  '[ "$rc" -eq 0 ] && [ "$(in_matcher "$A5/.agents/hooks.json" "$WM" "$(ag_sub autopilot-branch-guard)")" = 1 ] && [ "$(in_matcher "$A5/.agents/hooks.json" write_file "$(ag_sub autopilot-branch-guard)")" = 1 ]'

hdr "Antigravity hooks: an invalid .agents/hooks.json is refused by merge, doctor and --remove; repaired, it merges"
i=0
for bad in '{"mine": {"PreToolUse": [{"matcher": "x", "hooks": 3}]}}' '{"mine": {"Stop": [{"type": "command"}]}}' '{"mine": {"limit": 1e400}}'; do
  i=$((i+1)); B="$WORK/ag-bad$i"; mkfix "$B"; mkdir -p "$B/.agents"; printf '%s\n' "$bad" > "$B/.agents/hooks.json"
  git -C "$B" add -A; git -C "$B" commit -qm own; sb="$(sha256sum < "$B/.agents/hooks.json")"
  agopt "$B"; rc=$?
  chk "[$bad] adopt: exit 0, the file kept byte for byte, warned, nothing recorded" \
    '[ "$rc" -eq 0 ] && [ "$(sha256sum < "$B/.agents/hooks.json")" = "$sb" ] && grep -q ".agents/hooks.json: not a JSON object" "$WORK/log" && [ -z "$(agrows "$B")" ]'
  agdoc "$B"; rc=$?
  chk "[$bad] doctor: exit 1, .agents/hooks.json fails, no PASS for it" '[ "$rc" -eq 1 ] && has "FAIL  .agents/hooks.json" && ! has "PASS  .agents/hooks.json"'
  agopt "$B" --remove; rc=$?
  chk "[$bad] --remove refuses, nothing changed" \
    '[ "$rc" -eq 1 ] && grep -q "nothing was changed" "$WORK/log" && [ -f "$B/.repo-context/harness-manifest.txt" ] && [ "$(sha256sum < "$B/.agents/hooks.json")" = "$sb" ]'
  printf '{"mine": {"Stop": [{"type": "command", "command": "./mine.sh"}]}}\n' > "$B/.agents/hooks.json"
  agopt "$B"; rc=$?
  chk "[$bad] repaired: re-running the same release merges every harness handler in" \
    '[ "$rc" -eq 0 ] && [ "$(ag_cmds "$B/.agents/hooks.json" | grep -c "ag-hook.py")" = "$NH" ] && [ "$(agrows "$B" | wc -l | tr -d " ")" = "$NH" ]'
done

hdr "Antigravity hooks: an update that drops them keeps ag-hook.py while a kept config calls it"
PNO="$WORK/plugin-noag"; cp -r "$PAG" "$PNO"; rm -r "$PNO/template/agents/hooks" "$PNO/template/agents/hooks.json"; PC="$PNO" regen
nopt(){ CLAUDE_PLUGIN_ROOT="$PNO" CLAUDE_PROJECT_DIR="$1" bash "$PNO/scripts/install-harness.sh" --update >"$WORK/log" 2>&1; }
A7="$WORK/ag-drop-merged"; mkfix "$A7"; mkdir -p "$A7/.agents"
printf '{"my-lint": {"Stop": [{"type": "command", "command": "./my-lint.sh"}]}}\n' > "$A7/.agents/hooks.json"
git -C "$A7" add -A; git -C "$A7" commit -qm own; agopt "$A7"; nopt "$A7"; rc=$?
chk "a merged .agents/hooks.json: exit 0, ag-hook.py left in place and reported" \
  '[ "$rc" -eq 0 ] && [ -f "$A7/.agents/hooks/ag-hook.py" ] && grep -qF ".agents/hooks/ag-hook.py (removed from harness but still called by a retained hook config" "$WORK/log"'
A8="$WORK/ag-drop-untouched"; mkfix "$A8"; agopt "$A8"; cp "$A8/.agents/hooks.json" "$AT.a8"; rows8="$(agrows "$A8")"
# Stamp digest equal to the file's bytes: still never retired by its hash.
h="$(sha256sum < "$A8/.agents/hooks.json" | cut -d' ' -f1)"
awk -F'\t' -v h="$h" 'BEGIN { OFS = "\t" } $1 == "agents/hooks.json" { $2 = h } { print }' "$A8/.repo-context/harness-manifest.txt" > "$WORK/m8" && cp "$WORK/m8" "$A8/.repo-context/harness-manifest.txt"
nopt "$A8"; rc=$?
chk "an untouched .agents/hooks.json is not retired: it, its rows and ag-hook.py stay, reported" \
  '[ "$rc" -eq 0 ] && cmp -s "$A8/.agents/hooks.json" "$AT.a8" && [ -x "$A8/.agents/hooks/ag-hook.py" ] && [ "$(agrows "$A8")" = "$rows8" ] && grep -qF ".agents/hooks.json (no longer part of the harness" "$WORK/log"'
rm -f "$AT.a8"
A8B="$WORK/ag-drop-absent"; mkfix "$A8B"; agopt "$A8B"; rm "$A8B/.agents/hooks.json"; nopt "$A8B"; rc=$?
chk "control: with no .agents/hooks.json calling it, ag-hook.py is retired" '[ "$rc" -eq 0 ] && [ ! -e "$A8B/.agents/hooks/ag-hook.py" ]'

hdr "Antigravity hooks: hook names and matchers with spaces, tabs and dots round-trip"
PNM="$WORK/plugin-names"; cp -r "$PAG" "$PNM"
python3 - "$PNM/template/agents/hooks.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
h = d.pop("mvp-harness")
for g in h["PreToolUse"]:
    g["matcher"] = "run.command @50%\tx" if g["matcher"] == "run_command" else g["matcher"]
d["mvp harness\tv1.2 @x%"] = {"enabled": True, **h}
json.dump(d, open(p, "w"), indent=2)
PY
PC="$PNM" regen
nmopt(){ CLAUDE_PLUGIN_ROOT="$PNM" CLAUDE_PROJECT_DIR="$1" bash "$PNM/scripts/install-harness.sh" "${@:2}" >"$WORK/log" 2>&1; }
A9="$WORK/ag-names"; mkfix "$A9"; mkdir -p "$A9/.agents"
printf '{"my-lint": {"Stop": [{"type": "command", "command": "./my-lint.sh"}]}}\n' > "$A9/.agents/hooks.json"
git -C "$A9" add -A; git -C "$A9" commit -qm own; nmopt "$A9"; rc=$?
names_ok(){ python3 -B - "$PNM/scripts/lib/merge-settings.py" "$A9/.repo-context/harness-wiring.txt" <<'PY'
import importlib.util, sys
sp = importlib.util.spec_from_file_location("ms", sys.argv[1]); ms = importlib.util.module_from_spec(sp); sp.loader.exec_module(ms)
want = "mvp harness\tv1.2 @x%"
seen = set()
for line in open(sys.argv[2]):
    r = line.rstrip("\n").split("\t")
    if r[0] not in ("settings-hook", "settings-key") or not r[1].startswith(".agents/hooks.json "):
        continue
    assert len(r) == 3, r
    tok = r[1].split(" ")[1]
    name, *rest = ms.decode_ag_key(tok) if r[0] == "settings-key" else ms.decode_ag_hook_event(tok)[:3]
    assert name == want, name
    seen.add((r[0], tuple(rest)))
assert ("settings-key", ("enabled",)) in seen, seen
assert ("settings-hook", ("PreToolUse", "run.command @50%\tx")) in seen, seen
PY
}
chk "merge: exit 0, every handler and the enabled key recorded under tokens that decode to the names" \
  '[ "$rc" -eq 0 ] && [ "$(agrows "$A9" | wc -l | tr -d " ")" = "$((NH + 1))" ] && names_ok'
HOME="$DHOME" CLAUDE_PLUGIN_ROOT="$PNM" CLAUDE_PROJECT_DIR="$A9" bash "$PNM/scripts/doctor.sh" >"$WORK/dlog" 2>&1; rc=$?
chk "doctor: exit 0, every recorded row present" '[ "$rc" -eq 0 ] && ! grep -q "  FAIL  " "$WORK/dlog" && ! has "wiring: settings-" && has "PASS  wiring record: "'
nmopt "$A9" --remove; rc=$?
chk "--remove: exit 0, only the repo's own hook is left" \
  '[ "$rc" -eq 0 ] && [ "$(ag_cmds "$A9/.agents/hooks.json")" = "my-lint.Stop ./my-lint.sh" ] && python3 -c "import json,sys; sys.exit(list(json.load(open(sys.argv[1]))) != [\"my-lint\"])" "$A9/.agents/hooks.json"'

hdr "Antigravity hooks: a removed handler stays removed when the template respells it"
A10="$WORK/ag-respell"; mkfix "$A10"; agopt "$A10"
ag_edit "$A10/.agents/hooks.json" 'd["mvp-harness"]["SessionStart"] = [h for h in d["mvp-harness"]["SessionStart"] if not h["command"].endswith(" bd-prime")]'
PRS="$WORK/plugin-respell"; cp -r "$PAG" "$PRS"
ag_edit "$PRS/template/agents/hooks.json" 'next(h for h in d["mvp-harness"]["SessionStart"] if h["command"].endswith(" bd-prime"))["command"] = "python3 hooks/ag-hook.py bd-prime"'
PC="$PRS" regen
CLAUDE_PLUGIN_ROOT="$PRS" CLAUDE_PROJECT_DIR="$A10" bash "$PRS/scripts/install-harness.sh" --update >"$WORK/log" 2>&1; rc=$?
chk "exit 0; bd-prime not brought back under the new spelling, reported kept removed" \
  '[ "$rc" -eq 0 ] && ! ag_cmds "$A10/.agents/hooks.json" | grep -q "ag-hook.py bd-prime" && grep -q "removed by the repo; kept removed" "$WORK/log"'

hdr "Antigravity hooks: a repo's own script in .agents/hooks keeps its mode"
A12="$WORK/ag-mode"; mkfix "$A12"; mkdir -p "$A12/.agents/hooks"; printf 'print(1)\n' > "$A12/.agents/hooks/user.py"; chmod 644 "$A12/.agents/hooks/user.py"
git -C "$A12" add -A; git -C "$A12" commit -qm own; agopt "$A12"; rc=$?
chk "adopt: exit 0, ag-hook.py executable, the repo's user.py not" '[ "$rc" -eq 0 ] && [ -x "$A12/.agents/hooks/ag-hook.py" ] && [ ! -x "$A12/.agents/hooks/user.py" ]'
agopt "$A12" --update; rc=$?
chk "update: user.py still not executable" '[ "$rc" -eq 0 ] && [ ! -x "$A12/.agents/hooks/user.py" ]'

hdr "Antigravity hooks: a legal name holding .. is checked, never skipped"
PDD="$WORK/plugin-dotdot"; cp -r "$PAG" "$PDD"; printf 'print(1)\n' > "$PDD/template/agents/hooks/test..py"; PC="$PDD" regen
for case in dir link; do
  P="$WORK/ag-dotdot-$case"; mkfix "$P"; mkdir -p "$P/.agents/hooks"
  if [ "$case" = dir ]; then mkdir "$P/.agents/hooks/test..py"; else ln -s "$OUTSIDE/f.json" "$P/.agents/hooks/test..py"; fi
  before="$(snap "$P")"; ob="$(outside)"
  CLAUDE_PLUGIN_ROOT="$PDD" CLAUDE_PROJECT_DIR="$P" bash "$PDD/scripts/install-harness.sh" >"$WORK/log" 2>&1; rc=$?
  chk "a $case at .agents/hooks/test..py (incoming test..py): preflight refuses before any write" \
    '[ "$rc" -eq 1 ] && grep -q "preflight refused" "$WORK/log" && grep -q "test\.\.py" "$WORK/log" && [ "$(snap "$P")" = "$before" ] && [ "$(outside)" = "$ob" ]'
done

hdr "Antigravity hooks: an invalid template agents/hooks.json is refused before copying"
P1E="$WORK/plugin-1e400"; cp -r "$PAG" "$P1E"
python3 - "$P1E/template/agents/hooks.json" <<'PY'
import sys
p = sys.argv[1]; t = open(p).read()
open(p, "w").write('{"x": {"limit": 1e400},' + t.lstrip()[1:])
PY
PC="$P1E" regen
P="$WORK/ag-tpl-1e400"; mkfix "$P"; before="$(snap "$P")"
CLAUDE_PLUGIN_ROOT="$P1E" CLAUDE_PROJECT_DIR="$P" bash "$P1E/scripts/install-harness.sh" >"$WORK/log" 2>&1; rc=$?
chk "refused in preflight (exit 1), nothing copied or stamped" \
  '[ "$rc" -eq 1 ] && grep -q "template.s agents/hooks.json is not a valid Antigravity hooks file" "$WORK/log" && [ "$(snap "$P")" = "$before" ] && [ ! -e "$P/.repo-context/harness-manifest.txt" ]'

hdr "Antigravity hooks: --remove reads only a regular, valid .agents/hooks.json"
A13="$WORK/ag-rm-fifo"; mkfix "$A13"; agopt "$A13"; cp -p "$A13/.agents/hooks.json" "$WORK/ah13.real"
rm "$A13/.agents/hooks.json"; mkfifo "$A13/.agents/hooks.json"
timeout 60 bash -c 'CLAUDE_PLUGIN_ROOT="$1" CLAUDE_PROJECT_DIR="$2" bash "$1/scripts/install-harness.sh" --remove' _ "$PAG" "$A13" >"$WORK/log" 2>&1; rc=$?
chk "a FIFO at .agents/hooks.json: refused at once (no hang), nothing changed" \
  '[ "$rc" -eq 1 ] && grep -q "not a regular file" "$WORK/log" && [ -p "$A13/.agents/hooks.json" ] && [ -f "$A13/.repo-context/harness-manifest.txt" ]'
rm "$A13/.agents/hooks.json"; python3 - "$WORK/ah13.real" "$A13/.agents/hooks.json" <<'PY'
import sys
t = open(sys.argv[1]).read()
open(sys.argv[2], "w").write('{"x": {"limit": 1e400},' + t.lstrip()[1:])
PY
h="$(sha256sum < "$A13/.agents/hooks.json" | cut -d' ' -f1)"
awk -F'\t' -v h="$h" 'BEGIN { OFS = "\t" } $1 == "agents/hooks.json" { $2 = h } { print }' "$A13/.repo-context/harness-manifest.txt" > "$WORK/m13" && cp "$WORK/m13" "$A13/.repo-context/harness-manifest.txt"
agopt "$A13" --remove; rc=$?
chk "a stamped .agents/hooks.json with 1e400 (stamp matching): refused, not deleted unread" \
  '[ "$rc" -eq 1 ] && grep -q "nothing was changed" "$WORK/log" && [ -f "$A13/.agents/hooks.json" ] && [ -f "$A13/.repo-context/harness-manifest.txt" ]'

hdr "Antigravity hooks: --remove keeps every hook a nested ag-hook.py call may run"
A14="$WORK/ag-nested"; mkfix "$A14"; agopt "$A14"
ag_edit "$A14/.agents/hooks.json" 'next(h for h in d["mvp-harness"]["SessionStart"] if h["command"].endswith(" bd-prime"))["command"] = "python3 ./hooks/ag-hook.py bd-prime \"$(python3 ./hooks/ag-hook.py bead-mirror-session)\""'
agopt "$A14" --remove; rc=$?
chk "exit 0; keeps ag-hook.py, bd-prime.sh, bead-mirror-session.sh and bead-mirror.py" \
  '[ "$rc" -eq 0 ] && [ -f "$A14/.agents/hooks/ag-hook.py" ] && [ -f "$A14/.claude/hooks/bd-prime.sh" ] && [ -f "$A14/.claude/hooks/bead-mirror-session.sh" ] && [ -f "$A14/.claude/hooks/bead-mirror.py" ]'

hdr "Retirement keeps a dropped hook a linked or uninspectable config may call"
PDROP="$WORK/plugin-drop"; cp -r "$PC" "$PDROP"; rm "$PDROP/template/claude/hooks/block-dangerous-commands.sh"; PC="$PDROP" regen
R1="$WORK/drop-linked"; mkfix "$R1"; adopt "$R1"
mv "$R1/.claude/settings.json" "$WORK/r1-settings.json"; ln -s "$WORK/r1-settings.json" "$R1/.claude/settings.json"
CLAUDE_PLUGIN_ROOT="$PDROP" CLAUDE_PROJECT_DIR="$R1" bash "$PDROP/scripts/install-harness.sh" --update >"$WORK/log" 2>&1; rc=$?
chk "a linked .claude/settings.json: the dropped block-dangerous-commands.sh stays, reported" \
  '[ "$rc" -eq 0 ] && [ -f "$R1/.claude/hooks/block-dangerous-commands.sh" ] && grep -qF ".claude/hooks/block-dangerous-commands.sh (removed from harness but still called by a retained hook config" "$WORK/log"'
R2="$WORK/retained-links"; mkdir -p "$R2/.claude/hooks" "$R2/.repo-context" "$WORK/r2-out"
printf 'claude/hooks/a.sh\t%s\nclaude/hooks/b.sh\t%s\n' "$(printf 0 | sha256sum | cut -d' ' -f1)" "$(printf 0 | sha256sum | cut -d' ' -f1)" > "$R2/.repo-context/harness-manifest.txt"
printf '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "bash .claude/hooks/a.sh"}]}]}}\n' > "$R2/.claude/settings.json"
printf 'exec bash .claude/hooks/b.sh\n' > "$WORK/r2-out/a.sh"; printf 'x\n' > "$R2/.claude/hooks/b.sh"
ln -s "$WORK/r2-out/a.sh" "$R2/.claude/hooks/a.sh"; : > "$WORK/r2-new"
retained(){ python3 -B "$PC/scripts/lib/remove-harness.py" --retained-hooks "$R2" "$WORK/r2-new"; }
chk "--retained-hooks: a linked hook script is not read (b.sh, named only behind the link, not kept)" '[ "$(retained)" = ".claude/hooks/a.sh" ]'
rm "$R2/.claude/hooks/a.sh"; cp "$WORK/r2-out/a.sh" "$R2/.claude/hooks/a.sh"
chk "control: the same script as a regular file keeps b.sh" '[ "$(retained | tr "\n" " ")" = ".claude/hooks/a.sh .claude/hooks/b.sh " ]'
mv "$R2/.claude/hooks" "$WORK/r2-hooks"; ln -s "$WORK/r2-hooks" "$R2/.claude/hooks"
chk "--retained-hooks: a linked .claude/hooks is not read through" '[ "$(retained)" = ".claude/hooks/a.sh" ]'

hdr "Antigravity hooks: a command with U+2028 round-trips; a malformed row fails doctor and --remove"
PLS="$WORK/plugin-lsep"; cp -r "$PAG" "$PLS"
ag_edit "$PLS/template/agents/hooks.json" 'd["mvp-harness"]["Stop"] = [{"type": "command", "command": "python3 ./hooks/ag-hook.py bd-prime --note a b", "timeout": 10}]'
PC="$PLS" regen
A15="$WORK/ag-lsep"; mkfix "$A15"; mkdir -p "$A15/.agents"
printf '{"my-lint": {"Stop": [{"type": "command", "command": "./my-lint.sh"}]}}\n' > "$A15/.agents/hooks.json"
git -C "$A15" add -A; git -C "$A15" commit -qm own
CLAUDE_PLUGIN_ROOT="$PLS" CLAUDE_PROJECT_DIR="$A15" bash "$PLS/scripts/install-harness.sh" >"$WORK/log" 2>&1; rc=$?
chk "merge: exit 0, the U+2028 handler recorded on one wiring line" \
  '[ "$rc" -eq 0 ] && [ "$(grep -c "a%E2%80%A8b" "$A15/.repo-context/harness-wiring.txt")" = 1 ] && [ "$(agrows "$A15" | wc -l | tr -d " ")" = "$((NH + 1))" ]'
HOME="$DHOME" CLAUDE_PLUGIN_ROOT="$PLS" CLAUDE_PROJECT_DIR="$A15" bash "$PLS/scripts/doctor.sh" >"$WORK/dlog" 2>&1; rc=$?
chk "doctor: exit 0, every recorded row present" '[ "$rc" -eq 0 ] && ! grep -q "  FAIL  " "$WORK/dlog" && ! has "wiring: settings-"'
cp "$A15/.repo-context/harness-wiring.txt" "$WORK/w15"
printf 'settings-hook\t.agents/hooks.json mvp-harness.SessionStart\t%s\n' "$(printf x | sha256sum | cut -d' ' -f1)" >> "$A15/.repo-context/harness-wiring.txt"
HOME="$DHOME" CLAUDE_PLUGIN_ROOT="$PLS" CLAUDE_PROJECT_DIR="$A15" bash "$PLS/scripts/doctor.sh" >"$WORK/dlog" 2>&1; rc=$?
chk "a row with an event token and no command: doctor fails" '[ "$rc" -eq 1 ] && grep -q "FAIL  .repo-context/harness-wiring.txt:[0-9]*: malformed settings-hook row" "$WORK/dlog"'
CLAUDE_PLUGIN_ROOT="$PLS" CLAUDE_PROJECT_DIR="$A15" bash "$PLS/scripts/install-harness.sh" --remove >"$WORK/log" 2>&1; rc=$?
chk "the same row: --remove refuses, nothing changed" '[ "$rc" -eq 1 ] && grep -q "is malformed" "$WORK/log" && [ -f "$A15/.repo-context/harness-manifest.txt" ]'
cp "$WORK/w15" "$A15/.repo-context/harness-wiring.txt"
CLAUDE_PLUGIN_ROOT="$PLS" CLAUDE_PROJECT_DIR="$A15" bash "$PLS/scripts/install-harness.sh" --remove >"$WORK/log" 2>&1; rc=$?
chk "restored: --remove strips the U+2028 handler too, only the repo's hook is left" \
  '[ "$rc" -eq 0 ] && [ "$(ag_cmds "$A15/.agents/hooks.json")" = "my-lint.Stop ./my-lint.sh" ]'

hdr "Antigravity hooks: a command the template repeats keeps its multiplicity"
PMU="$WORK/plugin-multi"; cp -r "$PAG" "$PMU"
ag_edit "$PMU/template/agents/hooks.json" 'd["mvp-harness"]["SessionStart"] = [h for h in d["mvp-harness"]["SessionStart"] if not h["command"].endswith(" bd-prime")] + [{"type": "command", "command": "python3 ./hooks/ag-hook.py bd-prime", "timeout": t} for t in (10, 20)]'
PC="$PMU" regen
A16="$WORK/ag-multi"; mkfix "$A16"
CLAUDE_PLUGIN_ROOT="$PMU" CLAUDE_PROJECT_DIR="$A16" bash "$PMU/scripts/install-harness.sh" >"$WORK/log" 2>&1; rc=$?
chk "adopt: two rows, one per occurrence" \
  '[ "$rc" -eq 0 ] && agrows "$A16" | grep -qF "$(agid mvp-harness SessionStart "" "$(ag_sub bd-prime)")	" && agrows "$A16" | grep -qF "$(agid mvp-harness SessionStart "" "$(ag_sub bd-prime)" 1)	"'
HOME="$DHOME" CLAUDE_PLUGIN_ROOT="$PMU" CLAUDE_PROJECT_DIR="$A16" bash "$PMU/scripts/doctor.sh" >"$WORK/dlog" 2>&1; rc=$?
chk "doctor: both occurrences present as recorded" '[ "$rc" -eq 0 ] && ! has "wiring: settings-"'
ag_edit "$A16/.agents/hooks.json" 'next(h for h in d["mvp-harness"]["SessionStart"] if h["command"].endswith(" bd-prime") and h["timeout"] == 10)["timeout"] = 15'
CLAUDE_PLUGIN_ROOT="$PMU" CLAUDE_PROJECT_DIR="$A16" bash "$PMU/scripts/install-harness.sh" --remove >"$WORK/log" 2>&1; rc=$?
chk "--remove: the untouched timeout-20 occurrence goes, only the edited one (15) stays" \
  '[ "$rc" -eq 0 ] && [ "$(python3 -c "import json,sys; print([h[\"timeout\"] for h in json.load(open(sys.argv[1]))[\"mvp-harness\"][\"SessionStart\"]])" "$A16/.agents/hooks.json")" = "[15]" ]'

hdr "Antigravity hooks: the doctor resolves nested hook paths and sh -c"
for c in 'python3 ./hooks/team/missing.py' 'sh -c "./hooks/missing.py"'; do
  ag_edit "$AH1" 'd["mvp-harness"]["Stop"] = [{"type": "command", "command": sys.argv[3]}]' "$c"; agdoc "$A1"; rc=$?
  want=".agents/hooks/team/missing.py"; case "$c" in sh*) want=".agents/hooks/missing.py" ;; esac
  chk "[$c] a missing script fails" '[ "$rc" -eq 1 ] && has "runs $want, which does not exist"'
  cp -p "$WORK/ah1.real" "$AH1"
done

for case in 'bash -c "python3 \"./hooks/team/missing.py\""|1' 'python3 -W ignore ./hooks/team/missing.py|1' 'bash -eo pipefail -c "./hooks/team/missing.py"|1' \
            'python3 -c "./hooks/missing.py"|0' 'python3 -Im hooks.missing ./hooks/missing.py|0'; do
  c="${case%|*}"; w="${case##*|}"
  ag_edit "$AH1" 'd["mvp-harness"]["Stop"] = [{"type": "command", "command": sys.argv[3]}]' "$c"; agdoc "$A1"; rc=$?
  if [ "$w" = 1 ]; then chk "[$c] the missing script it runs fails" '[ "$rc" -eq 1 ] && has "runs .agents/hooks/team/missing.py, which does not exist"'
  else chk "[$c] inline code or a module is not a script path: exit 0" '[ "$rc" -eq 0 ] && ! has "does not exist"'; fi
  cp -p "$WORK/ah1.real" "$AH1"
done

hdr "Antigravity hooks: a repo-owned .agents/hooks.json is never deleted"
agown(){ git -C "$1" add -A; git -C "$1" commit -qm own; }
O1="$WORK/ag-own-identical"; mkfix "$O1"; mkdir -p "$O1/.agents"; cp "$AT" "$O1/.agents/hooks.json"; agown "$O1"; agopt "$O1"; rc=$?
chk "byte-identical to the template: adopt records nothing and leaves the bytes" '[ "$rc" -eq 0 ] && [ -z "$(agrows "$O1")" ] && cmp -s "$O1/.agents/hooks.json" "$AT"'
agopt "$O1" --remove; rc=$?
chk "--remove: exit 0, the byte-identical repo file is intact" '[ "$rc" -eq 0 ] && cmp -s "$O1/.agents/hooks.json" "$AT" && [ ! -e "$O1/.repo-context/harness-manifest.txt" ]'
O2="$WORK/ag-own-identical-drop"; mkfix "$O2"; mkdir -p "$O2/.agents"; cp "$AT" "$O2/.agents/hooks.json"; agown "$O2"; agopt "$O2"; nopt "$O2"; rc=$?
chk "an update that drops it from the template leaves the byte-identical repo file and ag-hook.py" \
  '[ "$rc" -eq 0 ] && cmp -s "$O2/.agents/hooks.json" "$AT" && [ -f "$O2/.agents/hooks/ag-hook.py" ]'
# A repo-owned key the template carries too: after the merge the bytes are the template's.
PEN="$WORK/plugin-enabled"; cp -r "$PAG" "$PEN"
python3 - "$PEN/template/agents/hooks.json" <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p)); d["mvp-harness"] = {"enabled": True, **d["mvp-harness"]}
with open(p, "w") as fh:
    json.dump(d, fh, indent=2); fh.write("\n")
PY
PC="$PEN" regen
enopt(){ CLAUDE_PLUGIN_ROOT="$PEN" CLAUDE_PROJECT_DIR="$1" bash "$PEN/scripts/install-harness.sh" "${@:2}" >"$WORK/log" 2>&1; }
O3="$WORK/ag-own-key"; mkfix "$O3"; mkdir -p "$O3/.agents"; printf '{"mvp-harness": {"enabled": true}}\n' > "$O3/.agents/hooks.json"; agown "$O3"; enopt "$O3"; rc=$?
chk "a repo-owned key: the merge result is byte-identical to the template, only the handlers recorded, no .template-new" \
  '[ "$rc" -eq 0 ] && cmp -s "$O3/.agents/hooks.json" "$PEN/template/agents/hooks.json" && [ "$(agrows "$O3" | wc -l | tr -d " ")" = "$NH" ] && ! agrows "$O3" | grep -q "^settings-key" && [ ! -e "$O3/.agents/hooks.json.template-new" ]'
enopt "$O3" --remove; rc=$?
chk "--remove: exit 0, only the repo-owned key is left" \
  '[ "$rc" -eq 0 ] && [ "$(python3 -c "import json,sys; print(json.dumps(json.load(open(sys.argv[1]))))" "$O3/.agents/hooks.json")" = "{\"mvp-harness\": {\"enabled\": true}}" ]'

hdr "Antigravity hooks: a template with a lone surrogate is refused before copying"
PSU="$WORK/plugin-surrogate"; cp -r "$PAG" "$PSU"
ag_edit "$PSU/template/agents/hooks.json" 'd["mvp-harness"]["Stop"] = [{"type": "command", "command": "python3 ./hooks/ag-hook.py \ud800"}]'
PC="$PSU" regen; P="$WORK/ag-tpl-surrogate"; mkfix "$P"; before="$(snap "$P")"
CLAUDE_PLUGIN_ROOT="$PSU" CLAUDE_PROJECT_DIR="$P" bash "$PSU/scripts/install-harness.sh" >"$WORK/log" 2>&1; rc=$?
chk "refused in preflight naming the string, nothing copied, merged or stamped" \
  '[ "$rc" -eq 1 ] && grep -q "preflight refused" "$WORK/log" && grep -q "lone surrogate" "$WORK/log" && [ "$(snap "$P")" = "$before" ]'
cp "$PSU/template/agents/hooks.json" "$AH1"; agdoc "$A1"; rc=$?
chk "the doctor fails a repo file holding one, without a traceback" '[ "$rc" -eq 1 ] && has "FAIL  .agents/hooks.json: the string" && ! has "Traceback"'
cp -p "$WORK/ah1.real" "$AH1"

hdr "a settings merge that crashes stops the installer before any payload file"
# breakms <plugin> <anchor line> <code>: a copy of $PAG whose merge-settings.py runs <code> after <anchor line>.
breakms(){ cp -r "$PAG" "$1"; python3 - "$1/scripts/lib/merge-settings.py" "$2" "$3" <<'PY'
import sys
p, a, code = sys.argv[1:4]; t = open(p).read()
assert t.count("\n" + a + "\n") == 1, (t.count("\n" + a + "\n"), a)
open(p, "w").write(t.replace("\n" + a + "\n", "\n" + a + "\n" + code + "\n"))
PY
}
stopt(){ CLAUDE_PLUGIN_ROOT="$1" CLAUDE_PROJECT_DIR="$2" bash "$1/scripts/install-harness.sh" "${@:3}" >"$WORK/log" 2>&1; }
PCR="$WORK/plugin-crash"; breakms "$PCR" "    if label == AG_LABEL:" "        raise OSError('probe: merge crashed')"
P="$WORK/ag-crash"; mkfix "$P"; stopt "$PCR" "$P"; rc=$?
chk "fresh adopt: exit non-zero naming the file, no stamp, no skill or payload file written" \
  '[ "$rc" -ne 0 ] && grep -q ".agents/hooks.json: merging the harness entries failed" "$WORK/log" && [ ! -e "$P/.repo-context/harness-manifest.txt" ] && [ ! -e "$P/.agents" ] && [ ! -e "$P/.claude" ] && [ ! -e "$P/AGENTS.md" ]'
stopt "$PAG" "$P"; rc=$?
chk "the fault removed: the re-run adopts cleanly, every handler recorded" \
  '[ "$rc" -eq 0 ] && [ -f "$P/.repo-context/harness-manifest.txt" ] && [ -f "$P/.agents/skills/grilling/SKILL.md" ] && [ "$(agrows "$P" | wc -l | tr -d " ")" = "$NH" ]'

hdr "a settings file and its wiring rows are published together or not at all"
# An update from a release without .agents/hooks.json brings the merge in.
breakms "$WORK/plugin-before-publish" "    tmps, undo = [], None" "    if path.endswith('.agents/hooks.json'): raise OSError('probe: disk full')"
breakms "$WORK/plugin-second-rename" "        os.replace(tmps[0], path)" "        if path.endswith('.agents/hooks.json'): tmps.insert(1, wiring + '.gone')"
OWNJ='{"mine": {"Stop": [{"type": "command", "command": "./mine.sh"}]}}'
ag_kept(){ if [ "$had" = own ]; then [ "$(cat "$P/.agents/hooks.json")" = "$OWNJ" ]; else [ ! -e "$P/.agents/hooks.json" ]; fi; }
ag_cleaned(){ if [ "$had" = own ]; then [ "$(ag_cmds "$P/.agents/hooks.json")" = "mine.Stop ./mine.sh" ]; else [ ! -e "$P/.agents/hooks.json" ]; fi; }
for case in before-publish second-rename; do for had in absent own; do
  P="$WORK/ag-$case-$had"; mkfix "$P"
  if [ "$had" = own ]; then mkdir -p "$P/.agents"; printf '%s\n' "$OWNJ" > "$P/.agents/hooks.json"; git -C "$P" add -A; git -C "$P" commit -qm own; fi
  nopt "$P"; wb="$(cat "$P/.repo-context/harness-wiring.txt")"; mb="$(cat "$P/.repo-context/harness-manifest.txt")"
  stopt "$WORK/plugin-$case" "$P" --update; rc=$?
  chk "$case, .agents/hooks.json $had: exit non-zero; it, the wiring record and the stamp unchanged, no temporary file left" \
    '[ "$rc" -ne 0 ] && grep -q "publishing the harness entries failed" "$WORK/log" && ag_kept && [ "$(cat "$P/.repo-context/harness-wiring.txt")" = "$wb" ] && [ "$(cat "$P/.repo-context/harness-manifest.txt")" = "$mb" ] && [ -z "$(find "$P" -maxdepth 2 -name ".*.tmp")" ]'
  stopt "$PAG" "$P" --update; rc=$?
  chk "$case, $had: the re-run records every handler" '[ "$rc" -eq 0 ] && [ "$(agrows "$P" | wc -l | tr -d " ")" = "$NH" ]'
  stopt "$PAG" "$P" --remove; rc=$?
  chk "$case, $had: --remove then cleans every one up" '[ "$rc" -eq 0 ] && ag_cleaned'
done; done
P="$WORK/ag-fresh-pubfail"; mkfix "$P"
stopt "$WORK/plugin-before-publish" "$P"; rc=$?
chk "fresh adopt failing on .agents/hooks.json publish: .claude hooks already laid & executable, .agents/skills still absent" \
  '[ "$rc" -ne 0 ] && [ -f "$P/.claude/settings.json" ] && [ -x "$P/.claude/hooks/bd-prime.sh" ] && [ -x "$P/.claude/hooks/block-dangerous-commands.sh" ] && [ ! -e "$P/.agents/skills" ] && [ ! -e "$P/.repo-context/harness-manifest.txt" ]'
stopt "$PAG" "$P"; rc=$?
chk "retrying fresh adopt after publish failure succeeds with zero skill clashes" \
  '[ "$rc" -eq 0 ] && [ -f "$P/.repo-context/harness-manifest.txt" ] && [ -f "$P/.agents/skills/grilling/SKILL.md" ] && [ "$(agrows "$P" | wc -l | tr -d " ")" = "$NH" ]'
P="$WORK/ag-race"; mkdir -p "$P"; printf '{}\n' > "$P/hooks.json"; MS="$PAG/scripts/lib/merge-settings.py"; : > "$P/w"
python3 -B "$MS" --stage "$P/new" "$P/hooks.json" "$AT" .agents/hooks.json "$P/w" > "$P/out"
chk "--stage leaves the settings file alone" '[ "$(cat "$P/hooks.json")" = "{}" ] && [ -s "$P/new" ]'
printf '{"late": {}}\n' > "$P/hooks.json"
chk "--commit refuses a settings file edited since it was staged, both files unchanged" \
  '! python3 -B "$MS" --commit "$P/new" "$P/out" "$P/hooks.json" "$P/w" 2>/dev/null && [ "$(cat "$P/hooks.json")" = "{\"late\": {}}" ] && [ ! -s "$P/w" ]'

hdr "Antigravity hooks: --remove deletes only the file and named hook the installer created"
ownrows(){ grep "^settings-owner	" "$1/.repo-context/harness-wiring.txt" | cut -f2,3 | LC_ALL=C sort; }
s64(){ printf '%s' "$1" | sha256sum | cut -d' ' -f1; }
GROW=".agents/hooks.json group:mvp-harness	$(s64 group)"; FROW=".agents/hooks.json file	$(s64 file)"
for case in absent empty empty-hook identical own-hook; do
  P="$WORK/ag-owner-$case"; mkfix "$P"; J="$P/.agents/hooks.json"; mkdir -p "$P/.agents"; want=""; n="$NH"
  case "$case" in
    absent) want="$FROW"$'\n'"$GROW" ;;
    empty) printf '{}\n' > "$J"; want="$GROW" ;;
    empty-hook) printf '{"mvp-harness": {}}\n' > "$J" ;;
    identical) cp "$AT" "$J"; n=0 ;;
    own-hook) printf '{"mine": {}}\n' > "$J"; want="$GROW" ;;
  esac
  [ ! -e "$J" ] || cp "$J" "$WORK/owner.before"
  git -C "$P" add -A; git -C "$P" commit -qm own --allow-empty; agopt "$P"; rc=$?
  chk "$case: adopt records $n handlers and exactly what it created" \
    '[ "$rc" -eq 0 ] && [ "$(agrows "$P" | grep -c .)" = "$n" ] && [ "$(ownrows "$P")" = "$want" ]'
  agdoc "$P"; rc=$?
  chk "$case: doctor exit 0, no wiring warning" '[ "$rc" -eq 0 ] && ! has "wiring: settings-" && has "PASS  wiring record: "'
  agopt "$P" --update; rc=$?
  chk "$case: an update leaves the ownership rows as they were" '[ "$rc" -eq 0 ] && [ "$(ownrows "$P")" = "$want" ]'
  agopt "$P" --remove; rc=$?
  if [ "$case" = absent ]; then chk "$case: --remove deletes the file" '[ "$rc" -eq 0 ] && [ ! -e "$J" ]'
  else chk "$case: --remove leaves the file as the repo had it" '[ "$rc" -eq 0 ] && same_json "$J" "$WORK/owner.before"'; fi
done
P="$WORK/ag-owner-added"; mkfix "$P"; agopt "$P"
ag_edit "$P/.agents/hooks.json" 'd["mine"] = {"Stop": [{"type": "command", "command": "true"}]}; d["mvp-harness"]["Stop"] = [{"type": "command", "command": "true"}]'
agdoc "$P"; rc=$?
chk "a hook the repo adds to a created file or named hook draws no ownership warning" '[ "$rc" -eq 0 ] && ! has "wiring: settings-owner"'
ag_edit "$P/.agents/hooks.json" 'd["renamed"] = d.pop("mvp-harness")'; agdoc "$P"; rc=$?
chk "a created named hook that is gone is a warning" '[ "$rc" -eq 0 ] && has "WARN  wiring: settings-owner group:mvp-harness in .agents/hooks.json is gone"'

hdr "Antigravity hooks: a managed wrapper that calls ag-hook.py keeps what the adapter runs"
PWR="$WORK/plugin-wrap"; cp -r "$PAG" "$PWR"
printf '#!/usr/bin/env bash\nexec python3 ./hooks/ag-hook.py bead-mirror-session\n' > "$PWR/template/agents/hooks/wrap.sh"; chmod +x "$PWR/template/agents/hooks/wrap.sh"
PC="$PWR" regen
wropt(){ CLAUDE_PLUGIN_ROOT="$PWR" CLAUDE_PROJECT_DIR="$1" bash "$PWR/scripts/install-harness.sh" "${@:2}" >"$WORK/log" 2>&1; }
for case in wrapper-only direct-and-wrapper; do
  P="$WORK/ag-$case"; mkfix "$P"; wropt "$P"
  ag_edit "$P/.agents/hooks.json" 'd["mine"] = {"Stop": [{"type": "command", "command": c} for c in sys.argv[3:]]}' ./hooks/wrap.sh \
    $([ "$case" = wrapper-only ] || printf './hooks/ag-hook.py')
  [ "$case" = wrapper-only ] || ag_edit "$P/.agents/hooks.json" 'd["mine"]["Stop"][1]["command"] = "python3 ./hooks/ag-hook.py bd-prime"; d["mine"]["Stop"].reverse()'
  wropt "$P" --remove; rc=$?
  chk "$case: --remove keeps the wrapper, ag-hook.py, bead-mirror-session.sh and bead-mirror.py" \
    '[ "$rc" -eq 0 ] && [ -f "$P/.agents/hooks/wrap.sh" ] && [ -f "$P/.agents/hooks/ag-hook.py" ] && [ -f "$P/.claude/hooks/bead-mirror-session.sh" ] && [ -f "$P/.claude/hooks/bead-mirror.py" ]'
done

hdr "Antigravity hooks: a template config that is a FIFO or a link is never opened"
PFI="$WORK/plugin-fifo"; cp -r "$PAG" "$PFI"; FT="$PFI/template/agents/hooks.json"
for case in fifo link; do
  rm -f "$FT"; if [ "$case" = fifo ]; then mkfifo "$FT"; else ln -s "$AT" "$FT"; fi
  got="$(timeout 20 python3 -B "$PFI/scripts/lib/remove-harness.py" --retained-hooks "$A1" "$A1/.repo-context/harness-manifest.txt")"; rc=$?
  chk "$case at template/agents/hooks.json: --retained-hooks returns at once, ag-hook.py retained" '[ "$rc" -eq 0 ] && printf "%s\n" "$got" | grep -qxF .agents/hooks/ag-hook.py'
done

hdr "--remove: the plugin's template is read through no link and may hold a malformed config"
TO="$WORK/tpl-owner"; mkdir -p "$TO/.claude/hooks" "$TO/.codex/hooks" "$TO/.repo-context"; : > "$TO/new"
for f in .claude/hooks/bd-prime.sh .codex/hooks/bd-prime.sh; do printf 'x\n' > "$TO/$f"; printf '%s\t%s\n' "${f#.}" "$(s64 x)" >> "$TO/.repo-context/harness-manifest.txt"; done
cp "$PC/template/claude/settings.json" "$TO/.claude/settings.json"
toret(){ python3 -B "$1/scripts/lib/remove-harness.py" --retained-hooks "$TO" "$TO/new" 2>"$WORK/err" | tr '\n' ' '; }
chk "control: a template command keeps only its own side's hook" '[ "$(toret "$PC")" = ".claude/hooks/bd-prime.sh " ]'
PTL="$WORK/plugin-tpl-link"; cp -r "$PC" "$PTL"; mv "$PTL/template" "$WORK/tpl-away"; ln -s "$WORK/tpl-away" "$PTL/template"
chk "a linked template/: not read, both files of the name kept" '[ "$(toret "$PTL")" = ".claude/hooks/bd-prime.sh .codex/hooks/bd-prime.sh " ]'
PTM="$WORK/plugin-tpl-malformed"; cp -r "$PAG" "$PTM"
for bad in '{"hooks":{"Stop":[{"hooks":1}]}}' '{"hooks":{"Stop":[{"hooks":[1]}]}}' '{"hooks":{"Stop":1}}' '{"hooks":[]}' '[]'; do
  printf '%s\n' "$bad" > "$PTM/template/claude/settings.json"; printf '%s\n' "$bad" > "$PTM/template/codex/hooks.json"
  chk "template configs $bad: --retained-hooks answers conservatively, no traceback" \
    '[ "$(toret "$PTM")" = ".claude/hooks/bd-prime.sh .codex/hooks/bd-prime.sh " ] && [ ! -s "$WORK/err" ]'
done
printf '{"hooks":{"Stop":[{"hooks":1}]}}\n' > "$PTM/template/claude/settings.json"
P="$WORK/tpl-malformed-rm"; mkfix "$P"; agopt "$P"; stopt "$PTM" "$P" --remove; rc=$?
chk "a template group whose hooks is 1: --remove exits 0 and finishes" \
  '[ "$rc" -eq 0 ] && ! grep -q Traceback "$WORK/log" && [ ! -e "$P/.repo-context/harness-manifest.txt" ] && [ ! -e "$P/.agents/hooks.json" ]'
P="$WORK/repo-malformed-rm"; mkfix "$P"; agopt "$P"
ag_edit "$P/.claude/settings.json" 'd["hooks"]["Stop"] = [{"hooks": 1}]'; stopt "$PAG" "$P" --remove; rc=$?
chk "the same group in the repo's .claude/settings.json: --remove finishes and keeps it" \
  '[ "$rc" -eq 0 ] && ! grep -q Traceback "$WORK/log" && [ ! -e "$P/.repo-context/harness-manifest.txt" ] && grep -q "\"hooks\": 1" "$P/.claude/settings.json"'

hdr "Antigravity hooks: a settings-key row naming an event, or a repeated row, fails doctor and --remove"
A17="$WORK/ag-rows"; mkfix "$A17"; agopt "$A17"; AJ17="$A17/.agents/hooks.json"; W17="$A17/.repo-context/harness-wiring.txt"; cp "$W17" "$WORK/w17"
ag_edit "$AJ17" 'd["mvp-harness"]["Stop"] = [{"type": "command", "command": "true"}]'; sb="$(sha256sum < "$AJ17")"
sfp="$(python3 -c 'import hashlib,json,sys; print(hashlib.sha256(json.dumps(json.load(open(sys.argv[1]))["mvp-harness"]["Stop"],sort_keys=True,separators=(",",":")).encode()).hexdigest())' "$AJ17")"
OJ=".agents/hooks.json"; s="$(s64 x)"
for case in event-key duplicate owner-target owner-encoding owner-digest owner-wrong-fp owner-label owner-duplicate; do
  cp "$WORK/w17" "$W17"
  if [ "$case" = event-key ]; then printf 'settings-key\t.agents/hooks.json mvp-harness.Stop\t%s\n' "$sfp" >> "$W17"; dw="event name 'Stop' cannot be a settings-key"; rw="$dw"
  elif [ "$case" = duplicate ]; then agrows "$A17" | head -n 1 >> "$W17"; dw="duplicate settings-hook row"; rw="duplicate wiring row settings-hook"
  else
    dw="malformed settings-owner row"; rw="is malformed"
    case "$case" in
      owner-target) row="$OJ folder	$s" ;;
      owner-encoding) row="$OJ group:a%zz	$(s64 group)" ;;
      owner-digest) row="$OJ group:other	abc" ;;
      owner-wrong-fp) row="$OJ file	$(s64 group)" ;;
      owner-label) row=".claude/settings.json file	$(s64 file)"; dw="unknown settings file: '.claude/settings.json'" ;;
      owner-duplicate) row="$OJ file	$(s64 file)"; dw="duplicate settings-owner row"; rw="duplicate wiring row settings-owner" ;;
    esac
    printf 'settings-owner\t%s\n' "$row" >> "$W17"
  fi
  agdoc "$A17"; rc=$?
  chk "$case row: the doctor fails it, named" '[ "$rc" -eq 1 ] && grep "FAIL  .repo-context/harness-wiring.txt:[0-9]*: " "$WORK/dlog" | grep -qF "$dw"'
  agopt "$A17" --remove; rc=$?
  chk "$case row: --remove refuses, nothing changed" \
    '[ "$rc" -eq 1 ] && grep -q "nothing was changed" "$WORK/log" && grep -qF "$rw" "$WORK/log" && [ "$(sha256sum < "$AJ17")" = "$sb" ] && [ -f "$A17/.repo-context/harness-manifest.txt" ]'
done

hdr "Codex hooks.json: early merge restoring old stamp bytes never overwrites local edits"
PCX="$WORK/plugin-codex-restore"; cp -r "$PAG" "$PCX"
X1='bash "$(git rev-parse --show-toplevel)/.codex/hooks/bd-prime.sh"'
X2='bash "$(git rev-parse --show-toplevel)/.codex/hooks/block-dangerous-commands.sh"'
python3 - "$PCX/template/codex/hooks.json" "$X1" "$X2" <<'PY'
import json, sys
d = {"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": sys.argv[3]}]}],
               "SessionStart": [{"matcher": "", "hooks": [{"type": "command", "command": sys.argv[2]}]}]}}
open(sys.argv[1], "w").write(json.dumps(d, indent=2) + "\n")
PY
PC="$PCX" regen
CX="$WORK/codex-restore"; mkfix "$CX"; stopt "$PCX" "$CX"
python3 - "$CX/.codex/hooks.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["hooks"].pop("SessionStart")
open(sys.argv[1], "w").write(json.dumps(d, indent=2) + "\n")
PY
python3 - "$PCX/template/codex/hooks.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["hooks"].pop("PreToolUse")
open(sys.argv[1], "w").write(json.dumps(d, indent=2) + "\n")
PY
PC="$PCX" regen
stopt "$PCX" "$CX" --update; rc=$?
chk "update keeps PreToolUse even when merge restores old stamp bytes, writes .template-new" \
  '[ "$rc" -eq 0 ] && [ "$(cmd_count "$CX/.codex/hooks.json" "$X2")" = 1 ] && [ "$(cmd_count "$CX/.codex/hooks.json" "$X1")" = 1 ] && [ -f "$CX/.codex/hooks.json.template-new" ]'

# Failure-and-retry Case 1: Antigravity publish fails during exact-byte restoration.
CX2="$WORK/codex-restore-retry"; mkfix "$CX2"
PCX1="$WORK/plugin-codex-restore-v1"; cp -r "$PAG" "$PCX1"
python3 - "$PCX1/template/codex/hooks.json" "$X1" "$X2" <<'PY'
import json, sys
d = {"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": sys.argv[3]}]}],
               "SessionStart": [{"matcher": "", "hooks": [{"type": "command", "command": sys.argv[2]}]}]}}
open(sys.argv[1], "w").write(json.dumps(d, indent=2) + "\n")
PY
PC="$PCX1" regen; stopt "$PCX1" "$CX2"
python3 - "$CX2/.codex/hooks.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["hooks"].pop("SessionStart")
open(sys.argv[1], "w").write(json.dumps(d, indent=2) + "\n")
PY
PCX2="$WORK/plugin-codex-restore-v2"; cp -r "$PCX1" "$PCX2"
python3 - "$PCX2/template/codex/hooks.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["hooks"].pop("PreToolUse")
open(sys.argv[1], "w").write(json.dumps(d, indent=2) + "\n")
PY
ag_edit "$PCX2/template/agents/hooks.json" 'd["mvp-harness"]["Stop"] = [{"type": "command", "command": "python3 ./hooks/ag-hook.py bd-prime"}]'
PC="$PCX2" regen
PCX2F="$WORK/plugin-codex-restore-v2-fail"; cp -r "$PCX2" "$PCX2F"
python3 - "$PCX2F/scripts/lib/merge-settings.py" <<'PY'
import sys
p = sys.argv[1]; t = open(p).read()
a = "    tmps, undo = [], None"
assert t.count("\n" + a + "\n") == 1
open(p, "w").write(t.replace("\n" + a + "\n", "\n" + a + "\n    if path.endswith('.agents/hooks.json'): raise OSError('probe: ag commit failed')\n"))
PY
stopt "$PCX2F" "$CX2" --update; rc=$?
chk "Antigravity publish failure leaves .codex/hooks.json untouched before retry" \
  '[ "$rc" -ne 0 ] && [ "$(cmd_count "$CX2/.codex/hooks.json" "$X2")" = 1 ] && [ "$(cmd_count "$CX2/.codex/hooks.json" "$X1")" = 0 ]'
stopt "$PCX2" "$CX2" --update; rc=$?
chk "retry after Antigravity publish failure preserves PreToolUse and writes .template-new" \
  '[ "$rc" -eq 0 ] && [ "$(cmd_count "$CX2/.codex/hooks.json" "$X2")" = 1 ] && [ "$(cmd_count "$CX2/.codex/hooks.json" "$X1")" = 1 ] && [ -f "$CX2/.codex/hooks.json.template-new" ]'

# Failure-and-retry Case 2: deleted .codex/hooks.json recreated after Antigravity publish failure.
CX3="$WORK/codex-deleted-retry"; mkfix "$CX3"; mkdir -p "$CX3/.codex"
printf '{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "./mine.sh"}]}]}}\n' > "$CX3/.codex/hooks.json"
git -C "$CX3" add -A; git -C "$CX3" commit -qm own
stopt "$PCX1" "$CX3"
rm -f "$CX3/.codex/hooks.json" "$CX3/.codex/hooks.json.template-new"
X3='bash "$(git rev-parse --show-toplevel)/.codex/hooks/bead-mirror-session.sh"'
PCX3="$WORK/plugin-codex-del-v2"; cp -r "$PCX2" "$PCX3"
python3 - "$PCX3/template/codex/hooks.json" "$X3" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["hooks"]["SessionStart"].append({"matcher": "", "hooks": [{"type": "command", "command": sys.argv[2]}]})
open(sys.argv[1], "w").write(json.dumps(d, indent=2) + "\n")
PY
PC="$PCX3" regen
PCX3F="$WORK/plugin-codex-del-v2-fail"; cp -r "$PCX3" "$PCX3F"
python3 - "$PCX3F/scripts/lib/merge-settings.py" <<'PY'
import sys
p = sys.argv[1]; t = open(p).read()
a = "    tmps, undo = [], None"
assert t.count("\n" + a + "\n") == 1
open(p, "w").write(t.replace("\n" + a + "\n", "\n" + a + "\n    if path.endswith('.agents/hooks.json'): raise OSError('probe: ag commit failed')\n"))
PY
stopt "$PCX3F" "$CX3" --update; rc=$?
chk "deleted .codex/hooks.json stays absent when Antigravity publish fails" \
  '[ "$rc" -ne 0 ] && [ ! -e "$CX3/.codex/hooks.json" ]'
stopt "$PCX3" "$CX3" --update; rc=$?
chk "retry recreates deleted .codex/hooks.json with only the new hook and no .template-new" \
  '[ "$rc" -eq 0 ] && [ "$(cmd_count "$CX3/.codex/hooks.json" "$X3")" = 1 ] && [ "$(cmd_count "$CX3/.codex/hooks.json" "$X1")" = 0 ] && [ ! -e "$CX3/.codex/hooks.json.template-new" ]'

# Clean update with historical wiring rows whose bytes match the stamp: drops obsolete hook, no sidecar.
CX4="$WORK/codex-clean-historical"; mkfix "$CX4"; mkdir -p "$CX4/.codex"
python3 - "$CX4/.codex/hooks.json" "$X2" <<'PY'
import json, sys
open(sys.argv[1], "w").write(json.dumps({"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": sys.argv[2]}]}]}}, indent=2) + "\n")
PY
git -C "$CX4" add -A; git -C "$CX4" commit -qm own
stopt "$PCX1" "$CX4"; rm -f "$CX4/.codex/hooks.json.template-new"
stopt "$PCX2" "$CX4" --update; rc=$?
chk "clean update with historical wiring rows drops obsolete hook with no .template-new" \
  '[ "$rc" -eq 0 ] && [ "$(cmd_count "$CX4/.codex/hooks.json" "$X2")" = 0 ] && [ "$(cmd_count "$CX4/.codex/hooks.json" "$X1")" = 1 ] && [ ! -e "$CX4/.codex/hooks.json.template-new" ]'

# Section 8 atomic stamp-publish failure (deterministic under root and non-root):
# .repo-context/harness-pending.txt preserves Codex conflict/skip AND newly added skills across retry.
break_stamp(){
  cp -r "$1" "$2"
  python3 - "$2/scripts/install-harness.sh" <<'PY'
import sys
p = sys.argv[1]; t = open(p).read()
needle = 'if cp -p "$NEW_MANIFEST" "$stmp" && publish_tmp "$stmp" "$STAMP"; then'
assert t.count(needle) == 1
open(p, "w").write(t.replace(needle, 'if false; then'))
PY
}
break_stamp "$PCX2" "$WORK/plugin-codex-restore-v2-sf"
CX5="$WORK/codex-stampfail-restore"; mkfix "$CX5"; stopt "$PCX1" "$CX5"
python3 - "$CX5/.codex/hooks.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["hooks"].pop("SessionStart")
open(sys.argv[1], "w").write(json.dumps(d, indent=2) + "\n")
PY
st_before="$(sha256sum < "$CX5/.repo-context/harness-manifest.txt")"
stopt "$WORK/plugin-codex-restore-v2-sf" "$CX5" --update; rc=$?
chk "stamp-publish failure leaves .repo-context/harness-manifest.txt intact and writes .repo-context/harness-pending.txt" \
  '[ "$rc" -ne 0 ] && [ "$(sha256sum < "$CX5/.repo-context/harness-manifest.txt")" = "$st_before" ] && [ -f "$CX5/.repo-context/harness-pending.txt" ]'
rm -f "$CX5/.codex/hooks.json.template-new"
stopt "$PCX2" "$CX5" --update; rc=$?
chk "retry after stamp-publish failure keeps PreToolUse, writes .template-new, clears .repo-context/harness-pending.txt" \
  '[ "$rc" -eq 0 ] && [ "$(cmd_count "$CX5/.codex/hooks.json" "$X2")" = 1 ] && [ "$(cmd_count "$CX5/.codex/hooks.json" "$X1")" = 1 ] && [ -f "$CX5/.codex/hooks.json.template-new" ] && [ ! -e "$CX5/.repo-context/harness-pending.txt" ]'

break_stamp "$PCX3" "$WORK/plugin-codex-del-v2-sf"
CX6="$WORK/codex-stampfail-deleted"; mkfix "$CX6"; mkdir -p "$CX6/.codex"
printf '{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "./mine.sh"}]}]}}\n' > "$CX6/.codex/hooks.json"
git -C "$CX6" add -A; git -C "$CX6" commit -qm own
stopt "$PCX1" "$CX6"; rm -f "$CX6/.codex/hooks.json" "$CX6/.codex/hooks.json.template-new"
stopt "$WORK/plugin-codex-del-v2-sf" "$CX6" --update; rc=$?
chk "deleted Codex recreate + stamp-publish failure leaves .repo-context/harness-pending.txt" '[ "$rc" -ne 0 ] && [ -f "$CX6/.repo-context/harness-pending.txt" ]'
stopt "$PCX3" "$CX6" --update; rc=$?
chk "retry after deleted-Codex stamp-publish failure keeps only X3, no .template-new, clears .repo-context/harness-pending.txt" \
  '[ "$rc" -eq 0 ] && [ "$(cmd_count "$CX6/.codex/hooks.json" "$X3")" = 1 ] && [ "$(cmd_count "$CX6/.codex/hooks.json" "$X1")" = 0 ] && [ ! -e "$CX6/.codex/hooks.json.template-new" ] && [ ! -e "$CX6/.repo-context/harness-pending.txt" ]'

# Update adding a new skill + Codex commit failure: skill stays absent so retry passes preflight.
PCX_SK="$WORK/plugin-codex-newskill"; cp -r "$PCX2" "$PCX_SK"
mkdir -p "$PCX_SK/template/agents/skills/added-probe"
printf -- '---\nname: added-probe\ndescription: probe\n---\n' > "$PCX_SK/template/agents/skills/added-probe/SKILL.md"
PC="$PCX_SK" regen
PCX_SKF="$WORK/plugin-codex-newskill-fail"; cp -r "$PCX_SK" "$PCX_SKF"
python3 - "$PCX_SKF/scripts/lib/merge-settings.py" <<'PY'
import sys
p = sys.argv[1]; t = open(p).read()
a = "    tmps, undo = [], None"
assert t.count("\n" + a + "\n") == 1
open(p, "w").write(t.replace("\n" + a + "\n", "\n" + a + "\n    if path.endswith('.codex/hooks.json'): raise OSError('probe: codex commit failed')\n"))
PY
CX7="$WORK/codex-newskill-retry"; mkfix "$CX7"; stopt "$PCX1" "$CX7"
python3 - "$CX7/.codex/hooks.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["hooks"].pop("SessionStart")
open(sys.argv[1], "w").write(json.dumps(d, indent=2) + "\n")
PY
stopt "$PCX_SKF" "$CX7" --update; rc=$?
chk "Codex commit failure leaves newly added skill absent and removes .repo-context/harness-pending.txt" \
  '[ "$rc" -ne 0 ] && [ ! -e "$CX7/.agents/skills/added-probe" ] && [ ! -e "$CX7/.repo-context/harness-pending.txt" ]'
stopt "$PCX_SK" "$CX7" --update; rc=$?
chk "retry after Codex commit failure lays newly added skill with zero preflight clash" \
  '[ "$rc" -eq 0 ] && [ -f "$CX7/.agents/skills/added-probe/SKILL.md" ] && [ "$(cmd_count "$CX7/.codex/hooks.json" "$X2")" = 1 ] && [ "$(cmd_count "$CX7/.codex/hooks.json" "$X1")" = 1 ] && [ ! -e "$CX7/.repo-context/harness-pending.txt" ]'

# Combined: new skill + exact-byte Codex restoration + stamp-publish failure (CX8).
break_stamp "$PCX_SK" "$WORK/plugin-codex-newskill-sf"
CX8="$WORK/codex-combined-sf"; mkfix "$CX8"; stopt "$PCX1" "$CX8"
python3 - "$CX8/.codex/hooks.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["hooks"].pop("SessionStart")
open(sys.argv[1], "w").write(json.dumps(d, indent=2) + "\n")
PY
stopt "$WORK/plugin-codex-newskill-sf" "$CX8" --update; rc=$?
chk "combined new skill + stamp-publish failure records both in .repo-context/harness-pending.txt" \
  '[ "$rc" -ne 0 ] && [ -f "$CX8/.agents/skills/added-probe/SKILL.md" ] && grep -q "^codex/hooks.json	conflict	" "$CX8/.repo-context/harness-pending.txt" && grep -q "^skill	added-probe	" "$CX8/.repo-context/harness-pending.txt"'
# User edit inside pending skill is still refused (never clobbered).
printf '# local edit\n' >> "$CX8/.agents/skills/added-probe/SKILL.md"
stopt "$PCX_SK" "$CX8" --update; rc=$?
chk "modified file inside pending skill is still refused at preflight" '[ "$rc" -ne 0 ] && grep -q "added-probe" "$WORK/log"'
cp -p "$PCX_SK/template/agents/skills/added-probe/SKILL.md" "$CX8/.agents/skills/added-probe/SKILL.md"
rm -f "$CX8/.codex/hooks.json.template-new"
stopt "$PCX_SK" "$CX8" --update; rc=$?
chk "combined retry passes preflight, keeps PreToolUse, writes .template-new, clears .repo-context/harness-pending.txt" \
  '[ "$rc" -eq 0 ] && [ -f "$CX8/.agents/skills/added-probe/SKILL.md" ] && [ "$(cmd_count "$CX8/.codex/hooks.json" "$X2")" = 1 ] && [ "$(cmd_count "$CX8/.codex/hooks.json" "$X1")" = 1 ] && [ -f "$CX8/.codex/hooks.json.template-new" ] && [ ! -e "$CX8/.repo-context/harness-pending.txt" ]'

# Unrecognized .repo-context/harness-pending.txt is refused untouched; missing incoming manifest refused; failed staged hash refused.
CX9="$WORK/codex-unrelated-pending"; mkfix "$CX9"; stopt "$PCX1" "$CX9"
printf 'unrelated repo notes\n' > "$CX9/.repo-context/harness-pending.txt"
stopt "$PCX1" "$CX9" --update; rc=$?
chk "unrelated .repo-context/harness-pending.txt is refused at preflight and kept intact" \
  '[ "$rc" -ne 0 ] && grep -q "unrecognised content" "$WORK/log" && [ "$(cat "$CX9/.repo-context/harness-pending.txt")" = "unrelated repo notes" ]'
PCX_NOMAN="$WORK/plugin-no-manifest"; cp -r "$PCX2" "$PCX_NOMAN"; rm -f "$PCX_NOMAN/template/harness-manifest.txt"
stopt "$PCX_NOMAN" "$CX9" --update; rc=$?
chk "missing template/harness-manifest.txt is refused before touching anything" \
  '[ "$rc" -ne 0 ] && grep -q "template manifest missing" "$WORK/log" && [ "$(cat "$CX9/.repo-context/harness-pending.txt")" = "unrelated repo notes" ]'
PCX_BADHASH="$WORK/plugin-bad-hash"; cp -r "$PCX2" "$PCX_BADHASH"
python3 - "$PCX_BADHASH/scripts/install-harness.sh" <<'PY'
import sys
p = sys.argv[1]; t = open(p).read()
needle = 'staged_hash="$(hp_hash "$MERGE_STAGE/$1.json")"'
assert t.count(needle) == 1
open(p, "w").write(t.replace(needle, 'staged_hash="$(false)"'))
PY
CX10="$WORK/codex-bad-hash"; mkfix "$CX10"; stopt "$PCX1" "$CX10"
python3 - "$CX10/.codex/hooks.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["hooks"].pop("SessionStart")
open(sys.argv[1], "w").write(json.dumps(d, indent=2) + "\n")
PY
xb="$(sha256sum < "$CX10/.codex/hooks.json")"
stopt "$PCX_BADHASH" "$CX10" --update; rc=$?
chk "failed staged hash aborts with diagnostic before writing .repo-context/harness-pending.txt or mutating .codex/hooks.json" \
  '[ "$rc" -ne 0 ] && grep -q "cannot hash staged merge" "$WORK/log" && [ ! -e "$CX10/.repo-context/harness-pending.txt" ] && [ "$(sha256sum < "$CX10/.codex/hooks.json")" = "$xb" ]'

# Fresh adopt failing at atomic stamp publish: routes.md not yet written, retry succeeds cleanly.
CX11="$WORK/codex-fresh-stampfail"; mkfix "$CX11"
stopt "$WORK/plugin-codex-restore-v2-sf" "$CX11"; rc=$?
chk "fresh adopt stamp-publish failure leaves .repo-context/harness-pending.txt and defers routes.md" \
  '[ "$rc" -ne 0 ] && [ -f "$CX11/.repo-context/harness-pending.txt" ] && [ ! -e "$CX11/.agents/skills/mvp-mode/routes.md" ]'
stopt "$PCX2" "$CX11"; rc=$?
chk "fresh adopt retry after stamp-publish failure succeeds, writes routes.md, clears .repo-context/harness-pending.txt" \
  '[ "$rc" -eq 0 ] && [ -f "$CX11/.repo-context/harness-manifest.txt" ] && [ -f "$CX11/.agents/skills/mvp-mode/routes.md" ] && [ ! -e "$CX11/.repo-context/harness-pending.txt" ]'

hdr "installer records live in .repo-context/: legacy root .harness-*.txt records move on update"
# legacify <fix>: put the records back where releases up to 1.1 kept them.
legacify(){ for k in manifest wiring retired pending; do
  if [ -f "$1/.repo-context/harness-$k.txt" ]; then mv "$1/.repo-context/harness-$k.txt" "$1/.harness-$k.txt"; fi; done; }
rootless(){ [ -z "$(cd "$1" && ls -A | grep '^\.harness-')" ]; }
hs_with(){ CLAUDE_PLUGIN_ROOT="$1" CLAUDE_PROJECT_DIR="$2" bash "$1/scripts/install-harness.sh" "${@:3}" >"$WORK/log" 2>&1; }
LG="$WORK/legacy-records"; mkfix "$LG"; adopt "$LG"
printf '# withdrawn units\nno-such-unit\n' > "$LG/.repo-context/harness-retired.txt"
legacify "$LG"
m0="$(sha256sum < "$LG/.harness-manifest.txt")"; w0="$(sha256sum < "$LG/.harness-wiring.txt")"; r0="$(sha256sum < "$LG/.harness-retired.txt")"
doc "$LG"; rc=$?
chk "doctor: legacy root records and no .repo-context stamp FAIL, recommending update" \
  '[ "$rc" -eq 1 ] && has "FAIL  legacy root harness record(s) .harness-manifest.txt, .harness-wiring.txt, .harness-retired.txt and no .repo-context/harness-manifest.txt: run update" && ! has "stray legacy"'
before="$(snap "$LG")"
hs_in "$LG" fork grilling as my-grill; rc=$?
chk "fork refuses legacy root records (run update first), writing nothing" '[ "$rc" -ne 0 ] && grep -q "run update first" "$WORK/log" && [ "$(snap "$LG")" = "$before" ]'
hs_in "$LG" --remove; rc=$?
chk "--remove refuses legacy root records (run update first), writing nothing" '[ "$rc" -ne 0 ] && grep -q "run update first" "$WORK/log" && [ "$(snap "$LG")" = "$before" ]'
hs_in "$LG" --update; rc=$?
chk "update moves the legacy manifest, wiring and retired records into .repo-context/ and leaves no root copy" \
  '[ "$rc" -eq 0 ] && rootless "$LG" && grep -qF ".harness-manifest.txt -> .repo-context/harness-manifest.txt" "$WORK/log" && grep -qF ".harness-wiring.txt -> .repo-context/harness-wiring.txt" "$WORK/log" && grep -qF ".harness-retired.txt -> .repo-context/harness-retired.txt" "$WORK/log"'
chk "the moved records keep their content" '[ "$(sha256sum < "$LG/.repo-context/harness-manifest.txt")" = "$m0" ] && [ "$(sha256sum < "$LG/.repo-context/harness-wiring.txt")" = "$w0" ] && [ "$(sha256sum < "$LG/.repo-context/harness-retired.txt")" = "$r0" ]'
doc "$LG"; rc=$?
chk "doctor after the move: stamp checked from .repo-context/, nothing legacy flagged" '! has "legacy root" && has "stamped file(s) match the stamp" && ! has "FAIL  .repo-context/harness"'
for k in manifest wiring retired pending; do
  if [ "$k" = pending ]; then
    printf '# mvp-plugin pending state (removed once .repo-context/harness-manifest.txt advances)\n' > "$LG/.repo-context/harness-pending.txt"
  fi
  cp -p "$LG/.repo-context/harness-$k.txt" "$LG/.harness-$k.txt"
  doc "$LG"; rc=$?
  chk "doctor: a stray root .harness-$k.txt beside .repo-context/ FAILs, naming it" '[ "$rc" -eq 1 ] && has "FAIL  stray legacy root harness record(s) .harness-$k.txt"'
  before="$(snap "$LG")"; hs_in "$LG" --update; rc=$?
  chk "update refuses both .harness-$k.txt and .repo-context/harness-$k.txt, writing nothing" \
    '[ "$rc" -ne 0 ] && grep -qF "both legacy .harness-$k.txt and .repo-context/harness-$k.txt exist; keep one copy" "$WORK/log" && [ "$(snap "$LG")" = "$before" ]'
  rm -f "$LG/.harness-$k.txt"
done
rm -f "$LG/.repo-context/harness-pending.txt"
ln -s "$LG/.repo-context/harness-manifest.txt" "$LG/.harness-manifest.txt"
hs_in "$LG" --update; rc=$?
chk "update refuses a linked legacy root record" '[ "$rc" -ne 0 ] && grep -qF "legacy .harness-manifest.txt must be a regular file" "$WORK/log"'
rm -f "$LG/.harness-manifest.txt"

hdr "a linked .repo-context is refused by adopt, update, fork, --remove and the doctor"
SL="$WORK/linked-ctx"; mkfix "$SL"; mkdir "$WORK/ctx-elsewhere"; ln -s "$WORK/ctx-elsewhere" "$SL/.repo-context"
adopt "$SL"; rc=$?
chk "adopt refuses a linked .repo-context before any write" '[ "$rc" -ne 0 ] && grep -qF ".repo-context is a link" "$WORK/log" && [ -z "$(ls -A "$WORK/ctx-elsewhere")" ] && [ ! -e "$SL/.agents" ]'
mv "$LG/.repo-context" "$WORK/ctx-moved"; ln -s "$WORK/ctx-moved" "$LG/.repo-context"
cs="$(cd "$WORK/ctx-moved" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum)"
hs_in "$LG" --update; rc=$?
chk "update refuses a linked .repo-context" '[ "$rc" -ne 0 ] && grep -qF ".repo-context is a link" "$WORK/log"'
hs_in "$LG" fork grilling as my-grill; rc=$?
chk "fork refuses a linked .repo-context" '[ "$rc" -ne 0 ] && grep -qF ".repo-context is a link" "$WORK/log" && [ ! -e "$LG/.agents/skills/my-grill" ]'
hs_in "$LG" --remove; rc=$?
chk "--remove refuses a linked .repo-context" '[ "$rc" -ne 0 ] && grep -qF ".repo-context is a link" "$WORK/log" && [ -f "$LG/.agents/skills/grilling/SKILL.md" ]'
doc "$LG"; rc=$?
chk "doctor fails a linked .repo-context, reading no stamp through it" '[ "$rc" -eq 1 ] && has "FAIL  .repo-context/harness-manifest.txt is reached through the link .repo-context" && ! has "stamped file(s) match"'
chk "nothing was written through the link" '[ "$(cd "$WORK/ctx-moved" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum)" = "$cs" ]'
rm "$LG/.repo-context"; mv "$WORK/ctx-moved" "$LG/.repo-context"

hdr "an update interrupted after the move retries cleanly (a 1.1 pending record included)"
LI="$WORK/legacy-interrupted"; mkfix "$LI"; adopt "$LI"; legacify "$LI"
printf '# mvp-plugin pending state (removed once .harness-manifest.txt advances)\n' > "$LI/.harness-pending.txt"
break_stamp "$PC" "$WORK/plugin-sf"
hs_with "$WORK/plugin-sf" "$LI" --update; rc=$?
chk "a failed stamp after the move leaves every record in .repo-context/ and none in the root" \
  '[ "$rc" -ne 0 ] && rootless "$LI" && [ -f "$LI/.repo-context/harness-manifest.txt" ] && [ -f "$LI/.repo-context/harness-wiring.txt" ] && [ -f "$LI/.repo-context/harness-pending.txt" ]'
hs_in "$LI" --update; rc=$?
chk "the retry accepts the 1.1 pending record, stamps and clears it" \
  '[ "$rc" -eq 0 ] && rootless "$LI" && [ -f "$LI/.repo-context/harness-manifest.txt" ] && [ ! -e "$LI/.repo-context/harness-pending.txt" ]'

# N4: partial migration stopping points + populated 1.1 legacy pending record (skill + codex rows)
for stop_at in 1 2 3; do
  PM="$WORK/partial-mig-$stop_at"; mkfix "$PM"; stopt "$PCX1" "$PM"
  printf '# retired\nno-such-unit\n' > "$PM/.repo-context/harness-retired.txt"
  legacify "$PM"
  # Simulate interruption after moving 1 (manifest), 2 (manifest+wiring), or 3 (manifest+wiring+retired)
  mv "$PM/.harness-manifest.txt" "$PM/.repo-context/harness-manifest.txt"
  [ "$stop_at" -ge 2 ] && mv "$PM/.harness-wiring.txt" "$PM/.repo-context/harness-wiring.txt"
  [ "$stop_at" -ge 3 ] && mv "$PM/.harness-retired.txt" "$PM/.repo-context/harness-retired.txt"
  # Populate a 1.1-format legacy pending file with both a skill row and a codex/hooks.json row
  p_sha="$(sha256sum < "$PCX_SK/template/harness-manifest.txt" | cut -d' ' -f1)"
  cx_cur="$(sha256sum < "$PM/.codex/hooks.json" | cut -d' ' -f1)"
  cx_new="$(sha256sum < "$PCX_SK/template/codex/hooks.json" | cut -d' ' -f1)"
  mkdir -p "$PM/.agents/skills/added-probe"
  cp -p "$PCX_SK/template/agents/skills/added-probe/SKILL.md" "$PM/.agents/skills/added-probe/SKILL.md"
  printf '# mvp-plugin pending state (removed once .harness-manifest.txt advances)\ncodex/hooks.json\tskip\t%s\t%s\t%s\nskill\tadded-probe\t%s\n' \
    "$cx_cur" "$cx_new" "$cx_cur" "$p_sha" > "$PM/.harness-pending.txt"
  stopt "$PCX_SK" "$PM" --update; rc=$?
  chk "partial migration (stopped at $stop_at/4) with populated 1.1 legacy pending record completes cleanly" \
    '[ "$rc" -eq 0 ] && rootless "$PM" && [ -f "$PM/.repo-context/harness-manifest.txt" ] && [ -f "$PM/.repo-context/harness-wiring.txt" ] && [ -f "$PM/.repo-context/harness-retired.txt" ] && [ ! -e "$PM/.repo-context/harness-pending.txt" ] && [ -f "$PM/.agents/skills/added-probe/SKILL.md" ] && [ "$(sha256sum < "$PM/.codex/hooks.json" | cut -d" " -f1)" = "$cx_cur" ]'
done

hdr "C1/M1/M2/M3: reserved legacy overlay names, linked pending, no read-before-refusal, protected wiring"
# C1: reserved state basenames in legacy .claude/project/ (regular file + link) refused before any write
C1F="$WORK/c1-proj-reg"; mkfix "$C1F"; mkdir -p "$C1F/.claude/project"
printf 'repo private notes\n' > "$C1F/.claude/project/harness-pending.txt"
adopt "$C1F"; rc=$?
chk "C1: adopt refuses .claude/project/harness-pending.txt (regular file) and preserves it untouched" \
  '[ "$rc" -ne 0 ] && grep -qF "collides with reserved installer record .repo-context/harness-pending.txt" "$WORK/log" && [ "$(cat "$C1F/.claude/project/harness-pending.txt")" = "repo private notes" ] && [ ! -e "$C1F/.repo-context/harness-pending.txt" ] && [ ! -e "$C1F/.agents" ]'
C1L="$WORK/c1-proj-link"; mkfix "$C1L"; mkdir -p "$C1L/.claude/project"
printf 'elsewhere\n' > "$WORK/c1-target.txt"
ln -s "$WORK/c1-target.txt" "$C1L/.claude/project/harness-manifest.txt"
adopt "$C1L"; rc=$?
chk "C1: adopt refuses linked .claude/project/harness-manifest.txt before any write" \
  '[ "$rc" -ne 0 ] && grep -qF "collides with reserved installer record .repo-context/harness-manifest.txt" "$WORK/log" && [ -L "$C1L/.claude/project/harness-manifest.txt" ] && [ ! -e "$C1L/.repo-context/harness-manifest.txt" ]'

# M1: doctor fails on a linked .repo-context/harness-pending.txt without opening it
M1F="$WORK/m1-linked-pending"; mkfix "$M1F"; adopt "$M1F"
printf 'secret\n' > "$WORK/m1-secret.txt"; chmod 000 "$WORK/m1-secret.txt"
ln -s "$WORK/m1-secret.txt" "$M1F/.repo-context/harness-pending.txt"
doc "$M1F"; rc=$?
chk "M1: doctor fails on linked .repo-context/harness-pending.txt without reading it" \
  '[ "$rc" -eq 1 ] && has "FAIL  .repo-context/harness-pending.txt is reached through the link .repo-context/harness-pending.txt"'
rm -f "$M1F/.repo-context/harness-pending.txt" "$WORK/m1-secret.txt"

# M2: installer preflight does not read linked manifest or retired records after rejecting them
M2F="$WORK/m2-no-read-link"; mkfix "$M2F"; adopt "$M2F"
printf 'unreadable\n' > "$WORK/m2-unreadable.txt"; chmod 000 "$WORK/m2-unreadable.txt"
rm -f "$M2F/.repo-context/harness-manifest.txt" "$M2F/.repo-context/harness-retired.txt"
ln -s "$WORK/m2-unreadable.txt" "$M2F/.repo-context/harness-manifest.txt"
ln -s "$WORK/m2-unreadable.txt" "$M2F/.repo-context/harness-retired.txt"
hs_in "$M2F" --update; rc=$?
chk "M2: update refuses linked manifest and retired records without opening them (no Permission denied)" \
  '[ "$rc" -ne 0 ] && grep -qF ".repo-context/harness-manifest.txt is a link" "$WORK/log" && grep -qF ".repo-context/harness-retired.txt is a link" "$WORK/log" && ! grep -qi "permission denied" "$WORK/log"'
chmod 600 "$WORK/m2-unreadable.txt"; rm -f "$WORK/m2-unreadable.txt"

# M3: --remove refuses a created wiring row targeting a protected .repo-context/ file
M3F="$WORK/m3-protected-wiring"; mkfix "$M3F"; adopt "$M3F"
shash="$(sha256sum < "$M3F/.repo-context/harness-settings.txt" | cut -d' ' -f1)"
printf 'created\t.repo-context/harness-settings.txt\t%s\n' "$shash" >> "$M3F/.repo-context/harness-wiring.txt"
hs_in "$M3F" --remove; rc=$?
chk "M3: --remove refuses created wiring row targeting .repo-context/harness-settings.txt and keeps it" \
  '[ "$rc" -ne 0 ] && grep -qF "targets protected repo-owned path" "$WORK/log" && [ -f "$M3F/.repo-context/harness-settings.txt" ]'

hdr "fork and --remove use the .repo-context/ records"
hs_in "$LG" fork grilling as my-grill; rc=$?
chk "fork tombstones into .repo-context/harness-retired.txt" '[ "$rc" -eq 0 ] && grep -qx grilling "$LG/.repo-context/harness-retired.txt" && rootless "$LG"'
hs_in "$LG" --remove; rc=$?
chk "--remove deletes the stamp and wiring record, keeps harness-retired.txt and harness-settings.txt" \
  '[ "$rc" -eq 0 ] && [ ! -e "$LG/.repo-context/harness-manifest.txt" ] && [ ! -e "$LG/.repo-context/harness-wiring.txt" ] && grep -qx grilling "$LG/.repo-context/harness-retired.txt" && [ -f "$LG/.repo-context/harness-settings.txt" ] && rootless "$LG"'

printf '\n==== installer-b: %s passed, %s failed ====\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
