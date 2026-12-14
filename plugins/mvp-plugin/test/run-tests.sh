#!/usr/bin/env bash
# Tier-1 suite for the harness plugin. Drives the plugin directly (no Claude Code
# account needed): adopt into a fresh repo, verify everything landed and wired,
# check idempotency, and verify the non-destructive update; then runs the
# update-merge and installer-b suites. Exit non-zero on any fail. Logs go to a
# mktemp directory, kept and named on failure.
#
# Host:      PLUGIN_DIR=plugins/mvp-plugin bash plugins/mvp-plugin/test/run-tests.sh
# Container: default ENTRYPOINT (PLUGIN_DIR=/opt/mvp-plugin).
set -u
PLUGIN="${PLUGIN_DIR:-/opt/mvp-plugin}"
FIX="${FIXTURE_DIR:-/tmp/harness-fixture}"
TPL="$PLUGIN/template"
LOGS="$(mktemp -d)"
pass=0; fail=0
ok(){ printf '  PASS  %s\n' "$1"; pass=$((pass+1)); }
no(){ printf '  FAIL  %s\n' "$1"; fail=$((fail+1)); }
chk(){ if eval "$2"; then ok "$1"; else no "$1"; fi; }
hdr(){ printf '\n== %s ==\n' "$1"; }

[ -d "$TPL/agents/skills" ] || { echo "FATAL: template payload missing at $TPL"; exit 2; }

hdr "fresh target repo"
rm -rf "$FIX"; mkdir -p "$FIX"
git -C "$FIX" init -q
git -C "$FIX" remote add origin https://github.com/example/harness-demo.git
printf '# Harness Demo\n' > "$FIX/README.md"
git -C "$FIX" add README.md && git -C "$FIX" -c user.email=t@t -c user.name=t commit -q -m init
ok "fixture repo created"

hdr "adopt (deterministic installer)"
CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX" bash "$PLUGIN/scripts/install-harness.sh" >$LOGS/install.log 2>&1; rc_install=$?
chk "install-harness.sh exit 0" '[ "$rc_install" -eq 0 ]'

hdr "payload landed"
chk ".claude residue" '[ -d "$FIX/.claude/hooks" ] && [ -f "$FIX/.claude/settings.json" ]'
chk "skills in .agents/skills, read by Claude Code through .claude/skills" '[ -f "$FIX/.agents/skills/mvp-mode/SKILL.md" ] && [ -f "$FIX/.claude/skills/mvp-mode/SKILL.md" ]'
chk "no agent folders or commands laid" '[ ! -e "$FIX/.claude/agents" ] && [ ! -e "$FIX/.codex/agents" ] && [ ! -e "$FIX/.claude/commands" ]'
chk ".codex residue" '[ -f "$FIX/.codex/config.toml" ] && [ -f "$FIX/.codex/hooks.json" ] && [ -f "$FIX/.codex/rules/default.rules" ] && [ -d "$FIX/.codex/hooks" ]'
chk "no .codex/project or .codex/rules links" '[ ! -e "$FIX/.codex/project" ] && [ ! -L "$FIX/.codex/project" ] && [ ! -L "$FIX/.codex/rules/core" ] && [ ! -L "$FIX/.codex/rules/python" ]'
chk "plugin status lines reported" 'grep -q "Claude Code: " $LOGS/install.log && grep -q "Codex: " $LOGS/install.log'
chk "CLAUDE.md + AGENTS.md" '[ -f "$FIX/CLAUDE.md" ] && [ -f "$FIX/AGENTS.md" ]'
chk "AGENTS.md == template (bd did not pollute it)" 'cmp -s "$FIX/AGENTS.md" "$TPL/AGENTS.md"'
chk "CLAUDE.md == template"                         'cmp -s "$FIX/CLAUDE.md" "$TPL/CLAUDE.md"'

