# Intake & Smart Read Routing

when: an owner request arrives in COS for portfolio status, a read-only project question, or a retained project change.

## Steps

1. Classify the request into one of three routes:
   - **Route 1 (Local read, zero spawns):** Portfolio status, ready work, blockers, PR/CI health, or cross-project holds -> follow `procedures/portfolio-status.md`.
   - **Route 2 (Project-specific read inquiry):** If the repo's pinned Project Lead is idle and warm on recent related context, ask the Lead (`freshContext: false`, read-only `BriefV1`). If the Lead is busy, sweeping multiple repos, or needing an unanchored check, dispatch a direct `delegate_task(isolation: "shared")` scout **only** when `EnrollmentV1.allowed_routes` includes `shared_scout` and `writer_switch_enabled` is `false` (Phase 0 certified route: `claudeAgent` on verified non-writer clones).
   - **Route 3 (Any retained change):** Code edits, Beads claims/writes, review orchestration, worktree lifecycle, PR creation, or continuing CI watches -> follow `procedures/lead-dispatch.md`.
2. For every direct shared scout:
   - Record independent before/after Git status and dirty/untracked content digests (never rely on scout self-report).
   - Bind the read to a coordinated read lease, immutable authorized snapshot, or consumed-byte SHA-256 verification so transient `A -> B -> A` edits fail closed as `stale_input`.
   - Attach zero write grants; scout findings never confer commit, push, tracker-write, or PR authority.
3. For any multi-repo durable goal, open a private COS portfolio bead in `<cos-home>` and track cross-project dependencies via private `ProducerHoldRecord` entries without touching target `external_ref` fields.
