# Workstream mode — unattended multi-phase execution

Enter only through an explicit request to run the remaining phases or `/implement all phases`.
Reading this reference is not authorization. Record the authorized roadmap, phase
scope, plan approval coverage and commit policy in the execution ledger.

## Preflight

Capture the starting revision and dirty-file baseline. Reconcile each roadmap
phase ID with exactly one Beads epic through `tracker`'s lookup; report missing or
ambiguous records before execution. Preserve all pre-existing edits.

## Walk

1. Read roadmap order and Beads status/dependencies. Select the first eligible
   unfinished phase; never cross an unmet prerequisite.
2. Execute it through the playbook's Phase loop (step 6) and close gate. Unattended
   authority covers routine plan elaboration within the agreed roadmap, not new
   behavior, changed safety boundaries or scope expansion.
3. After the stage gate and phase exit pass, render tracking through `tracker` and
   refresh the Beads export where the authorized write scope permits it.
4. `/implement all phases`, or a request that says to commit each phase, covers
   the per-phase commit. A request to run the phases that does not mention
   commits does not: if no earlier phase-loop gate stopped the run, stop at each
   phase end (Stopped, no commit authority). An
   explicit no-commit restriction overrides it. Commit through `land`, staging
   named phase-owned paths (each already cleared of the router's review gate)
   and every changed tracking and export path (under the router's
   generated-bookkeeping exemption); if they
   include pre-existing edits, prepare a scoped result rather than committing
   unrelated content. No push is implied. Confirm `git status` is
   clean before the next phase starts.
5. If no earlier phase-loop gate stopped the run, and the invocation does not
   cover the commit or forbids it, stop at this phase's end with the playbook's handoff (Stopped, no commit authority):
   the next phase must not start on uncommitted bookkeeping.
   Otherwise continue eligible phases until the authorized scope is complete. If
   work is unfinished but no phase is eligible, report the blocking dependencies.

## Context and recovery

Stay in the current context while useful. Compact or hand off only when the
runtime supports it and context pressure warrants it; no unconditional slash
command applies across providers. Before recovery, persist scope, decisions,
source pointers, checks, next work and unresolved findings in Beads/ledger.
Afterward re-read the ledger and governing phase, query Beads, and inspect Git.

A failed phase gate, failed exit criterion or material unresolved blocker stops
advancement. Diagnose authorized in-scope failures; do not keep dispatching without
new evidence or bypass the task engine's budget and safety boundaries.
