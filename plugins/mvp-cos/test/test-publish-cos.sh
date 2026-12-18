#!/usr/bin/env bash
# test-publish-cos.sh — behavior tests for publish-cos.sh, scrub rules, and private denylist hook.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUG_SRC="$(cd "$HERE/.." && pwd)"
MKT_SRC="$(cd "$PLUG_SRC/../.." && pwd)"
WS_SRC="$(git -C "$MKT_SRC" rev-parse --show-superproject-working-tree 2>/dev/null || true)"
[ -n "$WS_SRC" ] || WS_SRC="$(cd "$MKT_SRC/.." && pwd)"

T="$(mktemp -d)"
trap 'chmod -R u+rwX "$T"; rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

PASS=0; FAIL=0
check() {
  local d="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); printf '  ok    %s\n' "$d"
  else FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$d"; fi
}
has() { grep -qF -- "$2" "$1"; }
absent() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
present() { [ -e "$1" ]; }
snap() {
  (cd "$1" && find . -path ./.git -prune -o -print0 | sort -z | while IFS= read -r -d '' f; do
    printf '%s\0%s\0' "$f" "$(stat -c '%F %a' -- "$f")"
    if [ -L "$f" ]; then readlink -- "$f"; elif [ -f "$f" ]; then sha256sum < "$f"; fi
  done | sha256sum)
}

make_ws() {
  local w="$1" m="$1/mvp-harness" p="$1/mvp-harness/plugins/mvp-cos" mp="$1/mvp-harness/plugins/mvp-plugin"
  mkdir -p "$w/.repo-context" "$w/harness_lifecycle" "$m/.claude-plugin" "$m/.agents/plugins" "$p" "$mp/scripts"
  printf '__pycache__/\n*.pyc\n' > "$w/.gitignore"
  printf 'upstream\thttps://example.invalid/up\n' > "$w/.repo-context/harness-settings.txt"
  printf 'rewrite\t/home/fixture-user\t$HOME\nleak\tfixture-private-name\tprivate name\n' > "$w/harness_lifecycle/publish-scrub.txt"
  rsync -a --exclude '__pycache__' --exclude '*.pyc' "$WS_SRC/cos/" "$w/cos/"
  git -C "$w" init -q
  git -C "$w" add .gitignore .repo-context harness_lifecycle cos
  git -C "$w" commit -qm workshop

  cp "$MKT_SRC/.claude-plugin/marketplace.json" "$m/.claude-plugin/"
  cp "$MKT_SRC/.agents/plugins/marketplace.json" "$m/.agents/plugins/"
  cp -r "$MKT_SRC/plugins/mvp-plugin/scripts/lib" "$mp/scripts/"
  cp -r "$PLUG_SRC/.claude-plugin" "$PLUG_SRC/.codex-plugin" "$PLUG_SRC/scripts" "$PLUG_SRC/publish-manifest.txt" "$p/"
  git -C "$m" init -q && git -C "$m" add -A && git -C "$m" commit -qm marketplace
}

run_pub() {
  local c="$1"; shift
  OUT="$c/out"
  env -u HARNESS_SRC -u COS_PRIVATE_DENYLIST_FILE bash "$c/ws/mvp-harness/plugins/mvp-cos/scripts/publish-cos.sh" "$@" > "$OUT" 2>&1
  RC=$?
}

echo "#### test-publish-cos"

