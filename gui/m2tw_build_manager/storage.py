"""Published-build inventory (Storage tab) and cleanup-plan formatting.

The Storage tab reads ``${ARTIFACTS_ROOT}/index.tsv`` plus each run directory's
``manifest.json`` (when present) to show branch/config/target/commit/date/size.
Cleanup is delegated to ``pipeline/rex-cleanup.sh --dry-run --json`` (confirm,
then run for real); retention values are passed through the environment as
``RETENTION_RUNS`` / ``RETENTION_PER_BRANCH`` and via the existing ``--keep``
option.

All functions here are read-only; the only write happens in the CLI tool.
"""

from __future__ import annotations

import json
import os
from pathlib import Path

from . import paths

_INDEX_COLUMNS = ('run_id', 'published_utc', 'config', 'target', 'format',
                  'source_commit', 'status', 'branch')


class BuildRow:
    """One published run (a row of ``index.tsv`` enriched from its manifest)."""

    def __init__(self, run_id: str = '', published_utc: str = '',
                 config: str = '', target: str = '', package_format: str = '',
                 commit: str = '', status: str = '', branch: str = '',
                 run_dir: Path | None = None, exists: bool = False,
                 size_bytes: int = 0, pinned: bool = False,
                 file_count: int = 0):
        self.run_id = str(run_id or '')
        self.published_utc = str(published_utc or '')
        self.config = str(config or '')
        self.target = str(target or '')
        self.package_format = str(package_format or '')
        self.commit = str(commit or '')
        self.status = str(status or '')
        self.branch = str(branch or '')
        self.run_dir = Path(run_dir) if run_dir else None
        self.exists = bool(exists)
        self.size_bytes = int(size_bytes or 0)
        self.pinned = bool(pinned)
        self.file_count = int(file_count or 0)

    @property
    def commit_short(self) -> str:
        return paths.format_commit(self.commit, 12)

    @property
    def size_text(self) -> str:
        if not self.file_count:
            return '—'
        return paths.format_bytes(self.size_bytes)

    def __repr__(self) -> str:  # pragma: no cover
        return '<BuildRow %s branch=%s>' % (self.run_id, self.branch)


def read_index(index_path: Path) -> list[dict]:
    """Parse a tab-separated ``index.tsv``; unknown/missing columns tolerated."""
    try:
        text = Path(index_path).read_text(encoding='utf-8', errors='replace')
    except OSError:
        return []
    lines = [line.rstrip('\n') for line in text.splitlines() if line.strip()]
    if not lines:
        return []
    header = lines[0].split('\t')
    rows: list[dict] = []
    for line in lines[1:]:
        values = line.split('\t')
        if len(values) > len(header):
            # legacy rows may have an extra trailing branch column
            extras = values[len(header):]
            values = values[:len(header)]
            record = dict(zip(header, values))
            record['branch'] = extras[-1]
        else:
            record = dict(zip(header, values))
        record.setdefault('branch', '')
        rows.append(record)
    return rows


def load_pinned_ids(artifacts_root: Path) -> set[str]:
    """Run ids pinned in ``keep.txt`` (never removed by cleanup)."""
    pinned: set[str] = set()
    try:
        text = (Path(artifacts_root) / 'keep.txt').read_text(
            encoding='utf-8', errors='replace')
    except OSError:
        return pinned
    for line in text.splitlines():
        line = line.strip()
        if line and not line.startswith('#'):
            pinned.add(line)
    return pinned


