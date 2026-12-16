#!/usr/bin/env bash
# doctor — verify a repo's model-B harness: read-only, it writes nothing.
# PASS/WARN/FAIL/INFO/INCOMPLETE per check. Exit 0: every check ran and none
# failed; 1: at least one FAIL; 2: refused (the workshop); 3: no FAIL, but a
# required check could not run (no PyYAML for the skill pointers or Replaces
# lines, a present bead-mirror workflow that cannot be compared), each named on
# the closing INCOMPLETE line. Missing optional tools (bd, codex), the plugin not
# installed and an edited shipped file are WARNs with the fix.
#
# Doctor runs no repository code and opens nothing through a link below the
# repo: every Python it starts goes through the python3 function below (so the
# helpers in lib/common.sh use it too), which ignores the caller's PYTHON*
# variables (-E: PYTHONPATH, PYTHONHOME, PYTHONSTARTUP...), puts neither the
# script's nor the working directory on the import path (-P) and writes no
# bytecode (-B), keeping the user's site-packages (PyYAML); on a Python older
# than 3.11 it runs fully isolated (-I -B), where a user-site PyYAML may be
# missing (incomplete, exit 3). A linked path it would read is a FAIL naming
# it, left unread; a linked .gitmodules (the workshop marker) is a FAIL too.
#
# Checks: plugin per tool and DUPLICATE skill loading (this machine only); the
# installer's records in .repo-context/ (a legacy root .harness-*.txt fails); the
# stamp, update conflicts, repo-owned and declared-name collisions, the Claude
# view, routes.md Replaces lines, the hook settings files (strict JSON, portable
# hook commands), hook launchers (executable; an edited one still parses), the
# wiring record and the bead mirror (lib/doctor-check.py); every broken skill
# pointer in .agents/skills (skill-catalog.py --pointers-only, naming file:line);
# Codex hook trust; beads; the overlay filled; the delegation roster; update
# available.
#
# Optional mode: `doctor.sh --reproducer` prints a sanitized, human-reviewable
# YAML reproducer template to stdout (read-only; writes nothing, exports nothing).
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"

REPRODUCER=0
while [ $# -gt 0 ]; do
  case "$1" in
    --reproducer) REPRODUCER=1 ;;
    *) printf 'usage: doctor.sh [--reproducer]\n' >&2; exit 2 ;;
  esac
  shift
done

# No Python doctor starts imports from the target, the working directory or an
# inherited PYTHONPATH, or writes bytecode (see the header).
if command python3 -I -B -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then PYFLAGS=(-E -P -B)
else PYFLAGS=(-I -B); fi
python3(){ command python3 "${PYFLAGS[@]}" "$@"; }
# Capture TARGET without stripping trailing newlines in the directory name.
if [ -n "${CLAUDE_PROJECT_DIR:-}" ]; then
  TARGET="$CLAUDE_PROJECT_DIR"
elif git rev-parse --show-toplevel >/dev/null 2>&1; then
  TARGET="$(git rev-parse --show-toplevel; printf x)"
  TARGET="${TARGET%$'\n'x}"
else
  TARGET="$(pwd; printf x)"
  TARGET="${TARGET%$'\n'x}"
fi
pass=0; warn=0; fail=0; incomplete=()
P(){ printf '  PASS  %s\n' "$1"; pass=$((pass+1)); }
W(){ printf '  WARN  %s\n' "$1"; warn=$((warn+1)); }
F(){ printf '  FAIL  %s\n' "$1"; fail=$((fail+1)); }
I(){ printf '  INFO  %s\n' "$1"; }
N(){ printf '  INCOMPLETE  %s\n' "$2"; incomplete+=("$1"); }  # N <check> <why>
# linked_at <rel>: the first component of <rel> below the target that is a link
# (the leaf too), printed; status 1 when there is none.
linked_at(){
  local p="$TARGET" rest="$1" part
  while [ -n "$rest" ]; do
    part="${rest%%/*}"; if [ "$part" = "$rest" ]; then rest=""; else rest="${rest#*/}"; fi
    p="$p/$part"
    if [ -L "$p" ]; then printf '%s' "${p#"$TARGET"/}"; return 0; fi
  done
  return 1
}
# readable <rel>: 0 when <rel> is not reached through a link; else a FAIL naming it.
readable(){
  local l; l="$(linked_at "$1")" || return 0
  F "$1 is reached through the link $l (-> $(readlink "$TARGET/$l")); not read (doctor never follows a link)"
  return 1
}

