#!/bin/bash
# PreToolUse(Bash) guard. Blocks destructive commands and asks the user first.
# Covers: git working-tree/history destroyers, --no-verify, beads store re-init,
# recursive removes (rm -r / rm -rf) targeting anything outside /tmp, and
# shell writes to bd-generated workstream mirrors.
set -euo pipefail

INPUT=$(cat)

if command -v jq >/dev/null 2>&1; then
  COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // empty')
elif command -v python3 >/dev/null 2>&1; then
  # A real JSON decoder: escaped quotes and \uXXXX escapes decode as jq would.
  COMMAND=$(python3 -I -S -c 'import json,sys; d=json.loads(sys.stdin.buffer.read()); v=(d.get("tool_input") or {}).get("command") if isinstance(d,dict) else None; sys.stdout.buffer.write(v.encode("utf-8","replace") if isinstance(v,str) else b"")' <<<"$INPUT" 2>/dev/null || true)
else
  # Unsupported environment: neither jq nor python3 is available to decode JSON
  # safely. Fail closed rather than risk missing a command with text matching.
  echo "BLOCKED: neither jq nor python3 is available to decode the command payload safely. Install jq or python3, or ask the user before proceeding." >&2
  exit 2
fi

[ -z "${COMMAND:-}" ] && exit 0

# Fixed-string dangerous patterns (git working-tree / history destroyers and --no-verify).
# When python3 is available, `git ...` patterns are checked by the shell tokenizer below so
# benign quoted strings (such as commit messages documenting a git command) are not blocked;
# the fixed-string git check runs only as a fallback when python3 is absent or tokenization
# fails on an incomplete command. `--no-verify` is always blocked unconditionally.
DANGEROUS_PATTERNS=(
  "git push --force"
  "git push -f"
  "git reset --hard"
  "git clean -fd"
  "git clean -f"
  "git branch -D"
  "git checkout ."
  "git restore ."
  "--no-verify"
)

if [[ $COMMAND == *"--no-verify"* ]]; then
  echo "BLOCKED: '$COMMAND' matches dangerous pattern '--no-verify'. Ask the user before proceeding." >&2
  exit 2
fi

check_git_fixed_strings() {
  local pattern
  for pattern in "${DANGEROUS_PATTERNS[@]}"; do
    [[ $pattern == "git "* ]] || continue
    if [[ $COMMAND == *"$pattern"* ]]; then
      echo "BLOCKED: '$COMMAND' matches dangerous pattern '$pattern'. Ask the user before proceeding." >&2
      exit 2
    fi
  done
}

# Beads store re-initialization. `bd init --force` (deprecated alias for --reinit-local) and
# `--reinit-local` bypass bd's local data-safety guard and WIPE the Dolt store; recovery would then
# depend entirely on the committed .beads/issues.jsonl mirror. Block any `bd ... init` that carries a
# force/reinit flag (order-independent), and ask the user first.
# The checks below feed grep a here-string, never `echo | grep -q`: grep -q stops reading at the
# first match, and under pipefail the writer's SIGPIPE would turn that match into a pass.
if grep -qE '\bbd\b' <<<"$COMMAND" 2>/dev/null \
   && grep -qE '\binit\b' <<<"$COMMAND" 2>/dev/null \
   && grep -qE -- '--force|--reinit' <<<"$COMMAND" 2>/dev/null; then
  echo "BLOCKED: '$COMMAND' re-initializes the beads store (wipes the Dolt DB; recovery would depend on the committed .beads/issues.jsonl mirror). Ask the user before proceeding." >&2
  exit 2
fi

# Recursive remove outside /tmp. Any `rm -r`/`-R`/`--recursive` (with or without -f, any flag
# spelling) is destructive, so allow it only when EVERY target is under /tmp/. If a target lives
# elsewhere — or can't be proven /tmp-only (globs, quotes, command substitution, redirections) —
# block and ask the user to review. Detection is scoped per-rm-segment so an unrelated -r elsewhere
# on the line can't trip it. (Non-recursive `rm -f`/`rm <file>` is not covered — no tree deletion.)
__rm_is_recursive() { grep -qE -- '(^|[[:space:]])-[A-Za-z]*[rR]' <<<"$1" || grep -qiF -- '--recursive' <<<"$1"; }

