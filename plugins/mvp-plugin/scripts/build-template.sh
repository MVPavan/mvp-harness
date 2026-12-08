#!/usr/bin/env bash
# Regenerate the plugin's template/ RESIDUE from the source harness. The source
# harness is the single source of truth. template/ carries the residue: Claude
# hooks, settings.json and agents/*.md, Codex-native files (config.toml,
# rules/default.rules, agents/*.toml, hooks.json + hook scripts), CLAUDE.md and
# AGENTS.md. The skill tree is the publisher's payload (template/agents/skills).
#
# What it does:
#   - finds the source harness by a real .agents/skills directory next to .codex;
#   - requires AGENTS.md and CLAUDE.md to be tracked regular files, refuses a
#     selected file under a symlinked directory, and refuses uncommitted changes
#     to its tracked inputs, or index flags (assume-unchanged, skip-worktree) that
#     hide them, unless --allow-dirty;
#   - mirrors the TRACKED files of .claude/ and .codex/ (git ls-files; ignored and
#     untracked files never ship) into template/, minus skills, commands, docs,
#     scripts, the per-repo overlay and curation-only tooling;
#   - copies CLAUDE.md / AGENTS.md, dropping the blocks marked
#     <!-- workshop-only --> ... <!-- /workshop-only --> (an opening marker may
#     carry `generic: <text>`, which replaces the block);
#   - sweeps machine-local paths out of the payload and fails if any survived
#     (the strings: the source harness's harness_lifecycle/publish-scrub.txt);
#   - writes the per-file hash manifest /mvp-plugin:update merges against
#     (lib/manifest.sh), failing unless it lists exactly the expected files.
#
# The skill payload (template/agents/skills) belongs to the publisher, which lays
# it down and passes --payload-list <file>: one `agents/skills/<path> <TAB>
# <sha256>` line per payload file. The builder checks the payload against that
# list (same files, same hashes) and never takes the payload from the destination:
# without the option an existing template/agents/skills is refused.
#
# The .claude/skills link (-> ../.agents/skills) is tracked as one link entry; it
# is copied as a link into the staging copy and never followed, then dropped by
# the /skills exclude, so no skill tree enters the residue from it.
#
# Usage: build-template.sh [--allow-dirty] [--payload-list <file>]
set -euo pipefail

ALLOW_DIRTY=0; PAYLOAD_LIST=""
while [ $# -gt 0 ]; do
  case "$1" in
    --allow-dirty) ALLOW_DIRTY=1 ;;
    --payload-list)
      [ $# -ge 2 ] || { printf 'build-template FAIL: --payload-list needs a file\n' >&2; exit 2; }
      PAYLOAD_LIST="$2"; shift ;;
    --payload-list=*) PAYLOAD_LIST="${1#*=}" ;;
    -h|--help) sed -n '2,36p' "$0"; exit 0 ;;
    *) printf 'build-template FAIL: unknown argument %s\n' "$1" >&2; exit 2 ;;
  esac
  shift
done
# Blocks marked workshop-only in AGENTS.md (CLAUDE.md has none). A change to the
# count is a deliberate edit here, so a lost or extra marker fails the build.
WORKSHOP_BLOCKS=3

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
# The strings genericising scrubs live in the source harness (lib/genericize.sh).
hp_load_scrub "$REPO" || die "cannot scrub without the source harness's scrub list (see above)"

# Before anything is written: the inputs are what Git records.
# a. The root guides are tracked regular files (not links, not untracked copies).
for g in AGENTS.md CLAUDE.md; do
  git -C "$REPO" ls-files --error-unmatch -- "$g" >/dev/null 2>&1 \
    || die "$g is not tracked in $REPO; only tracked files ship"
  case "$(git -C "$REPO" ls-files -s -- "$g")" in
    100644\ *|100755\ *) ;;
    *) die "$g is not tracked as a regular file in $REPO" ;;
  esac
  [ -f "$REPO/$g" ] && [ ! -L "$REPO/$g" ] || die "$REPO/$g is not a regular file"
done
# b. No selected file sits under a symlinked directory inside the repository: Git
#    lists the path, but its bytes would come from the link target. (A tracked link
#    that is itself a selected file, like .claude/skills, is copied as a link.)
while IFS= read -r -d '' p; do
  c="$p"; d="${p%/*}"
  while [ "$d" != "$c" ] && [ -n "$d" ]; do
    [ ! -L "$REPO/$d" ] || die "$d is a symlink in $REPO; a selected file ($p) would be read through it"
    c="$d"; d="${d%/*}"
  done
done < <(git -C "$REPO" ls-files -z -- .claude .codex)
# c. Tracked inputs match HEAD, and no index flag hides a working-tree change from
#    that check (git ls-files -v: lowercase tag = assume-unchanged, S = skip-worktree).
dirty="$(git -C "$REPO" status --porcelain --untracked-files=no -- "${INPUTS[@]}")"
flagged="$(hp_index_flagged "$REPO" "${INPUTS[@]}")"
if [ -n "$flagged" ]; then
  [ "$ALLOW_DIRTY" -eq 1 ] || die "tracked inputs carry an index flag (assume-unchanged or skip-worktree) that hides local changes; clear it (git update-index --no-assume-unchanged / --no-skip-worktree) or pass --allow-dirty:
$flagged"
  printf 'WARN: --allow-dirty: tracked inputs with an index flag ship their working-tree bytes:\n%s\n' "$flagged" >&2
fi
if [ -n "$dirty" ]; then
  [ "$ALLOW_DIRTY" -eq 1 ] || die "uncommitted changes to tracked inputs (${INPUTS[*]}) would ship unrecorded; commit them or pass --allow-dirty:
$dirty"
  printf 'WARN: --allow-dirty: shipping working-tree bytes of modified tracked inputs:\n%s\n' "$dirty" >&2
fi

STAGE="$(mktemp -d)"
trap 'rm -rf -- "$STAGE"' EXIT

# d. The skill payload: only from the publisher's list, checked file by file.
PAYLOAD="$STAGE/payload"; : > "$PAYLOAD"
if [ -z "$PAYLOAD_LIST" ]; then
  if [ -e "$TPL/agents/skills" ] || [ -L "$TPL/agents/skills" ]; then
    die "template/agents/skills exists but no --payload-list was given; the builder never takes the skill payload from the destination. Publish (publish-plugin.sh passes its list), or remove template/agents/skills to build the residue alone"
  fi
else
  [ -f "$PAYLOAD_LIST" ] || die "payload list not found: $PAYLOAD_LIST"
  python3 - "$PAYLOAD_LIST" "$TPL" "$PAYLOAD" <<'PY' || die "skill payload does not match --payload-list (see above)"
import hashlib, os, re, sys
lst, tpl, out = sys.argv[1:4]
errs, want = [], {}
with open(lst, encoding="utf-8", newline="\n") as fh:
    for i, line in enumerate(fh, 1):
        line = line.rstrip("\n")
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) != 2:
            errs.append(f"{lst}:{i}: expected <path> TAB <sha256>"); continue
        p, h = parts
        segs = p.split("/")
        if (not p.startswith("agents/skills/") or "" in segs or "." in segs or ".." in segs
                or "\r" in p):
            errs.append(f"{lst}:{i}: not a clean agents/skills/ path: {p!r}"); continue
        if not re.fullmatch(r"[0-9a-f]{64}", h):
            errs.append(f"{lst}:{i}: digest is not 64 lowercase hex: {p}"); continue
        if p in want:
            errs.append(f"{lst}:{i}: duplicate path: {p}"); continue
        want[p] = h
root = os.path.join(tpl, "agents", "skills")
have = set()
if os.path.lexists(root):
    if os.path.islink(root) or not os.path.isdir(root):
        errs.append("template/agents/skills is not a directory")
    else:
        for d, dirs, files in os.walk(root):
            for n in dirs + files:
                full = os.path.join(d, n)
                rel = os.path.relpath(full, tpl).replace(os.sep, "/")
                if os.path.islink(full):
                    errs.append(f"not a regular file: {rel}")
                elif n in files:
                    if os.path.isfile(full) and os.stat(full).st_nlink > 1:
                        errs.append(f"payload file has other hard links (a write elsewhere would change it): {rel}")
                    elif os.path.isfile(full):
                        have.add(rel)
                    else:
                        errs.append(f"not a regular file: {rel}")
for p in sorted(have - set(want)):
    errs.append(f"unlisted payload file: {p}")
for p in sorted(set(want) - have):
    errs.append(f"listed payload file missing: {p}")
for p in sorted(have & set(want)):
    with open(os.path.join(tpl, p), "rb") as fh:
        if hashlib.sha256(fh.read()).hexdigest() != want[p]:
            errs.append(f"payload file hash differs from the list: {p}")
    if "\n" in p or "\t" in p:
        errs.append(f"payload name contains a newline or tab: {p!r}")
for e in errs:
    print(f"  payload: {e}", file=sys.stderr)
if errs:
    sys.exit(1)
with open(out, "w", encoding="utf-8") as fh:
    fh.writelines(p + "\n" for p in sorted(want))
PY
fi

printf '#### Regenerating template/ from %s\n' "$REPO"
mkdir -p "$TPL"

# 1. Mirror the two harness trees (dotted source -> dot-less payload). Only
#    tracked files take part: git ls-files feeds a staging copy (links copied as
#    links, never followed), and the staging copy is mirrored into template/ minus
#    the per-repo overlay, the skill tree and curation-only tooling
#    (template-exclude.txt), which stay root-only so the shipped template is a
#    strict SUBSET of the root harness. The payload is stored dot-less so the
#    source harness's own Claude Code does not scan template/.claude as project
#    skills; install-harness.sh restores the dots. EXPECTED collects what the
#    manifest must list exactly: the raw names (find -print0) of the files the
#    filter selected into a second staging copy, plus the root instruction files
#    and the listed skill payload.
[ -f "$EXCLUDE_FILE" ] || die "template exclude list not found: $EXCLUDE_FILE"
git -C "$REPO" ls-files -z -- .claude .codex \
  | rsync -a --from0 --files-from=- "$REPO/" "$STAGE/src/" || die "could not stage the tracked .claude/.codex files"
