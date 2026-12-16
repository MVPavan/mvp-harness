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
   - Refuses, before writing anything, in the repository that publishes the
     plugin (it holds `mvp-harness` or the plugin's `publish-manifest.txt`), and
     when a skill name is in both a real `.claude/skills` and `.agents/skills`, or
     in either and the incoming payload. Its message lists the clashes; keep one
     copy of each, then re-run.
   - Moves each other skill of a real `.claude/skills` folder into `.agents/skills`
     and lists it `repo-owned` in `.repo-context/harness-settings.txt`, then makes
     `.claude/skills` the Claude view of `.agents/skills`. A file of an older
     install's Claude-side project overlay moves to `.repo-context/` where that
     name is free; the Codex links that older install made are removed.
   - Reports whether the plugin is enabled per tool (`claude plugin list
     --json` / `codex plugin list --json`). It does not install plugins.
   - Copies the template: the skill payload into `.agents/skills`, the Claude
     hooks and `settings.json` wiring, `CLAUDE.md`, `AGENTS.md`, and the Codex
     residue (`config.toml`, hooks, `hooks.json`, `rules/default.rules`). A unit
     listed in `.repo-context/harness-retired.txt` is never laid again. Anything the repo
     already owns is preserved via a three-way merge (base = last-installed
     hash in `.repo-context/harness-manifest.txt`); a file changed both locally and upstream
     is kept and the new one lands beside it as `<file>.template-new`.
     The installer keeps its records in `.repo-context/`; a repository adopted
     by release 1.1 or earlier has them in the root as `.harness-*.txt`, and
     the installer moves each one into `.repo-context/` (it refuses, changing
     nothing, when a root copy and a `.repo-context/` copy of one record both
     exist, or when `.repo-context` is a link).
   - Lays, where absent: the project-overlay skeletons, `GLOSSARY.md`,
     `coding-style.md` and `harness-settings.txt` (with `upstream`) under
     `.repo-context/`, and the router's `routes.md` in the `mvp-mode` skill
     folder.
   - Initialises beads (`bd`) if absent and points its sync at the repo's git
     origin; appends the harness block to `.gitignore`. Know that `bd init`
     itself makes one git commit (`.beads/` + `.gitignore`), so it runs only on
     a clean working tree: with uncommitted changes the installer skips it and
     says to commit them and re-run adopt. It sets the
     repo's `core.hooksPath` to `.beads/hooks` (local git config), chaining any
     hooks the repo already had.
   - Writes `.agents/plugins/marketplace.json` (repo-discoverable Codex
     marketplace) and recommends the marketplace in `.claude/settings.json`
     (`extraKnownMarketplaces`) so teammates are prompted to install. The links,
     the marketplace file and the `.gitignore` block it creates are recorded in
     `.repo-context/harness-wiring.txt`, as is each hook entry and key it adds to either
     tool's settings file (`settings-hook`, `settings-key` rows). A recorded
     entry the repo later removes stays removed: reruns do not add it back.

   It is idempotent and never `git add`s (only `bd init`'s own commit, above).

2. **Adapt (judgement).** Follow `references/fill-overlay.md` to replace the
   overlay skeletons in `.repo-context/` with facts derived from THIS repo and
   to append report-only automation recommendations.

3. **Roster (with the user).** Delegated work does not start without
   `.delegation/roster.toml`. When it is absent, write it with the user from
   the `delegation` skill's `roster.example.toml`: ask which vendor, model and
   settings each role uses, never choosing one yourself. Before asking, list
   what each vendor offers as its own `vendors/<vendor>/dispatch.md` in that
   skill says: Codex CLI, run `models.py refresh codex-cli` first, then
   `models.py list codex-cli`; Claude CLI, `models.py list claude-cli` (its
   reviewed seed); T3 Code, its live catalog (`orchestrator_capabilities`).
   Add `same_family_review = "accepted"` only on the user's word, as that
   skill's Review eligibility says. Check the roster with `models.py roster`.
   It is committed with the repository and never holds credentials (keys,
   tokens, secrets, private endpoints); a per-machine
   `.delegation/roster.local.toml` replaces it whole and must stay untracked.
   A repository adopted with an older plugin keeps its older `.gitignore`
   block, which may not ignore that file: before using an override, check
   with `git check-ignore .delegation/roster.local.toml` and, if it is not
   ignored, add the line below the block, leaving the block as it is. If the
   user defers, say that delegated work stays stopped until the roster exists.

4. **Review.** Present `.repo-context/adoption-report.md` and stop. Do not
   commit or `git add`; let the user review first. Remind them to commit the
   whole result including `.repo-context/harness-manifest.txt` (the merge base
   for `update`) and `.repo-context/harness-wiring.txt`: **teammates get the skills, hooks and
   the overlay only from that commit.** A teammate installs the plugin only for `adopt`, `update` and
   `doctor` (Claude Code prompts from `extraKnownMarketplaces`; Codex reads
   `.agents/plugins/marketplace.json`), which works once the marketplace repo
   is reachable from their machine (the recommendation points at
   `MVPavan/mvp-harness` on GitHub).

If the installer warns that `bd` is missing, tell the user to run
`npm i -g @beads/bd`, then re-run this command.

If adoption or later harness use hits a failure worth reporting back to the
workshop, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/doctor.sh" --reproducer`
(Codex: `<plugin-root>/scripts/doctor.sh --reproducer`) to print a sanitized
YAML reproducer template for human review — nothing is exported automatically.
