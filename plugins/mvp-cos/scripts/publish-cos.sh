#!/usr/bin/env bash
# publish-cos.sh — publish the canonical COS runtime (`cos/`) and external profile
# (`cos/profile/`, strictly outside `.agents/skills/`) from the workshop into mvp-cos.
#
#   publish-cos.sh [--check] [--allow-dirty]
#
#   --check        dry run: gates + staging + scrub + leak audit + diff summary; writes nothing
#   --allow-dirty  proceed with uncommitted changes in the source workshop / plugin repo
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
MKT_DIR="$(cd "$PLUGIN_DIR/../.." && pwd)"
MANIFEST="$PLUGIN_DIR/publish-manifest.txt"
SHARED_LIB="$MKT_DIR/plugins/mvp-plugin/scripts/lib"

# shellcheck source=../../mvp-plugin/scripts/lib/genericize.sh
. "$SHARED_LIB/genericize.sh"
# shellcheck source=../../mvp-plugin/scripts/lib/common.sh
. "$SHARED_LIB/common.sh"

note() { printf '  %s\n' "$1"; }
ok()   { printf '  OK   %s\n' "$1"; }
die()  { printf 'publish-cos FAIL: %s\n' "$1" >&2; exit 1; }

CHECK=0; ALLOW_DIRTY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --check) CHECK=1 ;;
    --allow-dirty) ALLOW_DIRTY=1 ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
  shift
done

is_source() { [ -d "$1/cos/profile" ] && [ ! -L "$1/cos" ] && [ ! -L "$1/cos/profile" ] && [ -f "$1/$HP_SCRUB_REL" ]; }

REPO="${HARNESS_SRC:-}"
if [ -z "$REPO" ]; then
  d="$(dirname "$PLUGIN_DIR")"
  while [ "$d" != "/" ]; do
    if [ "$d" != "$PLUGIN_DIR" ] && is_source "$d"; then REPO="$d"; break; fi
    d="$(dirname "$d")"
  done
fi
[ -n "$REPO" ] && is_source "$REPO" || \
  die "source workshop with cos/profile and publish-scrub.txt not found — set HARNESS_SRC=/path/to/workshop"
[ -f "$MANIFEST" ] || die "missing $MANIFEST"
command -v rsync >/dev/null 2>&1 || die "rsync is required"
command -v python3 >/dev/null 2>&1 || die "python3 is required"
[ "$(git -C "$REPO" rev-parse --is-inside-work-tree 2>/dev/null)" = true ] || \
  die "source workshop $REPO is not a Git checkout"

hp_load_scrub "$REPO" || die "cannot scrub without workshop publish-scrub.txt"
SETTINGS="$REPO/.repo-context/harness-settings.txt"
[ -f "$SETTINGS" ] || die "missing $SETTINGS"
# Parse & validate raw upstream bytes directly from harness-settings.txt BEFORE any shell conversion
# (rejecting embedded CR, NUL, non-ASCII, bad port, invalid RFC 1123 labels, localhost/.localhost, numeric/IP hosts).
UPSTREAM="$(python3 -B - "$SETTINGS" <<'PY' 2>&1
import ipaddress, re, socket, sys
from pathlib import Path
from urllib.parse import urlsplit

data = Path(sys.argv[1]).read_bytes()
raw_val = None
for raw_line in data.split(b"\n"):
    # Allow at most a single trailing CR at EOL (CRLF); embedded CR anywhere else is rejected below
    if raw_line.endswith(b"\r"):
        raw_line = raw_line[:-1]
    if raw_line.startswith(b"upstream\t"):
        raw_val = raw_line[len(b"upstream\t"):]
        break
if raw_val is None or raw_val == b"":
    sys.exit("harness-settings.txt has no 'upstream<TAB><url>' line")
if b"\x00" in raw_val or b"\r" in raw_val or b"\n" in raw_val:
    sys.exit("upstream contains NUL or embedded CR/LF bytes")
try:
    raw = raw_val.decode("ascii", errors="strict")
