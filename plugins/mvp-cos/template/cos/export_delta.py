"""Deterministic post-review `.beads/issues.jsonl` bookkeeping delta verifier (Owner Ruling #3)."""

from __future__ import annotations

import json
import subprocess
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import Any

from pydantic import BaseModel, ConfigDict

from cos.review_actor import ReviewVerdictRecord


class ExportDeltaError(ValueError):
    """Raised when a post-review diff contains non-bookkeeping or unauthorized changes."""


class ApprovedBookkeepingExpectation(BaseModel):
    """Exact post-review bookkeeping mutations permitted without triggering a second code review."""

    model_config = ConfigDict(frozen=True, extra="forbid")

    reviewed_bead_id: str | None = None
    review_bead_id: str | None = None
    reviewer_actor: str | None = None
    expected_verdict_comment: str | None = None
    expected_close_reason: str | None = None
    expected_mirror_refs: dict[str, str] = {}

    @classmethod
    def from_verdict_record(
        cls,
        verdict: ReviewVerdictRecord,
        *,
        expected_mirror_refs: dict[str, str] | None = None,
    ) -> ApprovedBookkeepingExpectation:
        return cls(
            reviewed_bead_id=verdict.reviewed_bead_id,
            review_bead_id=verdict.review_bead_id,
            reviewer_actor=verdict.reviewer_actor,
            expected_verdict_comment=verdict.verdict_comment,
            expected_close_reason=verdict.close_reason,
            expected_mirror_refs=dict(expected_mirror_refs or {}),
        )


ALLOWED_REVIEW_BEAD_FIELDS = frozenset(
    {"status", "assignee", "closed_at", "close_reason", "updated_at", "started_at", "claimed_at"}
)
METADATA_ONLY_FIELDS = frozenset({"updated_at", "started_at", "claimed_at"})
ALLOWED_REVIEWED_BEAD_FIELDS = frozenset({"updated_at", "comments", "comment_count", "external_ref"})
ALLOWED_MIRROR_BEAD_FIELDS = frozenset({"updated_at", "external_ref"})
BEADS_JSONL_REL = ".beads/issues.jsonl"
REGULAR_FILE_MODE = "100644"


def _parse_jsonl(text: str) -> dict[str, dict[str, Any]]:
    rows: dict[str, dict[str, Any]] = {}
    for line_no, raw in enumerate(text.splitlines(), start=1):
        stripped = raw.strip()
        if not stripped:
            continue
        try:
            row = json.loads(stripped)
        except json.JSONDecodeError as exc:
            raise ExportDeltaError(f"malformed JSONL at line {line_no}: {exc}") from exc
        if not isinstance(row, dict) or "id" not in row:
            raise ExportDeltaError(f"missing bead id at JSONL line {line_no}")
        bead_id = str(row["id"])
        if bead_id in rows:
            raise ExportDeltaError(f"duplicate bead id {bead_id!r} in JSONL")
        rows[bead_id] = row
    return rows


def _changed_fields(before: Mapping[str, Any], after: Mapping[str, Any]) -> set[str]:
    changed: set[str] = set()
    for key in set(before) | set(after):
        if (key in before) != (key in after) or before.get(key) != after.get(key):
            changed.add(key)
    return changed


def _expects_transition(expectation: ApprovedBookkeepingExpectation) -> bool:
    return bool(
        (expectation.reviewed_bead_id and expectation.expected_verdict_comment)
        or (expectation.review_bead_id and expectation.expected_close_reason)
        or expectation.expected_mirror_refs
    )


