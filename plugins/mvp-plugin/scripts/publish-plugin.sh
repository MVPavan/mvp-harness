#!/usr/bin/env bash
# publish-plugin.sh — push the source harness into this plugin.
#
# The source harness (the coding-ritual repo: .claude/skills, .claude/agents,
# rules, hooks, CLAUDE.md/AGENTS.md) is the single source of truth. This script
# copies the shippable part into the plugin per publish-manifest.txt (never a
# Git-ignored file, a `drop` path or a `strip` line), proves it is
# provider-neutral and project-neutral, regenerates the shipped skill-router
# catalog and every agents/openai.yaml sidecar, rebuilds the slim template/
# residue, validates both plugin manifests, and bumps the version. It never
# commits: the human commits the plugin repo and bumps the submodule pointer.
#
#   publish-plugin.sh [--check] [--allow-dirty] [--bump patch|minor|major | --version X.Y.Z]
#                     [--smoke] [--no-template]
#
#   --check        dry run: gates + audit + what rsync WOULD change; writes nothing
#   --allow-dirty  proceed with uncommitted changes in the source harness / plugin repo
#   --bump / --version   new plugin version (all four manifests); default: no bump
#   --smoke        after publishing, install into a throwaway HOME with codex and
#                  assert discovery (needs `codex` on PATH)
#   --no-template  skip build-template.sh (residue unchanged)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
MKT_DIR="$(cd "$PLUGIN_DIR/../.." && pwd)"
MANIFEST="$PLUGIN_DIR/publish-manifest.txt"
# shellcheck source=lib/genericize.sh
. "$SCRIPT_DIR/lib/genericize.sh"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"

note() { printf '  %s\n' "$1"; }
ok()   { printf '  OK   %s\n' "$1"; }
die()  { printf 'publish FAIL: %s\n' "$1" >&2; exit 1; }

CHECK=0; ALLOW_DIRTY=0; BUMP=""; NEWVER=""; SMOKE=0; TEMPLATE=1
while [ $# -gt 0 ]; do
  case "$1" in
    --check) CHECK=1 ;;
    --allow-dirty) ALLOW_DIRTY=1 ;;
    --bump)
      [ $# -ge 2 ] || die "--bump needs patch|minor|major"
      case "$2" in patch|minor|major) BUMP="$2" ;; *) die "--bump must be patch|minor|major (got '$2')" ;; esac; shift ;;
    --version)
      [ $# -ge 2 ] || die "--version needs X.Y.Z"
      printf '%s' "$2" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || die "--version must be X.Y.Z (got '$2')"; NEWVER="$2"; shift ;;
    --smoke) SMOKE=1 ;;
    --no-template) TEMPLATE=0 ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
  shift
done

# --- Locate the source harness (same rule as build-template.sh). --------------
REPO="${HARNESS_SRC:-}"
if [ -z "$REPO" ]; then
  d="$(dirname "$PLUGIN_DIR")"
  while [ "$d" != "/" ]; do
    # A migrated candidate refuses before the legacy markers are required or the search climbs past it.
    if why="$(hp_agents_layout_refusal "$d")"; then die "$why"; fi
    if [ -d "$d/.claude/rules" ] && [ -d "$d/.claude/skills" ] && [ "$d" != "$PLUGIN_DIR" ]; then REPO="$d"; break; fi
    d="$(dirname "$d")"
  done
fi
# Before anything is written, --check included (hp_agents_layout_refusal, lib/common.sh).
if [ -n "$REPO" ] && why="$(hp_agents_layout_refusal "$REPO")"; then die "$why"; fi
[ -n "$REPO" ] && [ -d "$REPO/.claude/skills" ] || \
  die "source harness not found — run from a checkout that contains the harness, or set HARNESS_SRC=/path/to/harness"
[ -f "$MANIFEST" ] || die "missing $MANIFEST"
command -v rsync >/dev/null 2>&1 || die "rsync is required"
command -v python3 >/dev/null 2>&1 || die "python3 is required"
CATALOG="$REPO/.claude/scripts/skill-catalog.py"
[ -f "$CATALOG" ] || die "missing $CATALOG (skill-catalog generator)"
# Git decides which source files are ignored (__pycache__, *.pyc, …); without it
# they would ship silently.
[ "$(git -C "$REPO" rev-parse --is-inside-work-tree 2>/dev/null)" = true ] || \
  die "source harness $REPO is not a Git checkout: cannot tell its Git-ignored files from shipped ones"

