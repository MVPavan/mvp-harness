#!/usr/bin/env bash
# Regression guard: the scripts a user runs (install-harness.sh, doctor.sh,
# update-all.sh and the scripts/lib/*.sh they source) must run on stock macOS:
# bash 3.2 and a BSD userland. Fails, naming file:line, on a non-comment line with
#  - a bash 4+ construct: associative arrays or namerefs, case-changing expansion
#    (${v,,} ${v^^}), mapfile/readarray, ${v@op}, coproc, &>> and |&, negative
#    array indices, wait -n, [[ -v ]], declare -g, ;;& and globstar/lastpipe; and a
#    here-document opened inside $(...), which bash 3.2 misparses when its body
#    holds a quote;
#  - a tool option or command that is GNU-only or missing from some BSD userland:
#    the gnu list below. Two idioms are allowed, each because it carries its BSD
#    fallback: `stat -c … || stat -f …` on one line, and hp_hash's sha256sum in
#    lib/common.sh beside `shasum -a 256`.
# With BASH32 naming a bash 3.2 binary it also runs `$BASH32 -n` on each file.
# Static only, line by line, on text: a here-document whose $( opens on an
# earlier line, or a construct split across lines, is missed, and a forbidden
# word inside a string is flagged. The behavioural proof is a run under a bash
# 3.2 binary on a BSD userland. The lists are first tried on the samples below.
# check-sync.sh is maintainer-only and not checked.
#
#   [BASH32=/path/to/bash-3.2] bash test/bash32-guard.sh [PLUGIN_DIR]
set -u
P="${1:-${PLUGIN_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}}"
id='[A-Za-z_][A-Za-z0-9_]*'
pats=(
  "(declare|local|typeset)([[:space:]]+-[a-zA-Z]+)*[[:space:]]+-[a-zA-Z]*[An]"
  "\\\$\\{[#!]?$id(\\[[^]]*\\])?(,|\\^)"
  "(^|[^A-Za-z0-9_-])(mapfile|readarray|coproc)([^A-Za-z0-9_-]|\$)"
  "\\\$\\{$id(\\[[^]]*\\])?@[QEPAaKkUuLl]\\}"
  "&>>"
  "\\|&"
  "\\[-[0-9]+\\]"
  "wait[[:space:]]+-n"
  "\\[\\[[[:space:]]+-v[[:space:]]"
  "declare([[:space:]]+-[a-zA-Z]+)*[[:space:]]+-[a-zA-Z]*g"
  ";;&"
  "shopt[[:space:]]+-s[[:space:]]+(globstar|lastpipe)"
  "\\\$\\([^)]*(^|[^<])<<([^<]|\$)"
)
re="$(IFS='|'; printf '%s' "${pats[*]}")"
# w: where a command word may start; o: a following option of the same command.
w='(^|[^A-Za-z0-9_./-])'; o='([[:space:]]|[[:space:]][^|;&]*[[:space:]])'
gnu=(
  "${w}sort${o}-[a-zA-Z]*V"
  "${w}readlink${o}-[a-zA-Z]*[fem]"
  "${w}sed${o}-[a-zA-Z]*[ir]"
  "${w}date${o}-[a-zA-Z]*d"
  "${w}stat${o}-[a-zA-Z]*c"
  "${w}grep${o}-[a-zA-Z]*P"
  "${w}(grep|sed)([[:space:]]+-[a-zA-Z]*[^EF[:space:]])*[[:space:]]+['\"][^'\"]*\\\\[|+?]"
  "${w}find[[:space:]][^;&]*-(printf|fprintf|regextype|executable|readable|writable)"
  "${w}(cp|mv|ln)${o}-[a-zA-Z]*[Tt]"
  "${w}xargs${o}-[a-zA-Z0-9]*[rd]"
  "${w}mktemp${o}-[a-zA-Z]*p"
  "${w}head${o}(-n[[:space:]]*|-c[[:space:]]*)-[0-9]"
  "${w}(sort|readlink|sed|date|stat|cp|mv|ln|rm|mkdir|chmod|touch|xargs|mktemp|head|tail|wc|cut|tr|du)${o}--[a-z]"
  "${w}(sha(1|224|256|384|512)|md5)sum"
  "(^|[|;&(])[[:space:]]*(realpath|tac|nproc|shuf|numfmt|timeout)[[:space:]]"
  "${w}(gensub|asorti?|strftime|systime)\\("
)
gre="$(IFS='|'; printf '%s' "${gnu[*]}")"
# gnu_scan <file>: the offending lines, numbered, the allowed idioms masked.
gnu_scan() {
  local hash='s/^$//'
  case "$1" in */scripts/lib/common.sh)
    if grep -q 'shasum -a 256 <' "$1"; then hash='s/(command -v |^ *)sha256sum( >| < "\$1")/<hp_hash>\2/'; fi ;;
  esac
  sed -E -e 's/^[[:space:]]*#.*//' -e "$hash" \
    -e 's/stat -c (%[a-zA-Z] "[^"]*" 2>\/dev\/null \|\| stat -f )/<stat> \1/' "$1" | grep -nE "$gre"
}