def verify_post_review_export_delta(
    *,
    changed_paths: Sequence[str],
    before_jsonl: str,
    after_jsonl: str,
    expectation: ApprovedBookkeepingExpectation,
) -> list[str]:
    """Verify the sole post-review diff is a complete, exact `.beads/issues.jsonl` bookkeeping delta."""
    normalized_paths = [p.strip() for p in changed_paths if p.strip()]
    if not normalized_paths:
        if _expects_transition(expectation):
            raise ExportDeltaError("expected post-review bookkeeping export is absent")
        return []
    non_jsonl = [p for p in normalized_paths if p != BEADS_JSONL_REL]
    if non_jsonl:
        raise ExportDeltaError(
            f"post-review diff touches non-bookkeeping paths (re-review required): {non_jsonl}"
        )

    before_rows = _parse_jsonl(before_jsonl)
    after_rows = _parse_jsonl(after_jsonl)

    added_ids = sorted(set(after_rows) - set(before_rows))
    removed_ids = sorted(set(before_rows) - set(after_rows))
    if added_ids or removed_ids:
        raise ExportDeltaError(
            f"post-review export delta cannot add or remove beads (added={added_ids}, removed={removed_ids})"
        )

    expected_ids: set[str] = set(expectation.expected_mirror_refs)
    if expectation.reviewed_bead_id:
        expected_ids.add(expectation.reviewed_bead_id)
    if expectation.review_bead_id:
        expected_ids.add(expectation.review_bead_id)

    changed_ids: list[str] = []
    saw_verdict_comment = False
    saw_review_close = False
    observed_mirror_ids: set[str] = set()

    for bead_id in sorted(before_rows):
        b_row = before_rows[bead_id]
        a_row = after_rows[bead_id]
        if b_row == a_row:
            continue
        if bead_id not in expected_ids:
            raise ExportDeltaError(f"unexpected bead modified in post-review export: {bead_id!r}")

        diff_fields = _changed_fields(b_row, a_row)
        if diff_fields <= METADATA_ONLY_FIELDS:
            raise ExportDeltaError(
                f"metadata-only mutation on bead {bead_id!r} ({sorted(diff_fields)}) "
                "without matching verdict or mirror transition"
            )

        if bead_id == expectation.review_bead_id:
            disallowed = diff_fields - ALLOWED_REVIEW_BEAD_FIELDS
            if disallowed:
                raise ExportDeltaError(
                    f"unauthorized field edit on review bead {bead_id!r}: {sorted(disallowed)}"
                )
            if b_row.get("status") == "closed":
                raise ExportDeltaError(
                    f"review bead {bead_id!r} was already closed; reopening or mutating it is forbidden"
                )
            if expectation.reviewer_actor is not None and a_row.get("assignee") != expectation.reviewer_actor:
                raise ExportDeltaError(
                    f"review bead {bead_id!r} assignee {a_row.get('assignee')!r} != {expectation.reviewer_actor!r}"
                )
            if a_row.get("status") != "closed":
                raise ExportDeltaError(
                    f"incomplete review bead {bead_id!r} transition: expected 'closed', got {a_row.get('status')!r}"
                )
            if (
                expectation.expected_close_reason is None
                or a_row.get("close_reason") != expectation.expected_close_reason
            ):
                raise ExportDeltaError(
                    f"review bead {bead_id!r} close_reason {a_row.get('close_reason')!r} "
                    f"!= exact expected {expectation.expected_close_reason!r}"
                )
            saw_review_close = True

        elif bead_id == expectation.reviewed_bead_id:
            disallowed = diff_fields - ALLOWED_REVIEWED_BEAD_FIELDS
            if disallowed:
                raise ExportDeltaError(
                    f"unauthorized field edit on reviewed bead {bead_id!r}: {sorted(disallowed)}"
                )
            if "external_ref" in diff_fields:
                expected_ref = expectation.expected_mirror_refs.get(bead_id)
                if expected_ref is None or a_row.get("external_ref") != expected_ref:
                    raise ExportDeltaError(
                        f"unauthorized external_ref mutation on {bead_id!r}: {a_row.get('external_ref')!r}"
                    )
                observed_mirror_ids.add(bead_id)
            if "comment_count" in diff_fields:
                expected_count = len(list(a_row.get("comments") or []))
                if a_row.get("comment_count") != expected_count:
                    raise ExportDeltaError(
                        f"reviewed bead {bead_id!r} comment_count={a_row.get('comment_count')!r} "
                        f"!= len(comments)={expected_count}"
                    )
            if "comments" in diff_fields:
                b_comments = list(b_row.get("comments") or [])
                a_comments = list(a_row.get("comments") or [])
                if len(a_comments) <= len(b_comments) or a_comments[: len(b_comments)] != b_comments:
                    raise ExportDeltaError(
                        f"reviewed bead {bead_id!r} comments must be strictly append-only"
                    )
                new_comments = a_comments[len(b_comments) :]
                if len(new_comments) != 1:
                    raise ExportDeltaError(
                        f"expected exactly 1 appended review comment on {bead_id!r}, got {len(new_comments)}"
                    )
                comment = new_comments[0]
                if (
                    expectation.reviewer_actor is not None
                    and comment.get("author") != expectation.reviewer_actor
                ):
                    raise ExportDeltaError(
                        f"appended comment author {comment.get('author')!r} != {expectation.reviewer_actor!r}"
                    )
                if (
                    expectation.expected_verdict_comment is None
                    or comment.get("text") != expectation.expected_verdict_comment
                ):
                    raise ExportDeltaError(
                        f"appended comment text on {bead_id!r} does not exactly match approved verdict comment"
                    )
                saw_verdict_comment = True
            elif "comment_count" in diff_fields:
                raise ExportDeltaError(
                    f"reviewed bead {bead_id!r} mutated comment_count without appending comment"
                )

        else:
            disallowed = diff_fields - ALLOWED_MIRROR_BEAD_FIELDS
            if disallowed:
                raise ExportDeltaError(
                    f"unauthorized field edit on mirror bead {bead_id!r}: {sorted(disallowed)}"
                )
            expected_ref = expectation.expected_mirror_refs.get(bead_id)
            if "external_ref" not in diff_fields or a_row.get("external_ref") != expected_ref:
                raise ExportDeltaError(
                    f"mirror bead {bead_id!r} external_ref {a_row.get('external_ref')!r} != {expected_ref!r}"
                )
            observed_mirror_ids.add(bead_id)

        changed_ids.append(bead_id)

    # Require complete verdict and mirror export when transitions are expected
    if expectation.reviewed_bead_id and expectation.expected_verdict_comment and not saw_verdict_comment:
        raise ExportDeltaError(
            f"incomplete verdict export: expected comment missing on reviewed bead {expectation.reviewed_bead_id!r}"
        )
    if expectation.review_bead_id and expectation.expected_close_reason and not saw_review_close:
        raise ExportDeltaError(
            f"incomplete verdict export: expected close missing on review bead {expectation.review_bead_id!r}"
        )
    missing_mirrors = sorted(set(expectation.expected_mirror_refs) - observed_mirror_ids)
    if missing_mirrors:
        raise ExportDeltaError(
            f"incomplete mirror export: missing expected external_ref transitions for {missing_mirrors}"
        )

    return changed_ids


