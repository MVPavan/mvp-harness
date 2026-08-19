---
name: doctor
description: Verify the mvp-plugin harness is correctly installed and wired in this repo — skills reachable on each tool, residue present, hooks executable and trusted, symlinks, beads, overlay filled, no duplicate skill copies, update state.
disable-model-invocation: true
---

# doctor

Run the wiring checks and report the result:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/doctor.sh"
```

(Codex: `<plugin-root>/scripts/doctor.sh`.)

Summarize the PASS/WARN/FAIL lines. For each WARN or FAIL give the one
concrete fix — an install command, `adopt`, `update`, the harness-adopt skill
to fill the overlay, or a `chmod +x`. Do not change anything unless the user
asks.

Checks worth knowing about:

- **Skill availability per tool** — reported from `claude plugin list --json`
  and `codex plugin list --json`; WARN if neither tool has the plugin, WARN if
  a tool has it **and** the repo also carries forked copies (Claude Code:
  `.claude/skills/`; Codex: `.agents/skills/`) — every skill loads twice.
- **Codex hooks trust** — Codex runs repo hooks only after the user reviews
  and trusts them; an untrusted `hooks.json` is a WARN with the fix.
- **Residue version** — `.harness-manifest.txt` vs the plugin's template
  manifest; behind means `update` is available.
