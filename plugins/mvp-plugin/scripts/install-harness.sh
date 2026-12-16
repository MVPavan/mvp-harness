#!/usr/bin/env bash
# Deterministic half of adopt / update: lay the harness into the target repo.
# The shipped skills (template/agents/skills) land in .agents/skills, which both
# tools read; Claude Code reads them through the view scripts/skill-layout.txt
# names (dir: .claude/skills -> ../.agents/skills; per-skill: one link
# .claude/skills/<n> -> ../../.agents/skills/<n> per skill). It also lays the
# hooks + wiring, CLAUDE.md/AGENTS.md and the Codex residue, preserves anything
# the repo owner customised (three-way merge against
# .repo-context/harness-manifest.txt),
# writes the .repo-context/ overlay stubs, initialises beads, and writes the
# repo-discoverable Codex marketplace file. The plugin itself carries only adopt,
# update and doctor.
#
#   install-harness.sh [--list-stubs | --update]
#   --list-stubs   print the repo paths of the stubs the installer lays when they
#                  are absent (one per line) and exit; writes nothing. The
#                  publisher builds its install inventory from it.
#   --update       the update skill's mode: never runs `bd init` (which commits),
#                  so an update makes no commit. Adopt runs without it.
#
# Preflight runs before anything is written (no move, stub, link or bd init) and
# refuses: the workshop (a repo holding the plugin's publish-manifest.txt or an
# mvp-harness submodule); a linked .claude, .codex or .agents, or any of the
# three that exists and is not a directory (regular file, FIFO, etc.); a link at
# an incoming or stamped skill path (.agents/skills/<n> or inside it; only the
# exact Claude view links are allowed); a skill name, compared case-insensitively, found in
# both a real .claude/skills and .agents/skills, or in either and the incoming
# payload (move or rename one copy first); a link at or above an incoming or
# stamped Antigravity hook path (.agents/hooks.json, .agents/hooks/<f>) or its
# .template-new, or one of them that is not a regular file (or an ancestor that
# is not a directory). Otherwise each legacy .claude/skills/<n> moves into .agents/skills and
# is listed `repo-owned` in .repo-context/harness-settings.txt.
#
# The installer's records live in .repo-context/ beside harness-settings.txt:
# harness-manifest.txt (the stamp), harness-wiring.txt, harness-retired.txt and,
# while an update is interrupted, harness-pending.txt. Each legacy root copy
# (.harness-<kind>.txt, written by releases up to 1.1) is moved there after
# preflight; preflight refuses a linked or non-regular legacy copy, one that has
# a .repo-context/ copy beside it (keep one), and a linked or non-directory
# .repo-context.
#
# Repo files the installer never overwrites: .repo-context/* (with
# harness-settings.txt and harness-retired.txt), .agents/skills/mvp-mode/routes.md.
# Units listed in harness-retired.txt (paths relative to .agents/skills, one per
# line) are never laid again and never retired. Every link, the marketplace file
# and the .gitignore block the installer creates, and every hook entry and key it
# merges into .claude/settings.json, .codex/hooks.json or .agents/hooks.json
# (Antigravity), is recorded in
# .repo-context/harness-wiring.txt, as is an .agents/hooks.json, or a named hook in it, that the
# merge creates (settings-owner: --remove deletes only those). The merges are
# computed before the first payload file is written (section 3b), so one that
# fails leaves no unstamped skill behind for a re-run to refuse.
#
# Idempotent and non-destructive: identical files are skipped, nothing is
# `git add`ed (bd init itself commits .beads/ + .gitignore on a first adopt — see
# section 1). The judgement half (filling the overlay) is adopt's
# references/fill-overlay.md.
#
# Other modes, each its own script (preflight first, refusing before any write):
#   install-harness.sh fork <unit> as <new>    lib/fork-unit.py: a repo-owned copy of
#                  a shipped skill, playbook or principle under a new name; the old
#                  one is tombstoned and mapped to it in routes.md (`Replaces`).
#   install-harness.sh --remove                lib/remove-harness.py: delete what the
#                  stamp and the wiring record say the installer laid and the repo
#                  left unedited; keep the rest and report it.
#   install-harness.sh --update --all <repo>...  update-all.sh: update each repo,
#                  one table (repo, new, updated, kept, conflicts, retired, status),
#                  non-zero if any failed.
set -euo pipefail
case "${1:-}" in
  fork)
    [ "$#" -eq 4 ] && [ "$3" = as ] || { printf 'usage: install-harness.sh fork <unit> as <new>\n' >&2; exit 2; }
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    # shellcheck source=lib/common.sh
    . "$SCRIPT_DIR/lib/common.sh"
    [ -f "$SCRIPT_DIR/skill-layout.txt" ] || hp_die "missing $SCRIPT_DIR/skill-layout.txt (the Claude view layout)"
    LAYOUT="$(grep -vE '^[[:space:]]*(#|$)' "$SCRIPT_DIR/skill-layout.txt" | head -n1 | tr -d '[:space:]')"
    exec python3 "$SCRIPT_DIR/lib/fork-unit.py" "$(hp_target)" "$HP_PLUGIN_DIR/template" "$LAYOUT" "$2" "$4" ;;
  --remove)
    [ "$#" -eq 1 ] || { printf 'usage: install-harness.sh --remove\n' >&2; exit 2; }
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    # shellcheck source=lib/common.sh
    . "$SCRIPT_DIR/lib/common.sh"
    exec python3 "$SCRIPT_DIR/lib/remove-harness.py" "$(hp_target)" ;;
  --update|--all)
    if [ "${2:-}" = --all ] || [ "$1" = --all ]; then
      [ "$1" = --update ] && [ "${2:-}" = --all ] || { printf 'usage: install-harness.sh --update --all <repo>...\n' >&2; exit 2; }
      shift 2; exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/update-all.sh" "$@"
    fi ;;
esac
LIST_STUBS=0; UPDATE=0
for arg in "$@"; do
  case "$arg" in
    --list-stubs) LIST_STUBS=1 ;;
    --update) UPDATE=1 ;;
    *) printf 'install-harness: unknown option %s\n' "$arg" >&2; exit 2 ;;
  esac
done
# Project-overlay files in .repo-context/, "<name>|<title>", laid as skeletons when absent.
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
  "GLOSSARY.md|Glossary"
)
# Other stubs, each laid only when absent: the coding style (from overrides/python),
# the settings file, the router's routes.md and the Codex marketplace file.
# --list-stubs prints exactly the paths the installer writes as stubs.
ROUTES=".agents/skills/mvp-mode/routes.md"
MARKET=".agents/plugins/marketplace.json"
SETTINGS_REL=".repo-context/harness-settings.txt"
if [ "$LIST_STUBS" -eq 1 ]; then
  for entry in "${OVERLAY[@]}" "coding-style.md|" "harness-settings.txt|"; do
    printf '.repo-context/%s\n' "${entry%%|*}"
  done
  printf '%s\n%s\n' "$ROUTES" "$MARKET"
  exit 0
fi
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/repo-owned.sh
. "$SCRIPT_DIR/lib/repo-owned.sh"

PLUGIN="$HP_PLUGIN_DIR"
TPL="$PLUGIN/template"
TARGET="$(hp_target)"
# The installer's records, all in .repo-context/ (state_rel <kind>). Releases up
# to 1.1 kept them in the repo root as .harness-<kind>.txt (legacy_rel <kind>);
# preflight below may point a variable at its legacy copy until it is moved.
STATE_KINDS="manifest wiring retired pending"
state_rel() { printf '.repo-context/harness-%s.txt' "$1"; }
legacy_rel() { printf '.harness-%s.txt' "$1"; }
STAMP="$TARGET/$(state_rel manifest)"     # this repo's record of the last-installed payload hashes
NEW_MANIFEST="$TPL/harness-manifest.txt"  # the payload we are installing now
WIRING="$TARGET/$(state_rel wiring)"      # what the installer created outside the stamp
PENDING="$TARGET/$(state_rel pending)"    # interrupted update state until the stamp advances
PENDING_MAGIC="# mvp-plugin pending state (removed once .repo-context/harness-manifest.txt advances)"
# A pending file an interrupted 1.1 update left (at the root, or already moved
# into .repo-context/ by an interrupted migration) carries the old first line.
LEGACY_PENDING_MAGIC="# mvp-plugin pending state (removed once .harness-manifest.txt advances)"
RETIRED="$TARGET/$(state_rel retired)"    # units this repo withdrew (user-owned)
SETTINGS="$TARGET/$SETTINGS_REL"
SKILLS_REL=".agents/skills"

