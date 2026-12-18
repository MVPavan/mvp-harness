"""Zero-spawn portfolio status digest integrating Beads Hub, Producer Holds, and Forge Cache (C2.3)."""

from __future__ import annotations

from collections.abc import Mapping
from datetime import UTC, datetime
from pathlib import Path

from pydantic import BaseModel, ConfigDict, Field, ValidationError, field_validator

from cos.dependencies import ProducerHoldStore
from cos.forge_cache import (
    DeliveryAlert,
    ForgeCacheStore,
    ForgeItemV1,
    ForgeStatusReport,
    ForgeValidationError,
    QuarantineReason,
    RepoStatusEntry,
    parse_utc_iso,
)
from cos.hub_query import HubProjectSummary, HubQueryError, HubQueryReport, query_hub
from cos.hub_sync import ALLOWED_HUB_FAILURE_CODES, LOGICAL_KEY_RE


class ProjectPortfolioEntry(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid")

    project: str
    repo_node_id: str
    hub_observed_at: datetime | None
    hub_overdue: bool
    hub_summary: HubProjectSummary | None
    forge_status: str
    forge_cursor: str | None
    forge_overdue: bool
    active_forge_items: tuple[ForgeItemV1, ...] = ()

    @field_validator("forge_cursor")
    @classmethod
    def _valid_cursor(cls, v: str | None) -> str | None:
        if v is not None:
            parse_utc_iso(v)
        return v


class PortfolioDigestV1(BaseModel):
    """Strictly metadata-only zero-spawn COS portfolio digest (zero raw untrusted prose)."""

    model_config = ConfigDict(frozen=True, extra="forbid")

    schema_version: str = "1.0"
    generated_at: datetime
    hub_available: bool = True
    hub_generation: int
    hub_last_attempt_ok: bool | None
    hub_expected_sources: tuple[str, ...] = ()
    hub_observed_sources: tuple[str, ...] = ()
    hub_failed_sources: dict[str, str] = Field(default_factory=dict)
    forge_overdue: bool
    pending_unacked_alerts: tuple[DeliveryAlert, ...] = ()
    projects: dict[str, ProjectPortfolioEntry] = Field(default_factory=dict)
    untrusted_data_notice: str = (
        "Metadata-only digest: zero raw GitHub titles, bodies, comments, branch names, logs, or raw errors."
    )

    @field_validator("hub_failed_sources")
    @classmethod
    def _valid_failed_codes(cls, v: dict[str, str]) -> dict[str, str]:
        for k, code in v.items():
            if not LOGICAL_KEY_RE.fullmatch(k):
                raise ValueError(f"disallowed hub_failed_sources key: {k!r}")
            if code not in ALLOWED_HUB_FAILURE_CODES:
                raise ValueError(f"disallowed hub_failed_sources code: {code!r}")
        return v


def build_portfolio_digest(
    *,
    hub_dir: Path,
    forge_cache_dir: Path,
    hold_store_path: Path,
    project_to_repo: Mapping[str, tuple[str, str]],
    now: datetime,
    hub_max_age_seconds: int = 900,
    forge_max_age_seconds: int = 900,
) -> PortfolioDigestV1:
    """Build the complete COS portfolio digest strictly from local verified views (zero spawns).

    Corrupt or invalid partitions fail closed as explicitly unavailable rather than leaking
    unvalidated persisted strings into the digest.
    """
    now_utc = now.astimezone(UTC)
    holds_available = True
    holds = []
    try:
        holds = ProducerHoldStore(hold_store_path).list_holds()
    except (OSError, UnicodeDecodeError, ValueError, TypeError, ValidationError):
        holds_available = False

    hub_available = holds_available
    hub_report: HubQueryReport | None = None
    if holds_available:
        try:
            hub_report = query_hub(hub_dir, now=now_utc, producer_holds=holds)
        except HubQueryError:
            hub_available = False

    expected_repos = {node_id: slug for node_id, slug in project_to_repo.values()}
    forge_store = ForgeCacheStore(forge_cache_dir, expected_repos=expected_repos)
    now_iso = now_utc.strftime("%Y-%m-%dT%H:%M:%SZ")
    try:
        forge_status, active_items = forge_store.read_snapshot(
            now_iso=now_iso, max_age_seconds=forge_max_age_seconds
        )
    except (ForgeValidationError, UnicodeDecodeError, ValueError, OSError):
        forge_status = ForgeStatusReport(
            checked_at=now_iso,
            last_run_at=None,
            overdue=True,
            repos={
                node_id: RepoStatusEntry(
                    repo_node_id=node_id,
                    repo_slug=slug,
                    status="quarantined_error",
                    quarantine_reason=QuarantineReason.invalid_payload,
                    cursor=None,
                    last_success_at=None,
                    overdue=True,
                )
                for node_id, slug in sorted(expected_repos.items())
            },
            pending_unacked_alerts=(),
        )
        active_items = []
    items_by_repo: dict[str, list[ForgeItemV1]] = {}
    for item in active_items:
        items_by_repo.setdefault(item.repo_node_id, []).append(item)

    entries: dict[str, ProjectPortfolioEntry] = {}
    for project, (node_id, _slug) in sorted(project_to_repo.items()):
        hub_sum = hub_report.projects.get(project) if hub_report is not None else None
        hub_obs = hub_sum.observed_at if hub_sum else None
        hub_overdue = (
            (not hub_available)
            or hub_obs is None
            or (now_utc - hub_obs).total_seconds() > hub_max_age_seconds
        )
        f_entry = forge_status.repos.get(node_id)
        entries[project] = ProjectPortfolioEntry(
            project=project,
            repo_node_id=node_id,
            hub_observed_at=hub_obs,
            hub_overdue=hub_overdue,
            hub_summary=hub_sum,
            forge_status=f_entry.status if f_entry else "never_synced",
            forge_cursor=f_entry.cursor if f_entry else None,
            forge_overdue=f_entry.overdue if f_entry else True,
            active_forge_items=tuple(items_by_repo.get(node_id, ())),
        )

    return PortfolioDigestV1(
        generated_at=now_utc,
        hub_available=hub_available,
        hub_generation=hub_report.generation if hub_report is not None else 0,
        hub_last_attempt_ok=(
            hub_report.health.last_attempt_ok
            if (hub_report is not None and hub_report.health is not None)
            else (False if not hub_available else None)
        ),
        hub_expected_sources=(
            hub_report.health.expected_sources
            if (hub_report is not None and hub_report.health is not None)
            else ()
        ),
        hub_observed_sources=(
            hub_report.health.observed_sources
            if (hub_report is not None and hub_report.health is not None)
            else ()
        ),
        hub_failed_sources=(
            dict(hub_report.health.failed_sources)
            if (hub_report is not None and hub_report.health is not None)
            else ({"_hub": "schema_validation_failed"} if not hub_available else {})
        ),
        forge_overdue=forge_status.overdue,
        pending_unacked_alerts=forge_status.pending_unacked_alerts,
        projects=entries,
    )
