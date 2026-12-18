"""Standalone read-only metadata-only GitHub Forge Cache adapter (C2.2).

Strictly separate from `bead-mirror`: executes zero Beads writes and zero GitHub writes,
excludes all untrusted prose/branch names/raw errors, centralizes per-repo control-metadata
and partition validation across refresh/read_snapshot/query_active (distinguishing absent keys
from explicit invalid/null values), retains the full per-head observation set for the current
timestamp independently of which head currently resolves (discarded only on strictly newer
revisions), and tracks both explicit and authority-only PR head departure/return.
"""

from __future__ import annotations

import fcntl
import json
import re
from collections.abc import Callable, Mapping, Sequence
from datetime import UTC, datetime, timedelta
from enum import StrEnum
from pathlib import Path
from typing import Any, Literal

from pydantic import (
    BaseModel,
    ConfigDict,
    Field,
    StrictBool,
    StrictInt,
    ValidationError,
    field_validator,
)

SHA_RE = re.compile(r"^[0-9a-f]{7,40}$")
ISO_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")
REF_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,12}-[a-z0-9.]{1,16}$")
URL_RE = re.compile(r"^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/(pull|issues)/[1-9][0-9]*$")
REPO_ID_RE = re.compile(r"^[A-Za-z0-9_.-]{1,64}$")

CLEAN_RECOVERY_CHECK_STATES: frozenset[str] = frozenset({"PASSED", "SKIPPED", "EMPTY"})

ALLOWED_RAW_INPUT_KEYS: frozenset[str] = frozenset(
    {
        "provider",
        "repo_node_id",
        "number",
        "kind",
        "state",
        "updated_at",
        "head_sha",
        "base_sha",
        "checks_for_sha",
        "check_state",
        "review_state",
        "linked_refs",
        "url",
    }
)


class ForgeValidationError(ValueError):
    """Raised when an external or persisted forge record violates metadata-only invariants."""


class ForgePageError(RuntimeError):
    """Raised by a page fetcher when a paginated API request fails mid-refresh."""


class QuarantineReason(StrEnum):
    access_revoked = "access_revoked"
    partial_api_failure = "partial_api_failure"
    invalid_payload = "invalid_payload"


def parse_utc_iso(ts: str) -> datetime:
    if not isinstance(ts, str) or not ISO_RE.fullmatch(ts):
        raise ForgeValidationError(f"invalid UTC ISO-8601 timestamp: {ts!r}")
    try:
        return datetime.strptime(ts, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=UTC)
    except ValueError as exc:
        raise ForgeValidationError(f"invalid calendar UTC ISO-8601 timestamp: {ts!r}") from exc


class ForgeItemV1(BaseModel):
    """Closed metadata-only projection validated identically on ingestion AND cache reads."""

    model_config = ConfigDict(frozen=True, extra="forbid")

    provider: Literal["github"]
    repo_node_id: str
    number: StrictInt = Field(gt=0)
    kind: Literal["pr", "issue"]
    state: Literal["OPEN", "CLOSED", "MERGED"]
    updated_at: str
    head_sha: str
    base_sha: str
    check_state: Literal["MISSING", "UNKNOWN", "PENDING", "FAILED", "SKIPPED", "PASSED", "EMPTY"]
    review_state: Literal["NONE", "REVIEW_REQUIRED", "CHANGES_REQUESTED", "APPROVED"]
    linked_refs: tuple[str, ...] = ()
    url: str

    @field_validator("repo_node_id")
    @classmethod
    def _valid_repo_id(cls, v: str) -> str:
        if not REPO_ID_RE.fullmatch(v):
            raise ValueError(f"invalid repo_node_id: {v!r}")
        return v

    @field_validator("updated_at")
    @classmethod
    def _valid_iso(cls, v: str) -> str:
        parse_utc_iso(v)
        return v

    @field_validator("head_sha", "base_sha")
    @classmethod
    def _valid_sha(cls, v: str) -> str:
        if not SHA_RE.fullmatch(v):
            raise ValueError(f"invalid git sha: {v!r}")
        return v

    @field_validator("linked_refs")
    @classmethod
    def _valid_refs(cls, v: tuple[str, ...]) -> tuple[str, ...]:
        for ref in v:
            if not REF_RE.fullmatch(ref):
                raise ValueError(f"invalid linked_ref: {ref!r}")
        return v

    @field_validator("url")
    @classmethod
    def _valid_url(cls, v: str) -> str:
        if not URL_RE.fullmatch(v):
            raise ValueError(f"invalid canonical GitHub url: {v!r}")
        return v