printf '#### publish-plugin: %s -> %s%s\n' "$REPO" "$PLUGIN_DIR" "$([ $CHECK -eq 1 ] && printf ' (CHECK — dry run)')"

# --- 0. Gates: clean trees, source commit. ------------------------------------
SRC_COMMIT="$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo unknown)"
dirty_src="$(git -C "$REPO" status --porcelain -- .claude AGENTS.md CLAUDE.md .beads/beads.md 2>/dev/null | grep -v '^?? ' || true)"
dirty_plg="$(git -C "$MKT_DIR" status --porcelain 2>/dev/null || true)"
if [ -n "$dirty_src" ] || [ -n "$dirty_plg" ]; then
  if [ $ALLOW_DIRTY -eq 1 ]; then
    note "WARN dirty tree(s) (allowed by --allow-dirty):"
    [ -n "$dirty_src" ] && printf '%s\n' "$dirty_src" | sed 's/^/       source: /'
    [ -n "$dirty_plg" ] && printf '%s\n' "$dirty_plg" | sed 's/^/       plugin: /'
  else
    [ -n "$dirty_src" ] && printf '%s\n' "$dirty_src" | sed 's/^/  source: /' >&2
    [ -n "$dirty_plg" ] && printf '%s\n' "$dirty_plg" | sed 's/^/  plugin: /' >&2
    die "uncommitted changes in the source harness and/or plugin repo — commit them, or pass --allow-dirty"
  fi
fi
ok "source harness @ $SRC_COMMIT"

# --- 1. Parse the manifest. ---------------------------------------------------
SOURCES=(); EXCLUDES=(); PLUGIN_OWNED=(); EXPECTS=(); PATTERNS=(); NEUTRALS=(); SKIPS=(); DROPS=(); STRIPS=()
while IFS= read -r line; do
  # A comment is a `#` at line start or after whitespace — never strip `#` inside a regex token.
  line="$(printf '%s' "$line" | sed -E 's/(^|[[:space:]])#.*$//; s/[[:space:]]*$//')"
  [ -z "$line" ] && continue
  kind="${line%% *}"; rest="$(printf '%s' "${line#* }" | sed 's/^[[:space:]]*//')"
  case "$kind" in
    source)  SOURCES+=("$rest") ;;
    exclude) EXCLUDES+=("$rest") ;;
    plugin)  PLUGIN_OWNED+=("${rest%/}") ;;
    expect)  EXPECTS+=("$rest") ;;
    pattern) PATTERNS+=("$rest") ;;
    neutral) NEUTRALS+=("$rest") ;;
    skip)    SKIPS+=("${rest%/}") ;;
    drop)    DROPS+=("${rest%/}") ;;
    strip)   STRIPS+=("$rest") ;;   # "<dest-file> <line-prefix>"
    *) die "manifest: unknown directive '$kind'" ;;
  esac
