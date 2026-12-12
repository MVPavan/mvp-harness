# Investigation

For a question about how anything in this project works (code, documents,
decisions, configuration, tracker records), why it is the way it is, or which design
to pick once its scope and criteria are settled, answered from its source and history.
A failure's cause is `systematic-debugging` or the bug-fix playbook; why something is
slow, or a number to measure, is `performance-optimization`; a choice whose scope or
criteria are open is `settle-open-questions`; one that needs the options built and
tried is `prototype`; and a captured artifact is the trace-forensics playbook. An
external codebase is `/codebase-research`.

**The gate:** the run ends at the answer, changes no project file and makes no `bd`
write (`AGENTS.md`'s "change nothing"). When a change is wanted, name it as the next
request and do not start it. The one file this run may write is a saved copy of the
reply, when asked to keep it: at the path named, or at a gitignored scratch path
when none is (outside Git, a scratch path outside the project). Before step 1,
note `git status --short` and a checksum of each path already dirty; outside Git, note a
listing of the working folder instead and compare it at closeout.

1. **Explain.** Invoke `how` for how something works, and its decision branch for a
   choice between alternatives. Invoke `why` for a question about a past decision, motivation or a
   regression; a question that asks both runs `how`, then `why`. When the
   question's premise is wrong, say so in the answer.
2. **Edit the answer.** When an answer was drafted, invoke `unslop` on it.
   Citations, tradeoffs tables, confidence tiers and the sources line all stay.
3. **Close out**, on every exit. In Git, compare `git status --short` with the start;
   outside Git, compare the directory listing with the start listing. Only a
   reply you were explicitly asked to save may differ. For a path already dirty at the
   start, compare its checksum with the one you noted, because its status cannot show
   whether this run touched it. Name any other difference in the reply, and name the
   scratch files kept.

## Reply

- **Answered:** the explanation, the recommendation with its table, or the history
  with its tiers and sources line. Asked "are we sure?", give your real judgement
  with reasons.
- **Stopped:** what was searched and what is still unknown.
- **Change wanted:** the answer, with the change named as the next request through
  the router.

Every reply also names the scratch files kept and any reply saved.
