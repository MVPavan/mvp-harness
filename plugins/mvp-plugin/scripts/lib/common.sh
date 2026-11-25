#!/usr/bin/env bash
# Shared helpers for the harness plugin's scripts. Sourced, not executed.

# Plugin root: prefer the value Claude Code injects; otherwise derive it from
# this file's location (scripts/lib/common.sh -> two levels up).
if [ -n "${CLAUDE_PLUGIN_ROOT:-}" ]; then
  HP_PLUGIN_DIR="$CLAUDE_PLUGIN_ROOT"
else
  HP_PLUGIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
fi
export HP_PLUGIN_DIR

# Target repo: the repo being adopted into. Prefer CLAUDE_PROJECT_DIR, then the
# git work-tree root, then the current directory.
hp_target() {
  if [ -n "${CLAUDE_PROJECT_DIR:-}" ]; then
    printf '%s' "$CLAUDE_PROJECT_DIR"
  elif git rev-parse --show-toplevel >/dev/null 2>&1; then
    git rev-parse --show-toplevel
  else
    pwd
  fi
}

hp_info() { printf '  %s\n' "$1"; }
hp_ok()   { printf '  OK   %s\n' "$1"; }
hp_skip() { printf '  SKIP %s\n' "$1"; }
hp_warn() { printf '  WARN %s\n' "$1"; }
hp_die()  { printf 'harness FAIL: %s\n' "$1" >&2; exit 1; }

# A payload path is "user-owned" only if it is per-repo facts we must NEVER touch:
# the project overlay. Everything else — including CLAUDE.md/AGENTS.md and the
# settings.json / config.toml wiring — goes through the three-way merge, which
# protects a repo's local edits while still letting an UNTOUCHED file receive
# upstream improvements (e.g. new hook wiring). See install-harness.sh copy_one.
hp_is_user_owned() {
  case "$1" in
    .claude/project/*|.codex/project/*) return 0 ;;
    *) return 1 ;;
  esac
}

# The payload is stored dot-less (agents/… claude/… codex/…) so the source
# harness's own Claude Code does not scan template/.claude as project skills.
# Map a stored payload path back to the dotted path the adopted repo needs
# (.agents/… .claude/… .codex/…; beads/… is kept for stamps from older releases).
# Root files (CLAUDE.md, AGENTS.md) pass through.
hp_to_dotted() {
  case "$1" in
    agents|claude|codex|beads) printf '.%s' "$1" ;;
    agents/*|claude/*|codex/*|beads/*) printf '.%s' "$1" ;;
    *) printf '%s' "$1" ;;
  esac
}

# Fail-closed layout guard for publish-plugin.sh and build-template.sh: both still
# assume .claude/skills is the real skill tree. Once a source moves its skills to
# .agents/skills (.claude/skills, or one entry in it, a symlink), Git lists nothing
# through the link, so ignored files would ship. Prints the refusal and returns 0
# when <repo> is in that layout, or when a real .claude/skills cannot be listed;
# prints nothing and returns 1 otherwise (an absent .claude/skills included). Unit
# U10 (the publisher for the .agents/skills layout) replaces this guard.
hp_agents_layout_refusal() {
  local repo="$1" why="" link
  local fix='The fix is unit U10, the publisher for the .agents/skills layout'
  if [ -e "$repo/.agents/skills" ] || [ -L "$repo/.agents/skills" ]; then
    why=".agents/skills exists"
  elif [ -L "$repo/.claude/skills" ]; then
    why=".claude/skills is a symlink"
  elif [ -d "$repo/.claude/skills" ]; then
    if ! link="$(find "$repo/.claude/skills" -mindepth 1 -maxdepth 1 -type l -print -quit 2>/dev/null)"; then
      printf 'cannot list %s/.claude/skills to check it for the .agents/skills layout; refusing until it can be listed. %s' "$repo" "$fix"
      return 0
    fi
    [ -z "$link" ] || why=".claude/skills/${link##*/} is a symlink"
  fi
  [ -n "$why" ] || return 1
  printf 'source harness %s uses the .agents/skills layout (%s); this script handles only a real .claude/skills tree and would ship the wrong files. %s' "$repo" "$why" "$fix"
}

