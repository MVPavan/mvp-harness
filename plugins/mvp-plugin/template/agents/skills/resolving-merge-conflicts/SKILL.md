---
name: resolving-merge-conflicts
description: Use when a git merge, rebase or cherry-pick has already stopped on conflicts. A merge not yet started or not conflicted is not this skill.
---

1. **See the current state** of the merge, rebase or cherry-pick. Check git history, and the conflicting files — capture the conflict set now: `git diff --name-only --diff-filter=U`.

2. **Find the primary sources** for each conflict. Find why each side made its change: commit messages and requirements first; expand to PRs/issues only
   when a disputed hunk needs that history.

3. **Resolve each hunk.** Preserve both intents where possible. Where incompatible, pick the one matching the merge's stated goal and note the trade-off. Do **not** invent new behaviour. Resolve rather than reflexively aborting; if the two intents cannot be reconciled, or the merge/rebase itself turns out to be the wrong operation, stop and ask the user before `--abort`; nobody to ask: abort nothing, leave the operation in progress and report the two intents.

4. Discover the project's **automated checks** and run them — typically typecheck, then tests, then the formatter on the files you changed. Fix anything the merge broke.

5. **Finish the operation.** Stage the files from step 1 and any file step 4 changed, each by path, never `git add .` / `-A`; before staging, confirm each path holds only the operation's changes. Before committing or continuing, inspect the whole index (`git diff --cached --name-status`); if unrelated changes would be included, leave them intact and stop with the affected paths. Only if the user or the active workstream granted commit authority, finish with `git commit --no-edit` (merge), `GIT_EDITOR=true git rebase --continue` (rebase) or `GIT_EDITOR=true git cherry-pick --continue` (cherry-pick); otherwise stop with the resolution staged and report what would be committed. A rebase or cherry-pick sequence that stops on another conflict: repeat from step 1 until it finishes.
