#!/usr/bin/env bash
# update --all: run the update (install-harness.sh --update) in each repo named,
# one after another, and print one table:
#
#   repo  new  updated  kept  conflicts  retired  status
#
#   update-all.sh <repo>...       (install-harness.sh --update --all <repo>... runs it)
#
# Each repo's full log goes to a mktemp file named in its row. A repo whose
# update fails (preflight refusal, missing directory, any non-zero exit) gets
# `-` counts and status `failed (<rc>) <log>`; the others still run. Exits 1 when
# any repo failed, 2 on usage, else 0. Commits nothing (update never does).
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ "$#" -gt 0 ] || { printf 'usage: install-harness.sh --update --all <repo>...\n' >&2; exit 2; }
LOGDIR="$(mktemp -d "${TMPDIR:-/tmp}/harness-update-all.XXXXXX")" || exit 1
rows=(); failed=0; i=0
for repo in "$@"; do
  i=$((i+1)); log="$LOGDIR/$i.log"
  if [ ! -d "$repo" ]; then
    printf 'not a directory: %s\n' "$repo" > "$log"; rc=1
  else
    abs="$(cd "$repo" && pwd)"
    CLAUDE_PROJECT_DIR="$abs" bash "$SCRIPT_DIR/install-harness.sh" --update > "$log" 2>&1; rc=$?
  fi
  summary="$(grep '^#### install-harness done: ' "$log" | tail -n1)"
  if [ "$rc" -eq 0 ] && [ -n "$summary" ]; then
    # "#### install-harness done: N new, N core updated, N preserved/kept, N conflicts, N retired, N moved"
    read -r new upd kept conf ret < <(sed -E 's/^#### install-harness done: ([0-9]+) new, ([0-9]+) core updated, ([0-9]+) preserved\/kept, ([0-9]+) conflicts, ([0-9]+) retired.*/\1 \2 \3 \4 \5/' <<< "$summary")
    status=ok; [ "${conf:-0}" -gt 0 ] && status="ok, review *.template-new"
  else
    new=-; upd=-; kept=-; conf=-; ret=-; status="failed ($rc) $log"; failed=$((failed+1))
  fi
  rows+=("$repo	$new	$upd	$kept	$conf	$ret	$status")
done
{ printf 'repo\tnew\tupdated\tkept\tconflicts\tretired\tstatus\n'; printf '%s\n' "${rows[@]}"; } \
  | column -t -s $'\t' 2>/dev/null || { printf 'repo\tnew\tupdated\tkept\tconflicts\tretired\tstatus\n'; printf '%s\n' "${rows[@]}"; }
printf '#### update --all: %s repo(s), %s failed (logs in %s)\n' "$#" "$failed" "$LOGDIR"
[ "$failed" -eq 0 ]
