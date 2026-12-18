"""Generic branch-worktree commit helper for source-level additions."""

from __future__ import annotations

import shutil
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

from .event_source import (
    EventSourceError,
    _branch_worktree,
    _commit_generated_event,
    _ensure_branch_repo,
    _fetch_remote_branch,
    _git,
    _local_branch_exists,
    _worktree_is_clean,
)


class SourcePatchError(ValueError):
    """Raised when a generated source patch cannot be applied."""


@dataclass(frozen=True)
class SourcePatchResult:
    branch: str
    commit: str
    files: tuple[Path, ...]
    created_local: bool
    used_existing_worktree: bool


def apply_source_patch(
    branch_repo: Path,
    branch: str,
    mutate: Callable[[Path], list[Path]],
    message: str,
    *,
    remote_only: bool = False,
    source_url: str = "",
) -> SourcePatchResult:
    """Create/check out a branch worktree, run ``mutate``, and commit the result."""
    repo = Path(branch_repo)
    branch = str(branch).strip()
    if not branch or _git(
        repo, "check-ref-format", "--branch", branch, check=False
    ).returncode != 0:
        raise SourcePatchError("choose a valid branch name")
    try:
        _ensure_branch_repo(repo, source_url)
        local_exists = _local_branch_exists(repo, branch)
        created_local = False
        worktree: Path | None = None
        temp_parent: Path | None = None
        worktree_created = False
        applied = False
        try:
            if not local_exists:
                if not remote_only:
                    raise SourcePatchError(
                        "local branch %s does not exist in the branch repository" % branch
                    )
                _fetch_remote_branch(repo, branch)
                created_local = True
                local_exists = True
            existing = _branch_worktree(repo, branch)
            if existing is not None:
                if not existing.is_dir():
                    raise SourcePatchError(
                        "branch %s is checked out at a missing worktree: %s"
                        % (branch, existing)
                    )
                if not _worktree_is_clean(existing):
                    raise SourcePatchError(
                        "branch %s is checked out at %s with uncommitted changes; "
                        "commit or stash them before applying the generated source"
                        % (branch, existing)
                    )
                worktree = existing
            else:
                temp_parent = Path(tempfile.mkdtemp(prefix="m2tw-source-branch-"))
                worktree = temp_parent / "worktree"
                _git(repo, "worktree", "add", "--quiet", str(worktree), branch)
                worktree_created = True
            changed = mutate(worktree)
            relative_files: list[Path] = []
            for path in changed:
                relative = Path(path).resolve().relative_to(worktree.resolve())
                if relative not in relative_files:
                    relative_files.append(relative)
            if not relative_files:
                raise SourcePatchError("the generated source patch changed no files")
            _git(worktree, "add", "--", *[path.as_posix() for path in relative_files])
            commit = _commit_generated_event(worktree, message)
            applied = True
            if worktree_created and worktree is not None:
                _git(repo, "worktree", "remove", "--force", str(worktree), check=False)
            return SourcePatchResult(
                branch=branch,
                commit=commit,
                files=tuple(relative_files),
                created_local=created_local,
                used_existing_worktree=existing is not None,
            )
        except Exception:
            if worktree_created and worktree is not None:
                _git(repo, "worktree", "remove", "--force", str(worktree), check=False)
            elif worktree is not None and not applied:
                _git(worktree, "reset", "--hard", "HEAD", check=False)
            if created_local and not applied:
                _git(repo, "branch", "-D", branch, check=False)
            raise
        finally:
            if (
                temp_parent is not None
                and worktree is not None
                and not worktree.exists()
            ):
                shutil.rmtree(temp_parent, ignore_errors=True)
    except EventSourceError as exc:
        raise SourcePatchError(str(exc)) from exc
