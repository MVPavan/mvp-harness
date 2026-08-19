#!/usr/bin/env bash
# smoke-codex.sh <marketplace-root> — prove the published plugin installs and is
# discovered by Codex, in a throwaway HOME so the developer's real ~/.codex is
# never touched. Asserts: marketplace add + plugin add succeed, `codex plugin
# list --json` shows mvp-plugin, and `codex debug prompt-input` lists exactly
# the model-invocable skills (slash-only ones — allow_implicit_invocation:false
# — must be ABSENT from the implicit list).
set -euo pipefail
MKT="${1:?usage: smoke-codex.sh <marketplace-root>}"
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

# Expected implicit set = skills whose sidecar says allow_implicit_invocation: true.
want=0; hidden=()
for y in "$PLUGIN"/skills/*/agents/openai.yaml; do
  [ -e "$y" ] || continue
  n="$(basename "$(dirname "$(dirname "$y")")")"
  if grep -q 'allow_implicit_invocation: *true' "$y"; then want=$((want+1)); else hidden+=("$n"); fi
done
out="$(timeout 180 codex debug prompt-input "list skills" 2>/dev/null || true)"
got="$(printf '%s' "$out" | grep -oE 'mvp-plugin/[^ ]*/skills/[a-z-]+/SKILL\.md' | sed 's#.*/skills/##; s#/SKILL.md##' | sort -u)"
n_got="$(printf '%s\n' "$got" | grep -c . || true)"
[ "$want" -gt 0 ] || { echo "FAIL: no agents/openai.yaml sidecars found under $PLUGIN/skills"; exit 1; }
[ "$n_got" = "$want" ] || { echo "FAIL: expected $want implicit skills, codex lists $n_got"; printf '%s\n' "$got" | sed 's/^/   /'; exit 1; }
for h in "${hidden[@]}"; do
  printf '%s\n' "$got" | grep -qx "$h" && { echo "FAIL: slash-only skill '$h' is implicitly listed"; exit 1; }
done
echo "OK   codex discovers $n_got implicit skills; ${#hidden[@]} slash-only skills hidden"