except UnicodeDecodeError:
    sys.exit("upstream contains non-ASCII or invalid UTF-8 bytes")
if any(ch.isspace() or ord(ch) < 33 or ord(ch) > 126 for ch in raw):
    sys.exit("upstream contains whitespace or control characters")
u = urlsplit(raw)
if u.scheme != "https":
    sys.exit("upstream scheme must be https")
if u.username is not None or u.password is not None:
    sys.exit("upstream URL must not contain userinfo")
if u.query or u.fragment:
    sys.exit("upstream URL must not contain query or fragment")
try:
    _ = u.port
except ValueError:
    sys.exit("upstream URL has invalid port")
host = (u.hostname or "").lower()
if not host or host.startswith(".") or host.endswith(".") or ".." in host:
    sys.exit("upstream hostname is malformed")
labels = host.split(".")
if len(labels) < 2:
    sys.exit("upstream hostname must be a public multi-label domain")
label_re = re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$")
if not all(label_re.match(lb) for lb in labels):
    sys.exit("upstream hostname contains invalid domain label")
tld = labels[-1]
if not (re.match(r"^[a-z]{2,}$", tld) or (tld.startswith("xn--") and len(tld) > 4)):
    sys.exit("upstream TLD must be a valid alphabetic or punycode TLD")
if host == "localhost" or host.endswith(".localhost") or host == "localhost.localdomain":
    sys.exit("upstream hostname must not be localhost")
try:
    ipaddress.ip_address(host)
    sys.exit("upstream hostname must not be a literal IP address")
except ValueError:
    pass
try:
    socket.inet_aton(host)
    sys.exit("upstream hostname must not be a numeric IPv4 address")
except OSError:
    pass
if not u.path or u.path == "/":
    sys.exit("upstream URL must include a repository path")
print(raw)
PY
)" || { _hp_emit_redacted_err "$UPSTREAM"; die "invalid upstream URL in $SETTINGS"; }

printf '#### publish-cos: %s -> %s%s\n' "$REPO" "$PLUGIN_DIR" "$([ $CHECK -eq 1 ] && printf ' (CHECK — dry run)')"

# --- 0. Clean-tree & index-flag gates -----------------------------------------
# Helper: extract raw NUL-delimited Git porcelain entries (never octal-escaped!) so redaction sees true UTF-8 paths.
git_dirty_lines() {
  local repo_dir="$1" include_untracked="$2"; shift 2
  python3 -B - "$repo_dir" "$include_untracked" "$@" <<'PY'
import subprocess, sys
repo, inc_u, paths = sys.argv[1], sys.argv[2] == "1", sys.argv[3:]
p = subprocess.run(
    ["git", "-C", repo, "status", "--porcelain", "-z", "--", *paths],
    capture_output=True,
    check=False,
)
if p.returncode != 0:
    err = p.stderr.decode("utf-8", errors="replace").strip()
    print(err or f"git status exited {p.returncode}", file=sys.stderr)
    sys.exit(p.returncode)
chunks = p.stdout.split(b"\x00")
i = 0
while i < len(chunks):
    entry = chunks[i]
    i += 1
    if not entry:
        continue
    text = entry.decode("utf-8", errors="replace")
    xy = text[:2]
    if xy == "??" and not inc_u:
        continue
    # Renamed/copied entries have a second NUL-terminated path
    if xy and (xy[0] in "RC" or xy[1] in "RC"):
        if i < len(chunks):
            orig = chunks[i].decode("utf-8", errors="replace")
            i += 1
            print(f"{text} <- {orig}")
            continue
    print(text)
PY
}

SRC_COMMIT="$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo unknown)"
SRC_INPUTS=(cos .repo-context/harness-settings.txt "$HP_SCRUB_REL")
rc=0
dirty_src="$(git_dirty_lines "$REPO" 0 "${SRC_INPUTS[@]}" 2>&1)" || rc=$?
if [ "$rc" -ne 0 ]; then
  _hp_emit_redacted_err "git status failed in source workshop: $dirty_src"
  die "git status failed in source workshop"
