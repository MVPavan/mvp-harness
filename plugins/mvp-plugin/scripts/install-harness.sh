#!/usr/bin/env bash
# Deterministic half of adopt / update: lay the harness RESIDUE into the target
# repo. Skills and agents are NOT copied — they load from the installed plugin
# on each tool; this script reports whether that plugin is enabled. It copies
# what no plugin can carry (rules, hooks + wiring, CLAUDE.md/AGENTS.md,
# .beads/beads.md, the Codex-native residue), preserves anything the repo owner
# customised (three-way merge against .harness-manifest.txt), creates the Codex
# symlink view, drops overlay skeletons, initialises beads, writes the
# repo-discoverable Codex marketplace file, and recommends the marketplace in
# .claude/settings.json.
#
#   install-harness.sh [--fork-skills] [--force-duplicate] | --list-stubs
#   --fork-skills      copy the plugin's skills into the repo (Claude Code:
#                      .claude/skills/; Codex: .agents/skills/) as editable
#                      copies. Refused while the plugin is enabled here (every
#                      skill would load twice) unless --force-duplicate.
#   --list-stubs       print the repo paths of the stubs the installer lays for the
#                      .agents/skills layout (one per line) and exit; writes
#                      nothing. The publisher builds its install inventory from it.
#
# Idempotent and non-destructive: identical files are skipped, user-owned files
# are never clobbered, beads is never re-initialised, nothing is `git add`ed by this
# script (bd init itself commits .beads/ + .gitignore — see section 0).
# The judgement half (filling the overlay) is adopt's references/fill-overlay.md.
set -euo pipefail
FORK=0; FORCE_DUP=0; FORK_REFUSED=0; LIST_STUBS=0
for arg in "$@"; do
  case "$arg" in
    --fork-skills) FORK=1 ;;
    --force-duplicate) FORCE_DUP=1 ;;
    --list-stubs) LIST_STUBS=1 ;;
    *) printf 'install-harness: unknown option %s\n' "$arg" >&2; exit 2 ;;
  esac
done
# Project-overlay files, "<name>|<title>", laid as skeletons when absent.
OVERLAY=(
  "brief.md|Project Brief"
  "repo-map.md|Repository Map"
  "docs-index.md|Docs Index"
  "verification.md|Verification"
  "invariants.md|Invariants"
  "tools.md|Tools & Subagents"
  "tracking.md|Issue Tracking"
  "learnings.md|Learnings"
  "adoption-report.md|Adoption Report"
  "code-intel.md|Code Intelligence (code-intel plugin)"
)
# The stubs of the .agents/skills layout, each laid only when absent: the overlay
# in .repo-context/ with the glossary and coding style, the settings file, the
# router's routes.md and the Codex marketplace file (section 4a). The writer in
# section 2 still lays the legacy .claude/project overlay; the installer for the
# .agents/skills layout moves it onto this list.
if [ "$LIST_STUBS" -eq 1 ]; then
  for entry in "${OVERLAY[@]}" "GLOSSARY.md|" "coding-style.md|" "harness-settings.txt|"; do
    printf '.repo-context/%s\n' "${entry%%|*}"
  done
  printf '.agents/skills/mvp-mode/routes.md\n.agents/plugins/marketplace.json\n'
  exit 0
fi
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"

PLUGIN="$HP_PLUGIN_DIR"
TPL="$PLUGIN/template"
TARGET="$(hp_target)"
STAMP="$TARGET/.harness-manifest.txt"     # this repo's record of the last-installed payload hashes
NEW_MANIFEST="$TPL/harness-manifest.txt"  # the payload we are installing now

[ -d "$TPL/claude" ] || hp_die "template payload missing at $TPL — run scripts/build-template.sh"
[ -d "$TARGET" ]      || hp_die "target repo not found: $TARGET"

printf '#### Adopting harness into %s\n' "$TARGET"
git -C "$TARGET" rev-parse --show-toplevel >/dev/null 2>&1 || \
  hp_warn "target is not a git repo — changes will not be under version control; review carefully"

# --- 0. Skill availability per tool (report only; never installs a plugin). ----
CLAUDE_ST="$(hp_claude_plugin_status)"; CODEX_ST="$(hp_codex_plugin_status)"
hp_info "$(hp_status_line 'Claude Code' "$CLAUDE_ST" "$CLAUDE_INSTALL_HINT")"
hp_info "$(hp_status_line 'Codex' "$CODEX_ST" "$CODEX_INSTALL_HINT")"

copied=0; overwritten=0; preserved=0; conflicts=0; retired=0

