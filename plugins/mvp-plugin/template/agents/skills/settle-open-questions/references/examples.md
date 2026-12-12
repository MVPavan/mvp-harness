> Optional example, not a required sequence or numerical quota. How to ask a question, and the
> record every run writes, come from `SKILL.md`; the product facts below are invented.

# Example: open scope

**User:** "Customers keep asking for better reports. What should we even build here?"

**Agent, before asking:** reads the code and support notes. Reports today are one CSV export
(`app/reports/export.py:12`); ten of fourteen tagged support tickets ask for a date filter, the
other four for a chart (`computed: scratchpad/tickets.py -> scratchpad/tickets.txt`). Those
facts become established rows. What to build is a choice no code settles, so it goes to the owner:

**Q1. First report change**: (a) add date and status filters to the CSV export: small, answers
ten of fourteen tickets; (b) an in-app report page with a date filter and a chart: larger,
answers all fourteen, adds a page to maintain; (c) a scheduled email of the export: small, answers none of the tickets
directly.
Recommended: (a), then decide on (b) from the next round of tickets. Reply yes to accept, or give yours.

The filters keep the export's existing access, so who may use it is not open.

**Q2. Whom to interview before deciding on (b)**: account admins or everyday users? It can wait:
it shapes only the later page, not the filters.
Recommended: account admins, the heaviest export users in the support notes. Reply yes to
accept, or give yours.

**User:** "Yes to Q1. Not sure about Q2 yet."

**Agent:** recomputes the open questions. Q2 does not change Q1's build, so it stops there and
writes the record:

| # | Question | Answer | Source | Confidence | Status |
|---|---|---|---|---|---|
| 1 | What reporting exists? | One CSV export, no filters. | code: app/reports/export.py:12 | high | established |
| 2 | What do tickets ask for? | Date filter 10 of 14, chart 4 of 14. | computed: scratchpad/tickets.py -> scratchpad/tickets.txt | high | established |
| 3 | First report change? | Date and status filters on the CSV export. | owner: "Yes to Q1." (2026-11-27) | | decided |
| 4 | Whom to interview before deciding on a report page? | Account admins. | agent: heaviest export users in the support notes | | proposed |

The report names row 4 as still `proposed` for the owner, and the run ends; planning the
filters is the plan playbook's.
