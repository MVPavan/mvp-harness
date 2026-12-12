# Implement

For settled work to build: a bead with acceptance, a standalone plan, a
roadmap phase, all remaining phases, or a spec whose tickets are in Beads with
blocking edges. Work with no settled plan is the feature, refactoring or bug-fix
playbook. Unsettled units or questions, or a plan still to write, return to
`mvp-mode`'s planning route.

Execute authorized work through acceptance, verification and recovery. Beads owns
durable task state; a plan document is not a prerequisite for a clear task.

**The gates:** Carry authorization through necessary fixes; a review finding cannot authorize
scope expansion. Follow the router's delegation rule.
Risk labels: take the label the plan or bead gives. With none: `deep` when the
change crosses a trust boundary, migrates data, changes a public interface or
spans several modules; `small` when it changes no behavior or one local code
path; otherwise `standard`.
Review and its depth by risk label follow §5; separate spec and
quality reviewers only when the task requires them or the risks justify both. Use configured models/effort; if dispatch is unavailable, do
yourself only what the router's delegation rule keeps local, report the rest `not dispatched`, and state any required review that remains unperformed.

If the governing plan changes or code invalidates the chosen approach, reconcile
before dependent work continues. Preserve completed work on failure. An unresolved
stage or failed phase exit blocks phase completion and any dependent phase.
Commits, publication and broader work retain their existing authorization gates.

Workspace: `scratchpad/implement/<slug>/`, with a slug that distinguishes full
plan/workstream paths. Capture the starting revision and dirty-file baseline;
pre-existing edits are not automatically part of the task.

## 1. Scope

| Request | Scope |
|---|---|
| Explicit run-all-remaining-phases request or `/implement all phases` | Workstream; step 7 reads `implement/workstream-mode.md` |
| Spec with no tickets or no blocking edges | `to-roadmap` (several phases) or `to-plan` then `tracker` (one phase) |
| Implement a spec as a whole, its tickets in Beads with blocking edges | Spec; steps 3 and 8 read `implement/spec-run.md`. An explicit workstream request, a named phase or a bounded task keeps its own scope. A spec seeded as a workstream (epics anchored on a roadmap) runs under the Workstream or Phase scope: say which request is due and ask nothing else. A spec whose tickets are one epic with stages and edges runs here if its work is significant, else as Task in the current checkout |
| Execute a named roadmap phase | Phase |
| Task, standalone plan, or single-phase epic | Task, in the current checkout with no worktree |
| A bead with acceptance and no plan | Task; the bead is the packet |
| Material scope/behavior unresolved | Resolve that gap through `settle-open-questions`; nothing else starts (Not started, scope unresolved) |

A plan with no beads runs from the plan itself. Claim and close only beads that
exist. When its units will span sessions, step 2 seeds them through `tracker`
first, and an unapproved plan stops at Not started, scope unresolved, routed to
the plan playbook. Otherwise the reply's evidence stands in for a close reason.

A step whose scope does not apply stays in the list as `skip: <reason>`.

## 2. Track