if [ "$REPRODUCER" -eq 1 ]; then
  if hp_is_workshop "$TARGET" 2>/dev/null && [ -z "$HP_WORKSHOP_LINK" ]; then
    printf '  SKIP  %s is the workshop (it publishes the plugin): doctor --reproducer runs in adopted repos\n' "$TARGET" >&2
    exit 2
  fi
  if ! python3 -c '' 2>/dev/null; then
    printf 'doctor --reproducer: python3 is required\n' >&2
    exit 3
  fi
  pub_ver="unknown"; pub_sha=""
  if [ -f "$HP_PLUGIN_DIR/publish-info.txt" ] && [ ! -L "$HP_PLUGIN_DIR/publish-info.txt" ]; then
    pub_ver="$(sed -n 's/^plugin-version	//p' "$HP_PLUGIN_DIR/publish-info.txt" | head -n1)"
    pub_sha="$(sed -n 's/^source-commit	//p' "$HP_PLUGIN_DIR/publish-info.txt" | head -n1)"
    [ -n "$pub_ver" ] || pub_ver="unknown"
  fi
  bd_ver="absent"
  if command -v bd >/dev/null 2>&1; then
    bd_ver="$(bd version 2>/dev/null | head -n1 | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n1)"
    [ -n "$bd_ver" ] || bd_ver="present"
  fi
  py_ver="$(python3 -c 'import sys; print(f"{sys.version_info[0]}.{sys.version_info[1]}.{sys.version_info[2]}")' 2>/dev/null || printf 'unknown')"
  os_name="$(uname -s 2>/dev/null || printf 'unknown')"
  utc_day="$(date -u +%Y-%m-%d 2>/dev/null || printf 'YYYY-MM-DD')"
  REPRO_TARGET="$TARGET" REPRO_HOME="${HOME:-}" REPRO_SCRIPT="$SCRIPT_DIR/doctor.sh" \
    REPRO_PLUGIN="$HP_PLUGIN_DIR" REPRO_PUB_VER="$pub_ver" REPRO_PUB_SHA="$pub_sha" \
    REPRO_OS="$os_name" REPRO_BASH="${BASH_VERSION:-unknown}" REPRO_PY="$py_ver" \
    REPRO_BD="$bd_ver" REPRO_DAY="$utc_day" \
    python3 - <<'PY'
import json, os, re, subprocess, sys

def q(s):
    return json.dumps(s, ensure_ascii=False)

target = os.environ.get("REPRO_TARGET", "")
home = os.environ.get("REPRO_HOME", "")
child_env = dict(os.environ)
child_env["CLAUDE_PLUGIN_ROOT"] = os.environ.get("REPRO_PLUGIN", "")
child_env["CLAUDE_PROJECT_DIR"] = target
proc = subprocess.run(
    ["bash", os.environ["REPRO_SCRIPT"]],
    env=child_env,
    stdout=subprocess.PIPE,
    stderr=subprocess.STDOUT,
    text=True,
    errors="replace",
    check=False,
)
doc_rc = proc.returncode

repls = []
seen_vals = set()
for val, tok in ((target, "<REPO>"), (home, "<HOME>")):
    if not val:
        continue
    norm = val.rstrip("/\\")
    if norm and norm not in seen_vals:
        seen_vals.add(norm)
        repls.append((norm, tok))
    try:
        rp = os.path.realpath(val).rstrip("/\\")
        if rp and rp not in seen_vals:
            seen_vals.add(rp)
            repls.append((rp, tok))
    except OSError:
        pass
# Longest first so <REPO> inside <HOME> becomes <REPO>, not <HOME>/...
repls.sort(key=lambda pair: len(pair[0]), reverse=True)
# Precompile overlapping root matchers (with trailing path/delimiter boundaries)
# plus URL and SCP start matchers for interval-based remote/root redaction.
repl_pats = [
    (re.compile(r"(?=(" + re.escape(val) + r"(?=$|[/\\\s\"',;:)\]\}>@#?])))"), tok)
    for val, tok in repls
]
URL_START_RE = re.compile(r"(?:git\+)?(?:https?|ssh|git|file)://")
SCP_START_RE = re.compile(r"(?:(?<=\\[tnr])|(?<![A-Za-z0-9_.\\-]))[A-Za-z0-9_.-]+@[A-Za-z0-9_.-]+:")

def _is_safe_view_link(dest):
    if dest == "../.agents/skills":
        return True
    prefix = "../../.agents/skills/"
    if dest.startswith(prefix):
        name = dest[len(prefix):]
        return bool(name) and name not in (".", "..") and re.fullmatch(r"[A-Za-z0-9._-]+", name) is not None
    return False

def _scrub_dest(dest):
    return dest if _is_safe_view_link(dest) else "<LINK_TARGET>"

def _find_root_spans(s):
    all_cands = []
    spans = []
    for pat, tok in repl_pats:
        for m in pat.finditer(s):
            rs, re_ = m.start(1), m.end(1)
            all_cands.append((rs, re_, tok))
            if rs == 0 or s[rs - 1] in ' \t\r\n"\'([{:;=,/' or (rs >= 2 and s[rs - 2 : rs] == "\\t"):
                spans.append((rs, re_, tok))
    # Also retain any candidate that strictly overlaps an already recognized root span
    # (e.g. a normalized crossing-overlap path where the second root starts right after a path segment).
    changed = True
    while changed:
        changed = False
        for cand in all_cands:
            if cand in spans:
                continue
            cs, ce, _ = cand
            if any(rs < ce and cs < re_ for rs, re_, _ in spans):
                spans.append(cand)
                changed = True
    return spans

