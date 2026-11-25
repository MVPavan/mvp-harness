#!/usr/bin/env bash
# smoke-codex.sh — prove the published plugin installs and is discovered by Codex,
# in a throwaway HOME so the developer's real ~/.codex is never touched.
#
#   smoke-codex.sh <marketplace-root>
#   smoke-codex.sh --parse-only <prompt-input file> [<marketplace-root>]
#
# The full smoke asserts that marketplace add + plugin add succeed and `codex
# plugin list --json` shows mvp-plugin, then runs `codex debug prompt-input` and
# fails when it exits nonzero, before any parsing. The parse step (alone with
# --parse-only; the marketplace defaults to the one holding this script) needs
# a recognizable successful prompt result: a JSON item list with exactly one
# developer <skills_instructions> block that has an "Available skills" section.
# Entry paths written `<alias>/...` are expanded through the block's "Skill
# roots" section first. Every packaged plugin skill needs an agents/openai.yaml
# with one explicit allow_implicit_invocation: true|false. Of the entries, those
# under an mvp-plugin skills/ directory must be exactly the skills whose sidecar
# says true, so zero matched is a pass when every sidecar says false (slash-only
# skills are never listed implicitly).
#
# SMOKE_PROMPT_CMD: an executable run in place of `codex debug prompt-input`
# (given the same prompt argument), for tests.
set -euo pipefail

# parse <prompt-input file> <plugin-dir>
parse() {
  python3 - "$1" "$2" <<'PY'
import json, os, re, sys
path, plugin = sys.argv[1:3]
try:
    items = json.load(open(path, encoding="utf-8"))
except (OSError, ValueError) as e:
    sys.exit(f"FAIL: prompt-input is not JSON ({e})")
blocks = []
for it in items if isinstance(items, list) else []:
    if isinstance(it, dict) and it.get("type") == "message" and it.get("role") == "developer":
        for c in it.get("content") or []:
            t = c.get("text", "").strip() if isinstance(c, dict) and isinstance(c.get("text"), str) else ""
            if t.startswith("<skills_instructions>") and t.endswith("</skills_instructions>"):
                blocks.append(t)
if len(blocks) != 1:
    sys.exit(f"FAIL: prompt-input has {len(blocks)} skills blocks, want exactly one")
sections, cur = {}, None
for line in blocks[0].splitlines():
    if line.startswith("### "):
        cur = line[4:].strip(); sections[cur] = []
    elif cur is not None and line != "</skills_instructions>":
        sections[cur].append(line)
if "Available skills" not in sections:
    sys.exit("FAIL: prompt-input skills block has no 'Available skills' section")
# Skill roots: `- `<alias>` = `<dir>`` rows; an entry path `<alias>/...` is
# expanded to `<dir>/...` before it is classified.
root_row = re.compile(r"^- `?([^`\s]+)`? = `?([^`\s]+)`?$")
roots = {}
for line in sections.get("Skill roots", []):
    if r := root_row.match(line):
        roots[r.group(1)] = r.group(2).rstrip("/")
# `- <name>: <description> (file: <path>)`; <name> may hold colons
# (`mvp-plugin:adopt`), so it ends at the first `: `.
entry = re.compile(r"^- (\S+?): .* \(file: ([^()\s]+)\)$")
ours = re.compile(r"(^|/)mvp-plugin/(.+/)?skills/([a-z0-9-]+)/SKILL\.md$")
got = set()
for line in sections["Available skills"]:
    m = entry.match(line)
    if not m:
        continue
    f = m.group(2)
    head, sep, tail = f.partition("/")
    if sep and head in roots:
        f = roots[head] + "/" + tail
    if o := ours.search(f):
        got.add(o.group(3))
# Every packaged plugin skill needs a sidecar with an explicit policy.
want, hidden, missing = set(), set(), []
skills = os.path.join(plugin, "skills")
policy = re.compile(r"^\s*allow_implicit_invocation:\s*(true|false)\s*$", re.M)
for n in sorted(os.listdir(skills)) if os.path.isdir(skills) else []:
    if not os.path.isdir(os.path.join(skills, n)):
        continue
    y = os.path.join(skills, n, "agents", "openai.yaml")
    v = policy.findall(open(y, encoding="utf-8").read()) if os.path.isfile(y) else []
    if len(v) != 1:
        missing.append(n)
    else:
        (want if v[0] == "true" else hidden).add(n)
if missing:
    sys.exit("FAIL: plugin skill(s) without an explicit allow_implicit_invocation in agents/openai.yaml: " + " ".join(missing))
if not want | hidden:
    sys.exit(f"FAIL: no plugin skills under {skills}")
bad = sorted(got & hidden)
if bad:
    sys.exit("FAIL: slash-only skill(s) implicitly listed: " + " ".join(bad))
if got != want:
    sys.exit(f"FAIL: implicit plugin skills listed {sorted(got)}, want {sorted(want)}")
print(f"OK   codex lists {len(got)} implicit plugin skill(s); {len(hidden)} slash-only hidden")
PY
}

if [ "${1:-}" = --parse-only ]; then
  [ $# -ge 2 ] || { echo "usage: smoke-codex.sh --parse-only <prompt-input file> [<marketplace-root>]" >&2; exit 2; }
  MKT="${3:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
  parse "$2" "$MKT/plugins/mvp-plugin"
  exit
fi

MKT="$(cd "${1:?usage: smoke-codex.sh <marketplace-root>}" && pwd)"
PLUGIN="$MKT/plugins/mvp-plugin"
command -v codex >/dev/null 2>&1 || { echo "codex CLI not on PATH — skipping smoke"; exit 0; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
ORIG_HOME="$HOME"
export HOME="$TMP/home"; mkdir -p "$HOME/.codex"
unset CODEX_HOME   # codex honours CODEX_HOME; a developer's setting would point the smoke at the real config
# Reuse the real auth so codex does not prompt; everything else is fresh.
[ -f "$ORIG_HOME/.codex/auth.json" ] && cp "$ORIG_HOME/.codex/auth.json" "$HOME/.codex/"

cd "$TMP"; git init -q scratch-repo; cd scratch-repo
codex plugin marketplace add "$MKT" >/dev/null 2>&1 || { echo "FAIL: codex plugin marketplace add $MKT"; exit 1; }
codex plugin add mvp-plugin@mvp-harness >/dev/null 2>&1 || { echo "FAIL: codex plugin add mvp-plugin@mvp-harness"; exit 1; }
codex plugin list --json 2>/dev/null | grep -q '"name": *"mvp-plugin"' || { echo "FAIL: mvp-plugin not in codex plugin list --json"; exit 1; }
echo "OK   marketplace add + plugin add + list"

rc=0
if [ -n "${SMOKE_PROMPT_CMD:-}" ]; then
  timeout 180 "$SMOKE_PROMPT_CMD" "list skills" > "$TMP/prompt-input.json" 2>/dev/null || rc=$?
else
  timeout 180 codex debug prompt-input "list skills" > "$TMP/prompt-input.json" 2>/dev/null || rc=$?
fi
[ "$rc" -eq 0 ] || { echo "FAIL: codex debug prompt-input exited $rc"; exit 1; }
parse "$TMP/prompt-input.json" "$PLUGIN"