Units that will span sessions but have no beads get them from `tracker` first
(step 4's child rule says the same). For Phase or Workstream scope, find each
phase's epic with `tracker` (its lookup and defect rule) before step 6 or step 7.

## 3. Spec setup

Spec scope only. Read `implement/spec-run.md` and run its Setup, steps 1-4: a
blocking edge for every real ordering that has none, one integration branch and
its run record, one worktree for a significant change, and the base check before
any work.

## 4. Task loop

For Task scope, each Spec ticket (in the spec's worktree, `implement/spec-run.md`
steps 5-7) and each coordinator-run stage that step 6 sends here.

**A bead with open children** runs them first. Holding its claim on resume,
unclaim it with a resume note. Claim one ready direct child at a time
(`bd ready --parent <id> --json`, keeping `parent == <id>`), run it through this
loop and close it with evidence. Claim the parent only once every child is closed,
for its aggregate verification and close. Children open but none ready: stop and
report which waits on what. Units that will span sessions but have no beads get
them from `tracker` first.

1. Read the request and the plan or bead packet (description/acceptance).
   Claim the exact task, only when it has a bead, with
   `--actor "<coding-agent>:<unique-id>"`.
2. Implement in dependency order, within owned paths. Invoke `tdd` when risk
   calls for it: in test-first mode, show the intended failure before the change
   and a pass after; in characterization mode, capture a passing baseline before
   editing. Invoke `security` for a material boundary change. When a
   failure's cause is unclear, use `systematic-debugging` and fix only a cause
   it confirms: prove the fix with a regression check when one is
   feasible, rerun the original failing scenario, log each attempt (hypothesis,
   change, result), and after two failed fixes stop and return the log to the
   task owner. Hardening other boundaries the defect exposes is the bug-fix
   playbook's step, and so is a top-level request to fix a bug: at top level
   return to `mvp-mode`; inside a delegated task, report that route to the parent.
3. Validate findings as they arrive. Fix confirmed in-scope defects, answer
   incorrect findings with evidence, and record unresolved decisions. Do not
   spend fix rounds implementing unverified feedback.
4. Run applicable project/plan checks and inspect the scoped final diff. Reuse
   valid evidence while its code, inputs and environment remain applicable.
   Then close the router's review gate through §5 before the next item closes
   the unit.
5. When the task has a bead, close it with evidence and material limitations in
   `--reason`; report the result. Create durable follow-up work for discoveries
   outside scope, linked to origin when one exists.

For a one-phase epic, map plan tasks to its stage IDs (bound by `tracker`), run its
acceptance, then close it by `tracker`'s close gate with that evidence.

When the router's delegation rule sends a unit to a worker, invoke `delegation`;
for a delegated unit, read `implement/task-engine.md` for its brief, dispatch and
report statuses. Spec scope: landing a ticket on the integration branch is a
commit, so invoke `land` for it (`implement/spec-run.md` step 7).

## 5. Review loop

For every unit the router's review gate covers. Risk labels add depth only: the
light path (`implement/task-engine.md`, Review paths) is the baseline, the gate's
one review of the finished diff, for `small` and `standard` work; the full path,
with its brief review before step 4 implements, applies to `deep` work or when
the plan requires it. This step wraps each such step-4 run, every Spec ticket and
coordinator-run stage included: the gate closes before step 4 closes the unit or
invokes `land`, then step 4 resumes at its close. A gate that cannot close leaves
the unit open and the run ends **Changed, verification incomplete**.
For delegated units or multi-round review, read `implement/task-engine.md`.
It holds the scoped snapshots, the review paths, the bounded fix loop and the
final review. Invoke `review` for each independent review.

## 6. Phase loop

For Phase scope, and for each phase step 7 selects. Inside this loop, "step N"
names the loop's own numbered steps.

1. Resolve the supplied or unambiguous roadmap and read this phase's deliverables,
   spec references, acceptance, risk and exit criterion. Find the phase's epic with
   `tracker` (its lookup and defect rule).
2. Confirm the epic is not already closed, check blockers and claim the phase.
   Elaborate a deep phase through `to-plan` when its packet
   needs a plan; reuse approval covering this work rather than pausing again.
3. Select a ready direct child from `bd ready --parent <epic> --json`, keeping
   only beads whose `parent` is the epic (the query returns every descendant).
   Match deep-phase `Stage:` plan tasks to stage IDs and dependency order first;
   correct missing or unmatched mappings. Release the phase claim if held, run
   each ready stage through the Task loop, verify and close it, and render
   through `tracker` and refresh the Beads export where authorized. With no
   ready stage, go to step 4 if all stages are closed; otherwise report the
   blockers.
4. **Close:** reclaim the phase if step 3 released it, run the roadmap exit
   criterion, then close by `tracker`'s close gate with its evidence.

## 7. Workstream walk

Workstream scope only: an explicit request to run the remaining phases or
`/implement all phases`. Read `implement/workstream-mode.md` and follow its
preflight, walk and recovery; each phase runs through step 6. Render tracking at
each phase exit through `tracker`. Make the per-phase commit through `land`, and
only when the invocation covers it (`implement/workstream-mode.md` walk step 4
says what does); when it does not, or the user said not to
commit, stop at that phase's end with the handoff (Stopped, no commit authority).

## 8. Spec finish

Spec scope, after its tickets: run `implement/spec-run.md` steps 8-10, the tip
merge and its checks, the report, and the cleanup. The merges stay this step's
own actions, since `land` makes no merge.

## 9. Close out

On every exit, finished or stopped. Close finished beads with evidence and
material limitations in `--reason`; create follow-up work for discoveries outside
scope, linked to origin (`discovered-from`) when an origin bead exists. Unclaim
the rest, each with a resume line. Persist the workspace ledger (`progress.md`:
review rounds, evidence, snapshot labels, finding dispositions) so a later
session resumes from it. On Spec scope, report the worktree path and the run record's path as the recovery
pointer.

## 10. Land

Only when finished and verified, after step 9, with this run's changes still
uncommitted: invoke `land`. No stopped or unverified path lands. Every commit in
this playbook goes through `land` (steps 4, 6, 7 and here); `land` refuses
unverified work and, without commit authority, returns a commit plan.

## Reply

- **Finished:** the scope, the beads closed with their evidence (with no bead,
  each verified plan unit and its acceptance evidence), the checks run, and
  `land`'s commits or plan, or its refusal and the gap it named.
- **Stopped, blocked:** what waits on what: open children with none ready, or
  unfinished work with no eligible phase and its blocking dependencies.
- **Changed, verification incomplete:** a required check or independent review
  could not run (dispatch or its environment unavailable). The units changed and
  verified, the checks run, the requirement still missing and why, the evidence
  it still needs, and where the work is preserved; its beads stay open, step 9
  runs and step 10 does not.
- **Stopped, no commit authority:** the stage, phase or tickets, the files, the
  checks, and the commits or merges due.
- **Stopped, failure:** the attempt log and the failed gate (a stage, a phase
  gate or an exit criterion).
- **Stopped, base mismatch:** the expected and actual bases, the worktree path
  and the run record's path.
- **Not started, scope unresolved:** the gap and its route (`settle-open-questions`, or
  `mvp-mode`'s planning route).

Every reply also names the Implement playbook, the scope, the steps skipped and
what the closeout left (beads unclaimed with resume lines, the ledger, any
worktree).
