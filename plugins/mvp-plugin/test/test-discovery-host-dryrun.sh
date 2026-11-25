#!/usr/bin/env bash
# Deterministic check of `discovery-run.sh --host --dry-run`: it prints the Claude and
# Codex commands for each layout, Codex with `-s read-only` and never the sandbox
# bypass flag, calls no provider (stub `claude`/`codex` on PATH record any call), and
# removes its mktemp fixtures (TMPDIR is a private dir that must end empty). Also checks
# that the container entry point `--inside` refuses on the host before reaching a stub.
#   bash plugins/mvp-plugin/test/test-discovery-host-dryrun.sh
# DISCOVERY_RUN overrides the runner under test (used to show the check goes RED).
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN="${DISCOVERY_RUN:-$here/discovery-run.sh}"
LAYOUT_FILE="$here/../scripts/skill-layout.txt"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
pass=0; fail=0
ok(){ printf '  PASS  %s\n' "$1"; pass=$((pass+1)); }
bad(){ printf '  FAIL  %s\n' "$1"; fail=$((fail+1)); }

mkdir -p "$tmp/bin" "$tmp/fixtures-tmp"
for t in claude codex; do
  printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\n' "$t" "$tmp" > "$tmp/bin/$t"
  chmod +x "$tmp/bin/$t"
done
before="$(cat "$LAYOUT_FILE" 2>/dev/null || echo '<absent>')"

out="$(PATH="$tmp/bin:$PATH" TMPDIR="$tmp/fixtures-tmp" bash "$RUN" --host --dry-run 2>&1)"; rc=$?
flat="$(printf '%s\n' "$out" | tr -s ' ')"   # the runner separates %q-quoted args by two spaces
claude_lines="$(printf '%s\n' "$flat" | grep -E '^ claude -p ' || true)"
codex_lines="$(printf '%s\n' "$flat" | grep -E '^ codex exec ' || true)"

[ "$rc" -eq 0 ] && printf '%s\n' "$out" | grep -qF 'DRY-RUN OK' \
  && ok "exits 0 with DRY-RUN OK" || bad "exit $rc or no DRY-RUN OK"
[ "$(printf '%s' "$claude_lines" | grep -c .)" -eq 3 ] \
  && ok "prints claude -p for each of 3 layouts" || bad "claude -p lines: $(printf '%s' "$claude_lines" | grep -c .)"
[ "$(printf '%s' "$codex_lines" | grep -c .)" -eq 3 ] \
  && [ "$(printf '%s' "$codex_lines" | grep -cE ' -s read-only ')" -eq 3 ] \
  && ok "every codex exec has -s read-only" || bad "codex exec lines without -s read-only"
if printf '%s\n' "$out" | grep -qF -- '--dangerously-bypass-approvals-and-sandbox'; then
  bad "output names --dangerously-bypass-approvals-and-sandbox"
else ok "no sandbox bypass flag"; fi
[ ! -e "$tmp/calls" ] && ok "no provider call" || bad "provider called: $(cat "$tmp/calls")"
[ -z "$(ls -A "$tmp/fixtures-tmp")" ] && ok "fixtures removed" \
  || bad "fixtures left: $(ls -A "$tmp/fixtures-tmp")"
[ "$(cat "$LAYOUT_FILE" 2>/dev/null || echo '<absent>')" = "$before" ] \
  && ok "skill-layout.txt untouched" || bad "skill-layout.txt changed"

[ "$fail" -eq 0 ] || printf '\nrunner output:\n%s\n' "$out"

# The container entry point refuses on the host before any fixture or CLI call.
for args in "dir" "dir --dry-run"; do
  # shellcheck disable=SC2086  # args is split on purpose
  in_out="$(PATH="$tmp/bin:$PATH" bash "$RUN" --inside $args 2>&1)"; in_rc=$?
  if [ "$in_rc" -ne 0 ] && [ ! -e "$tmp/calls" ] \
     && printf '%s\n' "$in_out" | grep -qF 'runs only in the discovery container' \
     && ! printf '%s\n' "$in_out" | grep -qF -- '--dangerously-bypass-approvals-and-sandbox'; then
    ok "--inside $args refuses on the host"
  else
    bad "--inside $args on the host: rc=$in_rc, calls: $(cat "$tmp/calls" 2>/dev/null), output: $in_out"
  fi
done
printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
