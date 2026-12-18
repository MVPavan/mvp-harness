"""Two-step restricted reviewer-actor Beads helper (Owner Ruling #2, 2026-12-18).

Preserves `shipping` playbook's coordinator verdict rule while enabling distinct
reviewer-actor claim, idempotent verdict comment, and review-task close without
granting content reviewers broad tracker write authority.
"""

from __future__ import annotations

import hashlib
import json
import subprocess
from collections.abc import Collection, Sequence
from datetime import datetime
from pathlib import Path
from typing import Any

from pydantic import BaseModel, ConfigDict

from cos.contracts import (
    AttemptState,
    BriefV1,
    ContractError,
    EnrollmentV1,
    GrantOperation,
    GrantSpec,
    ReceiptV1,
    RoleKind,
    validate_brief_against_enrollment,
    validate_receipt_against_brief,
)


class ReviewActorError(RuntimeError):
    """Raised when a review claim or verdict recording violates actor or receipt bounds."""


class ReviewClaimRecord(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid")

    repo_root: str
    store_id: str
    review_bead_id: str
    reviewed_bead_id: str
    reviewer_actor: str
    author_actors: tuple[str, ...]
    author_families: tuple[str, ...]
    brief_digest: str
    claimed_at: datetime


class ReviewVerdictRecord(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid")

    review_bead_id: str
    reviewed_bead_id: str
    reviewer_actor: str
    brief_digest: str
    candidate_tree: str
    verdict_pass: bool
    verdict_key: str
    verdict_comment: str
    close_reason: str
    delegated_to_shipping: bool = False
    recorded_at: datetime


def _run_bd(
    args: list[str],
    *,
    repo_root: Path,
    env: dict[str, str],
    bd_bin: str = "bd",
    timeout_seconds: float = 30.0,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [bd_bin, *args],
        cwd=str(repo_root),
        env=env,
        capture_output=True,
        text=True,
        timeout=timeout_seconds,
        check=False,
    )


def _export_rows(repo_root: Path, *, env: dict[str, str], bd_bin: str = "bd") -> dict[str, dict[str, Any]]:
    proc = _run_bd(
        ["--readonly", "--directory", str(repo_root), "export"],
        repo_root=repo_root,
        env=env,
        bd_bin=bd_bin,
    )
    if proc.returncode != 0:
        raise ReviewActorError(f"bd --readonly export failed (rc={proc.returncode}): {proc.stderr.strip()}")
    rows: dict[str, dict[str, Any]] = {}
    for line in proc.stdout.splitlines():
        if line.strip():
            row = json.loads(line)
            rows[str(row["id"])] = row
    return rows


def _is_explicitly_linked(review_row: dict[str, Any], reviewed_row: dict[str, Any]) -> bool:
    review_id = str(review_row["id"])
    reviewed_id = str(reviewed_row["id"])
    if review_row.get("parent") == reviewed_id:
        return True
    for dep in review_row.get("dependencies", []) or []:
        if str(dep.get("depends_on_id", "")) == reviewed_id:
            return True
    for dep in reviewed_row.get("dependencies", []) or []:
        if str(dep.get("depends_on_id", "")) == review_id:
            return True
    return False


def _has_actor_bound_grant(
    brief: BriefV1,
    *,
    operation: GrantOperation,
    target: str,
    actor: str,
    now: datetime,
) -> bool:
    return any(
        g.operation == operation
        and g.target == target
        and g.actor == actor
        and g.expiry > now
        for g in brief.grants
    )


def claim_review_task(
    repo_root: Path,
    *,
    review_bead_id: str,
    reviewed_bead_id: str,
    brief: BriefV1,
    enrollment: EnrollmentV1,
    verified_senders: Collection[str],
    author_actors: Collection[str],
    author_families: Collection[str],
    reviewer_actor: str,
    env: dict[str, str],
    now: datetime,
    parent_grants: Sequence[GrantSpec] | None = None,
    claim_record_path: Path | None = None,
    bd_bin: str = "bd",
) -> ReviewClaimRecord:
    """Step 1 (`claim`): claim an open unclaimed review task under a distinct reviewer actor."""
    if not reviewer_actor.strip():
        raise ReviewActorError("reviewer_actor must be non-empty")
    if not author_actors:
        raise ReviewActorError("author_actors must be non-empty to enforce distinct reviewer identity")
    cleaned_families = tuple(sorted({f.strip().lower() for f in author_families if f.strip()}))
    if not cleaned_families:
        raise ReviewActorError("author_families must contain at least one non-empty model family")
    if reviewer_actor in author_actors:
        raise ReviewActorError(
            f"same-author review claim refused: reviewer_actor {reviewer_actor!r} is in author_actors"
        )
    if repo_root.resolve() != Path(enrollment.expected_root).resolve():
        raise ReviewActorError(
            f"repo_root mismatch: {repo_root.resolve()} != enrollment.expected_root {Path(enrollment.expected_root).resolve()}"
        )
    if brief.role != RoleKind.reviewer:
        raise ReviewActorError(f"claim requires reviewer BriefV1 (got role={brief.role.value!r})")
    if brief.bead_id != review_bead_id:
        raise ReviewActorError(
            f"brief.bead_id {brief.bead_id!r} does not match review_bead_id {review_bead_id!r}"
        )
    try:
        brief_digest = validate_brief_against_enrollment(
            brief,
            enrollment,
            verified_senders=verified_senders,
            now=now,
            parent_grants=parent_grants,
        )
    except ContractError as exc:
        raise ReviewActorError(f"invalid review dispatch brief: {exc}") from exc

    if not _has_actor_bound_grant(
        brief,
        operation=GrantOperation.review_claim,
        target=review_bead_id,
        actor=reviewer_actor,
        now=now,
    ):
        raise ReviewActorError(
            f"brief lacks unexpired review_claim grant for actor {reviewer_actor!r} targeting {review_bead_id!r}"
        )

    rows = _export_rows(repo_root, env=env, bd_bin=bd_bin)
    review_row = rows.get(review_bead_id)
    reviewed_row = rows.get(reviewed_bead_id)
    if review_row is None:
        raise ReviewActorError(f"review bead {review_bead_id!r} not found")
    if reviewed_row is None:
        raise ReviewActorError(f"reviewed bead {reviewed_bead_id!r} not found")
    if str(review_row.get("status", "")) != "open":
        raise ReviewActorError(
            f"review bead {review_bead_id!r} must be open (got {review_row.get('status')!r})"
        )
    if review_row.get("assignee"):
        raise ReviewActorError(
            f"review bead {review_bead_id!r} is already claimed by {review_row.get('assignee')!r}"
        )
    if str(reviewed_row.get("status", "")) != "review":
        raise ReviewActorError(
            f"reviewed bead {reviewed_bead_id!r} must be in 'review' state "
            f"(got {reviewed_row.get('status')!r})"
        )
    if not _is_explicitly_linked(review_row, reviewed_row):
        raise ReviewActorError(
            f"review bead {review_bead_id!r} has no explicit Beads link to reviewed bead {reviewed_bead_id!r}"
        )

    proc = _run_bd(
        ["--directory", str(repo_root), "update", review_bead_id, "--claim", "--actor", reviewer_actor],
        repo_root=repo_root,
        env=env,
        bd_bin=bd_bin,
    )
    if proc.returncode != 0:
        raise ReviewActorError(
            f"bd update --claim failed (rc={proc.returncode}): {(proc.stderr or proc.stdout).strip()}"
        )

    record = ReviewClaimRecord(
        repo_root=str(repo_root.resolve()),
        store_id=enrollment.tracker.store_id,
        review_bead_id=review_bead_id,
        reviewed_bead_id=reviewed_bead_id,
        reviewer_actor=reviewer_actor,
        author_actors=tuple(sorted(author_actors)),
        author_families=cleaned_families,
        brief_digest=brief_digest,
        claimed_at=now,
    )
    if claim_record_path is not None:
        claim_record_path.parent.mkdir(parents=True, exist_ok=True)
        claim_record_path.write_text(
            json.dumps(record.model_dump(mode="json"), sort_keys=True, indent=2) + "\n",
            encoding="utf-8",
        )
    return record


def load_claim_record(claim_record_path: Path) -> ReviewClaimRecord:
    return ReviewClaimRecord.model_validate_json(claim_record_path.read_text(encoding="utf-8"))


def record_review_verdict(
    repo_root: Path,
    *,
    claim_record: ReviewClaimRecord,
    brief: BriefV1,
    receipt: ReceiptV1,
    enrollment: EnrollmentV1,
    verified_senders: Collection[str],
    verdict_pass: bool,
    verdict_summary: str,
    expected_candidate_tree: str,
    parent_grants: Sequence[GrantSpec] | None = None,
    current_correction_rev: int = 0,
    shipping_coordinator_mode: bool = False,
    env: dict[str, str],
    now: datetime,
    bd_bin: str = "bd",
) -> ReviewVerdictRecord:
    """Step 2 (`record`): verify claim + receipt and idempotently post exact verdict + close."""
    summary_clean = verdict_summary.strip()
    if not summary_clean:
        raise ReviewActorError("verdict_summary must be non-empty")

    review_bead_id = claim_record.review_bead_id
    reviewed_bead_id = claim_record.reviewed_bead_id
    reviewer_actor = claim_record.reviewer_actor

    if str(repo_root.resolve()) != claim_record.repo_root:
        raise ReviewActorError(
            f"repo_root {repo_root.resolve()} != claimed repo_root {claim_record.repo_root}"
        )
    if enrollment.tracker.store_id != claim_record.store_id:
        raise ReviewActorError(
            f"store_id {enrollment.tracker.store_id!r} != claimed store_id {claim_record.store_id!r}"
        )
    if reviewer_actor in claim_record.author_actors:
        raise ReviewActorError("reviewer_actor collides with recorded author_actors")
    if brief.role != RoleKind.reviewer:
        raise ReviewActorError(f"record requires reviewer BriefV1 (got role={brief.role.value!r})")
    if brief.bead_id != review_bead_id:
        raise ReviewActorError(
            f"brief.bead_id {brief.bead_id!r} != claimed review_bead_id {review_bead_id!r}"
        )
    try:
        actual_brief_digest = validate_brief_against_enrollment(
            brief,
            enrollment,
            verified_senders=verified_senders,
            now=now,
            parent_grants=parent_grants,
        )
    except ContractError as exc:
        raise ReviewActorError(f"invalid review brief at record time: {exc}") from exc

    if actual_brief_digest != claim_record.brief_digest:
        raise ReviewActorError(
            "brief_digest mismatch between claim_record and record_review_verdict"
        )

    # Independently bind author_families from claim_record (never trust receipt alone)
    receipt_families = {f.strip().lower() for f in receipt.author_families}
    if not set(claim_record.author_families).issubset(receipt_families):
        raise ReviewActorError(
            f"receipt author_families {sorted(receipt_families)} omits independently recorded "
            f"author_families {list(claim_record.author_families)}"
        )
    if receipt.executed_model_family.strip().lower() in set(claim_record.author_families):
        raise ReviewActorError(
            f"same-family reviewer {receipt.executed_model_family!r} conflicts with independently "
            f"recorded author_families {list(claim_record.author_families)}"
        )

    try:
        validate_receipt_against_brief(
            receipt,
            brief,
            enrollment,
            current_correction_rev=current_correction_rev,
            require_cross_family_review=True,
            require_exact_correction_rev=True,
        )
    except ContractError as exc:
        raise ReviewActorError(f"receipt validation failed: {exc}") from exc

    if receipt.state != AttemptState.ready:
        raise ReviewActorError(f"review receipt must be in 'ready' state (got {receipt.state.value!r})")
    if receipt.tree != expected_candidate_tree:
        raise ReviewActorError(
            f"candidate tree mismatch: receipt.tree={receipt.tree!r} != expected={expected_candidate_tree!r}"
        )
    if receipt.actor != reviewer_actor:
        raise ReviewActorError(
            f"claimant identity mismatch: receipt.actor={receipt.actor!r} != reviewer_actor={reviewer_actor!r}"
        )
    if verdict_pass and not all(receipt.criteria_results.values()):
        raise ReviewActorError("cannot record PASS when receipt criteria_results contain failures")

    verdict_label = "PASS" if verdict_pass else "FAIL"
    # Bind complete verdict payload (including summary & model) to verdict_key
    key_material = (
        f"{actual_brief_digest}:{review_bead_id}:{reviewed_bead_id}:"
        f"{receipt.tree}:{verdict_label}:{receipt.executed_model}:{summary_clean}"
    )
    verdict_key = hashlib.sha256(key_material.encode("utf-8")).hexdigest()[:16]
    verdict_comment = (
        f"Review verdict: {verdict_label} | key={verdict_key} | tree={receipt.tree} | "
        f"model={receipt.executed_model} ({receipt.executed_model_family}) | {summary_clean}"
    )
    close_reason = f"{verdict_label} [{verdict_key}]: {summary_clean}"

    if shipping_coordinator_mode:
        return ReviewVerdictRecord(
            review_bead_id=review_bead_id,
            reviewed_bead_id=reviewed_bead_id,
            reviewer_actor=reviewer_actor,
            brief_digest=actual_brief_digest,
            candidate_tree=receipt.tree,
            verdict_pass=verdict_pass,
            verdict_key=verdict_key,
            verdict_comment=verdict_comment,
            close_reason=close_reason,
            delegated_to_shipping=True,
            recorded_at=now,
        )

    if not _has_actor_bound_grant(
        brief,
        operation=GrantOperation.review_record,
        target=review_bead_id,
        actor=reviewer_actor,
        now=now,
    ):
        raise ReviewActorError(
            f"brief lacks unexpired review_record grant for actor {reviewer_actor!r} targeting {review_bead_id!r}"
        )

    rows = _export_rows(repo_root, env=env, bd_bin=bd_bin)
    review_row = rows.get(review_bead_id)
    reviewed_row = rows.get(reviewed_bead_id)
    if review_row is None or reviewed_row is None:
        raise ReviewActorError("review or reviewed bead missing in live store")
    if not _is_explicitly_linked(review_row, reviewed_row):
        raise ReviewActorError(
            f"review bead {review_bead_id!r} is no longer explicitly linked to {reviewed_bead_id!r}"
        )
    if str(reviewed_row.get("status", "")) != "review":
        raise ReviewActorError(
            f"reviewed bead {reviewed_bead_id!r} must remain in 'review' state "
            f"(got {reviewed_row.get('status')!r})"
        )
    if review_row.get("assignee") != reviewer_actor:
        raise ReviewActorError(
            f"wrong-actor close refused: review bead {review_bead_id!r} claimed by "
            f"{review_row.get('assignee')!r}, not {reviewer_actor!r}"
        )
    review_status = str(review_row.get("status", ""))
    if review_status not in ("in_progress", "closed"):
        raise ReviewActorError(
            f"review bead {review_bead_id!r} must be in_progress (or closed with identical payload), "
            f"got {review_status!r}"
        )
    if review_status == "closed" and str(review_row.get("close_reason") or "") != close_reason:
        raise ReviewActorError(
            f"review bead {review_bead_id!r} already closed with a different close_reason "
            f"({review_row.get('close_reason')!r} != {close_reason!r})"
        )

    # Reject conflicting existing verdict comment for the same tree/actor; adopt ONLY exact match
    existing_comments = list(reviewed_row.get("comments") or [])
    matching_comments = [
        c
        for c in existing_comments
        if c.get("author") == reviewer_actor and f"tree={receipt.tree}" in str(c.get("text") or "")
    ]
    already_commented = False
    for c in matching_comments:
        if str(c.get("text") or "") == verdict_comment:
            already_commented = True
        else:
            raise ReviewActorError(
                f"conflicting verdict comment already exists on {reviewed_bead_id!r} for tree={receipt.tree}"
            )

    if review_status == "closed" and not already_commented:
        raise ReviewActorError(
            f"review bead {review_bead_id!r} is already closed without matching verdict comment on "
            f"{reviewed_bead_id!r}; refusing inconsistent partial adoption"
        )

    if not already_commented:
        c_proc = _run_bd(
            [
                "--directory",
                str(repo_root),
                "comments",
                "add",
                reviewed_bead_id,
                verdict_comment,
                "--actor",
                reviewer_actor,
            ],
            repo_root=repo_root,
            env=env,
            bd_bin=bd_bin,
        )
        if c_proc.returncode != 0:
            raise ReviewActorError(
                f"bd comments add failed (rc={c_proc.returncode}): {(c_proc.stderr or c_proc.stdout).strip()}"
            )

    if review_status != "closed":
        cl_proc = _run_bd(
            [
                "--directory",
                str(repo_root),
                "close",
                review_bead_id,
                "--reason",
                close_reason,
                "--actor",
                reviewer_actor,
            ],
            repo_root=repo_root,
            env=env,
            bd_bin=bd_bin,
        )
        if cl_proc.returncode != 0:
            raise ReviewActorError(
                f"bd close failed (rc={cl_proc.returncode}): {(cl_proc.stderr or cl_proc.stdout).strip()}"
            )

    return ReviewVerdictRecord(
        review_bead_id=review_bead_id,
        reviewed_bead_id=reviewed_bead_id,
        reviewer_actor=reviewer_actor,
        brief_digest=actual_brief_digest,
        candidate_tree=receipt.tree,
        verdict_pass=verdict_pass,
        verdict_key=verdict_key,
        verdict_comment=verdict_comment,
        close_reason=close_reason,
        delegated_to_shipping=False,
        recorded_at=now,
    )


def return_failed_review_to_in_progress(
    repo_root: Path,
    *,
    reviewed_bead_id: str,
    lead_actor: str,
    reason: str,
    env: dict[str, str],
    bd_bin: str = "bd",
) -> None:
    """Project Lead action returning a reviewed bead to `in_progress`, preserving existing notes."""
    if not lead_actor.strip():
        raise ReviewActorError("lead_actor must be non-empty")
    rows = _export_rows(repo_root, env=env, bd_bin=bd_bin)
    row = rows.get(reviewed_bead_id)
    if row is None:
        raise ReviewActorError(f"reviewed bead {reviewed_bead_id!r} not found")
    existing_notes = str(row.get("notes") or "").strip()
    addition = f"Returned to in_progress after failed review: {reason.strip()}"
    combined_notes = f"{existing_notes}\n{addition}" if existing_notes else addition

    proc = _run_bd(
        [
            "--directory",
            str(repo_root),
            "update",
            reviewed_bead_id,
            "--status",
            "in_progress",
            "--notes",
            combined_notes,
            "--actor",
            lead_actor,
        ],
        repo_root=repo_root,
        env=env,
        bd_bin=bd_bin,
    )
    if proc.returncode != 0:
        raise ReviewActorError(
            f"returning {reviewed_bead_id!r} to in_progress failed (rc={proc.returncode}): "
            f"{(proc.stderr or proc.stdout).strip()}"
        )
