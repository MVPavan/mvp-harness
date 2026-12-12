---
name: check-invariants
description: "Use for /check-invariants to run the commands listed in `.repo-context/invariants.md` and report pass or fail for each; the full gate for a change is `.repo-context/verification.md`."
disable-model-invocation: true
---

# Check Invariants

Read `.repo-context/invariants.md`; if it is missing, say so and stop (the
plugin's adopt skill writes it). Run each listed check.

## Rules

- Only run invariants with explicit commands.
- A checkable invariant with no listed command is reported as "no command
  listed", neither run nor counted as passing.
- Report pass or fail for each command you ran, and the applicable skip reason
  for each unrun invariant.
- If an invariant is aspirational rather than mechanically checkable, say so and skip it.
- Use repo-relative paths only when presenting results.