def _extend_remote(s, pos, root_spans):
    end = pos
    floor_end = pos
    n = len(s)
    while end < n:
        if s[end] not in ' \t\r\n"<>':
            end += 1
            continue
        bridged = end
        for rs, re_, _ in root_spans:
            if pos <= rs <= end < re_ and re_ > bridged:
                bridged = re_
        for val, _ in repls:
            idx = pos
            vlen = len(val)
            while idx <= end:
                rs = s.find(val, idx)
                if rs == -1 or rs > end:
                    break
                re_ = rs + vlen
                if re_ > bridged and (re_ == n or s[re_] in '/\\ \t\r\n"\',;:)]}>@#?'):
                    bridged = re_
                idx = rs + 1
        if bridged > end:
            end = bridged
            if bridged > floor_end:
                floor_end = bridged
            continue
        break
    return end, floor_end

def _trim_remote_end(s, start, end, floor_end):
    while end > floor_end and end > start:
        ch = s[end - 1]
        if ch not in ".,;:)]}>\"'":
            break
        if ch == ")" and s[start:end].count("(") >= s[start:end].count(")"):
            break
        end -= 1
    return end

_LINK_RULES = (
    (
        re.compile(r"\(-> .+\)(?=(?:; (?:the Claude view|not read|its harness block|its state|the mirror state)|: the workshop marker))"),
        lambda _m: "(-> <LINK_TARGET>)",
    ),
    (
        re.compile(r"(is a link to )(.+)(; skill-layout\.txt\b)"),
        lambda m: m.group(1) + _scrub_dest(m.group(2)) + m.group(3),
    ),
    (
        re.compile(r"(Claude view: \.claude/skills(?:/[^\n]+?)? -> )(.+)(, not (?:\.\./\.agents/skills \(skill-layout\.txt: dir\)|\.\./\.\./\.agents/skills/[^\n]+)$)"),
        lambda m: m.group(1) + _scrub_dest(m.group(2)) + m.group(3),
    ),
    (
        re.compile(r"(wiring: link .+? -> )(.+)(, recorded -> )(.+)$"),
        lambda m: m.group(1) + _scrub_dest(m.group(2)) + m.group(3) + _scrub_dest(m.group(4)),
    ),
    (
        re.compile(r"(wiring: link .+? -> )(.+)( is gone(?: \(a real entry is there\))?: run update$)"),
        lambda m: m.group(1) + _scrub_dest(m.group(2)) + m.group(3),
    ),
    (
        re.compile(r"(linked entry .+? -> )(.+)( — not read \(--contained follows no link\)$)"),
        lambda m: m.group(1) + _scrub_dest(m.group(2)) + m.group(3),
    ),
    (
        re.compile(r"(linked entry .+? -> )(.+)$"),
        lambda m: m.group(1) + _scrub_dest(m.group(2)),
    ),
    (
        re.compile(r"(dangling link: .+? -> )(.+)(\s+\(\.agents/skills is missing\)$)"),
        lambda m: m.group(1) + _scrub_dest(m.group(2)) + m.group(3),
    ),
    (
        re.compile(r"(dangling link: .+? -> )(.+)$"),
        lambda m: m.group(1) + _scrub_dest(m.group(2)),
    ),
)