[ -d "$TPL/agents/skills" ] || hp_die "template payload missing at $TPL/agents/skills — run scripts/publish-plugin.sh"
[ -f "$NEW_MANIFEST" ] && [ ! -L "$NEW_MANIFEST" ] || hp_die "template manifest missing at $NEW_MANIFEST — run scripts/publish-plugin.sh"
[ -d "$TARGET" ]             || hp_die "target repo not found: $TARGET"
valid_sha64() { [ "${#1}" -eq 64 ] && printf '%s\n' "$1" | LC_ALL=C grep -qE '^[0-9a-f]{64}$'; }
NEW_MANIFEST_HASH="$(hp_hash "$NEW_MANIFEST")" && valid_sha64 "$NEW_MANIFEST_HASH" \
  || hp_die "cannot hash template manifest: $NEW_MANIFEST"
LAYOUT_FILE="$SCRIPT_DIR/skill-layout.txt"
[ -f "$LAYOUT_FILE" ] || hp_die "missing $LAYOUT_FILE (the Claude view layout)"
LAYOUT="$(grep -vE '^[[:space:]]*(#|$)' "$LAYOUT_FILE" | head -n1 | tr -d '[:space:]')"
case "$LAYOUT" in dir|per-skill) ;; *) hp_die "$LAYOUT_FILE names no layout (want dir or per-skill, got '$LAYOUT')" ;; esac
DIR_LINK="../.agents/skills"              # the dir layout's .claude/skills target
view_link() { printf '../../.agents/skills/%s' "$1"; }   # the per-skill layout's link target

# --- 0. Preflight: refuse before anything is written. --------------------------
# The workshop publishes the plugin; adopt/update there would overwrite the source.
if hp_is_workshop "$TARGET"; then
  hp_die "$TARGET is the workshop (it holds mvp-harness or the plugin's publish-manifest.txt): adopt and update refuse to run here; publish with scripts/publish-plugin.sh instead"
fi
problems=()
seen_dest=$'\n'
dest_problem() {  # dest_problem <msg>: record <msg> once
  case "$seen_dest" in *$'\n'"$1"$'\n'*) return 0 ;; esac
  seen_dest+="$1"$'\n'; problems+=("$1")
}
unsafe_rel() {  # unsafe_rel <rel>: absolute, empty, or with an empty, "." or ".." segment
  case "/$1/" in */../*|*/./*|*//*) return 0 ;; esac
  return 1
}
check_dest() {  # check_dest <dotted-rel>: links and file types on the way to it; returns 1 on problem
  local rel="$1" acc="" part rest="$1"
  while [ -n "$rest" ]; do
    case "$rest" in */*) part="${rest%%/*}"; rest="${rest#*/}" ;; *) part="$rest"; rest="" ;; esac
    acc="${acc:+$acc/}$part"
    if [ -L "$TARGET/$acc" ]; then
      dest_problem "$acc is a link (on the way to $rel); the installer writes no file through a link"; return 1
    fi
    if [ -n "$rest" ]; then
      if [ -e "$TARGET/$acc" ] && [ ! -d "$TARGET/$acc" ]; then
        dest_problem "$acc is not a directory (on the way to $rel)"; return 1
      fi
    elif [ -e "$TARGET/$acc" ] && [ ! -f "$TARGET/$acc" ]; then
      dest_problem "$acc is not a regular file"; return 1
    fi
  done
  return 0
}

# The installer's records: .repo-context must be a real directory (nothing is
# read through, or written into, a linked one), each record a regular file. A
# legacy root .harness-<kind>.txt is read in place here and moved into
# .repo-context/ after preflight (MIGRATE); a legacy copy beside a .repo-context/
# copy is refused, never merged or overwritten.
MIGRATE=()
CTX_OK=1
if [ -L "$TARGET/.repo-context" ]; then
  CTX_OK=0
  dest_problem ".repo-context is a link to $(readlink "$TARGET/.repo-context"); it must be a real directory (the installer writes its records there)"
elif [ -e "$TARGET/.repo-context" ] && [ ! -d "$TARGET/.repo-context" ]; then
  CTX_OK=0
  dest_problem ".repo-context exists and is not a directory"
fi
for k in $STATE_KINDS; do
  old_rel="$(legacy_rel "$k")"; new_rel="$(state_rel "$k")"
  read_path=""
  if [ "$CTX_OK" -eq 1 ] && check_dest "$new_rel"; then
    read_path="$TARGET/$new_rel"
  fi
  if [ -L "$TARGET/$old_rel" ] || { [ -e "$TARGET/$old_rel" ] && [ ! -f "$TARGET/$old_rel" ]; }; then
    problems+=("legacy $old_rel must be a regular file (found a link or non-regular file); move or remove it")
    read_path=""
  elif [ -f "$TARGET/$old_rel" ]; then
    if [ "$CTX_OK" -eq 0 ]; then
      read_path=""
    elif [ -e "$TARGET/$new_rel" ] || [ -L "$TARGET/$new_rel" ]; then
      problems+=("both legacy $old_rel and $new_rel exist; keep one copy (merge them by hand if both hold entries, then delete the other) and re-run")
      read_path=""
    else
      MIGRATE+=("$k"); read_path="$TARGET/$old_rel"
    fi
  fi
  # Reserve all four installer record basenames in a legacy .claude/project/ overlay:
  # moving a repo-owned file or link onto .repo-context/harness-<k>.txt would let
  # the installer overwrite or delete it. Refuse before any write.
  if [ -d "$TARGET/.claude/project" ] && [ ! -L "$TARGET/.claude/project" ]; then
    proj_rel=".claude/project/harness-$k.txt"
    if [ -e "$TARGET/$proj_rel" ] || [ -L "$TARGET/$proj_rel" ]; then
      problems+=("$proj_rel collides with reserved installer record $new_rel; move or rename it before running the installer")
    fi
  fi
  case "$k" in
    manifest) STAMP="$read_path" ;;
    wiring) WIRING="$read_path" ;;
    retired) RETIRED="$read_path" ;;
    pending) PENDING="$read_path"; PENDING_REL="${read_path#"$TARGET"/}" ;;
  esac
done
[ -n "$PENDING" ] || PENDING_REL="$(state_rel pending)"

# hp_retired <rel>: true when <rel> (relative to .agents/skills) is a tombstoned
# unit or lies beneath one.
TOMBS=()
if [ -f "$RETIRED" ]; then
  while IFS= read -r t || [ -n "$t" ]; do
    t="${t%$'\r'}"; t="${t%/}"
    case "$t" in ''|'#'*|/*|*..*) continue ;; esac
    TOMBS+=("$t")
  done < "$RETIRED"
fi
hp_retired() {
  local t
  for t in ${TOMBS[@]+"${TOMBS[@]}"}; do
    case "$1" in "$t"|"$t"/*) return 0 ;; esac
  done
  return 1
}
# A name in .agents/skills is the installer's when the stamp lists files under it.
stamped_skill() {
  [ -f "$STAMP" ] && awk -F'\t' -v p="agents/skills/$1/" 'index($1, p) == 1 {f=1; exit} END {exit !f}' "$STAMP"
}
# Payload skill names (tombstoned ones excluded: they will not be laid), in a
# case-insensitive table (lib/common.sh hp_ci_get) so a case-only difference
# still counts as a clash. Bash 3.2 (stock macOS): no associative arrays here.
PAYLOAD_CI=""
for d in "$TPL/agents/skills"/*/; do
  n="${d%/}"; n="${n##*/}"
  hp_retired "$n" || PAYLOAD_CI+="$(hp_lc "$n")/$n"$'\n'
done
# in_payload <name>: true (and prints the payload spelling) when <name> matches a
# payload skill ignoring case.
in_payload() { hp_ci_get "$PAYLOAD_CI" "$1"; }
# Skill names the stamp lists (files under agents/skills/<n>/), exact spelling.
STAMP_NAMES=()
if [ -f "$STAMP" ]; then
  while IFS= read -r n; do STAMP_NAMES+=("$n"); done < <(awk -F'\t' 'index($1, "agents/skills/") == 1 {
    n = substr($1, 15); i = index(n, "/"); if (i > 1) print substr(n, 1, i - 1) }' "$STAMP" | LC_ALL=C sort -u)
fi