# Hash the target's last-installed version of a payload file (from the stamp), or
# empty if we have no record (fresh adopt, or adopted before manifests existed).
hp_base_hash() {
  [ -f "$STAMP" ] || return 0
  awk -F'\t' -v k="$1" '$1==k{print $2; exit}' "$STAMP" 2>/dev/null || true
}

# --- 0b. Beads FIRST: init the store and point sync at this remote. ------------
# `bd init` makes a git commit of its own files (.beads/, .gitignore) AND stages any
# still-untracked file at the paths it knows (CLAUDE.md, AGENTS.md,
# .claude/settings.json, .codex/*). Running it before the residue is laid keeps that
# commit to beads' own files; the residue stays uncommitted for the adopter to review
# and commit. (Verified bd 1.1.0 and 1.2.2; there is no flag to suppress the commit.)
ensure_yaml_key() {
  local file="$1" key="$2" val="$3"
  [ -f "$file" ] || return 0
  # Escape backslash then double-quote so the YAML string stays valid, and pass the
  # value via the environment: awk's -v mangles backslashes and re-interprets @host,
  # ENVIRON does neither.
  local esc="${val//\\/\\\\}"; esc="${esc//\"/\\\"}"
  EYK_VAL="$esc" awk -v k="$key" '
    BEGIN { v = ENVIRON["EYK_VAL"] }
    index($0, k":") == 1 { print k": \"" v "\""; found=1; next }
    { print }
    END { if (!found) print k": \"" v "\"" }
  ' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
}
if command -v bd >/dev/null 2>&1; then
  if [ -f "$TARGET/.beads/metadata.json" ]; then
    hp_skip "beads already initialised (left as-is)"
  elif ( cd "$TARGET" && BD_NON_INTERACTIVE=1 bd init --non-interactive --skip-agents >/dev/null 2>&1 ); then
    hp_ok "bd init (note: bd made one commit of .beads/ + .gitignore — plus any CLAUDE.md/AGENTS.md/.claude/settings.json/.codex files that were already present but untracked; the harness residue laid below is left for you to review and commit)"
  else
    hp_warn "bd init failed — run 'bd init' in the repo manually"
  fi
  ( cd "$TARGET" && bd config set export.auto true >/dev/null 2>&1 ) || true
  url="$(git -C "$TARGET" remote get-url origin 2>/dev/null || true)"
  [ -n "$url" ] && { ensure_yaml_key "$TARGET/.beads/config.yaml" "sync.remote" "git+$url"; hp_ok "beads sync.remote -> git+$url"; }
else
  hp_warn "bd not found — install: npm i -g @beads/bd (≥ 1.1 — the SessionStart hook needs bd prime --hook-json), then re-run /mvp-plugin:adopt"
fi

# --- 1. Copy the payload (both harness trees + root instruction files). --------
# Three-way merge on re-run (/mvp-plugin:update) so a repo's local edits to core
# files are never silently overwritten: base = last-installed (stamp), local =
# what's in the repo now, new = the current template.
copy_one() {
  local rel="$1"                              # dot-less path within template/ (claude/…, codex/…)
  local src="$TPL/$rel"
  local drel; drel="$(hp_to_dotted "$rel")"   # dotted path the adopted repo needs (.claude/…)
  local dst="$TARGET/$drel"
  mkdir -p "$(dirname "$dst")"
  if [ ! -e "$dst" ]; then
    cp -p "$src" "$dst"; copied=$((copied+1)); return
  fi
  if hp_is_user_owned "$drel"; then hp_skip "$drel (exists, preserved)"; preserved=$((preserved+1)); return; fi
  local new_hash local_hash base_hash
  new_hash="$(hp_hash "$src")"
  local_hash="$(hp_hash "$dst")"
  if [ "$local_hash" = "$new_hash" ]; then return; fi                 # already up to date
  base_hash="$(hp_base_hash "$rel")"
  if [ -n "$base_hash" ] && [ "$local_hash" = "$base_hash" ]; then
    cp -p "$src" "$dst"; overwritten=$((overwritten+1)); return       # untouched locally -> update
  fi
  if [ -n "$base_hash" ] && [ "$new_hash" = "$base_hash" ]; then
    hp_skip "$drel (kept local edit; core unchanged)"; preserved=$((preserved+1)); return
  fi
  cp -p "$src" "$dst.template-new"                                     # local + core both changed
  hp_warn "$drel (local edit kept; new version at ${drel}.template-new)"
  conflicts=$((conflicts+1))
}
while IFS= read -r -d '' src; do
  copy_one "${src#"$TPL"/}"
done < <(find "$TPL" -type f ! -name harness-manifest.txt ! -path "$TPL/claude/settings.json" -print0)
# .claude/settings.json is merged as JSON (below), not copied: `claude plugin install
# --scope project` creates it with enabledPlugins BEFORE adopt runs, and a
# three-way file merge would treat that as a local edit and leave hooks unwired.