def scrub(line):
    s = line.strip()
    # 1. Redact structured symlink-target diagnostics first (targets may contain spaces, parens, commas, semicolons).
    matched_link = False
    for pat, repl in _LINK_RULES:
        s2, n = pat.subn(repl, s)
        if n:
            s = s2
            matched_link = True
            break
    if not matched_link:
        s = re.sub(r"\(-> [^)]+\)", "(-> <LINK_TARGET>)", s)
        s = re.sub(
            r"(?<!\()(->\s+)(.+?)(\): run update$|, not\b|;|$)",
            lambda m: m.group(1) + _scrub_dest(m.group(2)) + m.group(3),
            s,
        )
    # 2. Interval-based remote and local-root redaction:
    #    - Locate all (possibly overlapping) local-root spans first so remotes can bridge
    #      spaced or overlapping roots without splitting, and so SCP/URL matches starting
    #      inside a recognized local root cannot tear it apart.
    #    - Accept non-overlapping remote spans first (earliest start, longest end), then
    #      accept remaining non-overlapping local-root spans (longest first).
    root_spans = _find_root_spans(s)
    raw_remotes = []
    for m in URL_START_RE.finditer(s):
        if any(rs < m.start() < re_ for rs, re_, _ in root_spans):
            continue
        body_end, floor_end = _extend_remote(s, m.end(), root_spans)
        if body_end > m.end():
            end = _trim_remote_end(s, m.start(), body_end, floor_end)
            if end > m.end():
                raw_remotes.append((m.start(), end, "<REMOTE>"))
    for m in SCP_START_RE.finditer(s):
        if any(rs <= m.start() < re_ for rs, re_, _ in root_spans):
            continue
        body_end, floor_end = _extend_remote(s, m.end(), root_spans)
        if body_end > m.end():
            end = _trim_remote_end(s, m.start(), body_end, floor_end)
            if end > m.end():
                raw_remotes.append((m.start(), end, "<REMOTE>"))
    accepted_remotes = []
    for rs, re_, tok in sorted(raw_remotes, key=lambda x: (x[0], -x[1])):
        if not any(rs < ae and as_ < re_ for as_, ae, _ in accepted_remotes):
            accepted_remotes.append((rs, re_, tok))
    rem_roots = [
        (rs, re_, tok)
        for rs, re_, tok in root_spans
        if not any(rs < ae and as_ < re_ for as_, ae, _ in accepted_remotes)
    ]
    merged_roots = []
    for rs, re_, tok in sorted(rem_roots, key=lambda x: (x[0], -x[1])):
        if merged_roots and rs < merged_roots[len(merged_roots) - 1][1]:
            ps, pe, ptok = merged_roots[len(merged_roots) - 1]
            ntok = "<REPO>" if (ptok == "<REPO>" or tok == "<REPO>") else ptok
            merged_roots[len(merged_roots) - 1] = (ps, max(pe, re_), ntok)
        else:
            merged_roots.append((rs, re_, tok))
    accepted = sorted(accepted_remotes + merged_roots, key=lambda x: x[0])
    if accepted:
        out = []
        cur = 0
        for rs, re_, tok in accepted:
            out.append(s[cur:rs])
            out.append(tok)
            cur = re_
        out.append(s[cur:])
        s = "".join(out)
    # 3. Scrub any remaining generic /home/<user>, /Users/<user>, or Windows Users paths.
    s = re.sub(r"(?<![A-Za-z0-9_.-])/(?:home|Users)/[A-Za-z0-9_.-]+", "<HOME>", s)
    s = re.sub(r"[A-Za-z]:\\Users\\[^\\\s]+", "<HOME>", s)
    return s

summary = []
for raw in proc.stdout.splitlines():
    st = raw.strip()
    if st.startswith(("FAIL  ", "INCOMPLETE  ", "WARN  ")):
        summary.append(scrub(st))

pver = os.environ.get("REPRO_PUB_VER", "unknown")
psha = os.environ.get("REPRO_PUB_SHA", "")
ver_str = f"{pver} ({psha})" if psha else pver
day = os.environ.get("REPRO_DAY", "YYYY-MM-DD")

lines = [
    "# Human-reviewed adopter failure reproducer (generated read-only by doctor.sh --reproducer).",
    "# Nothing was written or exported. Review every line, replace all TODO fields,",
    "# scrub any remaining project-specific names or secrets, and hand back manually",
    "# (e.g. an issue or PR on the upstream repo listed in .repo-context/harness-settings.txt).",
    f"id: {day}-short-slug",
    "status: open",
    f"plugin_version: {q(ver_str)}",
    f"runtime: {q('TODO: claude-code | codex | antigravity | installer | doctor')}",
    "kind: deterministic  # or: behavioral",
    f"request: {q('TODO: exact command, slash skill, or prompt that triggered the failure')}",
    f"observed: {q('TODO: what actually happened (exit code, output, or agent action)')}",
    f"expected: {q('TODO: expected artifact, exit code, or behavior')}",
    "check: null  # for kind: deterministic, set to e.g. check.sh inside the reproducer folder",
    "environment:",
    f"  os: {q(os.environ.get('REPRO_OS', 'unknown'))}",
    f"  bash: {q(os.environ.get('REPRO_BASH', 'unknown'))}",
    f"  python: {q(os.environ.get('REPRO_PY', 'unknown'))}",
    f"  bd: {q(os.environ.get('REPRO_BD', 'absent'))}",
    f"  doctor_exit: {int(doc_rc)}",
]
if summary:
    lines.append("doctor_summary:")
    for item in summary:
        lines.append(f"  - {q(item)}")
else:
    lines.append("doctor_summary: []")
lines.append(f"notes: {q('TODO: optional sanitized context; remove any repo-specific names')}")
sys.stdout.write("\n".join(lines) + "\n")
PY
  exit $?
fi

printf '#### mvp-plugin doctor — %s\n' "$TARGET"
if hp_is_workshop "$TARGET" 2>/dev/null; then
  if [ -n "$HP_WORKSHOP_LINK" ]; then
    F ".gitmodules is a link (-> $(readlink "$HP_WORKSHOP_LINK")): the workshop marker is not read through it (doctor never follows a link); adopt, update, fork and --remove refuse here until it is a regular file"
  else
    printf '  SKIP  %s is the workshop (it publishes the plugin): doctor checks adopted repos; run scripts/publish-plugin.sh --check here\n' "$TARGET"
    exit 2
  fi