CS="$TARGET/.claude/skills"; AS="$TARGET/$SKILLS_REL"
LEGACY=()       # real entries of a real .claude/skills (not view links) to move
if [ -L "$CS" ]; then
  [ "$(readlink "$CS")" = "$DIR_LINK" ] || problems+=(".claude/skills is a link to $(readlink "$CS"), not to $DIR_LINK; move or remove it")
elif [ -d "$CS" ]; then
  for e in "$CS"/* "$CS"/.[!.]*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    n="${e##*/}"
    if [ -L "$e" ]; then
      [ "$(readlink "$e")" = "$(view_link "$n")" ] && continue       # a view link of ours
      problems+=(".claude/skills/$n is a link to $(readlink "$e"); move it into .agents/skills by hand"); continue
    fi
    LEGACY+=("$n")
  done
elif [ -e "$CS" ]; then
  problems+=(".claude/skills exists and is not a directory")
fi
# A linked .claude or .codex would send every write under it (settings, hooks,
# the view) into another tree; a file (or FIFO, device...) at any of the three
# would fail the run midway, after the legacy moves.
for d in .claude .codex .agents; do
  if [ -L "$TARGET/$d" ]; then
    [ "$d" = .agents ] || problems+=("$d is a link to $(readlink "$TARGET/$d"); it must be a real directory")
  elif [ -e "$TARGET/$d" ] && [ ! -d "$TARGET/$d" ]; then
    problems+=("$d exists and is not a directory; move or remove it, then re-run")
  fi
done
if [ -L "$TARGET/.agents" ] || [ -L "$AS" ] || { [ -e "$AS" ] && [ ! -d "$AS" ]; }; then
  problems+=(".agents/skills must be a real directory (found a link or a file)")
fi
# Validate any pre-existing pending record before scanning skills or
# writing anything: unrecognized content belongs to the repo and is never
# overwritten or deleted.
PENDING_CODEX_ROW=""
PENDING_SKILL_ROWS=""
PENDING_SKILLS=""
parse_pending() {
  python3 -B - "$1" "$2" "$3" <<'PY'
import re, sys
path, magic, legacy_magic = sys.argv[1:4]
sha = re.compile(r"^[0-9a-f]{64}$")
try:
    raw = open(path, "rb").read()
except OSError as e:
    print(f"unreadable: {e}", file=sys.stderr); sys.exit(1)
if b"\x00" in raw or b"\r" in raw:
    sys.exit(1)
try:
    text = raw.decode("utf-8")
except UnicodeDecodeError:
    sys.exit(1)
lines = text.splitlines()
if not lines or lines[0] not in (magic, legacy_magic):
    sys.exit(1)
codex_seen = False
skills_seen = set()
out = []
for line in lines[1:]:
    parts = line.split("\t")
    if parts[0] == "codex/hooks.json":
        if codex_seen or len(parts) != 5 or parts[1] not in ("skip", "conflict"):
            sys.exit(1)
        if not (parts[2] == "-" or sha.match(parts[2])) or not sha.match(parts[3]) or not sha.match(parts[4]):
            sys.exit(1)
        codex_seen = True
        out.append("C\t" + line)
    elif parts[0] == "skill":
        if len(parts) != 3 or not parts[1] or parts[1] in (".", "..") or "/" in parts[1] or not sha.match(parts[2]):
            sys.exit(1)
        if parts[1] in skills_seen:
            sys.exit(1)
        skills_seen.add(parts[1])
        out.append("S\t" + line)
    else:
        sys.exit(1)
for row in out:
    print(row)
PY
}
if [ -L "$PENDING" ] || { [ -e "$PENDING" ] && [ ! -f "$PENDING" ]; }; then
  problems+=("$PENDING_REL must be a regular file (found a link or non-regular file)")
elif [ -n "$PENDING" ] && [ -f "$PENDING" ]; then
  if pending_out="$(parse_pending "$PENDING" "$PENDING_MAGIC" "$LEGACY_PENDING_MAGIC")"; then
    while IFS= read -r pline; do
      case "$pline" in
        C$'\t'*) PENDING_CODEX_ROW="${pline#C$'\t'}" ;;
        S$'\t'*)
          srow="${pline#S$'\t'}"
          PENDING_SKILL_ROWS+="$srow"$'\n'
          sname="${srow#skill$'\t'}"; sname="${sname%%$'\t'*}"
          PENDING_SKILLS+="$sname"$'\n' ;;
      esac
    done <<< "$pending_out"
  else
    problems+=("$PENDING_REL holds unrecognised content; move or remove it before running the installer")
  fi
fi
# pending_skill_clean <name>: true iff <name> was recorded in a valid
# pending record and every file/directory currently under .agents/skills/<name>
# matches the incoming template byte-for-byte with no symlinks or extra entries.
pending_skill_clean() {
  local n="$1"
  [ -n "$PENDING_SKILLS" ] || return 1
  printf '%s' "$PENDING_SKILLS" | grep -qxF -- "$n" || return 1
  [ -d "$AS/$n" ] && [ ! -L "$AS/$n" ] || return 1
  [ -d "$TPL/agents/skills/$n" ] && [ ! -L "$TPL/agents/skills/$n" ] || return 1
  python3 -B - "$AS/$n" "$TPL/agents/skills/$n" <<'PY'
import hashlib, os, sys
dst, src = sys.argv[1:3]
def digest(p):
    with open(p, "rb") as fh:
        return hashlib.sha256(fh.read()).hexdigest()
for root, dirs, files in os.walk(dst, followlinks=False):
    rel_dir = os.path.relpath(root, dst)
    for d in dirs:
        p = os.path.join(root, d)
        rel = d if rel_dir == "." else os.path.join(rel_dir, d)
        sp = os.path.join(src, rel)
        if os.path.islink(p) or os.path.islink(sp) or not os.path.isdir(sp):
            sys.exit(1)
    for f in files:
        p = os.path.join(root, f)
        rel = f if rel_dir == "." else os.path.join(rel_dir, f)
        sp = os.path.join(src, rel)
        if os.path.islink(p) or not os.path.isfile(p) or os.path.islink(sp) or not os.path.isfile(sp):
            sys.exit(1)
        if digest(p) != digest(sp):
            sys.exit(1)
PY
}
AGENTS_ALL=()   # every pre-existing .agents/skills entry
AGENTS_OWN=()   # those that are not the installer's
if [ -d "$AS" ] && [ ! -L "$AS" ]; then
  for e in "$AS"/* "$AS"/.[!.]*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    n="${e##*/}"; AGENTS_ALL+=("$n")
    stamped_skill "$n" || pending_skill_clean "$n" || AGENTS_OWN+=("$n")
  done
  # Update writes into incoming skills and retires files of stamped ones: a link
  # there, or anywhere inside, would redirect those writes and deletions.
  # The payload spellings (one per lower-case key, as in_payload sees them), then
  # the stamped names, each checked once.
  PAYLOAD_NAMES=()
  while IFS= read -r n; do [ -n "$n" ] && PAYLOAD_NAMES+=("$n"); done < <(
    printf '%s' "$PAYLOAD_CI" | awk -F/ '{ s[$1] = $2; if (!($1 in o)) { o[$1] = ++k; key[k] = $1 } }
      END { for (i = 1; i <= k; i++) print s[key[i]] }')
  seen_link=$'\n'
  for n in ${PAYLOAD_NAMES[@]+"${PAYLOAD_NAMES[@]}"} ${STAMP_NAMES[@]+"${STAMP_NAMES[@]}"}; do
    case "$seen_link" in *$'\n'"$n"$'\n'*) continue ;; esac
    seen_link+="$n"$'\n'
    if [ -L "$AS/$n" ]; then
      problems+=(".agents/skills/$n is a link to $(readlink "$AS/$n"); a harness skill path must be a real directory")
    elif [ -d "$AS/$n" ]; then
      l="$(find "$AS/$n" -type l -print -quit)"
      [ -n "$l" ] && problems+=(".agents/skills/${l#"$AS"/} is a link; a harness skill must hold no links")
    fi
  done
