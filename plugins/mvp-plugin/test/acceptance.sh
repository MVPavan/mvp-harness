#!/usr/bin/env bash
# acceptance.sh — release acceptance for a candidate plugin tree (model B).
#
#   acceptance.sh --plugin <candidate> [--release-b <dir>] [--legacy <dir>]
#                 [--workshop <dir>] [--live]
#
#   --plugin <dir>     the candidate plugin (a published plugins/mvp-plugin tree).
#                      Its tree digest is printed first: the Git tree id its files
#                      would have if committed (computed in a scratch index; the
#                      candidate's own .gitignore applies).
#   --release-b <dir>  fresh-B mode's release B (make-release-b.sh <candidate> <dir>);
#                      without it fresh-B mode derives one in the work directory.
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
# Fresh-B: adopt the candidate in a clean fixture; root-only units absent; skill
# pointers resolve (--pointers-only); the mirror check; customise an overlay file,
# one shipped file and routes.md; update to B: B's change to the untouched file
# lands, the edited file is kept with its .template-new, overlay and routes.md are
# unchanged, update commits nothing; the mirror check; doctor exits 0 and lists only
# the edited file as differing from the stamp.
# Legacy: install the legacy release with its own installer; assert its hook
# inventory (no mirror); fill .claude/project/repo-map.md and edit one
# .claude/rules/core file; update with the candidate; assert the payload, the Claude
# view, the overlay move, the retirements and the kept edit, the removed .codex links,
# the mirror files and the merged, recorded settings entries; doctor exits 0 bar that
# edit; the mirror check.
#
# Writes only inside a mode-700 mktemp directory, removed on success and kept (and
# named) on failure. Needs git, bd, python3 (PyYAML for doctor's pointer check).
# Exit 0: every check passed; 1: a check failed; 2: usage or --live.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
usage() { printf 'usage: acceptance.sh --plugin <candidate> [--release-b <dir>] [--legacy <dir>] [--workshop <dir>] [--live]\n' >&2; exit 2; }

CAND=""; RELB=""; LEGACY=""; WS=""; LIVE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --plugin)    [ $# -ge 2 ] || usage; CAND="$2"; shift ;;
    --release-b) [ $# -ge 2 ] || usage; RELB="$2"; shift ;;
    --legacy)    [ $# -ge 2 ] || usage; LEGACY="$2"; shift ;;
    --workshop)  [ $# -ge 2 ] || usage; WS="$2"; shift ;;
    --live)      LIVE=1 ;;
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
CAND="$(cd "$CAND" && pwd)"
[ -z "$RELB" ] || { [ -f "$RELB/release-b.txt" ] || { printf 'acceptance: %s has no release-b.txt (make it with make-release-b.sh)\n' "$RELB" >&2; exit 2; }; RELB="$(cd "$RELB" && pwd)"; }
[ -z "$LEGACY" ] || { [ -f "$LEGACY/scripts/install-harness.sh" ] || { printf 'acceptance: %s has no scripts/install-harness.sh\n' "$LEGACY" >&2; exit 2; }; LEGACY="$(cd "$LEGACY" && pwd)"; }
if [ -z "$WS" ]; then WS="$(git -C "$SCRIPT_DIR" rev-parse --show-superproject-working-tree 2>/dev/null)"; fi
[ -n "$WS" ] && [ -f "$WS/tests/mirror/test_mirror_hook.py" ] || WS=""
PY="python3"; [ -n "$WS" ] && [ -x "$WS/.venv/bin/python" ] && PY="$WS/.venv/bin/python"

RUN_FRESH=0; RUN_LEGACY=0
if [ -n "$LEGACY" ]; then RUN_LEGACY=1; [ -n "$RELB" ] && RUN_FRESH=1; else RUN_FRESH=1; fi

