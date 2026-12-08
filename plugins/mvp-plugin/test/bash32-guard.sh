#!/usr/bin/env bash
# Regression guard: the scripts a user runs (install-harness.sh, doctor.sh and
# the scripts/lib/*.sh they source) must run on the bash 3.2 that stock macOS
# ships. Fails, naming file:line, on a bash 4+ construct in a non-comment line:
# associative arrays or namerefs, case-changing expansion (${v,,} ${v^^}),
# mapfile/readarray, ${v@op}, coproc, &>> and |&, negative array indices,
# wait -n, [[ -v ]], declare -g, ;;& and globstar/lastpipe; and a here-document
# opened inside $(...), which bash 3.2 misparses when its body holds a quote.
# With BASH32 naming a bash 3.2 binary it also runs `$BASH32 -n` on each file.
# Static only, line by line, on text: a here-document whose $( opens on an
# earlier line, or a construct split across lines, is missed, and a forbidden
# word inside a string is flagged. The behavioural proof is a run under a bash
# 3.2 binary.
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
hits=0
for f in "$P/scripts/install-harness.sh" "$P/scripts/doctor.sh" "$P"/scripts/lib/*.sh; do
  [ -f "$f" ] || { printf '  FAIL  missing %s\n' "$f"; hits=$((hits+1)); continue; }
  out="$(grep -nE "$re" "$f" | grep -vE '^[0-9]+:[[:space:]]*#')"
  if [ -n "$out" ]; then
    printf '%s\n' "$out" | sed "s|^|  not-bash-3.2 ${f#"$P"/}:|"
    hits=$((hits+$(printf '%s\n' "$out" | wc -l)))
  fi
  if [ -n "${BASH32:-}" ] && ! "$BASH32" -n "$f" 2>"${TMPDIR:-/tmp}/bash32-guard.$$"; then
    sed "s|^|  bash3.2 -n ${f#"$P"/}: |" "${TMPDIR:-/tmp}/bash32-guard.$$"; hits=$((hits+1))
  fi
  rm -f "${TMPDIR:-/tmp}/bash32-guard.$$"
done
if [ "$hits" -eq 0 ]; then printf '  PASS  user-facing scripts hold no bash 3.2-incompatible construct\n'; exit 0; fi
printf '  FAIL  %s bash 3.2-incompatible construct(s) in user-facing scripts (stock macOS bash is 3.2)\n' "$hits"
exit 1