def _parse_git_raw_diff(raw_stdout: str) -> list[tuple[str, str, str]]:
    entries: list[tuple[str, str, str]] = []
    tokens = raw_stdout.split("\0")
    i = 0
    while i < len(tokens):
        meta = tokens[i]
        if not meta:
            i += 1
            continue
        if not meta.startswith(":"):
            raise ExportDeltaError(f"unexpected git diff --raw token: {meta!r}")
        parts = meta[1:].split()
        if len(parts) < 5 or i + 1 >= len(tokens):
            raise ExportDeltaError(f"malformed git diff --raw entry: {meta!r}")
        old_mode, new_mode, status = parts[0], parts[1], parts[4]
        path = tokens[i + 1]
        if status.startswith(("R", "C")):
            if i + 2 >= len(tokens):
                raise ExportDeltaError("truncated rename entry in git diff --raw")
            path2 = tokens[i + 2]
            entries.append((old_mode, new_mode, path))
            entries.append((old_mode, new_mode, path2))
            i += 3
        else:
            entries.append((old_mode, new_mode, path))
            i += 2
    return entries


def verify_git_post_review_export_delta(
    repo_root: Path,
    *,
    reviewed_ref: str,
    expectation: ApprovedBookkeepingExpectation,
    env: dict[str, str] | None = None,
) -> list[str]:
    """Verify staged index and working tree independently satisfy the complete bookkeeping exemption."""
    cached_proc = subprocess.run(
        ["git", "diff", "--cached", "--raw", "-z", reviewed_ref],
        cwd=str(repo_root),
        env=env,
        capture_output=True,
        text=True,
        timeout=20.0,
        check=False,
    )
    if cached_proc.returncode != 0:
        raise ExportDeltaError(f"git diff --cached --raw failed: {cached_proc.stderr.strip()}")
    work_proc = subprocess.run(
        ["git", "diff", "--raw", "-z", reviewed_ref],
        cwd=str(repo_root),
        env=env,
        capture_output=True,
        text=True,
        timeout=20.0,
        check=False,
    )
    if work_proc.returncode != 0:
        raise ExportDeltaError(f"git diff --raw failed: {work_proc.stderr.strip()}")
    untracked_proc = subprocess.run(
        ["git", "ls-files", "--others", "--exclude-standard", "-z"],
        cwd=str(repo_root),
        env=env,
        capture_output=True,
        text=True,
        timeout=20.0,
        check=False,
    )
    if untracked_proc.returncode != 0:
        raise ExportDeltaError(f"git ls-files failed: {untracked_proc.stderr.strip()}")

    cached_entries = _parse_git_raw_diff(cached_proc.stdout)
    work_entries = _parse_git_raw_diff(work_proc.stdout)
    untracked = [p for p in untracked_proc.stdout.split("\0") if p]

    all_paths: set[str] = set(untracked)
    for old_m, new_m, path in (*cached_entries, *work_entries):
        all_paths.add(path)
        if path == BEADS_JSONL_REL and (old_m != REGULAR_FILE_MODE or new_m != REGULAR_FILE_MODE):
            raise ExportDeltaError(
                f"disallowed mode change on {BEADS_JSONL_REL}: {old_m} -> {new_m}"
            )

    expects_transition = _expects_transition(expectation)

    if not all_paths:
        if expects_transition:
            raise ExportDeltaError(
                "expected post-review bookkeeping export is absent from staged and working trees"
            )
        return []
    non_jsonl = sorted(p for p in all_paths if p != BEADS_JSONL_REL)
    if non_jsonl:
        raise ExportDeltaError(
            f"post-review diff (staged/working/untracked) touches non-bookkeeping paths: {non_jsonl}"
        )

    if expects_transition and not cached_entries:
        raise ExportDeltaError(
            "expected post-review bookkeeping export must be staged in the Git index before commit"
        )

    show_base = subprocess.run(
        ["git", "show", f"{reviewed_ref}:{BEADS_JSONL_REL}"],
        cwd=str(repo_root),
        env=env,
        capture_output=True,
        text=True,
        timeout=20.0,
        check=False,
    )
    if show_base.returncode != 0:
        raise ExportDeltaError(
            f"cannot load baseline {reviewed_ref}:{BEADS_JSONL_REL}: {show_base.stderr.strip()}"
        )
    before_jsonl = show_base.stdout

    after_path = repo_root / BEADS_JSONL_REL
    if not after_path.is_file() or after_path.is_symlink():
        raise ExportDeltaError(f"missing or symlinked {BEADS_JSONL_REL}")
    work_jsonl = after_path.read_text(encoding="utf-8")

    # Validate staged candidate completely and require staged bytes == working-tree bytes (no split-brain)
    if cached_entries:
        show_staged = subprocess.run(
            ["git", "show", f":{BEADS_JSONL_REL}"],
            cwd=str(repo_root),
            env=env,
            capture_output=True,
            text=True,
            timeout=20.0,
            check=False,
        )
        if show_staged.returncode != 0:
            raise ExportDeltaError(
                f"cannot load staged :{BEADS_JSONL_REL}: {show_staged.stderr.strip()}"
            )
        if show_staged.stdout != work_jsonl:
            raise ExportDeltaError(
                "split-brain export rejected: staged .beads/issues.jsonl differs from working tree"
            )
        return verify_post_review_export_delta(
            changed_paths=[BEADS_JSONL_REL],
            before_jsonl=before_jsonl,
            after_jsonl=show_staged.stdout,
            expectation=expectation,
        )

    return verify_post_review_export_delta(
        changed_paths=[BEADS_JSONL_REL],
        before_jsonl=before_jsonl,
        after_jsonl=work_jsonl,
        expectation=expectation,
    )