while IFS= read -r SEG; do
  [ -z "${SEG:-}" ] && continue
  __rm_is_recursive "$SEG" || continue
  found_target=0; unsafe=0
  set -f; set -- $SEG; set +f                  # word-split the segment WITHOUT glob expansion
  for tok in "$@"; do
    [ "$tok" = "rm" ] && continue
    case "$tok" in -*) continue ;; esac         # a flag, not a target
    found_target=1
    case "$tok" in
      /tmp/*) case "$tok" in *..*) unsafe=1 ;; esac ;;   # under /tmp, but reject path-escape (..)
      *) unsafe=1 ;;                             # anything not under /tmp
    esac
  done
  if [ "$found_target" = 0 ] || [ "$unsafe" = 1 ]; then
    echo "BLOCKED: '$COMMAND' is a recursive remove (rm -r/-rf) with a target outside /tmp (or one that can't be proven /tmp-only). Review with the user before proceeding — only recursive rm under /tmp/ runs without confirmation." >&2
    exit 2
  fi
done <<EOF
$(grep -oE '(^|[[:space:]])rm[[:space:]]+[^;&|<>]*' <<<"$COMMAND" || true)
EOF

# bd-generated tracking mirrors. The per-workstream tracking trio and the cross-cutting board under
# docs/workstreams/ are read-only projections of Beads. The sanctioned writer is a project renderer
# invoked with BD_RENDER=1. Block direct shell-redirect / tee / in-place-sed writes unless that
# whitelist token is present in the command.
GEN_PATH_RE='docs/workstreams/([^|;]*/tracking/[^/[:space:]]*\.md|(status|ideas|backlog)\.md)'
if ! grep -qF 'BD_RENDER=1' <<<"$COMMAND" 2>/dev/null \
   && grep -qE "(>>?|[[:space:]]tee[[:space:]]|sed[[:space:]]+-i)[^|;]*$GEN_PATH_RE" <<<"$COMMAND" 2>/dev/null; then
  echo "BLOCKED: '$COMMAND' writes to a bd-generated workstream mirror. Update bd, then regenerate the mirror with the project renderer (run with BD_RENDER=1). Do not hand-edit generated mirrors." >&2
  exit 2
fi

# Git global options may sit between `git` and its subcommand (`git -C <dir> push --force`,
# `git -c k=v --no-pager reset --hard`). This check runs last, after the cheap checks above. A Python
# program reads the command on stdin and splits it into words as bash does (never evaluating it):
# quotes, $'...', backslashes, line continuations, comments, redirections and heredocs. The commands
# inside $(...), `...` and <(...) are checked on their own, also within double quotes, ${...} and the
# body of a heredoc whose delimiter is unquoted; other heredoc text and single-quoted text is data.
# A git command starts at an unquoted word `git` or `*/git` anywhere (so `find -exec git` counts), or
# at a quoted or escaped one in command position: first in a command, or after assignments, keywords
# such as `then`, or wrappers such as `env`. Its global options are skipped (those git takes with a
# separate argument consume it; any other `-...` word is one option; one that makes git print and exit
# ends the command). The subcommand and the words right after it are compared with the git patterns
# above, word by word (the last word may be a prefix, so `-f` matches `-fd`), up to the next shell
# operator. It prints the matched pattern or nothing. Quoted text such as a commit message or a
# filename stays one word, so it never starts a command or joins with another word into a match.
# A heredoc whose delimiter line is missing has its body checked as commands.
# Parsing has a time budget of 2 seconds (SIGALRM, POSIX); running out of it (exit 4) blocks.
# Text handed to a shell is checked as commands too, up to 8 levels deep (deeper blocks): the
# `-c` string of sh, bash, dash, zsh, ksh or ash (any path, flags such as `-lc` or `-euo pipefail -c`,
# behind wrappers such as `sudo` or `env`), `eval`'s arguments, and what such a shell reads on stdin
# when it runs no script file: a heredoc or here-string, or the literal output of `echo`, `printf` or
# a stdin-only `cat` piped into it. A heredoc fed to any other command (`cat > notes.md <<EOF`) is data.
# Limits: dynamic text handed to a shell (`curl ... | bash`, `bash -c "$x"`) and words that expansion
# produces or completes (variables, aliases, `{git,push}`, `${x:-}git`) are not seen, nor is a
# command without the literal text `git` (`g'i't`). When python3 is missing only the
# substring check above runs. After an unbalanced quote or substitution, which bash
# rejects, only the lines before it are checked (exit 3). Any other Python failure blocks.
read -r -d '' GIT_MATCH_PY <<'PY' || true
import re, shlex, signal, sys
if hasattr(signal, "SIGALRM"):  # no SIGALRM (Windows): parse without a budget rather than block every git call
    signal.signal(signal.SIGALRM, lambda *_: sys.exit(4))
    signal.alarm(2)
