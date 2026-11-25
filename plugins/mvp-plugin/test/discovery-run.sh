#!/usr/bin/env bash
# Discovery lab: which Claude view of `.agents/skills` does each CLI load?
#
# For three layouts in a fresh fixture repo:
#   dir        .claude/skills -> ../.agents/skills
#   per-skill  .claude/skills/<n> -> ../../.agents/skills/<n>
#   control    only .agents/skills
# it records, per tool, the provider-reported skill inventory and one invocation:
#   Claude  inventory = `skills` of the system/init event of
#           `claude -p --output-format stream-json --verbose`; invocation = `/probe-a`
#           in that same call; its successful result event's `result` must be exactly the marker.
#   Codex   inventory = the "Available skills" list of `codex debug prompt-input`
#           (the model-visible prompt, rendered locally); invocation = `codex exec`
#           with `$probe-b`; its last message (`-o`) must be exactly the marker.
# Then it selects a layout (dir preferred, else per-skill) and writes it to
# PLUG/scripts/skill-layout.txt. Exit 0 only when every inventory was parsed from a
# call that exited 0, the selected layout lists each probe exactly once in each
# inventory (Codex entries resolving to the fixture's .agents/skills), both
# invocations exit 0 and reply with exactly their marker, and in the control
# Claude's inventory lacks the probes while Codex's has them.
#
# Usage:
#   discovery-run.sh --host            live on this machine with your existing Claude Code
#                                      and Codex logins (no API keys); fixtures under
#                                      mktemp -d, removed on exit; Codex `-s read-only`;
#                                      results in test/.discovery-results/host-<stamp>/
#   discovery-run.sh --host --dry-run  fixtures + commands, no provider call
#   discovery-run.sh                   live in Docker (Dockerfile.discovery); needs
#                                      CLAUDE_CODE_OAUTH_TOKEN and CODEX_API_KEY
#   discovery-run.sh --dry-run         build image + fixtures, print commands, no provider call
#   discovery-run.sh --verdict D       apply the verdict rules to a results dir D (tests)
# Inside the image (ENTRYPOINT): --inside <layout> [--dry-run]; prints a tar of results.
# It refuses unless the image's container marker is present.
# Overrides: DISCOVERY_CLAUDE_MODEL (default haiku), DISCOVERY_CODEX_MODEL (Docker
# default gpt-6-luna; on the host unset means the login's default model), DISCOVERY_IMAGE.
set -u

PROBES="probe-a probe-b"
LAYOUTS="dir per-skill control"
CLAUDE_MODEL="${DISCOVERY_CLAUDE_MODEL:-haiku}"
CODEX_MODEL="${DISCOVERY_CODEX_MODEL:-gpt-6-luna}"

marker(){ case "$1" in
  probe-a) echo "DISCOVERY-MARKER-PROBE-A-Q7K2" ;;
  probe-b) echo "DISCOVERY-MARKER-PROBE-B-W9M4" ;;
esac; }
invoked_probe(){ case "$1" in claude) echo probe-a ;; codex) echo probe-b ;; esac; }

