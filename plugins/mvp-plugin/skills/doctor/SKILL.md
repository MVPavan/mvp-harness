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

The doctor is read-only: it writes nothing in the repo. Summarize the
PASS/WARN/FAIL lines (INFO lines are context). For each WARN or FAIL give the
one concrete fix — an install command, `adopt`, `update`, adopt's overlay step
to fill the overlay, a `chmod +x`, or the edit the line names. Do not change
anything unless the user asks. Exit 1 means at least one FAIL; exit 2 means
it was run in the workshop that publishes the plugin, where it does not apply.

Checks worth knowing about:

- **Stamp** — every file in `.harness-manifest.txt` is hashed: a missing one
  fails, an edited one is listed (update keeps it), a unit tombstoned in
  `.harness-retired.txt` is reported retired, and a `<file>.template-new`
  leftover is listed.
- **Repo-owned and the view** — a `repo-owned` unit in
  `.repo-context/harness-settings.txt` that is also a stamped unit fails, and so
  does a Claude view (`.claude/skills`) that differs from the plugin's
  `skill-layout.txt` or a dangling view link.
- **Routes** — for each `Replaces` line in the router's `routes.md`:
  a new unit that is not installed fails; an old unit no longer in the stamp is a
  stale mapping; an old unit whose stamp digest differs from the line's baseline
  has drifted upstream since the fork.
- **Skill pointers** — `skill-catalog.py --pointers-only` over `.agents/skills`;
  each broken caller is named `file:line` (a renamed or removed skill that a
  repo-owned unit still calls shows here). Needs PyYAML; without it the check
  says it did not run.
- **Wiring and mirror** — each `.harness-wiring.txt` entry is still present; a
  committed `.github/workflows/bead-reference-check.yml` must equal the mirror
  command's copy; a failing, stale or held mirror is read from its local state
  (no network).
- **DUPLICATE** — a skill-bearing plugin (< 0.3.0) enabled on a tool, or a
  `~/.claude/skills` name that shadows a repo skill, loads skills twice; this
  checks this machine only.
- **Codex hooks trust** — Codex runs repo hooks only after the user reviews
  and trusts them; an untrusted `hooks.json` is a WARN with the fix.
- **Residue version** — `.harness-manifest.txt` vs the plugin's template
  manifest; behind means `update` is available.
