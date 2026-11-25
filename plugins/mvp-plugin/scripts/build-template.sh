#!/usr/bin/env bash
# Regenerate the plugin's template/ RESIDUE from the source harness. The source
# harness is the single source of truth. template/ carries the residue: Claude
# hooks, settings.json and agents/*.md, Codex-native files (config.toml,
# rules/default.rules, agents/*.toml, hooks.json + hook scripts), CLAUDE.md and
# AGENTS.md. The skill tree is the publisher's payload (template/agents/skills).
#
# What it does:
#   - finds the source harness by a real .agents/skills directory next to .codex;
#   - refuses uncommitted changes to its tracked inputs unless --allow-dirty;
#   - mirrors the TRACKED files of .claude/ and .codex/ (git ls-files; ignored and
#     untracked files never ship) into template/, minus skills, commands, docs,
#     scripts, the per-repo overlay and curation-only tooling;
#   - copies CLAUDE.md / AGENTS.md, genericising the workshop-only lines;
#   - sweeps machine-local paths out of the payload and fails if any survived;
#   - writes the per-file hash manifest /mvp-plugin:update merges against
#     (lib/manifest.sh), failing unless it lists exactly the expected files.
#
# The .claude/skills link (-> ../.agents/skills) is tracked as one link entry; it
# is copied as a link into the staging copy and never followed, then dropped by
# the /skills exclude, so no skill tree enters the residue from it.
#
# Usage: build-template.sh [--allow-dirty]
set -euo pipefail

ALLOW_DIRTY=0
for arg in "$@"; do
  case "$arg" in
    --allow-dirty) ALLOW_DIRTY=1 ;;
    -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
    *) printf 'build-template FAIL: unknown argument %s\n' "$arg" >&2; exit 2 ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TPL="$PLUGIN_DIR/template"
OVR="$SCRIPT_DIR/overrides"
EXCLUDE_FILE="$SCRIPT_DIR/template-exclude.txt"
# Tracked inputs whose uncommitted changes would ship unrecorded.
INPUTS=(.agents .claude .codex AGENTS.md CLAUDE.md)
# shellcheck source=lib/genericize.sh
. "$SCRIPT_DIR/lib/genericize.sh"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/manifest.sh
. "$SCRIPT_DIR/lib/manifest.sh"

note() { printf '  %s\n' "$1"; }
die()  { printf 'build-template FAIL: %s\n' "$1" >&2; exit 1; }

# A source harness has a real .agents/skills directory (not a link) and .codex.
is_source() { [ -d "$1/.agents/skills" ] && [ ! -L "$1/.agents/skills" ] && [ -d "$1/.codex" ]; }

# Locate the SOURCE harness. This plugin is its own git repo, so we can't use its
# git-toplevel — search up from the plugin's parent for the first ancestor that is
# a source harness, or honour an explicit HARNESS_SRC override. A standalone clone
# of just this plugin has no source harness — that's fine; the shipped template/
# is already built.
REPO="${HARNESS_SRC:-}"
if [ -z "$REPO" ]; then
  d="$(dirname "$PLUGIN_DIR")"
  while [ "$d" != "/" ]; do
    if [ "$d" != "$PLUGIN_DIR" ] && is_source "$d"; then REPO="$d"; break; fi
    d="$(dirname "$d")"
  done
fi
command -v rsync >/dev/null 2>&1 || die "rsync is required"
[ -n "$REPO" ] && is_source "$REPO" || \
  die "source harness not found (needs a real .agents/skills directory and .codex) — run from a checkout of the source harness, or set HARNESS_SRC=/path/to/harness"
[ "$(git -C "$REPO" rev-parse --show-toplevel 2>/dev/null)" = "$(cd "$REPO" && pwd -P)" ] || \
  die "source harness $REPO is not the top of a git work tree; only its tracked files ship"

# Before anything is written: tracked inputs must match HEAD (untracked files never ship).
dirty="$(git -C "$REPO" status --porcelain --untracked-files=no -- "${INPUTS[@]}")"
if [ -n "$dirty" ]; then
  [ "$ALLOW_DIRTY" -eq 1 ] || die "uncommitted changes to tracked inputs (${INPUTS[*]}) would ship unrecorded; commit them or pass --allow-dirty:
$dirty"
  printf 'WARN: --allow-dirty: shipping working-tree bytes of modified tracked inputs:\n%s\n' "$dirty" >&2
fi

printf '#### Regenerating template/ from %s\n' "$REPO"
mkdir -p "$TPL"
STAGE="$(mktemp -d)"
trap 'rm -rf -- "$STAGE"' EXIT

# 1. Mirror the two harness trees (dotted source -> dot-less payload). Only
#    tracked files take part: git ls-files feeds a staging copy (links copied as
#    links, never followed), and the staging copy is mirrored into template/ minus
#    the per-repo overlay, the skill tree and curation-only tooling
#    (template-exclude.txt), which stay root-only so the shipped template is a
#    strict SUBSET of the root harness. The payload is stored dot-less so the
#    source harness's own Claude Code does not scan template/.claude as project
#    skills; install-harness.sh restores the dots. EXPECTED collects what the
#    manifest must list exactly: the files the same filter selects from the
#    staging copy, plus the root instruction files.
[ -f "$EXCLUDE_FILE" ] || die "template exclude list not found: $EXCLUDE_FILE"
git -C "$REPO" ls-files -z -- .claude .codex \
  | rsync -a --from0 --files-from=- "$REPO/" "$STAGE/src/" || die "could not stage the tracked .claude/.codex files"
EXPECTED="$STAGE/expected"
printf 'AGENTS.md\nCLAUDE.md\n' > "$EXPECTED"
mkdir -p "$STAGE/empty"
filter=(--no-links
  --exclude '/project' --exclude '/skills' --exclude '/commands' --exclude '/docs'
  --exclude '/README.md' --exclude '/settings.local.json' --exclude '/scripts'
  --exclude-from "$EXCLUDE_FILE")
for tree in claude codex; do
  if [ ! -d "$STAGE/src/.$tree" ]; then
    rm -rf -- "${TPL:?}/$tree"; note "skip .$tree (no tracked files)"; continue
  fi
  rsync -a --delete --delete-excluded "${filter[@]}" "$STAGE/src/.$tree/" "$TPL/$tree/"
  rsync -a -n --out-format='%n' "${filter[@]}" "$STAGE/src/.$tree/" "$STAGE/empty/" \
    | { grep -v '/$' || true; } | sed "s|^|$tree/|" >> "$EXPECTED"
  note "mirrored tracked .$tree -> $tree"
done
# Residue earlier releases wrote and this build no longer does.
rm -rf -- "${TPL:?}/beads"

# 2. Genericised python rules into whichever harness trees ship them.
for tree in claude codex; do
  if [ -d "$TPL/$tree/rules/python" ]; then
    cp "$OVR/python/coding-style.md" "$TPL/$tree/rules/python/coding-style.md"
    cp "$OVR/python/safety.md"       "$TPL/$tree/rules/python/safety.md"
    note "generic python rules -> $tree"
  fi
done

# 2b. Strip curation-only hooks (harness-*) from the template's settings.json so an
#     adopted repo never references a hook that was deliberately excluded from the
#     payload (see template-exclude.txt). Curation hooks stay root-only.
for tree in claude codex; do
  st="$TPL/$tree/settings.json"
  [ -f "$st" ] || continue
  python3 - "$st" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
hooks = data.get("hooks", {})
for event in list(hooks):
    kept = [g for g in hooks[event]
            if not any("harness-" in h.get("command", "") for h in g.get("hooks", []))]
    if kept:
        hooks[event] = kept
    else:
        del hooks[event]
# `claude plugin install --scope project` rewrites settings.json in its own shape
# and drops unknown keys (our hook "description"s), so a repo that adopts then
# installs would see a spurious diff. Ship the hooks without descriptions; the
# explanations live in the plugin README. (Source harness keeps them.)
for event in hooks.values():
    for group in event:
        group.pop("description", None)
# Recommend the mvp-harness marketplace to teammates of the adopted repo, so
# Claude Code prompts them to install the plugin that carries the skills.
data.setdefault("extraKnownMarketplaces", {}).setdefault(
    "mvp-harness", {"source": {"source": "github", "repo": "MVPavan/mvp-harness"}}
)
with open(path, "w") as fh:
    json.dump(data, fh, indent=2)
    fh.write("\n")