done < "$MANIFEST"
[ ${#SOURCES[@]} -gt 0 ] || die "manifest has no 'source' lines"
ok "manifest: ${#SOURCES[@]} sources, ${#EXCLUDES[@]} excludes, ${#PLUGIN_OWNED[@]} plugin-owned, ${#DROPS[@]} drops, ${#STRIPS[@]} strips, ${#PATTERNS[@]} audit patterns"

# Every temp file is registered here and removed on exit, whatever the exit path.
# RO_DIR/RO_MODE: a read-only copied dir opened for a strip, restored here too.
TMPS=(); EMPTY=""; RO_DIR=""; RO_MODE=""
cleanup() {
  [ ${#TMPS[@]} -eq 0 ] || rm -f -- "${TMPS[@]}"
  [ -z "$EMPTY" ] || rmdir -- "$EMPTY" 2>/dev/null || true
  [ -z "$RO_DIR" ] || chmod "$RO_MODE" "$RO_DIR" 2>/dev/null || true
}
trap cleanup EXIT
new_tmp() { REPLY="$(mktemp ${1:+"$1"})"; TMPS+=("$REPLY"); }  # [template]; never call in $( )

# locate <dest-rel-path>: LOC_BASE = the source dir it is copied from, LOC_REL = the path below it.
locate() {
  local rel="$1" entry dest
  for entry in "${SOURCES[@]}"; do
    dest="${entry##* -> }"
    case "$rel" in "$dest"/*) LOC_BASE="$REPO/${entry%% -> *}"; LOC_REL="${rel#"$dest"/}"; return 0 ;; esac
  done
  return 1
}
# has_symlink <base> <rel>: is any component of <rel>, walked from <base>, a symlink?
has_symlink() {
  local p="$1" rest="$2" c
  while [ -n "$rest" ]; do
    c="${rest%%/*}"; p="$p/$c"
    [ -L "$p" ] && return 0
    [ "$rest" = "$c" ] && break
    rest="${rest#*/}"
  done
  return 1
}
# strip_count / strip_apply <file> <prefix>: lines that START with the literal prefix.
strip_count() { P="$2" awk 'index($0, ENVIRON["P"]) == 1 { n++ } END { print n + 0 }' "$1"; }
strip_apply() { P="$2" awk 'index($0, ENVIRON["P"]) != 1' "$1"; }
strip_prefix_for() {  # $1 = dest-rel path; prints the strip prefix, or fails
  local s; for s in "${STRIPS[@]}"; do [ "${s%% *}" = "$1" ] && { printf '%s' "${s#* }"; return 0; }; done; return 1
}
# strip_write <abs-file> <prefix>: replace the shipped copy with a NEW file (same
# mode) holding the stripped text. Writing a temp and renaming it never opens the
# old copy, so a read-only copy works and nothing it might point at changes. The
# rename needs a writable parent: rsync -a copies a read-only source dir's mode,
# so that copy gets owner-write for the swap and its exact mode back after (the
# EXIT trap restores it on any failure).
file_mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
strip_write() {
  local f="$1" dir tmp
  dir="$(dirname "$f")"
  if [ ! -w "$dir" ]; then
    RO_MODE="$(file_mode "$dir")"; RO_DIR="$dir"
    chmod u+w "$dir"
  fi
  new_tmp "$dir/.strip.XXXXXX"; tmp="$REPLY"
  strip_apply "$f" "$2" > "$tmp"
  chmod "$(file_mode "$f")" "$tmp"
  mv -f "$tmp" "$f"
  if [ -n "$RO_DIR" ]; then chmod "$RO_MODE" "$RO_DIR"; RO_DIR=""; fi
}
is_dropped() {  # $1 = dest-rel path
  local d; for d in "${DROPS[@]}"; do case "$1" in "$d"|"$d"/*) return 0 ;; esac; done; return 1
}
# Root-only content declared in the manifest must exist where declared, so a
# renamed path or a reworded line stops the publish instead of leaking.
for d in "${DROPS[@]}"; do
  locate "$d" || die "manifest: drop '$d' is under no 'source' destination"
  [ -e "$LOC_BASE/$LOC_REL" ] || die "manifest: drop '$d' not found in the source ($LOC_BASE/$LOC_REL): fix the manifest"
done
strip_files=()
for i in "${!STRIPS[@]}"; do
  st="${STRIPS[$i]}"; f="${st%% *}"; pfx="$(printf '%s' "${st#"$f"}" | sed 's/^[[:space:]]*//')"
  [ -n "$pfx" ] && [ "$pfx" != "$st" ] || die "manifest: strip needs '<dest-file> <line-prefix>' (got '$st')"
  for g in "${strip_files[@]}"; do
    [ "$g" != "$f" ] || die "manifest: more than one strip for $f; one strip per file is supported: merge them or move the lines"
  done
  strip_files+=("$f")
  locate "$f" || die "manifest: strip '$f' is under no 'source' destination"
  ! has_symlink "$LOC_BASE" "$LOC_REL" || \
    die "manifest: strip file '$f' is, or sits under, a symlink in the source; the copy would keep the link and a strip could write through it: make it a regular path"
  [ -f "$LOC_BASE/$LOC_REL" ] || die "manifest: strip file '$f' not found in the source ($LOC_BASE/$LOC_REL)"
  ! is_dropped "$f" || die "manifest: strip file '$f' is also dropped, so it never ships"
  [ "$(strip_count "$LOC_BASE/$LOC_REL" "$pfx")" -gt 0 ] || \
    die "manifest: strip line not found in $f (no line starts with '$pfx'): it was reworded or removed; fix the manifest"
  STRIPS[i]="$f $pfx"   # normalised: one space, so "${st#* }" is the prefix
done

# --- 1b. What each source may ship: rsync filters shared by audit and copy. ----
# Git-ignored source files and `drop` paths are hidden with `H` rules: `H` hides
# on the sending side only, so --delete also clears copies a past publish left.
# Plugin-owned dirs stay --exclude, which also protects them on the receiver.
# Every path is a LITERAL filter rule, never a pattern (rsync_literal).
# rsync_literal <path>: sets REPLY to the path as a literal rsync pattern. With
# no wildcard (*?[) rsync compares a rule literally and a backslash is plain;
# with one, backslash escapes, so escape \ first, then * ? [.
rsync_literal() {
  local p="$1"
  case "$p" in
    *[*?[]*) p="${p//\\/\\\\}"; p="${p//\*/\\*}"; p="${p//\?/\\?}"; p="${p//\[/\\[}" ;;
  esac
  REPLY="$p"
}
rsync_args=(-a --delete)
for g in "${EXCLUDES[@]}"; do rsync_args+=(--exclude "/$g"); done
owned_for() {  # $1 = dest; sets OWNED to the --exclude args of its plugin-owned dirs
  local p; OWNED=()
  for p in "${PLUGIN_OWNED[@]}"; do case "$p" in "$1"/*) OWNED+=(--exclude "/${p#*/}/") ;; esac; done
}
HIDES=()   # HIDES[i] = the `H` rule file for SOURCES[i]; all built before anything is copied
for i in "${!SOURCES[@]}"; do
  srel="${SOURCES[$i]%% -> *}"; dest="${SOURCES[$i]##* -> }"
  new_tmp; HIDES[i]="$REPLY"
  new_tmp; list="$REPLY"
  git -C "$REPO" ls-files -z --others --ignored --exclude-standard --directory -- "$srel" > "$list" \
    || die "cannot list Git-ignored files under $srel"
  while IFS= read -r -d '' p; do
    case "$p" in *$'\n'*|*$'\r'*)
      die "Git-ignored path under $srel has a newline or carriage return in its name, which an rsync filter line cannot hold: rename or delete it" ;;
    esac
    # Git names the source dir itself (or a parent) when all of it is ignored:
    # there is then no path below it to hide, so refuse rather than ship it all.
    case "$p" in "$srel"/?*) ;; *)
      die "Git ignores the whole source directory $srel (it lists '$p'): un-ignore it in the source harness, or fix the manifest's 'source' line" ;;
    esac
    rsync_literal "${p#"$srel"/}"; printf 'H /%s\n' "$REPLY" >> "${HIDES[$i]}"
  done < "$list"
  for d in "${DROPS[@]}"; do
    case "$d" in "$dest"/*) rsync_literal "${d#"$dest"/}"; printf 'H /%s\n' "$REPLY" >> "${HIDES[$i]}" ;; esac
  done
done

# --- 2. Provider-neutrality audit. -------------------------------------------
# Every shipped text line matching an audit pattern must also match a neutral
# pattern (an explicit "Claude Code: … / Codex: …" two-branch phrase) — a bare
# Claude-only instruction would dead-end on Codex, which reads the same file.
# Runs on the SHIPPED tree after the router is regenerated (step 6), so root-only
# rows in the source router never trip it; --check runs it on the source instead,
# over exactly the files the copy would ship (same rsync filters), strips applied.
PAT_RE="$(IFS='|'; printf '%s' "${PATTERNS[*]}")"
NEU_RE="$(IFS='|'; printf '%s' "${NEUTRALS[*]}")"
is_skipped() {  # $1 = path relative to the plugin root (dest form)
  local rel="$1" sk
  for sk in "${SKIPS[@]}"; do case "$rel" in "$sk"/*|"$sk") return 0 ;; esac; done
  return 1
}
is_audited() { case "$1" in *.md|*.sh|*.py|*.yaml|*.yml) return 0 ;; esac; return 1; }
# audit_file <abs-file> <rel-in-dest-form> <label-root-for-messages>
audit_file() {
  local f="$1" rel="$2" label_root="$3" hits pfx
  is_skipped "$rel" && return 0
  is_dropped "$rel" && return 0
  if pfx="$(strip_prefix_for "$rel")"; then
    hits="$(strip_apply "$f" "$pfx" | grep -nE -- "$PAT_RE" 2>/dev/null | grep -vE -- "$NEU_RE" || true)"
  else
    hits="$(grep -nE -- "$PAT_RE" "$f" 2>/dev/null | grep -vE -- "$NEU_RE" || true)"
  fi
  [ -z "$hits" ] && return 0
  printf 'NOT NEUTRAL %s:\n%s\n' "${f#"$label_root"/}" "$hits" | sed 's/^/  /' >&2
  return 1
}
# audit_tree <abs-dir> <rel-prefix-in-dest-form> <label-root-for-messages>
audit_tree() {
  local dir="$1" prefix="$2" label_root="$3" fail=0 f
  while IFS= read -r -d '' f; do
    audit_file "$f" "$prefix/${f#"$dir"/}" "$label_root" || fail=1
  done < <(find "$dir" -type f \( -name '*.md' -o -name '*.sh' -o -name '*.py' -o -name '*.yaml' -o -name '*.yml' \) -print0)
  return $fail
}
if [ $CHECK -eq 1 ]; then
  audit_fail=0
  EMPTY="$(mktemp -d)"
  for i in "${!SOURCES[@]}"; do
    srel="${SOURCES[$i]%% -> *}"; dest="${SOURCES[$i]##* -> }"
    owned_for "$dest"
    new_tmp; list="$REPLY"; new_tmp; names="$REPLY"
    # The files a real copy would send: a dry run into an empty dir, same filters.
    rsync "${rsync_args[@]}" "${OWNED[@]}" --filter="merge ${HIDES[$i]}" --dry-run --out-format='%n' \
      "$REPO/$srel/" "$EMPTY/" > "$list" || die "cannot list the files $srel would ship"
    # rsync prints a name byte it will not show raw (a control character, or the
    # backslash of a literal "\#") as \#ooo octal, so each printed line is one
    # name; decode them exactly and pass them on NUL-separated.
    python3 -c 'import re, sys
for line in sys.stdin.buffer.read().split(b"\n"):
    if line:
        sys.stdout.buffer.write(re.sub(rb"\\#([0-7]{3})", lambda m: bytes([int(m.group(1), 8)]), line) + b"\0")' \
      < "$list" > "$names" || die "cannot decode the file list for $srel"
    while IFS= read -r -d '' name; do
      case "$name" in */) continue ;; esac
      f="$REPO/$srel/$name"
      # Every listed entry must resolve: an unresolved one would be a silent hole.
      [ -e "$f" ] || [ -L "$f" ] || die "--check cannot resolve '$name' from rsync's file list under $srel: the audit would miss it"
      case "$name" in skill-router/*) continue ;; esac   # regenerated for the plugin
      is_audited "$name" || continue
      [ -f "$f" ] && [ ! -L "$f" ] || continue   # the shipped audit reads regular files only
      audit_file "$f" "$dest/$name" "$REPO" || audit_fail=1
    done < "$names"
  done
  [ $audit_fail -eq 0 ] || die "provider-neutrality audit failed (source) — two-branch the lines above or fix the source"
  ok "provider-neutrality audit clean (source files that would ship, minus skill-router)"
fi

# --- 3. Copy per manifest (rsync --delete; plugin-owned dirs protected). -------
for i in "${!SOURCES[@]}"; do
  entry="${SOURCES[$i]}"; srel="${entry%% -> *}"; dest="${entry##* -> }"
  src="$REPO/$srel/"; dst="$PLUGIN_DIR/$dest/"
  owned_for "$dest"
  mkdir -p "$dst"
  if [ $CHECK -eq 1 ]; then
    # skill-router/SKILL.md always differs: its generated section is rebuilt for the shipped set.
    changes="$(rsync "${rsync_args[@]}" "${OWNED[@]}" --filter="merge ${HIDES[$i]}" --checksum --dry-run --itemize-changes "$src" "$dst" | grep -v '^\.d' | grep -v ' skill-router/SKILL\.md$' || true)"
    # A `strip` file changes iff its stripped source differs from the plugin copy.
    for st in "${STRIPS[@]}"; do
      f="${st%% *}"; case "$f" in "$dest"/*) ;; *) continue ;; esac
      r="${f#"$dest"/}"
      changes="$(printf '%s\n' "$changes" | R="$r" awk 'NF && substr($0, 13) != ENVIRON["R"]')"
      if ! strip_apply "$src$r" "${st#* }" | cmp -s - "$dst$r"; then
        changes="$(printf '%s\n>f(strip)   %s' "$changes" "$r" | grep . || true)"
      fi
      note "strip: $(strip_count "$src$r" "${st#* }") line(s) starting '${st#* }' would be removed from $f"
    done
    for d in "${DROPS[@]}"; do case "$d" in "$dest"/*) note "drop: $d would not ship" ;; esac; done
    n="$(printf '%s' "$changes" | grep -c . || true)"
    note "${entry}: $n file change(s) would be applied (skill-router/SKILL.md is always regenerated and not counted)"
    [ "$n" -gt 0 ] && printf '%s\n' "$changes" | head -40 | sed 's/^/       /'
  else
    rsync "${rsync_args[@]}" "${OWNED[@]}" --filter="merge ${HIDES[$i]}" "$src" "$dst"
    for st in "${STRIPS[@]}"; do
      f="${st%% *}"; case "$f" in "$dest"/*) ;; *) continue ;; esac
      ! has_symlink "$PLUGIN_DIR" "$f" || die "refusing to strip $f: it, or a directory above it, is a symlink in the plugin"
      strip_write "$PLUGIN_DIR/$f" "${st#* }"
      ok "stripped root-only line(s) from $f"
    done
    ok "synced ${entry}"
  fi
done

if [ $CHECK -eq 1 ]; then
  printf '#### publish-plugin --check done (nothing written)\n'
  exit 0
fi

# --- 4. Counts the manifest asserts. ------------------------------------------
for e in "${EXPECTS[@]}"; do
  rel="${e%% *}"; want="$(printf '%s' "${e#* }" | tr -d ' ')"
  got="$(find "$PLUGIN_DIR/$rel" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')"
  [ "$got" = "$want" ] || die "expect $rel $want, found $got — update publish-manifest.txt if the change is intended"
  ok "$rel: $got entries (as expected)"
done

# --- 5. Shipped skill-router catalog + agents/openai.yaml sidecars. -------------
# The generated section must list only SHIPPED skills (the source router also
# lists root-only curation skills), and every shipped skill — including the
# plugin-owned ones — needs its Codex policy sidecar.
python3 "$CATALOG" --root "$REPO" --skills-dir "$PLUGIN_DIR/skills" --write | sed 's/^/  /'
python3 "$CATALOG" --root "$REPO" --skills-dir "$PLUGIN_DIR/skills" --check | sed 's/^/  /' \
  || die "skill-catalog --check failed on the shipped skills"
ok "shipped router catalog + sidecars current"
audit_fail=0
for entry in "${SOURCES[@]}"; do
  dest="${entry##* -> }"
  audit_tree "$PLUGIN_DIR/$dest" "$dest" "$PLUGIN_DIR" || audit_fail=1
done
[ $audit_fail -eq 0 ] || die "provider-neutrality audit failed on the shipped tree — two-branch the lines above (Claude Code: … / Codex: …) in the source, then re-publish"
ok "provider-neutrality audit clean (shipped tree)"

# --- 6. Genericise + leak check the shipped trees. ------------------------------
for entry in "${SOURCES[@]}"; do hp_sweep_tree "$PLUGIN_DIR/${entry##* -> }"; done
for entry in "${SOURCES[@]}"; do hp_leak_check "$PLUGIN_DIR/${entry##* -> }" || die "project/machine-specific strings in ${entry##* -> } (see LEAK lines)"; done
ok "no project/machine-specific strings in shipped trees"

# --- 7. Residue template. -----------------------------------------------------
if [ $TEMPLATE -eq 1 ]; then
  HARNESS_SRC="$REPO" bash "$SCRIPT_DIR/build-template.sh" | sed 's/^/  /'
  ok "template/ rebuilt"
fi

# --- 8. Manifest validation. --------------------------------------------------
for j in "$PLUGIN_DIR/.claude-plugin/plugin.json" "$PLUGIN_DIR/.codex-plugin/plugin.json" \
         "$MKT_DIR/.claude-plugin/marketplace.json" "$MKT_DIR/.agents/plugins/marketplace.json"; do
  python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$j" || die "invalid JSON: $j"
done
ok "four manifests parse"
for j in "$PLUGIN_DIR/.claude-plugin/plugin.json" "$PLUGIN_DIR/.codex-plugin/plugin.json" \
         "$MKT_DIR/.claude-plugin/marketplace.json" "$MKT_DIR/.agents/plugins/marketplace.json"; do
  hp_leak_check "$j" || die "project/machine-specific string in $j"
done
ok "no project/machine-specific strings in the manifests"
if command -v claude >/dev/null 2>&1; then
  claude plugin validate "$PLUGIN_DIR" >/dev/null 2>&1 && ok "claude plugin validate" || die "claude plugin validate failed: run 'claude plugin validate $PLUGIN_DIR'"
else
  note "WARN claude CLI not on PATH — skipped 'claude plugin validate'"
fi

# --- 9. Version bump (all four manifests, atomically via python). ---------------
if [ -n "$BUMP$NEWVER" ]; then
  NEWVER="$(python3 - "$PLUGIN_DIR" "$MKT_DIR" "$BUMP" "$NEWVER" <<'PY'
import json, sys
plugin, mkt, bump, explicit = sys.argv[1:5]
files = [f"{plugin}/.claude-plugin/plugin.json", f"{plugin}/.codex-plugin/plugin.json",
         f"{mkt}/.claude-plugin/marketplace.json", f"{mkt}/.agents/plugins/marketplace.json"]
cur = json.load(open(files[0]))["version"]
if explicit:
    new = explicit
else:
    major, minor, patch = (int(x) for x in cur.split("."))
    new = {"major": f"{major+1}.0.0", "minor": f"{major}.{minor+1}.0", "patch": f"{major}.{minor}.{patch+1}"}[bump]
datas = [json.load(open(f)) for f in files]
for f, d in zip(files, datas):
    if "plugins" in d:
        for p in d["plugins"]:
            if p["name"] == "mvp-plugin":
                p["version"] = new
    else:
        d["version"] = new
for f, d in zip(files, datas):  # write only after every file parsed and mutated
    with open(f, "w") as fh:
        json.dump(d, fh, indent=2, ensure_ascii=False); fh.write("\n")
print(new)
PY
)"
  ok "version -> $NEWVER (plugin.json x2, marketplace.json x2)"
fi
VERSION="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$PLUGIN_DIR/.claude-plugin/plugin.json")"

# --- 10. Provenance stamp. ----------------------------------------------------
{
  printf '# publish-info — written by scripts/publish-plugin.sh; do not edit.\n'
  printf 'plugin-version\t%s\n' "$VERSION"
  printf 'source-commit\t%s\n' "$SRC_COMMIT"
  printf 'published-at\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf 'skills\t%s\n' "$(find "$PLUGIN_DIR/skills" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
  printf 'agents\t%s\n' "$(find "$PLUGIN_DIR/agents" -mindepth 1 -maxdepth 1 -type f | wc -l | tr -d ' ')"
} > "$PLUGIN_DIR/publish-info.txt"
ok "publish-info.txt stamped (source $SRC_COMMIT, v$VERSION)"

# --- 11. Optional Codex smoke in a throwaway HOME. ------------------------------
if [ $SMOKE -eq 1 ]; then
  bash "$SCRIPT_DIR/smoke-codex.sh" "$MKT_DIR" | sed 's/^/  /' || die "codex smoke failed"
fi

printf '#### publish-plugin done — v%s from %s. Review `git -C %s status`, commit the plugin repo, then bump the submodule pointer.\n' "$VERSION" "$SRC_COMMIT" "$MKT_DIR"
