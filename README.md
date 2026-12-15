# mvp-harness

A plugin **marketplace** bundling PavanMV's agent-harness plugins — one catalog,
installable from both **Claude Code** and **Codex**.

## Plugins

| Plugin | What it does | Tools |
| --- | --- | --- |
| [`mvp-plugin`](plugins/mvp-plugin/) | One curated agent-coding harness: 62 skills (brainstorming, planning, execution, code review, debugging, TDD, research, security, …) that `adopt` lays into a repository's `.agents/skills`, which both tools read. The plugin's own `skills/` holds `adopt`, `update` and `doctor`. `adopt` lays the skills and the per-repo residue (hooks, `CLAUDE.md`/`AGENTS.md`, project overlay, beads); `update` re-syncs it non-destructively; `doctor` verifies the wiring. | Claude Code + Codex |
| [`code-intel`](plugins/code-intel/) | Graph-first code intelligence: serena & CBM MCP servers + ast-grep. Query the symbol graph before reading files to cut tokens on large repos. | Claude Code |

Versions live in [`.claude-plugin/marketplace.json`](.claude-plugin/marketplace.json)
(Claude Code catalog) and [`.agents/plugins/marketplace.json`](.agents/plugins/marketplace.json)
(Codex catalog); each plugin's README is its full doc.

## Install

Register the marketplace once, then install by `name@marketplace`. Adding the
marketplace only makes plugins discoverable; it does not install anything.

**Claude Code**

```text
/plugin marketplace add MVPavan/mvp-harness      # or a local clone path
/plugin install mvp-plugin@mvp-harness           # user scope (everywhere) or project scope (this repo; teammates prompted)
/plugin install code-intel@mvp-harness
```

**Codex** (CLI ≥ 0.122; user-level only)

```bash
codex plugin marketplace add MVPavan/mvp-harness
codex plugin add mvp-plugin@mvp-harness          # start a new session afterwards
```

## Use (mvp-plugin quickstart)

```text
1. Install the plugin (above) — its adopt, update and doctor skills are now
   available in every repo (user scope) or in that repo (project scope).
2. In a repo you want wired up:
     /mvp-plugin:adopt        ($adopt)       # lay the skills into .agents/skills, hooks, CLAUDE.md/AGENTS.md, overlay, beads
   The adopted skills then answer as /<skill> (Claude Code) or $<skill> (Codex).
3. Verify:
     /mvp-plugin:doctor       ($doctor)      # PASS/WARN/FAIL per check, with the fix
4. Commit the residue — that is how teammates get it; they install the plugin
   themselves (Claude Code prompts via extraKnownMarketplaces; Codex teammates
   find the marketplace in the repo's .agents/plugins/marketplace.json and run
   the two install commands once).
```

Details — scopes, `update`, the residue model, publish workflow,
tests: [`plugins/mvp-plugin/README.md`](plugins/mvp-plugin/README.md).

## Layout

```
mvp-harness/
├── .claude-plugin/marketplace.json      # Claude Code catalog: both plugins
├── .agents/plugins/marketplace.json     # Codex catalog: mvp-plugin
└── plugins/
    ├── mvp-plugin/                      # .claude-plugin/ + .codex-plugin/ manifests, skills/ (adopt, update, doctor), template/ (what adopt lays)
    └── code-intel/                      # .claude-plugin/plugin.json
```

Each plugin is referenced in-tree: `"source": "./plugins/<name>"` in the Claude
Code catalog; `{"source": "local", "path": "./plugins/mvp-plugin"}` in the Codex
catalog.

## Issues & Contributing

All issues, feature requests, and skill/playbook/`AGENTS.md` pull requests are
tracked in **[`MVPavan/coding-ritual`](https://github.com/MVPavan/coding-ritual)**
(the source workshop that publishes `mvp-plugin`).

- **Never edit `plugins/mvp-plugin/template/` directly** — it is generated build
  output overwritten on each publish from `coding-ritual`.
- **Direct PRs here** are only for this repo's own plugin scripts
  (`plugins/mvp-plugin/scripts/`), plugin-owned skills (`adopt`, `update`,
  `doctor`), or `plugins/code-intel/`. Open the issue in `coding-ritual` first
  when discussing larger changes.
