---
name: to-roadmap
description: "Use when an approved multi-phase spec should become tracked work: its phases, stages with acceptance and their order, for a new workstream or extending one; tracker seeds them. A one-phase spec is to-plan, then tracker; the plan for one phase is to-plan; a person's request to plan the work is the plan playbook, which calls this."
---

# To roadmap

Split an approved multi-phase spec into phases and stages whose ready frontier
drives execution. One phase or several is decided from the spec and the owner's
evidence: several only where each has an independently checkable exit, and
dependent stages alone do not make several. Decide routine cases directly; ask only
on material ambiguity. A one-phase spec is not this skill's: `to-plan` plans it
and `tracker` records it.

## Gather

Read the governing spec and only the relevant project constraints and current
Beads state. If the spec is not `Status: approved` with recorded evidence, stop:
return it to `to-spec`'s approval gate (in the plan playbook, the "Spec written,
awaiting approval" reply). Do not decompose a draft.

## Decompose

Use `references/decompose.md` for each phase's roadmap content and the approval
gate; the workstream layout and seeding are `tracker`'s. Reuse an obvious named
workstream; ask when the choice is consequential or unclear. Split
into demoable phases with checkable exits, flat stages with acceptance, and real
dependency edges. Independent subsystems need separate ownership, not necessarily
separate specs or another interview.

## Slice

Order the stages by `mvp-mode/principles/sequence-verifiable-units.md`.

## Seed

No Beads write before the structure is approved; recorded approval counts. After
approval invoke `tracker` to seed or extend; nothing before. Write later phase
plans just in time, with `to-plan`, against the code those phases will
encounter.

This skill's output is tracked work, and the run ends there.