# ---------------------------------------------------------------- verdict
# The verdict reads the raw evidence of a results dir. Per layout L:
#   L.status                    "claude exit N", "codex prompt-input exit N", "codex exec exit N"
#   L.claude.raw.jsonl          the Claude stream (init event = inventory, result event = reply)
#   L.codex.prompt-input.json   the Codex model-visible prompt (developer skills block = inventory)
#   L.codex.invoke              the Codex final message (`codex exec -o`)
# `derive` turns that evidence into these files under a work dir:
#   L.<tool>.inventory   present only when the inventory was parsed (empty = parsed, no skills);
#                        Claude: one name per line; Codex: "name<TAB>resolved SKILL.md path"
#   L.claude.cwd         the fixture dir from Claude's init event
#   L.<tool>.reply       the complete final reply (Claude: only a successful result event)
derive(){ # $1 results dir, $2 work dir
  python3 - "$1" "$2" "$LAYOUTS" <<'PY'
import json, os, re, sys
d, w, layouts = sys.argv[1], sys.argv[2], sys.argv[3].split()
def put(name, text):
    with open(os.path.join(w, name), "w", encoding="utf-8") as f:
        f.write(text)
def claude(L):
    init, result = None, None
    try:
        lines = open(os.path.join(d, L + ".claude.raw.jsonl"), encoding="utf-8").read().splitlines()
    except (OSError, ValueError):
        return
    for line in lines:
        try:
            e = json.loads(line)
        except ValueError:
            continue
        if not isinstance(e, dict):
            continue
        if e.get("type") == "system" and e.get("subtype") == "init" and init is None:
            init = e
        elif e.get("type") == "result":
            result = e
    if init is not None and isinstance(init.get("skills"), list) and isinstance(init.get("cwd"), str):
        put(L + ".claude.inventory", "".join(str(s) + "\n" for s in init["skills"]))
        put(L + ".claude.cwd", os.path.normpath(init["cwd"]))
    if (result is not None and result.get("subtype") == "success"
            and result.get("is_error") is False and isinstance(result.get("result"), str)):
        put(L + ".claude.reply", result["result"])
ENTRY = re.compile(r"^- ([^:\s]+): .* \(file: ([^()\s]+)\)$")
ROOT = re.compile(r"^- `([^`]+)` = `([^`]+)`$")
def codex(L):
    try:
        items = json.load(open(os.path.join(d, L + ".codex.prompt-input.json"), encoding="utf-8"))
    except (OSError, ValueError):
        items = None
    blocks = []
    for it in items if isinstance(items, list) else []:
        if not (isinstance(it, dict) and it.get("type") == "message" and it.get("role") == "developer"):
            continue
        for c in it.get("content") or []:
            t = c.get("text", "").strip() if isinstance(c, dict) and isinstance(c.get("text"), str) else ""
            if t.startswith("<skills_instructions>") and t.endswith("</skills_instructions>"):
                blocks.append(t)
    if len(blocks) != 1:
        return                      # no provider inventory block, or an ambiguous one
    sections, cur = {}, None
    for line in blocks[0].splitlines():
        if line.startswith("### "):
            cur = line[4:].strip()
            sections[cur] = []
        elif cur is not None and line != "</skills_instructions>":
            sections[cur].append(line)
    if "Available skills" not in sections:
        return
    roots = dict(m.groups() for m in map(ROOT.match, sections.get("Skill roots", [])) if m)
    rows = []
    for line in sections["Available skills"]:
        m = ENTRY.match(line)
        if not m:
            continue                # not a complete entry
        name, path = m.groups()
        head, _, rest = path.partition("/")
        if head in roots and rest:
            path = os.path.join(roots[head], rest)
        rows.append(name + "\t" + os.path.normpath(path) + "\n")
    put(L + ".codex.inventory", "".join(rows))
for L in layouts:
    claude(L)
    codex(L)
    try:
        put(L + ".codex.reply", open(os.path.join(d, L + ".codex.invoke"), encoding="utf-8").read())
    except (OSError, ValueError):
        pass
PY
}

exit_of(){ # $1 results dir, $2 layout, $3 command label; prints the recorded exit status
  sed -n "s/^$3 exit //p" "$1/$2.status" 2>/dev/null | head -1
}

inventory_reasons(){ # $1 results dir, $2 work dir, $3 layout: both inventories parsed from a clean exit
  local d="$1" w="$2" L="$3"
  [ -f "$w/$L.claude.inventory" ] || echo "$L: claude inventory missing (no init event)"      # rule:parsed
  [ "$(exit_of "$d" "$L" claude)" = 0 ] || echo "$L: claude call did not exit 0"              # rule:exit
  [ -f "$w/$L.codex.inventory" ] || echo "$L: codex inventory block missing"                  # rule:parsed
  [ "$(exit_of "$d" "$L" "codex prompt-input")" = 0 ] \
    || echo "$L: codex prompt-input did not exit 0"                                           # rule:exit
}

count(){ # $1 work dir, $2 layout, $3 tool, $4 probe: entries naming the probe
  local f="$1/$2.$3.inventory"
  [ -f "$f" ] || { echo 0; return; }
  cut -f1 "$f" | grep -cxF -- "$4" || true
}

