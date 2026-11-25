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

The shipped skills come with the template, so this updates them too. Get a newer
template first by updating the plugin itself: Claude Code, the plugin manager's
update for `mvp-plugin`; Codex, `codex plugin marketplace upgrade`, then restart
the session.

It does **not** re-run the overlay adaptation; run `adopt` (its
`references/fill-overlay.md` step) if repo facts also need refreshing.
