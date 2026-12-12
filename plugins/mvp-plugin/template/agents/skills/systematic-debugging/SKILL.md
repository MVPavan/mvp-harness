---
name: systematic-debugging
description: "Use to find the cause of a failure: a flaky or intermittent test, a production-only failure, a fix that did not hold, or any failure a deterministic command's output does not explain. It returns a diagnosis and changes no production code. The bug-fix playbook's diagnose step calls it; a whole bug fix is that playbook."
---

# Systematic Debugging

Find the cause of a failure and say how sure you are. The deliverable is a
diagnosis, not a fix: change no production code beyond temporary
instrumentation. Fixing belongs to the caller, usually the bug-fix playbook.

## Diagnose

1. Preserve the symptom, environment and relevant evidence. Reuse an existing
   failing test or command; otherwise build the smallest useful reproduction.
   Candidate methods include a focused test, CLI fixture, captured trace or
   isolated scratch harness. Minimize only enough to distinguish live causes.
   Confirm it shows the reported failure, not a nearby one.
   If fixes were already tried, take their attempt log as evidence. Replace
   secrets and personal data with placeholders in anything shown or saved; build
   commands on environment variables so credentials never appear in shown text.
   From a captured artifact that may hold credentials, quote only the lines
   that carry the signal.
2. Read `principle-fix-root-causes` (`mvp-mode/principles/fix-root-causes.md`)
   and apply it through steps 2-4. Form provisional hypotheses from code and
   evidence, each stating what result would confirm or refute it. Choose a
   discriminating observation instead of generating a fixed count.
3. Probe the suspected boundary or variable, changing one thing per probe, update
   the explanation, then repeat
   only while new evidence is produced. Tag every temporary probe with one
   unique prefix so cleanup is a single search. For cross-layer tracing or
   bisection, consult `references/localization.md`. Follow the causal chain
   as `principle-fix-root-causes` says.
4. Before naming the place a symptom surfaced as the cause, test it against
   `principle-fix-root-causes`.
5. Decide the status (below). A cause is confirmed by the reproduction or, when
   none is obtainable, by independent evidence such as traces.

For flakes or production-only failures, use `references/non-reproducible-bugs.md`;
for order-dependent tests, the bundled `scripts/find-polluter.sh` may help.
Reproduction has a budget: the caller's, or one you state before the first
attempt. Within it, while no reproduction is available, continue safe source
analysis or instrumentation. When it runs out with no reproduction and no
independent evidence confirms a cause, stop: report Provisional, labelled not
reproduced, rather than going on with source analysis alone.

A performance regression needs a baseline measurement before the fix and a
comparable one after it. Take the baseline here, and name the rerun in the diagnosis
for whoever makes the fix. A resource target
without a known regression belongs to performance-optimization; do not require a
failed bisect before switching when evidence already supports that distinction.

When hypotheses run out, get a critic review (review skill); pass artifacts (the
reproduction, its output, attempts), not conclusions. No critic can run: report
`not reviewed: <reason>`, as `delegation` says; the status stays Provisional with
the hypotheses exhausted unless the Unresolved criteria below hold.

## The diagnosis

One answer with one status:

- **Confirmed:** the cause, the evidence that confirms it (the reproduction
  command and its output, or the independent evidence) and the verification
  limit.
- **Provisional:** any cause not confirmed that is not an unresolved finding
  below, whether or not the failure reproduces. Give the reproduction if there
  is one, the safe source analysis, the remaining hypotheses and the evidence
  that would tell them apart (request it), and label any proposed fix unproven.
  Labelled not reproduced when the budget ran out: also what was tried and the
  evidence or capability that would let it reproduce; when the environment
  cannot provide a capability the reproduction needs, say it is blocked on that.
- **Unresolved:** an environmental or external cause, claimable only as
  `references/non-reproducible-bugs.md` describes, with the investigation
  attached. Offer no mitigation as the fix.

Every status also lists the reproducers kept and any temporary instrumentation
still in place.

## Cleanup

Before answering, remove the temporary instrumentation you added and keep
useful reproducers and user artifacts. When the caller says its own closeout
removes them, as the bug-fix playbook does, leave them and list them instead.