fi
LAYOUT="$(grep -vE '^[[:space:]]*(#|$)' "$SCRIPT_DIR/skill-layout.txt" 2>/dev/null | head -n1 | tr -d '[:space:]')"
case "$LAYOUT" in dir|per-skill) ;; *) F "the plugin's scripts/skill-layout.txt names no layout (want dir or per-skill); the Claude view is not checked"; LAYOUT=unknown ;; esac
AS="$TARGET/.agents/skills"
PY_OK=0
if python3 -c '' 2>/dev/null; then PY_OK=1
else N "python checks" "python3 not found: the stamp, view, routes, settings, hooks, wiring, mirror and pointer checks did not run"; fi

# 1. The plugin per tool; DUPLICATE skill loading on this machine.
CLAUDE_ST="$(hp_claude_plugin_status)"; CODEX_ST="$(hp_codex_plugin_status)"
case "$CLAUDE_ST" in
  user:*|project:*|local:*) P "$(hp_status_line 'Claude Code' "$CLAUDE_ST" "$CLAUDE_INSTALL_HINT")" ;;
  *) W "$(hp_status_line 'Claude Code' "$CLAUDE_ST" "$CLAUDE_INSTALL_HINT")" ;;
esac
case "$CODEX_ST" in
  user:*) P "$(hp_status_line 'Codex' "$CODEX_ST" "$CODEX_INSTALL_HINT")" ;;
  *) W "$(hp_status_line 'Codex' "$CODEX_ST" "$CODEX_INSTALL_HINT")" ;;
esac
# Without the Claude CLI, a cached version counts as enabled when the user
# settings enable it.
if [ "${CLAUDE_ST%%:*}" = cache ] && python3 - "$HOME/.claude/settings.json" <<'PY' 2>/dev/null
import json, sys
d = json.load(open(sys.argv[1])).get("enabledPlugins") or {}
sys.exit(0 if any(k.startswith("mvp-plugin@") and v is True for k, v in d.items()) else 1)
PY
then CLAUDE_ST="user:${CLAUDE_ST#cache:}"; fi
older_than_030(){ [[ "$1" =~ ^[0-9]+(\.[0-9]+)*$ ]] && [ "$1" != 0.3.0 ] && [ "$(printf '%s\n0.3.0\n' "$1" | hp_version_max)" = 0.3.0 ]; }
for pair in "Claude Code|$CLAUDE_ST" "Codex|$CODEX_ST"; do
  st="${pair#*|}"; v="${st#*:}"
  case "$st" in user:*|project:*|local:*)
    older_than_030 "$v" && W "DUPLICATE: ${pair%%|*} has mvp-plugin v$v enabled (${st%%:*} scope), which carries its own copy of the skills: each skill loads twice beside .agents/skills; upgrade the plugin to 0.3.0 or later (this machine only)" ;;
  esac
done
if [ -d "$HOME/.claude/skills" ] && [ -d "$AS" ] && ! linked_at .agents/skills >/dev/null; then
  shadow=0
  for u in "$HOME/.claude/skills"/*; do
    [ -e "$u" ] || [ -L "$u" ] || continue
    n="${u##*/}"
    for r in "$AS"/*; do
      [ -d "$r" ] || continue
      if [ "$(hp_lc "$n")" = "$(hp_lc "${r##*/}")" ]; then
        W "DUPLICATE: ~/.claude/skills/$n shadows the repo's .agents/skills/${r##*/} (personal skills outrank project ones in Claude Code); rename or remove one (this machine only)"
        shadow=$((shadow+1))
      fi
    done
  done
  [ "$shadow" -eq 0 ] && P "no ~/.claude/skills entry shadows a repo skill (this machine only)"
fi

# 2. Stamp, conflicts, collisions, Claude view, routes.md, hook settings and
# launchers, wiring, bead mirror.
if [ "$PY_OK" -eq 1 ]; then
  dc_out="$(python3 "$SCRIPT_DIR/lib/doctor-check.py" "$TARGET" "$HP_PLUGIN_DIR" "$LAYOUT" 2>&1)"; dc_rc=$?
  while IFS= read -r line; do
    case "$line" in
      P$'\t'*) P "${line#P$'\t'}" ;;
      W$'\t'*) W "${line#W$'\t'}" ;;
      F$'\t'*) F "${line#F$'\t'}" ;;
      I$'\t'*) I "${line#I$'\t'}" ;;
      N$'\t'*$'\t'*) rest="${line#N$'\t'}"; N "${rest%%$'\t'*}" "${rest#*$'\t'}" ;;
      '') ;;
      *) F "doctor-check: $line" ;;
    esac
  done < <(printf '%s\n' "$dc_out")
  [ "$dc_rc" -eq 0 ] || F "doctor-check.py exited $dc_rc: the stamp, view, routes, wiring and mirror checks did not all run"
fi

# 3. Skill pointers in .agents/skills (names each broken caller as file:line).
# --contained: the catalog opens nothing through a link (each one is a FAIL).
if [ ! -d "$AS" ]; then
  F "no .agents/skills: no skill pointers to check (run adopt)"
