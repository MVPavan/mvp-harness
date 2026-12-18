---
name: mvp-mode
description: Use at the start of every task to pick the playbook, principle or skill that fits, and whenever unsure which unit fits, when two seem to overlap, or when asked what skills exist. A skill the user or a playbook step already named is invoked directly.
---

# MVP mode

The index from a situation to the unit that handles it. It holds routing, and
the one rule for when to ask the owner (Attended or away, below), since a
project may have no `AGENTS.md`. Other policy is in `AGENTS.md`, which wins if
the two disagree.

## Kinds

- **`AGENTS.md`:** policy for every task, always loaded.
- **Router:** this skill; maps a situation to the unit to load.
- **Principle:** a judgement lens for a named situation; unordered rules, no output.
- **Skill:** one job with one deliverable.
- **Playbook:** ordered steps for one kind of request, with gates, ending in a reply contract.
- **Reference:** material that one branch of one unit loads when that branch runs.
- **Project document:** repository facts and conventions for particular work.

## Pick

- Run the playbook the user named, or else the one whose line below fits the
  task, and name it in your first message; if none fits, say so and work
  without one.
- Apply each principle whose situation holds.
- Choose the narrowest fitting skill or command. Work needs no unit beyond
  `AGENTS.md` only when it is a single lookup (Skills by situation, below) or
  a purely mechanical edit exempt from the router's review gate below (typos,
  formatting, comments, removing temporary diagnostics). Any edit that alters
  behaviour, structure, tests, config or instructions needs its playbook or
  the router's review gate, whatever its size.
- For a skill, use the lines below or the skills' own descriptions. When still
  unsure, or asked what exists, read `references/catalog.md`.
- Invoke a model-invocable skill through the platform's skill mechanism (the
  skill tool or slash name; on a runtime where that mechanism is opening the
  listed `SKILL.md`, do that), not as an ad hoc file read, so it survives
  compaction and its settings apply.
  Manual (slash-only) skills are the user's to start: suggest them.
- Read a playbook at `playbooks/<name>.md` and a principle at
  `principles/<name>.md`, both in this folder. A unit citing `principle-<name>`
  means `principles/<name>.md`. They are not skills: if a skill call for one
  is refused, read the file.
