#!/usr/bin/env bash
# Shared helpers for the harness plugin's scripts. Sourced, not executed.

# Plugin root: prefer the value Claude Code injects; otherwise derive it from
# this file's location (scripts/lib/common.sh -> two levels up).
if [ -n "${CLAUDE_PLUGIN_ROOT:-}" ]; then
  HP_PLUGIN_DIR="$CLAUDE_PLUGIN_ROOT"
else
  HP_PLUGIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
fi
export HP_PLUGIN_DIR

# Target repo: the repo being adopted into. Prefer CLAUDE_PROJECT_DIR, then the
# git work-tree root, then the current directory.
hp_target() {
  if [ -n "${CLAUDE_PROJECT_DIR:-}" ]; then
    printf '%s' "$CLAUDE_PROJECT_DIR"
  elif git rev-parse --show-toplevel >/dev/null 2>&1; then
    git rev-parse --show-toplevel
  else
    pwd
  fi
}

hp_info() { printf '  %s\n' "$1"; }
hp_ok()   { printf '  OK   %s\n' "$1"; }
hp_skip() { printf '  SKIP %s\n' "$1"; }
hp_warn() { printf '  WARN %s\n' "$1"; }
hp_die()  { printf 'harness FAIL: %s\n' "$1" >&2; exit 1; }

# A repo path is "user-owned" when it holds per-repo facts the installer must NEVER
# touch: the project overlay, settings and tombstone list (.repo-context/*, the
# legacy .claude/project/*), the router's routes.md and the legacy root
# tombstone list .harness-retired.txt. Everything
# else — including CLAUDE.md/AGENTS.md and the settings.json / config.toml wiring —
# goes through the three-way merge, which protects a repo's local edits while still
# letting an UNTOUCHED file receive upstream improvements. See install-harness.sh copy_one.
hp_is_user_owned() {
  case "$1" in
    .repo-context/*|.agents/skills/mvp-mode/routes.md|.harness-retired.txt) return 0 ;;
    .claude/project/*|.codex/project/*) return 0 ;;
    *) return 1 ;;
  esac
}

# hp_is_workshop <repo>: true when <repo> is the workshop that publishes the
# plugin (adopt, update, fork and --remove all refuse there): it holds the
# plugin's publish-manifest.txt, an mvp-harness/.git, or a .gitmodules submodule
# whose path, as Git's own config parser reads it, is mvp-harness. A linked
# .gitmodules is never parsed: the marker cannot be read safely, so it counts as
# the workshop (the refusing side), with a message naming the link on stderr and
# HP_WORKSHOP_LINK set to its path (doctor reports it as a failure instead).
hp_is_workshop() {
  HP_WORKSHOP_LINK=""
  # The link first, so another marker never hides its diagnostic.
  if [ -L "$1/.gitmodules" ]; then
    HP_WORKSHOP_LINK="$1/.gitmodules"
    printf 'harness: %s is a link (-> %s): the workshop marker is not read through it, so this repo is treated as the workshop and refused; make .gitmodules a regular file\n' \
      "$HP_WORKSHOP_LINK" "$(readlink "$HP_WORKSHOP_LINK")" >&2
    return 0
  fi
  [ -f "$1/mvp-harness/plugins/mvp-plugin/publish-manifest.txt" ] && return 0
  [ -f "$1/plugins/mvp-plugin/publish-manifest.txt" ] && return 0
  [ -e "$1/mvp-harness/.git" ] && return 0
  [ -f "$1/.gitmodules" ] || return 1
  # NUL-delimited records ("key\nvalue"), read to the end (no early exit, so no
  # SIGPIPE under pipefail), each whole value compared (spaces kept).
  local rec found=1
  while IFS= read -r -d '' rec; do
    case "$rec" in *$'\n'*) [ "${rec#*$'\n'}" = mvp-harness ] && found=0 ;; esac
  done < <(git config -z -f "$1/.gitmodules" --get-regexp '^submodule\..*\.path$' 2>/dev/null)
  return "$found"
}

# The payload is stored dot-less (agents/… claude/… codex/…) so the source
# harness's own Claude Code does not scan template/.claude as project skills.
# Map a stored payload path back to the dotted path the adopted repo needs
# (.agents/… .claude/… .codex/…; beads/… is kept for stamps from older releases).
# Root files (CLAUDE.md, AGENTS.md) pass through.
hp_to_dotted() {
  case "$1" in
    agents|claude|codex|beads) printf '.%s' "$1" ;;
    agents/*|claude/*|codex/*|beads/*) printf '.%s' "$1" ;;
    *) printf '%s' "$1" ;;
  esac
}

# Content hash (sha256) of a file, for the three-way update merge. Prints an empty
# string for a missing file. Portable across the sha256sum / shasum front-ends.
# The contents go through stdin: in filename mode GNU sha256sum prefixes the digest
# with a backslash when the name holds one.
hp_hash() {
  [ -f "$1" ] || return 0
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum < "$1" | cut -d' ' -f1
  else
    shasum -a 256 < "$1" | cut -d' ' -f1
  fi
}

# True when $1 is a sha256 digest as hp_hash prints it: exactly 64 lowercase hex.
hp_is_digest() {
  case "$1" in *[!0-9a-f]*) return 1 ;; esac
  [ "${#1}" -eq 64 ]
}

# Case-insensitive name tables, written for the bash 3.2 that stock macOS ships
# (no associative arrays, no case-changing expansion). A table is a string of lines
# "<lower-case key>/<spelling>": a file name cannot hold "/", so both fields come
# back whole (a name holding a newline is not supported). A later line for a key
# wins. Add a name with: T+="$(hp_lc "$n")/$n"$'\n'
# hp_lc <s>: <s> in lower case. Plain ASCII names go through tr; any other name
# goes through python3, which lowers non-ASCII letters (É -> é) as ${s,,} did.
hp_lc() {
  case "$1" in
    *[!abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-]*)
      python3 -c 'import os, sys; sys.stdout.buffer.write(os.fsencode(sys.argv[1].lower()))' "$1" ;;
    *) printf '%s' "$1" | tr '[:upper:]' '[:lower:]' ;;
  esac
}
# hp_ci_get <table> <name>: prints the spelling stored for <name> ignoring case;
# false when the table has none.
hp_ci_get() {
  local k line hit="" found=1
  k="$(hp_lc "$2")"
  while IFS= read -r line; do
    [ -n "$line" ] && [ "${line%%/*}" = "$k" ] && { hit="${line#*/}"; found=0; }
  done <<EOF