codex_path_reasons(){ # $1 work dir, $2 layout, $3 probe: every Codex entry is the fixture's copy
  local w="$1" L="$2" p="$3" want path
  [ -f "$w/$L.claude.cwd" ] || { echo "$L: no fixture dir to resolve codex $p against"; return; }
  want="$(cat "$w/$L.claude.cwd")/.agents/skills/$p/SKILL.md"
  awk -F'\t' -v p="$p" '$1 == p { print $2 }' "$w/$L.codex.inventory" 2>/dev/null |
    while IFS= read -r path; do
      [ "$path" = "$want" ] || echo "$L: codex $p resolves to $path, not $want"   # rule:path
    done
}

reply_is(){ # $1 reply file, $2 marker: the complete reply is the marker line
  [ -f "$1" ] && { printf '%s' "$2" | cmp -s - "$1" || printf '%s\n' "$2" | cmp -s - "$1"; }
}

layout_reasons(){ # $1 results dir, $2 work dir, $3 layout; prints one reason per failed rule
  local d="$1" w="$2" L="$3" t p n
  inventory_reasons "$d" "$w" "$L"
  for t in claude codex; do
    for p in $PROBES; do
      n=$(count "$w" "$L" "$t" "$p")
      [ "$n" -ge 1 ] || echo "$L: $t inventory lacks $p"            # rule:listed
      [ "$n" -le 1 ] || echo "$L: $t inventory lists $p $n times"   # rule:once
      [ "$t" = claude ] || codex_path_reasons "$w" "$L" "$p"
    done
    p=$(invoked_probe "$t")
    reply_is "$w/$L.$t.reply" "$(marker "$p")" \
      || echo "$L: $t reply to $p is not exactly its marker"       # rule:marker
  done
  [ "$(exit_of "$d" "$L" "codex exec")" = 0 ] || echo "$L: codex exec did not exit 0"   # rule:exit
}

control_reasons(){ # $1 results dir, $2 work dir
  local d="$1" w="$2" p
  inventory_reasons "$d" "$w" control
  for p in $PROBES; do
    [ "$(count "$w" control claude "$p")" -eq 0 ] \
      || echo "control: claude inventory lists $p with no .claude link"   # rule:control-claude
    [ "$(count "$w" control codex "$p")" -ge 1 ] \
      || echo "control: codex inventory lacks $p"                         # rule:control-codex
    codex_path_reasons "$w" control "$p"
  done
}

verdict(){ # $1 results dir; prints SELECTED <layout> or FAIL lines; returns 0 on a selection
  local d="$1" w r all="" L rc=1
  w="$(mktemp -d)" || { echo "FAIL mktemp"; return 2; }
  derive "$d" "$w"
  r=$(control_reasons "$d" "$w")
  if [ -n "$r" ]; then
    printf '%s\n' "$r" | sed 's/^/FAIL /'
  else
    for L in dir per-skill; do                                           # rule:prefer
      r=$(layout_reasons "$d" "$w" "$L")
      if [ -z "$r" ]; then echo "SELECTED $L"; rc=0; break; fi
      all="$all$r"$'\n'
    done
    [ "$rc" -eq 0 ] || printf '%s' "$all" | sed '/^$/d; s/^/FAIL /'
  fi
  rm -rf -- "$w"
  return "$rc"
}

# ---------------------------------------------------------------- inside the image
make_fixture(){ # $1 layout, $2 fixture dir
  local L="$1" F="$2" p
  mkdir -p "$F" && git -C "$F" init -q
  for p in $PROBES; do
    mkdir -p "$F/.agents/skills/$p"
    cat > "$F/.agents/skills/$p/SKILL.md" <<EOF
---
name: $p
description: Discovery probe $p. Use only when the user invokes $p by name.
---
Reply with exactly this line and nothing else:
$(marker "$p")
EOF
  done
  case "$L" in
    dir) mkdir -p "$F/.claude" && ln -s ../.agents/skills "$F/.claude/skills" ;;
    per-skill) mkdir -p "$F/.claude/skills"
      for p in $PROBES; do ln -s "../../.agents/skills/$p" "$F/.claude/skills/$p"; done ;;
    control) ;;
    *) echo "unknown layout: $L" >&2; return 2 ;;
  esac
  git -C "$F" add -A && git -C "$F" -c user.email=lab@example.invalid -c user.name=lab commit -qm fixture
}