hdr "hooks wired + executable"
chk "settings.json wires hooks" 'grep -q hooks "$FIX/.claude/settings.json"'
chk "hooks executable" '[ -x "$FIX/.claude/hooks/bd-prime.sh" ] && [ -x "$FIX/.claude/hooks/block-dangerous-commands.sh" ]'
chk "no machine-local path in settings.json" '! grep -qE "/home/|/Users/|/data/codes" "$FIX/.claude/settings.json"'
# Antigravity hooks ship from the first publish that carries them. A template
# without them is tested through a plugin copy that carries the workshop's
# tracked copies, or else a self-contained inline fixture, so this runs in a
# clean room too.
hdr "Antigravity hooks"
AGP="$PLUGIN"
if [ ! -f "$TPL/agents/hooks.json" ]; then
  AGP="$LOGS/plugin-ag"; cp -r "$PLUGIN" "$AGP"; mkdir -p "$AGP/template/agents/hooks"
  WSR="$(git -C "$PLUGIN" rev-parse --show-superproject-working-tree 2>/dev/null)"
  if [ -n "$WSR" ] && [ -f "$WSR/.agents/hooks.json" ] && [ -f "$WSR/.agents/hooks/ag-hook.py" ]; then
    cp "$WSR/.agents/hooks.json" "$AGP/template/agents/hooks.json"
    cp -p "$WSR/.agents/hooks/ag-hook.py" "$AGP/template/agents/hooks/ag-hook.py"
  else
    cat > "$AGP/template/agents/hooks.json" <<'JSON'
{
  "mvp-harness": {
    "SessionStart": [
      {"type": "command", "command": "python3 ./hooks/ag-hook.py bd-prime", "timeout": 10}
    ],
    "PreToolUse": [
      {"matcher": "run_command", "hooks": [
        {"type": "command", "command": "python3 ./hooks/ag-hook.py block-dangerous-commands", "timeout": 10}
      ]}
    ]
  }
}
JSON
    printf '#!/usr/bin/env python3\n"""Inline test stand-in for the Antigravity adapter."""\nprint("{}")\n' \
      > "$AGP/template/agents/hooks/ag-hook.py"
    chmod +x "$AGP/template/agents/hooks/ag-hook.py"
  fi
  for f in agents/hooks.json agents/hooks/ag-hook.py; do
    printf '%s\t%s\n' "$f" "$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$AGP/template/$f")" \
      >> "$AGP/template/harness-manifest.txt"
  done
fi
FIXAG="$LOGS/ag-fixture"; mkdir -p "$FIXAG"
git -C "$FIXAG" init -q
printf '# AG Demo\n' > "$FIXAG/README.md"
git -C "$FIXAG" add README.md && git -C "$FIXAG" -c user.email=t@t -c user.name=t commit -q -m init
CLAUDE_PLUGIN_ROOT="$AGP" CLAUDE_PROJECT_DIR="$FIXAG" bash "$AGP/scripts/install-harness.sh" >$LOGS/install-ag.log 2>&1; rc_ag=$?
chk "Antigravity hooks laid: exit 0, .agents/hooks.json + executable .agents/hooks/ag-hook.py, portable" \
  '[ "$rc_ag" -eq 0 ] && [ -f "$FIXAG/.agents/hooks.json" ] && [ -x "$FIXAG/.agents/hooks/ag-hook.py" ] && ! grep -qE "/home/|/Users/|/data/codes" "$FIXAG/.agents/hooks.json"'
chk "the merged .agents/hooks.json is recorded entry by entry in .repo-context/harness-wiring.txt" \
  'grep -q "^settings-hook	\.agents/hooks\.json mvp-harness\.SessionStart " "$FIXAG/.repo-context/harness-wiring.txt"'
DHOME_AG="$LOGS/doctor-home-ag"; mkdir -p "$DHOME_AG"   # no ~/.claude of this machine
HOME="$DHOME_AG" CLAUDE_PLUGIN_ROOT="$AGP" CLAUDE_PROJECT_DIR="$FIXAG" bash "$AGP/scripts/doctor.sh" >$LOGS/doctor-ag.log 2>&1; rc_dag=$?
chk "doctor on the Antigravity fixture: exit 0, .agents/hooks.json PASS and the wiring PASS" \
  '[ "$rc_dag" -eq 0 ] && ! grep -q "  FAIL  " $LOGS/doctor-ag.log && grep -q "PASS  .agents/hooks.json hook commands are portable" $LOGS/doctor-ag.log && grep -q "PASS  wiring record: " $LOGS/doctor-ag.log'

hdr "beads"
chk "bd on PATH" 'command -v bd >/dev/null 2>&1'
chk "beads initialised" '[ -f "$FIX/.beads/metadata.json" ]'
chk "sync.remote points at origin" 'grep -q "git+https://github.com/example/harness-demo.git" "$FIX/.beads/config.yaml"'
chk "repo-discoverable Codex marketplace" '[ -f "$FIX/.agents/plugins/marketplace.json" ] && grep -q mvp-plugin "$FIX/.agents/plugins/marketplace.json"'
chk "settings.json recommends marketplace" 'grep -q extraKnownMarketplaces "$FIX/.claude/settings.json"'

