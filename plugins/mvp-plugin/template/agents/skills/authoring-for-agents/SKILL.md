---
name: authoring-for-agents
description: Use when writing or changing the text of agent instructions (AGENTS.md, a skill, playbook or principle, or its description). Skip spelling or formatting fixes unless the project's routing sends them here; adding, placing, merging or retiring a unit where a project has a curation playbook follows that playbook, and prose a person reads is unslop.
---

# Authoring for Agents

Write instructions for a named failure, a task-specific contract, or a repository
fact the agent cannot infer reliably. Remove generic advice that adds no behavior.

## Choose the surface

| Need | Owner |
|---|---|
| Policy needed on every task | AGENTS.md |
| Convention needed for particular work | Project document with a conditional AGENTS.md pointer |
| Repeated specialist workflow | Skill |
| Explicit human entrypoint | Manual skill or thin alias |
| Substantial material used by one branch | Conditional reference |
| Deterministic enforcement | A hook, check or script: propose a new one before writing a prose rule, and build it where authorized |
| A fact about this repository (paths, commands, conventions) | An overlay file under `.repo-context/`, never an edit to a shipped unit |
| A repository-specific variant of a shipped unit | A repo-owned unit with its own name whose description says to use it instead of the shipped one, recorded in `mvp-mode/routes.md` as `` - Replaces `<old>` with `<new>` (baseline <sha256>) ``, the baseline being the old unit's digest when it was copied |
| A new job no shipped unit covers | A repo-owned unit with a name no shipped unit uses |
| A change useful beyond this repository | A pull request to the `upstream` in `.repo-context/harness-settings.txt`, written without this repository's specifics and aimed at that harness's root skills, never its plugin folder; open it only on the owner's word |

Once a check enforces a rule, replace any instruction that restated the rule
with a pointer to the check.

Fix a repeated mistake at the highest level that works: structure
(`codebase-design`), then types, then a check or lint, then a test, and prose only
for a judgement call. A check's failure message points to what to use instead: a
named file, type or function. Where the pattern is already common, fail only on a
change that adds more of it. Show a new check failing on a real past mistake when
one exists; otherwise on a planted violation, and say which.

Search for an existing owner before adding another. Split a workflow into its own
model-invoked skill only when it has a distinct trigger or another skill must
reach it; each description costs discovery context. Keep shared semantics
provider-neutral; runtime configuration owns models, effort, permissions and
integration mechanics. Preserve scope restrictions on which files may change.

## Write

- Put the activation boundary first: positive cases and the nearest misleading
  case to skip. A description should select the skill, not duplicate its steps or restate what
  its body says it is.
- Inline the common contract; link substantial optional material at the branch
  that needs it. Moving text behind an unconditional read does not save context.
  Keep conditional references as plain paths, not automatic imports.
- State outputs, material invariants, authority boundaries and stop conditions.
  Use exact recipes for fragile operations and judgment for routine choices.
- Prefer one effective instruction over repeated prohibitions or ritual steps.
  Treat wording techniques as hypotheses to evaluate, not psychological laws.
- A step that calls another unit for one behaviour names the behaviour too.
- Say what to do when a tool, reviewer or reply a step needs may be absent.
- A gate says what happens when inherited state is false.
- A "small" or "single" exemption says how to tell, and size waives a step only
  where the unit names that skip.

For structure, precision and what to cut, including an agent that ends a step
early because later steps are in view, consult `references/writing-principles.md`; for skill
metadata, aliases and sidecars, consult `references/skill-anatomy.md`.

## Verify

Inspect the diff for lost contracts and conflicting callers. For descriptions or
routing changes, check a positive case and a nearby trivial/negative case through
the actual discovery surface when available. Scale fresh-context and pressure
trials to behavioral risk; methods are in `references/testing-docs.md`.

Structural checks establish packaging, not model behavior. Report unavailable
behavioral checks as a limit; do not manufacture evidence or bypass runtime
restrictions to run them. Revise the smallest instruction implicated by a failed
case, then recheck that case and its affected neighbors. When a needed target is
reached unreliably, sharpen its pointer's wording first; inline it only if a
recheck still misses it. When a lesson recurs
but needs judgement, so no check can decide it, revise the instruction it
implicates and add one example of the failure; do not repeat or emphasise the
rule.
