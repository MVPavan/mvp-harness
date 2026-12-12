---
name: why
description: "Use to answer why something in this project is the way it is (code, a document, a decision, config, a tracker record): what was decided about it, what motivated it, or which change brought a regression and for what reason when the record can show it, from the project's own record, cited at the strength the evidence has. How it works now is how; evidence from outside the project is research; a failure whose cause is unknown, or finding the change by running code (bisecting, rerunning tests), is systematic-debugging. At top level, a question that should end in that answer is the investigation playbook. A single lookup (one named file or symbol, answered from its current text in one pass) needs neither: answer from the source, and mark any reason the code or a comment does not state as unverified; a reason that needs history, or an answer drawn from several files, is investigation."
---

# Why

The deliverable is one cited answer about why something in this project has its
shape: its code, documents, decisions, configuration or tracker records. A question
about what was decided, when the outcome itself is wanted, is answered the same way.
Code and files show what the project does; the reason lives in what people wrote about it,
and that record is partial. Report it at the strength it has.

Change nothing: no edit, no commit, not even a temporary print or probe. A delegate
you use works under the same limit. If a change is wanted, name it as the next
request and do not start it.

If a target is ambiguous but each reading would give much the same answer, state
the reading you took and carry on.

This skill reads the project's own record. Evidence from outside the project
(vendor documentation, papers, other codebases) is `research`'s. Past agent
sessions are `recall`'s (`/recall`, started by the person); list them in the
sources line as not searched.

## Gather

Collect the evidence below before you settle on an answer: form no conclusion and
pick no side while gathering. Scale the sweep to the question: for one symbol's
reason, steps 1, 2, 4 (commits, records and docs) and 6 suffice; widen when they
come back empty or conflict, and list what was not searched in the sources line.

1. **Anchor.** Before any search, fix the target: for a file, its lines, symbols
   and last commits with `git blame -L` and a rename-following `git log --follow`;
   for a record, its id and links.
2. **Records named there.** Fetch what the anchor or its commits link (a bead, an
   ADR), with its comments, before you search by keyword.
3. **Search terms.** Build them from the target's feature or business term, its
   symbols, its author, its error strings and its path. Try several wordings.
4. **Sources.** For the narrow branch, search commit messages, linked records and
   relevant docs; search the remaining sources below only when widening. Search for
   motivation in commit messages (for a file target or linked commits), Beads, decision
   records, docs, inline markers, changelogs, tests and co-changed files. When a
   commit you trace links a pull request, read `references/pull-requests.md` and
   follow it. Then read `.repo-context/evidence-sources.md` (if present): for each outside source
   marked `have`, follow its section of `references/outside-sources.md`; for each
   `alternative`, search the alternative instead; each `not here` is a known coverage
   gap. When a warehouse, observability or error tracker is `have` or `alternative`,
   also apply that reference's "Runtime signals across sources". If the file is
   missing, do not stop: list the outside sources that reference names as not
   checked, and suggest creating the file from its format.
5. **Strings in history.** Find commits whose diffs add, remove or match a string or
   pattern with `git log -S` and `git log -G`.
6. **Whole records.** Before relying on an anchor or an excerpt, read the complete
   record behind it (the decision or bead discussion), and the full message and diff
   of any commit the answer relies on.
7. **Lineage.** From a record, follow its parent and duplicate links to the item
   that carries the motive.
8. **Past the latest commit.** The newest commit is not authoritative. Trace back to
   the earlier decisions that produced the current shape.

If a guess sits inside the question ("I assume it's for speed"), it is one candidate.
Test it independently, then confirm or refute it with citations.

## Judge

Put each claim in one tier, by its evidence:

| Tier | Evidence | Phrasing |
|---|---|---|
| Direct | An author's written words state the reason | Confident, cited |
| Supported | Several indirect items converge | Confident, citing each item |
| Inferred | A reasonable reading with no explicit support | Hedged, with the chain of reasoning shown |
| Speculative | Other explanations fit equally well | Stated as a guess |

Words that assert cause, intent, achieved effect or a group decision ("because",
"was designed to", "fixes", "the team decided") go only on Direct or Supported
claims, with a specific citation right beside them. Quote the words a claim rests
on exactly, with a location a reader can check in seconds, rather than
paraphrasing a passage.

Before rating a claim Direct or Supported, ask whether its evidence would still
appear if the reading were wrong, and what would look different if it were.

Four readings do not count as evidence:

- Code or a diff, as proof of what its author intended. Never cite it for that.
- A tidy justification laid over messy history, or an assumption that the author
  chose correctly followed by reasoning backward. Do neither.
- A repeated pattern, as a deliberate choice. It may be copying.
- A lack of mention, as proof that something was no concern.

## Answer

- **Conflict:** show the conflicting sources side by side with citations, and leave
  the call to the user.
- **Several stories:** when the record fits more than one, give each its evidence for
  and against, and force no winner.
- **Unknown:** report it with exactly what was searched, where and with which terms.
- **Out of reach:** data you could not get, through a missing tool, denied access,
  retention or deletion, is a coverage gap. Report it as that, never as a null result.
- **Sources line:** list each source searched, empty or skipped, with the reason,
  including each outside source that is `not here` or not checked.
- **Change to follow:** if one does, turn the findings into four lists: preserve,
  change, avoid and risk.
