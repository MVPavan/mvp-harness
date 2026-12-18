#!/usr/bin/env bash
# from-zero-cos.sh — clean-room Docker lifecycle proof for mvp-cos:
#   phase 1  clean machine WITHOUT bd -> core mvp-cos installs, warns about missing bd, doctor runs
#   phase 2  install bd via documented npm command
#   phase 3  verify full acceptance-cos.sh (fresh install, customize, update, doctor, rollback)
#
# Run with plugin mounted read-only:
#   docker run --rm -v "$PWD/mvp-harness/plugins/mvp-cos:/opt/mvp-cos:ro" \
#     -e PLUGIN_DIR=/opt/mvp-cos node:22-bookworm bash /opt/mvp-cos/test/from-zero-cos.sh
set -u
PLUGIN="${PLUGIN_DIR:-/opt/mvp-cos}"
FIX=/tmp/fz-cos-fixture
fail() { echo "FROM-ZERO-COS FAIL: $1"; exit 1; }
hdr()  { printf '\n#### %s\n' "$1"; }

hdr "phase 0: prereqs (git, python3)"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq >/dev/null 2>&1 && apt-get install -y -qq git ca-certificates python3 >/dev/null 2>&1 || fail "apt prereqs"

hdr "phase 1: CLEAN STATE (no bd) — mvp-cos core installs; guidance shown"
command -v bd >/dev/null 2>&1 && fail "expected clean container WITHOUT bd"
rm -rf "$FIX"; mkdir -p "$FIX"; git -C "$FIX" init -q
printf '# fz-cos\n' > "$FIX/README.md"
git -C "$FIX" add README.md && git -C "$FIX" -c user.email=t@t -c user.name=t commit -qm init
out="$(CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX" bash "$PLUGIN/scripts/install-cos.sh" 2>&1)"; echo "$out"
[ -f "$FIX/cos/profile/index.md" ] && [ -f "$FIX/.cos/cos-manifest.txt" ] || fail "mvp-cos core did not install"
[ ! -e "$FIX/.agents/skills" ] || fail "mvp-cos must not create .agents/skills"
echo "$out" | grep -q "bd not found" || fail "installer should warn that bd is missing"
CLAUDE_PLUGIN_ROOT="$PLUGIN" CLAUDE_PROJECT_DIR="$FIX" bash "$PLUGIN/scripts/doctor.sh" || fail "doctor failed in phase 1"
echo "OK: mvp-cos installed cleanly without bd; guidance shown; doctor exit 0"

hdr "phase 2: INSTALL bd via documented command"
npm install -g @beads/bd >/dev/null 2>&1 || fail "npm install -g @beads/bd"
command -v bd >/dev/null 2>&1 || fail "bd not on PATH after install"
echo "OK installed: $(bd version 2>&1 | head -n1)"

hdr "phase 3: VERIFY full mvp-cos acceptance (install, update, doctor, rollback)"
bash "$PLUGIN/test/acceptance-cos.sh" --plugin "$PLUGIN" || fail "acceptance-cos.sh failed"
echo "OK: from-zero-cos clean-room lifecycle passed"