# Case 1: --check writes nothing, publish succeeds, idempotent, excludes untracked/pycache, zero .agents/skills
C="$T/basic"; make_ws "$C/ws"
P="$C/ws/mvp-harness/plugins/mvp-cos"
mkdir -p "$C/ws/cos/__pycache__"
printf 'x' > "$C/ws/cos/__pycache__/junk.pyc"
printf 'untracked\n' > "$C/ws/cos/local-untracked.py"
B="$(snap "$P")"
run_pub "$C" --check
check "--check exits 0" test "$RC" -eq 0
check "--check writes nothing" test "$(snap "$P")" = "$B"
run_pub "$C"
check "publish exits 0" test "$RC" -eq 0
check "template/cos-manifest.txt generated" present "$P/template/cos-manifest.txt"
check "publish-info.txt generated" present "$P/publish-info.txt"
check "untracked file stays out" absent "$P/template/cos/local-untracked.py"
check "__pycache__ stays out" absent "$P/template/cos/__pycache__"
check "zero .agents/skills in template" test -z "$(find "$P/template" -path '*skills*' -print)"
B2="$(snap "$P/template")"
run_pub "$C" --allow-dirty
check "second publish exits 0" test "$RC" -eq 0
check "second publish template byte-identical" test "$(snap "$P/template")" = "$B2"

# Case 2: Missing publish-scrub.txt fails closed before writing
C="$T/noscrub"; make_ws "$C/ws"
P="$C/ws/mvp-harness/plugins/mvp-cos"
git -C "$C/ws" rm -q harness_lifecycle/publish-scrub.txt && git -C "$C/ws" commit -qm noscrub
B="$(snap "$P")"
run_pub "$C"
check "missing publish-scrub.txt fails" test "$RC" -ne 0
check "plugin unchanged on missing scrub" test "$(snap "$P")" = "$B"

# Case 3: Rewrite & leak rules + optional local private denylist hook!
C="$T/priv"; make_ws "$C/ws"
P="$C/ws/mvp-harness/plugins/mvp-cos"
printf '\n# See /home/fixture-user/notes\n' >> "$C/ws/cos/profile/AGENTS.md"
git -C "$C/ws" add cos/profile/AGENTS.md && git -C "$C/ws" commit -qm path
run_pub "$C"
check "rewrite rule genericizes staged COS file" has "$P/template/cos/profile/AGENTS.md" '$HOME/notes'
printf '\n# SECRET_LOCAL_TOKEN_XYZ\n' >> "$C/ws/cos/profile/AGENTS.md"
git -C "$C/ws" add cos/profile/AGENTS.md && git -C "$C/ws" commit -qm secret
mkdir -p "$C/ws/scratchpad"
printf '# local private denylist\nSECRET_LOCAL_TOKEN_XYZ' > "$C/ws/scratchpad/private-denylist.txt"
run_pub "$C" --allow-dirty
check "local private denylist (no trailing newline) fails publish on planted private token" test "$RC" -ne 0
check "leak message reports private denylist" has "$OUT" "LEAK (private denylist)"
check "leak message redacts private token" bash -c '! grep -qF "SECRET_LOCAL_TOKEN_XYZ" "$1"' _ "$OUT"

# Case 4: Filename-only private denylist match fails closed & redacts filename token
C="$T/privname"; make_ws "$C/ws"
P="$C/ws/mvp-harness/plugins/mvp-cos"
printf '# clean body\n' > "$C/ws/cos/profile/PRIVFILENAME_999.md"
git -C "$C/ws" add cos/profile/PRIVFILENAME_999.md && git -C "$C/ws" commit -qm fname
mkdir -p "$C/ws/scratchpad"
printf 'PRIVFILENAME_999' > "$C/ws/scratchpad/private-denylist.txt"
run_pub "$C" --allow-dirty
check "filename-only private denylist hit fails publish" test "$RC" -ne 0
check "filename-only leak message redacts private token" bash -c '! grep -qF "PRIVFILENAME_999" "$1"' _ "$OUT"

# Case 5: Pre-existing stray template-root file is purged on publish (never manifested/shipped)
C="$T/stray"; make_ws "$C/ws"
P="$C/ws/mvp-harness/plugins/mvp-cos"
mkdir -p "$P/template"
printf 'UNSCANNED_STRAY_CONTENT\n' > "$P/template/stray-root.txt"
run_pub "$C" --allow-dirty
check "publish succeeds after purging pre-existing template-root stray" test "$RC" -eq 0
check "pre-existing stray file removed from destination template" absent "$P/template/stray-root.txt"
check "pre-existing stray file absent from cos-manifest.txt" bash -c '! grep -qF "stray-root.txt" "$1"' _ "$P/template/cos-manifest.txt"