# Hook scripts must stay executable (settings.json invokes them directly).
for d in "$TARGET/.claude/hooks" "$TARGET/.codex/hooks"; do
  [ -d "$d" ] && find "$d" -type f \( -name '*.sh' -o -name '*.py' \) -exec chmod +x {} +
done

# --- 2. Overlay skeletons: structure now, facts filled by the adopt skill. -----
write_stub() {
  local rel="$1"
  local title="$2"
  local dst="$TARGET/$rel"
  [ -e "$dst" ] && { preserved=$((preserved+1)); return; }
  mkdir -p "$(dirname "$dst")"
  {
    printf '# %s\n\n' "$title"
    printf '> Skeleton created by /mvp-plugin:adopt. Replace with facts derived from THIS\n'
    printf '> repo (scan README, manifests, CI, source). Placeholder until then.\n\n'
    printf 'TODO: fill from repo reality.\n'
  } > "$dst"
  copied=$((copied+1))
}
for entry in "${OVERLAY[@]}"; do
  write_stub ".claude/project/${entry%%|*}" "${entry##*|}"
done

# --- 2b. Codex view: symlinks into the canonical .claude tree. ----------------
# One overlay and one rules set, read by both tools. A REAL directory already
# at the link path is a repo decision — left alone with a warning.
link_into_claude() {  # $1 = link path rel to target, $2 = link target (relative)
  local link="$TARGET/$1"
  if [ -L "$link" ]; then
    [ "$(readlink "$link")" = "$2" ] || { rm -f "$link"; ln -s "$2" "$link"; hp_ok "$1 -> $2 (relinked)"; }
  elif [ -e "$link" ]; then
    hp_warn "$1 exists as a real path — left alone (expected a symlink to $2)"
  else
    mkdir -p "$(dirname "$link")"; ln -s "$2" "$link"; hp_ok "$1 -> $2"; copied=$((copied+1))
  fi
}
link_into_claude ".codex/project"      "../.claude/project"
link_into_claude ".codex/rules/core"   "../../.claude/rules/core"
link_into_claude ".codex/rules/python" "../../.claude/rules/python"

# --- 4. Gitignore: keep harness scratch/runtime artifacts out of git. ----------
GI="$TARGET/.gitignore"; MARKER="# --- mvp-plugin (added by /mvp-plugin:adopt) ---"
if grep -qF "$MARKER" "$GI" 2>/dev/null; then
  hp_skip ".gitignore already has harness block"
else
  { printf '\n%s\n' "$MARKER"; printf 'scratchpad/\n**/scratchpad/*\n.serena/\n.codebase-memory/\n'; } >> "$GI"
  hp_ok "appended harness block to .gitignore"
fi

# --- 4a. Repo-discoverable Codex marketplace + Claude marketplace recommendation.
MK="$TARGET/.agents/plugins/marketplace.json"
if [ -f "$MK" ]; then
  hp_skip ".agents/plugins/marketplace.json exists (left as-is)"
else
  mkdir -p "$(dirname "$MK")"
  cat > "$MK" <<'JSON'
{
  "name": "mvp-harness",
  "interface": { "displayName": "mvp-harness" },
  "plugins": [
    {
      "name": "mvp-plugin",
      "description": "Curated agent-coding skills for Claude Code and Codex; run $adopt to lay the harness residue into a repo.",
      "source": { "source": "git", "url": "https://github.com/MVPavan/mvp-harness.git", "subdir": "plugins/mvp-plugin" },
      "policy": { "installation": "AVAILABLE", "authentication": "ON_INSTALL" },
      "category": "Productivity"
    }
  ]
}
JSON
  hp_ok "wrote .agents/plugins/marketplace.json (teammates: codex plugin add mvp-plugin@mvp-harness)"; copied=$((copied+1))
fi
SJ="$TARGET/.claude/settings.json"
if [ ! -f "$SJ" ]; then
  cp -p "$TPL/claude/settings.json" "$SJ"; hp_ok ".claude/settings.json (hooks + marketplace)"; copied=$((copied+1))
else
  # Merge, never overwrite: add the harness hooks only if the repo has no hooks
  # block at all (a repo's own hooks are user-owned); add the marketplace
  # recommendation if missing. Atomic write so a failure never truncates settings.
  sj_res="$(python3 - "$SJ" "$TPL/claude/settings.json" <<'PYMERGE'
import json, os, sys
p, tpl = sys.argv[1], sys.argv[2]
try:
    d = json.load(open(p)); t = json.load(open(tpl))
except Exception:
    print("invalid"); sys.exit()
