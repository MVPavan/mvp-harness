#!/usr/bin/env bash
# acceptance.sh — release acceptance for a candidate plugin tree (model B).
#
#   acceptance.sh --plugin <candidate> [--release-b <dir>] [--legacy <dir>]
#                 [--workshop <dir>] [--reproducers <dir>] [--live]
#
#   --plugin <dir>     the candidate plugin (a published plugins/mvp-plugin tree).
#                      Its tree digest is printed first: the Git tree id the candidate
#                      has when committed where it sits. Inside a Git checkout it is
#                      computed from that checkout's HEAD plus the candidate's working
#                      files, under the checkout's own ignore and attribute rules, so
#                      tracked files count even when an ignore rule matches them; a
#                      standalone candidate is hashed on its own (its .gitignore
#                      applies). The caller's working directory never matters.
#   --release-b <dir>  optional: a release B made by make-release-b.sh from this
#                      candidate. Fresh-B mode always derives B from the candidate
#                      itself; a given B must match that derivative byte for byte and
#                      mode for mode, else the run fails.
#   --legacy <dir>     legacy mode: a pre-model-B release, e.g.
#                      git -C mvp-harness archive 196a3ce plugins/mvp-plugin | tar -x -C <x>
#                      then --legacy <x>/plugins/mvp-plugin. Without it only fresh-B
#                      runs; with it only legacy runs, unless --release-b is given too.
#   --workshop <dir>   the workshop checkout holding tests/mirror/test_mirror_hook.py
#                      (default: the superproject of this script's repository). The
#                      mirror checks run that test with BEAD_MIRROR_HOOK_ROOT=<fixture>;
#                      with no workshop found they FAIL, never skip.
#   --live             not run here: the provider-CLI runs (the U2 discovery lab and one
#                      playbook, skill and principle per provider) are a separate,
#                      owner-run step. Given, the script says so and exits 2 without
#                      running anything, so a deterministic run is never taken for a
#                      live one.
#
# Fresh-B: adopt the candidate in a clean fixture; the installed stamp is the
# candidate manifest; root-only units absent; skill pointers resolve
# (--pointers-only); every hook command runs an executable fixture script; the
# mirror check; customise the adopt-laid overlay file, routes.md and one shipped
# file; update to B: B's change to the untouched file lands, the edited file is kept
# with its .template-new, overlay and routes.md are unchanged, update commits
# nothing, the stamp is B's manifest; the mirror check; doctor exits 0, warns about
# no wiring and lists only the edited file as differing from the stamp.
# Legacy: install the legacy release with its own installer; assert its hook
# inventory and parsed settings (no mirror); fill .claude/project/repo-map.md, edit
# one .claude/rules/core file, add a user settings key; update with the candidate;
# assert the stamp, the payload and its size, the Claude view, the overlay move, the
# retirements and the byte-identical kept edit, the removed .codex links, the mirror
# files, the legacy .claude/settings.json entries and user key beside the merged guard
# and mirror entries (exact command and matcher; .codex/hooks.json is a stamped copy,
# replaced by the candidate's), every hook command's script; doctor exits 0 bar that
# edit and warns about no wiring; the mirror check.
#
# Writes only inside a mode-700 mktemp directory: every child runs with HOME, the
# XDG directories, TMPDIR and Git's global config inside it, and inherited Git
# repository selectors cleared. Removed on success, kept (and named) on failure.
# Needs git, bd, python3 (PyYAML for doctor's pointer check).
# Exit 0: every check passed; 1: a check failed; 2: usage or --live.
set -u
# Inherited Git selectors and config overrides would redirect fixture Git writes.
for v in GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
         GIT_COMMON_DIR GIT_NAMESPACE GIT_CEILING_DIRECTORIES GIT_CONFIG GIT_CONFIG_GLOBAL \
         GIT_CONFIG_SYSTEM GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_PREFIX; do unset "$v"; done
while IFS= read -r v; do unset "$v"; done < <(compgen -e | grep -E '^GIT_CONFIG_(KEY|VALUE)_[0-9]+$')
export GIT_CONFIG_NOSYSTEM=1
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
usage() { printf 'usage: acceptance.sh --plugin <candidate> [--release-b <dir>] [--legacy <dir>] [--workshop <dir>] [--reproducers <dir>] [--live]\n' >&2; exit 2; }
absdir() { (cd "$1" 2>/dev/null && pwd); }

CAND=""; RELB=""; LEGACY=""; WS=""; REPROS=""; LIVE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --plugin)      [ $# -ge 2 ] || usage; CAND="$2"; shift ;;
    --release-b)   [ $# -ge 2 ] || usage; RELB="$2"; shift ;;
    --legacy)      [ $# -ge 2 ] || usage; LEGACY="$2"; shift ;;
    --workshop)    [ $# -ge 2 ] || usage; WS="$(absdir "$2")" || WS="$2"; shift ;;
    --reproducers) [ $# -ge 2 ] || usage; REPROS="$(absdir "$2")" || REPROS="$2"; shift ;;
    --live)        LIVE=1 ;;
    *) usage ;;
  esac
  shift
done
if [ "$LIVE" -eq 1 ]; then
  printf 'acceptance: --live is not run by this script: the provider-CLI runs (U2 lab, one playbook, skill and principle per provider) are a separate owner-run step. Nothing was checked.\n' >&2
  exit 2
