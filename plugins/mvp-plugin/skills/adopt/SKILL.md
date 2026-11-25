---
name: adopt
description: Lay the mvp-plugin harness into the current repository — the shipped skills in .agents/skills, hooks, CLAUDE.md/AGENTS.md, the Codex residue, the project overlay skeleton, beads — then fill the overlay from this repo.
disable-model-invocation: true
---

# adopt

Install the harness into the current repository, then adapt it. The shipped
skills land in the repo's `.agents/skills`, which both tools read (Claude Code
through its `.claude/skills` view). This plugin itself carries only `adopt`,
`update` and `doctor` (Claude Code: under the plugin's namespace; Codex:
`$adopt`, `$update`, `$doctor`).

## Steps

1. **Copy + initialise (deterministic).** Run:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/install-harness.sh"
   ```

   (Codex: the plugin root is the directory this skill was loaded from, two
   levels up — `<plugin-root>/scripts/install-harness.sh`.)

   What it does:
   - Reports whether the plugin is enabled per tool (`claude plugin list
     --json` / `codex plugin list --json`). It does not install plugins.
   - Copies the template: the skill payload into `.agents/skills`, the Claude
     hooks and `settings.json` wiring, `CLAUDE.md`, `AGENTS.md`, and the Codex
     residue (`config.toml`, hooks, `hooks.json`, `rules/default.rules`, agent
     files). Anything the repo already owns is preserved via a three-way merge
     (base = last-installed hash in `.harness-manifest.txt`); a file changed
     both locally and upstream is kept and the new one lands beside it as
     `<file>.template-new`.
   - Lays the project-overlay skeletons under `.repo-context/` where absent.
   - Initialises beads (`bd`) if absent and points its sync at the repo's git
     origin; appends the harness block to `.gitignore`. Know that `bd init`
     itself makes one git commit (`.beads/` + `.gitignore`, plus any
     `CLAUDE.md`/`AGENTS.md`/`.claude/settings.json`/`.codex/*` that were
     already present but untracked — there is no flag to stop it). It sets the
     repo's `core.hooksPath` to `.beads/hooks` (local git config), chaining any
     hooks the repo already had.
   - Writes `.agents/plugins/marketplace.json` (repo-discoverable Codex
     marketplace) and recommends the marketplace in `.claude/settings.json`
     (`extraKnownMarketplaces`) so teammates are prompted to install.

   It is idempotent and never `git add`s (only `bd init`'s own commit, above).

2. **Adapt (judgement).** Follow `references/fill-overlay.md` to replace the
   overlay skeletons in `.repo-context/` with facts derived from THIS repo and
   to append report-only automation recommendations.

3. **Review.** Present `.repo-context/adoption-report.md` and stop. Do not
   commit or `git add`; let the user review first. Remind them to commit the
   whole result including `.harness-manifest.txt` (the merge base for
   `update`): **teammates get the skills, hooks and the overlay only from that
   commit.** A teammate installs the plugin only for `adopt`, `update` and
   `doctor` (Claude Code prompts from `extraKnownMarketplaces`; Codex reads
   `.agents/plugins/marketplace.json`), which works once the marketplace repo
   is reachable from their machine (the recommendation points at
   `MVPavan/mvp-harness` on GitHub).

If the installer warns that `bd` is missing, tell the user to run
`npm i -g @beads/bd`, then re-run this command.