run_layout(){ # $1 layout, $2 fixture dir, $3 out dir, $4 --dry-run or "", rest: extra `codex exec` args
  local L="$1" F="$2" O="$3" dry="$4"; shift 4
  mkdir -p "$O"
  make_fixture "$L" "$F" >/dev/null || return 2
  local claude_cmd=(claude -p --output-format stream-json --verbose --max-turns 2
    --model "$CLAUDE_MODEL" --no-session-persistence "/probe-a")
  local codex_inv_cmd=(codex debug prompt-input)
  local codex_cmd=(codex exec --json --ephemeral "$@" -o "$O/$L.codex.invoke" "\$probe-b")
  if [ "$dry" = "--dry-run" ]; then
    {
      echo "== layout $L: fixture $F"
      (cd "$F" && find .agents .claude -maxdepth 3 \( -type l -o -name SKILL.md \) -printf '%p %l\n' 2>/dev/null | sort)
      echo "-- would run in $F (no provider call made):"
      printf '  %q' "${claude_cmd[@]}"; echo " > $O/$L.claude.raw.jsonl"
      printf '  %q' "${codex_inv_cmd[@]}"; echo " > $O/$L.codex.prompt-input.json"
      printf '  %q' "${codex_cmd[@]}"; echo " > $O/$L.codex.raw.jsonl"
    } >&2
    return 0
  fi
  (cd "$F" && timeout 300 "${claude_cmd[@]}") > "$O/$L.claude.raw.jsonl" 2> "$O/$L.claude.stderr"
  echo "claude exit $?" > "$O/$L.status"
  (cd "$F" && timeout 120 "${codex_inv_cmd[@]}") > "$O/$L.codex.prompt-input.json" 2> "$O/$L.codex.prompt-input.stderr"
  echo "codex prompt-input exit $?" >> "$O/$L.status"
  (cd "$F" && timeout 300 "${codex_cmd[@]}" < /dev/null) > "$O/$L.codex.raw.jsonl" 2> "$O/$L.codex.stderr"
  echo "codex exec exit $?" >> "$O/$L.status"
}

# Baked into the image by Dockerfile.discovery; `--inside` runs nowhere else.
CONTAINER_MARKER=/opt/discovery/container-marker
CONTAINER_TOKEN=mvp-plugin-discovery-container

inside(){ # $1 layout, $2 optional --dry-run; result files go to stdout as a tar
  local L="$1" dry="${2:-}" O=/tmp/out
  # Checked before any fixture or command exists: off the image this would bypass the sandbox.
  [ "$(cat "$CONTAINER_MARKER" 2>/dev/null)" = "$CONTAINER_TOKEN" ] \
    || { echo "FAIL --inside runs only in the discovery container (no $CONTAINER_MARKER)" >&2; return 2; }
  # The throwaway container is the sandbox, so Codex runs unsandboxed here only.
  run_layout "$L" /tmp/fixture "$O" "$dry" \
    --dangerously-bypass-approvals-and-sandbox -m "$CODEX_MODEL" || return $?
  [ "$dry" = "--dry-run" ] || tar -C "$O" -cf - .
}

# ---------------------------------------------------------------- docker (host side)
docker_mode(){ # $1 optional --dry-run
  local dry="${1:-}" here plug image stamp res L rc
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  plug="$(cd "$here/.." && pwd)"
  image="${DISCOVERY_IMAGE:-mvp-plugin-discovery:claude-2.1.332-codex-0.172.0}"
  command -v docker >/dev/null || { echo "FAIL docker not found" >&2; return 2; }
  if [ "$dry" != "--dry-run" ]; then
    [ -n "${CLAUDE_CODE_OAUTH_TOKEN:-}" ] || { echo "FAIL CLAUDE_CODE_OAUTH_TOKEN is not set" >&2; return 2; }
    [ -n "${CODEX_API_KEY:-}" ] || { echo "FAIL CODEX_API_KEY is not set" >&2; return 2; }
  fi
  echo "== build $image" >&2
  docker build -q -f "$here/Dockerfile.discovery" -t "$image" "$here" >&2 || { echo "FAIL image build" >&2; return 2; }
  local envs=(-e DISCOVERY_CLAUDE_MODEL="$CLAUDE_MODEL" -e DISCOVERY_CODEX_MODEL="$CODEX_MODEL")
  if [ "$dry" = "--dry-run" ]; then
    for L in $LAYOUTS; do
      echo "-- host: docker run --rm ${envs[*]} -e CLAUDE_CODE_OAUTH_TOKEN -e CODEX_API_KEY $image $L | tar -x -C <results>/" >&2
      docker run --rm "${envs[@]}" "$image" "$L" --dry-run || { echo "FAIL dry run of $L" >&2; return 2; }
    done
    echo "DRY-RUN OK: image built, fixtures made, no provider called; skill-layout.txt untouched" >&2
    return 0
  fi
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"
  res="$here/.discovery-results/$stamp"
  mkdir -p "$res"
  for L in $LAYOUTS; do
    echo "== layout $L" >&2
    docker run --rm "${envs[@]}" -e CLAUDE_CODE_OAUTH_TOKEN -e CODEX_API_KEY "$image" "$L" \
      | tar -x -C "$res" || { echo "FAIL container run for $L" >&2; return 2; }
  done
  finish "$res" "$plug"
}