fi
[ -n "$CAND" ] || usage
[ -f "$CAND/scripts/install-harness.sh" ] && [ -f "$CAND/template/harness-manifest.txt" ] \
  || { printf 'acceptance: %s is not a published plugin tree\n' "$CAND" >&2; exit 2; }
CAND="$(absdir "$CAND")"
[ -z "$RELB" ] || { [ -d "$RELB" ] || { printf 'acceptance: %s is not a directory\n' "$RELB" >&2; exit 2; }; RELB="$(absdir "$RELB")"; }
[ -z "$LEGACY" ] || { [ -f "$LEGACY/scripts/install-harness.sh" ] || { printf 'acceptance: %s has no scripts/install-harness.sh\n' "$LEGACY" >&2; exit 2; }; LEGACY="$(absdir "$LEGACY")"; }

RUN_FRESH=0; RUN_LEGACY=0
if [ -n "$LEGACY" ]; then RUN_LEGACY=1; [ -n "$RELB" ] && RUN_FRESH=1; else RUN_FRESH=1; fi

WORK="$(mktemp -d)" && [ -n "$WORK" ] && [ -d "$WORK" ] && chmod 700 "$WORK" \
  || { printf 'acceptance: cannot create the work directory (mktemp -d)\n' >&2; exit 1; }
mkdir -p "$WORK/home" "$WORK/tmp" "$WORK/xdg/config" "$WORK/xdg/cache" "$WORK/xdg/data" "$WORK/xdg/state" \
  && printf '[user]\n\tname = acceptance\n\temail = acceptance@example.com\n' > "$WORK/gitconfig" \
  || { printf 'acceptance: cannot lay the work directory %s\n' "$WORK" >&2; exit 1; }
export HOME="$WORK/home" TMPDIR="$WORK/tmp" GIT_CONFIG_GLOBAL="$WORK/gitconfig" \
  XDG_CONFIG_HOME="$WORK/xdg/config" XDG_CACHE_HOME="$WORK/xdg/cache" \
  XDG_DATA_HOME="$WORK/xdg/data" XDG_STATE_HOME="$WORK/xdg/state"
export BD_NON_INTERACTIVE=1 PYTHONDONTWRITEBYTECODE=1

if [ -z "$WS" ]; then WS="$(git -C "$SCRIPT_DIR" rev-parse --show-superproject-working-tree 2>/dev/null)"; fi
[ -n "$WS" ] && [ -f "$WS/tests/mirror/test_mirror_hook.py" ] || WS=""
PY="python3"; [ -n "$WS" ] && [ -x "$WS/.venv/bin/python" ] && PY="$WS/.venv/bin/python"

pass=0; fail=0; PYN=0
ok(){ printf '  PASS  %s\n' "$1"; pass=$((pass+1)); }
no(){ printf '  FAIL  %s\n' "$1"; fail=$((fail+1)); }
chk(){ if eval "$2"; then ok "$1"; else no "$1"; return 1; fi; }
hdr(){ printf '\n== %s ==\n' "$1"; }
sha(){ local o; o="$(sha256sum < "$1")" || return 1; printf '%s' "${o%% *}"; }
dotted(){ case "${1%%/*}" in agents|claude|codex|beads) printf '.%s' "$1" ;; *) printf '%s' "$1" ;; esac; }
stamp_set(){ grep -v '^#' "$1" | cut -f1 | grep . | LC_ALL=C sort; }

