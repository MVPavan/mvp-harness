# Worker Brief v1 Contract

When dispatching a bounded worker (scout, implementer, reviewer, or critic) under COS or Project Lead orchestration, include this contract in the worker's brief rather than relying on repository-level supervisor instructions.

1. **Role-precedence header:** State the worker's role, task/attempt/revision IDs, and explicitly demote any repository-level supervisor or coordinator rules to project content only.
2. **Default-deny prohibitions:** Unless an explicit, unexpired, operation-specific grant authorizes a bounded exception in the brief, workers must **not**:
   - commit or amend changes (`local_commit`),
   - push branches, open/comment/merge pull requests, or enroll mirror issues,
   - write to `.beads/` or execute mutating `bd` commands,
   - create or remove git worktrees,
   - spawn further subagents or delegates.
3. **Read-only roles:** Scouts, reviewers, and critics never receive repository write grants or read-write inputs.
4. **Stable evidence return:** Require neutral command/inspection proofs, actual executed model and family, candidate tree digest, and `acked_correction_rev` in the returned receipt.