changed = []
if "hooks" not in d:
    d["hooks"] = t["hooks"]; changed.append("hooks")
m = d.setdefault("extraKnownMarketplaces", {})
if "mvp-harness" not in m:
    m["mvp-harness"] = t["extraKnownMarketplaces"]["mvp-harness"]; changed.append("marketplace")
if changed:
    tmp = p + ".tmp"
    with open(tmp, "w") as fh:
        json.dump(d, fh, indent=2); fh.write("\n")
    os.replace(tmp, p)   # never leave a truncated settings.json behind
print(",".join(changed) or "current")
print("own-hooks" if "hooks" not in changed and d.get("hooks") != t["hooks"] else "-")
PYMERGE
)"
  case "${sj_res%%$'\n'*}" in
    invalid)  hp_warn "settings.json: not valid JSON — merge the harness hooks + extraKnownMarketplaces by hand" ;;
    current)  : ;;
    *)        hp_ok "settings.json: merged ${sj_res%%$'\n'*}"; overwritten=$((overwritten+1)) ;;
  esac
  case "$sj_res" in *own-hooks) hp_warn "settings.json: has its own hooks block (kept) — merge the harness hooks from the plugin template by hand if wanted" ;; esac
fi

# --- 4c. Optional: fork the skills into the repo (explicit, rare). ------------
if [ $FORK -eq 1 ]; then
  dup=0
  case "$CLAUDE_ST" in user:*|project:*|local:*|cache:*) dup=1 ;; esac
  case "$CODEX_ST"  in user:*|cache:*) dup=1 ;; esac
  if [ $dup -eq 1 ] && [ $FORCE_DUP -eq 0 ]; then
    hp_warn "--fork-skills refused: mvp-plugin is enabled on this machine, so forked copies would load every skill twice. Disable the plugin first, or pass --force-duplicate."
    FORK_REFUSED=1
  else
    for dest in ".claude/skills" ".agents/skills"; do
      mkdir -p "$TARGET/$dest"
      for sdir in "$HP_PLUGIN_DIR"/skills/*/; do
        sname="$(basename "$sdir")"
        case " $HP_PLUGIN_OWNED_SKILLS " in *" $sname "*) continue ;; esac
        if [ -e "$TARGET/$dest/$sname" ]; then hp_skip "$dest/$sname exists (left as-is)"; else cp -R "$sdir" "$TARGET/$dest/$sname"; copied=$((copied+1)); fi
      done
      hp_ok "forked skills -> $dest (editable copies; they will NOT be updated by update)"
    done
  fi
fi

# --- 4b. Retire files removed from the template, then stamp the new manifest. ---
# A file dropped from the payload should not linger in the adopted repo — but only
# delete it if it is unmodified (local hash == old base); otherwise keep it + warn,
# so a repo's own work is never destroyed. Stamp last so all three-way reads above
# saw the OLD base.
if [ -f "$STAMP" ] && [ -f "$NEW_MANIFEST" ]; then
  while IFS=$'\t' read -r orel ohash; do
    case "$orel" in ''|'#'*) continue ;; esac
    case "$orel" in /*|*..*) hp_warn "manifest path skipped (unsafe: $orel)"; continue ;; esac  # no escape from $TARGET
    odrel="$(hp_to_dotted "$orel")"
    hp_is_user_owned "$odrel" && continue                    # never retire a user-owned file
    awk -F'\t' -v k="$orel" '$1==k{f=1} END{exit !f}' "$NEW_MANIFEST" && continue
    odst="$TARGET/$odrel"
    [ -e "$odst" ] || continue
    if [ "$(hp_hash "$odst")" = "$ohash" ]; then
      rm -f "$odst"; retired=$((retired+1)); hp_ok "$odrel (retired; removed from harness)"
    else
      hp_warn "$odrel (removed from harness but locally modified — left in place)"
    fi
  done < "$STAMP"
fi
if [ -f "$NEW_MANIFEST" ]; then cp -p "$NEW_MANIFEST" "$STAMP"; fi

# --- 5. Summary. --------------------------------------------------------------
printf '#### install-harness done: %s new, %s core updated, %s preserved/kept, %s conflicts, %s retired\n' "$copied" "$overwritten" "$preserved" "$conflicts" "$retired"
if [ "$conflicts" -gt 0 ]; then
  printf 'NOTE: %s file(s) changed BOTH locally and upstream — your version was kept; review the *.template-new copies.\n' "$conflicts"
fi
printf 'NEXT: fill the project overlay (.claude/project/*) from repo reality: the adopt skill fills it (references/fill-overlay.md).\n'
# --fork-skills was asked for and refused: say so in the exit code too.
[ "$FORK_REFUSED" -eq 0 ] || exit 3
