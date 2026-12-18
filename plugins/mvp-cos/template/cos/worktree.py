"""Three-class worktree asset setup, trusted manifest verification, and descriptor-safe teardown."""

from __future__ import annotations

import errno
import fcntl
import hashlib
import json
import os
import shutil
import stat
import subprocess
from collections.abc import Callable, Sequence
from pathlib import Path
from typing import Any

from pydantic import BaseModel, ConfigDict, Field


class WorktreePolicyError(RuntimeError):
    """Raised when worktree setup, pre-flight, or teardown violates safety invariants."""


class WorktreeAssetPolicy(BaseModel):
    """Per-repo 3-class worktree asset policy (immutable shared, mutable local, explicit config)."""

    model_config = ConfigDict(frozen=True, extra="forbid")

    immutable_shared_links: dict[str, str] = Field(default_factory=dict)
    mutable_per_worktree: tuple[str, ...] = ()
    authorized_local_configs: tuple[str, ...] = ()
    ephemeral_ignored_prefixes: tuple[str, ...] = ("scratchpad/",)
    setup_sentinel_rel: str = ".cos-worktree-setup.json"
    require_readonly_immutable_targets: bool = True


def _policy_digest(policy: WorktreeAssetPolicy) -> str:
    payload = json.dumps(policy.model_dump(mode="json"), sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()


def _trusted_manifest_path(main_resolved: Path, wt_resolved: Path) -> Path:
    wt_hash = hashlib.sha256(str(wt_resolved).encode("utf-8")).hexdigest()[:32]
    return main_resolved / ".git" / "cos-worktree-manifests" / f"{wt_hash}.json"


def _norm_rel(rel: str) -> str:
    return Path(rel).as_posix().rstrip("/")


def _paths_overlap(a: str, b: str) -> bool:
    na, nb = _norm_rel(a), _norm_rel(b)
    return na == nb or na.startswith(f"{nb}/") or nb.startswith(f"{na}/")


def _validate_policy_disjoint(policy: WorktreeAssetPolicy) -> None:
    links = list(policy.immutable_shared_links.keys())
    mutables = list(policy.mutable_per_worktree)
    configs = list(policy.authorized_local_configs)
    sentinel = policy.setup_sentinel_rel

    for lk in links:
        for m in mutables:
            if _paths_overlap(lk, m):
                raise WorktreePolicyError(
                    f"policy overlap: immutable link {lk!r} overlaps mutable path {m!r}"
                )
        for c in configs:
            if _paths_overlap(lk, c):
                raise WorktreePolicyError(
                    f"policy overlap: immutable link {lk!r} overlaps local config {c!r}"
                )
        if _paths_overlap(lk, sentinel):
            raise WorktreePolicyError(f"policy overlap: immutable link {lk!r} overlaps sentinel")
    for m in mutables:
        for c in configs:
            if _paths_overlap(m, c):
                raise WorktreePolicyError(
                    f"policy overlap: mutable path {m!r} overlaps local config {c!r}"
                )
        if _paths_overlap(m, sentinel):
            raise WorktreePolicyError(f"policy overlap: mutable path {m!r} overlaps sentinel")


def _sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _resolve_within(root: Path, rel: str, *, label: str) -> Path:
    if Path(rel).is_absolute():
        raise WorktreePolicyError(f"{label} must be repo-relative, got absolute path {rel!r}")
    candidate = (root / rel).resolve()
    root_resolved = root.resolve()
    try:
        candidate.relative_to(root_resolved)
    except ValueError as exc:
        raise WorktreePolicyError(
            f"{label} {rel!r} escapes root {root_resolved} (resolved to {candidate})"
        ) from exc
    return candidate


def _assert_no_symlink_ancestors(root_resolved: Path, rel: str, *, include_leaf: bool) -> Path:
    if Path(rel).is_absolute():
        raise WorktreePolicyError(f"path must be relative, got {rel!r}")
    parts = Path(rel).parts
    if any(p in ("..", "") for p in parts):
        raise WorktreePolicyError(f"unsafe relative path component in {rel!r}")
    cur = root_resolved
    check_parts = parts if include_leaf else parts[:-1]
    for part in check_parts:
        cur = cur / part
        if cur.is_symlink():
            raise WorktreePolicyError(f"symlink ancestor refused at {cur} (while checking {rel!r})")
    leaf = root_resolved / rel
    if include_leaf and leaf.is_symlink():
        raise WorktreePolicyError(f"symlink leaf refused at {leaf}")
    return leaf


def _verify_immutable_target_readonly(target: Path) -> None:
    write_mask = stat.S_IWUSR | stat.S_IWGRP | stat.S_IWOTH
    mode = os.lstat(target).st_mode
    if mode & write_mask:
        raise WorktreePolicyError(
            f"immutable shared target {target} is writable (mode {oct(stat.S_IMODE(mode))}); "
            "chmod read-only before sharing"
        )
    if target.is_dir():
        for root, dirs, files in os.walk(target, followlinks=False):
            for name in (*dirs, *files):
                p = Path(root) / name
                st = os.lstat(p)
                if stat.S_ISLNK(st.st_mode):
                    raise WorktreePolicyError(f"symlink inside immutable shared target refused: {p}")
                if st.st_mode & write_mask:
                    raise WorktreePolicyError(
                        f"writable entry inside immutable shared target {p} (mode {oct(stat.S_IMODE(st.st_mode))})"
                    )


def _dir_fd_flags() -> int:
    return os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)