- At top level you orchestrate: talk with the user, scope, brief, integrate,
  verify primary evidence and commit. Briefs, tracker writes, integration and
  commits are your own work. Work locally only on:
  - trivial work: you know the exact target and edit; it touches no contract,
    schema, validator logic, concurrency or trust boundary; it needs little context;
    and its diff plus at most one existing focused check proves it. Widening
    scope, or a first fix that fails unexpectedly, ends it: delegate the rest;
  - live iteration with the user until decisions settle;
  - one deterministic script for a mechanical bulk edit.

  "Trivial" decides local versus delegated work only; it never skips a
  playbook's gates. Read what you need to scope and brief; send exploration to
  an explorer through `delegation` only when broad discovery would flood your
  context. Everything else goes through `delegation` to one implementer at a
  time owning the reproduce-fix-verify loop, with facts you already found put
  in the brief so it does not re-find them; fix small located review findings
  yourself.
  Run workers concurrently only on independent tracks (stable inputs, disjoint
  write scopes or isolated worktrees, independent acceptance).
  **The router's review gate:** each retained unit gets one fresh
  review from a model family other than every author's, yours included if you
  edited, unless the owner accepts one (`delegation`'s Roster), briefed with that
  unit's task, acceptance and diff, never the author's conclusion; one review
  covers several units only when its brief carries each unit's task and
  acceptance and it returns a disposition per unit. Before a unit is accepted,
  closed, called finished or landed, fix every blocking finding or answer it with
  evidence (a fix round may re-review only the fix delta); a non-blocking
  finding may be deferred as the review contract allows. A review that cannot
  run, or a blocking finding still open after that disposition, leaves the unit
  open: the playbook takes its stopped or verification-incomplete exit with the
  work kept. Only purely mechanical edits that alter no behaviour, structure,
  tests, config or instructions (typos, formatting, comments, removing temporary
  diagnostics) skip review; doing work locally or calling it trivial never
  waives it, and delegation neither triggers nor waives it; risk labels add
  depth only. By owner ruling, two playbook-owned handoffs may `land` before
  a local review closes without waiving review—the autopilot-full playbook's
  step-7 feature review stands in for its step-3 task beads' and step-6
  integration-repair commits, and the babysit playbook pushes a verified thread
  fix to the pull request's branch for that pull request's own reviewer (the
  shipping playbook still requires an independent verdict on the current tree
  before merge)—and generated tracker bookkeeping (`tracker` renders and Beads
  exports) handed off by the plan playbook or the implement playbook (workstream
  mode) is exempt from separate review.
  No roster entry for a needed role (and no inline model override or saved
  council seat supplying it): dispatch nothing for that role until the owner
  writes it (`delegation`'s Roster).
- Inside a delegated task, route to skills and principles only and never start
  a playbook: the parent runs it, and your brief is its step.
- When running as a dedicated Project Lead thread under a COS coordinator, read
  `references/lead-assignment-mode.md` for turn-grant, live-tracker, context-reset,
  and worktree boundaries.

## Attended or away

The one rule for when a session asks the owner; units point here.

- **Stated, never detected.** A session is attended by default, whatever the
  task's length. It is away (a playbook's "unattended") only when the request's
  own words say so: "overnight", "while I'm away", "off to bed", "unattended",
  "come back by yourself", or the like. Name the words you took. A later message
  from the user returns it to attended unless that message says they are still
  away; a timer, a command's notice or another agent's message does not. A run
  already set up as unattended keeps its isolation, limits and closeout.
- **Critical, in either mode:**
  - an irreversible or destructive act, publishing, deploying, an external
    message, scope expansion, or any other act needing authority not already
    granted by the request or a standing grant (and always the acts `AGENTS.md`
    reserves for the owner even under a standing grant);
  - ambiguity where a wrong guess could corrupt data, break a trust boundary or
    invalidate the whole goal;
  - a missing prerequisite, credential or roster entry without which the work
    cannot proceed safely.
- **Attended:** ask on a critical matter, and on a user-facing product, UX or
  preference choice that materially changes the result and that evidence or
  comparison does not settle. Decide routine details and evidence-settled
  engineering choices yourself, and continue independent work while you wait.
- **Away, not critical:** never stop to ask. Take the smallest reversible
  option, record the assumption in the run's trail or notes and in the reply,
  and keep going.
- **Away, critical:** neither guess nor act. Queue the question for the owner: a
  Beads task with `-l human` that the blocked work depends on when tracked and
  tracker writes are authorized, or the closing reply when untracked or tracker
  writes are unauthorized or unavailable. Continue safe work that does not
  depend on it; with none left, take the playbook's stopped or needs-authority
  exit.

A playbook's own gates and stopped exits hold in both modes.

## Running a playbook

- Copy its steps into the todo list first, before any task-specific todos.
  With no todo tool, write the numbered step list in your first message and
  mark each step done or `skip: <reason>` as you go.
- A step that will not run stays in the list as `skip: <reason>`. The reason
  is a skip condition the playbook itself states, or primary evidence already
  observed in this session that supplies the step's complete outcome (cite
  it). Gates, verification or rerun steps, required reviews, closeouts and
  reply contracts never take that second reason. Size or simplicity counts
  only where the playbook names it.
- Make each call a step names, and run that unit whole: never skip or
  override its core. Where the step names the behaviour, you may do it by
  hand instead, keeping all of it, with the proof in the reply; that is not
  a skip.
- Every exit, finished or stopped early, runs the playbook's closeout, then
  gives the reply its contract names for that exit. That reply opens with the
  playbook's name and lists each `skip:` step with its reason.
- The run ends at that reply; the next task picks again, except where a
  playbook's exit says to continue.

## Playbooks

One line per playbook: `` - `playbooks/<name>.md`: <the request it fits> ``.