fi
flagged_src="$(hp_index_flagged "$REPO" "${SRC_INPUTS[@]}")"
if [ -n "$flagged_src" ] && [ $ALLOW_DIRTY -ne 1 ]; then
  _hp_emit_redacted_err "$(printf '%s\n' "$flagged_src" | sed 's/^/  source: /')"
  die "tracked COS inputs carry an index flag; clear it or pass --allow-dirty"
fi
rc=0
dirty_plg="$(git_dirty_lines "$MKT_DIR" 1 plugins/mvp-cos 2>&1)" || rc=$?
if [ "$rc" -ne 0 ]; then
  _hp_emit_redacted_err "git status failed in plugin marketplace: $dirty_plg"
  die "git status failed in plugin marketplace"
fi
if { [ -n "$dirty_src" ] || [ -n "$dirty_plg" ]; } && [ $ALLOW_DIRTY -ne 1 ]; then
  [ -n "$dirty_src" ] && _hp_emit_redacted_err "$(printf '%s\n' "$dirty_src" | sed 's/^/  source: /')"
  [ -n "$dirty_plg" ] && _hp_emit_redacted_err "$(printf '%s\n' "$dirty_plg" | sed 's/^/  plugin: /')"
  die "uncommitted changes in source cos/ or plugins/mvp-cos — commit or pass --allow-dirty"
fi
SRC_PROV="$SRC_COMMIT"
if [ -n "$dirty_src" ] || [ -n "$flagged_src" ]; then
  SRC_PROV="${SRC_COMMIT}-dirty"
fi
ok "source workshop @ $SRC_PROV"

# --- 1. Parse publish-manifest.txt --------------------------------------------
SOURCES=(); EXPECTS=()
while IFS= read -r line; do
  line="$(printf '%s' "$line" | sed -E 's/(^|[[:space:]])#.*$//; s/[[:space:]]*$//')"
  [ -z "$line" ] && continue
  kind="${line%% *}"; rest="$(printf '%s' "${line#* }" | sed 's/^[[:space:]]*//')"
  case "$kind" in
    source) SOURCES+=("$rest") ;;
    expect) EXPECTS+=("$rest") ;;
    *) die "manifest: unknown directive '$kind'" ;;
  esac