WORK="$(mktemp -d)"; chmod 700 "$WORK"
pass=0; fail=0
ok(){ printf '  PASS  %s\n' "$1"; pass=$((pass+1)); }
no(){ printf '  FAIL  %s\n' "$1"; fail=$((fail+1)); }
chk(){ if eval "$2"; then ok "$1"; else no "$1"; fi; }
hdr(){ printf '\n== %s ==\n' "$1"; }
sha(){ sha256sum < "$1" | cut -d' ' -f1; }
dotted(){ case "${1%%/*}" in agents|claude|codex|beads) printf '.%s' "$1" ;; *) printf '%s' "$1" ;; esac; }
export BD_NON_INTERACTIVE=1

# The Git tree id the candidate's files would have if committed.
tree_digest() {
  local g="$WORK/digest.git"
  git init -q --bare "$g" && GIT_DIR="$g" GIT_WORK_TREE="$1" GIT_INDEX_FILE="$g/acc-index" git add -A . >/dev/null 2>&1 \
    && GIT_DIR="$g" GIT_INDEX_FILE="$g/acc-index" git write-tree
}
mkfix() {  # mkfix <dir>: a fresh repo with an origin and one commit
  mkdir -p "$1"; git -C "$1" init -q; git -C "$1" config user.email t@example.com; git -C "$1" config user.name t
  git -C "$1" remote add origin https://github.com/example/acceptance.git
  printf '# acceptance fixture\n' > "$1/README.md"; git -C "$1" add README.md; git -C "$1" commit -qm init
}
commit_all() { git -C "$1" add -A >/dev/null 2>&1; git -C "$1" commit -qm "$2" >/dev/null 2>&1 || true; }
install() {  # install <plugin> <fixture> <log> [--update]
  local p="$1" f="$2" log="$3"; shift 3
  CLAUDE_PLUGIN_ROOT="$p" CLAUDE_PROJECT_DIR="$f" bash "$p/scripts/install-harness.sh" "$@" >"$log" 2>&1
}
doctor() {  # doctor <plugin> <fixture> <log>; HOME is a clean directory
  local h; h="$(mktemp -d "$WORK/home.XXXXXX")"
  HOME="$h" CLAUDE_PLUGIN_ROOT="$1" CLAUDE_PROJECT_DIR="$2" bash "$1/scripts/doctor.sh" >"$3" 2>&1
}
edited_set() { sed -n 's/^  WARN  edited: \([^ ]*\) .*/\1/p' "$1" | LC_ALL=C sort | tr '\n' ' '; }
mirror_check() {  # mirror_check <label> <fixture>
  local log="$WORK/mirror-$1.log" rc
  if [ -z "$WS" ]; then no "mirror ($1): no workshop with tests/mirror/test_mirror_hook.py (give --workshop)"; return; fi
  (cd "$WS" && BEAD_MIRROR_HOOK_ROOT="$2" PYTHONDONTWRITEBYTECODE=1 "$PY" -m pytest -q -p no:cacheprovider \
     tests/mirror/test_mirror_hook.py -k not_opted_in) >"$log" 2>&1; rc=$?
  chk "mirror ($1): the installed launchers run bead-mirror.py session, silent, nothing created (2 passed)" \
    '[ "$rc" -eq 0 ] && grep -qE "^2 passed" "$log"'
}
# The skills the payload ships: top-level directories under <tpl>/agents/skills with a SKILL.md.
payload_skills() { (cd "$1/agents/skills" && for d in */; do [ -f "$d/SKILL.md" ] && printf '%s\n' "${d%/}"; done) | LC_ALL=C sort; }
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

printf '#### acceptance: candidate %s\n' "$CAND"
digest="$(tree_digest "$CAND")" || { printf 'acceptance: cannot compute the tree digest\n' >&2; exit 1; }
printf 'candidate-tree\t%s\n' "$digest"
sed -n 's/^\(plugin-version\|source-commit\|payload-skills\)\t/candidate-\1\t/p' "$CAND/publish-info.txt" 2>/dev/null
WANT_SKILLS="$(payload_skills "$CAND/template" | wc -l | tr -d ' ')"