# The candidate's Git tree id where it sits (see --plugin above).
tree_digest() {
  local root="$1" g="$WORK/digest" top="" prefix="" common
  mkdir -p "$g/objects" || return 1
  top="$(git -C "$root" rev-parse --show-toplevel 2>/dev/null)" || top=""
  if [ -n "$top" ]; then
    prefix="$(git -C "$root" rev-parse --show-prefix)" || return 1
    # A candidate the checkout neither tracks nor admits (an ignored copy) stands alone.
    if [ -n "$prefix" ] && [ -z "$(git -C "$top" ls-files -- ":(literal)$prefix" | head -n1)" ] \
       && git -C "$top" check-ignore -q --no-index -- "${prefix%/}"; then top=""; fi
  fi
  if [ -n "$top" ]; then
    common="$(git -C "$top" rev-parse --path-format=absolute --git-common-dir)" || return 1
    printf 'candidate-tree-from\tcheckout %s path %s\n' "$top" "${prefix:-.}" >&2
    # Objects go to the work directory; the checkout's are read as an alternate.
    gd(){ GIT_INDEX_FILE="$g/index" GIT_OBJECT_DIRECTORY="$g/objects" GIT_ALTERNATE_OBJECT_DIRECTORIES="$common/objects" \
          git -C "$top" -c gc.auto=0 -c maintenance.auto=false -c core.fsmonitor=false "$@"; }
    if git -C "$top" rev-parse -q --verify 'HEAD^{tree}' >/dev/null; then gd read-tree HEAD; else gd read-tree --empty; fi || return 1
    if [ -n "$prefix" ]; then
      gd add -A -- ":(literal)$prefix" >/dev/null 2>&1 && gd write-tree --prefix="$prefix"
    else
      gd add -A -- :/ >/dev/null 2>&1 && gd write-tree
    fi
  else
    printf 'candidate-tree-from\tstandalone %s\n' "$root" >&2
    git init -q --bare "$g/bare" \
      && GIT_DIR="$g/bare" GIT_WORK_TREE="$root" GIT_INDEX_FILE="$g/index" git -C "$root" add -A -- :/ >/dev/null 2>&1 \
      && GIT_DIR="$g/bare" GIT_INDEX_FILE="$g/index" git write-tree
  fi
}
mkfix() {  # mkfix <dir>: a fresh repo with an origin and one commit; status is the setup's
  mkdir -p "$1" && git -C "$1" init -q && git -C "$1" remote add origin https://github.com/example/acceptance.git \
    && printf '# acceptance fixture\n' > "$1/README.md" && git -C "$1" add README.md && git -C "$1" commit -qm init
}
commit_all() { git -C "$1" add -A && git -C "$1" commit -qm "$2"; }
install() {  # install <plugin> <fixture> <log> [--update]
  local p="$1" f="$2" log="$3"; shift 3
  CLAUDE_PLUGIN_ROOT="$p" CLAUDE_PROJECT_DIR="$f" bash "$p/scripts/install-harness.sh" "$@" >"$log" 2>&1
}
doctor() {  # doctor <plugin> <fixture> <log>; HOME is a clean directory
  local h; h="$(mktemp -d "$WORK/home.XXXXXX")" || return 9
  HOME="$h" CLAUDE_PLUGIN_ROOT="$1" CLAUDE_PROJECT_DIR="$2" bash "$1/scripts/doctor.sh" >"$3" 2>&1
}
edited_set() { sed -n 's/^  WARN  edited: \([^ ]*\) .*/\1/p' "$1" | LC_ALL=C sort | tr '\n' ' '; }
mirror_check() {  # mirror_check <label> <fixture>
  local log="$WORK/mirror-$PYN.log" rc bt
  PYN=$((PYN+1)); bt="$WORK/pytest-$PYN"
  if [ -z "$WS" ]; then no "mirror ($1): no workshop with tests/mirror/test_mirror_hook.py (give --workshop)"; return; fi
  (cd "$WS" && BEAD_MIRROR_HOOK_ROOT="$2" "$PY" -m pytest -q -p no:cacheprovider --basetemp "$bt" \
     tests/mirror/test_mirror_hook.py -k not_opted_in) >"$log" 2>&1; rc=$?
  chk "mirror ($1): the installed launchers run bead-mirror.py session, silent, nothing created (2 passed)" \
    '[ "$rc" -eq 0 ] && grep -qE "^2 passed" "$log"'
}
# The skills the payload ships: top-level directories under <tpl>/agents/skills with a SKILL.md.
payload_skills() { (cd "$1/agents/skills" && for d in */; do [ -f "$d/SKILL.md" ] && printf '%s\n' "${d%/}"; done) | LC_ALL=C sort; }
installed_skills() { (cd "$1/.agents/skills" 2>/dev/null && for d in */; do [ -f "$d/SKILL.md" ] && printf '%s\n' "${d%/}"; done) | LC_ALL=C sort; }
view_ok() {  # view_ok <plugin> <fixture>: the Claude view is the one skill-layout.txt names
  local layout n
  layout="$(grep -v '^[[:space:]]*\(#\|$\)' "$1/scripts/skill-layout.txt" | head -n1 | tr -d '[:space:]')"
  case "$layout" in
    dir) [ -L "$2/.claude/skills" ] && [ "$(readlink "$2/.claude/skills")" = ../.agents/skills ] ;;
    per-skill)
      [ -d "$2/.claude/skills" ] && [ ! -L "$2/.claude/skills" ] || return 1
      while IFS= read -r n; do [ "$(readlink "$2/.claude/skills/$n")" = "../../.agents/skills/$n" ] || return 1; done < <(payload_skills "$1/template") ;;
    *) return 1 ;;
  esac
}
payload_ok() {  # payload_ok <plugin> <fixture> [<skip-path>]: every agents/skills stamp entry present, same bytes
  local p h
  while IFS=$'\t' read -r p h; do
    case "$p" in agents/skills/*) ;; *) continue ;; esac
    [ "$p" = "${3:-}" ] && continue
    [ -f "$2/.$p" ] && [ "$(sha "$2/.$p")" = "$h" ] || { printf 'payload mismatch: .%s\n' "$p" >&2; return 1; }
  done < "$1/template/harness-manifest.txt"
}
# inside_file <root> <rel>: <root>/<rel> is a regular file and no component of <rel> is a link.
inside_file() {
  local cur="$1" c parts
  IFS=/ read -ra parts <<< "$2"
  for c in "${parts[@]}"; do cur="$cur/$c"; [ -L "$cur" ] && return 1; done
  [ -f "$cur" ]
}
# safe_rel <path>: relative, no empty, `.` or `..` component.
safe_rel() {
  local c parts
  case "$1" in ""|/*) return 1 ;; esac
  IFS=/ read -ra parts <<< "$1"
  for c in "${parts[@]}"; do case "$c" in ""|.|..) return 1 ;; esac; done
  case "$1" in */) return 1 ;; esac
}
# Same files, bytes, link targets and modes.
same_tree() {
  diff -r --no-dereference -q "$1" "$2" >/dev/null 2>&1 \
    && [ "$(cd "$1" && find . -printf '%P\t%y\t%m\n' | LC_ALL=C sort)" = "$(cd "$2" && find . -printf '%P\t%y\t%m\n' | LC_ALL=C sort)" ]
}
# hooks_ok <plugin> <fixture> <log> [legacy]: every hook command in both settings files
# runs a script (merge-settings.py's script_runs) that is an executable regular file in
# the fixture; with `legacy`, the guard and mirror entries are exact.
hooks_ok() {
  python3 -B - "$2" "$1/scripts/lib/merge-settings.py" "${4:-}" >"$3" 2>&1 <<'PY'
import importlib.util, json, os, sys
from pathlib import Path
root, mode = Path(sys.argv[1]), sys.argv[3]
spec = importlib.util.spec_from_file_location("merge_settings", sys.argv[2])
ms = importlib.util.module_from_spec(spec); spec.loader.exec_module(ms)
bad = []
def inside(rel):
    cur = root
    for c in rel.split("/"):
        cur = cur / c
        if cur.is_symlink():
            return False
    return cur.is_file()
docs = {}
for label in (".claude/settings.json", ".codex/hooks.json"):
    p = root / label
    if not inside(label):
        bad.append(f"{label}: absent, or not a regular file inside the fixture"); continue
    docs[label] = doc = json.loads(p.read_text())
    n = 0
    for event, groups in doc.get("hooks", {}).items():
        for g in groups:
            for h in g.get("hooks", []):
                n += 1
                cmd = h.get("command") if isinstance(h, dict) else None
                if not (isinstance(h, dict) and h.get("type") == "command" and isinstance(cmd, str)):
                    bad.append(f"{label} {event}: not a command hook: {h!r}"); continue
                refs = ms.script_runs(cmd)
                if not refs:
                    bad.append(f"{label} {event}: {cmd!r} runs no hook script in the fixture")
                for r in sorted(refs):
                    if not inside(r):
                        bad.append(f"{label} {event}: {cmd!r} runs {r}, not a regular file inside the fixture")
                    elif not os.access(root / r, os.X_OK):
                        bad.append(f"{label} {event}: {cmd!r} runs {r}, not executable")
    if n == 0:
        bad.append(f"{label}: no hook commands")
if mode == "legacy" and ".claude/settings.json" in docs:
    hooks = docs[".claude/settings.json"].get("hooks", {})
    want = (("PreToolUse", "Edit|Write|MultiEdit|NotebookEdit", '"$CLAUDE_PROJECT_DIR"/.claude/hooks/autopilot-branch-guard.sh'),
            ("SessionStart", "", '"$CLAUDE_PROJECT_DIR"/.claude/hooks/bead-mirror-session.sh'))
    for event, matcher, cmd in want:
        found = [g for g in hooks.get(event, []) if g.get("matcher") == matcher
                 and {"type": "command", "command": cmd} in g.get("hooks", [])]
        if len(found) != 1:
            bad.append(f".claude/settings.json {event}: want exactly one group with matcher {matcher!r} "
                       f"running {cmd!r}, found {len(found)}")
for b in bad:
    print(b)
sys.exit(1 if bad else 0)
PY
}