fi
# Case-insensitive clashes; diagnostics keep the original spellings.
AGENTS_CI=""; LEGACY_CI=""
for n in ${AGENTS_ALL[@]+"${AGENTS_ALL[@]}"}; do AGENTS_CI+="$(hp_lc "$n")/$n"$'\n'; done
for n in ${LEGACY[@]+"${LEGACY[@]}"}; do
  if o="$(hp_ci_get "$LEGACY_CI" "$n")"; then
    problems+=(".claude/skills holds $n and $o, which differ only in case")
  fi
  LEGACY_CI+="$(hp_lc "$n")/$n"$'\n'
  if a="$(hp_ci_get "$AGENTS_CI" "$n")"; then
    if [ "$n" = "$a" ]; then problems+=("$n is in both .claude/skills and .agents/skills")
    else problems+=(".claude/skills/$n and .agents/skills/$a name the same skill (they differ only in case)"); fi
  elif p="$(in_payload "$n")"; then
    problems+=(".claude/skills/$n clashes with $p in the incoming payload")
  fi
done
for n in ${AGENTS_OWN[@]+"${AGENTS_OWN[@]}"}; do
  if p="$(in_payload "$n")"; then
    problems+=(".agents/skills/$n (not installed by the harness) clashes with $p in the incoming payload")
  fi
done
# Antigravity hook destinations: every incoming and stamped .agents/hooks.json /
# .agents/hooks/<f>, and the .template-new beside it, is written or deleted
# below; a link at or above one would carry that write out of the repo, and a
# wrong file type would make it fail half-way.
AG_RELS=()
[ -f "$TPL/agents/hooks.json" ] && AG_RELS+=("agents/hooks.json")
if [ -d "$TPL/agents/hooks" ]; then
  while IFS= read -r -d '' f; do AG_RELS+=("${f#"$TPL"/}"); done < <(find "$TPL/agents/hooks" -type f -print0)
fi
if [ -f "$STAMP" ]; then
  while IFS= read -r f; do AG_RELS+=("$f"); done < <(awk -F'\t' '$1=="agents/hooks.json" || index($1, "agents/hooks/")==1 {print $1}' "$STAMP")
fi
for f in ${AG_RELS[@]+"${AG_RELS[@]}"}; do
  # By segment, never by substring: agents/hooks/test..py is a legal name.
  if unsafe_rel "$f"; then dest_problem "manifest or template path $f is not a clean relative path"; continue; fi
  check_dest ".$f" || true; check_dest ".$f.template-new" || true
done
# The template's .agents/hooks.json is merged and recorded entry by entry: an
# invalid one (an overflowing number, a lone surrogate, a malformed hook) is
# refused here, before anything is copied, merged or stamped.
if [ -f "$TPL/agents/hooks.json" ]; then
  if ! ag_err="$(python3 -B "$SCRIPT_DIR/lib/merge-settings.py" --validate "$TPL/agents/hooks.json" 2>&1)"; then
    problems+=("the plugin template's agents/hooks.json is not a valid Antigravity hooks file (${ag_err:-unreadable}); reinstall or rebuild the plugin")
  fi
fi
if [ "${#problems[@]}" -gt 0 ]; then
  {
    printf 'harness FAIL: preflight refused (skill name clash, linked path or non-directory); nothing was changed.\n'
    [ -d "$CS" ] && [ ! -L "$CS" ] && printf '  real .claude/skills: %s\n' "${LEGACY[*]:-(no real entries)}"
    [ -d "$AS" ] && [ ! -L "$AS" ] && printf '  real .agents/skills (not installed by the harness): %s\n' "${AGENTS_OWN[*]:-(none)}"
    printf '  - %s\n' "${problems[@]}"
    printf 'Keep one copy of each clashing skill (rename your own, or delete a stale copy), replace each named link with a real directory, then re-run.\n'
  } >&2
  exit 1
fi

printf '#### Adopting harness into %s\n' "$TARGET"
git -C "$TARGET" rev-parse --show-toplevel >/dev/null 2>&1 || \
  hp_warn "target is not a git repo — changes will not be under version control; review carefully"

# Plugin availability per tool (report only; never installs a plugin). The plugin
# carries adopt, update and doctor; the skills themselves live in the repo.
CLAUDE_ST="$(hp_claude_plugin_status)"; CODEX_ST="$(hp_codex_plugin_status)"
hp_info "$(hp_status_line 'Claude Code' "$CLAUDE_ST" "$CLAUDE_INSTALL_HINT")"
hp_info "$(hp_status_line 'Codex' "$CODEX_ST" "$CODEX_INSTALL_HINT")"

copied=0; overwritten=0; preserved=0; conflicts=0; retired=0; moved=0

# Hash the target's last-installed version of a payload file (from the stamp), or
# empty if we have no record (fresh adopt, or adopted before manifests existed).
hp_base_hash() {
  [ -f "$STAMP" ] || return 0
  awk -F'\t' -v k="$1" '$1==k{print $2; exit}' "$STAMP" 2>/dev/null || true
}

# wiring_set <kind> <path-or-> <value>: record one row in the wiring record,
# replacing a row with the same kind and path.
# file_mode <file>: its permission bits, or for a new file 0666 less the umask.
file_mode() {
  if [ -e "$1" ]; then stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"
  else printf '%o' $(( 0666 & ~$(umask) )); fi
}
# publish_tmp <tmp> <dest>: give <tmp> the mode <dest> has (or a new file's), then
# rename it over <dest> atomically; on failure remove <tmp>. Rewrites stage into a
# fresh mktemp sibling (never a fixed <file>.tmp a repo might own) and publish
# only after the producer succeeded, so a failed read never empties <dest>.
publish_tmp() {
  if chmod "$(file_mode "$2")" "$1" && mv -f "$1" "$2"; then return 0; fi
  rm -f "$1"; return 1
}
wiring_set() {
  local tmp; tmp="$(mktemp "$WIRING.XXXXXX")" || return 1
  if ( if [ -f "$WIRING" ]; then awk -F'\t' -v k="$1" -v p="$2" '!($1==k && $2==p)' "$WIRING" || exit 1; fi
       printf '%s\t%s\t%s\n' "$1" "$2" "$3" ) > "$tmp"; then publish_tmp "$tmp" "$WIRING"; return; fi
  rm -f "$tmp"; return 1
}
# wiring_has_settings <label>: the record has a settings-hook or settings-key row for it.
wiring_has_settings() {
  [ -f "$WIRING" ] && awk -F'\t' -v l="$1 " '($1=="settings-hook" || $1=="settings-key") && index($2, l)==1 {f=1; exit} END {exit !f}' "$WIRING"
}
# wiring_drop_settings <label>: drop every settings-hook / settings-key row for it.
wiring_drop_settings() {
  [ -f "$WIRING" ] || return 0
  local tmp; tmp="$(mktemp "$WIRING.XXXXXX")" || return 1
  if awk -F'\t' -v l="$1 " '!(($1=="settings-hook" || $1=="settings-key") && index($2, l)==1)' "$WIRING" > "$tmp"; then
    publish_tmp "$tmp" "$WIRING"; return
  fi
  rm -f "$tmp"; return 1
}
wiring_drop() {
  [ -f "$WIRING" ] || return 0
  local tmp; tmp="$(mktemp "$WIRING.XXXXXX")" || return 1
  if awk -F'\t' -v k="$1" -v p="$2" '!($1==k && $2==p)' "$WIRING" > "$tmp"; then publish_tmp "$tmp" "$WIRING"; return; fi
  rm -f "$tmp"; return 1
}

# --- 1. Beads: init the store and point sync at this remote. -------------------
# `bd init` makes a git commit of its own files (.beads/, .gitignore) AND stages any
# still-untracked file at the paths it knows (CLAUDE.md, AGENTS.md,
# .claude/settings.json, .codex/*). Running it before the harness is laid keeps that
# commit to beads' own files; the rest stays uncommitted for the adopter to review
# and commit. (Verified bd 1.1.0 and 1.2.2; there is no flag to suppress the commit.)
ensure_yaml_key() {
  local file="$1" key="$2" val="$3"
  [ -f "$file" ] || return 1
  # A linked config belongs to whatever it points at: leave it to its owner.
  if [ -L "$file" ]; then hp_warn "$file is a link; left as-is (set $key there yourself)"; return 1; fi
  # Escape backslash then double-quote so the YAML string stays valid; the key may
  # already be set flat (a.b:) or nested (a: / b:), and that setting is rewritten
  # in place (lib/common.sh hp_yaml_key).
  local esc="${val//\\/\\\\}"; esc="${esc//\"/\\\"}"
  local tmp err rc=0
  tmp="$(mktemp "$file.XXXXXX")" || return 1
  err="$(HP_YAML_VAL="$esc" hp_yaml_key set "$file" "$key" 2>&1 > "$tmp")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    rm -f "$tmp"
    [ -n "$err" ] && hp_warn "$err (left $file unchanged)"
    return 1
  fi
  publish_tmp "$tmp" "$file"
}
if [ "$UPDATE" -eq 1 ] && [ ! -f "$TARGET/.beads/metadata.json" ]; then
  hp_warn "beads not initialised; update never runs bd init (it commits): review and commit this update's changes, then run /mvp-plugin:adopt to initialise beads"