# Content hash (sha256) of a file, for the three-way update merge. Prints an empty
# string for a missing file. Portable across the sha256sum / shasum front-ends.
# The contents go through stdin: in filename mode GNU sha256sum prefixes the digest
# with a backslash when the name holds one.
hp_hash() {
  [ -f "$1" ] || return 0
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum < "$1" | cut -d' ' -f1
  else
    shasum -a 256 < "$1" | cut -d' ' -f1
  fi
}

# True when $1 is a sha256 digest as hp_hash prints it: exactly 64 lowercase hex.
hp_is_digest() {
  case "$1" in *[!0-9a-f]*) return 1 ;; esac
  [ "${#1}" -eq 64 ]
}

# --- Skill availability per tool ---------------------------------------------
# Skills ship as plugin components, so an adopted repo needs the plugin enabled
# on each tool the developer uses. Detection goes through the tools' own JSON
# listings (`claude plugin list --json`, `codex plugin list --json`); the cache
# directories are only a fallback when a CLI is absent. Prints one of:
#   user:<version> | project:<version> | cache:<version> | none | no-cli
hp_claude_plugin_status() {
  if command -v claude >/dev/null 2>&1; then
    # `plugin list --json` returns project-scope rows for EVERY repo on the machine
    # (each with projectPath); only this repo's row counts. Rank: project (this
    # repo) > local > user.
    claude plugin list --json 2>/dev/null | python3 -c '
import json, sys, os
target = os.path.realpath(sys.argv[1])
rank = {"project": 0, "local": 1, "user": 2}
best = None
try:
    for r in json.load(sys.stdin):
        if not str(r.get("id", "")).startswith("mvp-plugin@") or not r.get("enabled", True):
            continue
        scope = str(r.get("scope", "user"))
        pp = r.get("projectPath")
        if scope in ("project", "local") and pp and os.path.realpath(pp) != target:
            continue
        if best is None or rank.get(scope, 9) < rank.get(best[0], 9):
            best = (scope, str(r.get("version", "?")))
except Exception:
    pass
print(best[0] + ":" + best[1] if best else "none")' "$(hp_target)"
    return
  fi
  local c="$HOME/.claude/plugins/cache/mvp-harness/mvp-plugin"
  if [ -d "$c" ]; then printf 'cache:%s\n' "$(ls "$c" 2>/dev/null | sort -V | tail -1)"; else printf 'no-cli\n'; fi
}
hp_codex_plugin_status() {
  if command -v codex >/dev/null 2>&1; then
    codex plugin list --json 2>/dev/null | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
    for r in data.get("installed", []):
        if r.get("name") == "mvp-plugin" and r.get("installed", True) and r.get("enabled", True):
            print("user:" + str(r.get("version", "?"))); sys.exit()
except Exception:
    pass
print("none")'
    return
  fi
  local c="$HOME/.codex/plugins/cache/mvp-harness/mvp-plugin"
  if [ -d "$c" ]; then printf 'cache:%s\n' "$(ls "$c" 2>/dev/null | sort -V | tail -1)"; else printf 'no-cli\n'; fi
}
# Human line for a status value.
hp_status_line() {  # $1 tool label, $2 status, $3 install hint
  case "$2" in
    user:*)    printf '%s: skills active at USER level (mvp-plugin v%s)\n' "$1" "${2#user:}" ;;
    project:*) printf '%s: skills active at PROJECT level for this repo (mvp-plugin v%s)\n' "$1" "${2#project:}" ;;
    local:*)   printf '%s: skills active at LOCAL (personal, this repo) scope (mvp-plugin v%s)\n' "$1" "${2#local:}" ;;
    cache:*)   printf '%s: mvp-plugin v%s present in the plugin cache (CLI absent; could not confirm it is enabled)\n' "$1" "${2#cache:}" ;;
    no-cli)    printf '%s: CLI not on PATH — skipped\n' "$1" ;;
    *)         printf '%s: mvp-plugin NOT installed — %s\n' "$1" "$3" ;;
  esac
}
CLAUDE_INSTALL_HINT='/plugin marketplace add MVPavan/mvp-harness  then  /plugin install mvp-plugin@mvp-harness  (choose user or project scope)'
CODEX_INSTALL_HINT='codex plugin marketplace add MVPavan/mvp-harness  then  codex plugin add mvp-plugin@mvp-harness'
# Plugin-owned skills that must never be forked into a repo.
HP_PLUGIN_OWNED_SKILLS="adopt update doctor harness-adopt"