printf '#### acceptance: candidate %s\n' "$CAND"
digest="$(tree_digest "$CAND")" && [ -n "$digest" ] || { printf 'acceptance: cannot compute the tree digest (work directory %s)\n' "$WORK" >&2; exit 1; }
printf 'candidate-tree\t%s\n' "$digest"
sed -n 's/^\(plugin-version\|source-commit\|payload-skills\)\t/candidate-\1\t/p' "$CAND/publish-info.txt" 2>/dev/null

hdr "the candidate's inventory"
WANT_SKILLS="$(payload_skills "$CAND/template" | wc -l | tr -d ' ')"
INV_PUB="$(sed -n 's/^payload-skills\t//p' "$CAND/publish-info.txt" 2>/dev/null)"
MAN_SKILLS="$(cut -f1 "$CAND/template/harness-manifest.txt" | sed -n 's|^agents/skills/\([^/]*\)/SKILL\.md$|\1|p' | LC_ALL=C sort)"
chk "publish-info.txt, the manifest and the template each list the same skills ($INV_PUB / $(printf '%s\n' "$MAN_SKILLS" | grep -c .) / $WANT_SKILLS)" \
  '[ -n "$INV_PUB" ] && [ "$INV_PUB" = "$WANT_SKILLS" ] && [ "$MAN_SKILLS" = "$(payload_skills "$CAND/template")" ]'

