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

# A repo path is "user-owned" when it holds per-repo facts the installer must NEVER
# touch: the project overlay, settings and tombstone list (.repo-context/*, the
# legacy .claude/project/*), the router's routes.md and the legacy root
# tombstone list .harness-retired.txt. Everything
# else — including CLAUDE.md/AGENTS.md and the settings.json / config.toml wiring —
# goes through the three-way merge, which protects a repo's local edits while still
# letting an UNTOUCHED file receive upstream improvements. See install-harness.sh copy_one.
hp_is_user_owned() {
  case "$1" in
    .repo-context/*|.agents/skills/mvp-mode/routes.md|.harness-retired.txt) return 0 ;;
    .claude/project/*|.codex/project/*) return 0 ;;
    *) return 1 ;;
  esac
}

# hp_is_workshop <repo>: true when <repo> is the workshop that publishes the
# plugin (adopt, update, fork and --remove all refuse there): it holds the
# plugin's publish-manifest.txt, an mvp-harness/.git, or a .gitmodules submodule
# whose path, as Git's own config parser reads it, is mvp-harness. A linked
# .gitmodules is never parsed: the marker cannot be read safely, so it counts as
# the workshop (the refusing side), with a message naming the link on stderr and
# HP_WORKSHOP_LINK set to its path (doctor reports it as a failure instead).
hp_is_workshop() {
  HP_WORKSHOP_LINK=""
  # The link first, so another marker never hides its diagnostic.
  if [ -L "$1/.gitmodules" ]; then
    HP_WORKSHOP_LINK="$1/.gitmodules"
    printf 'harness: %s is a link (-> %s): the workshop marker is not read through it, so this repo is treated as the workshop and refused; make .gitmodules a regular file\n' \
      "$HP_WORKSHOP_LINK" "$(readlink "$HP_WORKSHOP_LINK")" >&2
    return 0
  fi
  [ -f "$1/mvp-harness/plugins/mvp-plugin/publish-manifest.txt" ] && return 0
  [ -f "$1/plugins/mvp-plugin/publish-manifest.txt" ] && return 0
  [ -e "$1/mvp-harness/.git" ] && return 0
  [ -f "$1/.gitmodules" ] || return 1
  # NUL-delimited records ("key\nvalue"), read to the end (no early exit, so no
  # SIGPIPE under pipefail), each whole value compared (spaces kept).
  local rec found=1
  while IFS= read -r -d '' rec; do
    case "$rec" in *$'\n'*) [ "${rec#*$'\n'}" = mvp-harness ] && found=0 ;; esac
  done < <(git config -z -f "$1/.gitmodules" --get-regexp '^submodule\..*\.path$' 2>/dev/null)
  return "$found"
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

# Case-insensitive name tables, written for the bash 3.2 that stock macOS ships
# (no associative arrays, no case-changing expansion). A table is a string of lines
# "<lower-case key>/<spelling>": a file name cannot hold "/", so both fields come
# back whole (a name holding a newline is not supported). A later line for a key
# wins. Add a name with: T+="$(hp_lc "$n")/$n"$'\n'
# hp_lc <s>: <s> in lower case. Plain ASCII names go through tr; any other name
# goes through python3, which lowers non-ASCII letters (É -> é) as ${s,,} did.
hp_lc() {
  case "$1" in
    *[!abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-]*)
      python3 -c 'import os, sys; sys.stdout.buffer.write(os.fsencode(sys.argv[1].lower()))' "$1" ;;
    *) printf '%s' "$1" | tr '[:upper:]' '[:lower:]' ;;
  esac
}
# hp_ci_get <table> <name>: prints the spelling stored for <name> ignoring case;
# false when the table has none.
hp_ci_get() {
  local k line hit="" found=1
  k="$(hp_lc "$2")"
  while IFS= read -r line; do
    [ -n "$line" ] && [ "${line%%/*}" = "$k" ] && { hit="${line#*/}"; found=0; }
  done <<EOF
$1
EOF
  [ "$found" -eq 0 ] && printf '%s' "$hit"
  return "$found"
}

# hp_index_flagged <repo> <pathspec...>: prints each tracked path under the
# pathspecs whose index flag hides a working-tree change from `git status`
# (git ls-files -v: lowercase tag = assume-unchanged, S = skip-worktree), one
# `<tag> <path>` record per line; prints nothing when none is flagged.
hp_index_flagged() {
  local repo="$1" rec flagged=""; shift
  while IFS= read -r -d '' rec; do   # one NUL-terminated record per path: the tag is its first two bytes
    case "${rec:0:2}" in [a-z]\ | S\ ) flagged+="${rec}"$'\n' ;; esac
  done < <(git -C "$repo" ls-files -v -z -- "$@")
  printf '%s' "${flagged%$'\n'}"
}

# hp_version_max: prints the highest of the versions on stdin, one per line
# (nothing for no input). `sort -V` is not POSIX, so the order is computed here:
# digit runs compare as numbers (0.10 > 0.9), the text between them by byte, and
# a version that is a prefix of another is the lower one (0.3 < 0.3.0).
hp_version_max() {
  LC_ALL=C awk '
    function less(a, b,   x, y) {
      while (a != "" && b != "") {
        x = a; sub(/[0-9].*$/, "", x); y = b; sub(/[0-9].*$/, "", y)
        if (x != y) return (x "") < (y "")
        a = substr(a, length(x) + 1); b = substr(b, length(y) + 1)
        if (a == "" || b == "") break
        x = a; sub(/[^0-9].*$/, "", x); y = b; sub(/[^0-9].*$/, "", y)
        a = substr(a, length(x) + 1); b = substr(b, length(y) + 1)
        sub(/^0+/, "", x); sub(/^0+/, "", y)
        if (length(x) != length(y)) return length(x) < length(y)
        if (x != y) return (x "") < (y "")
      }
      return a == "" && b != ""
    }
    NR == 1 || less(max, $0) { max = $0 }
    END { if (NR) print max }'
}

# --- Plugin availability per tool --------------------------------------------
# The plugin carries adopt, update and doctor; the skills live in the repo's
# .agents/skills. Detection goes through the tools' own JSON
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
  if [ -d "$c" ]; then printf 'cache:%s\n' "$(ls "$c" 2>/dev/null | hp_version_max)"; else printf 'no-cli\n'; fi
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
  if [ -d "$c" ]; then printf 'cache:%s\n' "$(ls "$c" 2>/dev/null | hp_version_max)"; else printf 'no-cli\n'; fi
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
