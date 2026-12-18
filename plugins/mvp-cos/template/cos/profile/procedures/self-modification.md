# Self-Modification & Confused-Authority Guard

when: a task modifies the canonical harness workshop or `<cos-home>` itself.

## Steps

1. Enforce `cos.effects.enforce_self_modification_guard(...)` before dispatching:
   - Pin `BriefV1.control_version` to a previously approved control version distinct from candidate edits.
   - Verify that grant records and verification evidence storage paths lie strictly outside every candidate write scope.
   - Prepend the worker role-precedence header demoting repository supervisor rules to project content under test.
2. Require fresh cross-family review on the exact candidate tree before acceptance.
3. Activate new harness versions only after independent verification passes on the control environment.
