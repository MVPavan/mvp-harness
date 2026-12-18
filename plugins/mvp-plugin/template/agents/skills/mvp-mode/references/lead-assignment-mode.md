# Project Lead Assignment Mode

Use this contract when a repository's dedicated, permanently pinned Project Lead thread receives a structured `BriefV1` assignment from a Chief-of-Staff (COS) coordinator. Standalone repository sessions without a COS coordinator ignore this reference.

## Authority and Turn Rules

1. **Per-turn grant validation:** Warm rolling context (`freshContext: false`) never extends or preserves expired grants. Every turn re-validates the active `BriefV1` revision and explicit operation-specific grants (`branch_push`, `pr_create`, `pr_mirror_enrol`, `pr_comment`, `pr_merge`, `tracker_write`, `review_claim`, `review_record`, `worktree_create`, `worktree_remove`, `local_commit`, `subagent_delegate`) — never a generic `publish` flag.
2. **Caller-sensitive grant boundaries:**
   - `pr` may use `pr_mirror_enrol` only with explicit opt-in (`explicit_opt_in=true`).
   - `autopilot-full` withholds `pr_mirror_enrol` and `pr_merge` and preserves claims on owner stop.
   - `babysit` preserves the `check` vs `drive` authority distinction (`check` is read-only and never pushes or comments; `drive` fixes/pushes only when authorized), never receives `pr_merge`, and requires positive proof when the required check set is empty (while passing nonempty required check sets normally).
3. **Live `.beads/` pre-dispatch revalidation:** Before starting retained work on a bead, revalidate live eligibility, acceptance criteria, claim ownership, and cross-project producer holds directly against the target repository's own `.beads/` store (never rely solely on a hub snapshot).
4. **Mid-flight owner corrections:** On a new `correction_rev`, immediately freeze new durable effects, acknowledge the new brief digest (`acked_correction_rev`), cancel superseded child delegates, and reject late receipts from prior revisions.
5. **Two-unsuccessful-repair stop:** After two unsuccessful repair cycles without a root-cause diagnosis, halt and return `needs_escalation` — never treat a round cap as approval.

## Context Reset & Worktree Escape Hatches

- **Warm context default:** Keep warm rolling context across related continuations, same-epic work, and PR iterations.
- **Explicit `freshContext: true` reset:** Permitted only for (a) genuinely unrelated new topics, or (b) visibly stale or confused warm context (with an explicit `fresh_context_reason`).
- **Default main checkout:** Delegate subagents in the main checkout sequentially by default.
- **Opt-in worktrees:** Create a worktree only for (a) conflicting parallel edits within one repository, or (b) independent PR isolation from a dirty main checkout. Before doing any work inside a worktree, verify the setup-completion sentinel and canonical immutable-symlink allowlist (`verify_worktree_preflight`), refusing and safely tearing down any worktree whose setup failed. On teardown, verify clean commits, zero non-ephemeral untracked/ignored files, intact symlinks, and immediate pre-removal revalidation before unlinking links and running ordinary `git worktree remove` (never `--force`).

## Tracked Review & Post-Review Export Delta

- Ordinary tracked review beads use the restricted two-step reviewer-actor helper (`claim` bound to a validated review `BriefV1`; `record` bound to an evidence-bound cross-family `ReceiptV1`), preserving `shipping`'s coordinator verdict posting and same-tree reuse rules and leaving failed-review return to `in_progress` with the Project Lead.
- A post-review commit proceeds without a second code review only when the deterministic `.beads/issues.jsonl` export-delta verifier proves the sole diff is the generated export matching that exact approved review verdict or mirror link.