fresh_mode() {
  local F="$WORK/fresh" RB="$WORK/release-b" rc SH ED SHR EDR ROUTES OVL s_ovl s_routes s_ed n_commits rootonly
  hdr "fresh-B: derive release B from the candidate"
  bash "$SCRIPT_DIR/make-release-b.sh" "$CAND" "$RB" >"$WORK/make-release-b.log" 2>&1; rc=$?
  chk "make-release-b.sh derived B from the candidate" '[ "$rc" -eq 0 ]' || { sed 's/^/        /' "$WORK/make-release-b.log"; return; }
  if [ -n "$RELB" ]; then
    chk "the given release B ($RELB) matches the one derived from this candidate (files, bytes, modes)" 'same_tree "$RELB" "$RB"' \
      || { no "release B was not derived from this candidate: stopping fresh-B"; return; }
  fi
  SH="$(sed -n 's/^shipped\t//p' "$RB/release-b.txt")"; ED="$(sed -n 's/^edited\t//p' "$RB/release-b.txt")"
  chk "release B names two distinct, safe relative paths, both in the candidate manifest, both changed from A ($SH, $ED)" \
    '[ "$(grep -c . "$RB/release-b.txt")" -eq 2 ] && [ "$(printf "%s\n" "$SH" | grep -c .)" -eq 1 ] && [ "$(printf "%s\n" "$ED" | grep -c .)" -eq 1 ] \
     && safe_rel "$SH" && safe_rel "$ED" && [ "$SH" != "$ED" ] \
     && stamp_set "$CAND/template/harness-manifest.txt" | grep -qxF -- "$SH" && stamp_set "$CAND/template/harness-manifest.txt" | grep -qxF -- "$ED" \
     && inside_file "$CAND/template" "$SH" && inside_file "$CAND/template" "$ED" && inside_file "$RB/template" "$SH" && inside_file "$RB/template" "$ED" \
     && ! cmp -s "$CAND/template/$SH" "$RB/template/$SH" && ! cmp -s "$CAND/template/$ED" "$RB/template/$ED"' \
    || { no "release B metadata is unusable: stopping fresh-B"; return; }
  SHR="$(dotted "$SH")"; EDR="$(dotted "$ED")"

  hdr "fresh-B: adopt the candidate"
  chk "fixture created and committed" 'mkfix "$F" >"$WORK/fresh-mkfix.log" 2>&1' || { sed 's/^/        /' "$WORK/fresh-mkfix.log"; return; }
  install "$CAND" "$F" "$WORK/fresh-adopt.log"; rc=$?
  chk "adopt exit 0" '[ "$rc" -eq 0 ]' || return
  chk "adopt committed in the fixture" 'commit_all "$F" adopt >"$WORK/fresh-commit.log" 2>&1' || return
  chk "no .harness-*.txt record in the repository root" '[ -z "$(cd "$F" && ls -A | grep "^\.harness-")" ]'
  chk "the installed stamp lists exactly the candidate manifest's paths" \
    '[ -f "$F/.repo-context/harness-manifest.txt" ] && [ "$(stamp_set "$F/.repo-context/harness-manifest.txt")" = "$(stamp_set "$CAND/template/harness-manifest.txt")" ]'
  chk "the payload's $WANT_SKILLS skills laid (publish-info: $INV_PUB), in the Claude view per skill-layout.txt" \
    '[ "$(installed_skills "$F" | wc -l | tr -d " ")" = "$INV_PUB" ] && [ "$(payload_skills "$CAND/template")" = "$(installed_skills "$F")" ] && view_ok "$CAND" "$F"'
  rootonly="$(find "$F/.agents" "$F/.claude" "$F/.codex" \( -name 'harness-*' -o -name in-progress -o -name 'skill-curation*' -o -name 'harness-staleness-nudge*' \) -print 2>/dev/null)"
  chk "root-only units absent (harness-*, in-progress, skill-curation*, harness-staleness-nudge)" \
    '[ -z "$rootonly" ] && ! cut -f1 "$F/.repo-context/harness-manifest.txt" | grep -qE "(^|/)(harness-[^/]*|in-progress|skill-curation[^/]*)(/|$)"'
  [ -z "$rootonly" ] || printf '        found: %s\n' $rootonly
  python3 "$CAND/scripts/skill-catalog.py" --root "$F" --skills-dir "$F/.agents/skills" --pointers-only --contained >"$WORK/fresh-pointers.log" 2>&1; rc=$?
  chk "skill pointers resolve (skill-catalog.py --pointers-only --contained)" '[ "$rc" -eq 0 ]'
  chk "every hook command runs an executable script inside the fixture" 'hooks_ok "$CAND" "$F" "$WORK/fresh-hooks.log"' \
    || sed 's/^/        /' "$WORK/fresh-hooks.log"
  mirror_check "fresh-B after adopt" "$F"

  hdr "fresh-B: customise, then update to release B"
  ROUTES="$F/.agents/skills/mvp-mode/routes.md"; OVL="$F/.repo-context/brief.md"
  chk "the adopt laid the overlay file, routes.md and both release-B files as regular files in the fixture" \
    'inside_file "$F" .repo-context/brief.md && inside_file "$F" .agents/skills/mvp-mode/routes.md && inside_file "$F" "$EDR" && inside_file "$F" "$SHR"' \
    || { no "nothing to customise: stopping fresh-B"; return; }
  chk "customised: a line appended to each, fingerprints taken, committed" \
    'printf "\nAcceptance fixture: a project brief line the update must keep.\n" >> "$OVL" \
     && printf -- "- \`playbooks/bug-fix.md\`: an acceptance-fixture route line the update must keep.\n" >> "$ROUTES" \
     && printf "\nLOCAL-EDIT: the fixture edited this shipped file.\n" >> "$F/$EDR" \
     && [ "$(tail -n1 "$OVL")" = "Acceptance fixture: a project brief line the update must keep." ] \
     && [ "$(tail -n1 "$F/$EDR")" = "LOCAL-EDIT: the fixture edited this shipped file." ] \
     && grep -qF "acceptance-fixture route line" "$ROUTES" \
     && s_ovl="$(sha "$OVL")" && s_routes="$(sha "$ROUTES")" && s_ed="$(sha "$F/$EDR")" \
     && [ "${#s_ovl}" -eq 64 ] && [ "${#s_routes}" -eq 64 ] && [ "${#s_ed}" -eq 64 ] \
     && commit_all "$F" customise >"$WORK/fresh-commit2.log" 2>&1 && n_commits="$(git -C "$F" rev-list --count HEAD)"' \
    || { no "customisation failed: stopping fresh-B"; return; }
  install "$RB" "$F" "$WORK/fresh-update.log" --update; rc=$?
  chk "update to B: exit 0" '[ "$rc" -eq 0 ]'
  chk "the installed stamp lists exactly B's manifest paths" \
    '[ -f "$F/.repo-context/harness-manifest.txt" ] && [ "$(stamp_set "$F/.repo-context/harness-manifest.txt")" = "$(stamp_set "$RB/template/harness-manifest.txt")" ]'
  chk "B's change to an untouched shipped file landed ($SHR)" 'cmp -s "$F/$SHR" "$RB/template/$SH" && ! cmp -s "$F/$SHR" "$CAND/template/$SH"'
  chk "the edited file is kept, B's version beside it ($EDR.template-new)" \
    '[ "$(sha "$F/$EDR")" = "$s_ed" ] && cmp -s "$F/$EDR.template-new" "$RB/template/$ED" && ! cmp -s "$F/$EDR.template-new" "$CAND/template/$ED"'
  chk "the overlay file and routes.md are unchanged" '[ "$(sha "$OVL")" = "$s_ovl" ] && [ "$(sha "$ROUTES")" = "$s_routes" ]'
  chk "the rest of the payload is B's" 'payload_ok "$RB" "$F" "$ED"'
  chk "update made no commit" '[ "$(git -C "$F" rev-list --count HEAD)" -eq "$n_commits" ]'
  chk "every hook command runs an executable script inside the fixture" 'hooks_ok "$RB" "$F" "$WORK/fresh-hooks2.log"' \
    || sed 's/^/        /' "$WORK/fresh-hooks2.log"
  mirror_check "fresh-B after update" "$F"
  doctor "$RB" "$F" "$WORK/fresh-doctor.log"; rc=$?
  chk "doctor: exit 0, no FAIL, no wiring WARN" '[ "$rc" -eq 0 ] && ! grep -q "^  FAIL  " "$WORK/fresh-doctor.log" && ! grep -q "^  WARN  wiring:" "$WORK/fresh-doctor.log"'
  chk "doctor: only the edited file differs from the stamp" '[ "$(edited_set "$WORK/fresh-doctor.log")" = "$EDR " ] && grep -qE "^  PASS  [0-9]+ stamped file\(s\) match the stamp" "$WORK/fresh-doctor.log"'
  chk "doctor: the only unresolved conflict is the edited file's" \
    '[ "$(sed -n "s/^  WARN  unresolved update conflict: \([^ ]*\) .*/\1/p" "$WORK/fresh-doctor.log" | tr "\n" " ")" = "$EDR.template-new " ]'
}

