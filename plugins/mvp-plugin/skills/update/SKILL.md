---
name: update
description: Re-sync the mvp-plugin harness (the shipped skills in .agents/skills, hooks, CLAUDE.md/AGENTS.md, Codex residue) into this repo from the plugin's current template, without touching the filled project overlay or local edits.
disable-model-invocation: true
---

# update

Refresh the repository from the plugin's current `template/`:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/install-harness.sh" --update
```

(Codex: `<plugin-root>/scripts/install-harness.sh --update`.)

This is the same deterministic installer `adopt` uses: identical files are
skipped, shipped files you have not edited are updated in place (review with
`git status` / `git diff`), locally edited files are kept (a changed upstream
version lands beside them as `<file>.template-new`), the project overlay is
never touched, and nothing is `git add`ed. `--update` never runs `bd init`, so
update makes no commit; if beads is not initialised yet, review and commit the
update's changes, then run `adopt`.

The installer's records live in `.repo-context/` (`harness-manifest.txt`,
`harness-wiring.txt`, `harness-retired.txt`). A repository adopted by release
1.1 or earlier keeps them in the root as `.harness-*.txt`: update moves each one
into `.repo-context/` with its content unchanged; commit the move. It refuses,
changing nothing, when a root copy and a `.repo-context/` copy of one record
both exist (keep one, merging any entries only it holds) or `.repo-context` is
a link.

The shipped skills come with the template, so this updates them too. Get a newer
template first by updating the plugin itself: Claude Code, the plugin manager's
update for `mvp-plugin`; Codex, `codex plugin marketplace upgrade`, then restart
the session.

It does **not** re-run the overlay adaptation; run `adopt` (its
`references/fill-overlay.md` step) if repo facts also need refreshing.

## Several repositories at once

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/install-harness.sh" --update --all <repo> <repo>...
```

Updates each repository in turn and prints one table (repo, new, updated, kept,
conflicts, retired, status), with each repo's log in a temporary file. It exits
non-zero when any update failed; the others still run.

## Making a shipped unit the repository's own

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/install-harness.sh" fork <unit> as <new>
```

`<unit>` is a shipped skill, playbook or principle, by its name (`grilling`,
`bug-fix`) or its router path; `<new>` is a new kebab-case name. It refuses,
changing nothing, when `<new>` is taken anywhere: an `.agents/skills` entry (the repository's own included, ignoring case), the
stamp, the plugin's payload, `.repo-context/harness-retired.txt`, a `repo-owned` entry, a
`routes.md` mapping, or for a skill `~/.claude/skills` on this machine. Otherwise
it copies the unit with your edits (and a playbook's `<unit>/` folder, its own
`<unit>/` references renamed), renames a skill's `name` and prefixes its
description "Use instead of `<unit>` in this repository.", checks that the copy
differs from the original only by those rewrites, then tombstones and deletes the
original and records `repo-owned <new>` and a `Replaces` line (with the
original's stamp digest as its baseline) in `mvp-mode/routes.md`. Later updates
never lay the original again. Review and commit the result.

## Removing the harness

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/install-harness.sh" --remove
```

Deletes the stamped files you never edited, removes from `.claude/settings.json`
(and the Codex hooks file, when you edited it) only the entries the installer
recorded and you left unchanged, and deletes `.repo-context/harness-manifest.txt`
and `.repo-context/harness-wiring.txt` last. It keeps and reports edited files and entries, every
harness hook a remaining settings entry still names, however it reaches it
(with `bead-mirror.py` for the mirror launchers), every unit declared
`repo-owned`, the Claude view while skills remain in `.agents/skills`, and never
touches the rest of `.repo-context/` (`harness-retired.txt` and
`harness-settings.txt` included), `routes.md` or beads. It
refuses, changing nothing, in the workshop or when a recorded path lies behind a
link.
