#!/usr/bin/env bash
# publish-plugin.sh — push the source harness into this plugin.
#
# The source harness (the coding-ritual repo: .claude/skills, .claude/agents,
# rules, hooks, CLAUDE.md/AGENTS.md) is the single source of truth. This script
# copies the shippable part into the plugin per publish-manifest.txt, proves it
# is provider-neutral and project-neutral, regenerates the shipped skill-router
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
    if [ -d "$d/.claude/rules" ] && [ -d "$d/.claude/skills" ] && [ "$d" != "$PLUGIN_DIR" ]; then REPO="$d"; break; fi
    d="$(dirname "$d")"
  done
fi
[ -n "$REPO" ] && [ -d "$REPO/.claude/skills" ] || \
  die "source harness not found — run from a checkout that contains the harness, or set HARNESS_SRC=/path/to/harness"
[ -f "$MANIFEST" ] || die "missing $MANIFEST"
command -v rsync >/dev/null 2>&1 || die "rsync is required"
command -v python3 >/dev/null 2>&1 || die "python3 is required"
CATALOG="$REPO/.claude/scripts/skill-catalog.py"
[ -f "$CATALOG" ] || die "missing $CATALOG (skill-catalog generator)"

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
SOURCES=(); EXCLUDES=(); PLUGIN_OWNED=(); EXPECTS=(); PATTERNS=(); NEUTRALS=(); SKIPS=()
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
    *) die "manifest: unknown directive '$kind'" ;;
  esac
done < "$MANIFEST"
[ ${#SOURCES[@]} -gt 0 ] || die "manifest has no 'source' lines"
ok "manifest: ${#SOURCES[@]} sources, ${#EXCLUDES[@]} excludes, ${#PLUGIN_OWNED[@]} plugin-owned, ${#PATTERNS[@]} audit patterns"

# Is a top-level source entry excluded? (exact name or glob from the manifest)
is_excluded() {
  local name="$1" g
  for g in "${EXCLUDES[@]}"; do
    # shellcheck disable=SC2254
    case "$name" in $g) return 0 ;; esac
  done
  return 1
}

# --- 2. Provider-neutrality audit. -------------------------------------------
# Every shipped text line matching an audit pattern must also match a neutral
# pattern (an explicit "Claude Code: … / Codex: …" two-branch phrase) — a bare
# Claude-only instruction would dead-end on Codex, which reads the same file.
# Runs on the SHIPPED tree after the router is regenerated (step 6), so root-only
# rows in the source router never trip it; --check runs it on the source instead.
PAT_RE="$(IFS='|'; printf '%s' "${PATTERNS[*]}")"
NEU_RE="$(IFS='|'; printf '%s' "${NEUTRALS[*]}")"
is_skipped() {  # $1 = path relative to the plugin root (dest form)
  local rel="$1" sk
  for sk in "${SKIPS[@]}"; do case "$rel" in "$sk"/*|"$sk") return 0 ;; esac; done
  return 1
}
# audit_tree <abs-dir> <rel-prefix-in-dest-form> <label-root-for-messages>
audit_tree() {
  local dir="$1" prefix="$2" label_root="$3" fail=0 f rel hits
  while IFS= read -r -d '' f; do
    rel="$prefix/${f#"$dir"/}"
    is_skipped "$rel" && continue
    hits="$(grep -nE -- "$PAT_RE" "$f" 2>/dev/null | grep -vE -- "$NEU_RE" || true)"
    if [ -n "$hits" ]; then
      printf 'NOT NEUTRAL %s:\n%s\n' "${f#"$label_root"/}" "$hits" | sed 's/^/  /' >&2
      fail=1
    fi
  done < <(find "$dir" -type f \( -name '*.md' -o -name '*.sh' -o -name '*.py' -o -name '*.yaml' -o -name '*.yml' \) -print0)
  return $fail
}
if [ $CHECK -eq 1 ]; then
  audit_fail=0
  for entry in "${SOURCES[@]}"; do
    src="$REPO/${entry%% -> *}"; dest="${entry##* -> }"
    for top in "$src"/*; do
      [ -e "$top" ] || continue
      name="$(basename "$top")"
      is_excluded "$name" && continue
      [ "$name" = skill-router ] && continue   # its generated section is regenerated for the plugin
      audit_tree "$top" "$dest/$name" "$REPO" || audit_fail=1
    done
  done
  [ $audit_fail -eq 0 ] || die "provider-neutrality audit failed (source) — two-branch the lines above or fix the source"
  ok "provider-neutrality audit clean (source, minus skill-router)"
fi

# --- 3. Copy per manifest (rsync --delete; plugin-owned dirs protected). -------
rsync_args=(-a --delete)
for g in "${EXCLUDES[@]}"; do rsync_args+=(--exclude "/$g"); done
for entry in "${SOURCES[@]}"; do
  src="$REPO/${entry%% -> *}/"; dst="$PLUGIN_DIR/${entry##* -> }/"
  owned=()
  for p in "${PLUGIN_OWNED[@]}"; do
    case "$p" in "${entry##* -> }"/*) owned+=(--exclude "/${p#*/}/") ;; esac
  done
  mkdir -p "$dst"
  if [ $CHECK -eq 1 ]; then
    # skill-router/SKILL.md always differs: its generated section is rebuilt for the shipped set.
    changes="$(rsync "${rsync_args[@]}" "${owned[@]}" --checksum --dry-run --itemize-changes "$src" "$dst" | grep -v '^\.d' | grep -v ' skill-router/SKILL\.md$' || true)"
    n="$(printf '%s' "$changes" | grep -c . || true)"
    note "${entry}: $n file change(s) would be applied (skill-router/SKILL.md is always regenerated and not counted)"
    [ "$n" -gt 0 ] && printf '%s\n' "$changes" | head -40 | sed 's/^/       /'
  else
    rsync "${rsync_args[@]}" "${owned[@]}" "$src" "$dst"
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
