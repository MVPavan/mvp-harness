# Perf issue

For a measured or reported slowness or resource cost to fix once against a target,
with no settled plan. A failure or a known regression whose cause is unclear is the
bug-fix playbook when a fix is asked for, else `systematic-debugging`; repeated climbing
of one metric is the hillclimb playbook. Locating a cost, with no known failure or
regression, is `performance-optimization` alone.

**The gate:** every fix ties to a measurement, and you own the number whoever writes
the code. A change with no comparison behind it is not a fix.

1. **Baseline.** Invoke `performance-optimization`. This one whole call stays open
   through step 4, so nothing of its core is skipped; its steps 1-3 and its vetting run
   here: define the metric, workload and target; capture a repeated baseline under
   recorded conditions and vet it; locate the cost by measurement, not by reading
   code. When the target is already met or the claim does not reproduce, go to step 5.
2. **Understand.** When the located cost's code is unfamiliar, invoke `how`.
3. **Change.** This is the skill's step 4: one candidate at a time, cheapest first in the
   skill's order (unused work dropped first, the operation made cheaper last), until
   its stop condition holds, which with no caller's condition is its default.
   `principle-sequence-verifiable-units` applies. When the change crosses a function
   boundary, first invoke `codebase-design` for a sketch, then build against that sketch
   as the contract: surface any departure, and revise the sketch first when the code
   must diverge. By the router's delegation rule, hand the code-writing over through
   `delegation`, one brief per factor.
   When no candidate is left, or a sketch or delegate cannot go on, go to step 5.
4. **Compare.** This is the skill's step 5, and it runs after any attempted change to
   code, configuration or runtime settings. Keep the baseline's and the candidate's
   artifacts from the matching surface and diff them; when parsing them would flood this
   session's context, hand the parse over through `delegation`. Compare each candidate
   with the last kept state under the same conditions; the original baseline is for the
   final delta. Each candidate is kept or removed by the skill's own rule (a benefit past
   noise that justifies its complexity), and the stop condition is tested on the retained
   state. A result within noise is inconclusive for that candidate: reverse it and return
   to step 3 with the next. Until the target is met, return to step 3 with the next
   candidate. With no valid comparison on the matching surface, go to step 5 with no
   finished claim. The skill's attempt record and any regression guard finish before
   its call closes. Once the stop condition holds, the retained change passes the
   router's review gate, briefed against any sketch. A confirmed finding gets a scoped
   repair of the retained change, not a new candidate: rerun the correctness checks,
   compare the repair with the original baseline and the target (a lost target returns
   to step 3), then re-review the repair delta. A gate that cannot close: step 5 as
   unavailable, with no finished claim.
5. **Close out**, on every exit. Remove temporary scaffolding, name what is unfinished
   in the tree and list the open decisions.
6. **Land.** Only when finished, with a comparison past noise on the matching surface,
   after step 5: hand the measured number to `land` for the commit body and invoke it.
   No stopped, inconclusive or unavailable path lands.

## Reply

- **Finished:** baseline, post-fix number, delta, verdict, run count, spread, limiter,
  artifact paths, and `land`'s commits or plan, or its refusal and the gap it named.
- **Stopped at step 1:** the target was already met, or the claim did not reproduce,
  with the vetted number.
- **Stopped at step 3:** the sketch or diff state, what was tried and what is needed.
- **Inconclusive or unavailable:** the numbers, which gap made it so (a comparison, or
  the open review gate) and what stays in the tree.

Every reply also says what the closeout removed and what it left unfinished. When
sustained work is wanted, the reply names it as the next request, which goes back
through the router.
