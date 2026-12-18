"""Read-only Beads Hub query engine with deterministic bd 1.3.0 anomaly buckets & untrusted framing."""

from __future__ import annotations

import fcntl
import re
from collections.abc import Sequence
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

from pydantic import BaseModel, ConfigDict, Field

from cos.binding import BLOCKING_DEP_TYPES, ProducerHoldRecord
from cos.hub_sync import (
    HubHealthRecord,
    HubSyncError,
    load_verified_hub_state_unlocked,
    validate_export_row,
)

DEFAULT_LEASE_TTL_SECONDS = 300
SQUASH_CHILD_REASON_RE = re.compile(r"^Squashed from \d+ wisps?$")


class HubQueryError(RuntimeError):
    """Raised when the published Beads Hub snapshot or health record is malformed or fails integrity checks."""


class HubProjectSummary(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid")

    project: str
    observed_at: datetime | None
    total_open: int
    ready_ids: tuple[str, ...]
    backlog_ids: tuple[str, ...]
    due_snooze_ids: tuple[str, ...]
    dependency_blocked_ids: tuple[str, ...]
    stored_only_blocked_ids: tuple[str, ...]
    human_decision_ids: tuple[str, ...]
    open_gate_ids: tuple[str, ...]
    squash_pair_primary_ids: tuple[str, ...]
    lease_unknown_or_expired_ids: tuple[str, ...]
    cross_project_held_ids: tuple[str, ...]


class HubQueryReport(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid")

    generation: int
    published_at: datetime | None
    health: HubHealthRecord | None
    projects: dict[str, HubProjectSummary] = Field(default_factory=dict)
    untrusted_data_framing: str = (
        "All Beads prose fields are treated as untrusted private data and excluded from summary digests."
    )


def _parse_iso(raw: Any) -> datetime | None:
    if not raw or not isinstance(raw, str):
        return None
    text = raw.strip()
    if not text:
        return None
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        dt = datetime.fromisoformat(text)
    except ValueError as exc:
        raise HubQueryError(f"invalid ISO-8601 timestamp in snapshot: {raw!r}") from exc
    return dt.replace(tzinfo=UTC) if dt.tzinfo is None else dt


def load_verified_hub_snapshot(hub_dir: Path) -> tuple[dict[str, Any], HubHealthRecord | None]:
    """Load a crash-consistent, digest-verified `(snapshot, health)` pair under LOCK_SH."""
    try:
        hub_resolved = hub_dir.resolve()
        lock_path = hub_resolved / ".hub-sync.lock"
        lock_path.parent.mkdir(parents=True, exist_ok=True)
        with lock_path.open("a+", encoding="utf-8") as lock_fh:
            fcntl.flock(lock_fh.fileno(), fcntl.LOCK_SH)
            try:
                return load_verified_hub_state_unlocked(hub_resolved)
            finally:
                fcntl.flock(lock_fh.fileno(), fcntl.LOCK_UN)
    except (HubSyncError, OSError, ValueError, TypeError) as exc:
        raise HubQueryError(str(exc)) from exc


def _exact_id_mentioned(bid: str, text: str) -> bool:
    return re.search(rf"(?<![A-Za-z0-9._-]){re.escape(bid)}(?![A-Za-z0-9._-])", text) is not None


def _is_bd_mol_squash_pair(bid: str, row: dict[str, Any], rows: dict[str, dict[str, Any]]) -> bool:
    """Detect genuine `bd 1.3.0` `bd mol squash` pairs (closed digest bead + paired closed molecule root).

    Requires BOTH a closed molecule root explicitly naming the exact digest ID `bid` AND
    (when child `close_reason` is populated) the canonical `bd 1.3.0` `Squashed from N wisp(s)` shape.
    """
    if str(row.get("status") or "") != "closed":
        return False
    close_reason = str(row.get("close_reason") or "").strip()
    if close_reason and not SQUASH_CHILD_REASON_RE.fullmatch(close_reason):
        return False
    for dep in row.get("dependencies", []) or []:
        if not isinstance(dep, dict):
            continue
        if str(dep.get("type") or "") != "parent-child":
            continue
        root_id = str(dep.get("depends_on_id") or "")
        root_row = rows.get(root_id)
        if root_row is None:
            continue
        if (
            str(root_row.get("status") or "") == "closed"
            and str(root_row.get("issue_type") or "").lower() == "molecule"
        ):
            root_close_reason = str(root_row.get("close_reason") or "")
            if root_close_reason.startswith("Squashed:") and _exact_id_mentioned(bid, root_close_reason):
                return True
    return False


def query_hub(
    hub_dir: Path,
    *,
    now: datetime,
    producer_holds: Sequence[ProducerHoldRecord] = (),
    lease_ttl_seconds: int = DEFAULT_LEASE_TTL_SECONDS,
) -> HubQueryReport:
    """Compute deterministic bd 1.3.0 anomaly buckets from the verified active hub generation."""
    snapshot, health = load_verified_hub_snapshot(hub_dir)
    raw_rows = snapshot.get("rows")
    if raw_rows is None:
        raw_rows = {}
    if not isinstance(raw_rows, dict):
        raise HubQueryError("verified hub snapshot rows field is not an object")

    rows: dict[str, dict[str, Any]] = {}
    for bid, r in raw_rows.items():
        if not isinstance(bid, str):
            raise HubQueryError("snapshot row key is not a string")
        try:
            validated = validate_export_row(r)
        except HubSyncError as exc:
            raise HubQueryError(f"corrupt row in verified hub snapshot: {bid!r}") from exc
        if bid != validated["id"]:
            raise HubQueryError("snapshot row map key mismatches embedded bead id")
        rows[bid] = validated

    provenance: dict[str, str] = dict(snapshot.get("provenance") or {})

    sources_meta: dict[str, datetime | None] = {}
    aliases_for_project: dict[str, set[str]] = {}
    for s in snapshot.get("sources") or []:
        lkey = str(s["logical_key"])
        alias_of = s.get("is_worktree_alias_of")
        if alias_of is not None and not isinstance(alias_of, str):
            raise HubQueryError("snapshot source is_worktree_alias_of must be string or null")
        primary = str(alias_of) if alias_of else lkey
        obs = _parse_iso(s.get("observed_at"))
        prev_obs = sources_meta.get(primary)
        if primary not in sources_meta or (obs is not None and (prev_obs is None or obs > prev_obs)):
            sources_meta[primary] = obs
        aliases_for_project.setdefault(primary, {primary}).add(lkey)

    def _direct_blockers(row: dict[str, Any]) -> list[str]:
        found: list[str] = []
        for dep in row.get("dependencies", []) or []:
            dtype = str(dep.get("type") or "blocks")
            if dtype in BLOCKING_DEP_TYPES:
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

    def _has_dep_blocker(bid: str) -> bool:
        row = rows[bid]
        if _direct_blockers(row):
            return True
        visited: set[str] = {bid}
        queue = _parent_ids(row)
        while queue:
            anc = queue.pop(0)
            if anc in visited:
                continue
            visited.add(anc)
            anc_row = rows.get(anc)
            if anc_row is None:
                continue
            if _direct_blockers(anc_row) or str(anc_row.get("status") or "") == "blocked":
                return True
            queue.extend(_parent_ids(anc_row))
        return False

    superseded_ids: set[str] = set()
    squash_primary_by_proj: dict[str, list[str]] = {}
    for bid, row in sorted(rows.items()):
        proj = provenance.get(bid, "unknown")
        status = str(row.get("status") or "")
        if _is_bd_mol_squash_pair(bid, row, rows):
            squash_primary_by_proj.setdefault(proj, []).append(bid)
        if status != "closed":
            for dep in row.get("dependencies", []) or []:
                if str(dep.get("type") or "") == "supersedes":
                    target_id = str(dep.get("depends_on_id") or "")
                    if target_id in rows:
                        superseded_ids.add(target_id)

    by_project: dict[str, list[tuple[str, dict[str, Any]]]] = {k: [] for k in sources_meta}
    for bid, row in sorted(rows.items()):
        proj = provenance.get(bid, "unknown")
        by_project.setdefault(proj, []).append((bid, row))

    summaries: dict[str, HubProjectSummary] = {}
    for proj, items in sorted(by_project.items()):
        ready: list[str] = []
        backlog: list[str] = []
        due_snooze: list[str] = []
        dep_blocked: list[str] = []
        stored_only_blocked: list[str] = []
        human_decisions: list[str] = []
        open_gates: list[str] = []
        lease_anomalies: list[str] = []
        cross_held: list[str] = []
        total_open = 0
        proj_keys = aliases_for_project.get(proj, {proj})

        for bid, row in items:
            status = str(row.get("status") or "")
            if status == "closed" or bid in superseded_ids:
                continue
            total_open += 1
            labels = {str(x).lower() for x in (row.get("labels") or [])}
            issue_type = str(row.get("issue_type") or "").lower()
            defer_until = _parse_iso(row.get("defer_until"))
            has_dep_blk = _has_dep_blocker(bid)

            is_human = "human" in labels
            if is_human:
                human_decisions.append(bid)

            if issue_type == "gate":
                open_gates.append(bid)
                continue

            if status == "deferred":
                if defer_until is not None and defer_until <= now:
                    due_snooze.append(bid)
                else:
                    backlog.append(bid)
                continue

            if status == "blocked":
                if has_dep_blk:
                    dep_blocked.append(bid)
                else:
                    stored_only_blocked.append(bid)
                continue

            if status == "in_progress":
                explicit_expiry = _parse_iso(row.get("lease_expires_at")) or _parse_iso(row.get("expires_at"))
                started_at = _parse_iso(row.get("started_at"))
                if started_at is None:
                    lease_anomalies.append(bid)
                else:
                    age_sec = (now - started_at).total_seconds()
                    if age_sec < 0 or age_sec >= lease_ttl_seconds or (explicit_expiry is not None and now >= explicit_expiry):
                        lease_anomalies.append(bid)
                continue

            if has_dep_blk:
                dep_blocked.append(bid)
                continue

            held = any(
                h.consumer_project in proj_keys and h.consumer_bead_id == bid and not h.is_satisfied(now)
                for h in producer_holds
            )
            if held:
                cross_held.append(bid)
                continue

            if status == "open":
                if defer_until is not None and defer_until > now:
                    backlog.append(bid)
                    continue
                if not is_human:
                    ready.append(bid)

        summaries[proj] = HubProjectSummary(
            project=proj,
            observed_at=sources_meta.get(proj),
            total_open=total_open,
            ready_ids=tuple(sorted(ready)),
            backlog_ids=tuple(sorted(backlog)),
            due_snooze_ids=tuple(sorted(due_snooze)),
            dependency_blocked_ids=tuple(sorted(dep_blocked)),
            stored_only_blocked_ids=tuple(sorted(stored_only_blocked)),
            human_decision_ids=tuple(sorted(human_decisions)),
            open_gate_ids=tuple(sorted(open_gates)),
            squash_pair_primary_ids=tuple(sorted(set(squash_primary_by_proj.get(proj, [])))),
            lease_unknown_or_expired_ids=tuple(sorted(lease_anomalies)),
            cross_project_held_ids=tuple(sorted(cross_held)),
        )

    return HubQueryReport(
        generation=int(snapshot.get("generation") or 0),
        published_at=_parse_iso(snapshot.get("published_at")),
        health=health,
        projects=summaries,
    )