done < "$MANIFEST"
[ ${#SOURCES[@]} -eq 1 ] || die "manifest needs exactly one 'source' line"
SRC_REL="${SOURCES[0]%% -> *}"; DEST="${SOURCES[0]##* -> }"
[ "$SRC_REL" != "${SOURCES[0]}" ] && [ -n "$DEST" ] || die "manifest: source needs '<src> -> <dest>'"
case "/$DEST/" in *//*|*/./*|*/../*) die "manifest: '$DEST' is not a clean plugin-relative path" ;; esac
[ -d "$REPO/$SRC_REL" ] && [ ! -L "$REPO/$SRC_REL" ] || die "manifest: source $SRC_REL is not a real directory"

STAGE="$(mktemp -d)"
trap 'rm -rf -- "$STAGE"' EXIT
PAYLOAD="$STAGE/$DEST"

# --- 2. Stage ONLY tracked regular files under $SRC_REL -----------------------
git -C "$REPO" ls-files -z -- "$SRC_REL" > "$STAGE/tracked" || die "cannot list tracked files under $SRC_REL"
: > "$STAGE/files"
while IFS= read -r -d '' p; do
  rel="${p#"$SRC_REL"/}"
  d="${rel%/*}"; c="$rel"
  while [ "$d" != "$c" ] && [ -n "$d" ]; do
    [ ! -L "$REPO/$SRC_REL/$d" ] || die "$SRC_REL/$d is a symlink; refusing"
    c="$d"; d="${d%/*}"
  done
  [ -e "$REPO/$p" ] || [ -L "$REPO/$p" ] || continue
  [ -f "$REPO/$p" ] && [ ! -L "$REPO/$p" ] || die "payload entry $p is not a regular file"
  case "$rel" in
    *.pyc|*__pycache__/*) die "compiled bytecode file tracked under $SRC_REL: $p" ;;
    *$'\n'*|*$'\t'*) die "payload name contains newline or tab: $(printf '%q' "$p")" ;;
  esac
  printf '%s\0' "$rel" >> "$STAGE/files"
done < "$STAGE/tracked"
[ -s "$STAGE/files" ] || die "no tracked files under $SRC_REL"
mkdir -p "$PAYLOAD"
rsync -a --from0 --files-from="$STAGE/files" "$REPO/$SRC_REL/" "$PAYLOAD/" || die "cannot stage $SRC_REL"

# Verify zero files under .agents/skills or .claude/skills (owner ruling #1!)
if find "$STAGE/template" \( -path '*/.agents/skills*' -o -path '*/.claude/skills*' -o -path '*/agents/skills*' \) -print | grep -q .; then
  die "mvp-cos must NEVER place procedures under .agents/skills/ or .claude/skills/"
fi
ok "staged $SRC_REL (tracked regular files only, zero .agents/skills entries)"

# --- 3. Genericize, verify external 1-line `when` index, and run leak check ---
stage_mtimes() {
  python3 -B - "$1" "$PAYLOAD" "$STAGE/mtimes" <<'PY'
import json, os, sys
mode, root, store = sys.argv[1:4]
if mode == "save":
    times = {}
    for d, _, files in os.walk(root):
        for n in files:
            f = os.path.join(d, n)
            if not os.path.islink(f):
                st = os.stat(f)
                times[f] = [st.st_atime_ns, st.st_mtime_ns]
    with open(store, "w", encoding="utf-8") as fh:
        json.dump(times, fh)
else:
    with open(store, encoding="utf-8") as fh:
        for f, ns in json.load(fh).items():
            os.utime(f, ns=tuple(ns))
PY
}
stage_mtimes save
hp_sweep_tree "$PAYLOAD" || die "genericizing staged COS payload failed"
stage_mtimes restore

# Reject any NUL-byte or invalid-UTF-8 content BEFORE procedure parsing (never printing unaudited filenames)
utf8_err="$(python3 -B - "$PAYLOAD" <<'PY' 2>&1
import os, sys
for d, _, files in os.walk(sys.argv[1]):
    for n in sorted(files):
        full = os.path.join(d, n)
        with open(full, "rb") as fh:
            data = fh.read()
        if b"\x00" in data:
            sys.exit("NUL byte found in staged COS payload")
        try:
            data.decode("utf-8", errors="strict")
        except UnicodeDecodeError:
            sys.exit("invalid UTF-8 bytes found in staged COS payload")
PY
)" || { _hp_emit_redacted_err "$utf8_err"; die "invalid UTF-8 or binary content in staged COS payload"; }

# Verify compact 1-line `when` index matches staged procedures byte-for-byte!
idx_err="$(python3 -B - "$PAYLOAD/profile" <<'PY' 2>&1
import re, sys
from pathlib import Path

profile_dir = Path(sys.argv[1])
proc_dir = profile_dir / "procedures"
index_path = profile_dir / "index.md"
if not proc_dir.is_dir() or not index_path.is_file():
    sys.exit("missing procedures/ or index.md")
when_re = re.compile(r"^when:\s*(.+)$")
header = (
    "<!-- GENERATED BY cos.index_gen — DO NOT HAND-EDIT -->\n"
    "# mvp-cos Procedure Index\n\n"
    "Load only the procedure whose `when` line matches the current task.\n\n"
)
entries = []
for p in sorted(proc_dir.glob("*.md")):
    when_val = None
    for line in p.read_text(encoding="utf-8").splitlines()[:15]:
        m = when_re.match(line.strip())
        if m:
            when_val = m.group(1).strip()
            break
    if not when_val or len(when_val) > 220 or "\r" in when_val:
        sys.exit("invalid or missing when line in staged procedure")
    entries.append(f"- `{p.relative_to(profile_dir).as_posix()}`: {when_val}")
expected = (header + "\n".join(entries) + "\n").encode("utf-8")
actual = index_path.read_bytes()
if actual != expected:
    sys.exit("cos/profile/index.md bytes do not match canonical LF rendering")
PY
)" || { _hp_emit_redacted_err "$idx_err"; die "staged cos/profile/index.md out of date or invalid"; }
ok "staged cos/profile/index.md verified byte-for-byte"