class DeliveryAlert(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid")

    repo_node_id: str
    number: StrictInt = Field(ge=0)
    head_sha: str
    reason: Literal["check_failed", "access_revoked", "partial_api_failure"]
    incident_epoch: StrictInt = Field(default=1, ge=1)
    delivered: StrictBool = False
    attempts: StrictInt = Field(default=1, ge=1)

    @field_validator("repo_node_id")
    @classmethod
    def _valid_repo_id(cls, v: str) -> str:
        if not REPO_ID_RE.fullmatch(v):
            raise ValueError(f"invalid alert repo_node_id: {v!r}")
        return v

    @field_validator("head_sha")
    @classmethod
    def _valid_sha(cls, v: str) -> str:
        if not SHA_RE.fullmatch(v):
            raise ValueError(f"invalid alert head_sha: {v!r}")
        return v


class RepoStatusEntry(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid")

    repo_node_id: str
    repo_slug: str
    status: Literal["ok", "quarantined_revoked", "quarantined_error", "overdue", "never_synced"]
    quarantine_reason: QuarantineReason | None = None
    cursor: str | None = None
    last_success_at: str | None = None
    overdue: bool = False

    @field_validator("cursor", "last_success_at")
    @classmethod
    def _valid_opt_iso(cls, v: str | None) -> str | None:
        if v is not None:
            parse_utc_iso(v)
        return v


class ForgeStatusReport(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid")

    checked_at: str
    last_run_at: str | None
    overdue: bool
    repos: dict[str, RepoStatusEntry]
    pending_unacked_alerts: tuple[DeliveryAlert, ...]

    @field_validator("checked_at")
    @classmethod
    def _valid_checked(cls, v: str) -> str:
        parse_utc_iso(v)
        return v

    @field_validator("last_run_at")
    @classmethod
    def _valid_last_run(cls, v: str | None) -> str | None:
        if v is not None:
            parse_utc_iso(v)
        return v


def _require_str(raw: Mapping[str, Any], key: str) -> str:
    val = raw.get(key)
    if not isinstance(val, str):
        raise ForgeValidationError(f"{key} must be a native str")
    return val


def validate_and_project_forge_item(
    raw: Mapping[str, Any],
    *,
    expected_repo_id: str,
    expected_repo_slug: str,
) -> ForgeItemV1:
    """Strictly validate and project a single GitHub item; reject any extra/untrusted prose key."""
    extra_keys = sorted(set(raw.keys()) - ALLOWED_RAW_INPUT_KEYS)
    if extra_keys:
        raise ForgeValidationError(f"disallowed untrusted/extra forge fields rejected: {extra_keys}")

    provider = _require_str(raw, "provider")
    if provider != "github":
        raise ForgeValidationError(f"invalid provider: {provider!r}")
    repo_node_id = _require_str(raw, "repo_node_id")
    if repo_node_id != expected_repo_id:
        raise ForgeValidationError(f"repo_node_id mismatch: {repo_node_id!r} != {expected_repo_id!r}")
    number = raw.get("number")
    if not isinstance(number, int) or isinstance(number, bool) or number <= 0:
        raise ForgeValidationError(f"invalid number: {number!r}")
    kind = _require_str(raw, "kind")
    if kind not in ("pr", "issue"):
        raise ForgeValidationError(f"invalid kind: {kind!r}")
    state = _require_str(raw, "state")
    if state not in ("OPEN", "CLOSED", "MERGED"):
        raise ForgeValidationError(f"invalid state: {state!r}")
    updated_at = _require_str(raw, "updated_at")
    parse_utc_iso(updated_at)
    head_sha = _require_str(raw, "head_sha")
    base_sha = _require_str(raw, "base_sha")
    if not SHA_RE.fullmatch(head_sha) or not SHA_RE.fullmatch(base_sha):
        raise ForgeValidationError("invalid head_sha or base_sha")
    check_state = _require_str(raw, "check_state")
    if check_state not in ("MISSING", "UNKNOWN", "PENDING", "FAILED", "SKIPPED", "PASSED", "EMPTY"):
        raise ForgeValidationError(f"invalid check_state: {check_state!r}")
    if kind == "pr":
        checks_for_sha = raw.get("checks_for_sha")
        if not isinstance(checks_for_sha, str) or checks_for_sha != head_sha:
            check_state = "PENDING"
    review_state = _require_str(raw, "review_state")
    if review_state not in ("NONE", "REVIEW_REQUIRED", "CHANGES_REQUESTED", "APPROVED"):
        raise ForgeValidationError(f"invalid review_state: {review_state!r}")
    raw_refs = raw.get("linked_refs", [])
    if not isinstance(raw_refs, list) or not all(isinstance(r, str) and REF_RE.fullmatch(r) for r in raw_refs):
        raise ForgeValidationError("invalid linked_refs")
    url = _require_str(raw, "url")
    segment = "pull" if kind == "pr" else "issues"
    expected_url = f"https://github.com/{expected_repo_slug}/{segment}/{number}"
    if url != expected_url:
        raise ForgeValidationError(f"url mismatch: {url!r} != {expected_url!r}")

    return ForgeItemV1(
        provider="github",
        repo_node_id=repo_node_id,
        number=number,
        kind=kind,  # type: ignore[arg-type]
        state=state,  # type: ignore[arg-type]
        updated_at=updated_at,
        head_sha=head_sha,
        base_sha=base_sha,
        check_state=check_state,  # type: ignore[arg-type]
        review_state=review_state,  # type: ignore[arg-type]
        linked_refs=tuple(sorted(set(raw_refs))),
        url=url,
    )


PageFetcher = Callable[[str, str | None, str | None], tuple[Sequence[Mapping[str, Any]], str | None]]
HeadBaseAuthority = Callable[[str, int], tuple[str, str] | None]


def _withhold_positives(item: ForgeItemV1) -> ForgeItemV1:
    updates: dict[str, Any] = {}
    if item.check_state == "PASSED":
        updates["check_state"] = "UNKNOWN"
    if item.review_state == "APPROVED":
        updates["review_state"] = "REVIEW_REQUIRED"
    return item.model_copy(update=updates) if updates else item


def _canonical_tie_merge(group: Sequence[ForgeItemV1]) -> ForgeItemV1:
    """Strictly commutative, associative, order-independent merge over a non-empty equal-timestamp group."""
    ordered = sorted(
        group,
        key=lambda x: (
            x.head_sha,
            x.base_sha,
            x.kind,
            x.state,
            x.check_state,
            x.review_state,
            x.linked_refs,
        ),
    )
    anchor = ordered[0]
    states = {x.state for x in ordered}
    canonical_state: Literal["OPEN", "CLOSED", "MERGED"] = "OPEN" if "OPEN" in states else min(states)
    canonical_refs = tuple(sorted({r for x in ordered for r in x.linked_refs}))
    check_states = {x.check_state for x in ordered}
    review_states = {x.review_state for x in ordered}
    chk: Literal["MISSING", "UNKNOWN", "PENDING", "FAILED", "SKIPPED", "PASSED", "EMPTY"] = (
        "UNKNOWN" if (len(check_states) > 1 or "PASSED" in check_states) else anchor.check_state
    )
    rev: Literal["NONE", "REVIEW_REQUIRED", "CHANGES_REQUESTED", "APPROVED"] = (
        "REVIEW_REQUIRED" if (len(review_states) > 1 or "APPROVED" in review_states) else anchor.review_state
    )
    return anchor.model_copy(
        update={
            "state": canonical_state,
            "linked_refs": canonical_refs,
            "check_state": chk,
            "review_state": rev,
        }
    )


def _resolve_equal_timestamp_group(
    group: Sequence[ForgeItemV1],
    *,
    auth_pair: tuple[str, str] | None,
    prior_conflict_at_ts: bool,
) -> tuple[ForgeItemV1, bool, list[ForgeItemV1]]:
    """Resolve an equal-timestamp observation set while ALWAYS returning the full unique observation set.

    The caller retains the full per-head observation set for the current timestamp independently
    of which head currently resolves, discarding it only on a strictly newer revision!
    """
    unique = sorted(
        {it.model_dump_json(): it for it in group}.values(),
        key=lambda x: (x.head_sha, x.base_sha, x.kind, x.state, x.check_state, x.review_state, x.linked_refs),
    )
    if auth_pair is not None:
        auth_head, auth_base = auth_pair
        matching = [it for it in unique if it.head_sha == auth_head and it.base_sha == auth_base]
        if matching:
            if len(matching) == 1:
                return matching[0], False, unique
            return _canonical_tie_merge(matching), True, unique
        merged = _canonical_tie_merge(unique)
        return _withhold_positives(merged), True, unique

    if len(unique) == 1 and not prior_conflict_at_ts:
        return unique[0], False, unique
    merged = _canonical_tie_merge(unique)
    return _withhold_positives(merged), True, unique


class ForgeCacheStore:
    """Persistent, lock-protected, metadata-only GitHub Forge Cache."""

    def __init__(self, cache_dir: Path, expected_repos: Mapping[str, str]) -> None:
        self._dir = cache_dir.resolve()
        self._state_path = self._dir / "forge-cache.json"
        self._lock_path = self._dir / "forge-cache.lock"
        self._expected_repos: dict[str, str] = dict(expected_repos)

    def _default_state(self) -> dict[str, Any]:
        return {
            "schema_version": "1.0",
            "last_run_at": None,
            "items": {},
            "cursors": {},
            "last_success_at": {},
            "last_query_since": {},
            "quarantined_repos": {},
            "incident_epochs": {},
            "active_check_incidents": {},
            "departed_pr_heads": {},
            "unresolved_conflicts": {},
            "revision_observations": {},
            "pending_alerts": {},
        }

    def _load_unlocked(self) -> dict[str, Any]:
        if not self._state_path.is_file():
            return self._default_state()
        raw = json.loads(self._state_path.read_text(encoding="utf-8"))
        if not isinstance(raw, dict):
            raise ForgeValidationError("forge-cache.json root must be a JSON object")
        data = dict(raw)
        for field in (
            "items",
            "cursors",
            "last_success_at",
            "last_query_since",
            "quarantined_repos",
            "incident_epochs",
            "active_check_incidents",
            "departed_pr_heads",
            "unresolved_conflicts",
            "revision_observations",
            "pending_alerts",
        ):
            if field not in data:
                data[field] = {}
            elif not isinstance(data[field], dict):
                raise ForgeValidationError(f"forge-cache.json field {field!r} must be a JSON object")
        return data

    def _save_unlocked(self, state: dict[str, Any]) -> None:
        self._dir.mkdir(parents=True, exist_ok=True)
        tmp = self._state_path.with_suffix(".tmp")
        tmp.write_text(json.dumps(state, sort_keys=True, indent=2) + "\n", encoding="utf-8")
        tmp.replace(self._state_path)

    @staticmethod
    def _item_key(repo_id: str, number: int) -> str:
        return f"{repo_id}#{number}"

    @staticmethod
    def _alert_key(repo_id: str, number: int, head_sha: str, reason: str, epoch: int) -> str:
        return f"{repo_id}#{number}#{head_sha}#{reason}#e{epoch}"

    @staticmethod
    def _check_epoch_key(repo_id: str, number: int, head_sha: str) -> str:
        return f"{repo_id}#{number}#{head_sha}#check_failed"

    @staticmethod
    def _parse_positive_epoch_present(val: Any, key: str) -> int:
        """Strictly validate a PRESENT incident epoch value (explicit JSON null is INVALID!)."""
        if isinstance(val, bool) or not isinstance(val, int) or val < 1:
            raise ForgeValidationError(f"corrupt incident epoch for {key!r}: {val!r}")
        return val

    def _validate_persisted_item(
        self,
        raw: Mapping[str, Any],
        *,
        expected_key: str | None = None,
        expected_repo_id: str | None = None,
    ) -> ForgeItemV1:
        try:
            item = ForgeItemV1.model_validate(raw)
        except ValidationError as exc:
            raise ForgeValidationError(f"persisted item failed schema validation: {exc}") from exc
        if expected_repo_id is not None and item.repo_node_id != expected_repo_id:
            raise ForgeValidationError(
                f"persisted item repo_node_id {item.repo_node_id!r} != partition {expected_repo_id!r}"
            )
        if expected_key is not None and self._item_key(item.repo_node_id, item.number) != expected_key:
            raise ForgeValidationError(
                f"persisted item key mismatch: key {expected_key!r} != {self._item_key(item.repo_node_id, item.number)!r}"
            )
        if item.repo_node_id not in self._expected_repos:
            raise ForgeValidationError(f"persisted item repo_node_id {item.repo_node_id!r} not enrolled")
        slug = self._expected_repos[item.repo_node_id]
        segment = "pull" if item.kind == "pr" else "issues"
        expected_url = f"https://github.com/{slug}/{segment}/{item.number}"
        if item.url != expected_url:
            raise ForgeValidationError(
                f"persisted item url {item.url!r} != expected {expected_url!r}"
            )
        return item

    def _partition_items_for_repo(self, state: Mapping[str, Any], repo_id: str) -> dict[str, dict[str, Any]]:
        prefix = f"{repo_id}#"
        out: dict[str, dict[str, Any]] = {}
        for k, v in state.get("items", {}).items():
            if k.startswith(prefix):
                if not isinstance(v, dict):
                    raise ForgeValidationError(f"corrupt persisted item value at {k!r}")
                out[k] = dict(v)
        return out

    def _parse_obs_entry(
        self, raw: Any, *, expected_key: str, expected_repo_id: str, allow_bare_ts: bool = False
    ) -> tuple[str, list[ForgeItemV1]]:
        if allow_bare_ts and isinstance(raw, str):
            parse_utc_iso(raw)
            return raw, []
        if isinstance(raw, dict):
            ts = raw.get("updated_at")
            if not isinstance(ts, str):
                raise ForgeValidationError(f"corrupt revision observations updated_at at {expected_key!r}")
            parse_utc_iso(ts)
            obs_raw = raw.get("observations")
            if not isinstance(obs_raw, list) or len(obs_raw) == 0:
                raise ForgeValidationError(f"corrupt or empty revision observations list at {expected_key!r}")
            obs = [
                self._validate_persisted_item(o, expected_key=expected_key, expected_repo_id=expected_repo_id)
                for o in obs_raw
            ]
            if any(o.updated_at != ts for o in obs):
                raise ForgeValidationError(f"revision observations timestamp mismatch at {expected_key!r}")
            return ts, obs
        raise ForgeValidationError(f"corrupt revision observations entry at {expected_key!r}")

    def _validate_repo_partition_full(
        self, state: Mapping[str, Any], repo_id: str
    ) -> tuple[
        str | None,
        str | None,
        dict[str, ForgeItemV1],
        dict[str, int],
        dict[str, bool],
        dict[str, str],
        dict[str, str],
        dict[str, tuple[str, list[ForgeItemV1]]],
    ]:
        """Centralized control-metadata & partition validator shared by refresh, read_snapshot, and query_active.

        Distinguishes absent keys (valid initial state) from explicitly present null/wrong-type values (corrupt!).
        Enforces non-empty, timestamp-consistent revision_observations and conflict/history consistency (M8).
        """
        prefix = f"{repo_id}#"
        cursors = state["cursors"]
        cursor: str | None = None
        if repo_id in cursors:
            raw_c = cursors[repo_id]
            parse_utc_iso(raw_c)
            cursor = raw_c

        last_ok_map = state["last_success_at"]
        last_ok: str | None = None
        if repo_id in last_ok_map:
            raw_l = last_ok_map[repo_id]
            parse_utc_iso(raw_l)
            last_ok = raw_l

        q_map = state["quarantined_repos"]
        if repo_id in q_map:
            raw_q = q_map[repo_id]
            if not isinstance(raw_q, str) or raw_q not in {r.value for r in QuarantineReason}:
                raise ForgeValidationError(f"corrupt quarantine reason for {repo_id!r}: {raw_q!r}")

        repo_epochs: dict[str, int] = {}
        for ek, ev in state["incident_epochs"].items():
            if ek.startswith(prefix):
                repo_epochs[ek] = self._parse_positive_epoch_present(ev, ek)

        repo_active_incidents: dict[str, bool] = {}
        for ik, iv in state["active_check_incidents"].items():
            if ik.startswith(prefix):
                if not isinstance(iv, bool):
                    raise ForgeValidationError(f"corrupt active_check_incidents entry at {ik!r}: {iv!r}")
                if iv:
                    repo_active_incidents[ik] = True

        repo_departed_heads: dict[str, str] = {}
        for dk, dv in state["departed_pr_heads"].items():
            if dk.startswith(prefix):
                if not isinstance(dv, str) or not SHA_RE.fullmatch(dv):
                    raise ForgeValidationError(f"corrupt departed_pr_heads entry at {dk!r}: {dv!r}")
                repo_departed_heads[dk] = dv

        repo_items: dict[str, ForgeItemV1] = {
            k: self._validate_persisted_item(v, expected_key=k, expected_repo_id=repo_id)
            for k, v in sorted(self._partition_items_for_repo(state, repo_id).items())
        }

        repo_conflicts: dict[str, str] = {}
        for ck, cv in state["unresolved_conflicts"].items():
            if ck.startswith(prefix):
                if not isinstance(cv, str):
                    raise ForgeValidationError(f"corrupt unresolved_conflicts entry at {ck!r}: must be UTC ISO string")
                parse_utc_iso(cv)
                repo_conflicts[ck] = cv

        repo_rev_obs: dict[str, tuple[str, list[ForgeItemV1]]] = {}
        for ok, ov in state["revision_observations"].items():
            if ok.startswith(prefix):
                ots, olist = self._parse_obs_entry(
                    ov, expected_key=ok, expected_repo_id=repo_id, allow_bare_ts=False
                )
                repo_rev_obs[ok] = (ots, olist)

        # Require every unresolved conflict to have a current item, dedicated non-empty history,
        # matching timestamp, AND withheld positive check/review states (M8)!
        for ck, cts in repo_conflicts.items():
            if ck not in repo_items:
                raise ForgeValidationError(f"unresolved conflict at {ck!r} has no persisted current item")
            if ck not in repo_rev_obs or repo_rev_obs[ck][0] != cts or len(repo_rev_obs[ck][1]) == 0:
                raise ForgeValidationError(f"unresolved conflict at {ck!r} lacks dedicated revision_observations")
            cur_item = repo_items[ck]
            if cur_item.updated_at != cts:
                raise ForgeValidationError(f"unresolved conflict timestamp mismatch for {ck!r}")
            if cur_item.check_state == "PASSED" or cur_item.review_state == "APPROVED":
                raise ForgeValidationError(
                    f"unresolved conflict at {ck!r} cannot coexist with positive check/review state"
                )

        # Require every persisted revision_observations entry to correspond to an existing current item at same ts (M8)
        for ok, (ots, _olist) in repo_rev_obs.items():
            if ok not in repo_items:
                raise ForgeValidationError(f"orphaned revision_observations at {ok!r} without current item")
            if repo_items[ok].updated_at != ots:
                raise ForgeValidationError(f"revision_observations timestamp mismatch for {ok!r}")

        return (
            cursor,
            last_ok,
            repo_items,
            repo_epochs,
            repo_active_incidents,
            repo_departed_heads,
            repo_conflicts,
            repo_rev_obs,
        )

    def refresh(
        self,
        *,
        accessible_repos: set[str],
        fetch_page: PageFetcher,
        run_started_at: str,
        recheck_head_base: HeadBaseAuthority | None = None,
        max_pages_per_repo: int = 100,
    ) -> ForgeStatusReport:
        """Refresh expected repos with 5-min overlap, pagination, independent reconciliation & isolation."""
        parse_utc_iso(run_started_at)
        self._lock_path.parent.mkdir(parents=True, exist_ok=True)
        with self._lock_path.open("a+", encoding="utf-8") as fh:
            fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
            try:
                state = self._load_unlocked()
                state["last_run_at"] = run_started_at

                # 1. Immediately quarantine any expected repo whose access was revoked
                for repo_id in sorted(set(self._expected_repos) - accessible_repos):
                    state["quarantined_repos"][repo_id] = QuarantineReason.access_revoked.value
                    ekey = f"{repo_id}#access_revoked"
                    if ekey in state["incident_epochs"]:
                        try:
                            epoch = self._parse_positive_epoch_present(state["incident_epochs"][ekey], ekey)
                        except ForgeValidationError:
                            epoch = 1
                            state["incident_epochs"][ekey] = 1
                    else:
                        epoch = 1
                    akey = self._alert_key(repo_id, 0, "0000000", "access_revoked", epoch)
                    state["pending_alerts"].setdefault(
                        akey,
                        DeliveryAlert(
                            repo_node_id=repo_id,
                            number=0,
                            head_sha="0000000",
                            reason="access_revoked",
                            incident_epoch=epoch,
                        ).model_dump(mode="json"),
                    )

                # 2. Refresh each accessible repo strictly inside its own isolated transaction
                for repo_id in sorted(accessible_repos & set(self._expected_repos)):
                    slug = self._expected_repos[repo_id]
                    prefix = f"{repo_id}#"
                    repo_error: QuarantineReason | None = None

                    try:
                        # 2a. Centralized full validation of ALL persisted control metadata & items!
                        (
                            prev_cursor,
                            _prev_last_ok,
                            repo_items,
                            repo_epochs,
                            repo_active_incidents,
                            repo_departed_heads,
                            repo_conflicts,
                            repo_rev_obs,
                        ) = self._validate_repo_partition_full(state, repo_id)

                        raw_q = state["quarantined_repos"].get(repo_id)
                        since_dt = (
                            parse_utc_iso(prev_cursor) - timedelta(minutes=5)
                            if prev_cursor is not None
                            else None
                        )
                        since_iso = since_dt.strftime("%Y-%m-%dT%H:%M:%SZ") if since_dt else None
                        state["last_query_since"][repo_id] = since_iso

                        repo_new_alerts: dict[str, dict[str, Any]] = {}

                        # 2b. Collect all pages
                        staged_items: list[ForgeItemV1] = []
                        page_cursor: str | None = None
                        pages_seen = 0
                        while True:
                            pages_seen += 1
                            if pages_seen > max_pages_per_repo:
                                raise ForgePageError("max_pages_per_repo exceeded")
                            raw_page, next_cursor = fetch_page(repo_id, since_iso, page_cursor)
                            for raw in raw_page:
                                staged_items.append(
                                    validate_and_project_forge_item(
                                        raw, expected_repo_id=repo_id, expected_repo_slug=slug
                                    )
                                )
                            if next_cursor is None:
                                break
                            page_cursor = next_cursor

                        # 2c. Group staged items by ikey and resolve using FULL current-timestamp observation history!
                        grouped: dict[str, list[ForgeItemV1]] = {}
                        for proj in staged_items:
                            grouped.setdefault(self._item_key(proj.repo_node_id, proj.number), []).append(proj)

                        authority_checked_keys: set[str] = set()
                        authority_observed_heads: dict[str, str] = {}
                        affirmatively_observed_heads: set[tuple[str, str]] = set()
                        authority_matched_heads: set[tuple[str, str]] = set()
                        for ikey, batch in sorted(grouped.items()):
                            prev = repo_items.get(ikey)
                            prev_ts = parse_utc_iso(prev.updated_at) if prev is not None else None
                            conflict_ts_raw = repo_conflicts.get(ikey)
                            conflict_ts = parse_utc_iso(conflict_ts_raw) if conflict_ts_raw is not None else None
                            obs_entry = repo_rev_obs.get(ikey)
                            obs_ts = parse_utc_iso(obs_entry[0]) if obs_entry is not None else None

                            max_batch_ts = max(parse_utc_iso(it.updated_at) for it in batch)
                            if prev_ts is not None and max_batch_ts < prev_ts:
                                continue
                            if conflict_ts is not None and max_batch_ts < conflict_ts:
                                continue

                            max_group = [it for it in batch if parse_utc_iso(it.updated_at) == max_batch_ts]
                            for it in max_group:
                                affirmatively_observed_heads.add((ikey, it.head_sha))
                            prior_conflict_at_ts = conflict_ts is not None and conflict_ts == max_batch_ts
                            if conflict_ts is not None and max_batch_ts > conflict_ts:
                                repo_conflicts.pop(ikey, None)
                                prior_conflict_at_ts = False

                            sample = max_group[0]
                            auth_pair: tuple[str, str] | None = None
                            if recheck_head_base is not None:
                                auth_pair = recheck_head_base(sample.repo_node_id, sample.number)
                                authority_checked_keys.add(ikey)
                                if auth_pair is not None:
                                    authority_observed_heads[ikey] = auth_pair[0]

                            # Merge with retained same-timestamp observations:
                            # - Always preserve ALL heads in `repo_rev_obs` for future authority switches (`A -> C`, `D -> A -> C`).
                            # - On an unauthoritative replay (`auth_pair is None`) when `prev` ALREADY resolved cleanly
                            #   (`not prior_conflict_at_ts`) and every new item matches `prev`'s `(head_sha, base_sha)`,
                            #   merge only observations for that already-authorized `(head_sha, base_sha)` so an earlier
                            #   overruled head cannot re-open a resolved conflict on identical replay!
                            prior_same_ts_obs: list[ForgeItemV1] = (
                                list(obs_entry[1])
                                if (obs_entry is not None and obs_ts == max_batch_ts)
                                else ([prev] if (prev is not None and prev_ts == max_batch_ts) else [])
                            )
                            full_ts_obs = list(
                                {it.model_dump_json(): it for it in [*max_group, *prior_same_ts_obs]}.values()
                            )
                            if (
                                auth_pair is None
                                and not prior_conflict_at_ts
                                and prev is not None
                                and prev_ts == max_batch_ts
                                and all(
                                    it.head_sha == prev.head_sha and it.base_sha == prev.base_sha
                                    for it in max_group
                                )
                            ):
                                eval_group = [
                                    it
                                    for it in full_ts_obs
                                    if it.head_sha == prev.head_sha and it.base_sha == prev.base_sha
                                ]
                            else:
                                eval_group = full_ts_obs

                            resolved, is_conflict, _ = _resolve_equal_timestamp_group(
                                eval_group,
                                auth_pair=auth_pair,
                                prior_conflict_at_ts=prior_conflict_at_ts,
                            )
                            repo_items[ikey] = resolved
                            repo_rev_obs[ikey] = (resolved.updated_at, full_ts_obs)
                            if auth_pair is not None and auth_pair == (resolved.head_sha, resolved.base_sha):
                                authority_matched_heads.add((ikey, resolved.head_sha))
                            if is_conflict:
                                repo_conflicts[ikey] = resolved.updated_at
                            else:
                                repo_conflicts.pop(ikey, None)

                        # 2d. Independent reconciliation of ALL retained OPEN PRs not already authority-checked!
                        if recheck_head_base is not None:
                            for ikey, retained in list(repo_items.items()):
                                if ikey in authority_checked_keys:
                                    continue
                                if retained.kind != "pr" or retained.state != "OPEN":
                                    continue
                                auth_pair = recheck_head_base(retained.repo_node_id, retained.number)
                                authority_checked_keys.add(ikey)
                                if auth_pair is None:
                                    continue
                                auth_head, auth_base = auth_pair
                                authority_observed_heads[ikey] = auth_head
                                obs_for_key = repo_rev_obs.get(ikey)
                                if obs_for_key is not None and obs_for_key[0] == retained.updated_at:
                                    # Re-resolve preserved same-timestamp raw observations against returning authority! (M10)
                                    resolved_ret, is_ret_conflict, _ = _resolve_equal_timestamp_group(
                                        obs_for_key[1],
                                        auth_pair=auth_pair,
                                        prior_conflict_at_ts=(ikey in repo_conflicts),
                                    )
                                    repo_items[ikey] = resolved_ret
                                    if is_ret_conflict:
                                        repo_conflicts[ikey] = resolved_ret.updated_at
                                    else:
                                        repo_conflicts.pop(ikey, None)
                                    if auth_pair == (resolved_ret.head_sha, resolved_ret.base_sha):
                                        authority_matched_heads.add((ikey, resolved_ret.head_sha))
                                elif retained.head_sha == auth_head and retained.base_sha == auth_base:
                                    authority_matched_heads.add((ikey, retained.head_sha))
                                else:
                                    repo_conflicts[ikey] = retained.updated_at
                                    # Preserve existing raw observations UNCHANGED (never append synthetic withheld item!) (M7)
                                    repo_rev_obs[ikey] = (retained.updated_at, [retained])
                                    repo_items[ikey] = _withhold_positives(retained)

                        # 2e. Explicit incident lifecycle per PR & head (persist authority-only departure across refreshes!) (M10)
                        for ikey, stored in repo_items.items():
                            pr_prefix = f"{stored.repo_node_id}#{stored.number}#"
                            auth_head_now = authority_observed_heads.get(ikey)
                            effective_head = auth_head_now if auth_head_now is not None else stored.head_sha
                            cur_inc_key = f"{pr_prefix}{effective_head}"

                            # Affirmative return evidence: EITHER incoming page observed stored.head_sha OR
                            # current authority explicitly confirmed `(stored.head_sha, stored.base_sha)`! (M10)
                            head_affirmatively_seen = (
                                (ikey, stored.head_sha) in affirmatively_observed_heads
                                or (ikey, stored.head_sha) in authority_matched_heads
                            )
                            if auth_head_now is not None and auth_head_now != stored.head_sha:
                                repo_departed_heads[ikey] = stored.head_sha
                            elif head_affirmatively_seen and effective_head == stored.head_sha:
                                # Affirmative live observation of THIS SPECIFIC head clears prior departure! (M10)
                                repo_departed_heads.pop(ikey, None)

                            # Depart ANY other head with an active incident (bumps epoch ONCE; repeated departures never re-bump!)
                            for inc_key in list(repo_active_incidents.keys()):
                                if inc_key.startswith(pr_prefix) and inc_key != cur_inc_key:
                                    del repo_active_incidents[inc_key]
                                    old_head = inc_key[len(pr_prefix) :]
                                    old_ekey = self._check_epoch_key(stored.repo_node_id, stored.number, old_head)
                                    repo_epochs[old_ekey] = repo_epochs.get(old_ekey, 1) + 1

                            # Never resurrect departed incidents from stale retained rows or different-head ties!
                            if repo_departed_heads.get(ikey) == stored.head_sha:
                                continue

                            if effective_head == stored.head_sha:
                                cur_ekey = self._check_epoch_key(stored.repo_node_id, stored.number, stored.head_sha)
                                if stored.check_state == "FAILED" and (
                                    head_affirmatively_seen or cur_inc_key in repo_active_incidents
                                ):
                                    repo_active_incidents[cur_inc_key] = True
                                    ep = repo_epochs.get(cur_ekey, 1)
                                    akey = self._alert_key(
                                        stored.repo_node_id, stored.number, stored.head_sha, "check_failed", ep
                                    )
                                    repo_new_alerts[akey] = DeliveryAlert(
                                        repo_node_id=stored.repo_node_id,
                                        number=stored.number,
                                        head_sha=stored.head_sha,
                                        reason="check_failed",
                                        incident_epoch=ep,
                                    ).model_dump(mode="json")
                                elif stored.check_state in CLEAN_RECOVERY_CHECK_STATES:
                                    if cur_inc_key in repo_active_incidents:
                                        del repo_active_incidents[cur_inc_key]
                                        repo_epochs[cur_ekey] = repo_epochs.get(cur_ekey, 1) + 1

                        # 2f. Repo-level quarantine recovery epoch bumps INSIDE try block
                        if raw_q is not None:
                            for reason in ("access_revoked", "partial_api_failure"):
                                r_ekey = f"{repo_id}#{reason}"
                                repo_epochs[r_ekey] = repo_epochs.get(r_ekey, 1) + 1

                    except ForgeValidationError:
                        repo_error = QuarantineReason.invalid_payload
                    except Exception:  # noqa: BLE001
                        repo_error = QuarantineReason.partial_api_failure

                    if repo_error is not None:
                        state["quarantined_repos"][repo_id] = repo_error.value
                        ekey = f"{repo_id}#partial_api_failure"
                        if ekey in state["incident_epochs"]:
                            try:
                                epoch = self._parse_positive_epoch_present(state["incident_epochs"][ekey], ekey)
                            except ForgeValidationError:
                                epoch = 1
                                state["incident_epochs"][ekey] = 1
                        else:
                            epoch = 1
                        akey = self._alert_key(repo_id, 0, "0000000", "partial_api_failure", epoch)
                        state["pending_alerts"].setdefault(
                            akey,
                            DeliveryAlert(
                                repo_node_id=repo_id,
                                number=0,
                                head_sha="0000000",
                                reason="partial_api_failure",
                                incident_epoch=epoch,
                            ).model_dump(mode="json"),
                        )
                        continue

                    # Commit isolated repo transaction
                    for k in [k for k in state["items"] if k.startswith(prefix)]:
                        del state["items"][k]
                    for k, item in repo_items.items():
                        state["items"][k] = item.model_dump(mode="json")

                    for k in [k for k in state["unresolved_conflicts"] if k.startswith(prefix)]:
                        del state["unresolved_conflicts"][k]
                    state["unresolved_conflicts"].update(repo_conflicts)

                    for k in [k for k in state["revision_observations"] if k.startswith(prefix)]:
                        del state["revision_observations"][k]
                    for k, (ots, olist) in repo_rev_obs.items():
                        state["revision_observations"][k] = {
                            "updated_at": ots,
                            "observations": [o.model_dump(mode="json") for o in olist],
                        }

                    for k in [k for k in state["active_check_incidents"] if k.startswith(prefix)]:
                        del state["active_check_incidents"][k]
                    state["active_check_incidents"].update(repo_active_incidents)

                    for k in [k for k in state["departed_pr_heads"] if k.startswith(prefix)]:
                        del state["departed_pr_heads"][k]
                    state["departed_pr_heads"].update(repo_departed_heads)

                    for k in [k for k in state["incident_epochs"] if k.startswith(prefix)]:
                        del state["incident_epochs"][k]
                    state["incident_epochs"].update(repo_epochs)

                    for akey, alert_val in repo_new_alerts.items():
                        state["pending_alerts"].setdefault(akey, alert_val)

                    state["cursors"][repo_id] = run_started_at
                    state["last_success_at"][repo_id] = run_started_at
                    state["quarantined_repos"].pop(repo_id, None)

                self._save_unlocked(state)
                status, _ = self._build_validated_snapshot(state, now_iso=run_started_at, max_age_seconds=900)
                return status
            finally:
                fcntl.flock(fh.fileno(), fcntl.LOCK_UN)

    def _build_validated_snapshot(
        self,
        state: dict[str, Any],
        *,
        now_iso: str,
        max_age_seconds: int,
    ) -> tuple[ForgeStatusReport, list[ForgeItemV1]]:
        """Validate every persisted repo partition via shared validator; prioritize access_revoked & isolate corruption."""
        now_dt = parse_utc_iso(now_iso)
        repos: dict[str, RepoStatusEntry] = {}
        active_items: list[ForgeItemV1] = []
        any_overdue = False

        raw_last_run = state.get("last_run_at")
        last_run_at: str | None = None
        if isinstance(raw_last_run, str):
            try:
                parse_utc_iso(raw_last_run)
                last_run_at = raw_last_run
            except ForgeValidationError:
                last_run_at = None

        valid_reasons = {r.value for r in QuarantineReason}
        q_map = state["quarantined_repos"]
        for repo_id, slug in sorted(self._expected_repos.items()):
            has_q = repo_id in q_map
            q_raw = q_map.get(repo_id)

            # Prioritize access_revoked FIRST so concurrent cursor/item corruption never hides access denial!
            if has_q and isinstance(q_raw, str) and q_raw == QuarantineReason.access_revoked.value:
                cursor_opt: str | None = None
                last_ok_opt: str | None = None
                if repo_id in state["cursors"] and isinstance(state["cursors"][repo_id], str):
                    try:
                        parse_utc_iso(state["cursors"][repo_id])
                        cursor_opt = state["cursors"][repo_id]
                    except ForgeValidationError:
                        cursor_opt = None
                if repo_id in state["last_success_at"] and isinstance(state["last_success_at"][repo_id], str):
                    try:
                        parse_utc_iso(state["last_success_at"][repo_id])
                        last_ok_opt = state["last_success_at"][repo_id]
                    except ForgeValidationError:
                        last_ok_opt = None
                is_ov = last_ok_opt is None or (now_dt - parse_utc_iso(last_ok_opt)).total_seconds() > max_age_seconds
                if is_ov:
                    any_overdue = True
                repos[repo_id] = RepoStatusEntry(
                    repo_node_id=repo_id,
                    repo_slug=slug,
                    status="quarantined_revoked",
                    quarantine_reason=QuarantineReason.access_revoked,
                    cursor=cursor_opt,
                    last_success_at=last_ok_opt,
                    overdue=is_ov,
                )
                continue

            if has_q:
                # Present quarantine key (including explicit JSON null or list!) -> quarantined_error
                q_reason = (
                    QuarantineReason(q_raw)
                    if (isinstance(q_raw, str) and q_raw in valid_reasons)
                    else QuarantineReason.invalid_payload
                )
                cursor_opt = None
                last_ok_opt = None
                if repo_id in state["cursors"] and isinstance(state["cursors"][repo_id], str):
                    try:
                        parse_utc_iso(state["cursors"][repo_id])
                        cursor_opt = state["cursors"][repo_id]
                    except ForgeValidationError:
                        cursor_opt = None
                if repo_id in state["last_success_at"] and isinstance(state["last_success_at"][repo_id], str):
                    try:
                        parse_utc_iso(state["last_success_at"][repo_id])
                        last_ok_opt = state["last_success_at"][repo_id]
                    except ForgeValidationError:
                        last_ok_opt = None
                is_ov = last_ok_opt is None or (now_dt - parse_utc_iso(last_ok_opt)).total_seconds() > max_age_seconds
                if is_ov:
                    any_overdue = True
                repos[repo_id] = RepoStatusEntry(
                    repo_node_id=repo_id,
                    repo_slug=slug,
                    status="quarantined_error",
                    quarantine_reason=q_reason,
                    cursor=cursor_opt,
                    last_success_at=last_ok_opt,
                    overdue=is_ov,
                )
                continue

            # Non-quarantined repo: run centralized full control-metadata + item validation
            try:
                cursor, last_ok, repo_items_dict, _, _, _, _, _ = self._validate_repo_partition_full(state, repo_id)
                repo_active = list(repo_items_dict.values())
            except ForgeValidationError:
                any_overdue = True
                repos[repo_id] = RepoStatusEntry(
                    repo_node_id=repo_id,
                    repo_slug=slug,
                    status="quarantined_error",
                    quarantine_reason=QuarantineReason.invalid_payload,
                    cursor=None,
                    last_success_at=None,
                    overdue=True,
                )
                continue

            is_overdue = (
                last_ok is None
                or (now_dt - parse_utc_iso(last_ok)).total_seconds() > max_age_seconds
            )
            if is_overdue:
                any_overdue = True

            if last_ok is None:
                st: Literal["ok", "quarantined_revoked", "quarantined_error", "overdue", "never_synced"] = "never_synced"
            elif is_overdue:
                st = "overdue"
                active_items.extend(repo_active)
            else:
                st = "ok"
                active_items.extend(repo_active)

            repos[repo_id] = RepoStatusEntry(
                repo_node_id=repo_id,
                repo_slug=slug,
                status=st,
                quarantine_reason=None,
                cursor=cursor,
                last_success_at=last_ok,
                overdue=is_overdue,
            )

        unacked: list[DeliveryAlert] = []
        for akey, raw_alert in sorted(state.get("pending_alerts", {}).items()):
            if not isinstance(raw_alert, dict):
                any_overdue = True
                continue
            try:
                alert = DeliveryAlert.model_validate(raw_alert)
            except ValidationError:
                any_overdue = True
                continue
            expected_akey = self._alert_key(
                alert.repo_node_id, alert.number, alert.head_sha, alert.reason, alert.incident_epoch
            )
            if akey != expected_akey or alert.repo_node_id not in self._expected_repos:
                any_overdue = True
                continue
            if not alert.delivered:
                unacked.append(alert)

        return (
            ForgeStatusReport(
                checked_at=now_iso,
                last_run_at=last_run_at,
                overdue=any_overdue,
                repos=repos,
                pending_unacked_alerts=tuple(unacked),
            ),
            active_items,
        )

    def read_snapshot(
        self, *, now_iso: str, max_age_seconds: int = 900
    ) -> tuple[ForgeStatusReport, list[ForgeItemV1]]:
        """Read validated status AND validated active items atomically from one locked snapshot."""
        parse_utc_iso(now_iso)
        self._lock_path.parent.mkdir(parents=True, exist_ok=True)
        with self._lock_path.open("a+", encoding="utf-8") as fh:
            fcntl.flock(fh.fileno(), fcntl.LOCK_SH)
            try:
                state = self._load_unlocked()
                return self._build_validated_snapshot(state, now_iso=now_iso, max_age_seconds=max_age_seconds)
            finally:
                fcntl.flock(fh.fileno(), fcntl.LOCK_UN)

    def check_status(self, *, now_iso: str, max_age_seconds: int = 900) -> ForgeStatusReport:
        status, _ = self.read_snapshot(now_iso=now_iso, max_age_seconds=max_age_seconds)
        return status

    def query_active(self) -> list[ForgeItemV1]:
        """Return validated active items using the EXACT same eligibility & control-metadata checks as read_snapshot."""
        self._lock_path.parent.mkdir(parents=True, exist_ok=True)
        with self._lock_path.open("a+", encoding="utf-8") as fh:
            fcntl.flock(fh.fileno(), fcntl.LOCK_SH)
            try:
                state = self._load_unlocked()
                q_map = state["quarantined_repos"]
                out: list[ForgeItemV1] = []
                for repo_id in sorted(self._expected_repos):
                    if repo_id in q_map:
                        continue
                    _, last_ok, repo_items_dict, _, _, _, _, _ = self._validate_repo_partition_full(state, repo_id)
                    if last_ok is None:
                        continue
                    out.extend(repo_items_dict.values())
                return out
            finally:
                fcntl.flock(fh.fileno(), fcntl.LOCK_UN)

    def last_query_since(self, repo_node_id: str) -> str | None:
        self._lock_path.parent.mkdir(parents=True, exist_ok=True)
        with self._lock_path.open("a+", encoding="utf-8") as fh:
            fcntl.flock(fh.fileno(), fcntl.LOCK_SH)
            try:
                state = self._load_unlocked()
                val = state.get("last_query_since", {}).get(repo_node_id)
                return str(val) if val is not None else None
            finally:
                fcntl.flock(fh.fileno(), fcntl.LOCK_UN)

    def ack_alert(
        self,
        *,
        repo_node_id: str,
        number: int,
        head_sha: str,
        reason: str,
        incident_epoch: int,
    ) -> bool:
        """Acknowledge delivery of ONE exact alert incident (explicit `incident_epoch` required)."""
        if isinstance(incident_epoch, bool) or incident_epoch < 1:
            raise ForgeValidationError(f"invalid incident_epoch: {incident_epoch!r}")
        self._lock_path.parent.mkdir(parents=True, exist_ok=True)
        with self._lock_path.open("a+", encoding="utf-8") as fh:
            fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
            try:
                state = self._load_unlocked()
                akey = self._alert_key(repo_node_id, number, head_sha, reason, incident_epoch)
                if akey not in state["pending_alerts"]:
                    return False
                state["pending_alerts"][akey]["delivered"] = True
                self._save_unlocked(state)
                return True
            finally:
                fcntl.flock(fh.fileno(), fcntl.LOCK_UN)