legacy_mode() {
  local F="$WORK/legacy" rc MAP RULE OTHER_RULES s_rule gone r USERVAL
  hdr "legacy: install the legacy release with its own installer"
  chk "fixture created and committed" 'mkfix "$F" >"$WORK/legacy-mkfix.log" 2>&1' || { sed 's/^/        /' "$WORK/legacy-mkfix.log"; return; }
  install "$LEGACY" "$F" "$WORK/legacy-adopt.log"; rc=$?
  chk "legacy install exit 0" '[ "$rc" -eq 0 ]' || return
  ls_hooks(){ (cd "$1" 2>/dev/null && ls -A | LC_ALL=C sort | tr '\n' ' '); }
  chk "legacy Claude hooks: block-dangerous-commands.sh, block-generated-edits.sh, bd-prime.sh" \
    '[ "$(ls_hooks "$F/.claude/hooks")" = "bd-prime.sh block-dangerous-commands.sh block-generated-edits.sh " ]'
  chk "legacy Codex hooks: the same three, .py for generated edits" \
    '[ "$(ls_hooks "$F/.codex/hooks")" = "bd-prime.sh block-dangerous-commands.sh block-generated-edits.py " ]'
  USERVAL="acceptance-user-key-${WORK##*/}"
  python3 - "$F" "$WORK/legacy-entries.json" "$USERVAL" >"$WORK/legacy-configs.log" 2>&1 <<'PY'; rc=$?
import json, sys
from pathlib import Path
root, out, val = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
entries = []
for label in (".claude/settings.json", ".codex/hooks.json"):
    p = root / label
    assert p.is_file() and not p.is_symlink(), f"{label} absent or not a regular file"
    doc = json.loads(p.read_text())
    hooks = doc.get("hooks")
    assert isinstance(hooks, dict) and hooks, f"{label} has no hooks"
    for event, groups in hooks.items():
        for g in groups:
            for h in g["hooks"]:
                assert "bead-mirror" not in json.dumps(h), f"{label}: a mirror entry before the upgrade: {h}"
                entries.append([label, event, g.get("matcher"), h])
    if label == ".claude/settings.json":
        assert "acceptanceFixture" not in doc
        doc["acceptanceFixture"] = {"keep": val}
        p.write_text(json.dumps(doc, indent=2) + "\n")
assert entries
out.write_text(json.dumps(entries))
print(f"{len(entries)} legacy hook entries recorded")
PY
  chk "legacy: both settings files parse, hold hooks, no mirror entry; entries recorded, a user key added" '[ "$rc" -eq 0 ]' \
    || { sed 's/^/        /' "$WORK/legacy-configs.log"; return; }
  chk "legacy: no mirror file" '[ -z "$(find "$F" -path "$F/.git" -prune -o -name "*bead-mirror*" -print)" ]'
  chk "legacy: .claude/project, .claude/rules, .beads/beads.md and the .codex links laid" \
    '[ -f "$F/.claude/project/repo-map.md" ] && [ -d "$F/.claude/rules/core" ] && [ -f "$F/.beads/beads.md" ] && [ -L "$F/.codex/project" ] && [ -n "$(find "$F/.codex/rules" -type l)" ]' || return
  MAP="$WORK/legacy-repo-map.md"
  printf '# Repository Map\n\nACCEPTANCE-MAP: src/ holds the application; tests/ its tests.\n' > "$MAP"
  RULE="$(cd "$F" && find .claude/rules/core -type f | LC_ALL=C sort | head -n1)"
  OTHER_RULES="$(cd "$F" && find .claude/rules -type f ! -path "$RULE" | LC_ALL=C sort)"
  chk "legacy: repo-map filled, $RULE edited, committed" \
    'cp "$MAP" "$F/.claude/project/repo-map.md" && [ -n "$RULE" ] && inside_file "$F" "$RULE" \
     && printf "\nLEGACY-RULE-EDIT: this repository changed this rule.\n" >> "$F/$RULE" && s_rule="$(sha "$F/$RULE")" && [ "${#s_rule}" -eq 64 ] \
     && commit_all "$F" legacy >"$WORK/legacy-commit.log" 2>&1' || return

  hdr "legacy: update the same fixture with the candidate"
  install "$CAND" "$F" "$WORK/legacy-update.log" --update; rc=$?
  chk "candidate update exit 0" '[ "$rc" -eq 0 ]'
  chk "no .harness-*.txt record left in the repository root (the records are in .repo-context/)" \
    '[ -z "$(cd "$F" && ls -A | grep "^\.harness-")" ] && [ -f "$F/.repo-context/harness-wiring.txt" ]'
  chk "the installed stamp lists exactly the candidate manifest's paths" \
    '[ -f "$F/.repo-context/harness-manifest.txt" ] && [ "$(stamp_set "$F/.repo-context/harness-manifest.txt")" = "$(stamp_set "$CAND/template/harness-manifest.txt")" ]'
  chk ".agents/skills holds the $INV_PUB-skill payload of publish-info.txt, every file as shipped" \
    '[ "$(installed_skills "$F" | wc -l | tr -d " ")" = "$INV_PUB" ] && [ "$(installed_skills "$F")" = "$(payload_skills "$CAND/template")" ] && payload_ok "$CAND" "$F"'
  chk "the Claude view per skill-layout.txt" 'view_ok "$CAND" "$F"'
  chk ".claude/project/repo-map.md content now at .repo-context/repo-map.md" \
    'cmp -s "$MAP" "$F/.repo-context/repo-map.md" && [ ! -e "$F/.claude/project/repo-map.md" ] && [ ! -L "$F/.claude/project/repo-map.md" ]'
  gone=1; for r in $OTHER_RULES; do { [ -e "$F/$r" ] || [ -L "$F/$r" ]; } && { gone=0; printf '        still there: %s\n' "$r"; }; done
  chk "untouched .claude/rules files and .beads/beads.md retired" \
    '[ "$gone" -eq 1 ] && [ -n "$OTHER_RULES" ] && [ ! -e "$F/.beads/beads.md" ] && [ ! -L "$F/.beads/beads.md" ]'
  chk "the edited rules file is kept byte for byte and reported ($RULE)" \
    'inside_file "$F" "$RULE" && [ "$(sha "$F/$RULE")" = "$s_rule" ] && grep -qF "WARN $RULE (removed from harness but locally modified" "$WORK/legacy-update.log"'
  chk ".codex/project and the .codex/rules links are gone" \
    '[ ! -e "$F/.codex/project" ] && [ ! -L "$F/.codex/project" ] && [ -z "$(find "$F/.codex" -type l 2>/dev/null)" ]'
  chk "both mirror launchers and bead-mirror.py present" \
    '[ -x "$F/.claude/hooks/bead-mirror-session.sh" ] && [ -x "$F/.codex/hooks/bead-mirror-session.sh" ] && [ -f "$F/.claude/hooks/bead-mirror.py" ]'
  python3 - "$F" "$WORK/legacy-entries.json" "$USERVAL" "$CAND" >"$WORK/legacy-settings.log" 2>&1 <<'PY'; rc=$?
import json, sys
from pathlib import Path
root, before, val = Path(sys.argv[1]), json.loads(Path(sys.argv[2]).read_text()), sys.argv[3]
cand = Path(sys.argv[4])
docs = {l: json.loads((root / l).read_text()) for l in (".claude/settings.json", ".codex/hooks.json")}
now = [[l, e, g.get("matcher"), h] for l, d in docs.items() for e, gs in d.get("hooks", {}).items() for g in gs for h in g["hooks"]]
# .claude/settings.json is merged: every legacy entry stays. .codex/hooks.json is a
# stamped, copied file: the unedited legacy copy is replaced by the candidate's.
lost = [x for x in before if x[0] == ".claude/settings.json" and x not in now]
assert not lost, f"legacy .claude/settings.json entries lost: {lost}"
assert [x for x in before if x[0] == ".claude/settings.json"], "no legacy .claude/settings.json entry recorded"
assert (root / ".codex/hooks.json").read_bytes() == (cand / "template/codex/hooks.json").read_bytes(), \
    ".codex/hooks.json is not the candidate's"
assert docs[".claude/settings.json"].get("acceptanceFixture") == {"keep": val}, "the user key is gone"
hooks = docs[".claude/settings.json"]["hooks"]
def cmds(event):
    return [h["command"] for g in hooks.get(event, []) for h in g.get("hooks", [])]
guard = [c for c in cmds("PreToolUse") if c.endswith("/.claude/hooks/autopilot-branch-guard.sh")]
mirror = [c for c in cmds("SessionStart") if c.endswith("/.claude/hooks/bead-mirror-session.sh")]
assert len(guard) == 1 and len(mirror) == 1, (guard, mirror)
rows = [l.split("\t") for l in (root / ".repo-context/harness-wiring.txt").read_text().splitlines() if l and not l.startswith("#")]
recorded = {r[1] for r in rows if r[0] == "settings-hook"}
for event, c in (("PreToolUse", guard[0]), ("SessionStart", mirror[0])):
    assert f".claude/settings.json {event} {c}" in recorded, (event, c, recorded)
print("legacy .claude/settings.json entries and the user key kept; .codex/hooks.json is the candidate's")
PY
  chk "the legacy .claude/settings.json entries and user key survive beside the guard and mirror entries, recorded in the wiring file; .codex/hooks.json is the candidate's" '[ "$rc" -eq 0 ]'
  [ "$rc" -eq 0 ] || sed 's/^/        /' "$WORK/legacy-settings.log"
  chk "every hook command runs an executable script inside the fixture; guard and mirror exact (command, matcher)" \
    'hooks_ok "$CAND" "$F" "$WORK/legacy-hooks.log" legacy' || sed 's/^/        /' "$WORK/legacy-hooks.log"
  doctor "$CAND" "$F" "$WORK/legacy-doctor.log"; rc=$?
  chk "doctor: exit 0, no FAIL, no wiring WARN" '[ "$rc" -eq 0 ] && ! grep -q "^  FAIL  " "$WORK/legacy-doctor.log" && ! grep -q "^  WARN  wiring:" "$WORK/legacy-doctor.log"'
  chk "doctor: no stamped file differs except the kept rules edit" \
    'e="$(edited_set "$WORK/legacy-doctor.log")"; [ -z "$e" ] || [ "$e" = "$RULE " ]'
  mirror_check "legacy after the upgrade" "$F"
}