BLANK = re.compile(r"(?:[ \t]|\\\n)+")
PLAIN = re.compile(r"[^ \t\n;&|<>()'\"\\$`]+")
DOUBLE_PLAIN = re.compile(r"[^\"\\$`]+")
BRACE_PLAIN = re.compile(r"[^}'\"\\$`]+")
ANSI_C = re.compile(r"\$'((?:[^'\\]|\\.)*)'", re.S)
ANSI_ESCAPE = re.compile(r"\\(?:x([0-9a-fA-F]{1,2})|u([0-9a-fA-F]{1,4})|U([0-9a-fA-F]{1,8})|([0-7]{1,3})|(.))", re.S)
BACKTICK = re.compile(r"`((?:[^`\\]|\\.)*)`", re.S)
REDIRECT = re.compile(r"(\d+|\{\w+\})?(&>>?|<<<|<<-?|<>|<&|>&|>>|>\||[<>](?!\())")
PRINTF_SPEC = re.compile(r"%([-+ #0]*)(\d*)(?:\.(\d*))?([%sbqdiouxXfFeEgGaAc])")
ASSIGNMENT = re.compile(r"[A-Za-z_]\w*(?:\[[^]]*\])?\+?=")
KEYWORDS = {"if", "then", "elif", "else", "while", "until", "do", "!", "{", "coproc"}
# Commands that run the command in their arguments, with their options that take a separate argument.
WRAPPERS = {
    "builtin": "", "command": "", "nohup": "", "setsid": "", "exec": "-a", "nice": "-n",
    "env": "-u -C --unset --chdir", "time": "-f -o", "timeout": "-k -s", "stdbuf": "-i -o -e",
    "sudo": "-u -g -h -p -C -D -R -T -r -t -U", "doas": "-u -C", "ionice": "-c -n",
    "xargs": "-I -n -P -d -L -s -a -E",
}
SHELLS = {"sh", "bash", "dash", "zsh", "ksh", "ash"}
MAX_DEPTH = 8
RECORDS = []  # every simple command: {"name", "args", "stdin", "pipe_from", "depth"}
class Incomplete(Exception):
    pass
ANSI_SIMPLE = {
    "a": "\a", "b": "\b", "e": "\x1b", "E": "\x1b", "f": "\f",
    "n": "\n", "r": "\r", "t": "\t", "v": "\v",
    "\\": "\\", "'": "'", '"': '"', "?": "?",
}
def ansi_char(m):
    digits = m[1] or m[2] or m[3]
    if digits or m[4]:
        code = int(digits, 16) if digits else int(m[4], 8) & 255
        return chr(code) if code < 0x110000 else "?"
    return ANSI_SIMPLE.get(m[5], "\\" + m[5])