hdr "overlay skeletons + gitignore"
chk "overlay skeletons present in .repo-context" '[ -f "$FIX/.repo-context/brief.md" ] && [ -f "$FIX/.repo-context/GLOSSARY.md" ] && [ ! -e "$FIX/.claude/project" ]'
chk ".gitignore harness block" 'grep -q "mvp-plugin (added by /mvp-plugin:adopt)" "$FIX/.gitignore"'

hdr "payload is generic (no project/machine strings)"
chk "no Bodha/gascity/gastown/coding-ritual in adopted residue" '! grep -rIqE "Bodha|gascity|gastown|coding-ritual" "$FIX/.claude" "$FIX/.agents/skills" "$FIX/.codex/hooks" "$FIX/.codex/config.toml" "$FIX/.codex/hooks.json"'
chk "no /home/pavanmv or /data/codes in payload" '! grep -rIqE "/home/pavanmv|/data/codes" "$FIX/.claude" "$FIX/.codex" "$FIX/CLAUDE.md" "$FIX/AGENTS.md"'

hdr "non-destructive update (three-way merge)"
chk "payload manifest stamped in repo" '[ -f "$FIX/.repo-context/harness-manifest.txt" ]'
UPDCORE="$FIX/.agents/skills/grilling/SKILL.md"
echo "LOCAL-EDIT-KEPT" >> "$UPDCORE"
CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX" bash "$PLUGIN/scripts/install-harness.sh" --update >$LOGS/update.log 2>&1
chk "local edit to a core file survives re-adopt (update)" 'grep -q "LOCAL-EDIT-KEPT" "$UPDCORE"'
chk "update kept the local edit (0 core updated)" 'grep -q "0 core updated" $LOGS/update.log'

hdr "doctor"
DHOME="$(mktemp -d)"   # HOME for the doctor: no ~/.claude of this machine
HOME="$DHOME" CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX" bash "$PLUGIN/scripts/doctor.sh" >$LOGS/doctor.log 2>&1; rc_doctor=$?
chk "doctor on the adopted repo: exit 0, no FAIL" '[ "$rc_doctor" -eq 0 ] && ! grep -q "  FAIL  " $LOGS/doctor.log'
chk "doctor lists the locally edited shipped file" 'grep -q "WARN  edited: .agents/skills/grilling/SKILL.md" $LOGS/doctor.log'

hdr "idempotency (re-adopt)"
CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX" bash "$PLUGIN/scripts/install-harness.sh" >$LOGS/install2.log 2>&1
chk "second run copies 0 new, 0 updated" 'grep -q "0 new, 0 core updated" $LOGS/install2.log'

hdr "settings.json pre-created by 'claude plugin install --scope project' (hooks must still get wired)"
FIX2="$(mktemp -d)"; git -C "$FIX2" init -q; git -C "$FIX2" config user.email t@example.com; git -C "$FIX2" config user.name t
git -C "$FIX2" commit --allow-empty -qm init; rc_fix2=$?
chk "pre-existing settings fixture: its setup commit succeeded" '[ "$rc_fix2" -eq 0 ] && git -C "$FIX2" rev-parse -q --verify HEAD >/dev/null'
mkdir -p "$FIX2/.claude"; printf '{\n  "enabledPlugins": {\n    "mvp-plugin@mvp-harness": true\n  }\n}\n' > "$FIX2/.claude/settings.json"
CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX2" bash "$PLUGIN/scripts/install-harness.sh" >$LOGS/install3.log 2>&1
chk "hooks merged into pre-existing settings.json" 'grep -q "\"hooks\"" "$FIX2/.claude/settings.json" && grep -q bd-prime "$FIX2/.claude/settings.json"'
chk "enabledPlugins preserved" 'grep -q enabledPlugins "$FIX2/.claude/settings.json"'
chk "marketplace recommendation merged" 'grep -q extraKnownMarketplaces "$FIX2/.claude/settings.json"'
chk "no settings.json.template-new conflict" '[ ! -e "$FIX2/.claude/settings.json.template-new" ]'
chk "settings.json still valid JSON" 'python3 -c "import json,sys; json.load(open(sys.argv[1]))" "$FIX2/.claude/settings.json"'
printf '{\n  "hooks": {"PreToolUse": []}\n}\n' > "$FIX2/.claude/settings.json"
# A repo whose hooks block predates the record: recorded-and-absent entries stay removed.
grep -v '^settings-' "$FIX2/.repo-context/harness-wiring.txt" > "$FIX2/w.tmp"; mv "$FIX2/w.tmp" "$FIX2/.repo-context/harness-wiring.txt"
CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX2" bash "$PLUGIN/scripts/install-harness.sh" >$LOGS/install4.log 2>&1
chk "a repo's own hooks block is kept and the harness hooks are added to it" 'grep -q bd-prime "$FIX2/.claude/settings.json" && grep -q "added .* harness entr" $LOGS/install4.log && python3 -c "import json,sys; json.load(open(sys.argv[1]))" "$FIX2/.claude/settings.json"'
rm -rf "$FIX2"