hits=0
tmp="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$tmp"' EXIT
# The list itself: every line of bad must be caught, no line of good.
cat > "$tmp/bad" <<'S'
ls "$c" | sort -V | tail -1
sort -t. -rV f
sort --version-sort f
p="$(readlink -f "$1")"
sed -i 's/a/b/' "$f"
sed -i.bak 's/a/b/' "$f"
sed -r 's/(a)/b/' f
date -u -d "$t" +%s
stat -c %Y "$f"
grep -oP 'a' f
grep -v '^[[:space:]]*\(#\|$\)' f
sed 's/a\+/b/' f
find . -type f -printf '%p\n'
mv -T a b
find . -print0 | xargs -0 -r rm
mktemp -p "$d" x.XXXXXX
head -n -1 f
h="$(sha256sum "$f" | cut -d' ' -f1)"
d="$(realpath "$1")"
awk '{ print gensub(/a/, "b", 1) }' f
S
cat > "$tmp/good" <<'S'
# sort -V in a comment
LC_ALL=C sort -u f
link="$(readlink "$1")"
sed -E 's/a|b\|c/d/' f
grep -vE '^(#|\|)' f
stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"
find "$d" -type l -print -quit
mktemp "$f.XXXXXX"
mktemp -d "${TMPDIR:-/tmp}/x.XXXXXX"
cp -p "$a" "$b" && mv -f "$b" "$c"
tail -c1 "$f" | head -n1
shasum -a 256 < "$1" | cut -d' ' -f1
S
caught="$(gnu_scan "$tmp/bad" | cut -d: -f1)"; n=0
while IFS= read -r line; do
  n=$((n+1))
  printf '%s\n' "$caught" | grep -qx "$n" || { printf '  FAIL  guard misses a GNU-only sample: %s\n' "$line"; hits=$((hits+1)); }
done < "$tmp/bad"
out="$(gnu_scan "$tmp/good")"
[ -z "$out" ] || { printf '  FAIL  guard flags a portable sample: %s\n' "$out"; hits=$((hits+1)); }

for f in "$P/scripts/install-harness.sh" "$P/scripts/doctor.sh" "$P/scripts/update-all.sh" "$P"/scripts/lib/*.sh; do
  [ -f "$f" ] || { printf '  FAIL  missing %s\n' "$f"; hits=$((hits+1)); continue; }
  out="$(grep -nE "$re" "$f" | grep -vE '^[0-9]+:[[:space:]]*#')"
  if [ -n "$out" ]; then
    printf '%s\n' "$out" | sed "s|^|  not-bash-3.2 ${f#"$P"/}:|"
    hits=$((hits+$(printf '%s\n' "$out" | wc -l)))
  fi
  out="$(gnu_scan "$f")"
  if [ -n "$out" ]; then
    printf '%s\n' "$out" | sed "s|^|  gnu-only ${f#"$P"/}:|"
    hits=$((hits+$(printf '%s\n' "$out" | wc -l)))
  fi
  if [ -n "${BASH32:-}" ] && ! "$BASH32" -n "$f" 2>"$tmp/err"; then
    sed "s|^|  bash3.2 -n ${f#"$P"/}: |" "$tmp/err"; hits=$((hits+1))
  fi
done
if [ "$hits" -eq 0 ]; then printf '  PASS  user-facing scripts hold no bash 3.2-incompatible or GNU-only construct\n'; exit 0; fi
printf '  FAIL  %s finding(s): user-facing scripts must run on stock macOS (bash 3.2, BSD userland)\n' "$hits"
exit 1