class Words:
    # One command list: (word, whether it can start a git command), or (None, False) for an operator.
    def __init__(self, depth):
        self.items, self.depth, self.record = [], depth, None
        self.operator()
    def operator(self, op=None):
        self.items.append((None, False))
        self.command, self.wrapper, self.skip = True, None, 0
        piped = self.record if op == "|" else None
        self.record = {"name": None, "args": [], "stdin": None, "pipe_from": piped, "depth": self.depth}
        RECORDS.append(self.record)
    def add(self, word, quoted):
        first = self.command and not self.skip
        self.items.append((word, first or not quoted))
        if not self.command:
            self.record["args"].append(word)
        elif self.skip:
            self.skip -= 1
        elif first and not ASSIGNMENT.match(word):
            name = word.rsplit("/", 1)[-1]
            if self.wrapper and word.startswith("-"):
                self.skip = int(word in WRAPPERS[self.wrapper].split())
            elif self.wrapper == "timeout":  # its duration
                self.wrapper = "command"
            elif name in WRAPPERS:
                self.wrapper = name
            elif quoted or word not in KEYWORDS:
                self.command = False
                self.record["name"] = name
        return first and not quoted
class Lexer:
    def __init__(self, text, found, depth=0):
        self.text, self.i, self.depth = text, 0, depth
        self.found = found  # every command list, nested ones too
        self.heredocs = []  # those whose bodies start after the next newline
    def peek(self, size=1):
        return self.text[self.i:self.i + size]
    def take(self, pattern):
        m = pattern.match(self.text, self.i)
        if m:
            self.i = m.end()
        return m
    def need(self, pattern):
        m = self.take(pattern)
        if not m:
            raise Incomplete
        return m
    def script(self):
        # Bash runs a script line by line, so the lines before an incomplete one still count.
        self.whole = (0, len(self.found))
        top = Words(self.depth)
        self.found.append(top.items)
        try:
            self.commands(top, None)
        except Incomplete:
            del top.items[self.whole[0]:], self.found[self.whole[1] + 1:]
            return False
        return True
    def nested(self, arithmetic=False):
        # After `$(` or `<(`: the commands up to the matching `)`. A heredoc still waiting for its body
        # there gets it after the outer line; in `$((` the `<<` is a shift, so nothing is waiting.
        outer, self.heredocs = self.heredocs, []
        words = Words(self.depth)
        self.found.append(words.items)
        self.commands(words, ")")
        self.heredocs = outer if arithmetic else outer + self.heredocs
    def commands(self, words, closer):
        groups = []
        while True:
            self.take(BLANK)
            c = self.peek()
            if not c:
                if closer:
                    raise Incomplete
                return
            if c == "#":
                end = self.text.find("\n", self.i)
                self.i = end if end >= 0 else len(self.text)
            elif c == "\n":
                self.i += 1
                if words.items[-1][0] is not None or words.record["pipe_from"] is None:
                    words.operator()  # else a pipeline continues after `|` and a newline
                self.skip_bodies(closer)
                if not closer:
                    self.whole = (len(words.items), len(self.found) - 1)
            elif self.peek(2) in ("<(", ">("):
                start = self.i
                self.i += 2
                self.nested()
                words.add(self.text[start:self.i], False)
            elif m := self.take(REDIRECT):
                self.take(BLANK)
                fd, op = m[1], m[2]
                explicit_fd0 = fd is not None and fd.isdigit() and int(fd) == 0
                implicit_fd0 = fd is None and op in ("<", "<<", "<<-", "<<<", "<&", "<>")
                is_stdin = explicit_fd0 or implicit_fd0
                if op in ("<<", "<<-"):
                    word, quoted = self.heredoc_delim()
                    slot = [None] if is_stdin else None
                    if is_stdin:
                        words.record["stdin"] = slot
                    self.heredocs.append((word, quoted, op == "<<-", slot))
                elif self.peek(2) in ("<(", ">("):
                    self.i += 2
                    self.nested()
                    if is_stdin:
                        words.record["stdin"] = []
                elif op == "<<<":
                    val = self.word()[0]
                    if is_stdin:
                        words.record["stdin"] = [val]
                else:
                    self.word()
                    if is_stdin:
                        words.record["stdin"] = []
            elif c in ";&|()":
                op = "||" if self.peek(2) == "||" else c
                self.i += 2 if self.peek(2) in ("||", "|&") else 1
                if c == "(":
                    groups.append(c)
                elif c == ")":
                    if groups:
                        if groups[-1] == "(":
                            groups.pop()  # else it ends a `case` pattern
                    elif closer:
                        return
                words.operator(op)
            else:
                word, quoted = self.word()
                if words.add(word, quoted):
                    if word == "case":
                        groups.append(word)
                    elif word == "esac" and groups and groups[-1] == "case":
                        groups.pop()
    def skip_bodies(self, closer):
        heredocs, self.heredocs = self.heredocs, []
        for delimiter, quoted, strip, slot in heredocs:
            start, pos, line = self.i, self.i, ""
            while pos < len(self.text):
                end = self.text.find("\n", pos)
                end = end if end >= 0 else len(self.text)
                part = self.text[pos:end]
                line += part.lstrip("\t") if strip else part
                if line == delimiter or closer and line.startswith(delimiter + closer):
                    break
                pos = end + 1
                if not quoted and (len(line) - len(line.rstrip("\\"))) % 2:
                    line = line[:-1]
                else:
                    line = ""
            else:
                break
            if slot is not None:
                slot[0] = self.text[start:pos]
            if not quoted:
                body = Lexer(self.text[start:pos], self.found, self.depth)
                try:
                    body.double(None)
                except Incomplete:
                    pass
            self.i = end + 1 if line == delimiter else end - len(line) + len(delimiter)
    def word(self):
        out, quoted = [], False
        while True:
            if m := self.take(PLAIN):
                out.append(m[0])
            c = self.peek()
            if c == "\\":
                after = self.text[self.i + 1:self.i + 2]
                self.i += 2
                if after != "\n":
                    out.append(after)
                    quoted = True
            elif c == "'":
                out.append(self.single())
                quoted = True
            elif c == '"' or self.peek(2) == '$"':
                self.i += 1 if c == '"' else 2
                out.append(self.double('"'))
                quoted = True
            elif self.peek(2) == "$'":
                out.append(ANSI_ESCAPE.sub(ansi_char, self.need(ANSI_C)[1]).split("\x00", 1)[0])
                quoted = True
            elif c and c in "$`":
                out.append(self.expansion(False))
            else:
                return "".join(out), quoted
    def heredoc_delim(self):
        # Bash performs quote removal on a heredoc delimiter without executing expansions.
        out, quoted = [], False
        while True:
            if m := self.take(PLAIN):
                out.append(m[0])
            c = self.peek()
            if c == "\\":
                after = self.text[self.i + 1:self.i + 2]
                self.i += 2
                if after != "\n":
                    out.append(after)
                    quoted = True
            elif c == "'":
                out.append(self.single())
                quoted = True
            elif c == '"' or self.peek(2) == '$"':
                self.i += 1 if c == '"' else 2
                out.append(self.double_literal())
                quoted = True
            elif self.peek(2) == "$'":
                out.append(ANSI_ESCAPE.sub(ansi_char, self.need(ANSI_C)[1]).split("\x00", 1)[0])
                quoted = True
            elif c == "`":
                start = self.i
                self.need(BACKTICK)
                out.append(self.text[start:self.i])
            elif self.peek(2) in ("$(", "${"):
                out.append(self.skip_balanced(self.peek(2)))
            elif c == "$":
                self.i += 1
                out.append("$")
            else:
                return "".join(out), quoted
    def double_literal(self):
        out = []
        while True:
            if m := self.take(DOUBLE_PLAIN):
                out.append(m[0])
            c = self.peek()
            if not c:
                raise Incomplete
            if c == '"':
                self.i += 1
                return "".join(out)
            if c == "\\":
                pair = self.peek(2)
                self.i += 2
                out.append("" if pair == "\\\n" else pair[1:] if pair[1:] in ("$", "`", '"', "\\") else pair)
            else:
                self.i += 1
                out.append(c)
    def skip_balanced(self, opener):
        start, closer = self.i, ")" if opener == "$(" else "}"
        self.i += 2
        depth = 1
        while depth > 0:
            c = self.peek()
            if not c:
                raise Incomplete
            if c == "\\":
                self.i += 2
            elif c == "'":
                self.single()
            elif c == '"':
                self.i += 1
                self.double_literal()
            elif self.peek(2) == "$'":
                self.need(ANSI_C)
            elif c == "`":
                self.need(BACKTICK)
            elif self.peek(2) == opener:
                self.i += 2
                depth += 1
            elif opener == "$(" and c == "(":
                self.i += 1
                depth += 1
            elif c == closer:
                self.i += 1
                depth -= 1
            else:
                self.i += 1
        return self.text[start:self.i]
    def single(self):
        start = self.i + 1
        end = self.text.find("'", start)
        if end < 0:
            raise Incomplete
        self.i = end + 1
        return self.text[start:end]
    def double(self, closer):
        # Double-quoted text after its opening quote; with no closer, a heredoc body.
        out = []
        while True:
            if m := self.take(DOUBLE_PLAIN):
                out.append(m[0])
            c = self.peek()
            if not c:
                if closer:
                    raise Incomplete
                return "".join(out)
            if c in "$`":
                out.append(self.expansion(True))
            elif c == "\\":
                pair = self.peek(2)
                self.i += 2
                out.append("" if pair == "\\\n" else pair[1:] if pair[1:] in ("$", "`", '"', "\\") else pair)
            else:
                self.i += 1
                if closer:
                    return "".join(out)
                out.append(c)
    def expansion(self, in_double):
        # At `$` or a backtick: checks the commands it runs and returns its source text.
        start = self.i
        if self.peek() == "`":
            body = self.need(BACKTICK)[1]
            Lexer(re.sub(r'\\([$`\\"])' if in_double else r"\\([$`\\])", r"\1", body), self.found, self.depth).script()
        elif self.peek(2) == "$(":
            arithmetic = self.peek(3) == "$(("
            self.i += 2
            self.nested(arithmetic)
        elif self.peek(2) == "${":
            self.i += 2
            self.braces(in_double)
        else:
            self.i += 1
        return self.text[start:self.i]
    def braces(self, in_double):
        while True:
            self.take(BRACE_PLAIN)
            c = self.peek()
            if not c:
                raise Incomplete
            if c == "}":
                self.i += 1
                return
            if c == "\\":
                self.i += 2
            elif c == "'":
                if in_double:
                    self.i += 1
                else:
                    self.single()
            elif c == '"':
                self.i += 1
                self.double('"')
            elif self.peek(2) == "$'" and not in_double:
                self.need(ANSI_C)
            else:
                self.expansion(in_double)
