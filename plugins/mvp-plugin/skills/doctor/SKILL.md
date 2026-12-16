---
name: doctor
description: Verify the mvp-plugin harness in this repo — stamped files intact or edited, retired units, repo-owned collisions, the Claude view, routes.md Replaces drift, broken skill pointers, wiring, the bead mirror, hooks and Codex trust, beads, overlay filled, duplicate skill loading, update state.
disable-model-invocation: true
---

# doctor

Run the checks and report the result:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/doctor.sh"
```

(Codex: `<plugin-root>/scripts/doctor.sh`.)

The doctor is read-only: it writes nothing in the repo, runs none of the
repo's code (its Python starts isolated, ignoring an inherited `PYTHONPATH`,
with no bytecode) and reads nothing through a link below the repo (a linked
path, a linked `.gitmodules` included, is a FAIL naming it). Summarize the
PASS/WARN/FAIL/INCOMPLETE lines (INFO lines are context). For each WARN, FAIL or
INCOMPLETE give the one concrete fix — an install command, `adopt`, `update`,
adopt's overlay step to fill the overlay, a `chmod +x`, or the edit the line
names. Do not change anything unless the user asks.

Exit codes: 0 — every check ran and none failed; 1 — at least one FAIL; 2 — it
was run in the workshop that publishes the plugin, where it does not apply;
3 — no FAIL, but a required check could not run (no PyYAML for the skill
pointers or `Replaces` lines, a committed bead-mirror workflow that cannot be
compared, a missing wiring record, or a stamped file, hook settings file or
launcher that cannot be read); the closing `INCOMPLETE:` line names each one. A repo without the
mirror workflow is not incomplete.

Checks worth knowing about:

- **Records** — the installer's records live in `.repo-context/`; a linked
  `.repo-context` or record (manifest, wiring, retired or pending) fails, unread.
  Any legacy root `.harness-*.txt` (release 1.1 or earlier) fails, named: for
  each legacy root record that has no `.repo-context/` copy yet, run `update` to
  move it into `.repo-context/`; for a root copy that duplicates an existing
  `.repo-context/` record, merge any entries it alone holds and then delete the
  root copy.
- **Stamp** — an invalid row (not a relative path and a 64-hex digest) fails
  naming its line, and a stamp with no valid row fails; every file in
  `.repo-context/harness-manifest.txt` is hashed: a missing one fails, an edited one is listed (update keeps it), a unit tombstoned in
  `.repo-context/harness-retired.txt` is reported retired, and every `*.template-new`
  leftover under `.agents`, `.claude` and `.codex` is listed, also after a
  release retired its entry.
- **Hook settings and launchers** — the Claude `settings.json` and the Codex
  `hooks.json` must be strict JSON objects whose `hooks` is an object;
  a hook command with a machine-local path fails. Stamped launchers and the
  scripts a hook command runs must be executable, and an edited stamped
  launcher must still parse.
- **Repo-owned and the view** — a `repo-owned` unit in
  `.repo-context/harness-settings.txt` that is also a stamped unit fails, as
  does an unstamped skill declaring a stamped skill's `name:`, and so
  does a Claude view (`.claude/skills`) that differs from the plugin's
  `skill-layout.txt` or a dangling view link.
- **Routes** — for each `Replaces` line in the router's `routes.md`, as the
  pointer catalog parses and resolves it (fenced examples skipped, a skill named
  by its declared name, folder or entry point): a new unit that is not installed fails; an old unit no longer in the stamp is a
  stale mapping; an old unit whose stamp digest differs from the line's baseline
  has drifted upstream since the fork.
- **Skill pointers** — `skill-catalog.py --pointers-only` over `.agents/skills`;
  each broken caller is named `file:line` (a renamed or removed skill that a
  repo-owned unit still calls shows here). Needs PyYAML; without it the check
  is INCOMPLETE.
- **Wiring and mirror** — a malformed or unknown `.repo-context/harness-wiring.txt` row, or
  a settings file it names that is not valid JSON, fails naming it, and each
  entry is still present; a committed
  `.github/workflows/bead-reference-check.yml` must equal the plugin's mirror
  command's copy, compared only when the installed command is byte-identical to
  the plugin's (otherwise INCOMPLETE: run its `install-check` to compare); a failing, stale or held mirror is read from its local state
  (no network; a linked `bead-mirror/` or state file is a FAIL, not read).
- **DUPLICATE** — a skill-bearing plugin (< 0.3.0) enabled on a tool, or a
  `~/.claude/skills` name that shadows a repo skill, loads skills twice; this
  checks this machine only.
- **Codex hooks trust** — Codex runs repo hooks only after the user reviews
  and trusts them; an untrusted `hooks.json` is a WARN with the fix. Only
  approvals of the hooks the file holds now count; their hashes are not
  verified.
- **Delegation roster** — no committed `.delegation/roster.toml` is a WARN
  (write it with the user from the delegation skill's `roster.example.toml`,
  as adopt's roster step does); a roster, or its git-ignored
  `roster.local.toml` override, that the plugin's `models.py roster --shape`
  rejects (a credential, a bad `same_family_review`, a malformed row, a link,
  a directory or a file that is not UTF-8) is a FAIL
  naming the problem. A local override alone is not a roster (the WARN). Model
  lists are not checked here. A repository adopted with an older plugin keeps
  its older `.gitignore` block, which may not ignore `roster.local.toml`; the
  doctor does not check this. Before using an override, run `git check-ignore
  .delegation/roster.local.toml` and, if it is not ignored, add the line below
  the block, leaving the block as it is.
- **Residue version** — `.repo-context/harness-manifest.txt` vs the plugin's template
  manifest; behind means `update` is available.

## Returning a failure as a reproducer

When an adopted repository hits a harness bug or routing failure you want to
report back to the workshop, generate a sanitized, human-reviewable YAML
reproducer template on stdout (read-only; writes nothing and exports nothing
automatically):

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/doctor.sh" --reproducer
```

(Codex: `<plugin-root>/scripts/doctor.sh --reproducer`.)

It pre-fills the installed plugin version, OS/tool versions, and scrubbed
`FAIL`/`WARN`/`INCOMPLETE` lines (with local paths, remotes, and external link
targets redacted to `<REPO>`, `<HOME>`, `<REMOTE>`, and `<LINK_TARGET>`). Review
every line before handing it back manually (for example in an issue or PR on the
`upstream` repository listed in `.repo-context/harness-settings.txt`):

- Set `id` to `YYYY-MM-DD-<kebab-slug>` matching the reproducer folder name.
- Replace every `TODO:` placeholder (`runtime`, `request`, `observed`,
  `expected`, and `notes` — or omit `notes` if not needed).
- Choose `kind`: for `deterministic`, set `check` to a relative executable
  script inside the reproducer folder (e.g. `check.sh`); for `behavioral`, leave
  `check: null`.
- Remove any remaining project-specific names or secrets.