if [ "$RUN_FRESH" -eq 1 ]; then
  hdr "fresh-B: adopt the candidate"
  if [ -z "$RELB" ]; then
    RELB="$WORK/release-b"
    bash "$SCRIPT_DIR/make-release-b.sh" "$CAND" "$RELB" >"$WORK/make-release-b.log" 2>&1 \
      || { no "make-release-b.sh (see $WORK/make-release-b.log)"; RELB=""; }
  fi
  F="$WORK/fresh"; mkfix "$F"
  install "$CAND" "$F" "$WORK/fresh-adopt.log"; rc=$?
  chk "adopt exit 0" '[ "$rc" -eq 0 ]'
  commit_all "$F" adopt
  chk "the payload's $WANT_SKILLS skills laid, in the Claude view per skill-layout.txt" \
    '[ "$(payload_skills "$CAND/template" | tr "\n" " ")" = "$(cd "$F/.agents/skills" && for d in */; do [ -f "$d/SKILL.md" ] && printf "%s\n" "${d%/}"; done | LC_ALL=C sort | tr "\n" " ")" ] && view_ok "$CAND" "$F"'
  rootonly="$(find "$F/.agents" "$F/.claude" "$F/.codex" \( -name 'harness-*' -o -name in-progress -o -name 'skill-curation*' -o -name 'harness-staleness-nudge*' \) -print 2>/dev/null)"
  chk "root-only units absent (harness-*, in-progress, skill-curation*, harness-staleness-nudge)" \
    '[ -z "$rootonly" ] && ! cut -f1 "$F/.harness-manifest.txt" | grep -qE "(^|/)(harness-[^/]*|in-progress|skill-curation[^/]*)(/|$)"'
  [ -z "$rootonly" ] || printf '        found: %s\n' $rootonly
  python3 "$CAND/scripts/skill-catalog.py" --root "$F" --skills-dir "$F/.agents/skills" --pointers-only --contained >"$WORK/fresh-pointers.log" 2>&1; rc=$?
  chk "skill pointers resolve (skill-catalog.py --pointers-only --contained)" '[ "$rc" -eq 0 ]'
  mirror_check "fresh-B after adopt" "$F"

  if [ -n "$RELB" ]; then
    hdr "fresh-B: customise, then update to release B"
    SH="$(sed -n 's/^shipped\t//p' "$RELB/release-b.txt")"; ED="$(sed -n 's/^edited\t//p' "$RELB/release-b.txt")"
    SHR="$(dotted "$SH")"; EDR="$(dotted "$ED")"
    ROUTES="$F/.agents/skills/mvp-mode/routes.md"; OVL="$F/.repo-context/brief.md"
    printf '\nAcceptance fixture: a project brief line the update must keep.\n' >> "$OVL"
    printf -- '- `playbooks/bug-fix.md`: an acceptance-fixture route line the update must keep.\n' >> "$ROUTES"
    printf '\nLOCAL-EDIT: the fixture edited this shipped file.\n' >> "$F/$EDR"
    commit_all "$F" customise
    s_ovl="$(sha "$OVL")"; s_routes="$(sha "$ROUTES")"; s_ed="$(sha "$F/$EDR")"; n_commits="$(git -C "$F" rev-list --count HEAD)"
    install "$RELB" "$F" "$WORK/fresh-update.log" --update; rc=$?
    chk "update to B: exit 0" '[ "$rc" -eq 0 ]'
    chk "B's change to an untouched shipped file landed ($SHR)" 'cmp -s "$F/$SHR" "$RELB/template/$SH" && ! cmp -s "$F/$SHR" "$CAND/template/$SH"'
    chk "the edited file is kept, B's version beside it ($EDR.template-new)" \
      '[ "$(sha "$F/$EDR")" = "$s_ed" ] && cmp -s "$F/$EDR.template-new" "$RELB/template/$ED"'
    chk "the overlay file and routes.md are unchanged" '[ "$(sha "$OVL")" = "$s_ovl" ] && [ "$(sha "$ROUTES")" = "$s_routes" ]'
    chk "the rest of the payload is B's" 'payload_ok "$RELB" "$F" "$ED"'
    chk "update made no commit" '[ "$(git -C "$F" rev-list --count HEAD)" -eq "$n_commits" ]'
    mirror_check "fresh-B after update" "$F"
    doctor "$RELB" "$F" "$WORK/fresh-doctor.log"; rc=$?
    chk "doctor: exit 0, no FAIL" '[ "$rc" -eq 0 ] && ! grep -q "^  FAIL  " "$WORK/fresh-doctor.log"'
    chk "doctor: only the edited file differs from the stamp" '[ "$(edited_set "$WORK/fresh-doctor.log")" = "$EDR " ] && grep -qE "^  PASS  [0-9]+ stamped file\(s\) match the stamp" "$WORK/fresh-doctor.log"'
    chk "doctor: the only unresolved conflict is the edited file's" \
      '[ "$(sed -n "s/^  WARN  unresolved update conflict: \([^ ]*\) .*/\1/p" "$WORK/fresh-doctor.log" | tr "\n" " ")" = "$EDR.template-new " ]'
  fi
