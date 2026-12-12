# Worktree cleanup

For stale Git worktrees to audit and prune. Git only: simulators, editor state
and package caches stay out until that tooling enters our toolchain.

**The gates:** a bucket is advice, and the owner's pinned set overrides it.
Nothing is removed without the owner's approval of that exact worktree. This
playbook deletes state with no code review behind it, so these gates are the
review.

1. **Audit.** Record `df -h` for the disk holding the worktrees. Resolve the
   base first: the forge's default branch where it can be read (`gh repo view
   --json defaultBranchRef`), else the remote default (`origin/HEAD`), else
   `main` or `master`, whichever exists, saying the base was guessed. Fetch it
   (`git fetch <remote> <branch>`). After a successful fetch, run
   `worktree-cleanup/audit.py --repo <path> --base <commit>` with the commit
   that fetch brought (`git rev-parse FETCH_HEAD`, right after it), naming its
   branch in the reply; when the fetch fails, say so and pass the local ref
   instead. It reads the paths from Git and changes nothing. Never add a path
   by hand.

   Report each worktree's push state: detached, pushed, ahead of its remote
   branch by a count (`git -C <path> rev-list --count @{upstream}..HEAD`), or
   with no remote branch. Git's ancestry reads a squash or rebase merge as
   unmerged, so where the forge can be read, a pull request it reports merged
   for an `unmerged` worktree's branch is a second merge signal, counted only
   when it merged into that same base branch of the base's repository from a
   branch of that repository (`gh pr list --repo <base's repository> --head
   <branch> --base <base branch> --state merged --json
   url,headRefOid,isCrossRepository`, `isCrossRepository` false): treat that
   worktree as `propose` when it is clean and its HEAD is that pull request's
   head commit or an ancestor of it. Without forge access, the audit's buckets
   stand.
2. **Cross-check.** Take out what the owner already said is pinned or in use.
   Otherwise put the question in step 4's proposal: list every candidate and ask
   which are pinned and which to remove, in one message. Treat a recent `last`
   time as a reason to hold and ask. A clean, merged worktree can still be in use
   by a running session; the audit cannot see that, and only the owner's answer
   catches it.
3. **Hold uncommitted work.** For `wip`, show `git diff` and `git diff
   --cached` from that worktree; for `scratch`, name the files. Mark each dirty
   or recent worktree held and put its question in step 4's proposal, with the
   pinned and removal questions; do not stop here. A held worktree stays out of
   the removal list. Uncommitted work cannot be recovered after removal.
4. **Propose.** List each `propose` and `prunable` entry that survived steps 2
   and 3, with its branch, merge state (and the merged pull request's address
   when that was the signal), push state and last activity. Name its `ignored`
   entries, because removal deletes those too, and say so when no ref holds its
   HEAD. Show the commits of any `unmerged` or `detached` worktree the owner asks
   about before treating it as a candidate. Issue the proposal whenever there are
   candidates or open questions, then wait for approval by name.
5. **Prune.** For each approved worktree or `prunable` record, run `git worktree
   remove <path>`, which on a missing directory removes only that record. Never
   run `git worktree prune`: it takes no path and removes every eligible record,
   approved or not. Without `--force`, Git refuses a worktree that has become
   dirty or holds submodules: report the refusal, and force only on approval of
   that worktree after the refusal. Branch refs stay; deleting them is a separate
   request.
6. **Close out**, on every exit. Rerun the audit and `df -h`, and record what
   changed.

## Reply

- **Pruned:** `df -h` before and after, each worktree removed, and one line of
  reason for each held back (pinned, uncommitted work, unmerged, locked, refused
  by Git).
- **Proposed, awaiting approval:** the proposal from step 4, the open question of
  which are pinned when the owner has not said, and every held-back worktree with
  its reason; nothing was removed.
- **Nothing to prune:** the audit's buckets and why each stays.

Every reply includes the closing audit, or says why it could not run.