EXPECTED="$STAGE/expected"
printf 'AGENTS.md\nCLAUDE.md\n' > "$EXPECTED"
mkdir -p "$STAGE/sel"
filter=(--no-links
  --exclude '/project' --exclude '/skills' --exclude '/commands' --exclude '/docs'
  --exclude '/README.md' --exclude '/settings.local.json' --exclude '/scripts'
  --exclude-from "$EXCLUDE_FILE")
for tree in claude codex; do
  if [ ! -d "$STAGE/src/.$tree" ]; then
    rm -rf -- "${TPL:?}/$tree"; note "skip .$tree (no tracked files)"; continue
  fi
  rsync -a "${filter[@]}" "$STAGE/src/.$tree/" "$STAGE/sel/$tree/"
  while IFS= read -r -d '' f; do
    case "$f" in *$'\n'*|*$'\t'*) die "a selected file name contains a newline or tab: .$tree/${f#./}" ;; esac
    printf '%s/%s\n' "$tree" "${f#./}" >> "$EXPECTED"
  done < <(cd "$STAGE/sel/$tree" && find . -type f -print0)
  rsync -a --delete "$STAGE/sel/$tree/" "$TPL/$tree/"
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

# 3-4. Root instruction files, minus their workshop-only blocks. A block runs from
#    a line `<!-- workshop-only -->` to a line `<!-- /workshop-only -->` and is
#    dropped whatever it says; an opening `<!-- workshop-only generic: TEXT -->`
#    puts TEXT (at the marker's indent) in its place. Unbalanced, nested or
#    malformed markers, or a block count other than expected, fail the build, as
#    does a marker or known workshop token left in the output.
strip_workshop() { # <in> <out> <expected-blocks>
  perl -e '
    my ($in, $out, $want) = @ARGV; my ($open, $n, $ln, @keep) = (0, 0, 0);
    open my $fh, "<", $in or die "cannot read $in\n";
    while (my $l = <$fh>) {
      $ln++;
      if ($l =~ /^(\s*)<!-- workshop-only(?: generic: (.+?))? -->\s*$/) {
        die "$in:$ln: workshop-only marker opened inside another block\n" if $open;
        $open = 1; $n++; push @keep, "$1$2\n" if defined $2; next;
      }
      if ($l =~ /^\s*<!-- \/workshop-only -->\s*$/) {
        die "$in:$ln: closing workshop-only marker without an opening one\n" unless $open;
        $open = 0; next;
      }
      die "$in:$ln: malformed workshop-only marker\n" if $l =~ /workshop-only/;
      push @keep, $l unless $open;
    }
    die "$in: workshop-only marker block never closed\n" if $open;
    die "$in: $n workshop-only marker blocks, expected $want\n" if $n != $want;
    open my $o, ">", $out or die "cannot write $out\n"; print $o @keep; close $o or die "cannot write $out\n";
  ' "$1" "$2" "$3"
}
mkdir -p "$STAGE/guides"
msg="$(strip_workshop "$REPO/AGENTS.md" "$STAGE/guides/AGENTS.md" "$WORKSHOP_BLOCKS" 2>&1)" \
  || die "workshop-only markers in AGENTS.md: $msg"
msg="$(strip_workshop "$REPO/CLAUDE.md" "$STAGE/guides/CLAUDE.md" 0 2>&1)" \
  || die "workshop-only markers in CLAUDE.md: $msg"
if hits="$(grep -nE 'workshop-only|workflow_interpreter|wf:attention|reference_tools|reference_harnesses|harness-settings\.txt|shipped set stays a strict subset' "$STAGE/guides/CLAUDE.md" "$STAGE/guides/AGENTS.md")"; then
  die "workshop-only text survived outside the marked blocks; mark it in the source:
$hits"
fi
cp "$STAGE/guides/CLAUDE.md" "$TPL/CLAUDE.md"
cp "$STAGE/guides/AGENTS.md" "$TPL/AGENTS.md"
note "copied CLAUDE.md, AGENTS.md without their $WORKSHOP_BLOCKS workshop-only blocks"

# 5. Sweep machine-local paths + example tokens in the residue and guides this
#    builder wrote, then prove nothing leaked anywhere in the template. The skill
#    payload is the publisher's: it is checked here, never rewritten, so its bytes
#    stay those --payload-list names.
for t in "$TPL/claude" "$TPL/codex" "$TPL/CLAUDE.md" "$TPL/AGENTS.md"; do
  [ ! -e "$t" ] || hp_sweep_tree "$t" || die "genericising $t failed"
done
note "swept machine-local paths + example tokens"
hp_leak_check "$TPL" || die "project/machine-specific strings leaked into template/ (see LEAK lines above)"

# 6. Payload manifest (lib/manifest.sh): per-file content hash so
#    /mvp-plugin:update can three-way merge and never clobber a repo's local
#    edits. It must list exactly the expected files: the tracked residue
#    selected in step 1, the root instruction files, and the skill payload as
#    --payload-list names it (checked in d above; empty without the option).
cat "$PAYLOAD" >> "$EXPECTED"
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
