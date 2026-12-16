# Changelog

All notable changes to `mvp-plugin` are documented here.
This project follows semantic versioning based on observable effects on adopted repositories.

## [Unreleased]

### Added

- **Optional adopter failure reproducer (`doctor.sh --reproducer`, `cr-q8fv`):** Adopted repositories can generate a sanitized, human-reviewable YAML reproducer template on stdout (read-only; writes nothing and never exports automatically) to hand back failures to the workshop, where `acceptance.sh` validates and reruns open and resolved deterministic reproducers against candidate plugin packages (warning on open behavioral reproducers that require manual verification).

## [2.0.1] - 2026-12-16

### Fixed

- **No duplicate hooks for `${VAR:-default}/` launchers (#32):** Adopt and `/mvp-plugin:update` now treat an expandable default-value launcher such as `"${CLAUDE_PROJECT_DIR:-.}"/.claude/hooks/bd-prime.sh` (also `${VAR-…}`, `${VAR:=…}`, `${VAR=…}`, including defaults with spaces, inner quotes, or quoted suffixes; never single-quoted or escaped `$`) as the template's `"$CLAUDE_PROJECT_DIR"/…` hook, so the merge no longer adds a second copy that runs it twice. `doctor` and `--remove` recognize those launchers too.
- **Nested `sync.remote` in `.beads/config.yaml` (#33):** A remote already set as `sync:` / indented `remote:` is updated in place (preserving UTF-8 BOM, CRLF/LF line endings, inline comments, and sibling values) instead of appending a duplicate flat `sync.remote:` line. Existing mixed flat+nested duplicates are consolidated into one setting, ambiguous repeated `sync:` blocks or unsupported YAML shapes warn without altering the file, a `remote:` under another block or prefixed key (`remote:back:`) is left alone, and `doctor` checks nested remotes while rejecting YAML `null`/`~` and empty values.
- **Non-directory `.claude`, `.codex` or `.agents` refused up front (#34):** A regular file, FIFO or other non-directory at any of the three now fails preflight with a message naming it, before anything is written or moved. Before this fix, such a file let the install move the legacy `.claude/project` overlay and skills and then fail midway.
- **Custom Codex `model_provider` without `models_cache.json` (#35):** `delegation/scripts/models.py` now supports Codex profiles configured with a custom `model_provider` when no `models_cache.json` exists, binding CLI-discovered catalogs to that active provider across `check`, `roster`, and `councils`.
- **`bd-prime.sh` user-dir lookup and missing-`bd` diagnostic (#36):** The Claude Code and Codex `SessionStart` `bd-prime.sh` hooks now check common user binary directories (`~/.local/bin`, `~/bin`, `~/.cargo/bin`, `~/go/bin`, Homebrew, `/usr/local/bin`, configurable via `BD_PRIME_EXTRA_DIRS`) after `PATH` and nvm, and emit a plain-text diagnostic before exiting 0 when `bd` is still absent.
- **Shell-wrapped dangerous commands caught by `block-dangerous-commands.sh` (#37):** The Claude Code and Codex `PreToolUse` command guards now inspect commands passed through `sh`/`bash`/`dash`/`zsh`/`ksh`/`ash -c`, `eval`, heredocs/here-strings, `echo`/`printf`/`cat` pipelines into shells, and `sudo`/`env` prefixes.

## [2.0.0] - 2026-12-15

### Changed

- **Harness records move into `.repo-context/` (breaking — migration note):** The installer's records now live beside `.repo-context/harness-settings.txt` as `.repo-context/harness-manifest.txt`, `harness-wiring.txt`, `harness-retired.txt` and (during an interrupted update) `harness-pending.txt`; adopted repositories keep no `.harness-*.txt` file in the root. Run `/mvp-plugin:update`: it moves each root `.harness-*.txt` into `.repo-context/` with its content unchanged (an interrupted 1.1 update's pending record included), and refuses, changing nothing, when a root copy and a `.repo-context/` copy of the same record both exist or `.repo-context` is a link. Until then `doctor` fails naming the root files, and `fork` and `--remove` ask for the update first. Commit the moved files.
- **Sharper First Principles lens in `settle-open-questions`:** Upgraded the optional `First Principles Thinking` section in `settle-open-questions/references/frameworks.md` with a four-step procedure: separate problem breakdown from solutions (keeping any suspected deeper aim as a hypothesis), rank/classify/invert material premises from primary evidence, build up to three structurally distinct options naming challenged conventions with a novelty guard, and define per-candidate discriminating test criteria with a fallback premise to revisit if all fail.

## [1.1.0] - 2026-12-13

### Added

- **Slash-only `/socratic-tutor` skill:** Added a non-model-invocable tutoring skill (`disable-model-invocation: true`, Codex `allow_implicit_invocation: false`) for strict question-led mastery drills with diagnostic placement, a 0–5 text skill map, unannounced spaced-review downgrades, a gated final mixed assessment, and pasteable `"save state"` / `"resume from:"` session blocks (62 shipped skills).

### Changed

- **`/teach` boundary:** Clarified `/teach`'s description to point strict question-led mastery drills to `/socratic-tutor` while keeping plain explanations, session walkthroughs, and file-based durable courses in `/teach`.

## [1.0.0] - 2026-12-12

### Added

- **Model B adoption, update, fork, remove, and doctor:** Skills now install into `.agents/skills/` with a single `.claude/skills` view, three-way merge updates with `.template-new` conflict files, `fork` for local overrides with `Replaces` tracking, `--remove` for clean uninstall, `update --all` for batch updates, and an isolated `doctor` command with honest exit codes (`0` pass, `1` fail, `3` incomplete).
- **Antigravity lifecycle hooks:** Adoption and updates now install and merge `.agents/hooks.json` and `.agents/hooks/ag-hook.py` alongside Claude Code and Codex hook wiring, validated by `doctor` and cleaned up safely by `--remove`.
- **Committed delegation roster and optional named councils:** Adoption scaffolds `.gitignore` for machine-local `.delegation/roster.local.toml` and `.delegation/councils.local.toml`, ships `delegation/councils.example.toml` for reusable `model-council` and `perspective-council` rosters, and validates both rosters and optional councils in `doctor`.
- **Canonical "Attended or away" boundary:** `mvp-mode` and `AGENTS.md` now define one rule for when sessions ask the owner versus settle/record non-critical choices or queue critical blockers when away, shared across `feature`, `hillclimb`, `autonomous-run`, and `bug-fix`.
- **Unified review gate in `mvp-mode` and `land`:** One cross-family review gate applies across every playbook, decoupled from triviality (exempting only purely mechanical edits and owner-ruled generated tracker bookkeeping).

### Changed

- **Adopt and update contract (breaking — migration note):** Repositories previously adopted under pre-1.0 layouts (`.claude/skills/` and `.claude/project/`) should run `/mvp-plugin:update` on a clean working tree. The updater moves legacy `.claude/project/` files into `.repo-context/` where absent, switches `.claude/skills` to the unified view, preserves local edits, and drops obsolete links.
- **macOS Bash 3.2 and BSD userland compatibility:** User-facing installer, updater, and doctor scripts now run on stock macOS Bash 3.2 and BSD tools without GNU-only `sort -V` or `grep` extensions.
- **Settings merge and hook safety:** Adoption and updates merge hook entries into existing `.claude/settings.json`, `.codex/hooks.json`, and `.agents/hooks.json` without duplicating user hooks or restoring hooks the repository explicitly removed.

### Fixed

- **Command guard hook shell tokenizer and JSON fallback:** `block-dangerous-commands.sh` now tokenizes heredocs, ANSI-C quoting, comments, and quoted substitutions accurately, handles spaced JSON keys without `jq`, and fails closed when neither `jq` nor `python3` is available.
- **Doctor and update edge cases:** Fixed trailing-newline and multiline target-path handling, SIGPIPE under `pipefail` on large council rosters, interrupted stamp/Codex rollback recovery, and link-containment refusals.

### Removed

- **`skill-router` skill (breaking — migration note):** Retired and removed from the shipped payload (61 skills, down from 62). Use `mvp-mode` instead; any local references to `/skill-router` should be updated to `mvp-mode`.
- **`workflow_interpreter` contractor extension (breaking — migration note):** Removed the phased-out `implement/contractor.md` workflow-engine extension and its child-workflows step from `implement`. Use `implement`'s standard task/workstream/spec modes instead.
