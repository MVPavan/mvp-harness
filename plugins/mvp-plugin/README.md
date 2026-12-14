# mvp-plugin — one agent-coding harness for Claude Code and Codex (with Antigravity hooks)

`adopt` lays the curated skill set — brainstorming, planning, execution, code review,
debugging, TDD, research, security, architecture — into a repository's
`.agents/skills`, which both tools read (Claude Code through its `.claude/skills`
view), together with what else the harness needs per repo: hooks and their wiring
(Antigravity's too: `.agents/hooks.json` and its adapter `.agents/hooks/ag-hook.py`),
`CLAUDE.md`/`AGENTS.md`, the `.repo-context/` overlay and beads. The repository owns
and commits that result; `update` re-syncs it from a newer plugin without
overwriting local edits; `doctor` verifies the wiring.

## What you get

`mvp-plugin` is one plugin in the **mvp-harness** marketplace (sibling: `code-intel`). It ships:

| Component | Claude Code | Codex |
|---|---|---|
| `adopt` · `update` · `doctor` (`skills/`) | `/mvp-plugin:adopt` … | `$adopt` … |
| 62 skills (`template/agents/skills/`) | laid into `.agents/skills`, read through `.claude/skills`; `/<name>` | laid into `.agents/skills`; `$<name>`, implicit invocation governed by each skill's `agents/openai.yaml` |
| the rest of `template/` | hooks, `settings.json` wiring, `CLAUDE.md`, `AGENTS.md` | `.codex/` config, hooks, `hooks.json`, exec rules |

Antigravity gets the same hooks through `template/agents/hooks.json` (laid as
`.agents/hooks.json`, one named hook object, `mvp-harness`) and
`template/agents/hooks/ag-hook.py`, an adapter that runs the shared
`.claude/hooks/<name>.sh` for `ag-hook.py <name>`. These ship starting with the
first plugin publish whose template carries them; a plugin built before that
lays no Antigravity hooks, and `adopt`/`update` merge nothing for them.

Slash-only workflows (e.g. `wayfinder`, `teach`, `adopt`) carry
`disable-model-invocation: true` and the matching `policy.allow_implicit_invocation:
false` sidecar, so neither tool auto-triggers them.

## Install

**Claude Code**

```text
/plugin marketplace add MVPavan/mvp-harness
/plugin install mvp-plugin@mvp-harness        # pick user scope (everywhere) or project scope (this repo, teammates prompted)
```

**Codex** (CLI ≥ 0.122)

```bash
codex plugin marketplace add MVPavan/mvp-harness
codex plugin add mvp-plugin@mvp-harness        # user level; start a new session afterwards
```

Codex has no project-scope install. A repo that ran `adopt` carries
`.agents/plugins/marketplace.json`, so teammates find the marketplace from the repo.
Teammates need the plugin only to run `adopt`, `update` or `doctor`: the skills come
with the repository.

External tools the adopted repo uses:

- **beads** (`bd`) — task tracking. Install: `npm i -g @beads/bd` (if the binary
  download 404s, pin a published release ≥ 1.1 — the SessionStart hook needs `bd prime --hook-json`).
- **codex** — only for Codex users: `npm i -g @openai/codex && codex login`.

## `adopt` in a repo

```text
/mvp-plugin:adopt      (Claude Code)        $adopt      (Codex)
```

Two halves — deterministic transforms are code, judgement is the model:

1. **Copy + initialise** — [`scripts/install-harness.sh`](scripts/install-harness.sh).
   A preflight runs before anything is written and refuses: the repository that
   publishes the plugin (it holds `mvp-harness` or this plugin's
   `publish-manifest.txt`); a skill name in both a real `.claude/skills` and
   `.agents/skills`, or in either and the incoming payload (keep one copy, then
   re-run). Then, on a clean working tree only (`bd init` commits), it
   initialises beads and points its sync at the repo's origin;
   moves each other `.claude/skills/<name>` into `.agents/skills` and lists it
   `repo-owned` in `.repo-context/harness-settings.txt`; moves an old
   `.claude/project/` overlay file to `.repo-context/` where that name is free, and
   removes the old `.codex/project` and `.codex/rules/{core,python}` links when they
   still point where the old installer pointed them; lays the payload with a
   three-way merge that **never clobbers local edits**; writes the stubs it finds
   absent (`--list-stubs` prints them: the overlay, `GLOSSARY.md`, `coding-style.md`
   and `harness-settings.txt` with `upstream` in `.repo-context/`, the router's
   `.agents/skills/mvp-mode/routes.md`, the Codex marketplace file); appends the
   `.gitignore` block; adds the missing harness hook entries and the marketplace
   recommendation to `.claude/settings.json` (and to an edited `.codex/hooks.json`
   or `.agents/hooks.json`);
   retires untouched files a newer payload dropped; and
   builds the Claude view named by [`scripts/skill-layout.txt`](scripts/skill-layout.txt)
   (`dir`: `.claude/skills -> ../.agents/skills`; `per-skill`: one link per skill).
   It reports whether the plugin is enabled on each tool and never installs
   plugins. Idempotent; never `git add`s.
2. **Adapt** — the adopt skill's
   [`references/fill-overlay.md`](skills/adopt/references/fill-overlay.md) replaces
   the overlay skeletons in `.repo-context/` with facts from the repo and appends
   report-only automation recommendations.

`update` re-runs the deterministic half. A per-file manifest
(`template/harness-manifest.txt`, stamped into the repo as `.repo-context/harness-manifest.txt`)
drives a base/local/new merge: a file you edited is never overwritten; if it also
changed upstream, yours stays and the new version lands beside it as
`<file>.template-new`, with a report line. A file the payload dropped is removed only
if you never edited it. `update` commits nothing.

The same script has three more modes (the update skill shows how to run them):

- `install-harness.sh --update --all <repo>...` updates several repos and prints one
  table (repo, new, updated, kept, conflicts, retired, status); non-zero if any failed.
- `install-harness.sh fork <unit> as <new>` ([`lib/fork-unit.py`](scripts/lib/fork-unit.py))
  turns a shipped skill, playbook or principle into a repo-owned unit under a new name:
  it refuses a name taken anywhere in the namespace, copies the unit with its edits and
  companions, checks the copy differs only by the rename rewrites, then tombstones the
  original and adds `repo-owned <new>` and a `Replaces` line with the original's stamp
  digest as baseline to `routes.md`.
- `install-harness.sh --remove` ([`lib/remove-harness.py`](scripts/lib/remove-harness.py))
  deletes the unedited stamped files and the settings entries whose fingerprint still
  matches their wiring row; keeps and reports edited files and entries, every hook a
  remaining entry names (by file name, however it reaches it) and every declared
  `repo-owned` unit; keeps the Claude view while skills remain; drops the stamp and
  wiring record last. It refuses, before any write, a recorded path that is not
  repository-relative or lies behind a link. Fork and remove use the installer's own
  workshop detector and `repo-owned` reader (`lib/common.sh`, `lib/repo-owned.sh`).

`doctor` ([`scripts/doctor.sh`](scripts/doctor.sh), with
[`lib/doctor-check.py`](scripts/lib/doctor-check.py)) is read-only: it runs no repo
code (its Python starts with `-E -P -B`, so an inherited `PYTHONPATH` is ignored, or
`-I -B` on Python older than 3.11, and writes no bytecode) and reads nothing through a
link below the repo (each such path is a FAIL; a linked `.gitmodules` too, which adopt,
update, fork and `--remove` refuse). It fails an invalid stamp row (a 64-hex digest and
a relative path are required), a stamp with no valid row, and a malformed or unknown
wiring row (naming the line), hashes every
stamped file (missing fails, edited is listed, a tombstoned unit is reported retired),
lists `.template-new` leftovers, fails a `repo-owned` unit that collides with a stamped
one and a Claude view that differs from `skill-layout.txt`, checks each `Replaces` line
in `routes.md` as the catalog parses and resolves it (a missing new unit fails; a stale
mapping and drift from its baseline are reported), runs `skill-catalog.py --pointers-only
--contained` on `.agents/skills` (each broken caller named `file:line`), checks the
wiring record's entries are still there, compares a committed
`.github/workflows/bead-reference-check.yml` with the plugin's `bead-mirror.py
print-check` when the installed command is byte-identical to the plugin's,
reads the mirror's local state for a failing, stale or held mirror, and warns DUPLICATE
for a skill-bearing plugin (< 0.3.0) or a `~/.claude/skills` name that shadows a repo
skill (this machine only). It uses fork's `unit_digest` and the installer's workshop
detector and `repo-owned` reader. Exit 0: every check ran, none failed; 1: a FAIL; 2:
refused (the workshop); 3: no FAIL but a required check could not run (no PyYAML, a
present workflow that cannot be compared, or a missing wiring record or unreadable
settings file it names), named on the closing `INCOMPLETE:` line.

### What the repo owns

- **Never overwritten:** `.repo-context/*` **except** the installer-managed
  records below (`harness-manifest.txt`, `harness-wiring.txt`,
  `harness-pending.txt`) — so the project overlay, `GLOSSARY.md`,
  `coding-style.md`, `harness-settings.txt` and `harness-retired.txt` stay
  repo-owned; `.agents/skills/mvp-mode/routes.md` (the router reads it: repo
  route lines and `Replaces <old> with <new>` lines). `.repo-context/harness-retired.txt`
  lists units the repo withdrew, one path per line relative to `.agents/skills`;
  `update` never lays them again and never retires them.
- **Three-way merged:** the skills in `.agents/skills`, `.claude/hooks`, `CLAUDE.md`,
  `AGENTS.md`, `.codex/{config.toml,hooks/,hooks.json,rules/default.rules}`,
  Antigravity's `.agents/hooks/ag-hook.py`. The hooks,
  on both tools unless noted: `bd-prime` (SessionStart: inject Beads context),
  `block-dangerous-commands` (PreToolUse Bash: git history and worktree destroyers,
  hook bypass, `bd init` re-init, `rm -r` outside /tmp), `block-generated-edits`
  (PreToolUse Write/Edit: hand-edits to bd-generated workstream mirrors; bash on
  Claude, Python on Codex), `autopilot-branch-guard` (bash on Claude, Python on
  Codex), and the bead-mirror session observer (`bead-mirror-session.sh` on both,
  running the Claude-side `bead-mirror.py`). Antigravity runs the Claude-side
  scripts through `ag-hook.py` (`bd-prime`, `bead-mirror-session`,
  `block-dangerous-commands`, `block-generated-edits`, `autopilot-branch-guard`).
- **Settings merged by entry:** `.claude/settings.json` gets each harness hook entry
  an event lacks (matched by its command, or by the hook script it runs) and each
  absent harness key (the marketplace recommendation); the repo's own hooks and keys,
  `enabledPlugins` among them, stay as they are, and a re-run adds nothing.
  `.codex/hooks.json` is three-way merged; when that keeps the repo's edited file
  and the template changed, the missing harness entries are added to it the same way.
  `.agents/hooks.json` is merged like `.claude/settings.json`, per named hook,
  event and (for `PreToolUse`/`PostToolUse`) matcher; one script serves all five
  handlers, so a handler matches by its command or by script plus subcommand
  (`ag-hook.py bd-prime` never stands in for `ag-hook.py bead-mirror-session`). Its
  commands run in `.agents/`, so `./hooks/ag-hook.py` and `hooks/ag-hook.py` are both
  `.agents/hooks/ag-hook.py`. Only the entries the merge adds are recorded, so
  `--remove` strips those and deletes the file only when nothing else is left in it;
  a file the repo already owned, even one equal to the template's, is never deleted
  for its bytes, and an update that drops it from the harness leaves it in place. As
  in `.claude/settings.json`, an entry already present is not rewritten when a
  release changes, say, only its timeout. A file that fails validation (a non-list
  `hooks`, a handler without a `command`, an overflowing number, a lone surrogate)
  is left alone, and `update` merges again once it is repaired.
- **Records:** `.repo-context/harness-manifest.txt` (the merge base) and
  `.repo-context/harness-wiring.txt` (the
  links, the marketplace file and the `.gitignore` block the installer created, and
  each settings hook entry and key it added, each with a fingerprint; and, for
  `.agents/hooks.json`, whether it created the file or a named hook in it, the only
  ones `--remove` deletes once emptied). Commit both with the rest — that commit is how teammates get the harness.
  An interrupted update also leaves `.repo-context/harness-pending.txt` until the
  stamp advances. No record lives in the repository root: a repository adopted by
  release 1.1 or earlier has root `.harness-*.txt` files, which `update` moves
  into `.repo-context/`; `doctor`, `fork` and `--remove` ask for that update first.
- **Initialised per repo:** the beads store.

## Layout

```text
.claude-plugin/plugin.json     Claude Code manifest (marketplace.json lives at the mvp-harness root)
.codex-plugin/plugin.json      Codex manifest — same skills/ directory
skills/{adopt,update,doctor}   the plugin's own skills; each with agents/openai.yaml (Codex policy sidecar)
template/                      payload (DOT-LESS: agents/skills/ agents/hooks.json agents/hooks/ claude/ codex/ + CLAUDE.md AGENTS.md) + harness-manifest.txt
scripts/                       install-harness.sh doctor.sh build-template.sh check-sync.sh publish-plugin.sh smoke-codex.sh skill-catalog.py skill-layout.txt lib/ overrides/
publish-manifest.txt           what publish copies from the source harness, ownership, counts, neutrality audit
publish-info.txt               provenance stamp: plugin version, source commit, counts, upstream
test/                          Dockerfile run-tests.sh installer-b-test.sh update-merge-test.sh from-zero.sh
```

The payload dirs are stored **dot-less** so the source harness's own tools do not
scan `template/.claude` or `template/.agents` as project files; `install-harness.sh`
restores the dots.

## Maintaining the plugin (publish)

The source harness repo (the checkout that owns the canonical `.agents/skills`, with
the Claude view `skill-layout.txt` names) is the single source of truth; this plugin's
payload is a build artifact of it. After editing skills or hooks there:

```bash
bash scripts/publish-plugin.sh --check                 # dry run: gates + neutrality audit + what would change
bash scripts/publish-plugin.sh --bump patch [--smoke]  # publish: copy, regenerate, validate, bump, stamp
```

`publish-plugin.sh` reads [`publish-manifest.txt`](publish-manifest.txt) and, in order:
refuses dirty trees (`--allow-dirty` to override) and records the source commit; stages
`.agents/skills` as the payload `template/agents/skills` (Git-ignored files and the
workshop's `repo-owned` units, listed in its `.repo-context/harness-settings.txt`, stay
out; the plugin-owned `adopt/update/doctor` are protected); asserts the counts;
regenerates the router catalog and every `agents/openai.yaml` from each skill's
`disable-model-invocation` flag; checks every pointer against the install inventory
(the template's paths plus `install-harness.sh --list-stubs`); runs the
**provider-neutrality audit** (a shipped line naming a Claude-only tool, env var, or
`.claude/skills/…` path must be two-branched "Claude Code: … / Codex: …"); sweeps
project/machine strings and fails on any leak; rebuilds `template/` via
`build-template.sh`; parses all four manifests and runs `claude plugin validate`; bumps
the version in all four; stamps `publish-info.txt` (with the `upstream` adopted repos
record). `--smoke` then installs the plugin
into a throwaway `$HOME` with `codex` and asserts discovery
([`scripts/smoke-codex.sh`](scripts/smoke-codex.sh)). It never commits — you commit this
repo and bump the submodule pointer.

`build-template.sh` alone rebuilds the residue. It finds the source harness by a real
`.agents/skills` directory next to `.codex`, ships only Git-tracked `.claude`/`.codex`
files (plus the tracked `CLAUDE.md` and `AGENTS.md`, minus the blocks marked
`<!-- workshop-only -->` … `<!-- /workshop-only -->`, whose count it checks), and
refuses a selected file under a symlinked directory. It refuses uncommitted changes to
its tracked inputs, or an assume-unchanged / skip-worktree index flag on one, unless
`--allow-dirty`. The skill payload under `template/agents/skills` comes only from the
publisher's `--payload-list` (one `agents/skills/<path>` TAB `<sha256>` line per file,
checked file by file); without that option an existing `template/agents/skills` is
refused, never adopted. It fails unless `template/harness-manifest.txt` is a regular file
listing exactly the template's files with matching hashes
([`scripts/test-build-template.sh`](scripts/test-build-template.sh) runs it on a fixture
of the source's tracked files). `check-sync.sh` reports drift between
the two residue trees (intentional divergences in
[`scripts/sync-manifest.txt`](scripts/sync-manifest.txt); accepted state in
`scripts/sync-baseline.txt`).

## Testing

Isolated, no Claude Code account needed — see [`test/README.md`](test/README.md).

```bash
# Tier-1 suite in a clean image
docker build -f test/Dockerfile -t mvp-plugin-test . && docker run --rm mvp-plugin-test

# From-zero clean-room (no bd -> install -> green)
docker run --rm -v "$PWD:/opt/mvp-plugin:ro" -e PLUGIN_DIR=/opt/mvp-plugin \
  node:22-bookworm bash /opt/mvp-plugin/test/from-zero.sh

# On the host (uses your real bd/codex/claude)
PLUGIN_DIR=. bash test/run-tests.sh
```

Supported platforms: Linux and macOS (bash, rsync, symlinks). Windows is not supported.
