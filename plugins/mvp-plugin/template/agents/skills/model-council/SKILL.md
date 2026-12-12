---
name: model-council
description: Use only on an explicit request for a council of named models or agents with a judge, never by itself; a yes in words to one counts. It can also turn candidates into one artifact, picked and grafted. Usually one critic review is enough, and ordinary `settle-open-questions` needs no council; two module designs to weigh is `codebase-design`, and two to try is `prototype`.
---

# Model Council

Run the same task through user-selected independent members, then a selected
judge. Preserve every member's full report and the judge's consolidation.

Resolve members and judge in this order, then dispatch them through `delegation`.
A saved council never starts a run; only the user's request does.

1. Members or a judge named in this request or its existing explicit selections
   override any saved council for this run. Ask only for a missing choice.
2. A council named in the request is `[model.<name>]` in
   `.delegation/councils.local.toml` when that file exists, else in
   `.delegation/councils.toml`. Name not there: list the names that are and ask.
3. No council named: use `default_model`. Without one, use the only `[model.*]`
   entry, or list the names and ask when there are several.
4. No `[model.*]` entry: ask for the members and the judge, and offer to save them
   as a named council in either file, in the format of `delegation`'s
   `councils.example.toml`. Write it only on a yes.

Check a saved council with `delegation`'s `models.py councils` before dispatching
from it, and say which council, members and judge are running. Ask about an
unreachable member. Where a choice is missing and nobody can answer, run no
council and report what is missing.

1. Write one common brief: question, relevant source pointers, constraints,
   acceptance and report format. Use a neutral brief without preferred conclusions.
   Ask each member for its strongest answer, not a hedge toward what a panel might
   favour: differences between members are the evidence.
2. Give each member that brief independently. Parallelism is useful but optional;
   isolation means members do not see one another's answers. Save full attributed
   reports under the supplied run directory or `scratchpad/council/<topic>/`.
3. Give a fresh judge the brief and all attributed reports. Request a synthesis
   of agreement, disputes, evidence, best-supported conclusion and uncovered gaps.
   Majority agreement is not proof; the judge may favor a supported minority view.
4. Deliver a concise consolidation, member-position summaries and paths to every
   full report. Include full text inline when requested, rather than discarding it.

**One artifact.** When the requester wants one built artifact from the members, not an
answer, follow `references/pick-and-graft.md` as well.

Record actual model identities where the runtime provides evidence. A failed
member gets bounded safe recovery; report any missing member and whether the
judge saw an incomplete council. Never backfill a member with your own answer.
No judge can run: no consolidation; deliver the members' reports and say the
council is incomplete.
A council-only request does not authorize implementing its recommendations.
