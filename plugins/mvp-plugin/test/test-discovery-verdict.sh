#!/usr/bin/env bash
# Deterministic test of discovery-run.sh's verdict rules and of `finish` on canned raw
# evidence (Claude stream-json, Codex prompt-input JSON, final replies, exit statuses).
# No Docker, no credentials, no provider call.
#   bash plugins/mvp-plugin/test/test-discovery-verdict.sh
# DISCOVERY_RUN overrides the runner under test (used to show each case goes RED
# when its rule is removed from a copy).
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN="${DISCOVERY_RUN:-$here/discovery-run.sh}"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
pass=0; fail=0
MA=DISCOVERY-MARKER-PROBE-A-Q7K2
MB=DISCOVERY-MARKER-PROBE-B-W9M4

# claude_raw <dir> <layout> <skills, space-separated> <result text>
#   a stream with an init event (cwd = the layout's fixture) and a successful result
claude_raw(){
  python3 - "$@" <<'PY'
import json, sys
d, L, skills, result = sys.argv[1:5]
ev = [{"type": "system", "subtype": "hook_started"},
      {"type": "system", "subtype": "init", "cwd": "/fx/" + L, "skills": skills.split()},
      {"type": "assistant", "message": {"content": [{"type": "text", "text": result}]}},
      {"type": "result", "subtype": "success", "is_error": False, "result": result}]
open(f"{d}/{L}.claude.raw.jsonl", "w").write("".join(json.dumps(e) + "\n" for e in ev))
PY
}
# codex_pi <dir> <layout> <entries> [<user-role text>]
#   entries are name:root, root r0 = user-level, r1 = system, r2 = the fixture's .agents/skills
codex_pi(){
  python3 - "$@" <<'PY'
import json, sys
d, L, entries = sys.argv[1:4]
user = sys.argv[4] if len(sys.argv) > 4 else "<environment_context>\n  <cwd>/fx/%s</cwd>\n</environment_context>" % L
rows = "".join("- %s: Skill %s. Use when asked. (file: %s/%s/SKILL.md)\n" % (n, n, r, n)
               for n, r in (e.split(":") for e in entries.split()))
block = ("<skills_instructions>\n## Skills\nA skill is a set of local instructions.\n### Skill roots\n"
         "- `r0` = `/home/u/.agents/skills`\n- `r1` = `/home/u/.codex/skills/.system`\n"
         "- `r2` = `/fx/%s/.agents/skills`\n### Available skills\n%s</skills_instructions>" % (L, rows))
items = [{"type": "message", "role": "developer", "content": [{"type": "input_text", "text": "base"}]},
         {"type": "message", "role": "developer", "content": [{"type": "input_text", "text": block}]},
         {"type": "message", "role": "user", "content": [{"type": "input_text", "text": user}]}]
json.dump(items, open(f"{d}/{L}.codex.prompt-input.json", "w"))
PY
}
status(){ printf 'claude exit %s\ncodex prompt-input exit %s\ncodex exec exit %s\n' "$3" "$4" "$5" > "$1/$2.status"; }

# good <dir> <layout>: both inventories list both probes once, both replies are the marker
good(){
  claude_raw "$1" "$2" "probe-a other-skill probe-b" "$MA"
  codex_pi "$1" "$2" "imagegen:r1 probe-a:r2 probe-b:r2"
  printf '%s\n' "$MB" > "$1/$2.codex.invoke"
  status "$1" "$2" 0 0 0
}
good_control(){
  claude_raw "$1" control "other-skill" "Unknown command: /probe-a"
  codex_pi "$1" control "probe-a:r2 probe-b:r2"
  printf '%s\n' "$MB" > "$1/control.codex.invoke"
  status "$1" control 0 0 0
}
fresh(){ local d="$tmp/$1"; mkdir -p "$d"; good "$d" dir; good "$d" per-skill; good_control "$d"; echo "$d"; }

# expect <name> <dir> <want-rc> <want-first-line-prefix>
expect(){
  local out rc
  out="$(bash "$RUN" --verdict "$2" 2>&1)"; rc=$?
  if [ "$rc" -eq "$3" ] && printf '%s\n' "$out" | head -1 | grep -qF -- "$4"; then
    printf '  PASS  %s\n' "$1"; pass=$((pass+1))
  else
    printf '  FAIL  %s (rc=%s, want %s / "%s"):\n%s\n' "$1" "$rc" "$3" "$4" "$out"; fail=$((fail+1))
  fi
}

d=$(fresh pass)
expect "pass: all good selects dir" "$d" 0 "SELECTED dir"

d=$(fresh empty-control)
claude_raw "$d" control "" "Unknown command: /probe-a"        # parsed, empty: still a valid control
expect "control claude inventory parsed but empty: selects dir" "$d" 0 "SELECTED dir"

d=$(fresh dir-fails)
claude_raw "$d" dir "other-skill" "$MA"                        # Claude did not list the probes under dir
expect "dir fails, per-skill passes: selects per-skill" "$d" 0 "SELECTED per-skill"

d=$(fresh control-claude)
claude_raw "$d" control "probe-a probe-b" "x"                  # Claude found probes with no link
expect "control wrong (claude lists probes): fails" "$d" 1 "FAIL control: claude"

d=$(fresh control-codex)
codex_pi "$d" control "imagegen:r1"                            # Codex lost .agents/skills
expect "control wrong (codex lacks probes): fails" "$d" 1 "FAIL control: codex"