def _open_parent_dir_fd_nofollow(root_resolved: Path, rel: str) -> tuple[int, str]:
    """Walk every ancestor strictly via `dir_fd` + `O_NOFOLLOW` to eliminate TOCTOU symlink swaps."""
    parts = Path(rel).parts
    if not parts or Path(rel).is_absolute() or any(p in ("..", ".", "") for p in parts):
        raise WorktreePolicyError(f"unsafe relative deletion path {rel!r}")
    cur_fd = os.open(root_resolved, _dir_fd_flags())
    try:
        for part in parts[:-1]:
            next_fd = os.open(part, _dir_fd_flags(), dir_fd=cur_fd)
            os.close(cur_fd)
            cur_fd = next_fd
    except OSError as exc:
        os.close(cur_fd)
        raise WorktreePolicyError(
            f"descriptor-relative traversal refused for {rel!r}: {exc}"
        ) from exc
    return cur_fd, parts[-1]


def _rmtree_dir_fd(dir_fd: int) -> None:
    """Recursively remove directory contents using descriptor-relative syscalls only (no symlink traversal)."""
    for name in os.listdir(dir_fd):
        st = os.lstat(name, dir_fd=dir_fd)
        if stat.S_ISDIR(st.st_mode):
            child_fd = os.open(name, _dir_fd_flags(), dir_fd=dir_fd)
            try:
                _rmtree_dir_fd(child_fd)
            finally:
                os.close(child_fd)
            os.rmdir(name, dir_fd=dir_fd)
        else:
            os.unlink(name, dir_fd=dir_fd)


def _remove_tree_nofollow(root_resolved: Path, rel: str) -> None:
    """Safely remove a file or directory strictly inside root_resolved using `dir_fd` + `O_NOFOLLOW`."""
    try:
        parent_fd, leaf = _open_parent_dir_fd_nofollow(root_resolved, rel)
    except WorktreePolicyError as exc:
        if exc.__cause__ is not None and isinstance(exc.__cause__, FileNotFoundError):
            return
        raise
    try:
        try:
            st = os.lstat(leaf, dir_fd=parent_fd)
        except FileNotFoundError:
            return
        if stat.S_ISLNK(st.st_mode):
            raise WorktreePolicyError(f"refusing to delete symlink leaf via _remove_tree_nofollow: {rel!r}")
        if stat.S_ISDIR(st.st_mode):
            child_fd = os.open(leaf, _dir_fd_flags(), dir_fd=parent_fd)
            try:
                _rmtree_dir_fd(child_fd)
            finally:
                os.close(child_fd)
            os.rmdir(leaf, dir_fd=parent_fd)
        else:
            os.unlink(leaf, dir_fd=parent_fd)
    finally:
        os.close(parent_fd)