# Build entrypoint templates (AGENTS.md and CLAUDE.md) and cos-manifest.txt inside STAGE/template
cat > "$STAGE/template/AGENTS.md" <<'MD'
# COS Operating Home

This repository operates the Chief-of-Staff (`mvp-cos`) profile.

1. Read `cos/profile/AGENTS.md` first for role boundaries, non-bypassable controls, and authority rules.
2. Consult `cos/profile/index.md` and load **only** the procedure file whose `when:` line matches the current task.
3. Keep all machine-local caches, bindings, enrollments, attempt ledgers, and backups gitignored and outside Dolt replication.
MD
cat > "$STAGE/template/CLAUDE.md" <<'MD'
# COS Operating Home

Read `AGENTS.md`, `cos/profile/AGENTS.md`, and `cos/profile/index.md`.
Load only the procedure whose `when:` line matches the current task.
MD

SHIPPED_COUNT="$(python3 -B - "$STAGE/template" "$STAGE/template/cos-manifest.txt" <<'PY'
import hashlib, os, sys
tpl, out = sys.argv[1:3]
rows = []
for d, dirs, files in os.walk(tpl):
    dirs.sort()
    for n in sorted(files):
        full = os.path.join(d, n)
        rel = os.path.relpath(full, tpl).replace(os.sep, "/")
        if rel == "cos-manifest.txt":
            continue
        with open(full, "rb") as fh:
            digest = hashlib.sha256(fh.read()).hexdigest()
        rows.append(f"{rel}\t{digest}\n")
with open(out, "w", encoding="utf-8", newline="\n") as fh:
    fh.write("# cos-manifest — generated by scripts/publish-cos.sh; do not edit.\n")
    fh.writelines(sorted(rows))
print(len(rows))
PY
)"

VERSION="$(python3 -B - "$PLUGIN_DIR/.claude-plugin/plugin.json" "$PLUGIN_DIR/.codex-plugin/plugin.json" <<'PY'
import json, sys
v1 = json.load(open(sys.argv[1], encoding="utf-8"))["version"]
v2 = json.load(open(sys.argv[2], encoding="utf-8"))["version"]
if v1 != v2:
    sys.exit(f"plugin.json version mismatch: claude={v1} codex={v2}")
print(v1)
PY
)" || die "plugin.json version mismatch"

# Stage publish-info.txt BEFORE leak checks so upstream & metadata are audited prior to mirroring.
{
  printf '# publish-info — written by scripts/publish-cos.sh; do not edit.\n'
  printf 'plugin-version\t%s\n' "$VERSION"
  printf 'source-commit\t%s\n' "$SRC_PROV"
  printf 'published-at\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf 'shipped-files\t%s\n' "$SHIPPED_COUNT"
} > "$STAGE/publish-info-non-upstream.txt"
{
  cat "$STAGE/publish-info-non-upstream.txt"
  printf 'upstream\t%s\n' "$UPSTREAM"
} > "$STAGE/publish-info.txt"

# Leak checks over COMPLETE staged template, staged publish-info.txt, scripts, and manifests
hp_leak_check "$STAGE/template" || die "project/machine-specific strings in staged mvp-cos template"
hp_leak_check "$STAGE/publish-info-non-upstream.txt" || die "project/machine-specific strings in staged publish-info metadata"
hp_private_denylist_check "$STAGE/publish-info.txt" || die "private denylist token in staged publish-info.txt (including upstream)"
# Also reject machine-path / private-project leak rules in upstream URL (allowing legitimate public source-repo URL)
while IFS=$'\t' read -r kind pat label || [ -n "${kind:-}" ]; do
  kind="${kind%$'\r'}"; pat="${pat%$'\r'}"; label="${label%$'\r'}"
  [ "$kind" = "leak" ] || continue
  [ "$label" = "source-harness repo name" ] && continue
  rc=0
  hits="$(printf '%s\n' "$UPSTREAM" | grep -ai -- "$pat" 2>&1)" || rc=$?
  if [ "$rc" -eq 0 ] && [ -n "$hits" ]; then
    _hp_emit_redacted_err "LEAK (upstream $label): disallowed token in upstream URL"
    die "disallowed token in upstream URL"
  elif [ "$rc" -gt 1 ]; then
    die "upstream leak check error ($label)"
  fi
