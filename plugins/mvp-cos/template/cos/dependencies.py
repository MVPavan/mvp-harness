"""Private cross-project producer-criterion hold store (never overloads mirror external_ref)."""

from __future__ import annotations

import fcntl
import json
from collections.abc import Mapping, Sequence
from datetime import datetime
from pathlib import Path

from cos.binding import ProducerHoldRecord


class ProducerHoldStore:
    """Lock-protected local store for private cross-project producer-criterion holds.

    When `alias_to_primary` is provided, every stored/queried hold is canonicalized through
    the exact verified enrollment alias map so hub queries and live pre-dispatch revalidation
    always agree on project identity.
    """

    def __init__(
        self,
        store_path: Path,
        *,
        alias_to_primary: Mapping[str, str] | None = None,
    ) -> None:
        self._path = store_path
        self._lock_path = store_path.with_suffix(".lock")
        self._alias_to_primary: dict[str, str] = dict(alias_to_primary or {})

    def canonicalize_project(self, project: str) -> str:
        return self._alias_to_primary.get(project, project)

    def _canonicalize_record(self, record: ProducerHoldRecord) -> ProducerHoldRecord:
        canon_consumer = self.canonicalize_project(record.consumer_project)
        canon_producer = self.canonicalize_project(record.producer_project)
        if canon_consumer == record.consumer_project and canon_producer == record.producer_project:
            return record
        return record.model_copy(
            update={"consumer_project": canon_consumer, "producer_project": canon_producer}
        )

    def _read_unlocked(self) -> list[ProducerHoldRecord]:
        if not self._path.exists() and not self._path.is_symlink():
            return []
        if not self._path.is_file():
            raise OSError(f"producer hold store path is not a regular file: {self._path}")
        raw = json.loads(self._path.read_text(encoding="utf-8"))
        if not isinstance(raw, list):
            raise TypeError("producer hold store must contain a JSON array")
        return [self._canonicalize_record(ProducerHoldRecord.model_validate(item)) for item in raw]

    def _write_unlocked(self, records: list[ProducerHoldRecord]) -> None:
        self._path.parent.mkdir(parents=True, exist_ok=True)
        payload = [r.model_dump(mode="json") for r in records]
        tmp = self._path.with_suffix(".tmp")
        tmp.write_text(json.dumps(payload, sort_keys=True, indent=2) + "\n", encoding="utf-8")
        tmp.replace(self._path)

    def list_holds(self) -> list[ProducerHoldRecord]:
        self._lock_path.parent.mkdir(parents=True, exist_ok=True)
        with self._lock_path.open("a+", encoding="utf-8") as fh:
            fcntl.flock(fh.fileno(), fcntl.LOCK_SH)
            try:
                return self._read_unlocked()
            finally:
                fcntl.flock(fh.fileno(), fcntl.LOCK_UN)

    def upsert_hold(self, record: ProducerHoldRecord) -> None:
        """Insert or update a canonicalized hold keyed by (producer, criterion, consumer, bead_id)."""
        canonical = self._canonicalize_record(record)
        self._lock_path.parent.mkdir(parents=True, exist_ok=True)
        with self._lock_path.open("a+", encoding="utf-8") as fh:
            fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
            try:
                records = self._read_unlocked()
                key = (
                    canonical.producer_project,
                    canonical.criterion,
                    canonical.consumer_project,
                    canonical.consumer_bead_id,
                )
                updated = [
                    r
                    for r in records
                    if (r.producer_project, r.criterion, r.consumer_project, r.consumer_bead_id) != key
                ]
                updated.append(canonical)
                self._write_unlocked(updated)
            finally:
                fcntl.flock(fh.fileno(), fcntl.LOCK_UN)

    def active_blocking_holds(
        self,
        *,
        consumer_project: str,
        consumer_bead_id: str,
        now: datetime,
        consumer_project_aliases: Sequence[str] = (),
    ) -> list[ProducerHoldRecord]:
        valid_keys = {
            self.canonicalize_project(consumer_project),
            consumer_project,
            *(self.canonicalize_project(a) for a in consumer_project_aliases),
            *consumer_project_aliases,
        }
        return [
            r
            for r in self.list_holds()
            if r.consumer_project in valid_keys
            and r.consumer_bead_id == consumer_bead_id
            and not r.is_satisfied(now)
        ]

    def all_blocking_holds(self, *, now: datetime) -> list[ProducerHoldRecord]:
        return [r for r in self.list_holds() if not r.is_satisfied(now)]