def shell_input(record):
    # The commands a shell record runs from text: its -c string, else what it reads on stdin.
    args, i, stdin = record["args"], 0, False
    command = False
    while i < len(args):
        arg = args[i]
        if arg in ("-", "--"):
            i += 1
            break
        if arg in ("--rcfile", "--init-file"):
            i += 2
        elif arg.startswith("--"):
            i += 1
        elif len(arg) > 1 and arg[0] in "-+":
            command = command or (arg[0] == "-" and "c" in arg)
            stdin = stdin or (arg[0] == "-" and "s" in arg)
            i += 1 + sum(ch in "oO" for ch in arg[1:])  # -o/-O take an argument
        else:
            break
    if command:
        return args[i:i + 1]
    if i < len(args) and not stdin:
        return []  # a script file
    if record["stdin"] is not None:
        return [s for s in record["stdin"] if s is not None]
    return output_of(record["pipe_from"])
ZERO_OCTAL = re.compile(r"\\0([0-7]{0,3})")
def _unescape_printf(text, stop_on_c=False, zero_octal=False):
    out, i = [], 0
    while i < len(text):
        c = text[i]
        if c != "\\" or i + 1 >= len(text):
            out.append(c)
            i += 1
            continue
        nxt = text[i + 1]
        if stop_on_c and nxt == "c":
            return "".join(out), True
        if zero_octal:
            zm = ZERO_OCTAL.match(text, i)
            if zm:
                out.append(chr(int(zm[1] or "0", 8) & 255))
                i = zm.end()
                continue
        m = ANSI_ESCAPE.match(text, i)
        if m:
            out.append(ansi_char(m))
            i = m.end()
        else:
            out.append(c)
            i += 1
    return "".join(out), False