def _prune_empty_parents_nofollow(root_resolved: Path, rel: str) -> None:
    """Prune empty ancestor directories of `rel` inside `root_resolved` using dir_fd + O_NOFOLLOW."""
    parts = Path(rel).parts[:-1]
    while parts:
        rel_dir = Path(*parts).as_posix()
        try:
            parent_fd, leaf = _open_parent_dir_fd_nofollow(root_resolved, rel_dir)
        except WorktreePolicyError:
            break
        try:
            st = os.lstat(leaf, dir_fd=parent_fd)
            if not stat.S_ISDIR(st.st_mode):
                break
            os.rmdir(leaf, dir_fd=parent_fd)
        except OSError as exc:
            if exc.errno in (errno.ENOTEMPTY, errno.EEXIST, errno.ENOENT):
                break
            raise
        finally:
            os.close(parent_fd)
        parts = parts[:-1]


def _unlink_symlink_nofollow(root_resolved: Path, rel: str) -> None:
    parent_fd, leaf = _open_parent_dir_fd_nofollow(root_resolved, rel)
    try:
        try:
            st = os.lstat(leaf, dir_fd=parent_fd)
        except FileNotFoundError:
            return
        if not stat.S_ISLNK(st.st_mode):
            raise WorktreePolicyError(f"expected symlink at {rel!r}, found non-symlink")
        os.unlink(leaf, dir_fd=parent_fd)
    finally:
        os.close(parent_fd)


def setup_worktree_assets(
    main_repo: Path,
    worktree_path: Path,
    policy: WorktreeAssetPolicy,
) -> Path:
    """Wire 3-class worktree assets fail-closed and write both sentinel and trusted main-repo manifest."""
    _validate_policy_disjoint(policy)
    main_resolved = main_repo.resolve()
    wt_resolved = worktree_path.resolve()
    if main_resolved == wt_resolved:
        raise WorktreePolicyError("worktree_path must be distinct from main_repo")

    sentinel = _assert_no_symlink_ancestors(wt_resolved, policy.setup_sentinel_rel, include_leaf=True)
    if sentinel.exists() or sentinel.is_symlink():
        raise WorktreePolicyError(
            f"setup collision: sentinel {policy.setup_sentinel_rel!r} already exists"
        )

    resolved_links: dict[str, str] = {}
    for link_rel, target_rel in policy.immutable_shared_links.items():
        target = _resolve_within(main_resolved, target_rel, label="immutable target")
        if not target.exists():
            raise WorktreePolicyError(f"immutable shared target missing: {target}")
        if policy.require_readonly_immutable_targets:
            _verify_immutable_target_readonly(target)
        link_path = _assert_no_symlink_ancestors(wt_resolved, link_rel, include_leaf=False)
        if link_path.exists() or link_path.is_symlink():
            raise WorktreePolicyError(f"setup collision: {link_rel!r} already exists in worktree")
        resolved_links[link_rel] = str(target)

    for mutable_rel in policy.mutable_per_worktree:
        mp = _assert_no_symlink_ancestors(wt_resolved, mutable_rel, include_leaf=True)
        if mp.exists() and not mp.is_dir():
            raise WorktreePolicyError(f"setup collision: mutable path {mutable_rel!r} is not a directory")

    resolved_configs: dict[str, str] = {}
    for cfg_rel in policy.authorized_local_configs:
        src = _resolve_within(main_resolved, cfg_rel, label="authorized local config")
        if not src.is_file() or src.is_symlink():
            raise WorktreePolicyError(f"authorized local config missing or symlink: {src}")
        dst = _assert_no_symlink_ancestors(wt_resolved, cfg_rel, include_leaf=True)
        if dst.exists() or dst.is_symlink():
            raise WorktreePolicyError(f"setup collision on authorized config {cfg_rel!r}")
        resolved_configs[cfg_rel] = _sha256_file(src)

    for link_rel, target_str in resolved_links.items():
        link_path = wt_resolved / link_rel
        link_path.parent.mkdir(parents=True, exist_ok=True)
        os.symlink(target_str, link_path)

    for mutable_rel in policy.mutable_per_worktree:
        (wt_resolved / mutable_rel).mkdir(parents=True, exist_ok=True)

    for cfg_rel in resolved_configs:
        src = main_resolved / cfg_rel
        dst = wt_resolved / cfg_rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)

    sentinel_payload: dict[str, Any] = {
        "schema_version": "1.0",
        "setup_status": "ok",
        "main_repo": str(main_resolved),
        "worktree_path": str(wt_resolved),
        "policy_digest": _policy_digest(policy),
        "ephemeral_ignored_prefixes": list(policy.ephemeral_ignored_prefixes),
        "immutable_shared_links": resolved_links,
        "mutable_per_worktree": list(policy.mutable_per_worktree),
        "authorized_local_configs": resolved_configs,
    }
    serialized = json.dumps(sentinel_payload, sort_keys=True, indent=2) + "\n"

    # Write trusted manifest OUTSIDE worktree under main_repo/.git/cos-worktree-manifests/
    trusted_path = _trusted_manifest_path(main_resolved, wt_resolved)
    trusted_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_trusted = trusted_path.with_suffix(".tmp")
    tmp_trusted.write_text(serialized, encoding="utf-8")
    tmp_trusted.replace(trusted_path)

    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(sentinel, flags, 0o600)
    except OSError as exc:
        trusted_path.unlink(missing_ok=True)
        raise WorktreePolicyError(f"exclusive sentinel creation failed at {sentinel}: {exc}") from exc
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        fh.write(serialized)
    return sentinel


