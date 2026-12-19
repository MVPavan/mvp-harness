# Zero-Spawn Portfolio Status

when: the owner asks for cross-project status, ready work, blockers, overdue jobs, or PR/CI health across enrolled repositories.

## Steps

1. Read strictly from the verified local materialized views (`cos.hub_query` + `cos.forge_cache` via `cos.portfolio.build_portfolio_digest`) with **zero** agent spawns and **zero** writes to any target repository or `.beads/` database.
2. Surface per-project observation timestamps, expected vs. observed coverage, overdue/failed refresh alerts, and distinct `bd 1.3.0` anomaly buckets (`ready`, `due_snooze`, `dependency_blocked`, `stored_only_blocked`, `human_decision`, `squash_pairs`, `lease_unknown_or_expired`).
3. Include strictly validated PR/CI metadata (`provider`, `repo_node_id`, `number`, `kind`, `state`, `updated_at`, `head_sha`, `base_sha`, `check_state`, `review_state`, `linked_refs`, `url`) — zero raw titles, bodies, comments, branch names, or raw error text.
4. Show quarantined or access-denied repositories explicitly rather than reporting zero open PRs.
5. When the owner asks for a visual dashboard, generate a read-only HTML snapshot via `python -m cos.dashboard --cos-home . --out cos-dashboard.local.html` and display it inline with `html_preview` + `html_render` (zero server, zero target-repo writes, zero raw GitHub prose).