elif [ "$PY_OK" -eq 1 ]; then
  cat_out="$(python3 "$SCRIPT_DIR/skill-catalog.py" --root "$TARGET" --skills-dir "$AS" --pointers-only --contained 2>&1)"; cat_rc=$?
  # Every line is read: a missing PyYAML is one INCOMPLETE item among them, so
  # a failure the catalog names beside it still counts.
  n_bad=0; no_yaml=0
  while IFS= read -r line; do
    case "$line" in
      'FAIL PyYAML is required'*) no_yaml=1; N "skill pointers" "skill pointers not checked: skill-catalog.py needs PyYAML for python3 (pip install pyyaml)" ;;
      'FAIL linked entry '*|'FAIL the skills directory '*) F "${line#FAIL }"; n_bad=$((n_bad+1)) ;;
      'FAIL '*) F "broken pointer: ${line#FAIL }"; n_bad=$((n_bad+1)) ;;
      'MIGRATE '*) W "migrate: ${line#MIGRATE }" ;;
    esac
  done < <(printf '%s\n' "$cat_out")
  if [ "$cat_rc" -eq 0 ] && [ "$no_yaml" -eq 0 ]; then P "skill pointers in .agents/skills resolve (skill-catalog.py --pointers-only)"
  elif [ "$cat_rc" -ne 0 ] && [ "$n_bad" -eq 0 ] && [ "$no_yaml" -eq 0 ]; then F "skill-catalog.py --pointers-only exited $cat_rc without naming a failure: $(printf '%s' "$cat_out" | tail -n1)"; fi
fi

# 4. Codex hook trust (read-only). The settings files and launchers are
# checked in step 2.
# codex_trust <target> <codex-config>: prints "<trust_level> <approved> <hooks>"
# or "unknown". Defined outside the $(...) that calls it: bash 3.2 (stock macOS)
# misparses a here-document inside a command substitution.
codex_trust() {
  python3 - "$@" <<'PY'
import sys, tomllib, pathlib
target, cfg = sys.argv[1], pathlib.Path(sys.argv[2])
try:
    data = tomllib.loads(cfg.read_text())
except Exception:
    print("unknown"); sys.exit()
entry = data.get("projects", {}).get(target) or data.get("projects", {}).get(str(pathlib.Path(target).resolve())) or {}
# Codex approves repo hooks one by one (interactive prompt) and records each as
# hooks.state."<repo>/.codex/hooks.json:<event>:i:j".trusted_hash — that, not
# trust_level, is what actually lets a hook run. Only the identities of the
# hooks the file holds now count (an approval of a removed hook does not); the
# hash is not verified (doctor cannot compute Codex's read-only).
import json
try:
    hooks = json.load(open(pathlib.Path(target) / ".codex" / "hooks.json"))["hooks"]
    idents = [f"{ev}:{i}:{j}" for ev, groups in hooks.items() for i, g in enumerate(groups) for j, _ in enumerate(g["hooks"])]
except Exception:
    print("unknown"); sys.exit()
state = data.get("hooks", {}).get("state", {})
roots = {target, str(pathlib.Path(target).resolve())}
approved = sum(1 for x in idents if any(f"{r}/.codex/hooks.json:{x}" in state for r in roots))
print(entry.get("trust_level", "unset"), approved, len(idents))
PY
}
if [ -f "$TARGET/.codex/hooks.json" ] && [ "$PY_OK" -eq 1 ] && command -v codex >/dev/null 2>&1 && readable .codex/hooks.json; then
  # Codex runs repo hooks only once the user has reviewed and trusted them; the
  # trust record lives in the user's codex config. Best-effort detection.
  trust="$(codex_trust "$TARGET" "${CODEX_HOME:-$HOME/.codex}/config.toml" 2>/dev/null || echo unknown)"
  read -r trust_level trust_hooks n_hooks < <(printf '%s\n' "$trust"); trust_hooks="${trust_hooks:-0}"; n_hooks="${n_hooks:-?}"
  case "$trust_level" in
    trusted) P "codex: project trust_level=trusted" ;;
    unset)   W "codex: this project has no trust_level in codex config — open the repo in codex and accept the trust prompt" ;;
    unknown) W "codex: could not read codex config to confirm trust — hooks.json may be inert until the repo is trusted" ;;
    *)       W "codex: project trust_level=$trust_level — hooks will not run until the repo is trusted" ;;
  esac
  if [ "$trust_level" != unknown ]; then
    if [ "$trust_hooks" -ge "${n_hooks:-1}" ] 2>/dev/null; then P "codex: $trust_hooks/$n_hooks current repo hook identities approved (hooks.state; hashes not verified) — hooks.json is live"
    else W "codex: $trust_hooks/$n_hooks repo hooks approved — open the repo interactively in codex once and accept the hooks prompt (hooks.json is inert until then; exec/non-interactive runs never prompt)"; fi
  fi
elif [ -f "$TARGET/.codex/hooks.json" ]; then
  I "codex: CLI not on PATH, hook trust not checked"