- `playbooks/autonomous-run.md`: a request to keep working by yourself until a stated, checkable condition holds ("keep going until no call site uses the old API"); one metric from one command is hillclimb, a failing check or reported defect is bug-fix, a plan or roadmap to run is implement, settled beads handed over to build unattended to pull requests are autopilot-full, a recurring, scheduled loop across sessions is control-loop, and "stop for today" is pause-safely.
- `playbooks/autopilot-full.md`: a set of settled beads (a feature, several, or an epic's features) handed over to build unattended, each on its own branch through one review to a merge-ready pull request, never merging; settled work built while the person is present is implement, merging or landing pull requests is shipping, driving one checkable condition by repeated attempts is autonomous-run, and a recurring, scheduled loop that drives one measured property through one pull request per run is control-loop.
- `playbooks/babysit.md`: open pull requests (one or a stack) to watch until merge-ready, their review threads to answer, or a check on whether they are green ("babysit this", "get it green"); it never merges: a request to merge, land or ship them is shipping.
- `playbooks/bug-fix.md`: a reported defect, failing check or flaky test to fix with proof.
- `playbooks/eval.md`: an instruction or routing variant to try on fresh Claude Code sessions and judge from what they did, not a reference capability to weigh for adoption.
- `playbooks/feature.md`: new behaviour to design and build, with no settled plan to execute; a build whose units or questions are unsettled goes to plan first, as does settled work that needs a plan written.
- `playbooks/figure-it-out.md`: a request to work out and carry through yourself, while the person is present, an ambitious multi-part change or long migration that no narrower playbook fits: design its steps, then run them; stated unattended work (overnight, while away) is autonomous-run when one checkable condition ends it, otherwise plan, then autopilot-full once the beads are settled and handed over; getting work ready without building it is plan, settled work to build is implement, and driving one checkable condition by repeated attempts is autonomous-run.
- `playbooks/hillclimb.md`: sustained improvement of one measurable metric from one repeatable command against a stop predicate, attended, or unattended when the request says so (overnight, while away), with no settled plan to execute; one fix is perf-issue, a plan to run is implement, a variant judged on fresh sessions is eval, and a recurring, scheduled loop across sessions, one pull request per run, is control-loop.
- `playbooks/implement.md`: settled work to build (a request to run or build from a named plan, phase, bead or spec counts as settled unless it says otherwise): a bead with acceptance, a standalone plan, a roadmap phase, all remaining phases, or a spec whose tickets are in Beads with blocking edges; work with no settled plan is feature, refactoring or bug-fix, settled beads handed over to build unattended to pull requests are autopilot-full, planning it is plan, and resuming another session's work starts at session-pickup.
- `playbooks/investigation.md`: a question about how anything in this project works (code, documents, decisions, configuration, tracker records), why it is the way it is, what was decided about it, or which design to pick once its scope and criteria are settled, answered from its source and history; a single lookup needs no playbook and why something is slow with no fix asked is `performance-optimization` (Skills by situation, below); a choice whose scope or criteria are still open is settle-open-questions; not a failure, a measurement or a captured artifact.
- `playbooks/pause-safely.md`: an explicit request to stop now so a later session can resume ("stop for today", "save this for later"); "keep going" is no pause, finished work to commit is land, and an idea to keep is a deferred bead.
- `playbooks/perf-issue.md`: a measured or reported slowness or resource cost to fix once against a target, with no settled plan; a failure or a regression whose cause is unknown is bug-fix, and repeated climbing of one metric is hillclimb.
- `playbooks/plan.md`: a request to get work ready to build without building it: plan a change or feature, settle its open questions first, split an approved spec into phases, or plan one phase, one change or a batch of units, ending in approved, tracked planning documents; a request for only a spec is to-spec and for only decisions is settle-open-questions, settled tracked work to run is implement, and a build that needs no plan is feature.
- `playbooks/refactoring.md`: a focused structure change that must keep behaviour unchanged, with no settled plan to execute, including a focused redesign of internals; changed behaviour is a feature; staged work across many modules goes to plan first, whether or not its units are settled.
- `playbooks/runtime-forensics.md`: a process running now (spinning, leaking, stuck) to diagnose from a live capture, with no fix wanted; an artifact captured earlier is trace-forensics.
- `playbooks/session-pickup.md`: a request to resume work a prior session or agent left, where this conversation does not hold its state ("where were we", "pick up cr-abc"); a "continue" that it does hold just goes on, and a settled plan to run is implement.
- `playbooks/shipping.md`: open pull requests (one or a stack) to merge, land or ship, each verified by a reviewer that did not write it; getting them merge-ready is babysit, and committing working-tree changes is `land`.
- `playbooks/trace-forensics.md`: an artifact captured earlier (trace, profile, heap dump, core) to explain, with no fix wanted and nothing new to measure.
- `playbooks/visual-parity.md`: a user-interface migration whose components must look the same afterwards, proven by image diff against a baseline; a UI idea to try out is `prototype`, and a structure change with nothing visible at stake is refactoring.
- `playbooks/worktree-cleanup.md`: stale Git worktrees to audit and prune.

## Principles

One line per principle: `` - `principles/<name>.md`: <the situation it applies in> ``.

- `principles/attack-the-premise.md`: two or more fixes resting on one belief have failed the same gate (test, review, eval).
- `principles/boundary-discipline.md`: wiring validation, error handling or a framework adapter.
- `principles/exhaust-the-design-space.md`: a decision with no precedent in this project, of any kind.
- `principles/experience-first.md`: a product, UX or feature-scope tradeoff.
- `principles/explain-the-number.md`: before measuring, or before trusting, reporting or acting on a measured number (performance or eval).
- `principles/fix-root-causes.md`: diagnosing or fixing a failure.
- `principles/make-operations-idempotent.md`: designing a command, lifecycle step or loop that may crash, restart or retry.
- `principles/migrate-without-shims.md`: replacing an internal API no external user depends on, as part of a simplification in a project that can absorb a coordinated break; or running a planned rewrite or migration with declared phase boundaries.
- `principles/minimize-reader-load.md`: reviewing or shaping code that is hard to trace.
- `principles/model-the-domain.md`: writing stateful logic, a growing if/else chain, or a shape assumption repeated across files.
- `principles/no-comments.md`: writing, keeping or deleting a code comment, or judging one in a review.
- `principles/redesign-from-first-principles.md`: integrating a new requirement the existing design visibly cannot hold.
- `principles/separate-before-serializing-shared-state.md`: concurrent actors (processes, agents, workers) in code or tooling being designed might write the same file, branch, key or object.
- `principles/sequence-verifiable-units.md`: multi-step work (a sweep, a migration, a run of similar edits), splitting work into units or tickets, or stacking commits.
- `principles/subtract-before-you-add.md`: sequencing an addition, refactor or rewrite.
- `principles/test-behavior-not-implementation.md`: writing, changing or keeping any test.
- `principles/type-system-discipline.md`: designing types or a function signature in a typed language.

## Skills by situation

Only where a description alone would miss or collide.

| Situation | Route |
|---|---|
| A single lookup: one named file or symbol, answered from its current text in one pass | Answer from the source, and mark any reason the code or a comment does not state as unverified; a reason that needs history, or an answer drawn from several files, is investigation. An external codebase: answer a quick question from its source; a durable report is `/codebase-research`, which the person starts |
| A critical look at a file, diff or document ("anything wrong with it?") | `review`; merging an open pull request is shipping |
| Why something is slow, with no fix asked | `performance-optimization`, to locate the cost; a fix is perf-issue |
| Open scope ("what should we even build?") | `settle-open-questions`; planning the build is plan |
| Commit what's done | `land`, which returns a commit plan for verified work when no commit is authorised; to commit verified work and stop for the rest, `land` first, then pause-safely (while work is still running, pause-safely's safe stop comes before any commit) |
| Interview that should also record terms and decisions | `/grill-with-docs`, only when asked; otherwise `grilling` |
| Decisions that depend on each other across sessions | `/wayfinder` |
| Survey an area for architecture improvements | `/improve-codebase-architecture` |
| Untriaged beads need decisions | `/triage`; routine tracking follows `AGENTS.md` |
| A picture of the current topic, inline | `/show-me` when asked; an ordinary table needs nothing |
| Several candidates of one artifact, then the best picked and grafted, when a person asks | `model-council`, pick-and-graft branch; two options to weigh is `codebase-design`, and two to try is `prototype` |
| A recurring, scheduled loop to set up that drives one measured property of a codebase toward a target through one small pull request per run, across sessions | `control-loop`; one condition driven within a session is the autonomous-run playbook, one metric climbed in a session is hillclimb, and settled beads built unattended to pull requests are autopilot-full |
| A rerunnable tool would materially cut repeated work (bulk or repeated edits, a migration) or supply proof a reviewer needs that no existing check gives | `build-a-lever` |
| An interaction or architecture with no precedent in the codebase, or a product decision whose experience depends on feel | `prototype`, competing-variants branch |
| No scripted way to launch and drive the real app for proof | `/create-verification-skill` (the person starts it) |
| A project's verify skill may have drifted from its app, or the person asks to audit it | `/maintain-verification-skill` (the person starts it) |
| A flow, protocol or race to check across every ordering and draw, or a TLA+ result to read | `statechart` |
| A high-harm promise that tests rarely reach needs a formal check kept as a project skill | `/create-formal-verification-skill` (the person starts it) |
| A project's formal check may no longer describe its code after changes made without it | `/maintain-formal-verification-skill` (the person starts it) |

## This repository's routes

If `routes.md` exists in this folder, read it too: its route lines use the formats above, and a `Replaces <old> with <new>` line means wherever any unit, router line or citation names `<old>` (a skill, a playbook path or a principle), use `<new>`.
