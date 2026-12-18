# Binding-Verified Project Lead Dispatch

when: COS assigns a retained change, follow-up turn, or warm read inquiry to a repository's permanently pinned Project Lead thread.

## Steps

1. **Pre-dispatch binding verification (mandatory every turn):**
   - Run `cos.binding.LeadBindingGuard.verify_before_dispatch(...)` checking thread ID, environment, T3 project registration, canonical checkout root, Beads store ID, compatible `mvp-plugin` profile version, current assignment state, and idle state.
   - Treat a T3 sidebar pin as a visibility cue only. On any mismatch, quarantine immediately and request explicit owner authorization before creating a replacement Lead.
2. **Construct closed `BriefV1`:**
   - Default to `fresh_context=False` (warm rolling context) for continuations, same-epic tasks, and PR iterations.
   - Set `fresh_context=True` with an explicit `fresh_context_reason` **only** for genuinely unrelated new topics or when warm Lead context is visibly stale/confused.
   - Emit only explicit, unexpired operation-specific grants narrowed from current owner authority (respecting `pr`, `autopilot-full`, and `babysit` caller boundaries).
   - Validate via `cos.contracts.validate_brief_against_enrollment(...)`.
3. **Join & verify primary receipt:**
   - Dispatch with a unique `clientRequestId` and join via `t3_thread_wait(untilDelegatedWorkSettled=true, untilOutput=true)` (honoring bounded waits; never busy-polling).
   - Validate the returned `ReceiptV1` via `cos.contracts.validate_receipt_against_brief(...)` against canonical `brief_digest`, `acked_correction_rev`, actual environment/project/root/base/input digests, and cross-family review evidence.
   - Treat `state == "ready"` as a candidate until COS verifies primary evidence.
4. **Opt-in worktrees (Lead-owned only):**
   - COS never creates worktrees. Leads use the main checkout by default and opt into worktrees only for conflicting parallel edits or independent PR isolation from a dirty checkout — and only after `cos.worktree.verify_worktree_preflight(...)` confirms setup sentinel integrity.
