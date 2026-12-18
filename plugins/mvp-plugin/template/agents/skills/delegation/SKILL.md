---
name: delegation
description: Use when handing work to another agent or model (an explorer, implementer, reviewer or critic) on any vendor, to choose its model, brief it, dispatch it and check its result. Work you do yourself needs none of this.
---

# Delegation

Every handoff to another agent or model goes through this skill. It decides who
works (role), on which model (roster) and through which vendor; the vendor's own
tools do the dispatching. Whether to delegate at all is shared policy and the
calling workflow's choice.

## Roles

| Role | Job | Access | Contract |
|---|---|---|---|
| explorer | finds and reports facts | read-only except its report file | `roles/explorer.md` |
| implementer | changes owned paths and runs the checks | owned paths; commits only if the brief grants it | `roles/implementer.md` |
| reviewer | checks work against its brief and acceptance | read-only except its report file | `roles/reviewer.md` |
| critic | challenges a plan, design or result independently | read-only except its report file | `roles/critic.md` |

The coordinator, the session that delegates, writes briefs, integrates results,
rules on findings and commits. Put the role's contract in the brief: a worker may
not load this skill. For COS or Project Lead worker assignments, include the
default-deny brief boundaries in `references/worker-brief-v1.md`.

## Roster

`.delegation/roster.toml` at the repository root, committed with the repository,
maps each role to a vendor, model and settings; start from `roster.example.toml`.
An optional git-ignored `.delegation/roster.local.toml` replaces it whole on that
machine: no per-role merge. A roster never holds credentials (keys, tokens,
secrets, private endpoints); `scripts/models.py roster` refuses them. A model the
owner names in the conversation overrides the roster for that dispatch.

No roster, or no entry for a role you need (unless the owner named a model
inline or a saved council supplies the seat's dispatch entry below): dispatch
nothing for that role. Write the entry with the owner from the example, then
check it with `models.py roster`; never pick a model yourself.

**Named councils (optional).** `.delegation/councils.toml`, committed, names
reusable councils for `model-council` (`[model.<name>]`) and `perspective-council`
(`[perspective.<name>]`); `councils.example.toml` shows the format. A git-ignored
`.delegation/councils.local.toml` replaces it whole on that machine, and may exist
without it. The credentials rule above applies. Neither file is needed to run a
council: write one only when the owner wants a council saved. Saved council seats
supply their own dispatch configuration (vendor, model and settings) while keeping
the `explorer` access contract and vendor checks, so dispatching a saved council
does not require a `[roles.explorer]` entry; `perspective-council` needs
`[roles.explorer]` only when no saved council or inline models are used. After any
change, and before dispatching from either file, run `python3 scripts/models.py councils`;
when it exits non-zero, dispatch nothing from them and report the failing lines.
If required council selections cannot be resolved (for example while the owner is
away), dispatch no council and report what is missing.

**Review eligibility.** A reviewer or critic must come from a model family
other than that of every author of the work it judges: the implementer, and
the coordinator if it edited the work. A same-family reviewer needs one of two
things: `same_family_review = "accepted"` at the top of the roster (the owner's
standing acceptance, for an owner on a single vendor) or the owner's explicit
approval for that dispatch. Otherwise ask the owner first.

Nobody can answer (an unattended run, or a brief that forbids asking), or the
owner declines: dispatch nothing for that role and tell the caller
`not dispatched: <role>, <why>`. The caller's own exit for missing review
applies; if it has none, its result is reported as not reviewed. Never take the
role yourself on work you wrote.

## Dispatch

Paths to `scripts/` and the `*.example.toml` files are relative to this skill's folder
(`.agents/skills/delegation/` here). Council members, advisors, chairs and judges go
out on the explorer contract, with the council brief's report format in place of
its return order; a pick-and-graft member's brief also permits writing its
candidate in its assigned location.

1. Read the role's contract, its dispatch entry (from `[roles.<role>]`, a saved
   council seat, or an inline override) and `vendors/<vendor>/dispatch.md`.
2. Check the model and settings against the vendor's current list as its file
   says. A value not on the list stops the dispatch: report it, never substitute
   a nearby one.
3. Brief: the role contract, outcome and the person's goal behind it, owned
   paths or read-only, constraints, acceptance checks, context pointers and
   report format. Copy into the brief any reference material the worker needs
   but cannot otherwise reach; point to the rest. Name the path of each
   principle whose situation holds for the work (`mvp-mode`'s Principles list);
   a reviewer or critic gets those the change falls under. Writers in a shared
   checkout preserve others' edits. Name what will show the work is finished: a
   command with its expected output, an artifact to inspect, or a report citing
   its sources. A unit with nothing to name is not scoped yet: narrow it or ask
   the owner, and dispatch nothing until then. When several workers follow one
   recipe, give them one shared read-only contract (the recipe, its verification
   and its limits) outside their write scope, not a diverging copy in each brief.
4. Dispatch through the vendor. Start each new worker in a fresh context window,
   not a fork of your conversation, so the brief carries everything it needs;
   fork only when the calling workflow asks for one, and send a follow-up to the
   same worker by resuming its session. Dispatch in the background when the
   runtime allows, and keep working or talking with the user while the worker
   runs; collect every result. Before dispatching a read-only worker whose only
   control is its brief (its vendor file says when), record a baseline:
   `git status --short` and a checksum of each path already modified or
   untracked.
5. A worker that stalls or loops gets stopped or replaced by the vendor's own
   means, under that vendor's rules on waiting. Decide from what it has produced
   so far, whatever its status text says. Retry according to why it failed: on
   a narrower unit after a context limit, on an unchanged brief after a lost
   connection, on another model after a tool error, and on a narrower unit when
   you cannot tell why. That other model comes from the roster or the owner under
   the rules above, so a reviewer or critic still comes from a different family.
   Two retries spent: drop the unit, plan the rest around it and report the drop.
6. Collect: record the model and settings the vendor reports actually ran, mark
   any it does not report as requested-but-unverified, and verify consequential
   claims against primary evidence before relying on them. Open what the worker
   changed or produced, its diff or artifact, instead of relying on its summary,
   and hold it to the evidence the brief named. For a worker with a baseline, a
   new or changed status line or checksum outside its report file is a
   discrepancy pending attribution: inspect it, report it as a breach when the
   worker made it, and leave in place a change you cannot attribute, since it
   may be another writer's. When other writers shared the checkout, say the
   check could not attribute such a change.

If your harness has its own subagent tool that can run the roster's model with
its settings, you may use it instead, under that harness's own rules on foreground
and background; it needs no vendor file.

## Vendors

| Vendor | Model list | File |
|---|---|---|
| T3 Code | T3's live catalog | `vendors/t3/dispatch.md` |
| Codex CLI | `python3 scripts/models.py refresh codex-cli` | `vendors/codex-cli/dispatch.md` |
| Claude CLI | `python3 scripts/models.py refresh claude-cli`, else a reviewed seed | `vendors/claude-cli/dispatch.md` |

`python3 scripts/models.py roster` checks every roster row: CLI rows against
their lists (`--shape` skips the lists), T3 rows for shape; `councils` checks
council entries the same way. A new vendor gets a folder whose `dispatch.md`
says how to list models, launch, follow up, keep a role read-only and read what
ran, plus a lister in `scripts/models.py` when the vendor has a machine-readable
list.
