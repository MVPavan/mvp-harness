"""Production generic Beads Hub sync (`bd 1.3.0`) with staged parity-before-publication."""

from __future__ import annotations

import concurrent.futures
import fcntl
import hashlib
import json
import re
import subprocess
from collections.abc import Callable, Mapping, Sequence
from datetime import datetime
from pathlib import Path
from typing import Any

from pydantic import BaseModel, ConfigDict, Field, ValidationError, field_validator

BEAD_ID_RE = re.compile(r"^[a-z0-9][a-z0-9._-]{0,63}$")
LOGICAL_KEY_RE = re.compile(r"^[a-z0-9_][a-z0-9._-]{0,63}$")

ALLOWED_HUB_FAILURE_CODES: frozenset[str] = frozenset(
    {
        "empty_source_list",
        "source_resolution_failed",
        "source_missing_or_unmounted",
        "where_failed",
        "source_export_or_drift_failed",
        "source_generation_drift",
        "invalid_bead_id_format",
        "schema_validation_failed",
        "export_failed",
        "duplicate_bead_id",
        "duplicate_bead_id_collision",
        "unexplained_count_drop",
        "obsolete_hub_rows_present",
        "row_set_parity_mismatch",
        "hub_import_failed",
        "canonical_row_parity_mismatch",
        "staged_parity_failed",
        "staged_snapshot_tampered",
        "hub_export_failed",
        "store_safety_violation",
        "command_timeout_or_error",
    }
)


class HubSyncError(RuntimeError):
    """Base error for Beads Hub sync safety or verification failures."""


class HubCollisionError(HubSyncError):
    """Raised when two distinct source stores (or rows within one store) emit the same bead ID."""


class HubStoreSafetyError(HubSyncError):
    """Raised when hub/source disjointness, binding drift, prior-state consistency, or zero-remote invariants fail."""


