#!/usr/bin/env bash
# doctor — verify a repo's harness is correctly installed and wired.
# PASS/WARN/FAIL per check. Exit non-zero only on a hard FAIL (missing residue);
# missing optional tools (bd, codex) and plugin-not-installed are WARNs with the fix.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"

TARGET="$(hp_target)"
pass=0; warn=0; fail=0
P(){ printf '  PASS  %s\n' "$1"; pass=$((pass+1)); }
W(){ printf '  WARN  %s\n' "$1"; warn=$((warn+1)); }
F(){ printf '  FAIL  %s\n' "$1"; fail=$((fail+1)); }

printf '#### mvp-plugin doctor — %s\n' "$TARGET"

# 1. Skills: the plugin must be enabled on each tool in use; forked copies must not coexist with it.
CLAUDE_ST="$(hp_claude_plugin_status)"; CODEX_ST="$(hp_codex_plugin_status)"
case "$CLAUDE_ST" in
  user:*|project:*|local:*) P "$(hp_status_line 'Claude Code' "$CLAUDE_ST" "$CLAUDE_INSTALL_HINT")" ;;
  no-cli) W "$(hp_status_line 'Claude Code' "$CLAUDE_ST" "$CLAUDE_INSTALL_HINT")" ;;
  *)      W "$(hp_status_line 'Claude Code' "$CLAUDE_ST" "$CLAUDE_INSTALL_HINT")" ;;
esac
case "$CODEX_ST" in
  user:*) P "$(hp_status_line 'Codex' "$CODEX_ST" "$CODEX_INSTALL_HINT")" ;;
  no-cli) W "$(hp_status_line 'Codex' "$CODEX_ST" "$CODEX_INSTALL_HINT")" ;;
  *)      W "$(hp_status_line 'Codex' "$CODEX_ST" "$CODEX_INSTALL_HINT")" ;;
esac
forked_claude="$(ls -d "$TARGET"/.claude/skills/*/ 2>/dev/null | wc -l | tr -d ' ')"
forked_codex="$(ls -d "$TARGET"/.agents/skills/*/ 2>/dev/null | wc -l | tr -d ' ')"
case "$CLAUDE_ST" in user:*|project:*|local:*)
  [ "$forked_claude" -gt 0 ] && W "DUPLICATE: plugin enabled in Claude Code AND $forked_claude forked skill(s) in .claude/skills/ — every shared skill loads twice; remove the copies or disable the plugin" ;;
esac
case "$CODEX_ST" in user:*)
  [ "$forked_codex" -gt 0 ] && W "DUPLICATE: plugin enabled in Codex AND $forked_codex forked skill(s) in .agents/skills/ — remove the copies or disable the plugin" ;;
esac
case "$CLAUDE_ST$CODEX_ST" in *user:*|*project:*|*local:*|*cache:*) : ;; *)
  [ "$forked_claude" -gt 0 ] || [ "$forked_codex" -gt 0 ] || W "no skills reachable on either tool — install the plugin (above), or adopt --fork-skills" ;;
esac

# 2. Residue present.
for d in .claude/rules .claude/hooks .claude/project .codex/agents .codex/hooks; do
  [ -d "$TARGET/$d" ] && P "present: $d" || F "missing: $d (run adopt)"
done
for f in CLAUDE.md AGENTS.md .codex/config.toml .codex/hooks.json .codex/rules/default.rules; do
  [ -f "$TARGET/$f" ] && P "present: $f" || F "missing: $f (run adopt)"
done
for l in .codex/project .codex/rules/core .codex/rules/python; do
  if [ -L "$TARGET/$l" ] && [ -e "$TARGET/$l" ]; then P "symlink: $l -> $(readlink "$TARGET/$l")"
  elif [ -L "$TARGET/$l" ]; then F "dangling symlink: $l -> $(readlink "$TARGET/$l") (target missing — run adopt, or commit the .claude/ side)"
  elif [ -e "$TARGET/$l" ]; then W "$l is a real path, not a symlink into .claude/ — two copies can drift (adopt leaves it alone; replace it by hand if you want one source)"
  else F "missing: $l (run adopt)"; fi