elif command -v bd >/dev/null 2>&1; then
  # bd init commits, and would sweep any change already in the tree (an earlier
  # install, the repo's own work) into that commit unreviewed: it runs only on a
  # clean tree.
  # It runs only at the root of a Git work tree (bd init in a subdirectory
  # rewires the parent repository's hooks), and a failed status is not clean.
  top="$(git -C "$TARGET" rev-parse --show-toplevel 2>/dev/null || true)"
  here="$(cd "$TARGET" && pwd -P)"
  # A linked worktree (git worktree add) shares the main checkout's config and
  # hooks: bd init or bd config there writes the main checkout's store.
  linked=""
  if [ -n "$top" ]; then
    gd="$(git -C "$TARGET" rev-parse --path-format=absolute --git-dir 2>/dev/null || true)"
    cd_="$(git -C "$TARGET" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
    [ -n "$gd" ] && [ -n "$cd_" ] && [ "$gd" != "$cd_" ] && linked="$cd_"
  fi
  pending=""; status_ok=0; status_err=""
  if [ -n "$top" ] && [ "$top" = "$here" ] && [ -z "$linked" ]; then
    if pending="$(git -C "$TARGET" status --porcelain --untracked-files=all 2>/dev/null)"; then
      pending="${pending%%$'\n'*}"; status_ok=1
    else
      status_err="$(git -C "$TARGET" status 2>&1 >/dev/null | head -n 1 || true)"
    fi
  fi
  if [ -n "$linked" ]; then
    hp_warn "beads left alone: $TARGET is a linked worktree of the repository at $linked (its config and hooks are shared); initialise or configure beads from the main checkout"
  elif [ -f "$TARGET/.beads/metadata.json" ]; then
    hp_skip "beads already initialised (left as-is)"
  elif [ -z "$top" ]; then
    hp_warn "beads not initialised: $TARGET is not a Git work tree (bd init would create one and commit): run git init, commit, then re-run /mvp-plugin:adopt"
  elif [ "$top" != "$here" ]; then
    hp_warn "beads not initialised: $TARGET is inside the Git repository $top, not its root (bd init here would rewire that repository's hooks); initialise beads at the root yourself if you want it"
  elif [ "$status_ok" -eq 0 ]; then
    hp_warn "beads not initialised: git status fails in $TARGET ($status_err); resolve the Git error, then re-run /mvp-plugin:adopt"
  elif [ -n "$pending" ]; then
    hp_warn "beads not initialised: bd init commits, and the working tree has uncommitted changes it would sweep in (e.g. ${pending:3}). Review and commit them, then re-run /mvp-plugin:adopt"
  elif ( cd "$TARGET" && BD_NON_INTERACTIVE=1 bd init --non-interactive --skip-agents >/dev/null 2>&1 ); then
    hp_ok "bd init (note: bd made one commit of .beads/ + .gitignore; the harness laid below is left for you to review and commit)"
  else
    hp_warn "bd init failed — run 'bd init' in the repo manually"
  fi
  # Configure only a store that lives at the target, never a parent's or the
  # main checkout's.
  # A linked .beads/config.yaml belongs to whatever it points at: bd config
  # would write through it, so neither bd nor the installer touches it.
  if [ -z "$linked" ] && [ -f "$TARGET/.beads/metadata.json" ] && [ -L "$TARGET/.beads/config.yaml" ]; then
    hp_warn ".beads/config.yaml is a link; beads config left as-is (set export.auto and sync.remote there yourself)"
  elif [ -z "$linked" ] && [ -f "$TARGET/.beads/metadata.json" ]; then
    ( cd "$TARGET" && bd config set export.auto true >/dev/null 2>&1 ) || true
    url="$(git -C "$TARGET" remote get-url origin 2>/dev/null || true)"
    if [ -n "$url" ] && [ -f "$TARGET/.beads/config.yaml" ]; then
      if ensure_yaml_key "$TARGET/.beads/config.yaml" "sync.remote" "git+$url"; then hp_ok "beads sync.remote -> git+$url"; fi
    fi
  fi
else
  hp_warn "bd not found — install: npm i -g @beads/bd (≥ 1.1 — the SessionStart hook needs bd prime --hook-json), then re-run /mvp-plugin:adopt"
fi

# --- 1b. The installer's records into .repo-context/. ---------------------------
# Each legacy root .harness-<kind>.txt preflight accepted is renamed to
# .repo-context/harness-<kind>.txt, content unchanged, before any record is
# written, so every write below lands in .repo-context/. Kinds move one by one: a
# run stopped half-way leaves a mix that a re-run moves the rest of.
mkdir -p "$TARGET/.repo-context"
for k in ${MIGRATE[@]+"${MIGRATE[@]}"}; do
  mv "$TARGET/$(legacy_rel "$k")" "$TARGET/$(state_rel "$k")" \
    || hp_die "cannot move $(legacy_rel "$k") to $(state_rel "$k"); re-run once the cause is fixed"
  hp_ok "$(legacy_rel "$k") -> $(state_rel "$k")"; moved=$((moved+1))
done
STAMP="$TARGET/$(state_rel manifest)"; WIRING="$TARGET/$(state_rel wiring)"
RETIRED="$TARGET/$(state_rel retired)"; PENDING="$TARGET/$(state_rel pending)"

# --- 2. Legacy layout: overlay into .repo-context/, old Codex links removed. ----
# A file of the old .claude/project overlay moves only where .repo-context/ has no
# file of that name; otherwise both stay and the old one is reported.
if [ -d "$TARGET/.claude/project" ] && [ ! -L "$TARGET/.claude/project" ]; then
  mkdir -p "$TARGET/.repo-context"
  for e in "$TARGET/.claude/project"/* "$TARGET/.claude/project"/.[!.]*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    n="${e##*/}"
    case "$n" in
      harness-manifest.txt|harness-wiring.txt|harness-retired.txt|harness-pending.txt)
        hp_warn ".claude/project/$n skipped: reserved installer record name"
        continue ;;
    esac
    if [ -e "$TARGET/.repo-context/$n" ] || [ -L "$TARGET/.repo-context/$n" ]; then
      hp_warn ".claude/project/$n kept: .repo-context/$n already exists (merge them by hand)"
    else
      mv "$e" "$TARGET/.repo-context/$n"; moved=$((moved+1)); hp_ok ".claude/project/$n -> .repo-context/$n"
    fi
  done
  rmdir "$TARGET/.claude/project" 2>/dev/null || true
fi
# The old installer's Codex links, removed only when the target is exactly the one
# it wrote; anything else at those paths belongs to the repo.
for pair in ".codex/project|../.claude/project" ".codex/rules/core|../../.claude/rules/core" \
            ".codex/rules/python|../../.claude/rules/python"; do
  l="$TARGET/${pair%%|*}"
  if [ -L "$l" ] && [ "$(readlink "$l")" = "${pair##*|}" ]; then
    rm -f "$l"; hp_ok "${pair%%|*} (old link removed)"
  fi
done

# --- 3. Settings stub, then legacy .claude/skills/<n> into .agents/skills. -----
mkdir -p "$TARGET/.repo-context"
if [ ! -e "$SETTINGS" ]; then
  up="$(awk -F'\t' '$1=="upstream"{print $2; exit}' "$PLUGIN/publish-info.txt" 2>/dev/null || true)"
  {
    printf '# harness settings: <key><TAB><value>, one per line. Edited by you, never by update.\n'
    printf '# upstream: where this harness is published from. repo-owned: a unit of\n'
    printf '# .agents/skills that is this repo'"'"'s own (path relative to .agents/skills; / = folder).\n'
    [ -n "$up" ] && printf 'upstream\t%s\n' "$up"
  } > "$SETTINGS"
  [ -n "$up" ] || hp_warn "publish-info.txt names no upstream; $SETTINGS_REL has no upstream line"
  copied=$((copied+1))
