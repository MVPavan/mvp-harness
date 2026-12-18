#!/usr/bin/env bash
# Shared payload genericisation for build-template.sh and publish-plugin.sh.
# Sourced, not executed. The source harness is developed inside one repo on one
# machine; nothing shipped may carry that repo's name, its sibling projects, or
# machine-local paths.
#
# The strings themselves live in the source harness, not here, so this public
# plugin never carries them: harness_lifecycle/publish-scrub.txt (its header
# gives the format). Each builder calls hp_load_scrub once it has found the
# source harness; without a readable list with rules of both kinds it fails, and
# hp_sweep_tree / hp_leak_check refuse to run unloaded.

HP_SCRUB_REL="harness_lifecycle/publish-scrub.txt"
HP_SCRUB_FILE=""
HP_PRIVATE_DENYLIST_FILES=()

# hp_load_scrub <source-harness-root>: validate the scrub list and remember it.
# Also attaches optional local gitignored private denylists (COS_PRIVATE_DENYLIST_FILE,
# or any scratchpad/private-denylist.txt and scratchpad/*/private-denylist.txt under
# <source-harness-root>) whose non-comment lines are enforced as case-blind leak patterns.
# Returns 1 with the reason on stderr when the main scrub list is missing or malformed.
hp_load_scrub() {
  local f="$1/$HP_SCRUB_REL" bad d cand
  [ -f "$f" ] && [ -r "$f" ] || { printf 'scrub list %s not found: publishing needs it\n' "$f" >&2; return 1; }
  bad="$(awk -F'\t' '
    /^[[:space:]]*(#|$)/ { next }
    $1 == "rewrite" && NF >= 3 && NF <= 4 && $2 != "" && (NF == 3 || $4 == "i" || $4 == "") { rw++; next }
    $1 == "leak" && NF == 3 && $2 != "" { lk++; next }
    { printf "line %d: %s\n", NR, $0 }
    END { if (!rw) print "no rewrite rule"; if (!lk) print "no leak rule" }' "$f")"
  [ -z "$bad" ] || { printf 'scrub list %s is malformed:\n%s\n' "$f" "$bad" >&2; return 1; }
  HP_SCRUB_FILE="$f"
  HP_PRIVATE_DENYLIST_FILES=()
  if [ -n "${COS_PRIVATE_DENYLIST_FILE:-}" ]; then
    [ -f "$COS_PRIVATE_DENYLIST_FILE" ] && [ -r "$COS_PRIVATE_DENYLIST_FILE" ] \
      || { printf 'private denylist %s not found or unreadable\n' "$COS_PRIVATE_DENYLIST_FILE" >&2; return 1; }
    HP_PRIVATE_DENYLIST_FILES=("$COS_PRIVATE_DENYLIST_FILE")
  elif [ -L "$1/scratchpad" ]; then
    printf 'refusing symlinked scratchpad directory: %s/scratchpad\n' "$1" >&2
    return 1
  elif [ -d "$1/scratchpad" ]; then
    local discovered
    discovered="$(python3 -B - "$1/scratchpad" <<'PY'
import sys
from pathlib import Path

sp = Path(sys.argv[1])
found = []
top = sp / "private-denylist.txt"
if top.exists() or top.is_symlink():
    found.append(str(top))
for child in sorted(sp.iterdir(), key=lambda p: p.name):
    if child.is_symlink():
        if (child / "private-denylist.txt").exists():
            sys.exit(f"refusing symlinked scratchpad subdirectory containing denylist: {child}")
        continue
    if not child.is_dir():
        continue
    nested = child / "private-denylist.txt"
    if nested.exists() or nested.is_symlink():
        found.append(str(nested))
for item in found:
    print(item)
PY
)" || { printf 'failed to scan private denylists under %s/scratchpad\n' "$1" >&2; return 1; }
    while IFS= read -r cand; do
      [ -n "$cand" ] || continue
      [ -f "$cand" ] && [ -r "$cand" ] \
        || { printf 'private denylist %s is not a readable regular file\n' "$cand" >&2; return 1; }
      HP_PRIVATE_DENYLIST_FILES+=("$cand")
    done <<< "$discovered"
  fi
}

_hp_scrub_loaded() {
  [ -n "$HP_SCRUB_FILE" ] && [ -f "$HP_SCRUB_FILE" ] && return 0
  printf 'genericize: no scrub list loaded (hp_load_scrub was not called)\n' >&2
  return 1
}