# Case 6: CRLF index.md rejected by publish-cos.sh; dirty source stamped with -dirty
C="$T/crlf"; make_ws "$C/ws"
P="$C/ws/mvp-harness/plugins/mvp-cos"
python3 -B -c 'import pathlib,sys; p=pathlib.Path(sys.argv[1]); p.write_bytes(p.read_bytes().replace(b"\n", b"\r\n"))' "$C/ws/cos/profile/index.md"
run_pub "$C" --allow-dirty
check "CRLF-converted index.md fails publish" test "$RC" -ne 0
git -C "$C/ws" checkout -- cos/profile/index.md
printf '\n# dirty marker\n' >> "$C/ws/cos/profile/AGENTS.md"
run_pub "$C" --allow-dirty
check "dirty source with --allow-dirty records -dirty provenance" has "$P/publish-info.txt" "-dirty"

# Case 7 (R2-1 & R2-2): NUL-byte payload, nested scratchpad denylist, upstream leak, and mixed-line redaction
C="$T/r2"; make_ws "$C/ws"
P="$C/ws/mvp-harness/plugins/mvp-cos"
mkdir -p "$C/ws/scratchpad/sub"
printf 'NESTED_PRIV_TOKEN_777' > "$C/ws/scratchpad/sub/private-denylist.txt"
# 7a. NUL-byte smuggling rejected
python3 -B -c 'import pathlib,sys; p=pathlib.Path(sys.argv[1]); p.write_bytes(p.read_bytes() + b"\n\x00NESTED_PRIV_TOKEN_777\n")' "$C/ws/cos/profile/AGENTS.md"
run_pub "$C" --allow-dirty
check "NUL-byte + nested private token fails publish" test "$RC" -ne 0
check "NUL-byte diagnostic redacts private token" bash -c '! grep -qF "NESTED_PRIV_TOKEN_777" "$1"' _ "$OUT"
git -C "$C/ws" checkout -- cos/profile/AGENTS.md
# 7b. Public scrub hit + private token on SAME line redacts private token in stderr
printf '\nfixture-private-name NESTED_PRIV_TOKEN_777\n' >> "$C/ws/cos/profile/AGENTS.md"
run_pub "$C" --allow-dirty
check "mixed public-scrub + private-token line fails publish" test "$RC" -ne 0
check "mixed-line diagnostic redacts private token" bash -c '! grep -qF "NESTED_PRIV_TOKEN_777" "$1"' _ "$OUT"
git -C "$C/ws" checkout -- cos/profile/AGENTS.md
# 7c. Private token in upstream setting fails publish before mirroring
printf 'upstream\thttps://github.com/org/NESTED_PRIV_TOKEN_777\n' > "$C/ws/.repo-context/harness-settings.txt"
run_pub "$C" --allow-dirty
check "private token in upstream setting fails publish" test "$RC" -ne 0
check "upstream leak diagnostic redacts private token" bash -c '! grep -qF "NESTED_PRIV_TOKEN_777" "$1"' _ "$OUT"