def _parse_c_int(raw):
    if len(raw) >= 2 and raw[0] in ("'", '"'):
        return ord(raw[1])
    sign = 1
    s = raw
    if s[:1] in ("+", "-"):
        sign = -1 if s[0] == "-" else 1
        s = s[1:]
    if not s:
        raise ValueError(raw)
    if s.startswith(("0x", "0X")):
        return sign * int(s, 16)
    if s.startswith("0") and len(s) > 1:
        return sign * int(s, 8)
    return sign * int(s, 10)
def format_printf(args):
    if args and args[0] == "--":
        args = args[1:]
    if not args or args[0] == "-v":
        return []
    fmt, vals = args[0], args[1:]
    out, vi = [], 0
    for _ in range(max(1, len(vals) + 1)):
        consumed = False
        pos = 0
        while pos < len(fmt):
            ch = fmt[pos]
            if ch == "\\":
                m = ANSI_ESCAPE.match(fmt, pos)
                if m:
                    out.append(ansi_char(m))
                    pos = m.end()
                else:
                    out.append("\\")
                    pos += 1
            elif ch == "%":
                m = PRINTF_SPEC.match(fmt, pos)
                if not m:
                    sys.exit(6)  # unsupported printf specifier piped to shell: fail closed
                flags, width, prec, conv = m[1], m[2], m[3], m[4]
                pos = m.end()
                if conv == "%":
                    if flags or width or prec is not None:
                        sys.exit(6)
                    out.append("%")
                    continue
                consumed = True
                arg = vals[vi] if vi < len(vals) else ""
                vi += 1
                if conv == "s":
                    s = arg[:int(prec)] if prec is not None and prec != "" else ("" if prec == "" else arg)
                    if width:
                        w = int(width)
                        s = s.ljust(w) if "-" in flags else s.rjust(w)
                    out.append(s)
                elif conv == "b":
                    s, stopped = _unescape_printf(arg, stop_on_c=True, zero_octal=True)
                    if prec is not None:
                        s = s[:int(prec)] if prec != "" else ""
                    if width:
                        w = int(width)
                        s = s.ljust(w) if "-" in flags else s.rjust(w)
                    out.append(s)
                    if stopped:
                        return ["".join(out)]
                elif conv == "q":
                    out.append(shlex.quote(arg))
                elif conv == "c":
                    out.append(arg[:1])
                elif conv in "diuoxX":
                    raw = arg.strip() or "0"
                    try:
                        num = _parse_c_int(raw)
                    except ValueError:
                        sys.exit(6)
                    py_conv = "d" if conv in "iu" else conv
                    py_fmt = "%" + flags + width + (("." + prec) if prec is not None else "") + py_conv
                    out.append(py_fmt % num)
                elif conv in "fFeEgGaA":
                    raw = arg.strip() or "0"
                    try:
                        num = float.fromhex(raw) if raw.lower().startswith(("0x", "-0x", "+0x")) else float(raw)
                    except ValueError:
                        sys.exit(6)
                    py_conv = "g" if conv in "aA" else conv
                    py_fmt = "%" + flags + width + (("." + prec) if prec is not None else "") + py_conv
                    out.append(py_fmt % num)
            else:
                out.append(ch)
                pos += 1
        if not consumed or vi >= len(vals):
            break
    return ["".join(out)]