PY
  note "stripped curation hooks + recommended marketplace in $tree/settings.json"
done

# 3. Root instruction files.
cp "$REPO/CLAUDE.md" "$TPL/CLAUDE.md"
cp "$REPO/AGENTS.md" "$TPL/AGENTS.md"
note "copied CLAUDE.md, AGENTS.md"

# 4. Genericise the workshop-only lines of AGENTS.md's Repository section: the
#    workflow_interpreter/ engine note goes, the reference submodules become any
#    submodules, and the plugin-subset rule (harness-settings.txt) goes. Each rule
#    matches across line wraps; a rule that stops matching leaves its marker
#    behind, and the marker check below fails the build instead of shipping it.
genericize() {
  local f="$1"
  perl -0pi -e 's{^- This repo also holds the first-party `workflow_interpreter/` engine\b.*?\bby hand\.\n(?=- |\n|\z)}{}msg' "$f"
  perl -0pi -e 's{`reference_harnesses/`\s+and\s+`reference_tools/`\s+are\s+read-only\s+submodules\s+except\s+for\s+explicitly\s+authorized\s+submodule\s+work\s+or\s+pointer\s+updates;\s+borrow\s+only\s+the\s+smallest\s+justified\s+pattern\.}{Submodules, if any, are\n  read-only except for explicitly authorized submodule work or pointer updates.}g' "$f"
  perl -0pi -e 's{^- The plugin\x27s shipped set stays a strict subset of the root harness\b.*?\bstay out of it\.\n(?=- |\n|#|\z)}{}msg' "$f"
}
genericize "$TPL/CLAUDE.md"
genericize "$TPL/AGENTS.md"
if hits="$(grep -nE 'workflow_interpreter|wf:attention|reference_tools|harness-settings\.txt|shipped set stays a strict subset' "$TPL/CLAUDE.md" "$TPL/AGENTS.md")"; then
  die "workshop-only lines survived genericizing (a rule in step 4 no longer matches):
$hits"
fi
note "genericised workshop-only Repository lines"

# 5. Sweep machine-local paths + example tokens, then prove nothing leaked.
hp_sweep_tree "$TPL"
note "swept machine-local paths + example tokens"
hp_leak_check "$TPL" || die "project/machine-specific strings leaked into template/ (see LEAK lines above)"

# 6. Payload manifest (lib/manifest.sh): per-file content hash so
#    /mvp-plugin:update can three-way merge and never clobber a repo's local
#    edits. It must list exactly the expected files: the tracked residue
#    selected in step 1, the root instruction files, and the skill payload the
#    publisher lays at agents/skills/ (absent when this script runs alone).
if [ -d "$TPL/agents/skills" ]; then
  (cd "$TPL" && find agents/skills -type f) >> "$EXPECTED"
fi
MANIFEST="$TPL/harness-manifest.txt"
hp_write_manifest "$TPL" "$EXPECTED" || die "payload manifest not written (see above)"
note "payload manifest: $(grep -vc '^#' "$MANIFEST") files -> ${MANIFEST#"$PLUGIN_DIR"/}"

# 7. Summary.
n_claude=$(find "$TPL/claude" -type f 2>/dev/null | wc -l | tr -d ' ')
n_codex=$(find "$TPL/codex" -type f 2>/dev/null | wc -l | tr -d ' ')
printf '#### template/ (residue) regenerated: %s files under claude, %s under codex, plus CLAUDE.md/AGENTS.md\n' "$n_claude" "$n_codex"
printf 'OK: no project/machine-specific strings in payload.\n'

# 8. Advisory drift check between the two payload trees. Never fails the build —
#    it just surfaces shared files that have drifted apart since last accepted.
printf '\n'
if bash "$SCRIPT_DIR/check-sync.sh" check; then
  :
else
  printf 'WARN: shared .claude/.codex content has drifted (see above). Reconcile in the\n' >&2
  printf '      source harness, re-run build-template, then: bash scripts/check-sync.sh accept\n' >&2
fi
