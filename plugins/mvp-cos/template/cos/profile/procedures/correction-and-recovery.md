# Owner Correction, Repair Stop & Durable-Effect Recovery

when: the owner issues a mid-flight correction, a repair cycle fails repeatedly, a Lead turn times out, or a durable effect outcome is ambiguous.

## Steps

1. **Owner mid-flight correction (`cos.effects.CorrectionController`):**
   - Immediately freeze new durable effects and increment `correction_rev`.
   - Cancel every superseded child delegate and send a fresh `BriefV1` revision with updated grants.
   - Refuse any receipt whose `acked_correction_rev < correction_rev` or that arrives from a cancelled delegate.
2. **Two-unsuccessful-repair stop (`cos.effects.RepairTracker`):**
   - After 2 unsuccessful repair cycles on the same attempt without a root-cause diagnosis, transition the attempt to `needs_escalation` and halt further repair loops.
   - Never treat a round cap as approval.
3. **Durable-effect pre-execution & `uncertain` reconciliation (`cos.effects.OperationLedger`):**
   - Record `operation_id` and recheck active grants, correction freeze, and target preconditions immediately before every durable operation.
   - On timeout, lost wake, or unreadable target readback, mark the attempt `uncertain`, preserve candidate state, and disable automated integration.
   - Retry only after `reconcile_uncertain(...)` proves **both** absence of the effect on the actual target **and** unexpired/renewed authorization; otherwise adopt confirmed success or hold for the owner.
   - Never fall back to direct COS writes to target repositories.