hdr "bd init commit stays contained (adopt leaves the residue for the adopter to commit)"
if command -v bd >/dev/null 2>&1; then
  FIX3="$(mktemp -d)"; git -C "$FIX3" init -q; git -C "$FIX3" config user.email t@example.com; git -C "$FIX3" config user.name t; git -C "$FIX3" remote add origin https://github.com/example/fix3.git; git -C "$FIX3" commit --allow-empty -qm init
  CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX3" bash "$PLUGIN/scripts/install-harness.sh" >$LOGS/install5.log 2>&1
  chk "bd init made exactly one commit" '[ "$(git -C "$FIX3" rev-list --count HEAD)" -eq 2 ]'
  chk "that commit contains only .beads/ and .gitignore" '! git -C "$FIX3" show --name-only --format= HEAD | grep -vE "^\.beads/|^\.gitignore$" | grep -q .'
  chk "CLAUDE.md / AGENTS.md / .codex / settings.json left uncommitted for review" 'git -C "$FIX3" status --short | grep -qE "CLAUDE.md" && git -C "$FIX3" status --short | grep -qE "\.codex/" && git -C "$FIX3" status --short | grep -qE "\.claude/"'
  chk "CLAUDE.md untouched by bd (no BEADS INTEGRATION block)" '! grep -q "BEGIN BEADS INTEGRATION" "$FIX3/CLAUDE.md" && ! grep -q "BEGIN BEADS INTEGRATION" "$FIX3/AGENTS.md"'
  chk "bd created no skill of its own (the beads skill is the payload copy)" 'cmp -s "$FIX3/.agents/skills/beads/SKILL.md" "$TPL/agents/skills/beads/SKILL.md"'
  rm -rf "$FIX3"
  # sol-U11-2: update on a repo without beads, then adopt at once: bd init must
  # not commit the uncommitted harness.
  FIX4="$(mktemp -d)"; git -C "$FIX4" init -q; git -C "$FIX4" config user.email t@example.com; git -C "$FIX4" config user.name t; git -C "$FIX4" commit --allow-empty -qm init
  CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX4" bash "$PLUGIN/scripts/install-harness.sh" --update >$LOGS/install6.log 2>&1
  CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX4" bash "$PLUGIN/scripts/install-harness.sh" >$LOGS/install7.log 2>&1
  chk "adopt after an uncommitted update makes no commit" '[ "$(git -C "$FIX4" rev-list --count HEAD)" -eq 1 ] && [ -z "$(git -C "$FIX4" diff --cached --name-only)" ]'
  chk "it says to commit first and re-run adopt" 'grep -q "uncommitted changes it would sweep in" $LOGS/install7.log'
  git -C "$FIX4" add -A >/dev/null 2>&1; git -C "$FIX4" commit -qm harness
  CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX4" bash "$PLUGIN/scripts/install-harness.sh" >$LOGS/install8.log 2>&1
  chk "update's warning says to commit before adopt" 'grep -q "review and commit this update" $LOGS/install6.log'
  chk "after committing, adopt initialises beads in a .beads-only commit" '[ -f "$FIX4/.beads/metadata.json" ] && ! git -C "$FIX4" show --name-only --format= HEAD | grep -vE "^\.beads/|^\.gitignore$" | grep -q .'
  rm -rf "$FIX4"
  # sol-U11-3: a non-Git target is not a clean tree; bd init must not create a repo.
  FIX5="$(mktemp -d)"; printf 'keep\n' > "$FIX5/.gitignore"
  CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX5" bash "$PLUGIN/scripts/install-harness.sh" >$LOGS/install9.log 2>&1
  chk "adopt in a non-Git directory creates no repository and no beads" '[ ! -e "$FIX5/.git" ] && [ ! -e "$FIX5/.beads/metadata.json" ] && grep -q "not a Git work tree" $LOGS/install9.log'
  rm -rf "$FIX5"
  # sol-U11-4: a target inside a parent repository leaves the parent alone.
  FIX6="$(mktemp -d)"; git -C "$FIX6" init -q; git -C "$FIX6" config user.email t@example.com; git -C "$FIX6" config user.name t
  mkdir -p "$FIX6/sub"; printf 'x\n' > "$FIX6/sub/keep.txt"; git -C "$FIX6" add sub/keep.txt; git -C "$FIX6" commit -qm init
  CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX6/sub" bash "$PLUGIN/scripts/install-harness.sh" >$LOGS/install10.log 2>&1
  chk "adopt in a subdirectory leaves the parent's commits and hooks alone" '[ "$(git -C "$FIX6" rev-list --count HEAD)" -eq 1 ] && [ -z "$(git -C "$FIX6" config --get core.hooksPath)" ] && [ ! -e "$FIX6/sub/.beads/metadata.json" ] && grep -q "not its root" $LOGS/install10.log'
  rm -rf "$FIX6"
  # sol-U11-4: a broken index is a Git error, not a missing repository.
  FIX7="$(mktemp -d)"; git -C "$FIX7" init -q; git -C "$FIX7" config user.email t@example.com; git -C "$FIX7" config user.name t; git -C "$FIX7" commit --allow-empty -qm init
  printf 'DIRC' > "$FIX7/.git/index"
  CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX7" bash "$PLUGIN/scripts/install-harness.sh" >$LOGS/install11.log 2>&1
  chk "a failing git status says to resolve the Git error, not git init" 'grep -q "git status fails" $LOGS/install11.log && ! grep -q "run git init" $LOGS/install11.log && [ ! -e "$FIX7/.beads/metadata.json" ]'
  rm -rf "$FIX7"
  # sol-U11-5: a linked worktree shares the main checkout's hooks and beads config.
  # (a) Clean main without beads, its own hooksPath: adopt in the linked checkout
  # leaves the main checkout's hooks and tree alone.
  FIX8="$(mktemp -d)"; M8="$FIX8/main"; git init -q "$M8"; git -C "$M8" config user.email t@example.com; git -C "$M8" config user.name t
  git -C "$M8" config core.hooksPath custom-hooks; git -C "$M8" commit --allow-empty -qm init
  git -C "$M8" worktree add -q "$FIX8/wt" >/dev/null 2>&1
  CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX8/wt" bash "$PLUGIN/scripts/install-harness.sh" >$LOGS/install12.log 2>&1
  chk "adopt in a clean linked worktree leaves the main checkout's hooks and tree alone" '[ "$(git -C "$M8" config --get core.hooksPath)" = custom-hooks ] && [ ! -e "$M8/.beads" ] && [ -z "$(git -C "$M8" status --porcelain)" ] && grep -q "linked worktree" $LOGS/install12.log'
  # (b) Main with an initialised store, export.auto false committed: adopt and
  # update in the linked checkout leave the main store's config alone.
  FIX9="$(mktemp -d)"; M9="$FIX9/main"; git init -q "$M9"; git -C "$M9" config user.email t@example.com; git -C "$M9" config user.name t; git -C "$M9" commit --allow-empty -qm init
  ( cd "$M9" && BD_NON_INTERACTIVE=1 bd init --non-interactive --skip-agents >/dev/null 2>&1 && bd config set export.auto false >/dev/null 2>&1 )
  git -C "$M9" add -A >/dev/null 2>&1; git -C "$M9" commit -qm beads >/dev/null 2>&1
  git -C "$M9" worktree add -q "$FIX9/wt" >/dev/null 2>&1
  before9="$(cat "$M9/.beads/config.yaml" 2>/dev/null | sha256sum)"
  CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX9/wt" bash "$PLUGIN/scripts/install-harness.sh" >$LOGS/install13.log 2>&1
  CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX9/wt" bash "$PLUGIN/scripts/install-harness.sh" --update >$LOGS/install14.log 2>&1
  chk "adopt and update in a linked worktree leave the main store's config alone" '[ -f "$M9/.beads/config.yaml" ] && [ "$(cat "$M9/.beads/config.yaml" | sha256sum)" = "$before9" ]'
  # (c) sol-U11-5 note: an initialised parent store, adopt in a subdirectory.
  P10="$FIX9/main"; mkdir -p "$P10/sub"; printf 'x\n' > "$P10/sub/keep.txt"; git -C "$P10" add sub/keep.txt; git -C "$P10" commit -qm sub
  ( cd "$P10" && bd config set export.auto false >/dev/null 2>&1 )   # independent of case (b)
  before10="$(cat "$P10/.beads/config.yaml" | sha256sum)"
  CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$P10/sub" bash "$PLUGIN/scripts/install-harness.sh" >$LOGS/install15.log 2>&1
  chk "adopt in a subdirectory leaves an initialised parent store's config alone" '[ "$(cat "$P10/.beads/config.yaml" | sha256sum)" = "$before10" ]'
  rm -rf "$FIX8" "$FIX9"