done

# 3. Hooks wired + executable (Claude), trusted (Codex).
if [ -f "$TARGET/.claude/settings.json" ]; then
  grep -q 'hooks' "$TARGET/.claude/settings.json" && P "settings.json wires hooks" || W "settings.json has no hooks block"
  grep -q 'extraKnownMarketplaces' "$TARGET/.claude/settings.json" && P "settings.json recommends the mvp-harness marketplace to teammates" || W "settings.json lacks extraKnownMarketplaces.mvp-harness (re-run adopt)"
else
  W ".claude/settings.json absent — hooks not wired (a pre-existing settings.json is preserved; merge the harness hooks in)"
fi
for h in "$TARGET/.claude/hooks"/*.sh "$TARGET/.codex/hooks"/*.sh "$TARGET/.codex/hooks"/*.py; do
  [ -e "$h" ] || continue
  [ -x "$h" ] && P "executable: ${h#"$TARGET"/}" || F "not executable: ${h#"$TARGET"/} (chmod +x)"
done
if [ -f "$TARGET/.codex/hooks.json" ] && command -v codex >/dev/null 2>&1; then
  # Codex runs repo hooks only once the user has reviewed and trusted them; the
  # trust record lives in the user's codex config. Best-effort detection.
  trust="$(python3 - "$TARGET" "${CODEX_HOME:-$HOME/.codex}/config.toml" <<'PY' 2>/dev/null || echo unknown
import sys, tomllib, pathlib
target, cfg = sys.argv[1], pathlib.Path(sys.argv[2])
try:
    data = tomllib.loads(cfg.read_text())
except Exception:
    print("unknown"); sys.exit()
entry = data.get("projects", {}).get(target) or data.get("projects", {}).get(str(pathlib.Path(target).resolve())) or {}
# Codex approves repo hooks one by one (interactive prompt) and records each as
# hooks.state."<repo>/.codex/hooks.json:<event>:i:j".trusted_hash — that, not
# trust_level, is what actually lets a hook run.
prefixes = (target + "/.codex/hooks.json:", str(pathlib.Path(target).resolve()) + "/.codex/hooks.json:")
approved = sum(1 for k in data.get("hooks", {}).get("state", {}) if k.startswith(prefixes))
print(entry.get("trust_level", "unset"), approved)
PY
)"
  trust_level="${trust%% *}"; trust_hooks="${trust#* }"; [ "$trust_hooks" = "$trust" ] && trust_hooks=0
  n_hooks="$(python3 -c 'import json,sys; h=json.load(open(sys.argv[1]))["hooks"]; print(sum(len(g["hooks"]) for ev in h.values() for g in ev))' "$TARGET/.codex/hooks.json" 2>/dev/null || echo '?')"
  case "$trust_level" in
    trusted) P "codex: project trust_level=trusted" ;;
    unset)   W "codex: this project has no trust_level in codex config — open the repo in codex and accept the trust prompt" ;;
    unknown) W "codex: could not read codex config to confirm trust — hooks.json may be inert until the repo is trusted" ;;
    *)       W "codex: project trust_level=$trust_level — hooks will not run until the repo is trusted" ;;
  esac
  if [ "$trust_level" != unknown ]; then
    if [ "$trust_hooks" -ge "${n_hooks:-1}" ] 2>/dev/null; then P "codex: $trust_hooks/$n_hooks repo hooks approved (hooks.state) — hooks.json is live"
    else W "codex: $trust_hooks/$n_hooks repo hooks approved — open the repo interactively in codex once and accept the hooks prompt (hooks.json is inert until then; exec/non-interactive runs never prompt)"; fi
  fi
fi
[ -f "$TARGET/.agents/plugins/marketplace.json" ] && P "repo-discoverable Codex marketplace (.agents/plugins/marketplace.json)" || W "no .agents/plugins/marketplace.json — teammates cannot discover the plugin from the repo (re-run adopt)"

# 4. Portability of wiring.
if [ -f "$TARGET/.claude/settings.json" ]; then
  if grep -qE '/home/|/Users/|/data/codes' "$TARGET/.claude/settings.json"; then
    F "settings.json contains a machine-local absolute path"
  else
    P "settings.json paths are portable (\$CLAUDE_PROJECT_DIR / relative)"
  fi
fi

# 5. Beads.
if command -v bd >/dev/null 2>&1; then
  bdv="$(bd version 2>/dev/null | head -1)"; P "bd on PATH ($bdv)"
  bdnum="$(printf '%s' "$bdv" | grep -oE '[0-9]+\.[0-9]+' | head -1)"
  if [ -n "$bdnum" ] && [ "$(printf '%s\n1.1\n' "$bdnum" | sort -V | head -1)" != "1.1" ]; then
    W "bd $bdnum is older than 1.1 — 'bd prime --hook-json' is missing, so the SessionStart hook silently injects nothing; upgrade: npm i -g @beads/bd"
  fi
  if [ -f "$TARGET/.beads/metadata.json" ]; then
    P "beads initialised (.beads/metadata.json)"
    if grep -q '^sync.remote:' "$TARGET/.beads/config.yaml" 2>/dev/null; then P "beads sync.remote set"
    elif git -C "$TARGET" remote get-url origin >/dev/null 2>&1; then W "beads sync.remote not set although the repo has an origin — re-run adopt"
    else W "beads sync.remote not set (repo has no git origin yet; adopt sets it once one exists)"; fi
  else
    W "beads not initialised — run adopt or 'bd init'"
  fi
else
  W "bd not found — install: npm i -g @beads/bd (≥ 1.1 — the SessionStart hook needs bd prime --hook-json)"
fi

# 6. Overlay filled (not still skeleton).
if [ -d "$TARGET/.claude/project" ] && ls "$TARGET/.claude/project"/*.md >/dev/null 2>&1; then
  skeletons=0
  for f in "$TARGET/.claude/project"/*.md; do
    grep -q 'TODO: fill from repo reality' "$f" 2>/dev/null && skeletons=$((skeletons+1))
  done
  if [ "$skeletons" -eq 0 ]; then P "project overlay filled (no skeletons left)"; else W "$skeletons overlay file(s) still skeletons — run adopt to fill them (its references/fill-overlay.md)"; fi
else
  W "project overlay absent (.claude/project has no *.md) — run adopt, which fills it"
fi

# 7. Residue version: manifest present (must be committed), staleness, conflicts.
STAMP="$TARGET/.harness-manifest.txt"
if [ -f "$STAMP" ]; then
  P "harness manifest present (commit .harness-manifest.txt — it's the update merge base)"
  NEWM="$HP_PLUGIN_DIR/template/harness-manifest.txt"
  [ -f "$NEWM" ] && ! cmp -s "$STAMP" "$NEWM" && W "residue update available — run update"
else
  W "no .harness-manifest.txt — update can't three-way merge (re-run adopt)"
fi
n_conf=0
while IFS= read -r -d '' c; do
  [ $n_conf -eq 0 ] && W "unresolved update conflicts (*.template-new) — reconcile then delete:"
  printf '        %s\n' "${c#"$TARGET"/}"; n_conf=$((n_conf+1))
done < <(find "$TARGET/.claude" "$TARGET/.codex" -name '*.template-new' -print0 2>/dev/null)
[ -f "$HP_PLUGIN_DIR/publish-info.txt" ] && P "plugin build: $(grep -E '^(plugin-version|source-commit)' "$HP_PLUGIN_DIR/publish-info.txt" | cut -f2 | paste -sd' ' -)"

printf '#### doctor: %s pass, %s warn, %s fail\n' "$pass" "$warn" "$fail"
[ "$fail" -eq 0 ]