class HubSourceSpec(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid")

    logical_key: str
    root_path: str
    is_worktree_alias_of: str | None = None

    @field_validator("logical_key")
    @classmethod
    def _valid_key(cls, v: str) -> str:
        if not LOGICAL_KEY_RE.fullmatch(v):
            raise ValueError(f"invalid logical_key: {v!r}")
        return v


class SourceExportRecord(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid")

    logical_key: str
    root_path: str
    physical_store: str
    observed_at: datetime
    manifest_sha: str
    row_count: int
    is_worktree_alias_of: str | None = None


class HubHealthRecord(BaseModel):
    """Published independently of active_generation.json on every sync attempt (closed codes only)."""

    model_config = ConfigDict(frozen=True, extra="forbid")

    last_attempt_at: datetime
    last_attempt_ok: bool
    last_verified_generation: int
    last_success_at: datetime | None = None
    expected_sources: tuple[str, ...]
    observed_sources: tuple[str, ...]
    failed_sources: dict[str, str] = Field(default_factory=dict)
    per_source_observed_at: dict[str, datetime] = Field(default_factory=dict)
    failure_code: str | None = None

    @field_validator("failure_code")
    @classmethod
    def _valid_failure_code(cls, v: str | None) -> str | None:
        if v is not None and v not in ALLOWED_HUB_FAILURE_CODES:
            raise ValueError(f"disallowed hub failure_code: {v!r}")
        return v

    @field_validator("failed_sources")
    @classmethod
    def _valid_failed_sources(cls, v: dict[str, str]) -> dict[str, str]:
        for k, code in v.items():
            if not LOGICAL_KEY_RE.fullmatch(k):
                raise ValueError(f"disallowed failed_sources key: {k!r}")
            if code not in ALLOWED_HUB_FAILURE_CODES:
                raise ValueError(f"disallowed failed_sources code for {k!r}: {code!r}")
        return v

    @field_validator("expected_sources", "observed_sources")
    @classmethod
    def _valid_source_keys(cls, v: tuple[str, ...]) -> tuple[str, ...]:
        for k in v:
            if not LOGICAL_KEY_RE.fullmatch(k):
                raise ValueError(f"disallowed source logical_key: {k!r}")
        return v


class HubSyncResult(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid")

    published: bool
    generation: int
    changed_rows_imported: int
    total_rows: int
    hub_manifest_before: str
    hub_manifest_after: str
    health: HubHealthRecord


NON_SEMANTIC_ROW_KEYS: frozenset[str] = frozenset(
    {"updated_at", "compaction_level", "comment_count", "dependency_count", "dependent_count"}
)


def _validate_optional_iso(raw: Any, field_name: str) -> None:
    if raw is None or raw == "":
        return
    if not isinstance(raw, str):
        raise HubSyncError(f"schema_validation_failed:{field_name}")
    text = raw.strip()
    if not text:
        return
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        datetime.fromisoformat(text)
    except ValueError as exc:
        raise HubSyncError(f"schema_validation_failed:{field_name}") from exc


def validate_export_row(row: Any) -> dict[str, Any]:
    """Validate native types and semantics of every query-consumed & canonicalized Beads row field."""
    if not isinstance(row, dict):
        raise HubSyncError("schema_validation_failed")
    raw_id = row.get("id")
    if not isinstance(raw_id, str) or raw_id != raw_id.strip() or not BEAD_ID_RE.fullmatch(raw_id):
        raise HubSyncError("invalid_bead_id_format")
    if not isinstance(row.get("title"), str) or not row["title"].strip():
        raise HubSyncError("schema_validation_failed")
    if not isinstance(row.get("status"), str) or not row["status"].strip() or row["status"] != row["status"].strip():
        raise HubSyncError("schema_validation_failed")

    for str_field in ("issue_type", "parent", "close_reason", "assignee"):
        val = row.get(str_field)
        if val is not None and not isinstance(val, str):
            raise HubSyncError(f"schema_validation_failed:{str_field}")

    labels = row.get("labels")
    if labels is not None and (not isinstance(labels, list) or not all(isinstance(x, str) for x in labels)):
        raise HubSyncError("schema_validation_failed:labels")

    deps = row.get("dependencies")
    if deps is not None:
        if not isinstance(deps, list):
            raise HubSyncError("schema_validation_failed:dependencies")
        for dep in deps:
            if not isinstance(dep, dict):
                raise HubSyncError("schema_validation_failed:dependencies")
            dep_id = dep.get("depends_on_id")
            if not isinstance(dep_id, str) or dep_id != dep_id.strip() or not dep_id:
                raise HubSyncError("schema_validation_failed:dependencies")
            if "type" in dep:
                dep_type = dep["type"]
                if not isinstance(dep_type, str) or not dep_type or dep_type != dep_type.strip():
                    raise HubSyncError("schema_validation_failed:dependencies")

    comments = row.get("comments")
    if comments is not None:
        if not isinstance(comments, list):
            raise HubSyncError("schema_validation_failed:comments")
        for c in comments:
            if not isinstance(c, dict):
                raise HubSyncError("schema_validation_failed:comments")
            for cfield in ("author", "text"):
                if cfield in c and not isinstance(c[cfield], str):
                    raise HubSyncError(f"schema_validation_failed:comments.{cfield}")

    for ts_field in ("defer_until", "started_at", "created_at", "updated_at", "closed_at", "lease_expires_at", "expires_at"):
        _validate_optional_iso(row.get(ts_field), ts_field)

    return row


def canonicalize_row(row: dict[str, Any]) -> dict[str, Any]:
    """Produce a stable semantic representation for full-row diff & parity verification."""
    out: dict[str, Any] = {}
    for k, v in sorted(row.items()):
        if k in NON_SEMANTIC_ROW_KEYS:
            continue
        if k == "comments" and isinstance(v, list):
            norm_c = sorted(
                (
                    {"author": str(c.get("author") or ""), "text": str(c.get("text") or "")}
                    for c in v
                    if isinstance(c, dict)
                ),
                key=lambda item: (item["author"], item["text"]),
            )
            out[k] = norm_c
        elif k == "dependencies" and isinstance(v, list):
            norm_d = sorted(
                (
                    {
                        "depends_on_id": str(d.get("depends_on_id") or ""),
                        "type": str(d.get("type") or ""),
                    }
                    for d in v
                    if isinstance(d, dict)
                ),
                key=lambda item: (item["depends_on_id"], item["type"]),
            )
            out[k] = norm_d
        elif k == "labels" and isinstance(v, list):
            out[k] = sorted(str(x) for x in v)
        else:
            out[k] = v
    return out


def _dolt_manifest_evidence(store_or_root: Path) -> tuple[int, str]:
    beads_dir = store_or_root if store_or_root.name == ".beads" else (store_or_root / ".beads")
    dolt_root = beads_dir / "embeddeddolt"
    manifests = sorted(dolt_root.glob("*/.dolt/noms/manifest")) if dolt_root.exists() else []
    h = hashlib.sha256()
    for mf in manifests:
        h.update(str(mf.relative_to(dolt_root)).encode("utf-8"))
        h.update(b"\0")
        h.update(mf.read_bytes())
        h.update(b"\0")
    return len(manifests), h.hexdigest()


def _sanitized_bd_env(base_env: dict[str, str]) -> dict[str, str]:
    env = dict(base_env)
    env["BD_NO_REMOTE_ADOPT"] = "1"
    return env


def _run_cmd(
    cmd: list[str],
    *,
    cwd: Path,
    env: dict[str, str],
    stdin: str | None = None,
    timeout: float = 30.0,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        cmd,
        cwd=str(cwd),
        env=env,
        input=stdin,
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )


def _resolve_bd_where(root: Path, *, env: dict[str, str], bd_bin: str) -> Path:
    """Strictly parse `bd --readonly where` output and return the resolved absolute `.beads` dir."""
    proc = _run_cmd(
        [bd_bin, "--readonly", "--directory", str(root), "where"],
        cwd=root,
        env=env,
    )
    if proc.returncode != 0:
        raise HubSyncError(f"bd --readonly where failed for {root} (rc={proc.returncode})")

    candidates: list[Path] = []
    for raw_line in proc.stdout.splitlines():
        if not raw_line.strip():
            continue
        is_indented = raw_line[0].isspace()
        stripped = raw_line.strip()
        lower = stripped.lower()

        if lower.startswith("path:"):
            val = stripped.split(":", 1)[1].strip()
            p = Path(val)
            if not p.is_absolute() or p.name != ".beads" or not p.is_dir():
                raise HubSyncError("ambiguous_where_output")
            candidates.append(p.resolve())
        elif is_indented and lower.startswith(("prefix:", "database:", "via:", "redirect:")):
            continue
        elif not is_indented:
            p = Path(stripped)
            if not p.is_absolute() or p.name != ".beads" or not p.is_dir():
                raise HubSyncError("ambiguous_where_output")
            candidates.append(p.resolve())
        else:
            raise HubSyncError("ambiguous_where_output")

    unique = sorted(set(candidates))
    if len(unique) != 1:
        raise HubSyncError("ambiguous_where_output")
    return unique[0]


def _verify_hub_zero_remotes(hub_dir: Path, *, env: dict[str, str], bd_bin: str) -> None:
    if (hub_dir / ".git").exists():
        git_rem = _run_cmd(["git", "remote"], cwd=hub_dir, env=env)
        if git_rem.returncode != 0 or git_rem.stdout.strip():
            raise HubStoreSafetyError("hub repository must have zero git remotes")
    dolt_rem = _run_cmd(
        [bd_bin, "--readonly", "--directory", str(hub_dir), "dolt", "remote", "list"],
        cwd=hub_dir,
        env=env,
    )
    if dolt_rem.returncode != 0:
        detail = (dolt_rem.stderr or dolt_rem.stdout).strip()
        if "no remotes" not in detail.lower():
            raise HubStoreSafetyError(
                f"hub Dolt remote verification failed (rc={dolt_rem.returncode})"
            )
    else:
        lines = [
            ln.strip()
            for ln in dolt_rem.stdout.splitlines()
            if ln.strip() and "no remotes" not in ln.lower()
        ]
        if lines:
            raise HubStoreSafetyError("hub Dolt store must have zero remotes")


def _authorized_hub_beads_path(hub_resolved: Path) -> Path:
    """Independently establish the authorized isolated `.beads` store inside `hub_resolved` (no redirects!)."""
    direct = hub_resolved / ".beads"
    if direct.is_symlink() or not direct.is_dir():
        raise HubStoreSafetyError("hub .beads directory must be a real non-symlink directory inside hub_dir")
    resolved = direct.resolve()
    try:
        resolved.relative_to(hub_resolved)
    except ValueError as exc:
        raise HubStoreSafetyError("hub .beads resolves outside hub_dir") from exc
    return resolved


def _verify_store_bindings(
    hub_resolved: Path,
    authorized_hub_beads: Path,
    sources: Sequence[HubSourceSpec],
    expected_source_beads: Mapping[str, Path],
    *,
    env: dict[str, str],
    bd_bin: str,
) -> Path:
    """Resolve sources FIRST, then verify hub remotes & hub identity LAST immediately before mutation/flip."""
    for src in sources:
        try:
            cur_src_beads = _resolve_bd_where(Path(src.root_path), env=env, bd_bin=bd_bin)
        except HubSyncError as exc:
            raise HubStoreSafetyError(f"source {src.logical_key!r} binding resolution failed") from exc
        if cur_src_beads != expected_source_beads[src.logical_key]:
            raise HubStoreSafetyError(f"source {src.logical_key!r} store identity drifted since preflight")
        if cur_src_beads == authorized_hub_beads:
            raise HubStoreSafetyError(
                f"disjoint-store violation: source {src.logical_key!r} resolves to hub store"
            )

    _verify_hub_zero_remotes(hub_resolved, env=env, bd_bin=bd_bin)
    try:
        current_hub_beads = _resolve_bd_where(hub_resolved, env=env, bd_bin=bd_bin)
    except HubSyncError as exc:
        raise HubStoreSafetyError("hub store binding resolution failed") from exc
    if current_hub_beads != authorized_hub_beads:
        raise HubStoreSafetyError(
            f"hub store identity drifted or redirected ({current_hub_beads} != {authorized_hub_beads})"
        )
    return current_hub_beads


def _export_store_rows(beads_dir: Path, *, env: dict[str, str], bd_bin: str) -> dict[str, dict[str, Any]]:
    db_parent = beads_dir.parent if beads_dir.name == ".beads" else beads_dir
    proc = _run_cmd(
        [bd_bin, "--readonly", "--directory", str(db_parent), "export"],
        cwd=db_parent,
        env=env,
    )
    if proc.returncode != 0:
        raise HubSyncError(f"bd --readonly export failed for {db_parent} (rc={proc.returncode})")
    rows: dict[str, dict[str, Any]] = {}
    for line_no, raw in enumerate(proc.stdout.splitlines(), start=1):
        stripped = raw.strip()
        if not stripped:
            continue
        try:
            parsed = json.loads(stripped)
        except json.JSONDecodeError as exc:
            raise HubSyncError(f"schema_validation_failed:line_{line_no}") from exc
        row = validate_export_row(parsed)
        bid = str(row["id"])
        if bid in rows:
            raise HubCollisionError("duplicate_bead_id_within_store")
        rows[bid] = row
    return rows


def _atomic_write_bytes(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_bytes(data)
    tmp.replace(path)


def _atomic_write_json(path: Path, payload: Any) -> bytes:
    data = (json.dumps(payload, sort_keys=True, indent=2) + "\n").encode("utf-8")
    _atomic_write_bytes(path, data)
    return data


def _read_verified_file_unlocked(hub_resolved: Path, rel: Any, expected_sha: Any, label: str) -> bytes:
    if not isinstance(rel, str) or not rel.strip() or "\x00" in rel:
        raise HubSyncError(f"active_generation.json missing or invalid {label}_rel")
    if not isinstance(expected_sha, str) or len(expected_sha) != 64:
        raise HubSyncError(f"active_generation.json missing required 64-hex {label}_sha256")
    try:
        int(expected_sha, 16)
    except ValueError as exc:
        raise HubSyncError(f"active_generation.json {label}_sha256 is not valid hex") from exc
    try:
        target = (hub_resolved / rel).resolve()
        target.relative_to(hub_resolved)
    except (ValueError, OSError) as exc:
        raise HubSyncError(f"active_generation {label}_rel escapes hub directory or is invalid") from exc
    if not target.is_file():
        raise HubSyncError(f"published {label} missing: {target}")
    try:
        raw_bytes = target.read_bytes()
    except OSError as exc:
        raise HubSyncError(f"failed to read published {label}") from exc
    if hashlib.sha256(raw_bytes).hexdigest() != expected_sha:
        raise HubSyncError(f"published hub {label} SHA-256 mismatch")
    return raw_bytes


def load_verified_hub_state_unlocked(hub_resolved: Path) -> tuple[dict[str, Any], HubHealthRecord | None]:
    """Single shared crash-consistent verified-generation loader used by BOTH writer and reader."""
    health_path = hub_resolved / "health.json"
    top_health: HubHealthRecord | None = None
    if health_path.is_file():
        try:
            top_health = HubHealthRecord.model_validate_json(health_path.read_text(encoding="utf-8"))
        except (ValidationError, ValueError, json.JSONDecodeError, UnicodeDecodeError, OSError) as exc:
            raise HubSyncError("hub health.json failed closed schema validation") from exc

    ptr_path = hub_resolved / "active_generation.json"
    if not ptr_path.is_file():
        if top_health is not None and top_health.last_verified_generation > 0:
            raise HubSyncError("active_generation.json missing despite health reporting verified generation > 0")
        return {"generation": 0, "published_at": None, "sources": [], "provenance": {}, "rows": {}}, top_health

    try:
        ptr = json.loads(ptr_path.read_text(encoding="utf-8"))
    except (json.JSONDecodeError, UnicodeDecodeError, OSError, ValueError) as exc:
        raise HubSyncError("active_generation.json is unreadable or not valid JSON") from exc
    if not isinstance(ptr, dict):
        raise HubSyncError("active_generation.json must be a JSON object")

    gen_raw = ptr.get("generation")
    if not isinstance(gen_raw, int) or isinstance(gen_raw, bool) or gen_raw < 0:
        raise HubSyncError("active_generation.json has invalid generation")

    snap_rel = ptr.get("snapshot_rel")
    if gen_raw == 0 and snap_rel is None:
        if top_health is not None and top_health.last_verified_generation > 0:
            raise HubSyncError("zero active_generation.json conflicts with health last_verified_generation > 0")
        return {"generation": 0, "published_at": None, "sources": [], "provenance": {}, "rows": {}}, top_health

    raw_bytes = _read_verified_file_unlocked(hub_resolved, snap_rel, ptr.get("snapshot_sha256"), "snapshot")
    try:
        snap_parsed = json.loads(raw_bytes.decode("utf-8"))
    except (json.JSONDecodeError, UnicodeDecodeError, ValueError) as exc:
        raise HubSyncError("published hub snapshot is not valid UTF-8 JSON") from exc
    if not isinstance(snap_parsed, dict):
        raise HubSyncError("published hub snapshot root must be a JSON object")
    snap = dict(snap_parsed)

    if int(snap.get("generation") or 0) != gen_raw:
        raise HubSyncError("active_generation pointer generation mismatches snapshot generation")

    # Validate complete SourceExportRecord, physical-store alias binding, row-key, provenance, and counts (M9a)
    sources_val = snap.get("sources")
    if not isinstance(sources_val, list):
        raise HubSyncError("published hub snapshot has invalid sources list")
    seen_source_keys: set[str] = set()
    primary_records: dict[str, SourceExportRecord] = {}
    alias_records: list[SourceExportRecord] = []
    source_records_parsed: list[SourceExportRecord] = []
    for s in sources_val:
        if not isinstance(s, dict):
            raise HubSyncError("published hub snapshot source entry must be an object")
        raw_obs = s.get("observed_at")
        if not isinstance(raw_obs, str) or not raw_obs.strip():
            raise HubSyncError("published hub snapshot source observed_at must be a timezone-aware ISO-8601 string")
        obs_str = raw_obs.strip()
        if obs_str.endswith("Z"):
            obs_str = obs_str[:-1] + "+00:00"
        try:
            obs_dt = datetime.fromisoformat(obs_str)
        except ValueError as exc:
            raise HubSyncError("published hub snapshot source observed_at is not valid ISO-8601") from exc
        if obs_dt.tzinfo is None or obs_dt.utcoffset() is None:
            raise HubSyncError("published hub snapshot source observed_at must be timezone-aware")
        try:
            rec = SourceExportRecord.model_validate(s)
        except ValidationError as exc:
            raise HubSyncError("published hub snapshot source entry failed schema validation") from exc
        if not LOGICAL_KEY_RE.fullmatch(rec.logical_key) or rec.logical_key in seen_source_keys:
            raise HubSyncError("published hub snapshot has invalid or duplicate source logical_key")
        if rec.row_count < 0 or not rec.physical_store.strip():
            raise HubSyncError("published hub snapshot source entry has invalid row_count or physical_store")
        seen_source_keys.add(rec.logical_key)
        source_records_parsed.append(rec)
        if rec.is_worktree_alias_of is None:
            primary_records[rec.logical_key] = rec
        else:
            if not LOGICAL_KEY_RE.fullmatch(rec.is_worktree_alias_of):
                raise HubSyncError("published hub snapshot source entry has invalid is_worktree_alias_of")
            alias_records.append(rec)

    # Distinct primary projects cannot share a physical store; every alias MUST share its declared primary's
    # physical_store AND exact observation timestamp! (M9a)
    if len({r.physical_store for r in primary_records.values()}) != len(primary_records):
        raise HubSyncError("published hub snapshot has multiple primary sources sharing one physical_store")
    for arec in alias_records:
        target_primary = arec.is_worktree_alias_of
        assert target_primary is not None
        if target_primary not in primary_records:
            raise HubSyncError(f"worktree alias {arec.logical_key!r} points to absent primary {target_primary!r}")
        primary_rec = primary_records[target_primary]
        if arec.physical_store != primary_rec.physical_store:
            raise HubSyncError(
                f"worktree alias {arec.logical_key!r} physical_store mismatches declared primary {target_primary!r}"
            )
        if arec.observed_at != primary_rec.observed_at:
            raise HubSyncError(
                f"worktree alias {arec.logical_key!r} observed_at mismatches declared primary {target_primary!r}"
            )
    snap["sources"] = [rec.model_dump(mode="json") for rec in source_records_parsed]
    valid_primaries = set(primary_records.keys())

    prov_val = snap.get("provenance")
    if not isinstance(prov_val, dict) or not all(
        isinstance(k, str) and isinstance(v, str) for k, v in prov_val.items()
    ):
        raise HubSyncError("published hub snapshot has invalid provenance map")
    rows_val = snap.get("rows")
    if not isinstance(rows_val, dict):
        raise HubSyncError("published hub snapshot has invalid rows map")

    actual_primary_counts: dict[str, int] = {p: 0 for p in valid_primaries}
    for bid, row_obj in rows_val.items():
        if not isinstance(bid, str):
            raise HubSyncError("published hub snapshot row key is not a string")
        validated = validate_export_row(row_obj)
        if bid != validated["id"]:
            raise HubSyncError("published hub snapshot row map key mismatches embedded bead id")
        owner = prov_val.get(bid)
        if owner not in valid_primaries:
            raise HubSyncError(f"published hub snapshot row {bid!r} has invalid or unenrolled owner {owner!r}")
        actual_primary_counts[owner] += 1
    if set(prov_val.keys()) != set(rows_val.keys()):
        raise HubSyncError("published hub snapshot provenance keys mismatch rows keys")
    for rec in source_records_parsed:
        primary = rec.is_worktree_alias_of or rec.logical_key
        if actual_primary_counts.get(primary, -1) != rec.row_count:
            raise HubSyncError(f"published hub snapshot row_count mismatch for source {rec.logical_key!r}")

    # Crash-consistent health recovery from generation-bound health committed inside active_generation.json
    effective_health: HubHealthRecord | None = top_health
    if top_health is None or top_health.last_verified_generation < gen_raw:
        if ptr.get("health_rel") is not None and ptr.get("health_sha256") is not None:
            h_bytes = _read_verified_file_unlocked(hub_resolved, ptr.get("health_rel"), ptr.get("health_sha256"), "health")
            try:
                effective_health = HubHealthRecord.model_validate_json(h_bytes.decode("utf-8"))
            except (ValidationError, ValueError, json.JSONDecodeError, UnicodeDecodeError) as exc:
                raise HubSyncError("generation-bound health.json failed closed schema validation") from exc
            if effective_health.last_verified_generation != gen_raw:
                raise HubSyncError("generation-bound health mismatches pointer generation")
        elif top_health is not None:
            raise HubSyncError(
                f"health last_verified_generation ({top_health.last_verified_generation}) != pointer generation ({gen_raw})"
            )
    elif top_health.last_verified_generation > gen_raw:
        raise HubSyncError(
            f"health last_verified_generation ({top_health.last_verified_generation}) > pointer generation ({gen_raw})"
        )

    return snap, effective_health


def _resolve_canonical_owner(specs: Sequence[HubSourceSpec]) -> str:
    """Resolve the single primary project key for a physical store shared by worktree aliases."""
    primaries = [s.logical_key for s in specs if s.is_worktree_alias_of is None]
    if len(primaries) == 1:
        primary = primaries[0]
        for s in specs:
            if s.is_worktree_alias_of is not None and s.is_worktree_alias_of != primary:
                raise HubStoreSafetyError(
                    f"worktree alias {s.logical_key!r} declares target {s.is_worktree_alias_of!r}, "
                    f"not resolved primary {primary!r}"
                )
        return primary
    if len(primaries) > 1:
        raise HubStoreSafetyError(
            f"multiple non-alias sources resolve to the same physical store: {sorted(primaries)}"
        )
    raise HubStoreSafetyError("worktree alias provided without its primary enrolled source")


def sync_hub(
    hub_dir: Path,
    sources: Sequence[HubSourceSpec],
    *,
    env: dict[str, str],
    now: datetime,
    bd_bin: str = "bd",
    max_workers: int = 4,
    pre_publish_hook: Callable[[Path], None] | None = None,
    mid_export_hook: Callable[[str], None] | None = None,
) -> HubSyncResult:
    """Run a serialized, disjoint, zero-remote, parity-verified Beads Hub refresh."""
    if now.tzinfo is None or now.utcoffset() is None:
        raise ValueError("sync_hub `now` must be timezone-aware")
    hub_resolved = hub_dir.resolve()
    safe_env = _sanitized_bd_env(env)
    lock_path = hub_resolved / ".hub-sync.lock"
    lock_path.parent.mkdir(parents=True, exist_ok=True)

    with lock_path.open("a+", encoding="utf-8") as lock_fh:
        fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX)
        try:
            # Load prior verified state via the SINGLE shared crash-consistent loader!
            # Rejects inconsistent prior state (e.g., deleted pointer with gen>0 health) BEFORE mutating health/gen!
            try:
                prior_snap, prior_health = load_verified_hub_state_unlocked(hub_resolved)
            except HubSyncError as exc:
                raise HubStoreSafetyError(f"inconsistent prior hub state: {exc}") from exc

            prev_gen = int(prior_snap.get("generation") or 0)
            prior_last_success = prior_health.last_success_at if prior_health else None
            prior_observed_at = dict(prior_health.per_source_observed_at) if prior_health else {}
            expected_keys = tuple(sorted({s.logical_key for s in sources}))
            failed_sources: dict[str, str] = {}
            completed_observed: set[str] = set()
            hub_m_before = "unreadable"

            def _publish_failure(failure_code: str) -> HubSyncResult:
                try:
                    _, hub_m_after = _dolt_manifest_evidence(hub_resolved)
                except OSError:
                    hub_m_after = "unreadable"
                health = HubHealthRecord(
                    last_attempt_at=now,
                    last_attempt_ok=False,
                    last_verified_generation=prev_gen,
                    last_success_at=prior_last_success,
                    expected_sources=expected_keys,
                    observed_sources=tuple(sorted(completed_observed)),
                    failed_sources=dict(failed_sources),
                    per_source_observed_at=prior_observed_at,
                    failure_code=failure_code,
                )
                _atomic_write_json(hub_resolved / "health.json", health.model_dump(mode="json"))
                return HubSyncResult(
                    published=False,
                    generation=prev_gen,
                    changed_rows_imported=0,
                    total_rows=0,
                    hub_manifest_before=hub_m_before,
                    hub_manifest_after=hub_m_after,
                    health=health,
                )

            try:
                hub_m_count, hub_m_before = _dolt_manifest_evidence(hub_resolved)
            except OSError:
                failed_sources["_hub"] = "hub_export_failed"
                return _publish_failure("hub_export_failed")

            # Independently verify authorized hub store
            try:
                authorized_hub_beads = _authorized_hub_beads_path(hub_resolved)
                _verify_hub_zero_remotes(hub_resolved, env=safe_env, bd_bin=bd_bin)
                resolved_hub_beads = _resolve_bd_where(hub_resolved, env=safe_env, bd_bin=bd_bin)
                if resolved_hub_beads != authorized_hub_beads:
                    raise HubStoreSafetyError(
                        f"hub store redirected outside hub_dir ({resolved_hub_beads} != {authorized_hub_beads})"
                    )
                if hub_m_count == 0:
                    raise HubStoreSafetyError(f"hub Dolt store has zero manifests: {hub_resolved}")
            except HubStoreSafetyError:
                failed_sources["_hub"] = "store_safety_violation"
                _publish_failure("store_safety_violation")
                raise
            except (HubSyncError, subprocess.TimeoutExpired, UnicodeDecodeError, OSError):
                failed_sources["_hub"] = "where_failed"
                return _publish_failure("where_failed")

            if not sources:
                failed_sources["_sources"] = "empty_source_list"
                return _publish_failure("empty_source_list")

            seen_keys: set[str] = set()
            for src in sources:
                if src.logical_key in seen_keys:
                    failed_sources[src.logical_key] = "store_safety_violation"
                    _publish_failure("store_safety_violation")
                    raise HubStoreSafetyError(f"duplicate logical_key enrolled: {src.logical_key!r}")
                seen_keys.add(src.logical_key)

            resolved_by_store: dict[Path, list[HubSourceSpec]] = {}
            expected_source_beads: dict[str, Path] = {}
            for src in sources:
                src_path = Path(src.root_path)
                if not src_path.is_dir() or not (src_path / ".beads").is_dir():
                    failed_sources[src.logical_key] = "source_missing_or_unmounted"
                    continue
                try:
                    phys_beads = _resolve_bd_where(src_path, env=safe_env, bd_bin=bd_bin)
                except (HubSyncError, subprocess.TimeoutExpired, UnicodeDecodeError, OSError):
                    failed_sources[src.logical_key] = "where_failed"
                    continue
                if phys_beads == authorized_hub_beads:
                    failed_sources[src.logical_key] = "store_safety_violation"
                    _publish_failure("store_safety_violation")
                    raise HubStoreSafetyError(
                        f"disjoint-store violation: source {src.logical_key!r} resolves to hub store"
                    )
                expected_source_beads[src.logical_key] = phys_beads
                resolved_by_store.setdefault(phys_beads, []).append(src)

            if failed_sources:
                return _publish_failure("source_resolution_failed")

            canonical_owners: dict[Path, str] = {}
            for phys_beads, specs in resolved_by_store.items():
                try:
                    canonical_owners[phys_beads] = _resolve_canonical_owner(specs)
                except HubStoreSafetyError:
                    for s in specs:
                        failed_sources[s.logical_key] = "store_safety_violation"
                    _publish_failure("store_safety_violation")
                    raise

            # Step 2: Parallel read-only exports with before/after Dolt manifest drift detection
            def _export_one(
                phys_beads: Path, specs: list[HubSourceSpec]
            ) -> tuple[Path, list[HubSourceSpec], dict[str, dict[str, Any]], str]:
                m_cnt_before, m_sha_before = _dolt_manifest_evidence(phys_beads)
                if m_cnt_before == 0:
                    raise HubSyncError("export_failed")
                rows = _export_store_rows(phys_beads, env=safe_env, bd_bin=bd_bin)
                if mid_export_hook is not None:
                    mid_export_hook(canonical_owners[phys_beads])
                m_cnt_after, m_sha_after = _dolt_manifest_evidence(phys_beads)
                if m_cnt_after != m_cnt_before or m_sha_after != m_sha_before:
                    raise HubSyncError("source_generation_drift")
                return phys_beads, specs, rows, m_sha_after

            exported_stores: list[tuple[Path, list[HubSourceSpec], dict[str, dict[str, Any]], str]] = []
            collision_exc: HubCollisionError | None = None
            with concurrent.futures.ThreadPoolExecutor(
                max_workers=max(1, min(max_workers, len(resolved_by_store)))
            ) as pool:
                fut_map = {
                    pool.submit(_export_one, phys_beads, specs): specs
                    for phys_beads, specs in resolved_by_store.items()
                }
                for fut in concurrent.futures.as_completed(fut_map):
                    specs = fut_map[fut]
                    try:
                        res_item = fut.result()
                        exported_stores.append(res_item)
                        for s in specs:
                            completed_observed.add(s.logical_key)
                    except HubCollisionError as exc:
                        collision_exc = exc
                        for s in specs:
                            failed_sources[s.logical_key] = "duplicate_bead_id"
                    except (subprocess.TimeoutExpired, UnicodeDecodeError, OSError):
                        for s in specs:
                            failed_sources[s.logical_key] = "command_timeout_or_error"
                    except Exception as exc:  # noqa: BLE001
                        msg = str(exc)
                        if "source_generation_drift" in msg:
                            code = "source_generation_drift"
                        elif "invalid_bead_id_format" in msg:
                            code = "invalid_bead_id_format"
                        elif "schema_validation_failed" in msg:
                            code = "schema_validation_failed"
                        else:
                            code = "export_failed"
                        for s in specs:
                            failed_sources[s.logical_key] = code

            if collision_exc is not None:
                _publish_failure("duplicate_bead_id_collision")
                raise collision_exc
            if failed_sources:
                return _publish_failure("source_export_or_drift_failed")

            # Step 3: Global ID uniqueness, provenance binding & unexplained drop detection
            prior_counts: dict[str, int] = {}
            for s_entry in prior_snap.get("sources") or []:
                prior_counts[str(s_entry["logical_key"])] = int(s_entry.get("row_count") or 0)

            merged_rows: dict[str, dict[str, Any]] = {}
            provenance: dict[str, str] = {}
            source_records: list[SourceExportRecord] = []
            new_observed_at = dict(prior_observed_at)

            for phys_beads, specs, rows, manifest_sha in sorted(exported_stores, key=lambda x: str(x[0])):
                canonical_owner = canonical_owners[phys_beads]
                for s in specs:
                    if s.logical_key in prior_counts and len(rows) < prior_counts[s.logical_key]:
                        failed_sources[s.logical_key] = "unexplained_count_drop"
                if failed_sources:
                    return _publish_failure("unexplained_count_drop")
                for bid, row in rows.items():
                    if bid in merged_rows:
                        failed_sources[canonical_owner] = "duplicate_bead_id"
                        _publish_failure("duplicate_bead_id_collision")
                        raise HubCollisionError(
                            f"global bead ID collision between {provenance[bid]!r} and {canonical_owner!r}"
                        )
                    merged_rows[bid] = row
                    provenance[bid] = canonical_owner
                for s in specs:
                    new_observed_at[s.logical_key] = now
                    source_records.append(
                        SourceExportRecord(
                            logical_key=s.logical_key,
                            root_path=s.root_path,
                            physical_store=str(phys_beads),
                            observed_at=now,
                            manifest_sha=manifest_sha,
                            row_count=len(rows),
                            is_worktree_alias_of=s.is_worktree_alias_of,
                        )
                    )

            # Step 4: Export existing hub rows & compute canonical diff BEFORE verifying bindings for import
            try:
                existing_hub_rows = _export_store_rows(authorized_hub_beads, env=safe_env, bd_bin=bd_bin)
            except (HubSyncError, subprocess.TimeoutExpired, UnicodeDecodeError, OSError):
                failed_sources["_hub"] = "hub_export_failed"
                return _publish_failure("hub_export_failed")

            obsolete_ids = sorted(set(existing_hub_rows) - set(merged_rows))
            if obsolete_ids:
                failed_sources["_hub"] = "obsolete_hub_rows_present"
                return _publish_failure("row_set_parity_mismatch")

            changed_rows: list[dict[str, Any]] = []
            for bid, row in sorted(merged_rows.items()):
                existing = existing_hub_rows.get(bid)
                if existing is None or canonicalize_row(existing) != canonicalize_row(row):
                    changed_rows.append(row)

            # Serialize payload FIRST; verify sources then hub LAST; ZERO intervening work before bd import!
            if changed_rows:
                jsonl_payload = "\n".join(json.dumps(r, sort_keys=True) for r in changed_rows) + "\n"
                try:
                    verified_hub_beads = _verify_store_bindings(
                        hub_resolved,
                        authorized_hub_beads,
                        sources,
                        expected_source_beads,
                        env=safe_env,
                        bd_bin=bd_bin,
                    )
                except HubStoreSafetyError:
                    failed_sources["_hub"] = "store_safety_violation"
                    _publish_failure("store_safety_violation")
                    raise
                except (subprocess.TimeoutExpired, UnicodeDecodeError, OSError):
                    failed_sources["_hub"] = "command_timeout_or_error"
                    return _publish_failure("command_timeout_or_error")

                try:
                    imp = _run_cmd(
                        [bd_bin, "--directory", str(verified_hub_beads.parent), "import", "--allow-stale", "-"],
                        cwd=verified_hub_beads.parent,
                        env=safe_env,
                        stdin=jsonl_payload,
                    )
                except (subprocess.TimeoutExpired, UnicodeDecodeError, OSError):
                    failed_sources["_hub"] = "hub_import_failed"
                    return _publish_failure("hub_import_failed")
                if imp.returncode != 0:
                    failed_sources["_hub"] = "hub_import_failed"
                    return _publish_failure("hub_import_failed")

            # Step 5: Verify EXACT row-set & canonical parity BEFORE staging & atomic publication!
            try:
                post_hub_rows = _export_store_rows(authorized_hub_beads, env=safe_env, bd_bin=bd_bin)
            except (HubSyncError, subprocess.TimeoutExpired, UnicodeDecodeError, OSError):
                failed_sources["_hub"] = "hub_export_failed"
                return _publish_failure("hub_export_failed")

            if set(post_hub_rows) != set(merged_rows):
                failed_sources["_hub"] = "row_set_parity_mismatch"
                return _publish_failure("staged_parity_failed")
            for bid, expected_row in merged_rows.items():
                if canonicalize_row(post_hub_rows[bid]) != canonicalize_row(expected_row):
                    failed_sources["_hub"] = "canonical_row_parity_mismatch"
                    return _publish_failure("staged_parity_failed")

            next_gen = prev_gen + 1
            gen_dir = hub_resolved / "generations" / f"gen-{next_gen:06d}"
            snapshot_payload = {
                "schema_version": "1.0",
                "generation": next_gen,
                "published_at": now.isoformat(),
                "sources": [sr.model_dump(mode="json") for sr in source_records],
                "provenance": provenance,
                "rows": merged_rows,
            }
            snapshot_path = gen_dir / "snapshot.json"
            health = HubHealthRecord(
                last_attempt_at=now,
                last_attempt_ok=True,
                last_verified_generation=next_gen,
                last_success_at=now,
                expected_sources=expected_keys,
                observed_sources=expected_keys,
                failed_sources={},
                per_source_observed_at=new_observed_at,
                failure_code=None,
            )
            gen_health_path = gen_dir / "health.json"
            try:
                gen_dir.mkdir(parents=True, exist_ok=True)
                staged_bytes = _atomic_write_json(snapshot_path, snapshot_payload)
                expected_snapshot_sha = hashlib.sha256(staged_bytes).hexdigest()
                staged_health_bytes = _atomic_write_json(gen_health_path, health.model_dump(mode="json"))
                expected_health_sha = hashlib.sha256(staged_health_bytes).hexdigest()
            except OSError:
                failed_sources["_hub"] = "staged_snapshot_tampered"
                return _publish_failure("staged_snapshot_tampered")

            if pre_publish_hook is not None:
                pre_publish_hook(snapshot_path)

            # Verify staged files, collect manifest, and serialize pointer BEFORE final binding check (B1)!
            try:
                if (
                    not snapshot_path.is_file()
                    or hashlib.sha256(snapshot_path.read_bytes()).hexdigest() != expected_snapshot_sha
                    or not gen_health_path.is_file()
                    or hashlib.sha256(gen_health_path.read_bytes()).hexdigest() != expected_health_sha
                ):
                    failed_sources["_hub"] = "staged_snapshot_tampered"
                    return _publish_failure("staged_snapshot_tampered")
                _, hub_m_after = _dolt_manifest_evidence(hub_resolved)
            except OSError:
                failed_sources["_hub"] = "staged_snapshot_tampered"
                return _publish_failure("staged_snapshot_tampered")

            pointer_bytes = (
                json.dumps(
                    {
                        "generation": next_gen,
                        "snapshot_rel": snapshot_path.relative_to(hub_resolved).as_posix(),
                        "published_at": now.isoformat(),
                        "snapshot_sha256": expected_snapshot_sha,
                        "health_rel": gen_health_path.relative_to(hub_resolved).as_posix(),
                        "health_sha256": expected_health_sha,
                    },
                    sort_keys=True,
                    indent=2,
                )
                + "\n"
            ).encode("utf-8")

            # Final store-binding & zero-remote check IMMEDIATELY BEFORE atomic pointer replacement (ZERO intervening work)!
            try:
                _verify_store_bindings(
                    hub_resolved,
                    authorized_hub_beads,
                    sources,
                    expected_source_beads,
                    env=safe_env,
                    bd_bin=bd_bin,
                )
            except HubStoreSafetyError:
                failed_sources["_hub"] = "store_safety_violation"
                _publish_failure("store_safety_violation")
                raise
            except (subprocess.TimeoutExpired, UnicodeDecodeError, OSError):
                failed_sources["_hub"] = "command_timeout_or_error"
                return _publish_failure("command_timeout_or_error")

            try:
                _atomic_write_bytes(hub_resolved / "active_generation.json", pointer_bytes)
            except OSError:
                failed_sources["_hub"] = "staged_snapshot_tampered"
                return _publish_failure("staged_snapshot_tampered")
            _atomic_write_json(hub_resolved / "health.json", health.model_dump(mode="json"))

            return HubSyncResult(
                published=True,
                generation=next_gen,
                changed_rows_imported=len(changed_rows),
                total_rows=len(merged_rows),
                hub_manifest_before=hub_m_before,
                hub_manifest_after=hub_m_after,
                health=health,
            )
        finally:
            fcntl.flock(lock_fh.fileno(), fcntl.LOCK_UN)