def output_of(record):
    # The literal text a pipeline's producer writes: echo, printf or a stdin-only cat.
    if record is None:
        return []
    name, args = record["name"], record["args"]
    if name == "echo":
        interp = False
        while args and re.fullmatch(r"-[neE]+", args[0]):
            for ch in args[0][1:]:
                if ch == "e":
                    interp = True
                elif ch == "E":
                    interp = False
            args = args[1:]
        text = " ".join(args)
        if interp:
            text, _ = _unescape_printf(text, stop_on_c=True, zero_octal=True)
        return [text]
    if name == "printf":
        return format_printf(args)
    if name == "cat" and all(a.startswith("-") for a in record["args"]):
        if record["stdin"] is not None:
            return [s for s in record["stdin"] if s is not None]
        return output_of(record["pipe_from"])
    return []
# Read as bytes: text mode would turn a carriage return into a newline.
lexer = Lexer(sys.stdin.buffer.read().decode("utf-8", "replace"), [])
complete = lexer.script()
done = 0
while done < len(RECORDS):  # each nested script adds its own records
    record = RECORDS[done]
    done += 1
    name = record["name"]
    texts = [" ".join(record["args"])] if name == "eval" else shell_input(record) if name in SHELLS else []
    for text in texts:
        if record["depth"] >= MAX_DEPTH:
            sys.exit(5)
        Lexer(text, lexer.found, record["depth"] + 1).script()
