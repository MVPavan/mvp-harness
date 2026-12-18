"""Versioned COS v1 contracts (EnrollmentV1, BriefV1, ReceiptV1) and authority validators."""

from __future__ import annotations

import hashlib
import json
from collections.abc import Collection, Sequence
from datetime import datetime
from enum import StrEnum
from typing import Any, Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator


class ContractError(ValueError):
    """Raised when a COS contract, grant, or receipt violates authority invariants."""


class AllowedRoute(StrEnum):
    local_read = "local_read"
    shared_scout = "shared_scout"
    pinned_lead = "pinned_lead"
    opt_in_worktree = "opt_in_worktree"


class AttemptState(StrEnum):
    ready = "ready"
    uncertain = "uncertain"
    blocked = "blocked"
    needs_escalation = "needs_escalation"
    stale_input = "stale_input"
    cancelled = "cancelled"


class FreshContextReason(StrEnum):
    unrelated_new_topic = "unrelated_new_topic"
    stale_or_confused_warm_context = "stale_or_confused_warm_context"


class GrantOperation(StrEnum):
    """Explicit operation-specific grant vocabulary (never a generic `publish` boolean)."""

    branch_push = "branch_push"
    pr_create = "pr_create"
    pr_mirror_enrol = "pr_mirror_enrol"
    pr_comment = "pr_comment"
    pr_merge = "pr_merge"
    tracker_write = "tracker_write"
    review_claim = "review_claim"
    review_record = "review_record"
    worktree_create = "worktree_create"
    worktree_remove = "worktree_remove"
    local_commit = "local_commit"
    subagent_delegate = "subagent_delegate"


class RoleKind(StrEnum):
    cos = "cos"
    project_lead = "project_lead"
    scout = "scout"
    implementer = "implementer"
    reviewer = "reviewer"
    critic = "critic"


class AttendanceMode(StrEnum):
    attended = "attended"
    away = "away"


class InputMode(StrEnum):
    readonly = "readonly"
    readwrite = "readwrite"


class EffectOutcome(StrEnum):
    confirmed = "confirmed"
    absent = "absent"
    failed = "failed"
    uncertain = "uncertain"


READONLY_ROLES: frozenset[RoleKind] = frozenset({RoleKind.scout, RoleKind.reviewer, RoleKind.critic})
ROLE_ALLOWED_GRANTS: dict[RoleKind, frozenset[GrantOperation]] = {
    # COS never receives direct target-repo write, commit, tracker, or worktree grants.
    RoleKind.cos: frozenset({GrantOperation.subagent_delegate}),
    RoleKind.project_lead: frozenset(GrantOperation),
    RoleKind.implementer: frozenset(
        {GrantOperation.local_commit, GrantOperation.branch_push, GrantOperation.pr_create}
    ),
    # Scouts and critics are strictly zero-grant read-only roles.
    RoleKind.scout: frozenset(),
    RoleKind.critic: frozenset(),
    # Reviewers authorize only the restricted two-step helper operations, never direct shell tracker writes.
    RoleKind.reviewer: frozenset({GrantOperation.review_claim, GrantOperation.review_record}),
}

MODEL_FAMILY_PREFIXES: tuple[tuple[str, str], ...] = (
    ("claude", "anthropic"),
    ("gpt-", "openai"),
    ("o1", "openai"),
    ("o3", "openai"),
    ("o4", "openai"),
    ("codex", "openai"),
    ("gemini", "google"),
)


def infer_model_family(model_name: str) -> str | None:
    lowered = model_name.strip().lower()
    for prefix, family in MODEL_FAMILY_PREFIXES:
        if lowered.startswith(prefix) or f"/{prefix}" in lowered:
            return family
    return None


def _require_nonempty(value: str, field_name: str) -> str:
    stripped = value.strip()
    if not stripped:
        raise ValueError(f"{field_name} must be non-empty")
    return stripped


def _require_tz_aware(value: datetime, field_name: str) -> datetime:
    if value.tzinfo is None or value.utcoffset() is None:
        raise ValueError(f"{field_name} must be timezone-aware (UTC ISO-8601)")
    return value