fi

if [ "$RUN_LEGACY" -eq 1 ]; then
  hdr "legacy: install the legacy release with its own installer"
  F="$WORK/legacy"; mkfix "$F"
  install "$LEGACY" "$F" "$WORK/legacy-adopt.log"; rc=$?
  chk "legacy install exit 0" '[ "$rc" -eq 0 ]'
  ls_hooks(){ (cd "$1" 2>/dev/null && ls -A | LC_ALL=C sort | tr '\n' ' '); }
  chk "legacy Claude hooks: block-dangerous-commands.sh, block-generated-edits.sh, bd-prime.sh" \
    '[ "$(ls_hooks "$F/.claude/hooks")" = "bd-prime.sh block-dangerous-commands.sh block-generated-edits.sh " ]'
  chk "legacy Codex hooks: the same three, .py for generated edits" \
    '[ "$(ls_hooks "$F/.codex/hooks")" = "bd-prime.sh block-dangerous-commands.sh block-generated-edits.py " ]'
  chk "legacy: no mirror entry or file" \
    '! grep -q bead-mirror "$F/.claude/settings.json" "$F/.codex/hooks.json" && [ -z "$(find "$F" -path "$F/.git" -prune -o -name "*bead-mirror*" -print)" ]'
  chk "legacy: .claude/project, .claude/rules, .beads/beads.md and the .codex links laid" \
    '[ -f "$F/.claude/project/repo-map.md" ] && [ -d "$F/.claude/rules/core" ] && [ -f "$F/.beads/beads.md" ] && [ -L "$F/.codex/project" ] && [ -n "$(find "$F/.codex/rules" -type l)" ]'
  MAP="$WORK/legacy-repo-map.md"
  printf '# Repository Map\n\nACCEPTANCE-MAP: src/ holds the application; tests/ its tests.\n' > "$MAP"
  cp "$MAP" "$F/.claude/project/repo-map.md"
  RULE="$(cd "$F" && find .claude/rules/core -type f | LC_ALL=C sort | head -n1)"
  printf '\nLEGACY-RULE-EDIT: this repository changed this rule.\n' >> "$F/$RULE"
  OTHER_RULES="$(cd "$F" && find .claude/rules -type f ! -path "$RULE" | LC_ALL=C sort)"
  commit_all "$F" legacy

  hdr "legacy: update the same fixture with the candidate"
  install "$CAND" "$F" "$WORK/legacy-update.log" --update; rc=$?
  chk "candidate update exit 0" '[ "$rc" -eq 0 ]'
  chk ".agents/skills holds the $WANT_SKILLS-skill payload, every file as shipped" \
    '[ "$(cd "$F/.agents/skills" && for d in */; do [ -f "$d/SKILL.md" ] && printf "%s\n" "${d%/}"; done | LC_ALL=C sort | tr "\n" " ")" = "$(payload_skills "$CAND/template" | tr "\n" " ")" ] && payload_ok "$CAND" "$F"'
  chk "the Claude view per skill-layout.txt" 'view_ok "$CAND" "$F"'
  chk ".claude/project/repo-map.md content now at .repo-context/repo-map.md" \
    'cmp -s "$MAP" "$F/.repo-context/repo-map.md" && [ ! -e "$F/.claude/project/repo-map.md" ]'
  gone=1; for r in $OTHER_RULES; do [ -e "$F/$r" ] && { gone=0; printf '        still there: %s\n' "$r"; }; done
  chk "untouched .claude/rules files and .beads/beads.md retired" '[ "$gone" -eq 1 ] && [ -n "$OTHER_RULES" ] && [ ! -e "$F/.beads/beads.md" ]'
  chk "the edited rules file is kept and reported ($RULE)" \
    'grep -q "LEGACY-RULE-EDIT" "$F/$RULE" && grep -qF "WARN $RULE (removed from harness but locally modified" "$WORK/legacy-update.log"'
  chk ".codex/project and the .codex/rules links are gone" \
    '[ ! -e "$F/.codex/project" ] && [ ! -L "$F/.codex/project" ] && [ -z "$(find "$F/.codex" -type l 2>/dev/null)" ]'
  chk "both mirror launchers and bead-mirror.py present" \
    '[ -x "$F/.claude/hooks/bead-mirror-session.sh" ] && [ -x "$F/.codex/hooks/bead-mirror-session.sh" ] && [ -f "$F/.claude/hooks/bead-mirror.py" ]'
  python3 - "$F" >"$WORK/legacy-settings.log" 2>&1 <<'PY'; rc=$?