done < "$HP_SCRUB_FILE"
hp_leak_check "$PLUGIN_DIR/scripts" || die "project/machine-specific strings in mvp-cos/scripts"
for j in "$PLUGIN_DIR/.claude-plugin/plugin.json" "$PLUGIN_DIR/.codex-plugin/plugin.json" \
         "$MKT_DIR/.claude-plugin/marketplace.json" "$MKT_DIR/.agents/plugins/marketplace.json"; do
  python3 -B -c 'import json,sys; json.load(open(sys.argv[1], encoding="utf-8"))' "$j" || die "invalid JSON: $j"
  hp_leak_check "$j" || die "project/machine-specific string in $j"
done
ok "leak checks and JSON validation clean"

# Assert expected counts on staged tree
for e in "${EXPECTS[@]}"; do
  rel="${e%% *}"; want="$(printf '%s' "${e#* }" | tr -d ' ')"
  got="$(find "$STAGE/$rel" -mindepth 1 -maxdepth 1 -type f | wc -l | tr -d ' ')"
  [ "$got" = "$want" ] || die "expect $rel $want, found $got"
  ok "$rel: $got entries (as expected)"
done

if [ $CHECK -eq 1 ]; then
  changes="$(rsync -a --delete --checksum --dry-run --itemize-changes "$STAGE/template/" "$PLUGIN_DIR/template/" 2>/dev/null | grep -v '^\.d' || true)"
  n="$(printf '%s' "$changes" | grep -c . || true)"
  note "template/ ($SRC_REL -> $DEST): $n file change(s) would be applied"
  [ "$n" -gt 0 ] && printf '%s\n' "$changes" | head -40 | sed 's/^/       /'
  printf '#### publish-cos --check done (nothing written)\n'
  exit 0
fi

# --- 4. Mirror complete audited template/ & stamp publish-info.txt ------------
mkdir -p "$PLUGIN_DIR/template"
rsync -a --delete --checksum "$STAGE/template/" "$PLUGIN_DIR/template/"

# Verify destination template contains strictly the audited manifest inventory
python3 -B - "$PLUGIN_DIR/template" <<'PY' || die "post-mirror template inventory mismatch"
import hashlib, os, sys
tpl = sys.argv[1]
manifest = os.path.join(tpl, "cos-manifest.txt")
expected = {}
with open(manifest, encoding="utf-8") as fh:
    for line in fh:
        line = line.rstrip("\n")
        if not line or line.startswith("#"):
            continue
        rel, sha = line.split("\t", 1)
        expected[rel] = sha
actual = {}
for d, dirs, files in os.walk(tpl):
    dirs.sort()
    for n in sorted(files):
        full = os.path.join(d, n)
        if os.path.islink(full):
            sys.exit(f"symlink in destination template: {full}")
        rel = os.path.relpath(full, tpl).replace(os.sep, "/")
        if rel == "cos-manifest.txt":
            continue
        with open(full, "rb") as fh:
            actual[rel] = hashlib.sha256(fh.read()).hexdigest()
if actual != expected:
    sys.exit(f"inventory mismatch: extra={sorted(set(actual)-set(expected))} missing={sorted(set(expected)-set(actual))}")
PY
ok "template/ mirrored and verified ($SHIPPED_COUNT files, zero stray entries)"

cp "$STAGE/publish-info.txt" "$PLUGIN_DIR/publish-info.txt"
ok "publish-info.txt stamped (source $SRC_PROV, v$VERSION)"
printf '#### publish-cos done — v%s from %s.\n' "$VERSION" "$SRC_PROV"