fi
if [ "${#LEGACY[@]}" -gt 0 ]; then
  hp_read_repo_owned "$SETTINGS" || hp_die "cannot read $SETTINGS_REL"
  mkdir -p "$AS"
  # The reader accepts an unterminated last line; terminate it before appending.
  [ -s "$SETTINGS" ] && [ -n "$(tail -c1 "$SETTINGS")" ] && printf '\n' >> "$SETTINGS"
  for n in "${LEGACY[@]}"; do
    mv "$CS/$n" "$AS/$n"; moved=$((moved+1)); hp_ok ".claude/skills/$n -> .agents/skills/$n (repo-owned)"
    if ! hp_is_repo_owned "$n"; then
      suffix=""; [ -d "$AS/$n" ] && suffix="/"
      printf 'repo-owned\t%s%s\n' "$n" "$suffix" >> "$SETTINGS"
    fi
  done
fi

# --- 3b. Stage the settings merges before any payload file is written. ---------
# lib/merge-settings.py adds each template hook an event lacks (matched by its
# command, or by the hook script it runs) and each absent template key, keeping the
# repo's own entries, and prints a wiring row per addition. An entry already
# recorded in .repo-context/harness-wiring.txt but absent from the file was removed by the
# repo: it is kept removed and its row stays. Nothing is published here: a merge
# that fails stops the installer with no payload laid; section 3d publishes.
MERGE_STAGE="$(mktemp -d)" || hp_die "cannot create a temporary directory"
trap 'rm -rf -- "$MERGE_STAGE"' EXIT
MERGE_RELS=()
stage_merge() {  # stage_merge <repo-rel> <template-file>: <idx>.json (if anything is added) and <idx>.out
  local i="${#MERGE_RELS[@]}"
  python3 -B "$SCRIPT_DIR/lib/merge-settings.py" --stage "$MERGE_STAGE/$i.json" "$TARGET/$1" "$2" "$1" "$WIRING" > "$MERGE_STAGE/$i.out" \
    || hp_die "$1: merging the harness entries failed (see above); no harness file was laid and the stamp is not written: fix the cause and re-run"
  MERGE_RELS+=("$1")
}
# .claude/settings.json is outside the stamp (claude plugin install creates it
# before adopt runs), so it is always merged and a file the installer creates is
# recorded entry by entry. Antigravity's .agents/hooks.json is handled the same
# way, and both are staged and published before .codex/hooks.json so a failure
# publishing either one leaves .codex/hooks.json untouched for retry.
stage_merge .claude/settings.json "$TPL/claude/settings.json"
# A template without .agents/hooks.json (an older build) merges nothing. The
# template's file passed validation in the preflight.
if [ -f "$TPL/agents/hooks.json" ]; then stage_merge .agents/hooks.json "$TPL/agents/hooks.json"; fi
# .codex/hooks.json is three-way merged in section 4; it is merged by entry only
# when that keeps the repo's file (neither the template's bytes nor the stamp's)
# and the template changed since the stamp (or there is no stamp entry), so a hook
# the repo removed is not added back for nothing new, or when it is absent and the
# record has settings rows for it (section 4 then skips its verbatim copy).
# All three settings merges publish in section 3d before section 4 copies skills
# (so a publish failure never leaves unstamped new skills behind); harness-pending.txt
# persists the Codex copy decision across a failure between section 3d and section 8.
CH="$TARGET/.codex/hooks.json"
CODEX_COPY_ACTION=normal
CODEX_BASE="-"
CODEX_NEW="-"
if [ -f "$TPL/codex/hooks.json" ] && [ ! -L "$CH" ]; then
  ch_new="$(hp_hash "$TPL/codex/hooks.json")" && valid_sha64 "$ch_new" || hp_die ".codex/hooks.json: cannot hash template"
  ch_base="$(hp_base_hash codex/hooks.json)"
  CODEX_BASE="${ch_base:--}"; CODEX_NEW="$ch_new"
  pending_act=""
  if [ -n "$PENDING_CODEX_ROW" ] && [ -f "$CH" ]; then
    p_rel=""; p_act=""; p_base=""; p_new=""; p_hash=""
    IFS=$'\t' read -r p_rel p_act p_base p_new p_hash <<< "$PENDING_CODEX_ROW"
    ch_local="$(hp_hash "$CH")" && valid_sha64 "$ch_local" || hp_die ".codex/hooks.json: cannot hash local file"
    if [ "$p_rel" = codex/hooks.json ] && [ "$p_base" = "$CODEX_BASE" ] && [ "$p_hash" = "$ch_local" ] \
       && [ "$ch_local" != "$ch_new" ] && { [ -z "$ch_base" ] || [ "$ch_new" != "$ch_base" ]; }; then
      case "$p_act" in skip|conflict) pending_act="$p_act" ;; esac
    fi
  fi
  if [ -n "$pending_act" ]; then
    stage_merge .codex/hooks.json "$TPL/codex/hooks.json"
    CODEX_COPY_ACTION="$pending_act"
  elif [ ! -e "$CH" ]; then
    if wiring_has_settings .codex/hooks.json; then
      stage_merge .codex/hooks.json "$TPL/codex/hooks.json"
      CODEX_COPY_ACTION=skip
    fi
  elif [ -f "$CH" ]; then
    ch_local="$(hp_hash "$CH")" && valid_sha64 "$ch_local" || hp_die ".codex/hooks.json: cannot hash local file"
    if [ "$ch_local" != "$ch_new" ] && { [ -z "$ch_base" ] || { [ "$ch_new" != "$ch_base" ] && [ "$ch_local" != "$ch_base" ]; }; }; then
      stage_merge .codex/hooks.json "$TPL/codex/hooks.json"
      CODEX_COPY_ACTION=conflict
    fi
  fi
fi
# write_pending: atomically persist PENDING_CODEX_ROW and PENDING_SKILL_ROWS
# (or remove $PENDING when empty). Preflight refused unrecognized $PENDING.
write_pending() {
  if [ -z "$PENDING_CODEX_ROW" ] && [ -z "$PENDING_SKILL_ROWS" ]; then
    if [ -f "$PENDING" ] && [ ! -L "$PENDING" ]; then rm -f "$PENDING"; fi
    return 0
  fi
  local ptmp; ptmp="$(mktemp "$PENDING.XXXXXX")" || return 1
  if (
    printf '%s\n' "$PENDING_MAGIC" || exit 1
    if [ -n "$PENDING_CODEX_ROW" ]; then printf '%s\n' "$PENDING_CODEX_ROW" || exit 1; fi
    if [ -n "$PENDING_SKILL_ROWS" ]; then printf '%s' "$PENDING_SKILL_ROWS" || exit 1; fi
  ) > "$ptmp" && publish_tmp "$ptmp" "$PENDING"; then
    return 0
  fi
  rm -f "$ptmp"; return 1
}

