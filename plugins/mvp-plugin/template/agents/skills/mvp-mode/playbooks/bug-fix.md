# Bug fix

For a reported defect (a slowdown since a known-good point included), a
failing check or a flaky test that should end fixed. A question about a
failure's cause with no fix wanted is a call to `systematic-debugging`
alone, not this playbook.

**The gate:** production code changes only for a confirmed cause. A change
that merely hides the symptom (a retry, a longer timeout, a skipped test) is
not a fix.

The router's "Attended or away" rule decides whether a run is attended or unattended, and when it asks.
A stated unattended request does not start: reply Not started, unattended.

Waiting on a command: run it in the background with a finite lifetime and take the platform's completion notice, or wait in the foreground. If the runtime gives neither for what must be waited on, take the stopped-waiting exit.

1. **Obvious cause.** When a deterministic failing command, run as
   reported, shows the failure and its output points at the cause, that
   cause is confirmed: skip step 2 and go to step 3. A flaky or intermittent
   failure never qualifies, and neither does a cause found by reading code
   or rerunning in a loop.
2. **Diagnose.** When the failing subsystem is unfamiliar, first invoke `how`; when
   the failure may be a regression, first invoke `why`. Invoke `systematic-debugging` and tell it
   this playbook's closeout removes its instrumentation. Within the
   reproduction budget it tries to reproduce the failure as reported (for a
   flake, repeated runs that show how often it fails, which confirms no
   cause), or else confirms the cause by its independent-evidence rule; it
   tests one hypothesis per probe and returns Confirmed, Provisional or
   Unresolved with its evidence. With no status, change no production code
   and go to step 7 with the diagnostic gap. Only a **confirmed**
   diagnosis goes on to step 3. On **provisional** or **unresolved**, change no
   production code and go to step 7. A mitigation for an unresolved cause ships
   only on the user's decision, never as the fix.
   A hunt is long only when its next evidence cannot arrive within one foreground command: the reproduction or capture runs longer than one may, or fires on its own schedule. A stubborn hunt with something to run now is not long: keep running.
3. **Fix with proof.** When the fix crosses a function boundary, first invoke
   `codebase-design` for a sketch, then build against that sketch as the contract:
   surface any departure, and revise the sketch first when the code must diverge.
   When the failing check from step 1 already fails for
   the reported reason, it is the regression check: fix the cause and show
   it passing. Otherwise, when a durable regression check is feasible,
   invoke the `tdd` skill in test-first mode. The check fails for the
   reported reason, not an import or setup error, before the fix and passes
   after it; when code has already changed, prove the red against an earlier
   version when feasible, never by undoing edits; otherwise record the closest
   evidence and the gap as `tdd` says. Otherwise fix the confirmed cause and report
   the missing proof; when no seam can hold a regression check, record the
   missing seam as a finding. For a timing flake, read `bug-fix/timing-flakes.md`
   first. Search for other instances of the confirmed fault: fix those
   inside the task's scope and report the rest.
4. **Rerun.** Run the original scenario as reported, not only the minimised
   reproduction, and the repository checks the change touches. An
   inconclusive rerun is not a pass: report it as inconclusive. When the
   original scenario cannot be run, report it as unavailable. For a slowdown,
   record the workload, a comparable pre-fix baseline and the pass threshold
   before the change, then repeat that measurement: Fixed means the
   known-good level within its measured variation, or the user's stated
   threshold; a change within noise is inconclusive.
   When the project has a verify skill for the reported surface, reproduce and rerun through it; with none, suggest `/create-verification-skill`.
5. **Attempts.** Around steps 3 and 4, record each attempt as hypothesis,
   change and result, and reverse a failed attempt's own edits before the
   next, preserving other work (no `git restore` or `checkout`). When a
   failure puts the cause in doubt, return to step 2 with the log. After two failed fixes, stop and go to step 7 with the log.
6. **Harden, then review.** Only after step 4 passes. When the confirmed cause
   was invalid data or wrong state that crossed several layers: read
   `bug-fix/hardening.md` and harden that path, then rerun step 4 on any
   executable change it made. Record any other boundary problem as follow-up.
   Before calling it Fixed, the retained fix, hardening included, passes the
   router's review gate. A confirmed finding returns to step 3; a gate that
   cannot close goes to step 7 as `Changed, verification incomplete`, with the
   fix kept.
7. **Close out**, on every exit, fixed or not. Remove the temporary
   instrumentation added (search its tag), keep reproducers and user
   artifacts, and record the cause or the status reached, the proving check
   if there is one, and the remaining limits. When finding the cause took a
   deep investigation, propose the cheap always-on signal that would have
   shown it at first look; do not add it.
   **Prevent**, when the cause was confirmed: from the confirmed cause and the
   attempt log alone, name what would have stopped this defect: a type or
   check (through `build-a-lever`), an instruction the agent lacked (through
   `authoring-for-agents`), or a lesson (where `AGENTS.md` sends lessons).
   Propose only what would change future work, and apply only what the person
   approves. If what this run found shows the same kind of defect happened
   before, suggest `/reflect` across history.
   On a run still headed for Fixed, the router's review gate applies to the
   final retained change, closeout edits included (an approved prevention check
   or instruction, removed scaffolding): where a review already covered the
   fix, only the closeout delta is reviewed, before Fixed or Land. A gate that
   cannot close makes the exit `Changed, verification incomplete`, with the
   change kept. On any other exit such an edit stays in the tree, named as
   pending review, and the exit stands. Removing temporary diagnostics skips
   review only when it meets the router's mechanical-edit exemption.
8. **Land.** Only on the Fixed exit, with the review gate closed, closeout
   delta included, after step 7:
   invoke `land`. No stopped or unverified path lands, and neither does
   `Changed, verification incomplete`.

## Reply

- **Fixed**, only when the original scenario passed its rerun and the review
  gate closed: what was broken, the cause and what confirmed it, the fix, the proving check with
  its failing and passing output (or the missing proof), the rerun's result,
  limits and follow-ups, and `land`'s commits or plan, or its refusal and the
  gap it named.
- **Changed, verification incomplete**, when the rerun was inconclusive, the
  original scenario unavailable, required regression proof blocked or the
  review gate unable to close: the cause, the change, kept, the proof
  available, which scenario could not be verified or why the gate could not
  close, and the evidence still needed to call it fixed.
- **Stopped at step 2, provisional:** the reproduction if there is one, the analysis, the
  remaining hypotheses, the evidence requested, any proposed fix labelled unproven, and that
  no production code changed.
- **Stopped waiting** (any step): the step, what is outstanding, where its evidence will
  appear, and that nothing will resume by itself. Before step 3, the diagnosis evidence and
  whether production code changed; from step 3 on, the cause, the changes so far and the proof.
- **Stopped at step 2, unresolved** (or no status, with the diagnostic gap): the finding with its investigation, and
  any mitigation as an option for the user, not applied.
- **Stopped at step 5:** the attempt log, the current explanation and what
  is needed to continue.
- **Not started, unattended:** why, an offer of an attended run, and an offer of an Autonomous run
  asked for by name, if the person can state a checkable condition such as the test passing 50 times
  in a row; that route has no confirmed-cause gate.

Every reply also says what the closeout removed and what it kept and, when
the cause was confirmed, gives the Prevent proposal: what the person approved
and was applied, and the rest as proposed, not applied.
