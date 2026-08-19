---
name: update
description: Re-sync the mvp-plugin harness residue (rules, hooks, CLAUDE.md/AGENTS.md, Codex residue) into this repo from the plugin's current template, without touching the filled project overlay. Skills update through the plugin itself, not through this command.
disable-model-invocation: true
---

# update

Refresh the residue from the plugin's current `template/`:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/install-harness.sh"
```

(Codex: `<plugin-root>/scripts/install-harness.sh`.)

This is the same deterministic installer `adopt` uses: identical files are
skipped, core files you have not edited are updated in place (review with
`git status` / `git diff`), locally edited files are kept (a changed upstream
version lands beside them as `<file>.template-new`), the project overlay is
never touched, and nothing is `git add`ed.

**Skills and agents are not part of this.** They live in the installed plugin:
update them with `/plugin update mvp-plugin` (Claude Code) or
`codex plugin marketplace upgrade` then restart the session (Codex).

It does **not** re-run the overlay adaptation — run `adopt` (then the
harness-adopt skill) if repo facts also need refreshing.