def _run_size(run_dir: Path) -> tuple[int, int]:
    """``(bytes, files)`` for a published run: manifest sizes, else top-level files."""
    manifest_path = run_dir / 'manifest.json'
    try:
        manifest = json.loads(manifest_path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        manifest = None
    if isinstance(manifest, dict):
        total = 0
        count = 0
        for artifact in manifest.get('artifacts') or []:
            if not isinstance(artifact, dict):
                continue
            try:
                total += int(artifact.get('size') or 0)
            except (TypeError, ValueError):
                pass
            count += 1
        if count:
            return total, count
    total = 0
    count = 0
    try:
        entries = list(os.scandir(run_dir))
    except OSError:
        return 0, 0
    for entry in entries:
        try:
            if entry.is_file():
                total += entry.stat().st_size
                count += 1
        except OSError:
            continue
    return total, count


def derive_branch_label(source: dict) -> str:
    """Best-effort branch label for manifests without ``source.branch``.

    Mirrors ``pipeline/lib/runs.py``: try the recorded branch, then the import
    basename (``import-foo``/``m2tw-2022`` -> ``foo``/``2022``), then the ref.
    """
    source = source or {}
    branch = str(source.get('branch') or '').strip()
    if branch:
        return branch
    name = str(source.get('input_basename') or '').strip()
    for suffix in ('.tar.gz', '.tgz', '.zip', '.tar'):
        if name.lower().endswith(suffix):
            name = name[: -len(suffix)]
            break
    if name.startswith('import-'):
        name = name[len('import-'):]
    if name.startswith('m2tw-'):
        name = name[len('m2tw-'):]
    name = name.strip().strip('/')
    if name:
        return name
    return str(source.get('ref') or '').strip()


def load_manifest_fields(run_dir: Path) -> dict:
    """Small subset of ``manifest.json`` used to enrich old index rows."""
    try:
        manifest = json.loads((run_dir / 'manifest.json').read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return {}
    if not isinstance(manifest, dict):
        return {}
    source = manifest.get('source') or {}
    request = manifest.get('request') or {}
    build = manifest.get('build') or {}
    return {
        'branch': derive_branch_label(source),
        'config': str(request.get('config') or build.get('config') or ''),
        'target': str(request.get('target') or build.get('target') or ''),
        'commit': str(source.get('commit') or request.get('source_commit') or ''),
        'published_utc': str(manifest.get('published_utc') or ''),
        'status': 'success' if build.get('exit_code') == 0 else str(build.get('exit_code') or ''),
    }


def load_branch_links(root: Path) -> dict[str, str]:
    """``run_id -> branch`` from ``branches/index.tsv`` (when present)."""
    links: dict[str, str] = {}
    path = Path(root) / 'branches' / 'index.tsv'
    try:
        text = path.read_text(encoding='utf-8', errors='replace')
    except OSError:
        return links
    lines = [line.rstrip('\n') for line in text.splitlines() if line.strip()]
    if not lines:
        return links
    header = lines[0].split('\t')
    for line in lines[1:]:
        values = line.split('\t')
        record = dict(zip(header, values))
        branch = str(record.get('branch') or '').strip()
        run_id = str(record.get('run_id') or '').strip()
        if branch and run_id:
            links[run_id] = branch
    return links


def load_build_rows(artifacts_root: Path) -> list[BuildRow]:
    """All published runs, newest first (index order is already newest-first)."""
    root = Path(artifacts_root)
    records = read_index(root / 'index.tsv')
    pinned = load_pinned_ids(root)
    branch_links = load_branch_links(root)
    rows: list[BuildRow] = []
    for record in records:
        run_id = str(record.get('run_id') or '').strip()
        if not run_id:
            continue
        run_dir = root / 'runs' / run_id
        exists = run_dir.is_dir()
        manifest = load_manifest_fields(run_dir) if exists else {}
        size_bytes, file_count = _run_size(run_dir) if exists else (0, 0)
        published = str(record.get('published_utc') or '') or manifest.get('published_utc', '')
        row = BuildRow(
            run_id=run_id,
            published_utc=published,
            config=str(record.get('config') or '') or manifest.get('config', ''),
            target=str(record.get('target') or '') or manifest.get('target', ''),
            package_format=str(record.get('format') or ''),
            commit=str(record.get('source_commit') or '') or manifest.get('commit', ''),
            status=str(record.get('status') or ''),
            branch=(str(record.get('branch') or '')
                    or manifest.get('branch', '')
                    or branch_links.get(run_id, '')),
            run_dir=run_dir if exists else None,
            exists=exists,
            size_bytes=size_bytes,
            pinned=run_id in pinned,
            file_count=file_count,
        )
        rows.append(row)
    rows.sort(key=lambda row: (row.published_utc, row.run_id), reverse=True)
    return rows


# ---------------------------------------------------------------------------
# cleanup (pipeline/rex-cleanup.sh)
# ---------------------------------------------------------------------------
def cleanup_argv(cleanup_script, keep: int, dry_run: bool = True,
                 keep_per_branch: int | None = 1) -> list[str]:
    """Build the ``rex-cleanup.sh`` command for the Storage tab.

    ``--keep`` and ``--keep-per-branch`` are the v0.0003 retention flags; the same
    values are also exported as ``RETENTION_RUNS``/``RETENTION_PER_BRANCH`` so
    the script and any nested ``runs.py prune`` agree.
    """
    base = paths.script_argv(cleanup_script)
    if base is None:
        return []
    args = ['--keep', str(max(1, int(keep))),
            '--keep-per-branch', str(max(1, int(keep_per_branch or 1))),
            '--json']
    if dry_run:
        args.insert(0, '--dry-run')
    return base + args


def cleanup_env(keep: int, keep_per_branch: int | None = None,
                artifacts_root: Path | None = None) -> dict[str, str]:
    env = {
        'RETENTION_RUNS': str(max(1, int(keep))),
        'RETENTION_PER_BRANCH': str(max(1, int(keep_per_branch or 1))),
    }
    if artifacts_root is not None:
        # rex-cleanup.sh reads ARTIFACTS_ROOT from its own config; point it at
        # the same root the GUI displays.
        env['ARTIFACTS_ROOT'] = str(artifacts_root)
    return env


def parse_cleanup_json(payload) -> dict:
    return payload if isinstance(payload, dict) else {}


def host_cleanup_section(payload: dict) -> dict:
    host = payload.get('host') if isinstance(payload, dict) else None
    return host if isinstance(host, dict) else {}


def cleanup_plan_text(payload: dict, keep: int, keep_per_branch: int) -> str:
    """Human description of a ``rex-cleanup.sh --dry-run --json`` plan."""
    host = host_cleanup_section(payload)
    kept = [str(item) for item in host.get('kept') or []]
    removed = [str(item) for item in host.get('removed') or []]
    branches = host.get('branches') or {}
    lines = [
        'Retention: keep the newest %d run(s) overall and %d run(s) per branch, '
        'plus pinned runs (keep.txt).' % (max(1, keep), max(1, keep_per_branch)),
        '',
        'Kept: %d run(s)' % len(kept),
    ]
    lines.extend('  %s' % item for item in kept[:40])
    if len(kept) > 40:
        lines.append('  ... and %d more' % (len(kept) - 40))
    lines.append('')
    lines.append('Would remove: %d run(s)' % len(removed))
    lines.extend('  %s' % item for item in removed[:40])
    if len(removed) > 40:
        lines.append('  ... and %d more' % (len(removed) - 40))
    if branches:
        lines.append('')
        lines.append('Branch builds kept:')
        for branch, run_id in sorted(branches.items()):
            lines.append('  %s -> %s' % (branch, run_id))
    lines.append('')
    lines.append('The Windows guest outbox is not touched (no --guest).')
    return '\n'.join(lines)


def cleanup_result_text(payload: dict) -> str:
    host = host_cleanup_section(payload)
    removed = [str(item) for item in host.get('removed') or []]
    kept = [str(item) for item in host.get('kept') or []]
    if not removed:
        return 'Nothing was removed. Kept %d run(s).' % len(kept)
    lines = ['Removed %d run(s):' % len(removed)]
    lines.extend('  %s' % item for item in removed)
    lines.append('')
    lines.append('Kept %d run(s).' % len(kept))
    branches = host.get('branches') or {}
    if branches:
        lines.append('Branch builds kept:')
        for branch, run_id in sorted(branches.items()):
            lines.append('  %s -> %s' % (branch, run_id))
    return '\n'.join(lines)