# Rewrite machine-local paths and project-specific EXAMPLE tokens in place, in
# every text file under $1 (a directory or a single file). A file is written only
# when a rule changed it, so an unchanged file keeps its mtime and a publish does
# not look like a full change set.
hp_sweep_tree() {
  local tree="$1"
  _hp_scrub_loaded || return 1
  find "$tree" -type f \( -name '*.md' -o -name '*.py' -o -name '*.yaml' -o -name '*.yml' -o -name '*.toml' -o -name '*.json' -o -name '*.sh' -o -name '*.mjs' -o -name '*.rules' -o -name '*.txt' \) -print0 \
    | perl -e '
        use strict; use warnings;
        my @rules;
        open(my $l, "<", $ARGV[0]) or die "scrub list: $!\n";
        while (<$l>) {
          chomp; next if /^\s*(#|$)/;
          my ($kind, $re, $to, $flag) = split /\t/, $_, -1;
          next unless $kind eq "rewrite";
          push @rules, [ (defined $flag && $flag eq "i") ? qr/$re/i : qr/$re/, $to ];
        }
        close $l;
        local $/ = "\0";
        while (my $f = <STDIN>) {
          chomp $f;
          open(my $in, "<:raw", $f) or die "$f: $!\n";
          my $text = do { local $/; <$in> }; close $in;
          my $new = $text;
          for my $r (@rules) { my ($re, $to) = @$r; $new =~ s/$re/$to/g; }
          next if $new eq $text;
          open(my $out, ">:raw", $f) or die "$f: $!\n";
          print $out $new; close $out or die "$f: $!\n";
        }' "$HP_SCRUB_FILE"
}

_hp_emit_redacted_err() {
  local msg="$1"
  if [ "${#HP_PRIVATE_DENYLIST_FILES[@]}" -eq 0 ]; then
    printf '%s\n' "$msg" >&2
    return 0
  fi
  printf '%s\n' "$msg" | python3 -B -c '
import re, sys
from pathlib import Path

tokens = []
for p in sys.argv[1:]:
    try:
        for line in Path(p).read_text(encoding="utf-8").splitlines():
            e = line.strip()
            if e and not e.startswith("#"):
                tokens.append(e)
    except OSError:
        pass
tokens = sorted(set(tokens), key=len, reverse=True)
tokens_cf = [t.casefold() for t in tokens]
pats = [re.compile(re.escape(t), re.IGNORECASE) for t in tokens]

for raw_line in sys.stdin:
    ending = "\n" if raw_line.endswith("\n") else ""
    line = raw_line.rstrip("\r\n")
    redacted = line
    for pat in pats:
        redacted = pat.sub("[REDACTED]", redacted)
    if any(tcf in redacted.casefold() for tcf in tokens_cf):
        redacted = "[REDACTED]"
    sys.stdout.write(redacted + ending)
' "${HP_PRIVATE_DENYLIST_FILES[@]}" >&2
}

# Check $1 (file or dir) against loaded local private denylists only, with full redaction.
hp_private_denylist_check() {
  local tree="$1" df
  _hp_scrub_loaded || return 1
  if [ "${#HP_PRIVATE_DENYLIST_FILES[@]}" -eq 0 ]; then
    return 0
  fi
  for df in "${HP_PRIVATE_DENYLIST_FILES[@]}"; do
    if [ ! -f "$df" ] || [ ! -r "$df" ]; then
      printf 'private denylist %s is missing or unreadable\n' "$df" >&2
      return 1
    fi
  done
  python3 -B - "$tree" "${HP_PRIVATE_DENYLIST_FILES[@]}" <<'PY'
import os
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
deny_paths = [Path(p) for p in sys.argv[2:]]

tokens = []
for dp in deny_paths:
    try:
        raw = dp.read_text(encoding="utf-8")
    except OSError as exc:
        print(f"leak check error (private denylist): {exc.__class__.__name__}", file=sys.stderr)
        sys.exit(2)
    for line in raw.splitlines():
        entry = line.strip()
        if not entry or entry.startswith("#"):
            continue
        tokens.append(entry.casefold())

tokens = sorted(set(tokens), key=len, reverse=True)
if not tokens:
    sys.exit(0)

redact_pats = [re.compile(re.escape(tok), re.IGNORECASE) for tok in tokens]
def _redact(text: str) -> str:
    # Redact per path component first, then fallback if Unicode casefold still matches
    parts = text.split("/")
    safe_parts = []
    for part in parts:
        out = part
        for pat in redact_pats:
            out = pat.sub("[REDACTED]", out)
        if any(tok in out.casefold() for tok in tokens):
            out = "[REDACTED]"
        safe_parts.append(out)
    joined = "/".join(safe_parts)
    if any(tok in joined.casefold() for tok in tokens):
        return "[REDACTED]"
    return joined

files = []
if root.is_dir():
    def _on_err(exc):
        raise exc
    try:
        for dirpath, dirnames, filenames in os.walk(root, onerror=_on_err):
            dirnames.sort()
            filenames.sort()
            dp = Path(dirpath)
            for name in dirnames:
                rel = (dp / name).relative_to(root).as_posix()
                files.append((None, rel))
            for name in filenames:
                p = dp / name
                rel = p.relative_to(root).as_posix()
                files.append((p, rel))
    except OSError as exc:
        print(f"leak check scan error (private denylist): {_redact(str(exc))}", file=sys.stderr)
        sys.exit(2)
else:
    files.append((root, root.name))

leaked = False
for path_obj, rel in files:
    rel_cf = rel.casefold()
    rel_safe = _redact(rel)
    if any(tok in rel_cf for tok in tokens):
        print(f"LEAK (private denylist): {rel_safe} (filename) [redacted]", file=sys.stderr)
        leaked = True
    if path_obj is None:
        continue
    try:
        data = path_obj.read_bytes()
    except OSError as exc:
        print(f"leak check read error (private denylist) on {rel_safe}: {_redact(str(exc))}", file=sys.stderr)
        sys.exit(2)
    text = data.decode("utf-8", errors="replace")
    hit_any_line = False
    for lineno, line in enumerate(text.splitlines(), start=1):
        line_cf = line.casefold()
        if any(tok in line_cf for tok in tokens):
            print(f"LEAK (private denylist): {rel_safe} (line {lineno}) [redacted]", file=sys.stderr)
            leaked = True
            hit_any_line = True
    if not hit_any_line and b"\x00" in data:
        stripped_cf = data.replace(b"\x00", b"").decode("utf-8", errors="replace").casefold()
        if any(tok in stripped_cf for tok in tokens):
            print(f"LEAK (private denylist): {rel_safe} (binary/NUL-padded content) [redacted]", file=sys.stderr)
            leaked = True

sys.exit(1 if leaked else 0)
PY
}

# Fail (return 1, LEAK lines on stderr) if any project/machine-specific string
# survived under $1 (a directory or a single file). Case-insensitive, so a
# capitalised or lower-case spelling is caught alike.
hp_leak_check() {
  local tree="$1" fail=0 hits rc kind pat label name_list
  _hp_scrub_loaded || return 1
  [ -e "$tree" ] || { _hp_emit_redacted_err "leak check target does not exist: $tree"; return 1; }
  if [ -d "$tree" ]; then
    rc=0
    name_list="$(cd "$tree" && find . -mindepth 1 -print 2>&1)" || rc=$?
    if [ "$rc" -ne 0 ]; then
      _hp_emit_redacted_err "leak check failed to enumerate $tree: $name_list"
      return 1
    fi
    name_list="$(printf '%s\n' "$name_list" | sed 's|^\./||')"
  else
    name_list="$(basename "$tree")"
  fi
  while IFS=$'\t' read -r kind pat label || [ -n "${kind:-}" ]; do
    kind="${kind%$'\r'}"; pat="${pat%$'\r'}"; label="${label%$'\r'}"
    [ "$kind" = "leak" ] || continue
    rc=0
    hits="$(grep -rnai -- "$pat" "$tree" 2>&1)" || rc=$?
    if [ "$rc" -eq 0 ] && [ -n "$hits" ]; then
      _hp_emit_redacted_err "$(printf 'LEAK (%s):\n%s' "$label" "$hits")"; fail=1
    elif [ "$rc" -gt 1 ]; then
      _hp_emit_redacted_err "$(printf 'leak check error (%s): %s' "$label" "$hits")"; fail=1
    fi
    if [ -n "$name_list" ]; then
      rc=0
      hits="$(printf '%s\n' "$name_list" | grep -ai -- "$pat" 2>&1)" || rc=$?
      if [ "$rc" -eq 0 ] && [ -n "$hits" ]; then
        _hp_emit_redacted_err "$(printf 'LEAK (%s filename):\n%s' "$label" "$hits")"; fail=1
      elif [ "$rc" -gt 1 ]; then
        _hp_emit_redacted_err "$(printf 'leak check filename error (%s): %s' "$label" "$hits")"; fail=1
      fi
    fi
  done < "$HP_SCRUB_FILE"
  if ! hp_private_denylist_check "$tree"; then
    fail=1
  fi
  return $fail
}