# Three-way merge helper used for hook scripts (section 3c) and the remaining
# payload (section 4) so a repo's local edits are never silently overwritten:
# base = last-installed (stamp), local = what's in the repo now, new = the
# current template. A tombstoned unit is never laid.
copy_one() {
  local rel="$1"                              # dot-less path within template/ (agents/…, claude/…, codex/…)
  local src="$TPL/$rel"
  case "$rel" in agents/skills/*) hp_retired "${rel#agents/skills/}" && return 0 ;; esac
  local drel; drel="$(hp_to_dotted "$rel")"   # dotted path the adopted repo needs (.agents/…)
  local dst="$TARGET/$drel"
  if [ "$rel" = codex/hooks.json ]; then
    case "$CODEX_COPY_ACTION" in
      skip) return ;;
      conflict)
        # Pre-merge state (section 3b) had a local edit alongside a template
        # change: keep the merged file and offer the template beside it even if
        # the merge happened to restore the old stamp's bytes.
        cp -p "$src" "$dst.template-new"
        hp_warn "$drel (local edit kept; new version at ${drel}.template-new)"
        conflicts=$((conflicts+1))
        return ;;
    esac
  fi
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
    cp -p "$src" "$dst"; overwritten=$((overwritten+1)); return        # untouched locally -> update
  fi
  if [ -n "$base_hash" ] && [ "$new_hash" = "$base_hash" ]; then
    hp_skip "$drel (kept local edit; core unchanged)"; preserved=$((preserved+1)); return
  fi
  cp -p "$src" "$dst.template-new"                                     # local + core both changed
  hp_warn "$drel (local edit kept; new version at ${drel}.template-new)"
  conflicts=$((conflicts+1))
}

# --- 3c. Copy hook scripts before publishing settings merges. -----------------
# Settings merges (section 3d) publish hook commands pointing at these scripts:
# laying and marking them executable first ensures a partial failure during
# settings publication never leaves a live hook config pointing at missing or
# non-executable scripts, while keeping .agents/skills unwritten until after
# every settings merge commits (so a retry on fresh adopt never hits unstamped
# skill clashes).
while IFS= read -r -d '' src; do
  copy_one "${src#"$TPL"/}"
done < <(for d in claude/hooks codex/hooks agents/hooks; do
  [ -d "$TPL/$d" ] && find "$TPL/$d" -type f -print0; done)
# Hook scripts must stay executable (settings.json / hooks.json invoke them
# directly): the template's own, never a repo's other files in those folders.
while IFS= read -r -d '' src; do
  h="$TARGET/$(hp_to_dotted "${src#"$TPL"/}")"
  if [ -f "$h" ] && [ ! -L "$h" ]; then chmod +x "$h"; fi
done < <(for d in claude/hooks codex/hooks agents/hooks; do
  [ -d "$TPL/$d" ] && find "$TPL/$d" -type f \( -name '*.sh' -o -name '*.py' \) -print0; done)

# --- 3d. Publish the staged settings merges before copying payload skills. ----
# Each settings file and its wiring rows go in together (merge-settings.py
# --commit): if publication fails, it rolls back before a single skill is laid
# into .agents/skills, so a retry on a fresh adopt never hits unstamped clashes.
publish_merge() {  # publish_merge <idx>
  local rel="${MERGE_RELS[$1]}" out="$MERGE_STAGE/$1.out" line status="" added=0
  while IFS= read -r line; do
    case "$line" in
      status$'\t'*) status="${line#status$'\t'}" ;;
      row$'\t'settings-owner$'\t'*) ;;
      row$'\t'*) added=$((added+1)) ;;
      kept$'\t'*) line="${line#kept$'\t'}"; hp_skip "${line#*$'\t'} (removed by the repo; kept removed)" ;;
      note$'\t'*) hp_warn "$rel: ${line#note$'\t'}" ;;
    esac
  done < "$out"
  case "$status" in created|merged)
    local prev_codex_row="$PENDING_CODEX_ROW" wrote_pending=0
    if [ "$rel" = .codex/hooks.json ] && { [ "$CODEX_COPY_ACTION" = skip ] || [ "$CODEX_COPY_ACTION" = conflict ]; }; then
      local staged_hash
      staged_hash="$(hp_hash "$MERGE_STAGE/$1.json")" && valid_sha64 "$staged_hash" \
        || hp_die "$rel: cannot hash staged merge; nothing was published"
      valid_sha64 "$CODEX_NEW" || hp_die "$rel: invalid template digest; nothing was published"
      [ "$CODEX_BASE" = "-" ] || valid_sha64 "$CODEX_BASE" || hp_die "$rel: invalid stamp digest; nothing was published"
      PENDING_CODEX_ROW="codex/hooks.json	$CODEX_COPY_ACTION	$CODEX_BASE	$CODEX_NEW	$staged_hash"
      if write_pending; then
        wrote_pending=1
      else
        PENDING_CODEX_ROW="$prev_codex_row"
        hp_die "$rel: cannot write $PENDING; nothing was published"
      fi
    fi
    if ! python3 -B "$SCRIPT_DIR/lib/merge-settings.py" --commit "$MERGE_STAGE/$1.json" "$out" "$TARGET/$rel" "$WIRING"; then
      if [ "$wrote_pending" -eq 1 ]; then
        PENDING_CODEX_ROW="$prev_codex_row"
        write_pending || true
      fi
      hp_die "$rel: publishing the harness entries failed (see above); it and .repo-context/harness-wiring.txt are unchanged and the stamp is not written: fix the cause and re-run"
    fi ;;
  esac
  case "$status" in
    invalid) hp_warn "$rel: not a JSON object (or has duplicate members, NaN/Infinity or an overflowing number, or for .agents/hooks.json a malformed hook or a lone surrogate), left as is — repair it and re-run update, or merge the harness hooks and keys from the plugin template by hand" ;;
    created) hp_ok "$rel (hooks + keys)"; copied=$((copied+1)) ;;
    merged)  hp_ok "$rel: added $added harness entr$([ "$added" -eq 1 ] && echo y || echo ies) (recorded in .repo-context/harness-wiring.txt)"; overwritten=$((overwritten+1)) ;;
  esac
}
for ((i = 0; i < ${#MERGE_RELS[@]}; i++)); do publish_merge "$i"; done

# --- 4. Copy the remaining payload (skills, harness trees, root guides). ------
# Record newly added skills in .repo-context/harness-pending.txt before laying them so a
# failure before the manifest advances (section 8) never causes preflight on
# retry to misclassify installer-laid skills as repo-owned clashes.
new_skill_added=0
for d in "$TPL/agents/skills"/*/; do
  [ -d "$d" ] || continue
  n="${d%/}"; n="${n##*/}"
  hp_retired "$n" && continue
  [ -e "$AS/$n" ] || [ -L "$AS/$n" ] && continue
  stamped_skill "$n" && continue
  case "$n" in *$'\n'*|*$'\t'*|*/*|.|..) continue ;; esac
  if ! printf '%s' "$PENDING_SKILLS" | grep -qxF -- "$n"; then
    PENDING_SKILL_ROWS+="skill	$n	$NEW_MANIFEST_HASH"$'\n'
    PENDING_SKILLS+="$n"$'\n'
    new_skill_added=1
  fi
done
if [ "$new_skill_added" -eq 1 ]; then
  write_pending || hp_die "cannot write $PENDING"
fi
while IFS= read -r -d '' src; do
  copy_one "${src#"$TPL"/}"
done < <(find "$TPL" -type f ! -name harness-manifest.txt ! -path "$TPL/claude/settings.json" \
  ! -path "$TPL/agents/hooks.json" ! -path "$TPL/claude/hooks/*" \
  ! -path "$TPL/codex/hooks/*" ! -path "$TPL/agents/hooks/*" -print0)
# .claude/settings.json is merged as JSON (sections 3b and 3d), not copied:
# `claude plugin install --scope project` creates it with enabledPlugins BEFORE
# adopt runs, and a three-way file merge would treat that as a local edit and
# leave hooks unwired. .agents/hooks.json is merged the same way: the stamp
# cannot tell a file the repo owned before adopt from one the installer laid;
# its recorded entries can.

# --- 5. Stubs, each only when absent: structure now, facts filled by adopt. ----
write_stub() {
  local rel="$1" title="$2" dst="$TARGET/$1"
  [ -e "$dst" ] || [ -L "$dst" ] && { preserved=$((preserved+1)); return; }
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
  write_stub ".repo-context/${entry%%|*}" "${entry##*|}"
done
CSTYLE="$TARGET/.repo-context/coding-style.md"
if [ ! -e "$CSTYLE" ] && [ ! -L "$CSTYLE" ]; then
  cp "$SCRIPT_DIR/overrides/python/coding-style.md" "$CSTYLE"; copied=$((copied+1))
fi

# --- 6. Gitignore block and the repo-discoverable Codex marketplace. -----------
GI="$TARGET/.gitignore"; MARKER="# --- mvp-plugin (added by /mvp-plugin:adopt) ---"
# The delegation roster (.delegation/roster.toml) and optional councils
# (.delegation/councils.toml) are committed; their per-machine overrides and
# generated model lists are not. A repo whose block predates these lines keeps
# its block as it is: the marker alone decides, so it is never rewritten or
# duplicated.
GI_LINES=("$MARKER" "scratchpad/" "**/scratchpad/*" ".serena/" ".codebase-memory/"
  ".delegation/roster.local.toml" ".delegation/councils.local.toml" ".delegation/models/")
# Fingerprint: sha256 of the sorted-key, whitespace-free JSON of the value (the lines).
json_fp() { python3 -c 'import hashlib,json,sys; print(hashlib.sha256(json.dumps(sys.argv[1:],sort_keys=True,separators=(",",":")).encode()).hexdigest())' "$@"; }
GI_FP="$(json_fp "${GI_LINES[@]}")"
if grep -qxF "$MARKER" "$GI" 2>/dev/null; then
  hp_skip ".gitignore already has harness block"   # its wiring row, if any, was written when it was added
else
  { printf '\n'; printf '%s\n' "${GI_LINES[@]}"; } >> "$GI"
  wiring_set gitignore-block - "$GI_FP"
  hp_ok "appended harness block to .gitignore"
fi
MK="$TARGET/$MARKET"
mk_body() {
  cat <<'JSON'
{
  "name": "mvp-harness",
  "interface": { "displayName": "mvp-harness" },
  "plugins": [
    {
      "name": "mvp-plugin",
      "description": "adopt, update and doctor for the mvp-plugin harness: the curated skills live in the repo's .agents/skills.",
      "source": { "source": "git", "url": "https://github.com/MVPavan/mvp-harness.git", "subdir": "plugins/mvp-plugin" },
      "policy": { "installation": "AVAILABLE", "authentication": "ON_INSTALL" },
      "category": "Productivity"
    }
  ]
}
JSON
}
if [ -e "$MK" ] || [ -L "$MK" ]; then
  hp_skip "$MARKET exists (left as-is)"   # recorded only when the installer wrote it
else
  mkdir -p "$(dirname "$MK")"
  mk_body > "$MK"
  wiring_set created "$MARKET" "$(hp_hash "$MK")"
  hp_ok "wrote $MARKET (teammates: codex plugin add mvp-plugin@mvp-harness)"; copied=$((copied+1))
fi

# --- 7. Settings merges were staged and published in sections 3b and 3d. ------

# --- 8. Retire files removed from the template, then stamp the new manifest. ---
# A file dropped from the payload should not linger in the adopted repo — but only
# delete it if it is unmodified (local hash == old base); otherwise keep it + warn,
# so a repo's own work is never destroyed. Tombstoned units are left alone. Stamp
# last so all three-way reads above saw the OLD base.
# linked_on_way <dotted-rel>: a component of it (the leaf too) is a link.
linked_on_way() {
  local acc="" part rest="$1"
  while [ -n "$rest" ]; do
    case "$rest" in */*) part="${rest%%/*}"; rest="${rest#*/}" ;; *) part="$rest"; rest="" ;; esac
    acc="${acc:+$acc/}$part"
    [ -L "$TARGET/$acc" ] && return 0
  done
  return 1
}
RETAINED_LOADED=0; RETAINED_HOOKS=""
if [ -f "$STAMP" ] && [ -f "$NEW_MANIFEST" ]; then
  while IFS=$'\t' read -r orel ohash; do
    case "$orel" in ''|'#'*) continue ;; esac
    if unsafe_rel "$orel"; then hp_warn "manifest path skipped (unsafe: $orel)"; continue; fi  # no escape from $TARGET
    case "$orel" in agents/skills/*) hp_retired "${orel#agents/skills/}" && continue ;; esac
    odrel="$(hp_to_dotted "$orel")"
    hp_is_user_owned "$odrel" && continue                    # never retire a user-owned file
    awk -F'\t' -v k="$orel" '$1==k{f=1} END{exit !f}' "$NEW_MANIFEST" && continue
    odst="$TARGET/$odrel"
    # Merged files are never retired: bytes equal to the stamp do not make them
    # the installer's, and every entry in them may be the repo's own.
    case "$orel" in claude/settings.json|agents/hooks.json)
      [ ! -e "$odst" ] || hp_warn "$odrel (no longer part of the harness; it is a merged file, left in place with its entries)"
      continue ;;
    esac
    if linked_on_way "$odrel"; then
      hp_warn "$odrel (removed from harness, but it is or lies under a link — left in place)"; continue
    fi
    [ -e "$odst" ] || continue
    if [ ! -f "$odst" ]; then
      hp_warn "$odrel (removed from harness, but it is not a regular file — left in place)"; continue
    fi
    if [ "$(hp_hash "$odst")" = "$ohash" ]; then
      case "$odrel" in
        .agents/hooks/*|.claude/hooks/*|.codex/hooks/*)
          if [ "$RETAINED_LOADED" -eq 0 ]; then
            RETAINED_HOOKS="$(python3 -B "$SCRIPT_DIR/lib/remove-harness.py" --retained-hooks "$TARGET" "$NEW_MANIFEST" </dev/null)" \
              || RETAINED_HOOKS="-unknown-"
            RETAINED_LOADED=1
          fi
          if [ "$RETAINED_HOOKS" = "-unknown-" ] || printf '%s\n' "$RETAINED_HOOKS" | grep -qxF -- "$odrel"; then
            hp_warn "$odrel (removed from harness but still called by a retained hook config — left in place)"; continue
          fi ;;
      esac
      rm -f "$odst"; retired=$((retired+1)); hp_ok "$odrel (retired; removed from harness)"
      # A retired settings file takes its entry rows along: they described its
      # bytes, and left behind they would keep a later release's entries out.
      [ "$orel" != codex/hooks.json ] || wiring_drop_settings "$odrel"
      # Drop directories the retirement emptied (rmdir never removes a non-empty one).
      d="$(dirname "$odst")"
      while [ "$d" != "$TARGET" ] && rmdir "$d" 2>/dev/null; do d="$(dirname "$d")"; done
    else
      hp_warn "$odrel (removed from harness but locally modified — left in place)"
    fi
  done < "$STAMP"
fi
stmp="$(mktemp "$STAMP.XXXXXX")" || hp_die "cannot stage $STAMP"
if cp -p "$NEW_MANIFEST" "$stmp" && publish_tmp "$stmp" "$STAMP"; then
  if [ -f "$PENDING" ] && [ ! -L "$PENDING" ]; then rm -f "$PENDING"; fi
else
  rm -f "$stmp"
  hp_die "cannot update $STAMP; .repo-context/harness-manifest.txt is unchanged and pending state is preserved for retry"
fi
# Write the routes.md stub only after $STAMP advances, so an interrupted fresh
# adopt never leaves an extra untracked file inside .agents/skills/mvp-mode/.
if [ -d "$AS/mvp-mode" ] && [ ! -e "$TARGET/$ROUTES" ] && [ ! -L "$TARGET/$ROUTES" ]; then
  {
    printf '# Routes\n\n'
    printf 'This repository'"'"'s own routes for mvp-mode, read with its SKILL.md. Route lines use\n'
    printf 'the router'"'"'s formats. A forked unit adds one line of the form\n'
    printf '`- Replaces `<old unit or path>` with `<new unit or path>` (baseline <sha256>)`.\n'
    printf 'update never changes this file.\n'
  } > "$TARGET/$ROUTES"
  copied=$((copied+1))
fi

# --- 9. Claude view of .agents/skills, per skill-layout.txt. -------------------
mkdir -p "$AS"
if [ "$LAYOUT" = dir ]; then
  if [ -d "$CS" ] && [ ! -L "$CS" ]; then
    # Only per-skill view links can remain here (preflight moved everything else).
    for e in "$CS"/* "$CS"/.[!.]*; do
      [ -L "$e" ] || continue
      rm -f "$e"; wiring_drop link ".claude/skills/${e##*/}"
    done
    rmdir "$CS"
  fi
  if [ ! -L "$CS" ]; then
    mkdir -p "$TARGET/.claude"; ln -s "$DIR_LINK" "$CS"; hp_ok ".claude/skills -> $DIR_LINK"
    wiring_set link .claude/skills "$DIR_LINK"
  fi
