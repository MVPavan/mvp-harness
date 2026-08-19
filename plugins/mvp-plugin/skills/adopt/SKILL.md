---
name: adopt
description: Lay the mvp-plugin harness residue into the current repository — rules, hooks, CLAUDE.md/AGENTS.md, the Codex residue, the project overlay skeleton, beads — then adapt the overlay to this repo. Skills themselves come from the installed plugin (user or project scope), not from this command.
disable-model-invocation: true
---

# adopt

Install the per-repo part of the harness into the current repository, then
adapt it. Skills and agents are **not** copied: they load from the installed
plugin on both tools (Claude Code: `/mvp-plugin:<skill>`; Codex: `$<skill>`).
This command lays down only what a plugin cannot carry.

## Steps

1. **Copy + initialise (deterministic).** Run:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/install-harness.sh" [--fork-skills] [--force-duplicate]
   ```

   (Codex: the plugin root is the directory this skill was loaded from, two
   levels up — `<plugin-root>/scripts/install-harness.sh`.)

   What it does, in order:
   - **Reports skill availability per tool** — `claude plugin list --json` /
     `codex plugin list --json`: *user-level vX* · *project-level* · *NOT
     installed (+ the install command)*. It does not install plugins for you.
   - Copies the residue: `.claude/rules`, `.claude/hooks` + `settings.json`
     wiring, `CLAUDE.md`, `AGENTS.md`, `.beads/beads.md`, and the Codex residue
     `.codex/{config.toml,hooks/,hooks.json,rules/default.rules,agents/*.toml}`.
     Anything the repo already owns is preserved via a three-way merge
     (base = last-installed hash in `.harness-manifest.txt`); a file changed
     both locally and upstream is kept and the new one lands beside it as
     `<file>.template-new`.
   - Creates the Codex view: `.codex/project -> ../.claude/project`,
     `.codex/rules/core -> ../../.claude/rules/core`,
     `.codex/rules/python -> ../../.claude/rules/python` (symlinks; never
     replaces a real directory the repo already has).
   - Drops the project-overlay skeletons under `.claude/project/`.
   - Initialises beads (`bd`) **first**, if absent, and points its sync at the
     repo's git origin; appends the harness block to `.gitignore`. Know that
     `bd init` itself makes one git commit (`.beads/` + `.gitignore`, plus any
     `CLAUDE.md`/`AGENTS.md`/`.claude/settings.json`/`.codex/*` that were
     already present but untracked — there is no flag to stop it). It does not
     edit CLAUDE.md/AGENTS.md, add skills, or change global config (adopt
     passes `--skip-agents`). It sets the repo's `core.hooksPath` to
     `.beads/hooks` (local git config), chaining any hooks the repo already had.
   - Writes `.agents/plugins/marketplace.json` (repo-discoverable Codex
     marketplace) and recommends the marketplace in `.claude/settings.json`
     (`extraKnownMarketplaces`) so teammates are prompted to install.
   - `--fork-skills` (rare, explicit): copies the plugin's skills into the
     repo (Claude Code: `.claude/skills/`; Codex: `.agents/skills/`) so it
     owns editable copies.
     **Refused while the plugin is enabled** on this machine — both copies
     would load and every skill would appear twice; pass `--force-duplicate`
     only if you know that and mean it.

   It is idempotent and never `git add`s (only `bd init`'s own commit, above).

2. **Adapt (judgement).** Use the **harness-adopt** skill to replace the
   overlay skeletons in `.claude/project/*` with facts derived from THIS repo
   and to append report-only automation recommendations. (`.codex/project` is
   the symlink — there is one overlay, not two.)

3. **Review.** Present `.claude/project/adoption-report.md` and stop. Do not
   commit or `git add` — let the user review first. Remind them to commit the
   whole residue including `.harness-manifest.txt` (the merge base for
   `update`): **teammates get hooks, rules, and the overlay only from that
   commit.** Skills are not in the repo — a teammate installs the plugin
   (Claude Code prompts from `extraKnownMarketplaces`; Codex reads
   `.agents/plugins/marketplace.json`), which works once the marketplace repo
   is reachable from their machine (the recommendation points at
   `MVPavan/mvp-harness` on GitHub).

If the installer warns that `bd` is missing, tell the user to run
`npm i -g @beads/bd`, then re-run this command.