fi

# 5. Beads.
if command -v bd >/dev/null 2>&1; then
  bdv="$(bd version 2>/dev/null | head -1)"; P "bd on PATH ($bdv)"
  bdnum="$(printf '%s' "$bdv" | grep -oE '[0-9]+\.[0-9]+' | head -1)"
  if [ -n "$bdnum" ] && [ "$(printf '%s\n1.1\n' "$bdnum" | hp_version_max)" != "$bdnum" ]; then
    W "bd $bdnum is older than 1.1 — 'bd prime --hook-json' is missing, so the SessionStart hook silently injects nothing; upgrade: npm i -g @beads/bd"
  fi
  if [ -f "$TARGET/.beads/metadata.json" ]; then
    P "beads initialised (.beads/metadata.json)"
    if ! readable .beads/config.yaml; then :
    else
      yk_rc=0; yk_err="$(hp_yaml_key get "$TARGET/.beads/config.yaml" sync.remote 2>&1 >/dev/null)" || yk_rc=$?
      if [ "$yk_rc" -eq 0 ]; then P "beads sync.remote set"
      elif [ "$yk_rc" -eq 2 ]; then W "beads sync.remote ambiguous or unsupported in .beads/config.yaml ($yk_err)"
      elif git -C "$TARGET" remote get-url origin >/dev/null 2>&1; then W "beads sync.remote not set although the repo has an origin — re-run adopt"
      else W "beads sync.remote not set (repo has no git origin yet; adopt sets it once one exists)"; fi
    fi
  else
    W "beads not initialised — run adopt or 'bd init'"
  fi
else
  W "bd not found — install: npm i -g @beads/bd (≥ 1.1 — the SessionStart hook needs bd prime --hook-json)"
fi

# 6. Overlay filled (not still skeleton). The folder and each entry are checked
# for a link before anything opens them; the glob only lists the real folder.
if [ -L "$TARGET/.repo-context" ]; then
  readable .repo-context  # a linked overlay folder: a FAIL naming it, never read
else
  skeletons=0; found=0
  for f in "$TARGET/.repo-context"/*.md; do
    if [ -L "$f" ]; then found=1; readable ".repo-context/${f##*/}"; continue; fi
    [ -f "$f" ] || continue
    found=1
    grep -q 'TODO: fill from repo reality' "$f" 2>/dev/null && skeletons=$((skeletons+1))
  done
  if [ "$found" -eq 0 ]; then W "project overlay absent (.repo-context has no *.md) — run adopt, which lays and fills it"
  elif [ "$skeletons" -eq 0 ]; then P "project overlay filled (no skeletons left in .repo-context)"
  else W "$skeletons overlay file(s) in .repo-context still skeletons — run adopt to fill them (its references/fill-overlay.md)"; fi
fi

# 6b. Delegation roster: no committed one (a local override alone included) is
# a WARN with the fix; a link anywhere on the path, or an invalid committed or
# local file, FAILs, judged by the plugin's own shipped models.py (`roster
# --shape`: no model lists, which go stale by design). Output it cannot read,
# or no Python to run it, is INCOMPLETE.
# Parse `models.py <cmd> --shape` output in one awk pass (avoids grep -q SIGPIPE
# under pipefail, passes patterns via ENVIRON so GNU awk preserves escapes, and
# ensures header/missing lines never count as ok rows).
parse_models_ok() {
  HP_HDR_PFX="$1" HP_OK_RE="$2" awk '
    BEGIN { pfx = ENVIRON["HP_HDR_PFX"]; re = ENVIRON["HP_OK_RE"] }
    NR == 1 && index($0, pfx) == 1 { h = 1; next }
    NR > 1 && $0 ~ re { ok++ }
    END { printf "%d %d\n", h + 0, ok + 0 }
  '
}
MODELS_PY="$HP_PLUGIN_DIR/template/agents/skills/delegation/scripts/models.py"
ROSTER_FIX="write .delegation/roster.toml with the owner from .agents/skills/delegation/roster.example.toml and commit it (never credentials)"
if ! readable .delegation/roster.toml || ! readable .delegation/roster.local.toml; then :
elif [ -d "$TARGET/.delegation" ] && { [ ! -x "$TARGET/.delegation" ] || [ ! -r "$TARGET/.delegation" ]; }; then
  F "delegation roster: .delegation cannot be inspected (no read or search permission); fix its permissions"
elif [ ! -e "$TARGET/.delegation/roster.toml" ]; then
  r_alone=""; [ -e "$TARGET/.delegation/roster.local.toml" ] && r_alone=" (.delegation/roster.local.toml alone is not one)"
  W "no committed delegation roster$r_alone: delegated work cannot start; $ROSTER_FIX"
elif [ "$TARGET" != "${TARGET#*$'\n'}" ]; then
  N "delegation roster" "delegation roster not validated: target path contains a newline"
elif [ "$PY_OK" -ne 1 ]; then
  N "delegation roster" "delegation roster not validated: python3 not found"