else
  if [ -L "$CS" ]; then rm -f "$CS"; wiring_drop link .claude/skills; fi
  mkdir -p "$CS"
  for e in "$CS"/* "$CS"/.[!.]*; do            # stale view links (their skill was retired)
    [ -L "$e" ] && [ ! -e "$e" ] && [ "$(readlink "$e")" = "$(view_link "${e##*/}")" ] || continue
    rm -f "$e"; wiring_drop link ".claude/skills/${e##*/}"
  done
  for e in "$AS"/*/; do
    [ -d "$e" ] || continue
    n="${e%/}"; n="${n##*/}"
    [ -L "$CS/$n" ] && continue
    ln -s "$(view_link "$n")" "$CS/$n"; wiring_set link ".claude/skills/$n" "$(view_link "$n")"
  done
fi

# --- 10. Summary. ---------------------------------------------------------------
printf '#### install-harness done: %s new, %s core updated, %s preserved/kept, %s conflicts, %s retired, %s moved\n' "$copied" "$overwritten" "$preserved" "$conflicts" "$retired" "$moved"
if [ "$conflicts" -gt 0 ]; then
  printf 'NOTE: %s file(s) changed BOTH locally and upstream — your version was kept; review the *.template-new copies.\n' "$conflicts"
fi
printf 'NEXT: fill the project overlay (.repo-context/*) from repo reality: the adopt skill fills it (references/fill-overlay.md).\n'