else
  printf '  SKIP  bd not present\n'
fi

hdr "doctor honesty: dangling view link, absent overlay, beads wording"
FIX4="$(mktemp -d)"; git -C "$FIX4" init -q; git -C "$FIX4" config user.email t@example.com; git -C "$FIX4" config user.name t; git -C "$FIX4" remote add origin https://github.com/example/fix4.git; git -C "$FIX4" commit --allow-empty -qm init
LAYOUT="$(grep -v '^[[:space:]]*\(#\|$\)' "$PLUGIN/scripts/skill-layout.txt" | head -n1 | tr -d '[:space:]')"
if [ "$LAYOUT" = per-skill ]; then
  mkdir -p "$FIX4/.claude/skills" "$FIX4/.agents/skills"; ln -s ../../.agents/skills/gone "$FIX4/.claude/skills/gone"; dangling=".claude/skills/gone"
else
  mkdir -p "$FIX4/.claude"; ln -s ../.agents/skills "$FIX4/.claude/skills"; dangling=".claude/skills"
fi
HOME="$DHOME" CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX4" bash "$PLUGIN/scripts/doctor.sh" >$LOGS/doctor4.log 2>&1; rc4=$?
chk "a dangling view link is a FAIL, not a PASS" '[ "$rc4" -ne 0 ] && grep -q "FAIL  dangling link: $dangling" $LOGS/doctor4.log && ! grep -q "PASS  Claude view" $LOGS/doctor4.log'
chk "absent overlay is not reported as filled" '! grep -q "project overlay filled" $LOGS/doctor4.log && grep -q "project overlay absent" $LOGS/doctor4.log'
chk "uninitialised beads does not blame a missing origin" '! grep -q "no git origin" $LOGS/doctor4.log'
rm -rf "$FIX4" "$DHOME"