import json, sys
from pathlib import Path
root = Path(sys.argv[1])
hooks = json.loads((root / ".claude/settings.json").read_text())["hooks"]
def cmds(event):
    return [h["command"] for g in hooks.get(event, []) for h in g.get("hooks", [])]
guard = [c for c in cmds("PreToolUse") if c.endswith("/.claude/hooks/autopilot-branch-guard.sh")]
mirror = [c for c in cmds("SessionStart") if c.endswith("/.claude/hooks/bead-mirror-session.sh")]
assert len(guard) == 1 and len(mirror) == 1, (guard, mirror)
rows = [l.split("\t") for l in (root / ".harness-wiring.txt").read_text().splitlines() if l and not l.startswith("#")]
recorded = {r[1] for r in rows if r[0] == "settings-hook"}
for event, c in (("PreToolUse", guard[0]), ("SessionStart", mirror[0])):
    assert f".claude/settings.json {event} {c}" in recorded, (event, c, recorded)
PY
  chk "the guard and mirror entries merged into .claude/settings.json and recorded in the wiring file" '[ "$rc" -eq 0 ]'
  [ "$rc" -eq 0 ] || sed 's/^/        /' "$WORK/legacy-settings.log"
  doctor "$CAND" "$F" "$WORK/legacy-doctor.log"; rc=$?
  chk "doctor: exit 0, no FAIL" '[ "$rc" -eq 0 ] && ! grep -q "^  FAIL  " "$WORK/legacy-doctor.log"'
  chk "doctor: no stamped file differs except the kept rules edit" \
    'e="$(edited_set "$WORK/legacy-doctor.log")"; [ -z "$e" ] || [ "$e" = "$RULE " ]'
  mirror_check "legacy after the upgrade" "$F"
fi

printf '\n==== acceptance RESULT: %s passed, %s failed (candidate-tree %s) ====\n' "$pass" "$fail" "$digest"
if [ "$fail" -eq 0 ]; then rm -rf -- "$WORK"; else printf 'work directory kept: %s\n' "$WORK"; fi
[ "$fail" -eq 0 ] && [ "$pass" -gt 0 ]