[ "$RUN_FRESH" -eq 1 ] && fresh_mode
[ "$RUN_LEGACY" -eq 1 ] && legacy_mode

if [ -z "$REPROS" ] && [ -n "$WS" ] && { [ -d "$WS/harness_lifecycle/reproducers" ] || [ -L "$WS/harness_lifecycle/reproducers" ]; }; then
  REPROS="$WS/harness_lifecycle/reproducers"
fi
if [ -n "$REPROS" ]; then
  hdr "reproducers: validate and rerun adopter reproducers against the candidate"
  if [ -L "$REPROS" ]; then
    no "reproducers root is a symlink ($REPROS): refused"
  elif [ -L "$REPROS/run_reproducers.py" ] || [ ! -f "$REPROS/run_reproducers.py" ]; then
    no "reproducers runner missing or symlinked at $REPROS/run_reproducers.py"
  else
    "$PY" "$REPROS/run_reproducers.py" --reproducers "$REPROS" --plugin "$CAND" --include-resolved >"$WORK/reproducers.log" 2>&1; r_rc=$?
    grep -E '^  WARN  manual-verify ' "$WORK/reproducers.log" || true
    r_sum="$(tail -n1 "$WORK/reproducers.log")"
    chk "adopter reproducers valid and deterministic checks pass ($r_sum)" '[ "$r_rc" -eq 0 ]' || sed 's/^/        /' "$WORK/reproducers.log"
  fi
fi

printf '\n==== acceptance RESULT: %s passed, %s failed (candidate-tree %s) ====\n' "$pass" "$fail" "$digest"
if [ "$fail" -eq 0 ]; then rm -rf -- "$WORK"; else printf 'work directory kept: %s\n' "$WORK"; fi
[ "$fail" -eq 0 ] && [ "$pass" -gt 0 ]
