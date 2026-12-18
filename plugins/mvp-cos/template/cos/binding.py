"""Pre-dispatch Project Lead binding verification, persistent quarantine, and live Beads revalidation."""

from __future__ import annotations

import fcntl
import json
import subprocess
from collections.abc import Callable, Collection, Sequence
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

from pydantic import BaseModel, ConfigDict, Field, field_validator

from cos.contracts import EnrollmentV1

BLOCKING_DEP_TYPES: frozenset[str] = frozenset({"blocks", "conditional-blocks", "waits-for"})


class BindingQuarantineError(RuntimeError):
    """Raised when a pinned Project Lead binding fails verification and is quarantined."""


class PreDispatchRevalidationError(RuntimeError):
    """Raised when live target .beads/ state or cross-project producer holds block dispatch."""


class LeadLiveObservation(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid")

    thread_id: str
    environment: str
    t3_project: str
    checkout_root: str
    beads_store_id: str
    profile_version: str
    pinned: bool
    is_idle: bool
    current_assignment_id: str | None = None


class QuarantineRecord(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid")

    logical_key: str
    thread_id: str
    reason: str
    quarantined_at: datetime
    replacement_requires_owner_auth: bool = True


class LeadBindingGuard:
    """Verifies pinned Lead bindings before every dispatch with persistent quarantine."""

    def __init__(self, state_path: Path | None = None) -> None:
        self._state_path = state_path
        self._quarantined: dict[str, QuarantineRecord] = {}
        self._load()

    def _lock_path(self) -> Path | None:
        return self._state_path.with_suffix(".lock") if self._state_path is not None else None

    def _load(self) -> None:
        if self._state_path is None or not self._state_path.is_file():
            return
        raw = json.loads(self._state_path.read_text(encoding="utf-8"))
        self._quarantined = {
            k: QuarantineRecord.model_validate(v) for k, v in raw.items()
        }

    def _save(self) -> None:
        if self._state_path is None:
            return
        self._state_path.parent.mkdir(parents=True, exist_ok=True)
        payload = {k: v.model_dump(mode="json") for k, v in sorted(self._quarantined.items())}
        tmp = self._state_path.with_suffix(".tmp")
        tmp.write_text(json.dumps(payload, sort_keys=True, indent=2) + "\n", encoding="utf-8")
        tmp.replace(self._state_path)

    def _with_lock(self, fn: Callable[[], None]) -> None:
        lock_p = self._lock_path()
        if lock_p is None:
            fn()
            return
        lock_p.parent.mkdir(parents=True, exist_ok=True)
        with lock_p.open("a+", encoding="utf-8") as fh:
            fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
            try:
                self._load()
                fn()
            finally:
                fcntl.flock(fh.fileno(), fcntl.LOCK_UN)

    @property
    def quarantined(self) -> dict[str, QuarantineRecord]:
        self._load()
        return dict(self._quarantined)

    def is_quarantined(self, logical_key: str) -> bool:
        self._load()
        return logical_key in self._quarantined

    def clear_quarantine_with_owner_auth(self, logical_key: str, *, owner_approval_id: str) -> None:
        if not owner_approval_id.strip():
            raise BindingQuarantineError("clearing quarantine requires a non-empty owner_approval_id")

        def _clear() -> None:
            self._quarantined.pop(logical_key, None)
            self._save()

        self._with_lock(_clear)

    def verify_before_dispatch(
        self,
        enrollment: EnrollmentV1,
        observation: LeadLiveObservation,
        *,
        compatible_profile_versions: Collection[str],
        expected_assignment_id: str | None,
        now: datetime,
    ) -> None:
        def _verify() -> None:
            if enrollment.logical_key in self._quarantined:
                rec = self._quarantined[enrollment.logical_key]
                raise BindingQuarantineError(
                    f"lead for {enrollment.logical_key!r} is already quarantined ({rec.reason}); "
                    "explicit owner authorization is required before replacement"
                )
            binding = enrollment.lead_binding
            if binding is None:
                raise BindingQuarantineError(
                    f"enrollment {enrollment.logical_key!r} has no configured lead_binding"
                )
            if not binding.pinned:
                raise BindingQuarantineError(
                    f"enrollment {enrollment.logical_key!r} lead_binding.pinned must be True"
                )

            def _quarantine(reason: str) -> None:
                self._quarantined[enrollment.logical_key] = QuarantineRecord(
                    logical_key=enrollment.logical_key,
                    thread_id=observation.thread_id,
                    reason=reason,
                    quarantined_at=now,
                )
                self._save()
                raise BindingQuarantineError(
                    f"quarantined lead binding for {enrollment.logical_key!r}: {reason}"
                )

            if not observation.pinned:
                _quarantine("observed lead thread is not permanently pinned")
            if observation.thread_id != binding.thread_id:
                _quarantine(f"thread_id mismatch ({observation.thread_id!r} != {binding.thread_id!r})")
            if observation.environment != enrollment.environment:
                _quarantine(
                    f"environment mismatch ({observation.environment!r} != {enrollment.environment!r})"
                )
            if observation.t3_project != enrollment.t3_project:
                _quarantine(
                    f"t3_project mismatch ({observation.t3_project!r} != {enrollment.t3_project!r})"
                )
            if Path(observation.checkout_root).resolve() != Path(enrollment.expected_root).resolve():
                _quarantine(
                    f"checkout_root mismatch ({observation.checkout_root!r} != {enrollment.expected_root!r})"
                )
            if observation.beads_store_id != enrollment.tracker.store_id:
                _quarantine(
                    f"beads_store_id mismatch ({observation.beads_store_id!r} != {enrollment.tracker.store_id!r})"
                )
            if observation.profile_version not in compatible_profile_versions:
                _quarantine(
                    f"incompatible mvp-plugin profile_version {observation.profile_version!r}"
                )
            if observation.current_assignment_id != expected_assignment_id:
                _quarantine(
                    f"assignment state mismatch ({observation.current_assignment_id!r} != {expected_assignment_id!r})"
                )
            if not observation.is_idle:
                _quarantine("lead thread is not idle")

        self._with_lock(_verify)


class LiveBeadState(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid")

    bead_id: str
    status: str
    assignee: str | None = None
    acceptance_criteria: str = ""
    unresolved_blockers: tuple[str, ...] = ()
    defer_until: datetime | None = None
    external_ref: str | None = None


class ProducerHoldRecord(BaseModel):
    """Private cross-project producer-criterion hold (never overloads external_ref)."""

    model_config = ConfigDict(frozen=True, extra="forbid")

    producer_project: str
    criterion: str
    required_artifact_revision: str
    accepted_artifact_revision: str | None = None
    consumer_project: str
    consumer_bead_id: str
    verified_at: datetime | None = None
    max_age_seconds: int = Field(default=3600, ge=1)

    @field_validator("verified_at")
    @classmethod
    def _require_tz_aware(cls, v: datetime | None) -> datetime | None:
        if v is not None and (v.tzinfo is None or v.utcoffset() is None):
            raise ValueError("verified_at must be timezone-aware")
        return v

    @field_validator(
        "producer_project",
        "criterion",
        "required_artifact_revision",
        "consumer_project",
        "consumer_bead_id",
    )
    @classmethod
    def _nonempty(cls, v: str) -> str:
        if not v.strip():
            raise ValueError("producer hold field must be non-empty")
        return v.strip()

    def is_satisfied(self, now: datetime) -> bool:
        if self.accepted_artifact_revision != self.required_artifact_revision:
            return False
        if self.verified_at is None:
            return False
        age = (now - self.verified_at).total_seconds()
        return 0 <= age <= self.max_age_seconds


def _parse_iso_dt(raw: Any) -> datetime | None:
    if not raw or not isinstance(raw, str):
        return None
    text = raw.strip()
    if not text:
        return None
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    dt = datetime.fromisoformat(text)
    if dt.tzinfo is None:
        return dt.replace(tzinfo=UTC)
    return dt


def load_live_bead_from_bd(
    repo_root: Path,
    bead_id: str,
    *,
    env: dict[str, str],
    bd_bin: str = "bd",
    timeout_seconds: float = 30.0,
) -> LiveBeadState | None:
    """Query live target `.beads/` read-only via `bd --readonly export` (never `bd show`).

    Follows `bd 1.3.0` readiness semantics: `blocks`, `conditional-blocks`, and `waits-for`
    block readiness when the dependency is unclosed; an open `parent-child` epic/parent does
    NOT block its child.
    """
    proc = subprocess.run(
        [bd_bin, "--readonly", "--directory", str(repo_root), "export"],
        cwd=str(repo_root),
        env=env,
        capture_output=True,
        text=True,
        timeout=timeout_seconds,
        check=False,
    )
    if proc.returncode != 0:
        raise PreDispatchRevalidationError(
            f"live bd --readonly export failed in {repo_root}: {proc.stderr.strip()}"
        )
    rows: dict[str, dict[str, Any]] = {}
    for line in proc.stdout.splitlines():
        if line.strip():
            row = json.loads(line)
            rows[str(row["id"])] = row
    target = rows.get(bead_id)
    if target is None:
        return None

    def _direct_blockers(row: dict[str, Any]) -> list[str]:
        found: list[str] = []
        for dep in row.get("dependencies", []) or []:
            dep_type = str(dep.get("type") or "blocks")
            if dep_type in BLOCKING_DEP_TYPES:
                dep_id = str(dep.get("depends_on_id") or "")
                dep_row = rows.get(dep_id)
                if dep_id and (dep_row is None or dep_row.get("status") != "closed"):
                    found.append(dep_id)
        return found

    def _parent_ids(row: dict[str, Any]) -> list[str]:
        pids: list[str] = []
        p = row.get("parent")
        if isinstance(p, str) and p.strip():
            pids.append(p.strip())
        for dep in row.get("dependencies", []) or []:
            if str(dep.get("type") or "") == "parent-child":
                pid = str(dep.get("depends_on_id") or "").strip()
                if pid:
                    pids.append(pid)
        return pids

    blockers: set[str] = set(_direct_blockers(target))
    # Inherit blocked-ancestor readiness per capabilities-1.3.0.md:54-65:
    # an unblocked open parent does NOT block its child, whereas a blocked ancestor DOES.
    visited: set[str] = {bead_id}
    queue = _parent_ids(target)
    while queue:
        anc_id = queue.pop(0)
        if anc_id in visited:
            continue
        visited.add(anc_id)
        anc_row = rows.get(anc_id)
        if anc_row is None:
            continue
        anc_blockers = _direct_blockers(anc_row)
        if anc_blockers:
            blockers.update(f"ancestor:{anc_id}<-{b}" for b in anc_blockers)
        if str(anc_row.get("status") or "") == "blocked":
            blockers.add(f"ancestor-blocked:{anc_id}")
        queue.extend(_parent_ids(anc_row))

    return LiveBeadState(
        bead_id=bead_id,
        status=str(target.get("status", "")),
        assignee=target.get("assignee") or None,
        acceptance_criteria=str(target.get("acceptance_criteria") or ""),
        unresolved_blockers=tuple(sorted(blockers)),
        defer_until=_parse_iso_dt(target.get("defer_until")),
        external_ref=target.get("external_ref") or None,
    )


def revalidate_live_target_beads(
    bead_id: str,
    *,
    consumer_project: str,
    consumer_project_aliases: Sequence[str],
    live_loader: Callable[[str], LiveBeadState | None],
    expected_actor: str,
    producer_holds: Sequence[ProducerHoldRecord],
    require_acceptance: bool = True,
    now: datetime,
) -> LiveBeadState:
    """Revalidate live target `.beads/` eligibility, claim ownership, and project-qualified holds."""
    live = live_loader(bead_id)
    if live is None:
        raise PreDispatchRevalidationError(f"bead {bead_id!r} not found in live target .beads/")
    if live.status not in ("open", "in_progress"):
        raise PreDispatchRevalidationError(
            f"bead {bead_id!r} is not dispatch-eligible (live status={live.status!r})"
        )
    if live.defer_until is not None and live.defer_until > now:
        raise PreDispatchRevalidationError(
            f"bead {bead_id!r} is deferred until {live.defer_until.isoformat()}"
        )
    if live.assignee is not None and live.assignee != expected_actor:
        raise PreDispatchRevalidationError(
            f"bead {bead_id!r} is claimed by foreign actor {live.assignee!r} (expected {expected_actor!r})"
        )
    if live.unresolved_blockers:
        raise PreDispatchRevalidationError(
            f"bead {bead_id!r} has live unresolved blockers: {list(live.unresolved_blockers)}"
        )
    if require_acceptance and not live.acceptance_criteria.strip():
        raise PreDispatchRevalidationError(
            f"bead {bead_id!r} lacks acceptance criteria in live target .beads/"
        )
    valid_consumer_keys = {consumer_project, *consumer_project_aliases}
    for hold in producer_holds:
        if (
            hold.consumer_project in valid_consumer_keys
            and hold.consumer_bead_id == bead_id
            and not hold.is_satisfied(now)
        ):
            raise PreDispatchRevalidationError(
                f"bead {consumer_project}:{bead_id} blocked by unsatisfied/stale cross-project "
                f"producer hold ({hold.producer_project}:{hold.criterion} requires "
                f"{hold.required_artifact_revision!r}, observed {hold.accepted_artifact_revision!r})"
            )
    return live