# Case 8 (R2-1 & R2-2 Round 3): hidden scratchpad denylist, invalid UTF-8, public-only diagnostic non-empty, Unicode casefold, bad upstream authority
C="$T/r3"; make_ws "$C/ws"
P="$C/ws/mvp-harness/plugins/mvp-cos"
mkdir -p "$C/ws/scratchpad/.hidden"
printf 'HIDDEN_DENY_888\nSTRASSE_CASE_999\n' > "$C/ws/scratchpad/.hidden/private-denylist.txt"
# 8a. Hidden scratchpad denylist catches token
printf '\nHIDDEN_DENY_888\n' >> "$C/ws/cos/profile/AGENTS.md"
run_pub "$C" --allow-dirty
check "hidden scratchpad/.hidden/private-denylist.txt blocks publish" test "$RC" -ne 0
check "hidden denylist diagnostic redacts token" bash -c '! grep -qF "HIDDEN_DENY_888" "$1"' _ "$OUT"
git -C "$C/ws" checkout -- cos/profile/AGENTS.md
# 8b. Public-only scrub hit with denylist loaded STILL emits diagnostic (never swallowed!)
printf '\nfixture-private-name\n' >> "$C/ws/cos/profile/AGENTS.md"
run_pub "$C" --allow-dirty
check "public-only scrub hit with loaded denylist fails publish" test "$RC" -ne 0
check "public-only scrub hit emits non-empty LEAK diagnostic" has "$OUT" "LEAK (private name)"
git -C "$C/ws" checkout -- cos/profile/AGENTS.md
# 8c. Invalid UTF-8 + public scrub token rejected
python3 -B -c 'import pathlib,sys; p=pathlib.Path(sys.argv[1]); p.write_bytes(p.read_bytes() + b"\n\xff\xfefixture-private-name\n")' "$C/ws/cos/profile/AGENTS.md"
run_pub "$C" --allow-dirty
check "invalid UTF-8 bytes in staged COS payload fails publish" test "$RC" -ne 0
git -C "$C/ws" checkout -- cos/profile/AGENTS.md
# 8d. Unicode casefold filename (straße <-> STRASSE) caught and redacted
printf 'clean\n' > "$C/ws/cos/profile/stra$(printf '\xc3\x9f')e_case_999.md"
git -C "$C/ws" add cos/profile/ && git -C "$C/ws" commit -qm ucase
run_pub "$C" --allow-dirty
check "Unicode casefold denied filename fails publish" test "$RC" -ne 0
check "Unicode casefold denied filename redacted from stderr" bash -c '! grep -qiF "stra" "$1" || ! grep -qiF "999" "$1"' _ "$OUT"
git -C "$C/ws" rm -qf cos/profile/stra* && git -C "$C/ws" commit -qm ucase_rm
# 8e. Invalid upstream URLs (localhost, .localhost, 127.1, 0x7f.0x1, empty label, bad port, userinfo, empty host, invalid UTF-8, embedded CR/NUL) rejected
for bad_up in "https://localhost/repo" "https://git.localhost/repo" "https://127.1/repo" "https://0x7f.0x1/repo" "https://example..org/repo" "https://example.org:bad/repo" "https://user@github.com/org/repo" "https:///only-path"; do
  printf 'upstream\t%s\n' "$bad_up" > "$C/ws/.repo-context/harness-settings.txt"
  run_pub "$C" --allow-dirty
  check "invalid upstream ($bad_up) fails publish" test "$RC" -ne 0
done
python3 -B -c 'import pathlib,sys; pathlib.Path(sys.argv[1]).write_bytes(b"upstream\thttps://example.invalid/\xff/fixture-private-name\n")' "$C/ws/.repo-context/harness-settings.txt"
run_pub "$C" --allow-dirty
check "invalid UTF-8 + scrub token in upstream fails publish" test "$RC" -ne 0
python3 -B -c 'import pathlib,sys; pathlib.Path(sys.argv[1]).write_bytes(b"upstream\thttps://example.invalid/a\rb\n")' "$C/ws/.repo-context/harness-settings.txt"
run_pub "$C" --allow-dirty
check "embedded CR in upstream fails publish" test "$RC" -ne 0
python3 -B -c 'import pathlib,sys; pathlib.Path(sys.argv[1]).write_bytes(b"upstream\thttps://example.invalid/a\x00b\n")' "$C/ws/.repo-context/harness-settings.txt"
run_pub "$C" --allow-dirty
check "embedded NUL in upstream fails publish" test "$RC" -ne 0
printf 'upstream\thttps://example.invalid/up\n' > "$C/ws/.repo-context/harness-settings.txt"