$1
EOF
  [ "$found" -eq 0 ] && printf '%s' "$hit"
  return "$found"
}

# hp_index_flagged <repo> <pathspec...>: prints each tracked path under the
# pathspecs whose index flag hides a working-tree change from `git status`
# (git ls-files -v: lowercase tag = assume-unchanged, S = skip-worktree), one
# `<tag> <path>` record per line; prints nothing when none is flagged.
hp_index_flagged() {
  local repo="$1" rec flagged=""; shift
  while IFS= read -r -d '' rec; do   # one NUL-terminated record per path: the tag is its first two bytes
    case "${rec:0:2}" in [a-z]\ | S\ ) flagged+="${rec}"$'\n' ;; esac
  done < <(git -C "$repo" ls-files -v -z -- "$@")
  printf '%s' "${flagged%$'\n'}"
}

# hp_yaml_key get|set <file> <a.b>: read or rewrite a dotted YAML key written
# flat (a.b: at column 0) or nested (a: header + indented b:). Uses PyYAML's
# compose_all when installed (exact YAML parsing with line-preserving in-place
# rewrite) and a strict fail-closed stdlib fallback for simple single-line YAML
# when PyYAML is absent. Preserves CRLF/LF line endings, siblings, and inline
# comments on single-line values.
# Exit codes:
#   0  get: found non-empty, non-null value (printed); set: updated YAML on stdout
#   1  get: key absent, empty, or YAML null / tilde
#   2  ambiguous (repeated parent blocks, conflicting duplicates) or unsupported YAML
#      (caller must leave file untouched)
hp_yaml_key() {
  local mode="$1" file="$2" key="$3"
  python3 -IB - "$mode" "$file" "$key" <<'PY'
import math, os, re, sys

mode, path, dotted = sys.argv[1], sys.argv[2], sys.argv[3]
val_esc = os.environ.get("HP_YAML_VAL", "")
parts = dotted.split(".", 1)
parent = parts[0] if len(parts) == 2 else None
child = parts[1] if len(parts) == 2 else None

raw_full = open(path, "rb").read().decode("utf-8", "surrogateescape")
bom = "\ufeff" if raw_full.startswith("\ufeff") else ""
raw = raw_full[len(bom):]
raw_lines = raw.splitlines(keepends=True)
lines = []
eols = []
for ln in raw_lines:
    if ln.endswith("\r\n"):
        lines.append(ln[:-2])
        eols.append("\r\n")
    elif ln.endswith("\n"):
        lines.append(ln[:-1])
        eols.append("\n")
    elif ln.endswith("\r"):
        lines.append(ln[:-1])
        eols.append("\r")
    else:
        lines.append(ln)
        eols.append("")
default_eol = next((e for e in eols if e), "\n")
n = len(lines)

def fail(msg):
    sys.stderr.write(f"hp_yaml_key: {path}: {msg}\n")
    sys.exit(2)

if mode not in ("get", "set"):
    fail(f"unknown mode '{mode}'")

try:
    import yaml  # type: ignore
except ImportError:
    yaml = None

def same_yaml_val(a, b):
    if type(a) is not type(b):
        return False
    if isinstance(a, float) and math.isnan(a) and math.isnan(b):
        return True
    if isinstance(a, dict):
        return len(a) == len(b) and all(k in b and same_yaml_val(v, b[k]) for k, v in a.items())
    if isinstance(a, list):
        return len(a) == len(b) and all(same_yaml_val(x, y) for x, y in zip(a, b))
    return a == b

def emit_result(parent_blocks, flat_matches, nested_matches, first_root_line=None, root_indent=""):
    all_matches = flat_matches + nested_matches
    if len(parent_blocks) > 1:
        fail(f"multiple top-level '{parent}:' blocks found; consolidate them manually before updating {dotted}")
    for m in all_matches:
        if m["end"] < m["start"]:
            fail(f"invalid line span for '{dotted}'")
    if mode == "get":
        if not all_matches:
            sys.exit(1)
        eff = [m["decoded"] for m in all_matches]
        non_empty = [v for v in eff if v is not None]
        if not non_empty:
            sys.exit(1)
        if len(set(eff)) > 1:
            fail(f"conflicting duplicate definitions for '{dotted}'")
        sys.stdout.write(non_empty[0] + "\n")
        sys.exit(0)

    keep = nested_matches[0] if nested_matches else (flat_matches[0] if flat_matches else None)
    drop_lines = set()
    for m in all_matches:
        if m is not keep:
            for idx in range(m["start"], m["end"] + 1):
                drop_lines.add(idx)

    out_parts = []
    if keep is not None:
        new_line = f'{keep["indent"]}{keep["key_text"]}: "{val_esc}"{keep["comment"]}'
        keep_eol = eols[keep["start"]] or default_eol
        idx = 0
        while idx < n:
            if idx == keep["start"]:
                out_parts.append(new_line + keep_eol)
                idx = keep["end"] + 1
            elif idx in drop_lines:
                idx += 1
            else:
                out_parts.append(lines[idx] + eols[idx])
                idx += 1
    elif len(parent_blocks) == 1:
        blk = parent_blocks[0]
        ci = blk["child_indent"] if blk["child_indent"] is not None else "  "
        ins_line = f'{ci}{child}: "{val_esc}"'
        # Avoid appending a newline after a no-EOF-newline trailing sibling (which
        # would alter a trailing `|` block scalar): insert right after the parent header.
        ins_after = blk["hdr"] if (blk["last"] == n - 1 and n > 0 and eols[n - 1] == "" and blk["last"] > blk["hdr"]) else blk["last"]
        for idx in range(n):
            eol = eols[idx]
            if idx == ins_after and not eol:
                eol = default_eol
            out_parts.append(lines[idx] + eol)
            if idx == ins_after:
                out_parts.append(ins_line + default_eol)
    else:
        has_doc_end = any(re.match(r"^\.\.\.(?:[ \t]|$)", ln) for ln in lines)
        if has_doc_end and first_root_line is None:
            fail("explicit YAML document-end marker without a root mapping is not supported")
        if first_root_line is not None and ((n > 0 and eols[n - 1] == "") or has_doc_end):
            for idx in range(n):
                if idx == first_root_line:
                    out_parts.append(f'{root_indent}{dotted}: "{val_esc}"' + default_eol)
                out_parts.append(lines[idx] + eols[idx])
        else:
            for idx in range(n):
                eol = eols[idx]
                if idx == n - 1 and not eol:
                    eol = default_eol
                out_parts.append(lines[idx] + eol)
            out_parts.append(f'{root_indent}{dotted}: "{val_esc}"' + default_eol)

    result = "".join(out_parts)
    if yaml is not None:
        try:
            before_doc = yaml.safe_load(raw)
            after_doc = yaml.safe_load(result)
        except Exception as exc:
            fail(f"rewritten YAML failed to parse: {exc}")
        bmap = before_doc if isinstance(before_doc, dict) else {}
        if not isinstance(after_doc, dict):
            fail("rewritten YAML root is not a mapping")
        for k, v in bmap.items():
            if k in (dotted, parent):
                continue
            if k not in after_doc or not same_yaml_val(v, after_doc[k]):
                fail(f"rewrite would alter unrelated YAML key '{k}'")
        for k in after_doc:
            if k not in bmap and k not in (dotted, parent):
                fail(f"rewrite introduced unexpected YAML key '{k}'")
        if parent is not None and parent in bmap:
            if bmap[parent] is None and after_doc.get(parent) is None:
                pass
            else:
                bp = bmap[parent] if isinstance(bmap[parent], dict) else {}
                ap = after_doc.get(parent)
                if not isinstance(ap, dict):
                    fail(f"rewrite altered parent mapping '{parent}'")
                for k, v in bp.items():
                    if k == child:
                        continue
                    if k not in ap or not same_yaml_val(v, ap[k]):
                        fail(f"rewrite would alter unrelated sibling '{parent}.{k}'")
                for k in ap:
                    if k not in bp and k != child:
                        fail(f"rewrite introduced unexpected sibling '{parent}.{k}'")
    sys.stdout.buffer.write((bom + result).encode("utf-8", "surrogateescape"))
    sys.exit(0)

if yaml is not None:
    try:
        tokens = list(yaml.scan(raw, Loader=yaml.SafeLoader))
        docs = list(yaml.compose_all(raw, Loader=yaml.SafeLoader))
    except Exception as exc:
        fail(f"invalid YAML: {exc}")
    if len(docs) > 1:
        fail("multi-document YAML not supported")
    if not docs or docs[0] is None:
        emit_result([], [], [])
    root = docs[0]
    if not isinstance(root, yaml.MappingNode):
        fail("YAML root is not a mapping")
    if root.flow_style:
        fail("unsupported flow mapping at YAML root")

    for tok in tokens:
        if isinstance(tok, (yaml.AnchorToken, yaml.AliasToken, yaml.TagToken)):
            fail(f"unsupported YAML anchor, alias, or tag on line {tok.start_mark.line + 1}")

    ctor = yaml.constructor.SafeConstructor()

    def node_end_line(start_line, node):
        if node.end_mark.column == 0 and node.end_mark.line > start_line:
            return node.end_mark.line - 1
        return node.end_mark.line

    def key_is_merge(kn):
        return isinstance(kn, yaml.ScalarNode) and (
            kn.tag == "tag:yaml.org,2002:merge" or (kn.style is None and kn.value == "<<")
        )

    def decode_key(kn):
        if not isinstance(kn, yaml.ScalarNode):
            return None
        try:
            v = ctor.construct_object(kn)
        except Exception as exc:
            fail(f"unsupported YAML key on line {kn.start_mark.line + 1}: {exc}")
        return v if isinstance(v, str) else None

    def make_match(kn, vn, canonical_key):
        s_line = kn.start_mark.line
        if kn.end_mark.line != s_line:
            fail(f"unsupported multiline key for '{dotted}' on line {s_line + 1}")
        indent = lines[s_line][:kn.start_mark.column]
        if indent.strip():
            fail(f"unsupported explicit/complex key for '{dotted}' on line {s_line + 1}")
        e_line = node_end_line(s_line, vn)
        if e_line < s_line:
            fail(f"unsupported aliased value for '{dotted}' on line {s_line + 1}")
        if not isinstance(vn, yaml.ScalarNode):
            fail(f"nested structure under {dotted} at line {s_line + 1}")
        try:
            val = ctor.construct_object(vn)
        except Exception as exc:
            fail(f"unsupported YAML scalar value for '{dotted}' on line {s_line + 1}: {exc}")
        if val is None:
            decoded = None
        else:
            sval = str(val)
            decoded = None if sval == "" else sval
        comment = ""
        if s_line == e_line and vn.style not in ("|", ">"):
            tail = lines[s_line][vn.end_mark.column:]
            if tail.lstrip(" \t").startswith("#"):
                comment = tail if tail[0] in (" ", "\t") else (" " + tail)
        if kn.style in ('"', "'"):
            key_text = lines[s_line][kn.start_mark.column:kn.end_mark.column]
        else:
            key_text = canonical_key
        return {
            "start": s_line,
            "end": e_line,
            "indent": indent,
            "key_text": key_text,
            "comment": comment,
            "decoded": decoded,
        }

    parent_blocks = []
    flat_matches = []
    nested_matches = []
    first_root_line = root.value[0][0].start_mark.line if root.value else None
    root_indent = ""
    if first_root_line is not None:
        ri_cand = lines[first_root_line][:root.value[0][0].start_mark.column]
        if not ri_cand.strip():
            root_indent = ri_cand

    for kn, vn in root.value:
        if key_is_merge(kn):
            fail(f"unsupported YAML merge key at line {kn.start_mark.line + 1}")
        kname = decode_key(kn)
        if kname == dotted:
            flat_matches.append(make_match(kn, vn, dotted))
        elif parent is not None and kname == parent:
            p_line = kn.start_mark.line
            if kn.end_mark.line != p_line or lines[p_line][:kn.start_mark.column].strip():
                fail(f"unsupported complex key for '{parent}:' on line {p_line + 1}")
            if isinstance(vn, yaml.MappingNode):
                if vn.flow_style:
                    fail(f"unsupported flow mapping for '{parent}:' on line {p_line + 1}")
                child_indent = None
                last_line = p_line
                blk = {"hdr": p_line, "last": p_line, "child_indent": None}
                for ckn, cvn in vn.value:
                    if key_is_merge(ckn):
                        fail(f"unsupported YAML merge key under '{parent}:' at line {ckn.start_mark.line + 1}")
                    cs_line = ckn.start_mark.line
                    if child_indent is None:
                        ci_cand = lines[cs_line][:ckn.start_mark.column]
                        if not ci_cand.strip():
                            child_indent = ci_cand
                    ce_line = node_end_line(cs_line, cvn)
                    if ce_line > last_line:
                        last_line = ce_line
                    if decode_key(ckn) == child:
                        nested_matches.append(make_match(ckn, cvn, child))
                blk["child_indent"] = child_indent
                blk["last"] = last_line
                parent_blocks.append(blk)
            elif isinstance(vn, yaml.ScalarNode) and vn.style is None and vn.value == "":
                parent_blocks.append({"hdr": p_line, "last": p_line, "child_indent": None})
            else:
                fail(f"unsupported non-mapping value for '{parent}:' on line {p_line + 1}")

    emit_result(parent_blocks, flat_matches, nested_matches, first_root_line, root_indent)

# Strict fail-closed fallback when PyYAML is unavailable: only simple single-line
# block mappings are accepted; any complex YAML construct exits 2 leaving the file untouched.
def parse_simple_key(text):
    if text[0] in ("?", "&", "*", "!", "{", "[", "|", ">") or text == "-" or text.startswith("- ") or text.startswith("-\t"):
        fail(f"PyYAML required for complex YAML syntax: {text[:30]!r}")
    if text[0] in ('"', "'"):
        q = text[0]
        i = 1
        chars = []
        while i < len(text):
            c = text[i]
            if q == '"' and c == "\\":
                fail("PyYAML required for escape sequences in quoted YAML keys")
            if c == q:
                if q == "'" and i + 1 < len(text) and text[i + 1] == "'":
                    chars.append("'")
                    i += 2
                    continue
                raw_key = text[:i + 1]
                after = text[i + 1:]
                m = re.match(r"^[ \t]*:(?:([ \t]+.*)|[ \t]*)$", after)
                if not m:
                    fail("PyYAML required for complex YAML key syntax")
                return "".join(chars), raw_key, (m.group(1) if m.group(1) is not None else "")
            chars.append(c)
            i += 1
        fail("PyYAML required for multiline quoted YAML keys")
    i = 0
    nt = len(text)
    while i < nt:
        if text[i] == "#" and i > 0 and text[i - 1] in (" ", "\t"):
            fail("PyYAML required for non-mapping YAML line")
        if text[i] == ":" and (i + 1 == nt or text[i + 1] in (" ", "\t")):
            raw_key = text[:i].rstrip(" \t")
            if not raw_key:
                fail("PyYAML required for complex YAML key")
            return raw_key, raw_key, text[i + 1:]
        i += 1
    fail("PyYAML required for multiline or non-mapping YAML content")

def parse_simple_scalar(rest):
    s = rest.lstrip(" \t")
    if not s or s.startswith("#"):
        return "empty", None, (rest if s.startswith("#") else "")
    if s[0] in ("|", ">", "{", "[", "&", "*", "!"):
        fail("PyYAML required for block, flow, anchored, or tagged YAML values")
    if s in ("-", "?") or s.startswith(("- ", "-\t", "? ", "?\t")):
        fail("PyYAML required for YAML collection or complex key indicators")
    if s[0] in ('"', "'"):
        q = s[0]
        i = 1
        chars = []
        while i < len(s):
            c = s[i]
            if q == '"' and c == "\\":
                if i + 1 >= len(s):
                    fail("PyYAML required for multiline double-quoted scalar")
                nxt = s[i + 1]
                esc = {'"': '"', "\\": "\\", "n": "\n", "r": "\r", "t": "\t", "/": "/"}.get(nxt)
                if esc is None:
                    fail("PyYAML required for extended double-quoted escape")
                chars.append(esc)
                i += 2
                continue
            if c == q:
                if q == "'" and i + 1 < len(s) and s[i + 1] == "'":
                    chars.append("'")
                    i += 2
                    continue
                after = s[i + 1:]
                after_s = after.lstrip(" \t")
                if not after_s or after_s.startswith("#"):
                    val = "".join(chars)
                    return "quoted", (None if val == "" else val), (after if after_s.startswith("#") else "")
                fail("PyYAML required for complex quoted scalar")
            chars.append(c)
            i += 1
        fail("PyYAML required for multiline quoted scalar")
    m = re.search(r"([ \t]+#.*)$", s)
    if m:
        val_s = s[:m.start()].rstrip(" \t")
        comment = m.group(1)
    else:
        val_s = s.rstrip(" \t")
        comment = ""
    if val_s in ("", "~", "null", "Null", "NULL"):
        return "plain", None, comment
    if ": " in val_s or ":\t" in val_s or val_s.endswith(":"):
        fail("PyYAML required for colon inside plain YAML scalar")
    return "plain", val_s, comment

parent_blocks = []
flat_matches = []
nested_matches = []
cur_block = None
seen_content = False
seen_root = False
doc_starts = 0
seen_doc_end = False
prev_target_indent = None
first_root_line = None

for i, ln in enumerate(lines):
    stripped = ln.strip()
    if not stripped or stripped.startswith("#"):
        continue
    ind_str = ln[:len(ln) - len(ln.lstrip(" \t"))]
    ind = len(ind_str)
    if ind == 0 and ln.startswith("%"):
        fail("PyYAML required for YAML directives")
    if ind == 0 and (ln == "---" or ln.startswith(("--- ", "---\t"))):
        rem = ln[3:].lstrip(" \t")
        if rem and not rem.startswith("#"):
            fail("PyYAML required for inline content on YAML document marker")
        doc_starts += 1
        if doc_starts > 1 or seen_content or seen_doc_end:
            fail("multi-document YAML not supported")
        cur_block = None
        prev_target_indent = None
        continue
    if ind == 0 and (ln == "..." or ln.startswith(("... ", "...\t"))):
        rem = ln[3:].lstrip(" \t")
        if rem and not rem.startswith("#"):
            fail("PyYAML required for inline content on YAML document-end marker")
        seen_doc_end = True
        cur_block = None
        prev_target_indent = None
        continue
    if seen_doc_end:
        fail("multi-document YAML not supported")
    if not seen_root and ind > 0:
        fail("PyYAML required for indented YAML root mapping")
    seen_content = True
    if prev_target_indent is not None and ind > prev_target_indent:
        fail(f"nested structure under {dotted} at line {i + 1}")
    prev_target_indent = None
    body = ln[ind:]
    kdec, kraw, rest = parse_simple_key(body)
    if kdec == "<<":
        fail("PyYAML required for YAML merge keys")
    skind, sdec, comment = parse_simple_scalar(rest)
    if ind == 0:
        seen_root = True
        if first_root_line is None:
            first_root_line = i
        cur_block = None
        if kdec == dotted:
            flat_matches.append({
                "start": i, "end": i, "indent": "", "key_text": kraw,
                "comment": comment, "decoded": sdec,
            })
            prev_target_indent = 0
        elif parent is not None and kdec == parent:
            if skind != "empty":
                fail(f"unsupported non-mapping value for '{parent}:' on line {i + 1}")
            cur_block = {"hdr": i, "last": i, "child_indent": None}
            parent_blocks.append(cur_block)
    else:
        if cur_block is not None:
            if cur_block["child_indent"] is None:
                cur_block["child_indent"] = ind_str
            elif len(ind_str) < len(cur_block["child_indent"]):
                fail("PyYAML required for inconsistent indentation")
            cur_block["last"] = i
            if ind_str == cur_block["child_indent"] and kdec == child:
                nested_matches.append({
                    "start": i, "end": i, "indent": ind_str, "key_text": kraw,
                    "comment": comment, "decoded": sdec,
                })
                prev_target_indent = ind

emit_result(parent_blocks, flat_matches, nested_matches, first_root_line)
PY
}