d=$(fresh duplicate)
codex_pi "$d" dir "probe-a:r2 probe-b:r2 probe-a:r2"           # a genuine entry listed twice under dir
expect "duplicate genuine codex entry in dir: selects per-skill" "$d" 0 "SELECTED per-skill"

d=$(fresh no-marker)
printf 'no marker\n' > "$d/dir.codex.invoke"; printf 'no marker\n' > "$d/per-skill.codex.invoke"
expect "no invocation marker anywhere: fails" "$d" 1 "FAIL dir: codex reply"

# ---- evidence must be parsed, and every call must exit 0
d=$(fresh control-no-init)
grep -v '"init"' "$d/control.claude.raw.jsonl" > "$d/x" && mv "$d/x" "$d/control.claude.raw.jsonl"
expect "control claude stream has no init event: fails" "$d" 1 "FAIL control: claude inventory missing"

d=$(fresh control-missing)
rm -f -- "$d/control.claude.raw.jsonl"
expect "control claude stream missing: fails" "$d" 1 "FAIL control: claude inventory missing"

d=$(fresh control-error)
printf '%s\n' '{"type":"result","subtype":"error_during_execution","is_error":true,"result":"boom"}' \
  > "$d/control.claude.raw.jsonl"
status "$d" control 1 0 0                                      # an error-only stream, exit 1
expect "control claude error-only stream with exit 1: fails" "$d" 1 "FAIL control: claude inventory missing"

d=$(fresh claude-exit)
status "$d" dir 1 0 0                                          # a complete stream, but the call exited 1
expect "dir claude call exited 1 after a full stream: selects per-skill" "$d" 0 "SELECTED per-skill"

d=$(fresh timeout)
status "$d" dir 0 0 124                                        # marker written, then the timeout fired
expect "dir codex exec wrote its marker then exited 124: selects per-skill" "$d" 0 "SELECTED per-skill"

# ---- the Codex inventory is only the provider's developer skills block, resolved to the fixture
d=$(fresh user-example)
codex_pi "$d" dir "other-skill:r1" "<skills_instructions>
### Available skills
- probe-a: Skill probe-a. Use when asked. (file: r2/probe-a/SKILL.md)
- probe-b: Skill probe-b. Use when asked. (file: r2/probe-b/SKILL.md)
</skills_instructions>"                                        # probe names only in a user-role example
expect "probes only in a user-role example: selects per-skill" "$d" 0 "SELECTED per-skill"

d=$(fresh elsewhere)
codex_pi "$d" dir "probe-a:r0 probe-b:r2"                      # probe-a is a user-level skill, not the fixture's
expect "codex probe resolves outside the fixture: selects per-skill" "$d" 0 "SELECTED per-skill"

# ---- the invocation reply is exactly the marker line
d=$(fresh quoted)
claude_raw "$d" dir "probe-a probe-b" "I could not run /probe-a. It would have printed:
$MA"                                                           # quotes the marker in a refusal
expect "claude reply quotes the marker: selects per-skill" "$d" 0 "SELECTED per-skill"

# ---- finish: the verdict and skill-layout.txt are both written before it reports success
# finish_case <name> <results-dir> <plugin-dir> <want-rc 0|nonzero> <want "wrote" yes|no>
finish_case(){
  local out rc ok=1
  out="$(bash -c 'set -u; source "$1"; finish "$2" "$3"' _ "$RUN" "$2" "$3" 2>&1)"; rc=$?
  if [ "$4" = 0 ]; then [ "$rc" -eq 0 ] || ok=0; else [ "$rc" -ne 0 ] || ok=0; fi
  if printf '%s\n' "$out" | grep -q '^wrote '; then [ "$5" = yes ] || ok=0; else [ "$5" = no ] || ok=0; fi
  if [ "$ok" -eq 1 ]; then printf '  PASS  %s\n' "$1"; pass=$((pass+1))
  else printf '  FAIL  %s (rc=%s):\n%s\n' "$1" "$rc" "$out"; fail=$((fail+1)); fi
}
d=$(fresh finish-ok); mkdir -p "$tmp/plug-ok/scripts"
finish_case "finish writes verdict and layout" "$d" "$tmp/plug-ok" 0 yes
[ "$(cat "$tmp/plug-ok/scripts/skill-layout.txt" 2>/dev/null)" = dir ] && [ -s "$d/verdict.txt" ] \
  && { printf '  PASS  %s\n' "finish wrote dir and verdict.txt"; pass=$((pass+1)); } \
  || { printf '  FAIL  %s\n' "finish did not write dir and verdict.txt"; fail=$((fail+1)); }

d=$(fresh finish-layout); mkdir -p "$tmp/plug-bad/scripts/skill-layout.txt"   # unwritable destination
finish_case "finish fails when skill-layout.txt cannot be written" "$d" "$tmp/plug-bad" 1 no

d=$(fresh finish-verdict); mkdir -p "$d/verdict.txt" "$tmp/plug-v/scripts"   # unwritable results file
finish_case "finish fails when verdict.txt cannot be written" "$d" "$tmp/plug-v" 1 no
[ ! -e "$tmp/plug-v/scripts/skill-layout.txt" ] \
  && { printf '  PASS  %s\n' "no layout written after a failed verdict write"; pass=$((pass+1)); } \
  || { printf '  FAIL  %s\n' "layout written after a failed verdict write"; fail=$((fail+1)); }

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