# 8e2. Ordinary --check (without --allow-dirty) redacts BOTH ASCII and Unicode-casefold denied filenames in dirty-tree diagnostics
printf '# proc\n\nwhen: dirty test.\n' > "$C/ws/cos/profile/procedures/HIDDEN_DENY_888.md"
git -C "$C/ws" add cos/profile/procedures/HIDDEN_DENY_888.md
run_pub "$C" --check
check "ordinary --check refuses dirty staged denied-filename procedure" test "$RC" -ne 0
check "ordinary --check redacts denied filename from dirty-tree stderr" bash -c '! grep -qF "HIDDEN_DENY_888" "$1"' _ "$OUT"
git -C "$C/ws" rm -qf --cached cos/profile/procedures/HIDDEN_DENY_888.md && rm -f "$C/ws/cos/profile/procedures/HIDDEN_DENY_888.md"

printf '# proc\n\nwhen: unicode dirty test.\n' > "$C/ws/cos/profile/procedures/stra$(printf '\xc3\x9f')e_case_999.md"
git -C "$C/ws" add cos/profile/procedures/stra*
run_pub "$C" --check
check "ordinary --check refuses dirty staged Unicode denied-filename procedure" test "$RC" -ne 0
check "ordinary --check does not leak octal-escaped or raw Unicode denied filename" bash -c '! grep -qF "999" "$1" && ! grep -qF "\\303" "$1"' _ "$OUT"
git -C "$C/ws" rm -qf --cached cos/profile/procedures/stra* && rm -f "$C/ws/cos/profile/procedures/stra"*

# 8f. Denied procedure filename with NUL content fails before parsing without printing denied filename
python3 -B -c 'import pathlib,sys; pathlib.Path(sys.argv[1]).write_bytes(b"# proc\n\x00body\n")' "$C/ws/cos/profile/procedures/HIDDEN_DENY_888.md"
git -C "$C/ws" add cos/profile/procedures/HIDDEN_DENY_888.md && git -C "$C/ws" commit -qm nulproc
run_pub "$C" --allow-dirty
check "denied-filename NUL procedure fails publish" test "$RC" -ne 0
check "denied-filename NUL procedure omits denied filename from stderr" bash -c '! grep -qF "HIDDEN_DENY_888" "$1"' _ "$OUT"
git -C "$C/ws" rm -qf cos/profile/procedures/HIDDEN_DENY_888.md && git -C "$C/ws" commit -qm nulproc_rm

# 8g. 150 KB public-only leak line with denylist loaded emits redacted diagnostic without ARG_MAX error
python3 -B -c 'import pathlib,sys; p=pathlib.Path(sys.argv[1]); p.write_text(p.read_text() + "\n" + "a"*150000 + " fixture-private-name\n", encoding="utf-8")' "$C/ws/cos/profile/AGENTS.md"
run_pub "$C" --allow-dirty
check "150KB public-only leak line fails publish cleanly" test "$RC" -ne 0
check "150KB leak line has no Argument list too long error" bash -c '! grep -qiF "Argument list too long" "$1" && grep -qF "LEAK (private name)" "$1"' _ "$OUT"
git -C "$C/ws" checkout -- cos/profile/AGENTS.md

# 8h. Symlinked scratchpad/ directory fails closed during denylist discovery
rm -rf "$C/ws/scratchpad"
mkdir -p "$T/ext-sp"
printf 'SYM_SP_TOKEN\n' > "$T/ext-sp/private-denylist.txt"
ln -s "$T/ext-sp" "$C/ws/scratchpad"
run_pub "$C" --allow-dirty
check "symlinked scratchpad/ fails closed" test "$RC" -ne 0

# 8i. Git status failure (invalid status.showUntrackedFiles) fails closed in --check (never treated as clean)
C="$T/badgit"; make_ws "$C/ws"
git -C "$C/ws" config status.showUntrackedFiles bogus-invalid-value
run_pub "$C" --check
check "git status failure fails closed in --check" test "$RC" -ne 0

echo "#### test-publish-cos RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
