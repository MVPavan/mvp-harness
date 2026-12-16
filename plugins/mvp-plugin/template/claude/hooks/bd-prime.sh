#!/usr/bin/env bash
# SessionStart hook: prime the agent with Beads workflow context (`bd prime --hook-json`).
#
# `bd` may be installed under nvm or a user bin directory, and agent lifecycle
# hooks do not always inherit the login shell's PATH. This wrapper self-locates
# `bd` without any machine-local absolute path. If `bd` cannot be found it prints
# one plain-text line instead (the agent and the person both see SessionStart
# text) and still exits 0: it must never fail the session.

# 1. Already on PATH? (hook inherited an nvm-active shell)
if ! command -v bd >/dev/null 2>&1; then
  # 2. Activate nvm's default node, which puts its bin (with `bd`) on PATH.
  export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
  if [ -s "$NVM_DIR/nvm.sh" ]; then
    . "$NVM_DIR/nvm.sh" >/dev/null 2>&1
    nvm use --silent default >/dev/null 2>&1 || nvm use --silent node >/dev/null 2>&1
  fi
fi

# 3. Last resort: prepend any nvm-installed node bin that actually contains `bd`.
if ! command -v bd >/dev/null 2>&1; then
  for d in "$HOME"/.nvm/versions/node/*/bin; do
    [ -x "$d/bd" ] && PATH="$d:$PATH" && break
  done
fi

# 4. Common user and package-manager install locations (overridable via
#    BD_PRIME_EXTRA_DIRS for isolated testing; unset uses the default list).
if ! command -v bd >/dev/null 2>&1; then
  _bd_dirs="${BD_PRIME_EXTRA_DIRS-$HOME/.local/bin:$HOME/bin:$HOME/.cargo/bin:$HOME/go/bin:/opt/homebrew/bin:/home/linuxbrew/.linuxbrew/bin:/usr/local/bin}"
  while [ -n "$_bd_dirs" ]; do
    case "$_bd_dirs" in
      *:*) _d="${_bd_dirs%%:*}"; _bd_dirs="${_bd_dirs#*:}" ;;
      *)   _d="$_bd_dirs"; _bd_dirs="" ;;
    esac
    [ -n "$_d" ] && [ -x "$_d/bd" ] && PATH="$_d:$PATH" && break
  done
fi

if command -v bd >/dev/null 2>&1; then
  bd prime --hook-json
else
  echo "[beads] bd not found (PATH, nvm, ~/.local/bin, ~/bin, ~/.cargo/bin, ~/go/bin, Homebrew, /usr/local/bin): Beads context not loaded; install bd or put it on PATH."
fi
exit 0