def _load_and_verify_sentinel(
    main_resolved: Path,
    wt_resolved: Path,
    policy: WorktreeAssetPolicy,
) -> dict[str, Any]:
    sentinel = _assert_no_symlink_ancestors(wt_resolved, policy.setup_sentinel_rel, include_leaf=True)
    if not sentinel.is_file():
        raise WorktreePolicyError(
            f"worktree pre-flight refused: setup sentinel {policy.setup_sentinel_rel!r} missing"
        )
    trusted_path = _trusted_manifest_path(main_resolved, wt_resolved)
    if not trusted_path.is_file() or trusted_path.is_symlink():
        raise WorktreePolicyError(
            "worktree pre-flight refused: trusted setup manifest outside worktree is missing"
        )
    sentinel_bytes = sentinel.read_bytes()
    trusted_bytes = trusted_path.read_bytes()
    if sentinel_bytes != trusted_bytes:
        raise WorktreePolicyError(
            "worktree pre-flight refused: worktree sentinel bytes do not match trusted manifest in main repo"
        )
    try:
        data = json.loads(trusted_bytes.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise WorktreePolicyError(f"worktree pre-flight refused: unreadable setup manifest: {exc}") from exc
    if data.get("schema_version") != "1.0":
        raise WorktreePolicyError(
            f"worktree pre-flight refused: invalid schema_version {data.get('schema_version')!r}"
        )
    if data.get("setup_status") != "ok":
        raise WorktreePolicyError(
            f"worktree pre-flight refused: setup_status={data.get('setup_status')!r} != 'ok'"
        )
    if data.get("main_repo") != str(main_resolved):
        raise WorktreePolicyError("worktree pre-flight refused: sentinel main_repo mismatch")
    if data.get("worktree_path") != str(wt_resolved):
        raise WorktreePolicyError("worktree pre-flight refused: sentinel worktree_path mismatch")
    if data.get("policy_digest") != _policy_digest(policy):
        raise WorktreePolicyError("worktree pre-flight refused: policy_digest mismatch")
    if data.get("ephemeral_ignored_prefixes") != list(policy.ephemeral_ignored_prefixes):
        raise WorktreePolicyError("worktree pre-flight refused: ephemeral_ignored_prefixes mismatch")
    expected_links = {
        k: str(_resolve_within(main_resolved, v, label="immutable target"))
        for k, v in policy.immutable_shared_links.items()
    }
    if data.get("immutable_shared_links") != expected_links:
        raise WorktreePolicyError("worktree pre-flight refused: sentinel immutable_shared_links mismatch")
    if data.get("mutable_per_worktree") != list(policy.mutable_per_worktree):
        raise WorktreePolicyError("worktree pre-flight refused: sentinel mutable_per_worktree mismatch")
    sent_configs = data.get("authorized_local_configs")
    if not isinstance(sent_configs, dict) or set(sent_configs) != set(policy.authorized_local_configs):
        raise WorktreePolicyError("worktree pre-flight refused: sentinel authorized_local_configs mismatch")
    return dict(data)


def _verify_assets_against_policy(
    main_resolved: Path,
    wt_resolved: Path,
    policy: WorktreeAssetPolicy,
    sentinel_data: dict[str, Any],
) -> None:
    for link_rel, target_rel in policy.immutable_shared_links.items():
        expected_target = _resolve_within(main_resolved, target_rel, label="immutable target")
        link_path = _assert_no_symlink_ancestors(wt_resolved, link_rel, include_leaf=False)
        if not link_path.is_symlink():
            raise WorktreePolicyError(
                f"declared shared path {link_rel!r} is missing or replaced with non-symlink"
            )
        if not link_path.exists():
            raise WorktreePolicyError(f"declared shared symlink {link_rel!r} is dangling")
        if link_path.resolve() != expected_target:
            raise WorktreePolicyError(
                f"declared shared symlink {link_rel!r} redirected to {link_path.resolve()} "
                f"(expected {expected_target})"
            )
        if policy.require_readonly_immutable_targets:
            _verify_immutable_target_readonly(expected_target)

    for mutable_rel in policy.mutable_per_worktree:
        mp = _assert_no_symlink_ancestors(wt_resolved, mutable_rel, include_leaf=True)
        if not mp.is_dir():
            raise WorktreePolicyError(
                f"mutable per-worktree directory {mutable_rel!r} is missing or not a directory"
            )

    sent_configs = sentinel_data.get("authorized_local_configs", {})
    for cfg_rel in policy.authorized_local_configs:
        cp = _assert_no_symlink_ancestors(wt_resolved, cfg_rel, include_leaf=True)
        if not cp.is_file():
            raise WorktreePolicyError(f"authorized local config {cfg_rel!r} missing in worktree")
        main_cfg = _resolve_within(main_resolved, cfg_rel, label="authorized local config")
        if not main_cfg.is_file() or main_cfg.is_symlink():
            raise WorktreePolicyError(f"source local config {cfg_rel!r} missing in main repo")
        expected_hash = sent_configs.get(cfg_rel)
        wt_hash = _sha256_file(cp)
        main_hash = _sha256_file(main_cfg)
        if not isinstance(expected_hash, str) or wt_hash != expected_hash or wt_hash != main_hash:
            raise WorktreePolicyError(
                f"authorized local config {cfg_rel!r} does not match trusted manifest and main repo digest"
            )

    for prefix in policy.ephemeral_ignored_prefixes:
        ep_rel = prefix.rstrip("/")
        if ep_rel:
            _assert_no_symlink_ancestors(wt_resolved, ep_rel, include_leaf=True)


def verify_worktree_preflight(
    main_repo: Path,
    worktree_path: Path,
    policy: WorktreeAssetPolicy,
) -> dict[str, Any]:
    """Mandatory Lead pre-flight verification before running any work in an opt-in worktree."""
    _validate_policy_disjoint(policy)
    main_resolved = main_repo.resolve()
    wt_resolved = worktree_path.resolve()
    data = _load_and_verify_sentinel(main_resolved, wt_resolved, policy)
    _verify_assets_against_policy(main_resolved, wt_resolved, policy, data)
    return data


def _is_declared_ephemeral(rel_path: str, policy: WorktreeAssetPolicy) -> bool:
    norm = rel_path.rstrip("/")
    if norm == policy.setup_sentinel_rel:
        return True
    if norm in policy.immutable_shared_links:
        return True
    if norm in policy.authorized_local_configs:
        return True
    for mutable_rel in policy.mutable_per_worktree:
        m = mutable_rel.rstrip("/")
        if norm == m or norm.startswith(f"{m}/"):
            return True
    for prefix in policy.ephemeral_ignored_prefixes:
        p = prefix.rstrip("/")
        if norm == p or norm.startswith(f"{p}/"):
            return True
    return False


def _find_unexpected_entries_in_dir(
    wt_resolved: Path,
    directory: Path,
    policy: WorktreeAssetPolicy,
) -> list[str]:
    unexpected: list[str] = []
    for entry in sorted(directory.iterdir()):
        rel = entry.relative_to(wt_resolved).as_posix()
        if entry.is_symlink():
            if rel in policy.immutable_shared_links:
                continue
            unexpected.append(rel)
            continue
        if _is_declared_ephemeral(rel, policy):
            continue
        if entry.is_dir():
            sub = _find_unexpected_entries_in_dir(wt_resolved, entry, policy)
            if sub:
                unexpected.extend(sub)
            else:
                prefix = f"{rel}/"
                has_declared_child = any(
                    k.startswith(prefix) for k in policy.immutable_shared_links
                ) or any(c.startswith(prefix) for c in policy.authorized_local_configs) or any(
                    m.startswith(prefix) for m in policy.mutable_per_worktree
                )
                if not has_declared_child:
                    unexpected.append(rel + "/")
        else:
            unexpected.append(rel)
    return unexpected


def _git(cmd: list[str], *, cwd: Path, env: dict[str, str] | None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        cmd,
        cwd=str(cwd),
        env=env,
        capture_output=True,
        text=True,
        timeout=30.0,
        check=False,
    )


def _check_worktree_registration_and_locks(
    main_resolved: Path,
    wt_resolved: Path,
    env: dict[str, str] | None,
) -> list[str]:
    reasons: list[str] = []
    wt_list = _git(["git", "worktree", "list", "--porcelain"], cwd=main_resolved, env=env)
    if wt_list.returncode != 0:
        reasons.append(f"git worktree list failed: {wt_list.stderr.strip()}")
        return reasons
    blocks = wt_list.stdout.strip().split("\n\n")
    found = False
    for block in blocks:
        lines = block.splitlines()
        if not lines or not lines[0].startswith("worktree "):
            continue
        wt_p = Path(lines[0][len("worktree ") :].strip()).resolve()
        if wt_p == wt_resolved:
            found = True
            for ln in lines[1:]:
                if ln == "locked" or ln.startswith("locked "):
                    reasons.append(f"git worktree is locked ({ln})")
            break
    if not found:
        reasons.append(f"worktree {wt_resolved} is not registered under {main_resolved}")

    for flag in ("--git-dir", "--git-common-dir"):
        gd_proc = _git(["git", "rev-parse", flag], cwd=wt_resolved, env=env)
        if gd_proc.returncode != 0:
            reasons.append(f"worktree {flag} lookup failed: {gd_proc.stderr.strip()}")
            continue
        git_dir = Path(gd_proc.stdout.strip())
        if not git_dir.is_absolute():
            git_dir = (wt_resolved / git_dir).resolve()
        if flag == "--git-dir" and (git_dir / "locked").exists():
            reasons.append("git worktree locked marker file present")
        owned_teardown_lock = (main_resolved / ".git" / "cos-worktree-teardown.lock").resolve()
        for lock_file in sorted(git_dir.rglob("*.lock")):
            if lock_file.resolve() == owned_teardown_lock:
                continue
            reasons.append(f"active git lock file present: {lock_file.relative_to(git_dir)}")
    return reasons


def _check_teardown_safety(
    main_resolved: Path,
    wt_resolved: Path,
    policy: WorktreeAssetPolicy,
    *,
    base_ref: str,
    active_users: Sequence[str],
    env: dict[str, str] | None,
) -> list[str]:
    reasons: list[str] = []
    if active_users:
        reasons.append(f"active worktree users present: {list(active_users)}")

    reasons.extend(_check_worktree_registration_and_locks(main_resolved, wt_resolved, env))

    try:
        sentinel_data = _load_and_verify_sentinel(main_resolved, wt_resolved, policy)
        _verify_assets_against_policy(main_resolved, wt_resolved, policy, sentinel_data)
    except WorktreePolicyError as exc:
        reasons.append(str(exc))

    rev_proc = _git(["git", "rev-list", "--count", f"{base_ref}..HEAD"], cwd=wt_resolved, env=env)
    if rev_proc.returncode != 0:
        reasons.append(f"could not compare HEAD against {base_ref!r}: {rev_proc.stderr.strip()}")
    elif int(rev_proc.stdout.strip() or "0") > 0:
        reasons.append(f"unmerged commits ahead of {base_ref!r}: {rev_proc.stdout.strip()}")

    st_proc = _git(
        ["git", "status", "--porcelain=v1", "--ignored=matching", "--untracked-files=all"],
        cwd=wt_resolved,
        env=env,
    )
    if st_proc.returncode != 0:
        reasons.append(f"git status failed: {st_proc.stderr.strip()}")
    else:
        for line in st_proc.stdout.splitlines():
            if len(line) < 4:
                continue
            code = line[:2]
            rel = line[3:].strip().strip('"')
            if code in ("!!", "??"):
                candidate = wt_resolved / rel.rstrip("/")
                if candidate.is_symlink() and rel.rstrip("/") in policy.immutable_shared_links:
                    continue
                if candidate.is_symlink():
                    reasons.append(f"unsafe symlink working-tree entry ({code}): {rel}")
                    continue
                if _is_declared_ephemeral(rel, policy):
                    try:
                        _assert_no_symlink_ancestors(wt_resolved, rel.rstrip("/"), include_leaf=True)
                    except WorktreePolicyError as exc:
                        reasons.append(str(exc))
                    continue
                if rel.endswith("/") and candidate.is_dir():
                    unexpected = _find_unexpected_entries_in_dir(wt_resolved, candidate, policy)
                    if not unexpected:
                        continue
                    for bad in unexpected:
                        reasons.append(f"unsafe working-tree entry ({code}): {bad}")
                    continue
            reasons.append(f"unsafe working-tree entry ({code}): {rel}")

    return reasons


def safe_teardown_worktree(
    main_repo: Path,
    worktree_path: Path,
    policy: WorktreeAssetPolicy,
    *,
    active_users_probe: Callable[[], Sequence[str]],
    base_ref: str = "main",
    env: dict[str, str] | None = None,
    pre_remove_hook: Callable[[], None] | None = None,
) -> None:
    """Safely remove a worktree under exclusive lock with two-pass live probes and dir_fd removal."""
    _validate_policy_disjoint(policy)
    main_resolved = main_repo.resolve()
    wt_resolved = worktree_path.resolve()

    lock_path = main_resolved / ".git" / "cos-worktree-teardown.lock"
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    with lock_path.open("a+", encoding="utf-8") as lock_fh:
        fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX)
        try:
            reasons = _check_teardown_safety(
                main_resolved,
                wt_resolved,
                policy,
                base_ref=base_ref,
                active_users=active_users_probe(),
                env=env,
            )
            if reasons:
                raise WorktreePolicyError("teardown refused before any deletion: " + "; ".join(reasons))

            if pre_remove_hook is not None:
                pre_remove_hook()

            recheck_reasons = _check_teardown_safety(
                main_resolved,
                wt_resolved,
                policy,
                base_ref=base_ref,
                active_users=active_users_probe(),
                env=env,
            )
            if recheck_reasons:
                raise WorktreePolicyError(
                    "teardown refused on pre-removal revalidation: " + "; ".join(recheck_reasons)
                )

            # Unlink verified symlinks via dir_fd + O_NOFOLLOW without touching targets
            for link_rel in policy.immutable_shared_links:
                _unlink_symlink_nofollow(wt_resolved, link_rel)
                _prune_empty_parents_nofollow(wt_resolved, link_rel)

            # Remove only manifest-verified owned assets strictly via dir_fd + O_NOFOLLOW
            _remove_tree_nofollow(wt_resolved, policy.setup_sentinel_rel)
            for cfg_rel in policy.authorized_local_configs:
                _remove_tree_nofollow(wt_resolved, cfg_rel)
            for mutable_rel in policy.mutable_per_worktree:
                _remove_tree_nofollow(wt_resolved, mutable_rel)
            for prefix in policy.ephemeral_ignored_prefixes:
                ep = prefix.rstrip("/")
                if ep:
                    _remove_tree_nofollow(wt_resolved, ep)

            # Ordinary `git worktree remove` (never --force)
            rm_proc = _git(["git", "worktree", "remove", str(wt_resolved)], cwd=main_resolved, env=env)
            if rm_proc.returncode != 0:
                raise WorktreePolicyError(
                    f"ordinary git worktree remove failed (rc={rm_proc.returncode}): {rm_proc.stderr.strip()}"
                )
            _trusted_manifest_path(main_resolved, wt_resolved).unlink(missing_ok=True)
        finally:
            fcntl.flock(lock_fh.fileno(), fcntl.LOCK_UN)