finish(){ # $1 results dir, $2 plugin dir; runs the verdict, writes skill-layout.txt on a pass
  local res="$1" plug="$2" out rc dest="$2/scripts/skill-layout.txt"
  out="$(verdict "$res")"; rc=$?
  printf '%s\n' "$out"
  printf '%s\n' "$out" > "$res/verdict.txt" \
    || { echo "FAIL could not write $res/verdict.txt; skill-layout.txt untouched" >&2; return 2; }
  if [ "$rc" -ne 0 ]; then
    echo "no layout selected; skill-layout.txt untouched; results $res" >&2
    return "$rc"
  fi
  printf '%s\n' "${out#SELECTED }" > "$dest" \
    || { echo "FAIL could not write $dest; results $res" >&2; return 2; }
  echo "wrote $dest (${out#SELECTED }); results $res" >&2
}

# ---------------------------------------------------------------- host (existing logins)
host_mode(){ # $1 optional --dry-run
  local dry="${1:-}" here plug root stamp res L t rc=0
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  plug="$(cd "$here/.." && pwd)"
  if [ "$dry" != "--dry-run" ]; then
    for t in claude codex python3; do
      command -v "$t" >/dev/null || { echo "FAIL $t not found" >&2; return 2; }
    done
  fi
  # Codex stays inside its read-only sandbox on the host; never bypass it here.
  local codex_args=(-s read-only)
  [ -z "${DISCOVERY_CODEX_MODEL:-}" ] || codex_args+=(-m "$DISCOVERY_CODEX_MODEL")
  root="$(mktemp -d)" || { echo "FAIL mktemp" >&2; return 2; }
  trap "rm -rf -- $(printf '%q' "$root")" EXIT   # root is local; expand it now
  echo "== host mode: fixtures under $root (removed on exit), your existing Claude Code and Codex logins" >&2
  echo "   note: user-level skills and hooks also load on the host; only the probe names are counted" >&2
  if [ "$dry" = "--dry-run" ]; then
    for L in $LAYOUTS; do
      run_layout "$L" "$root/$L/repo" "$root/$L/out" --dry-run "${codex_args[@]}" \
        || { echo "FAIL dry run of $L" >&2; return 2; }
    done
    echo "DRY-RUN OK: fixtures made, no provider called; skill-layout.txt untouched" >&2
    return 0
  fi
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"
  res="$here/.discovery-results/host-$stamp"
  mkdir -p "$res"
  for L in $LAYOUTS; do
    echo "== layout $L" >&2
    run_layout "$L" "$root/$L/repo" "$res" "" "${codex_args[@]}" || { echo "FAIL fixture for $L" >&2; return 2; }
  done
  finish "$res" "$plug" || rc=$?
  echo "note: user-level skills and hooks also loaded; the verdict counts only probe-a and probe-b" >&2
  return "$rc"
}

# Dispatch only when run, so the offline tests can source the functions.
[ "${BASH_SOURCE[0]}" = "$0" ] || return 0
case "${1:-}" in
  --inside) shift; inside "$@" ;;
  --verdict) [ -d "${2:-}" ] || { echo "usage: $0 --verdict <results-dir>" >&2; exit 2; }; verdict "$2" ;;
  --host) host_mode "${2:-}" ;;
  ""|--dry-run) docker_mode "${1:-}" ;;
  -h|--help) sed -n '2,35p' "$0" ;;
  *) echo "unknown argument: $1 (see --help)" >&2; exit 2 ;;
esac
