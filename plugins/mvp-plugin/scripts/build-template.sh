#!/usr/bin/env bash
# Regenerate the plugin's template/ RESIDUE from the source harness. The source
# harness is the single source of truth. template/ carries the residue: Claude
# hooks, settings.json and agents/*.md, Codex-native files (config.toml,
# rules/default.rules, agents/*.toml, hooks.json + hook scripts), Antigravity
# hooks (agents/hooks.json + agents/hooks/), CLAUDE.md and AGENTS.md. The skill
# tree is the publisher's payload (template/agents/skills).
#
# What it does:
#   - finds the source harness by a real .agents/skills directory next to .codex;
#   - requires AGENTS.md and CLAUDE.md to be tracked regular files, refuses a
#     selected file under a symlinked directory, and refuses uncommitted changes
#     to its tracked inputs, or index flags (assume-unchanged, skip-worktree) that
#     hide them, unless --allow-dirty;
#   - refuses, before writing anything, a link, or an entry of the wrong file
#     type, at or inside any destination it writes in template/ (claude/, codex/,
#     agents/hooks/, agents/hooks.json, AGENTS.md, CLAUDE.md, the manifest);
#   - mirrors the TRACKED files of .claude/ and .codex/ (git ls-files; ignored and
#     untracked files never ship) into template/, minus skills, commands, docs,
#     scripts, the per-repo overlay and curation-only tooling, and the tracked
#     .agents/hooks.json and .agents/hooks/ into template/agents/ (never touching
#     the skill payload beside them);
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
    -h|--help) sed -n '2,42p' "$0"; exit 0 ;;
    *) printf 'build-template FAIL: unknown argument %s\n' "$1" >&2; exit 2 ;;
  esac
  shift
done
# Blocks marked workshop-only in AGENTS.md (CLAUDE.md has none). A change to the
# count is a deliberate edit here, so a lost or extra marker fails the build.
WORKSHOP_BLOCKS=2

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
done < <(git -C "$REPO" ls-files -z -- .claude .codex .agents/hooks.json .agents/hooks)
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

# e. The template destinations this build writes hold no link and have the
#    right file types, so no write below lands outside template/ (a linked
#    agents/hooks.json could point into the skill payload).
for d in "$TPL" "$TPL/claude" "$TPL/codex" "$TPL/agents" "$TPL/agents/hooks"; do
  [ ! -L "$d" ] || die "${d#"$PLUGIN_DIR"/} is a symlink; the builder writes nothing through a link"
  [ ! -e "$d" ] || [ -d "$d" ] || die "${d#"$PLUGIN_DIR"/} exists and is not a directory"
done
for f in agents/hooks.json AGENTS.md CLAUDE.md harness-manifest.txt; do
  [ ! -L "$TPL/$f" ] || die "template/$f is a symlink; the builder writes nothing through a link"
  [ ! -e "$TPL/$f" ] || [ -f "$TPL/$f" ] || die "template/$f exists and is not a regular file"
done
# Every entry already under the mirrored trees is a regular file or a
# directory: a link would carry a write out, and a FIFO, socket or device would
# hang or break the mirror half-way.
for d in claude codex agents/hooks; do
  [ -d "$TPL/$d" ] || continue
  l="$(find "$TPL/$d" -mindepth 1 -type l -print -quit)"
  [ -z "$l" ] || die "${l#"$PLUGIN_DIR"/} is a symlink; the builder writes nothing through a link"
  l="$(find "$TPL/$d" -mindepth 1 ! -type f ! -type d -print -quit)"
  [ -z "$l" ] || die "${l#"$PLUGIN_DIR"/} is not a regular file or directory; the builder replaces only those"
done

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
git -C "$REPO" ls-files -z -- .claude .codex .agents/hooks.json .agents/hooks \
  | rsync -a --from0 --files-from=- "$REPO/" "$STAGE/src/" || die "could not stage the tracked .claude/.codex/.agents hook files"
EXPECTED="$STAGE/expected"
printf 'AGENTS.md\nCLAUDE.md\n' > "$EXPECTED"
mkdir -p "$STAGE/sel"
filter=(--no-links --prune-empty-dirs
  --exclude '/project' --exclude '/skills' --exclude '/commands' --exclude '/docs'
  --exclude '/README.md' --exclude '/settings.local.json' --exclude '/scripts'
  --exclude-from "$EXCLUDE_FILE")