# hp_version_max: prints the highest of the versions on stdin, one per line
# (nothing for no input). `sort -V` is not POSIX, so the order is computed here:
# digit runs compare as numbers (0.10 > 0.9), the text between them by byte, and
# a version that is a prefix of another is the lower one (0.3 < 0.3.0).
hp_version_max() {
  LC_ALL=C awk '
    function less(a, b,   x, y) {
      while (a != "" && b != "") {
        x = a; sub(/[0-9].*$/, "", x); y = b; sub(/[0-9].*$/, "", y)
        if (x != y) return (x "") < (y "")
        a = substr(a, length(x) + 1); b = substr(b, length(y) + 1)
        if (a == "" || b == "") break
        x = a; sub(/[^0-9].*$/, "", x); y = b; sub(/[^0-9].*$/, "", y)
        a = substr(a, length(x) + 1); b = substr(b, length(y) + 1)
        sub(/^0+/, "", x); sub(/^0+/, "", y)
        if (length(x) != length(y)) return length(x) < length(y)
        if (x != y) return (x "") < (y "")
      }
      return a == "" && b != ""
    }
    NR == 1 || less(max, $0) { max = $0 }
    END { if (NR) print max }'
}

# --- Plugin availability per tool --------------------------------------------
# The plugin carries adopt, update and doctor; the skills live in the repo's
# .agents/skills. Detection goes through the tools' own JSON
# listings (`claude plugin list --json`, `codex plugin list --json`); the cache
# directories are only a fallback when a CLI is absent. Prints one of:
#   user:<version> | project:<version> | cache:<version> | none | no-cli
hp_claude_plugin_status() {
  if command -v claude >/dev/null 2>&1; then
    # `plugin list --json` returns project-scope rows for EVERY repo on the machine
    # (each with projectPath); only this repo's row counts. Rank: project (this
    # repo) > local > user.
    claude plugin list --json 2>/dev/null | python3 -c '
import json, sys, os
target = os.path.realpath(sys.argv[1])
rank = {"project": 0, "local": 1, "user": 2}
best = None
try:
    for r in json.load(sys.stdin):
        if not str(r.get("id", "")).startswith("mvp-plugin@") or not r.get("enabled", True):
            continue
        scope = str(r.get("scope", "user"))
        pp = r.get("projectPath")
        if scope in ("project", "local") and pp and os.path.realpath(pp) != target:
            continue
        if best is None or rank.get(scope, 9) < rank.get(best[0], 9):
            best = (scope, str(r.get("version", "?")))
except Exception:
    pass
print(best[0] + ":" + best[1] if best else "none")' "$(hp_target)"
    return
  fi
  local c="$HOME/.claude/plugins/cache/mvp-harness/mvp-plugin"
  if [ -d "$c" ]; then printf 'cache:%s\n' "$(ls "$c" 2>/dev/null | hp_version_max)"; else printf 'no-cli\n'; fi
}
hp_codex_plugin_status() {
  if command -v codex >/dev/null 2>&1; then
    codex plugin list --json 2>/dev/null | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
    for r in data.get("installed", []):
        if r.get("name") == "mvp-plugin" and r.get("installed", True) and r.get("enabled", True):
            print("user:" + str(r.get("version", "?"))); sys.exit()
except Exception:
    pass
print("none")'
    return
  fi
  local c="$HOME/.codex/plugins/cache/mvp-harness/mvp-plugin"
  if [ -d "$c" ]; then printf 'cache:%s\n' "$(ls "$c" 2>/dev/null | hp_version_max)"; else printf 'no-cli\n'; fi
}
# Human line for a status value.
hp_status_line() {  # $1 tool label, $2 status, $3 install hint
  case "$2" in
    user:*)    printf '%s: skills active at USER level (mvp-plugin v%s)\n' "$1" "${2#user:}" ;;
    project:*) printf '%s: skills active at PROJECT level for this repo (mvp-plugin v%s)\n' "$1" "${2#project:}" ;;
    local:*)   printf '%s: skills active at LOCAL (personal, this repo) scope (mvp-plugin v%s)\n' "$1" "${2#local:}" ;;
    cache:*)   printf '%s: mvp-plugin v%s present in the plugin cache (CLI absent; could not confirm it is enabled)\n' "$1" "${2#cache:}" ;;
    no-cli)    printf '%s: CLI not on PATH — skipped\n' "$1" ;;
    *)         printf '%s: mvp-plugin NOT installed — %s\n' "$1" "$3" ;;
  esac
}
CLAUDE_INSTALL_HINT='/plugin marketplace add MVPavan/mvp-harness  then  /plugin install mvp-plugin@mvp-harness  (choose user or project scope)'
CODEX_INSTALL_HINT='codex plugin marketplace add MVPavan/mvp-harness  then  codex plugin add mvp-plugin@mvp-harness'
