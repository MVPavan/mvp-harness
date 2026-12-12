# Writing principles

## Routing and load

A pointer should name the material and the condition for reading it. Front-load
the trigger and distinguish the nearest competing workflow. Descriptions can
consume discovery context even when the body stays unloaded; exact exposure
depends on the harness and invocation metadata.

Keep common steps inline. Move substantial branch-specific material behind a
conditional pointer. Avoid chains of mandatory reads and duplicate policy owners.
Keep a concept's definition, rules and caveats together under one heading, so
reading one part brings the rest.
Manual entrypoints trade automatic discovery cost for a name the user remembers;
retain useful aliases as thin pointers rather than independent workflows.

If an agent ends a step early because later steps are in view, first sharpen
that step's completion criterion; only if that fails, hide the later steps
behind a real context boundary, such as a handoff or a subagent.

## Precision and discretion

Use observable conditions, explicit outputs and checkable completion criteria that
state how much the work must cover ("every caller checked").
State authority boundaries where a workflow could otherwise expand the task.
Match prescription to fragility: exact commands for deterministic contracts,
principles for choices that depend on context. Permit genuine exceptions with
clear conditions rather than appending vague qualifications to every rule.

Positive target behavior often helps explain a desired output; explicit
prohibitions remain appropriate for consequential boundaries. Neither form is
universally superior. Validate wording against the behavior at issue.

## Pruning

Keep what changes decisions: repository conventions, non-obvious failure modes,
required interfaces and operational invariants; drop lines that went stale when
the behaviour or facts they describe changed. Link to authoritative commands
and configuration instead of copying volatile facts. Remove redundant steps,
unsupported psychological claims and invented numerical thresholds. Familiar
terms can compress an explanation; coined labels need definitions and maintenance.
Remove instructions current models no longer need: double-checking or
re-verifying, a generic final verification step or verification subagent,
telling the model how to think, and filtering a review to high severity (ask for
every finding, then filter).

Judge savings by the full path an agent reads and the work it performs, not just
entrypoint length. A shorter prompt that loses a necessary check creates rework.