for tree in claude codex; do
  [ -d "$STAGE/src/.$tree" ] || continue
  rsync -a "${filter[@]}" "$STAGE/src/.$tree/" "$STAGE/sel/$tree/"
  if [ -d "$STAGE/sel/$tree/rules/python" ]; then
    for ov in coding-style.md safety.md; do
      if [ -L "$STAGE/src/.$tree/rules/python/$ov" ]; then
        die ".$tree/rules/python/$ov is a symlink in the source; override cannot replace it"
      fi
      if [ -e "$STAGE/sel/$tree/rules/python/$ov" ] && [ ! -f "$STAGE/sel/$tree/rules/python/$ov" ]; then
        die ".$tree/rules/python/$ov is not a regular file in the source; override cannot replace it"
      fi
      cp "$OVR/python/$ov" "$STAGE/sel/$tree/rules/python/$ov"
    done
    note "generic python rules -> $tree (staged)"
  fi
  while IFS= read -r -d '' f; do
    case "$f" in *$'\n'*|*$'\t'*) die "a selected file name contains a newline or tab: .$tree/${f#./}" ;; esac
    printf '%s/%s\n' "$tree" "${f#./}" >> "$EXPECTED"
  done < <(cd "$STAGE/sel/$tree" && find . -type f -print0)
done
# Antigravity hooks: the tracked .agents/hooks.json and .agents/hooks/ only. The
# skill payload beside them (template/agents/skills) is the publisher's and is
# never touched here.
if [ -d "$STAGE/src/.agents" ]; then
  rsync -a --no-links --prune-empty-dirs --exclude '/skills' --exclude '/settings.json' --exclude '/settings.local.json' \
    --exclude '/plugins' --exclude-from "$EXCLUDE_FILE" "$STAGE/src/.agents/" "$STAGE/sel/agents/"
  while IFS= read -r -d '' f; do
    case "$f" in *$'\n'*|*$'\t'*) die "a selected file name contains a newline or tab: .agents/${f#./}" ;; esac
    printf 'agents/%s\n' "${f#./}" >> "$EXPECTED"
  done < <(cd "$STAGE/sel/agents" && find . -type f -print0)
fi
# Curation-only Codex and Antigravity hooks are stripped (step 2b's rule) in the
# staging copy, before anything is published.
strip_curation() { # <staged hooks.json> <codex|agents>
  PYTHONDONTWRITEBYTECODE=1 python3 -B - "$1" "$SCRIPT_DIR/lib/merge-settings.py" "$2" <<'PY'
# Drop a harness-* named hook (Antigravity), and any handler whose invoked script
# (parsed as the merge parses it, not a substring of its arguments) is a
# harness-* file, pruning the matcher groups, events and named hooks that empties.
import importlib.util, json, sys
path, lib, side = sys.argv[1:4]
spec = importlib.util.spec_from_file_location("merge_settings", lib)
ms = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ms)
data = ms.load(path)
if side == "agents":
    errs = ms.validate_ag_doc(data)
else:
    hooks = data.get("hooks", {}) if isinstance(data, dict) else None
    ok = isinstance(hooks, dict) and all(
        isinstance(gs, list) and all(
            isinstance(g, dict) and isinstance(g.get("hooks"), list)
            and all(isinstance(h, dict) and isinstance(h.get("command"), str) for h in g["hooks"]) for g in gs)
        for gs in hooks.values())
    errs = [] if ok else ['"hooks" does not map events to lists of groups of command hooks']
for e in errs:
    print(f"  {side}/hooks.json: {e}", file=sys.stderr)
if errs:
    sys.exit(1)
def curation(h):
    # The invoked script (through env, a full-path launcher or sh -c too) is a
    # harness-* file or sits in a harness-* folder below hooks/.
    return any(any(seg.startswith("harness-") for seg in s.split("/")[2:])
               for s, _ in ms.script_calls(h["command"], "." + side))
changed = False
def prune(obj):
    """Drop the curation handlers of one events object; True when an event went."""
    global changed
    emptied = False
    for ev in list(obj):
        val = obj[ev]
        if side == "codex" or ev in ms.AG_GROUPED_EVENTS:
            kept = []
            for g in val:
                hs = [h for h in g["hooks"] if not curation(h)]
                if len(hs) != len(g["hooks"]):
                    changed = True
                    if not hs:
                        continue
                    g = {**g, "hooks": hs}
                kept.append(g)
        elif ev in ms.AG_FLAT_EVENTS:
            kept = [h for h in val if not curation(h)]
            changed |= len(kept) != len(val)
        else:
            continue
        if kept:
            obj[ev] = kept
        elif val:
            del obj[ev]; emptied = True
    return emptied
if side == "codex":
    prune(data.get("hooks", {}))
