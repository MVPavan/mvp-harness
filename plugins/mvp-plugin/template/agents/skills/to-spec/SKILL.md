---
name: to-spec
description: Use when decisions already settled should be written up as a durable spec for planning or another session. Skip choices still open or being compared, which are settle-open-questions; a spec as one step of planning work to build is the plan playbook, which calls this.
---

# To spec

Write decisions already reached into a durable spec that a later reader can act on.

## Gather

Take the decisions from the conversation, the documents it names or the tracker
record, and write them down without reopening them. A material choice that is
still open goes back to `settle-open-questions`; do not settle it inside the spec. From a
decision record, take its `decided`, `established` and `routine` rows; its
`proposed` and `open` rows are still open and go back to `settle-open-questions`.
Read only the code, docs and constraints the spec has to describe.

## Write

Use `references/spec-template.md`; the default path is
`docs/specs/YYYY-MM-DD-<topic>.md`. Record the sources, assumptions and excluded
alternatives the next reader needs. An existing spec is revised only when the
owner or the caller names it; keep its history visible, set `Status: draft` again
if direction or scope changes, and never resolve an open choice by editing the spec.

## Approve

A new spec is `Status: draft`. Set `Status: approved` only when actual
authorization covers its direction and scope, and record that evidence. Once the
other prerequisites hold, a clear yes in context approves the concrete draft.
When it is unclear which draft or direction was accepted, ask the owner to
choose between the concrete options. Resolve each
blocking question, or move it explicitly to Out of Scope, before approval. Check
consistency, scope and verifiability; a spec with material risk gets a critic
review (review skill) before approval; if none can run (as `delegation` says),
name the gap and leave approval to the owner. Report a direction still unresolved
as a blocker to whoever asked for the spec.

## End

This skill's output is a spec, and the run ends there; a request for a spec alone
does not authorize code changes. At top level, work that goes on to a roadmap or
plan returns to `mvp-mode`; in a delegated task, report that route.
