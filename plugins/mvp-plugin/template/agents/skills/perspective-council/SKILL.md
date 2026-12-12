---
name: perspective-council
description: Use only when the user explicitly requests a perspective council or war room. Answer ordinary decisions and critique requests without a council. A council of named models with a judge is `model-council`.
---

# Perspective Council

An explicitly requested council examines a consequential decision through distinct
lenses. Named model members and a judge belong to model-council instead.

## Resolve the council

A saved council never starts a run; only the user's request does.

1. Advisors, lenses, a chair or peer review named in the request override any
   saved council for this run.
2. A council named in the request is `[perspective.<name>]` in
   `.delegation/councils.local.toml` when that file exists, else in
   `.delegation/councils.toml`. Name not there: list the names that are and ask,
   or run no council and report it when nobody can answer.
3. No council named: use `default_perspective`. Without one, use the only
   `[perspective.*]` entry, or list the names and ask when there are several; when
   nobody can answer, run no council and report it.
4. No `[perspective.*]` entry: choose the scale and lenses below and dispatch on
   `delegation`'s `explorer` roster entry. Offer to save the result as a named
   council in either file, in the format of `delegation`'s
   `councils.example.toml`. Write it only on a yes.

A saved council sets the advisors with their lenses, the chair, and whether peer
review runs (`peer_review`, off when absent); peer reviewers use the advisors'
entries. Check it with `delegation`'s `models.py councils` before dispatching from
it. A lens outside the table below is taken at its name; ask when that is unclear.

## Choose the declared scale

Without a saved council, choose the scale here. For a focused council, select a small set of relevant opposing lenses and one
fresh synthesis pass. State membership and whether peer review is included before
dispatch. Full mode is five advisors, five anonymous peer reviews, then one chair;
use it when explicitly requested or covered by the agreed scope and budget.

| Lens | Contribution |
|---|---|
| Contrarian | Failure modes and neglected downside |
| First Principles | Actual problem and binding assumptions |
| Expansionist | Plausible upside and overlooked opportunity |
| Outsider | Missing explanations and assumed context |
| Executor | Feasibility and a concrete first step |

Frame the question neutrally with relevant facts, constraints and uncertainty.
Each advisor gets the same grounding plus its lens, and no other advisor output.
Sequential dispatch can preserve independence; simultaneity is not a requirement.
Require evidence and calibrated uncertainty rather than forcing certainty or
ignoring risks to perform a role.

When peer review is included, anonymize responses before reviewers compare their
reasoning and gaps. Give the fresh chair all responses and peer reviews, restoring
attribution where helpful. Deliver agreement, disagreements, blind spots,
recommendation and a practical next step. Agreement among agents is not
independent factual verification or automatic high confidence.

Dispatch advisors and the chair through the `delegation` skill. Never fill a
missing advisor's pass yourself: report it, and whether the chair saw an
incomplete set. Save a transcript only when requested; a council does not grant
implementation or external-message authority.