else:
    for name in list(data):
        if name.startswith("harness-"):
            del data[name]; changed = True
        elif prune(data[name]) and not any(k in ms.AG_FLAT_EVENTS | ms.AG_GROUPED_EVENTS for k in data[name]):
            del data[name]
if changed:
    with open(path, "w") as fh:
        json.dump(data, fh, indent=2)
        fh.write("\n")
PY
}
if [ -f "$STAGE/sel/codex/hooks.json" ]; then
  strip_curation "$STAGE/sel/codex/hooks.json" codex \
    || die "codex/hooks.json: curation hooks could not be stripped (see above)"
fi
# agents/hooks.json is also validated here, then published through a fresh sibling
# temporary file renamed over the destination (never a copy onto it).
if [ -f "$STAGE/sel/agents/hooks.json" ]; then
  strip_curation "$STAGE/sel/agents/hooks.json" agents \
    || die "agents/hooks.json: curation hooks could not be stripped or it is not a valid Antigravity hooks file (see above)"
  # Genericise the staged copy, then reload it strictly: a scrub that folds
  # two hook names into one would otherwise publish duplicate-key JSON.
  hp_sweep_tree "$STAGE/sel/agents/hooks.json" || die "genericising agents/hooks.json failed"
  PYTHONDONTWRITEBYTECODE=1 python3 -B "$SCRIPT_DIR/lib/merge-settings.py" --validate "$STAGE/sel/agents/hooks.json" \
    || die "agents/hooks.json is not a valid Antigravity hooks file after genericising (see above)"
fi
# Every type conflict between an incoming path and what is already in
# template/ is refused here, before the first write below, so a build rejected for
# one leaves template/ and its manifest as they were. An incoming file never
# replaces a directory (or anything but a regular file), nor an incoming
# directory a non-directory.
for rel in claude codex agents/hooks agents/hooks.json; do
  [ -e "$STAGE/sel/$rel" ] || continue
  while IFS= read -r -d '' f; do
    f="${f#"$STAGE/sel/"}"; dst="$TPL/$f"
    [ -e "$dst" ] || [ -L "$dst" ] || continue
    if [ -d "$STAGE/sel/$f" ]; then
      { [ -d "$dst" ] && [ ! -L "$dst" ]; } || die "template/$f exists and is not a directory; the incoming one is"
    else
      { [ -f "$dst" ] && [ ! -L "$dst" ]; } || die "template/$f exists and is not a regular file; the incoming one is"
    fi
  done < <(find "$STAGE/sel/$rel" -print0)
done

# Publish the selected trees into template/.
for tree in claude codex; do
  if [ ! -d "$STAGE/src/.$tree" ]; then
    rm -rf -- "${TPL:?}/$tree"; note "skip .$tree (no tracked files)"; continue
  fi
  rsync -a --delete "$STAGE/sel/$tree/" "$TPL/$tree/"
  note "mirrored tracked .$tree -> $tree"
done
if [ -f "$STAGE/sel/agents/hooks.json" ]; then
  mkdir -p "$TPL/agents"
  tmp="$(mktemp "$TPL/agents/.hooks.json.XXXXXX")" || die "cannot stage template/agents/hooks.json"
  if ! { cp -p "$STAGE/sel/agents/hooks.json" "$tmp" && mv -f "$tmp" "$TPL/agents/hooks.json"; }; then
    rm -f "$tmp"; die "cannot publish template/agents/hooks.json"
  fi
  note "stripped curation hooks in agents/hooks.json (validated)"
else
  rm -f "$TPL/agents/hooks.json"
fi
if [ -d "$STAGE/sel/agents/hooks" ]; then
  mkdir -p "$TPL/agents"; rsync -a --delete "$STAGE/sel/agents/hooks/" "$TPL/agents/hooks/"
else
  rm -rf -- "${TPL:?}/agents/hooks"
fi
note "mirrored tracked .agents/hooks.json + .agents/hooks -> agents/"
# Residue earlier releases wrote and this build no longer does.
rm -rf -- "${TPL:?}/beads"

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
# agents/hooks.json was genericised and re-validated in staging (step 1).
for t in "$TPL/claude" "$TPL/codex" "$TPL/agents/hooks" "$TPL/CLAUDE.md" "$TPL/AGENTS.md"; do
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
n_ag=$({ find "$TPL/agents/hooks.json" "$TPL/agents/hooks" -type f 2>/dev/null || true; } | wc -l | tr -d ' ')
printf '#### template/ (residue) regenerated: %s files under claude, %s under codex, %s Antigravity hook files under agents, plus CLAUDE.md/AGENTS.md\n' "$n_claude" "$n_codex" "$n_ag"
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