class _StrictModel(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid")


class ForgeIdentity(_StrictModel):
    host: str
    account: str
    node_id: str

    @field_validator("host", "account", "node_id")
    @classmethod
    def _nonempty(cls, v: str) -> str:
        return _require_nonempty(v, "forge field")


class TrackerIdentity(_StrictModel):
    kind: Literal["beads"] = "beads"
    store_id: str
    authoritative_clone: str

    @field_validator("store_id", "authoritative_clone")
    @classmethod
    def _nonempty(cls, v: str) -> str:
        return _require_nonempty(v, "tracker field")


class LeadBinding(_StrictModel):
    thread_id: str
    provider: str
    model: str
    profile_version: str
    pinned: bool = True

    @field_validator("thread_id", "provider", "model", "profile_version")
    @classmethod
    def _nonempty(cls, v: str) -> str:
        return _require_nonempty(v, "lead_binding field")


class FreshnessBudget(_StrictModel):
    hub_max_age_seconds: int = Field(ge=1)
    forge_max_age_seconds: int = Field(ge=1)


class EnrollmentV1(_StrictModel):
    schema_version: Literal["1.0"] = "1.0"
    logical_key: str
    environment: str
    t3_project: str
    expected_root: str
    repo_identity: str
    forge: ForgeIdentity
    tracker: TrackerIdentity
    binary_digest: str
    policy_version: str
    allowed_routes: tuple[AllowedRoute, ...]
    # Explicit boolean required (no default) so omitted writer-switch status fails closed.
    writer_switch_enabled: bool
    scout_verified_providers: tuple[str, ...] = ()
    lead_binding: LeadBinding | None = None
    freshness_budget: FreshnessBudget

    @field_validator(
        "logical_key",
        "environment",
        "t3_project",
        "expected_root",
        "repo_identity",
        "binary_digest",
        "policy_version",
    )
    @classmethod
    def _nonempty(cls, v: str) -> str:
        return _require_nonempty(v, "enrollment field")

    @model_validator(mode="after")
    def _check_route_invariants(self) -> EnrollmentV1:
        if AllowedRoute.shared_scout in self.allowed_routes:
            if self.writer_switch_enabled:
                raise ValueError(
                    "direct shared_scout route is forbidden on writer-switch clones (Phase 0 0B ruling)"
                )
            if not self.scout_verified_providers:
                raise ValueError(
                    "shared_scout route requires at least one Phase 0 0A-0B verified provider "
                    "in scout_verified_providers"
                )
        return self


class InputRef(_StrictModel):
    path_or_ref: str
    kind: str
    mode: InputMode
    digest: str

    @field_validator("path_or_ref", "kind", "digest")
    @classmethod
    def _nonempty(cls, v: str) -> str:
        return _require_nonempty(v, "input field")


class CriterionSpec(_StrictModel):
    id: str
    outcome: str
    proof_id: str

    @field_validator("id", "outcome", "proof_id")
    @classmethod
    def _nonempty(cls, v: str) -> str:
        return _require_nonempty(v, "criterion field")


class GrantSpec(_StrictModel):
    source: str
    actor: str
    operation: GrantOperation
    target: str
    scope: str
    expiry: datetime
    workflow_caller: str | None = None
    explicit_opt_in: bool = False

    @field_validator("source", "actor", "target", "scope")
    @classmethod
    def _nonempty(cls, v: str) -> str:
        return _require_nonempty(v, "grant field")

    @field_validator("expiry")
    @classmethod
    def _aware_expiry(cls, v: datetime) -> datetime:
        return _require_tz_aware(v, "expiry")


class ProofSpec(_StrictModel):
    id: str
    cwd: str
    argv_or_inspection: tuple[str, ...]
    expected_signal: str
    negative_control: str

    @field_validator("id", "cwd", "expected_signal", "negative_control")
    @classmethod
    def _nonempty(cls, v: str) -> str:
        return _require_nonempty(v, "proof field")

    @model_validator(mode="after")
    def _nonempty_argv(self) -> ProofSpec:
        if not self.argv_or_inspection:
            raise ValueError("argv_or_inspection must contain at least one element")
        return self


class BriefV1(_StrictModel):
    schema_version: Literal["1.0"] = "1.0"
    request_id: str
    task_id: str
    parent_id: str | None = None
    bead_id: str | None = None
    revision: int = Field(ge=1)
    attempt_id: str
    return_to: str
    sender_id: str
    role: RoleKind
    purpose: str
    attendance: AttendanceMode
    enrollment_ref: str
    branch: str
    base_sha: str
    inputs: tuple[InputRef, ...]
    policy_digest: str
    profile_digest: str
    contract_digest: str
    authorized_intent_or_ref: str
    intent_digest: str
    cos_spec: str
    local_addendum: str = ""
    criteria: tuple[CriterionSpec, ...]
    exclusions: tuple[str, ...] = ()
    dependencies: tuple[str, ...] = ()
    stop_conditions: tuple[str, ...] = ()
    grants: tuple[GrantSpec, ...] = ()
    roster_ref: str
    proofs: tuple[ProofSpec, ...]
    deadline: datetime
    fresh_context: bool = False
    fresh_context_reason: FreshContextReason | None = None
    scout_provider: str | None = None
    control_version: str | None = None
    role_precedence_header: str | None = None

    @field_validator(
        "request_id",
        "task_id",
        "attempt_id",
        "return_to",
        "sender_id",
        "purpose",
        "enrollment_ref",
        "branch",
        "base_sha",
        "policy_digest",
        "profile_digest",
        "contract_digest",
        "authorized_intent_or_ref",
        "intent_digest",
        "cos_spec",
        "roster_ref",
    )
    @classmethod
    def _nonempty(cls, v: str) -> str:
        return _require_nonempty(v, "brief field")

    @field_validator("deadline")
    @classmethod
    def _aware_deadline(cls, v: datetime) -> datetime:
        return _require_tz_aware(v, "deadline")

    @model_validator(mode="after")
    def _validate_structure(self) -> BriefV1:
        proof_ids = {p.id for p in self.proofs}
        for c in self.criteria:
            if c.proof_id not in proof_ids:
                raise ValueError(f"criterion {c.id!r} references unknown proof_id {c.proof_id!r}")
        if self.fresh_context and self.fresh_context_reason is None:
            raise ValueError("fresh_context=True requires a valid FreshContextReason")
        if not self.fresh_context and self.fresh_context_reason is not None:
            raise ValueError("fresh_context_reason may only be set when fresh_context=True")
        return self


class CheckResult(_StrictModel):
    id: str
    subject: str
    exit: int
    observed_signal: str
    evidence_ref: str
    digest: str

    @field_validator("id", "subject", "observed_signal", "evidence_ref", "digest")
    @classmethod
    def _nonempty(cls, v: str) -> str:
        return _require_nonempty(v, "check field")


class EffectRecord(_StrictModel):
    operation_id: str
    target: str
    outcome: EffectOutcome
    readback: str

    @field_validator("operation_id", "target", "readback")
    @classmethod
    def _nonempty(cls, v: str) -> str:
        return _require_nonempty(v, "effect field")


class ReceiptV1(_StrictModel):
    schema_version: Literal["1.0"] = "1.0"
    task_id: str
    revision: int = Field(ge=1)
    attempt_id: str
    brief_digest: str
    acked_correction_rev: int = Field(ge=0)
    actual_environment: str
    actual_project: str
    actual_root: str
    actual_base_sha: str
    actual_input_digest: str
    actor: str
    executed_model: str
    executed_model_family: str
    executed_options: dict[str, Any] = Field(default_factory=dict)
    state: AttemptState
    produced_result_id: str
    integrated_result_id: str
    tree: str
    head: str | None = None
    author_families: tuple[str, ...]
    checks: tuple[CheckResult, ...] = ()
    criteria_results: dict[str, bool] = Field(default_factory=dict)
    review_ref: str | None = None
    effects: tuple[EffectRecord, ...] = ()
    pending: tuple[str, ...] = ()
    next_owner: str

    @field_validator(
        "task_id",
        "attempt_id",
        "brief_digest",
        "actual_environment",
        "actual_project",
        "actual_root",
        "actual_base_sha",
        "actual_input_digest",
        "actor",
        "executed_model",
        "executed_model_family",
        "produced_result_id",
        "integrated_result_id",
        "tree",
        "next_owner",
    )
    @classmethod
    def _nonempty(cls, v: str) -> str:
        return _require_nonempty(v, "receipt field")

    @field_validator("author_families")
    @classmethod
    def _nonempty_family_entries(cls, v: tuple[str, ...]) -> tuple[str, ...]:
        cleaned: list[str] = []
        for item in v:
            stripped = item.strip()
            if not stripped:
                raise ValueError("author_families entries must be non-empty")
            cleaned.append(stripped)
        return tuple(cleaned)

    @model_validator(mode="after")
    def _unique_check_ids(self) -> ReceiptV1:
        seen: set[str] = set()
        for chk in self.checks:
            if chk.id in seen:
                raise ValueError(f"duplicate CheckResult id {chk.id!r} in receipt")
            seen.add(chk.id)
        return self


def canonical_json(model: BaseModel) -> str:
    payload = model.model_dump(mode="json")
    return json.dumps(payload, sort_keys=True, separators=(",", ":"), ensure_ascii=True)


def compute_brief_digest(brief: BriefV1) -> str:
    return hashlib.sha256(canonical_json(brief).encode("utf-8")).hexdigest()


def compute_inputs_digest(inputs: Sequence[InputRef]) -> str:
    serialized = json.dumps(
        [item.model_dump(mode="json") for item in inputs],
        sort_keys=True,
        separators=(",", ":"),
        ensure_ascii=True,
    )
    return hashlib.sha256(serialized.encode("utf-8")).hexdigest()


def validate_caller_grant_policy(grant: GrantSpec) -> None:
    """Enforce caller-sensitive grant boundaries across pr, autopilot-full, and babysit."""
    caller = (grant.workflow_caller or "").strip().lower()
    if caller == "autopilot-full" and grant.operation in (
        GrantOperation.pr_mirror_enrol,
        GrantOperation.pr_merge,
    ):
        raise ContractError(f"autopilot-full caller forbids {grant.operation.value} grant")
    if caller == "babysit":
        if grant.operation == GrantOperation.pr_merge:
            raise ContractError("babysit caller forbids pr_merge grant")
        if grant.scope == "check" or grant.scope.startswith("check:"):
            raise ContractError(
                f"babysit check scope is read-only and forbids grant {grant.operation.value!r}"
            )
    if caller == "pr" and grant.operation == GrantOperation.pr_mirror_enrol and not grant.explicit_opt_in:
        raise ContractError("pr caller requires explicit_opt_in=True for pr_mirror_enrol")


def validate_grant_narrowing(
    parent_grants: Sequence[GrantSpec],
    child_grants: Sequence[GrantSpec],
    *,
    now: datetime,
) -> None:
    """Verify every child grant is strictly contained within an unexpired parent grant.

    Preserves caller provenance (`workflow_caller`) and never allows escalating `explicit_opt_in`.
    """
    _require_tz_aware(now, "now")
    for child in child_grants:
        validate_caller_grant_policy(child)
        if child.expiry <= now:
            raise ContractError(f"child grant {child.operation.value} on {child.target!r} is expired")
        matched = False
        for parent in parent_grants:
            if parent.expiry <= now:
                continue
            caller_preserved = (
                parent.workflow_caller is None or child.workflow_caller == parent.workflow_caller
            )
            opt_in_narrowed = (not child.explicit_opt_in) or parent.explicit_opt_in
            if (
                parent.operation == child.operation
                and parent.target == child.target
                and (parent.scope == child.scope or child.scope.startswith(f"{parent.scope}:"))
                and child.expiry <= parent.expiry
                and caller_preserved
                and opt_in_narrowed
            ):
                matched = True
                break
        if not matched:
            raise ContractError(
                f"child grant {child.operation.value} ({child.target}/{child.scope}) "
                "is not narrowed from any active parent grant"
            )


def _required_route_for_role(role: RoleKind) -> AllowedRoute:
    if role == RoleKind.scout:
        return AllowedRoute.shared_scout
    if role == RoleKind.cos:
        return AllowedRoute.local_read
    return AllowedRoute.pinned_lead


def validate_brief_against_enrollment(
    brief: BriefV1,
    enrollment: EnrollmentV1,
    *,
    verified_senders: Collection[str],
    now: datetime,
    parent_grants: Sequence[GrantSpec] | None = None,
) -> str:
    """Validate a BriefV1 against its EnrollmentV1 and return its canonical digest."""
    _require_tz_aware(now, "now")
    if brief.sender_id not in verified_senders:
        raise ContractError(f"unverified sender_id: {brief.sender_id!r}")
    if brief.enrollment_ref != enrollment.logical_key:
        raise ContractError(
            f"enrollment_ref {brief.enrollment_ref!r} != enrollment.logical_key {enrollment.logical_key!r}"
        )
    if brief.deadline <= now:
        raise ContractError("brief deadline has already expired")

    needed_route = _required_route_for_role(brief.role)
    if needed_route not in enrollment.allowed_routes:
        raise ContractError(
            f"route {needed_route.value!r} is not enabled in enrollment {enrollment.logical_key!r}"
        )
    if brief.role == RoleKind.scout:
        if enrollment.writer_switch_enabled:
            raise ContractError("direct shared_scout dispatch refused on writer-switch clone")
        if not brief.scout_provider or brief.scout_provider not in enrollment.scout_verified_providers:
            raise ContractError(
                f"scout_provider {brief.scout_provider!r} is not in verified scout_verified_providers "
                f"{enrollment.scout_verified_providers!r}"
            )

    allowed_ops = ROLE_ALLOWED_GRANTS[brief.role]
    if brief.role in READONLY_ROLES:
        for inp in brief.inputs:
            if inp.mode != InputMode.readonly:
                raise ContractError(
                    f"read-only role {brief.role.value!r} cannot receive readwrite input {inp.path_or_ref!r}"
                )

    for grant in brief.grants:
        if grant.operation not in allowed_ops:
            raise ContractError(
                f"role {brief.role.value!r} cannot hold grant {grant.operation.value!r}"
            )
        validate_caller_grant_policy(grant)
        if grant.expiry <= now:
            raise ContractError(f"grant {grant.operation.value} on {grant.target!r} is expired")
        if (
            grant.operation in (GrantOperation.worktree_create, GrantOperation.worktree_remove)
            and AllowedRoute.opt_in_worktree not in enrollment.allowed_routes
        ):
            raise ContractError(
                f"{grant.operation.value} grant refused when opt_in_worktree route is disabled"
            )

    # Non-root dispatches with parent_id MUST provide parent_grants for narrowing check.
    if brief.parent_id is not None and parent_grants is None and brief.grants:
        raise ContractError("child brief with parent_id and grants requires parent_grants narrowing check")
    if parent_grants is not None:
        validate_grant_narrowing(parent_grants, brief.grants, now=now)

    return compute_brief_digest(brief)


def validate_receipt_against_brief(
    receipt: ReceiptV1,
    brief: BriefV1,
    enrollment: EnrollmentV1,
    *,
    current_correction_rev: int = 0,
    require_cross_family_review: bool = False,
    require_exact_correction_rev: bool = True,
) -> None:
    """Verify a ReceiptV1 matches its BriefV1, EnrollmentV1, correction rev, and evidence bounds."""
    expected_digest = compute_brief_digest(brief)
    if receipt.task_id != brief.task_id:
        raise ContractError(f"receipt task_id {receipt.task_id!r} != brief {brief.task_id!r}")
    if receipt.revision != brief.revision:
        raise ContractError(f"receipt revision {receipt.revision} != brief {brief.revision}")
    if receipt.attempt_id != brief.attempt_id:
        raise ContractError(f"receipt attempt_id {receipt.attempt_id!r} != brief {brief.attempt_id!r}")
    if receipt.brief_digest != expected_digest:
        raise ContractError("receipt brief_digest does not match canonical BriefV1 digest")
    if require_exact_correction_rev:
        if receipt.acked_correction_rev != current_correction_rev:
            raise ContractError(
                f"correction rev mismatch: acked_correction_rev={receipt.acked_correction_rev} "
                f"!= current_correction_rev={current_correction_rev}"
            )
    elif receipt.acked_correction_rev < current_correction_rev:
        raise ContractError(
            f"stale receipt: acked_correction_rev={receipt.acked_correction_rev} "
            f"< current_correction_rev={current_correction_rev}"
        )
    if receipt.actual_environment != enrollment.environment:
        raise ContractError(
            f"environment mismatch: {receipt.actual_environment!r} != {enrollment.environment!r}"
        )
    if receipt.actual_project != enrollment.t3_project:
        raise ContractError(
            f"project mismatch: {receipt.actual_project!r} != {enrollment.t3_project!r}"
        )
    if receipt.actual_root != enrollment.expected_root:
        raise ContractError(
            f"root mismatch: {receipt.actual_root!r} != {enrollment.expected_root!r}"
        )
    if receipt.actual_base_sha != brief.base_sha:
        raise ContractError(
            f"base_sha mismatch: {receipt.actual_base_sha!r} != {brief.base_sha!r}"
        )
    expected_input_digest = compute_inputs_digest(brief.inputs)
    if receipt.actual_input_digest != expected_input_digest:
        raise ContractError("actual_input_digest does not match authorized BriefV1 inputs")

    inferred_family = infer_model_family(receipt.executed_model)
    if inferred_family is not None and inferred_family != receipt.executed_model_family.strip().lower():
        raise ContractError(
            f"inconsistent executed_model {receipt.executed_model!r} vs "
            f"executed_model_family {receipt.executed_model_family!r} (expected {inferred_family!r})"
        )

    if brief.role in READONLY_ROLES and receipt.effects:
        raise ContractError(
            f"read-only role {brief.role.value!r} reported unauthorized effects: "
            f"{[e.operation_id for e in receipt.effects]}"
        )

    if receipt.state == AttemptState.ready:
        required_criteria = {c.id for c in brief.criteria}
        missing = required_criteria - set(receipt.criteria_results)
        if missing:
            raise ContractError(f"ready receipt missing criteria results: {sorted(missing)}")
        failed = [cid for cid in required_criteria if not receipt.criteria_results[cid]]
        if failed:
            raise ContractError(f"ready receipt reports failed criteria: {sorted(failed)}")
        checks_by_id = {chk.id: chk for chk in receipt.checks}
        proofs_by_id = {p.id: p for p in brief.proofs}
        required_proofs = set(proofs_by_id)
        missing_proofs = required_proofs - set(checks_by_id)
        if missing_proofs:
            raise ContractError(f"ready receipt missing proof checks: {sorted(missing_proofs)}")
        for pid in required_proofs:
            chk = checks_by_id[pid]
            if chk.exit != 0:
                raise ContractError(
                    f"ready receipt has non-zero exit ({chk.exit}) on required proof {pid!r}"
                )
            expected_sig = proofs_by_id[pid].expected_signal
            if chk.observed_signal.strip() != expected_sig.strip():
                raise ContractError(
                    f"ready receipt proof {pid!r} observed_signal {chk.observed_signal!r} "
                    f"!= exact expected_signal {expected_sig!r}"
                )

    if require_cross_family_review:
        if receipt.state != AttemptState.ready:
            raise ContractError(
                f"review receipt must be in 'ready' state (got {receipt.state.value!r})"
            )
        if not receipt.author_families:
            raise ContractError("review receipt must declare non-empty author_families")
        if receipt.executed_model_family.strip().lower() in {
            f.strip().lower() for f in receipt.author_families
        }:
            raise ContractError(
                f"same-family reviewer {receipt.executed_model_family!r} cannot judge author families "
                f"{receipt.author_families!r}"
            )
        if not (receipt.produced_result_id == receipt.integrated_result_id == receipt.tree):
            raise ContractError(
                f"candidate/integrated/tree mismatch: produced={receipt.produced_result_id!r}, "
                f"integrated={receipt.integrated_result_id!r}, tree={receipt.tree!r}"
            )