elif [ ! -f "$MODELS_PY" ]; then
  N "delegation roster" "delegation roster not validated: this plugin build ships no delegation/scripts/models.py"
else
  r_out="$(python3 "$MODELS_PY" --root "$TARGET" roster --shape 2>&1)"; r_rc=$?
  r_bad="$(printf '%s\n' "$r_out" | grep -E '^[^#].*: FAIL: |^error: ' || true)"
  read -r r_hdr r_ok < <(printf '%s\n' "$r_out" | parse_models_ok '# roster: ' '^[A-Za-z0-9_-]+: ok: ')
  if [ "$r_rc" -eq 0 ] && [ "$r_hdr" -eq 1 ] && [ "$r_ok" -ge 1 ]; then
    P "delegation roster valid ($r_ok row(s) ok; models.py roster --shape)"
  elif [ "$r_rc" -eq 1 ] && [ -n "$r_bad" ]; then
    while IFS= read -r line; do [ -n "$line" ] && F "delegation roster: ${line#error: }"; done < <(printf '%s\n' "$r_bad")
  else
    N "delegation roster" "delegation roster not validated: models.py roster --shape exited $r_rc: $(printf '%s' "$r_out" | tail -n1)"
  fi
fi

# 6c. Optional named councils: .delegation/councils.toml (committed) and
# .delegation/councils.local.toml (machine-local override, may stand alone).
# Absent is normal (no PASS, no WARN). When either file exists or is a link,
# validate with models.py councils --shape.
if [ ! -L "$TARGET/.delegation" ] && { [ ! -d "$TARGET/.delegation" ] || { [ -x "$TARGET/.delegation" ] && [ -r "$TARGET/.delegation" ]; }; } \
   && { [ -e "$TARGET/.delegation/councils.toml" ] || [ -L "$TARGET/.delegation/councils.toml" ] \
        || [ -e "$TARGET/.delegation/councils.local.toml" ] || [ -L "$TARGET/.delegation/councils.local.toml" ]; }; then
  if ! readable .delegation/councils.toml || ! readable .delegation/councils.local.toml; then :
  elif [ "$TARGET" != "${TARGET#*$'\n'}" ]; then
    N "delegation councils" "delegation councils not validated: target path contains a newline"
  elif [ "$PY_OK" -ne 1 ]; then
    N "delegation councils" "delegation councils not validated: python3 not found"
  elif [ ! -f "$MODELS_PY" ]; then
    N "delegation councils" "delegation councils not validated: this plugin build ships no delegation/scripts/models.py"
  else
    c_out="$(python3 "$MODELS_PY" --root "$TARGET" councils --shape 2>&1)"; c_rc=$?
    c_bad="$(printf '%s\n' "$c_out" | grep -E '^[^#].*: FAIL: |^error: ' || true)"
    read -r c_hdr c_ok < <(printf '%s\n' "$c_out" | parse_models_ok '# councils: ' '^(default_(model|perspective)|(model|perspective)\.[a-z][a-z0-9-]*(\.(judge|chair|(members|advisors)\[[0-9]+\]( .*)?))?): ok: ')
    if [ "$c_rc" -eq 0 ] && [ "$c_hdr" -eq 1 ] && [ "$c_ok" -ge 1 ]; then
      P "delegation councils valid ($c_ok row(s) ok; models.py councils --shape)"
    elif [ "$c_rc" -eq 1 ] && [ -n "$c_bad" ]; then
      while IFS= read -r line; do [ -n "$line" ] && F "delegation councils: ${line#error: }"; done < <(printf '%s\n' "$c_bad")
    else
      N "delegation councils" "delegation councils not validated: models.py councils --shape exited $c_rc: $(printf '%s' "$c_out" | tail -n1)"
    fi
  fi
fi

# 7. Update available.
STAMP="$TARGET/.repo-context/harness-manifest.txt"; NEWM="$HP_PLUGIN_DIR/template/harness-manifest.txt"
if ! linked_at .repo-context/harness-manifest.txt >/dev/null && [ -f "$STAMP" ] && [ -f "$NEWM" ] && ! cmp -s "$STAMP" "$NEWM"; then W "residue update available — run update"; fi
[ -f "$HP_PLUGIN_DIR/publish-info.txt" ] && I "plugin build: $(grep -E '^(plugin-version|source-commit)' "$HP_PLUGIN_DIR/publish-info.txt" | cut -f2 | paste -sd' ' -)"

printf '#### doctor: %s pass, %s warn, %s fail, %s incomplete\n' "$pass" "$warn" "$fail" "${#incomplete[@]}"
if [ "${#incomplete[@]}" -gt 0 ]; then
  printf '#### INCOMPLETE: %s did not run\n' "$(printf '%s\n' "${incomplete[@]}" | awk '!seen[$0]++' | paste -sd, - | sed 's/,/, /g')"
fi
[ "$fail" -eq 0 ] || exit 1
[ "${#incomplete[@]}" -eq 0 ] || exit 3
exit 0
