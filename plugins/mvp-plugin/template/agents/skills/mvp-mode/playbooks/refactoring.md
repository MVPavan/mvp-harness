# Refactoring

For a focused structure change that must keep behaviour unchanged, with no settled
plan to execute, including a focused redesign of internals. Changed behaviour is the
feature playbook, and a settled plan to run is `implement`. Staged work across many
modules goes to the plan playbook first, whether or not its units are settled.

**The gate:** the structure changes and the behaviour does not. A bug or missing
feature asked for in the same request is split out: name it as the next request
through the router, then do the structure change, unless it depends on the fix; then
stop. One found on the way stays out of this change: name it
the same way, then finish against the pin with the defect left as it is, or stop when
the moves depend on it.

1. **Pin.** Invoke `how` on the affected subsystem to learn its contract.
   Then capture the current behaviour in a check before any structure moves: a type
   check or a lint does not count. When no existing check pins it, invoke
   `tdd` in characterization mode. When no pin can be made, stop
   and go to step 7. The pin passes on the current code before any move. A failure
   that exposes a pre-existing defect: record it as the gate says and pin the present
   behaviour the move must preserve. Stop at step 7 only if no valid pin can be made or
   the move depends on fixing the defect.
2. **Name what is missing.** By `principle-model-the-domain`, name the structure the
   code lacks. A reshape you choose counts only if branches or invalid states
   disappear; drop one that only adds indirection. A target the person named goes on
   to step 3, and its reader-load judgement is reported in step 6.
3. **Name the target.** When the request names the target shape, that is the target.
   Otherwise, by `principle-redesign-from-first-principles`, state the module
   layout, the types and the call graph as if built today. When the target crosses a
   function boundary, invoke `codebase-design` for a sketch.
4. **Move.** When the pin holds, apply `principle-subtract-before-you-add`, and
   `principle-migrate-without-shims` only where its own conditions hold. Move in small
   steps, each keeping the pin green. Read every rename against the real files,
   strings and prose included. When step 3 sketched, build against that sketch as the
   contract: surface any departure, and revise the sketch first when the code must
   diverge. Mechanical edits follow the router's delegation rule: one deterministic script
   for a mechanical bulk edit stays local.
5. **Prove.** On the real artifact, run what shows the behaviour is unchanged. When
   the pin leaves a moved path unexercised, run inputs that exercise it through the old
   and new versions and compare their observable results; if that cannot be done, go to
   step 7 with the proof gap. A failure returns to step 4.
6. **Keep or revert.** Judge the result by `principle-minimize-reader-load`. When
   reader load did not drop, reverse this run's own edits, preserving other work (no
   `git restore` or `checkout`), unless the request named the target: then keep it and
   report the judgement for the person. A kept change passes the router's review gate
   before it is called finished. A confirmed finding returns to step 4; a gate that
   cannot close goes to step 7 and the Stopped reply, with the change kept.
7. **Close out**, on every exit. Remove temporary scaffolding, name what is unfinished
   in the tree and list the open decisions. On a run still headed for Finished with the change kept, the router's review gate
   applies to the final retained change, closeout edits included (removed scaffolding or
   a temporary adapter): where a review already covered the change, only the closeout
   delta is reviewed, before Finished or Land, and a gate that cannot close takes the
   Stopped reply, with the change kept. On any other exit such a removal stays in the
   tree, named as pending review, and the stop stands. Removing temporary
   diagnostics skips review only when it meets the router's mechanical-edit
   exemption.
8. **Land.** Only when finished, with the proof held, the change kept and the review
   gate closed, closeout delta included, after step 7: invoke `land`. `principle-sequence-verifiable-units` applies
   to its split. No stopped or reverted path lands.

## Reply

- **Finished:** the structure changed, the pin, the equivalence proof, the change in
  reader load, what was kept and what reverted, that no behaviour is new, anything
  split out, and `land`'s commits or plan, or its refusal and the gap it named.
- **Reverted at step 6:** why, and that the tree is restored.
- **Stopped:** where, and the state of the pin; when the review gate could not close,
  why, and that the change is kept.
- **Split out:** the bug or feature, named as the next request through the router, and
  why the structure change depends on it.

Every reply also says what the closeout removed and what it left unfinished.