patterns = [p.split(" ") for p in sys.argv[1:]]
takes_arg = {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--attr-source",
             "--config-env", "--shallow-file"}
exits = {"-v", "--version", "-h", "--help", "--exec-path", "--html-path", "--man-path",
         "--info-path"}
for words in lexer.found:
    # sub[j]: index of the subcommand when global options are skipped from word j; -1 if git exits.
    n = len(words)
    sub = [n] * (n + 1)
    for j in range(n - 1, -1, -1):
        word = words[j][0]
        if word is None or not word.startswith("-"):
            sub[j] = j
        elif word in exits:
            sub[j] = -1
        else:
            sub[j] = sub[min(j + (2 if word in takes_arg else 1), n)]
    for i, (word, starts) in enumerate(words):
        if not starts or not (word == "git" or word.endswith("/git")):
            continue
        j = sub[i + 1]
        for p in patterns if j >= 0 else []:
            got = [w for w, _ in words[j:j + len(p)]]
            if len(got) == len(p) and None not in got and got[:-1] == p[:-1] and got[-1].startswith(p[-1]):
                print("git " + " ".join(p))
                sys.exit(0)
sys.exit(0 if complete else 3)
PY
case "$COMMAND" in
  *git*)
    if command -v python3 >/dev/null 2>&1; then
      GIT_PATTERNS=()
      for pattern in "${DANGEROUS_PATTERNS[@]}"; do
        if [[ $pattern == "git "* ]]; then GIT_PATTERNS+=("${pattern#git }"); fi
      done
      rc=0
      MATCH=$(python3 -I -S -c "$GIT_MATCH_PY" "${GIT_PATTERNS[@]}" <<<"$COMMAND" 2>/dev/null) || rc=$?
      if [ "$rc" = 0 ] && [ -n "$MATCH" ]; then
        echo "BLOCKED: '$COMMAND' runs dangerous pattern '$MATCH' (after git global options). Ask the user before proceeding." >&2
        exit 2
      elif [ "$rc" = 3 ]; then
        check_git_fixed_strings
      elif [ "$rc" = 4 ]; then
        echo "BLOCKED: the command is too large to check (the guard's parse ran out of time). Put large content in a file with the file tool (Write/Edit), then run a short command, or ask the user before proceeding." >&2
        exit 2
      elif [ "$rc" = 5 ]; then
        echo "BLOCKED: '$COMMAND' nests text handed to a shell (sh -c, eval, a heredoc or pipe into a shell) deeper than the guard checks. Ask the user before proceeding." >&2
        exit 2
      elif [ "$rc" = 6 ]; then
        echo "BLOCKED: '$COMMAND' pipes unsupported or invalid printf formatting into a shell, so the guard cannot safely inspect the resulting command. Ask the user before proceeding." >&2
        exit 2
      elif [ "$rc" != 0 ]; then
        echo "BLOCKED: '$COMMAND' could not be checked: the guard could not parse the command (python3 exit $rc). Ask the user before proceeding." >&2
        exit 2
      fi
    else
      check_git_fixed_strings
    fi ;;
esac

exit 0