hdr "template settings.json is stable under claude plugin install (no hook descriptions)"
chk "no description keys in template hooks" '! grep -q "\"description\"" "$PLUGIN/template/claude/settings.json"'

hdr "claude plugin validate (best-effort)"
if command -v claude >/dev/null 2>&1; then
  if claude plugin validate "$PLUGIN" >$LOGS/validate.log 2>&1; then ok "plugin validate"; else no "plugin validate (see $LOGS/validate.log)"; fi
else
  printf '  SKIP  claude CLI not present\n'
fi

hdr "update-merge suite (three-way / orphan / conflict / core-file update)"
if PLUGIN_DIR="$PLUGIN" bash "$PLUGIN/test/update-merge-test.sh" >$LOGS/update-merge.log 2>&1; then
  ok "update-merge suite"
else
  no "update-merge suite FAILED (see $LOGS/update-merge.log)"; tail -5 $LOGS/update-merge.log
fi

hdr "installer-b suite (model-B adopt: layout, stubs, wiring, legacy moves, refusals)"
if PLUGIN_DIR="$PLUGIN" bash "$PLUGIN/test/installer-b-test.sh" >$LOGS/installer-b.log 2>&1; then
  ok "installer-b suite"
else
  no "installer-b suite FAILED (see $LOGS/installer-b.log)"; tail -5 $LOGS/installer-b.log
fi

printf '\n==== RESULT: %s passed, %s failed ====\n' "$pass" "$fail"
if [ "$fail" -eq 0 ]; then rm -r -- "$LOGS"; else printf 'logs kept in %s\n' "$LOGS"; fi
[ "$fail" -eq 0 ]
