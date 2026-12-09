"""Space budgeting for the Build / Dependencies / Games tabs.

Two sources of truth are wrapped here:

1. The launcher's ``--space-plan --json`` contract (workstream B), consumed
   read-only.  If the launcher does not implement ``--space-plan`` yet the
   bridge reports "not available" and the GUI degrades gracefully (no build
   guard, panel shows a hint).

   JSON::

       {"schema":1,"ok":bool,"branches":[...],
        "items":[{"name","kind":"host","path","required_bytes",
                  "available_bytes","free_after_bytes","ok"}],
        "required_host_bytes":N,
        "guest":{"estimated_required_bytes":N,"available_bytes":null|N,
                 "ok":null|bool,"note":"..."},
        "notes":[...]}

2. The installer's ``install --dry-run --json`` fields (workstream D):
   ``required_bytes``, ``target_free_bytes``, ``space_ok``.  The GUI compares
   the target filesystem's free space against the requirement before a real
   install and asks for explicit confirmation when it does not fit.

Everything here is read-only: no subprocesses are started by this module and
nothing is written to disk.
"""

from __future__ import annotations

import os
from pathlib import Path

from . import paths, runner


# ---------------------------------------------------------------------------
# generic helpers
# ---------------------------------------------------------------------------
def _as_int(value, default: int = 0) -> int:
    try:
        return int(value)
    except (TypeError, ValueError):
        return default


def _as_optional_int(value):
    if value is None:
        return None
    try:
        return int(value)
    except (TypeError, ValueError):
        return None


def _as_list(value) -> list:
    if value is None:
        return []
    if isinstance(value, (list, tuple)):
        return list(value)
    return [value]


def parse_json(text: str):
    """``(payload, error)`` from possibly noisy CLI stdout (parse-first)."""
    # local import keeps this module usable without pulling the GUI in
    from .deps import extract_json
    return extract_json(text)


class SpaceItem:
    """One host filesystem requirement from the launcher space plan."""

    def __init__(self, name: str = '', kind: str = 'host', path: str = '',
                 required_bytes: int = 0, available_bytes=None,
                 free_after_bytes=None, ok=None, payload=None):
        self.name = str(name or '')
        self.kind = str(kind or 'host')
        self.path = str(path or '')
        self.required_bytes = _as_int(required_bytes)
        self.available_bytes = _as_optional_int(available_bytes)
        self.free_after_bytes = _as_optional_int(free_after_bytes)
        self.ok = None if ok is None else bool(ok)
        self.payload = payload or {}

    @classmethod
    def parse(cls, payload) -> 'SpaceItem':
        payload = payload if isinstance(payload, dict) else {'name': str(payload)}
        return cls(
            name=payload.get('name', ''),
            kind=payload.get('kind', 'host'),
            path=payload.get('path', ''),
            required_bytes=payload.get('required_bytes'),
            available_bytes=payload.get('available_bytes'),
            free_after_bytes=payload.get('free_after_bytes'),
            ok=payload.get('ok'),
            payload=payload,
        )

    @property
    def shortfall_bytes(self) -> int:
        if self.free_after_bytes is not None:
            return max(0, -self.free_after_bytes)
        if self.available_bytes is not None:
            return max(0, self.required_bytes - self.available_bytes)
        return 0

    def __repr__(self) -> str:  # pragma: no cover
        return '<SpaceItem %s required=%s available=%s>' % (
            self.name, self.required_bytes, self.available_bytes)


class SpaceGuest:
    """Guest (Windows VM) build space estimate from the launcher plan."""

    def __init__(self, estimated_required_bytes: int = 0,
                 available_bytes=None, ok=None, note: str = ''):
        self.estimated_required_bytes = _as_int(estimated_required_bytes)
        self.available_bytes = _as_optional_int(available_bytes)
        self.ok = None if ok is None else bool(ok)
        self.note = str(note or '')

    @classmethod
    def parse(cls, payload) -> 'SpaceGuest | None':
        if not isinstance(payload, dict):
            return None
        return cls(
            estimated_required_bytes=payload.get('estimated_required_bytes'),
            available_bytes=payload.get('available_bytes'),
            ok=payload.get('ok'),
            note=payload.get('note', ''),
        )


class SpacePlan:
    """Parsed ``--space-plan --json`` result."""

    def __init__(self, ok: bool = False, branches=None, items=None,
                 required_host_bytes: int = 0, guest: SpaceGuest | None = None,
                 notes=None, schema: int = 1, payload=None,
                 reserve_bytes=None):
        self.ok = bool(ok)
        self.branches = [str(item) for item in _as_list(branches)]
        self.items = list(items or [])
        self.required_host_bytes = _as_int(required_host_bytes)
        self.guest = guest
        self.notes = [str(item) for item in _as_list(notes)]
        self.schema = _as_int(schema, 1)
        self.payload = payload or {}
        # The launcher keeps M2TW_MIN_FREE_GIB free after the build; it is not
        # part of the JSON, so the caller passes it for shortfall reporting.
        self.reserve_bytes = _as_optional_int(reserve_bytes)

    # -- parsing ----------------------------------------------------------
    @classmethod
    def parse(cls, payload, reserve_bytes=None) -> 'SpacePlan':
        payload = payload if isinstance(payload, dict) else {}
        items = [SpaceItem.parse(item) for item in _as_list(payload.get('items'))
                 if isinstance(item, dict)]
        required = _as_int(payload.get('required_host_bytes'))
        if required <= 0:
            required = sum(item.required_bytes for item in items
                           if item.kind == 'host')
        guest = SpaceGuest.parse(payload.get('guest'))
        plan = cls(
            ok=payload.get('ok', False),
            branches=payload.get('branches'),
            items=items,
            required_host_bytes=required,
            guest=guest,
            notes=payload.get('notes'),
            schema=payload.get('schema', 1),
            payload=payload,
            reserve_bytes=reserve_bytes,
        )
        return plan

    # -- host aggregates --------------------------------------------------
    @property
    def host_items(self) -> list[SpaceItem]:
        return [item for item in self.items if item.kind == 'host']

    @property
    def host_available_bytes(self):
        values = [item.available_bytes for item in self.host_items
                  if item.available_bytes is not None]
        return min(values) if values else None

    @property
    def host_free_after_bytes(self):
        values = [item.free_after_bytes for item in self.host_items
                  if item.free_after_bytes is not None]
        return min(values) if values else None

    def item_shortfall_bytes(self, item: SpaceItem) -> int:
        """Shortfall for one item, accounting for the post-build reserve.

        The launcher reports ``ok=false`` when the build would leave less than
        ``M2TW_MIN_FREE_GIB``; its ``free_after_bytes`` is available-required,
        so the reserve has to be added back here when the caller provided it.
        """
        free_after = item.free_after_bytes
        if free_after is not None and free_after < 0:
            return -free_after                   # already negative: real overflow
        if item.ok is False:
            if free_after is not None and self.reserve_bytes is not None:
                return max(0, self.reserve_bytes - free_after)
            if free_after is not None:
                return 0 if free_after >= 0 else -free_after
            if item.available_bytes is not None:
                return max(0, item.required_bytes - item.available_bytes)
        return 0

    @property
    def host_shortfall_bytes(self) -> int:
        item_shortfalls = [self.item_shortfall_bytes(item)
                           for item in self.host_items]
        if item_shortfalls:
            shortfall = max(item_shortfalls)
            if shortfall > 0:
                return shortfall
        if self.host_available_bytes is not None:
            return max(0, self.required_host_bytes - self.host_available_bytes)
        return 0

    @property
    def has_host_numbers(self) -> bool:
        return bool(self.host_items) or self.required_host_bytes > 0

    # -- human text -------------------------------------------------------
    def summary_line(self) -> str:
        parts: list[str] = []
        if self.has_host_numbers:
            parts.append('host need ~%s'
                         % paths.format_bytes(self.required_host_bytes))
            available = self.host_available_bytes
            if available is not None:
                parts.append('free ~%s' % paths.format_bytes(available))
            free_after = self.host_free_after_bytes
            if free_after is not None:
                parts.append('free after build ~%s'
                             % paths.format_bytes(max(0, free_after)))
        if self.guest is not None:
            parts.append('guest build ~%s'
                         % paths.format_bytes(self.guest.estimated_required_bytes))
        return '; '.join(parts) if parts else 'no space numbers reported'

    def guard_text(self) -> str:
        """Short breakdown shown in the build confirmation dialog."""
        lines = ['Theoretical space check failed for this build:', '']
        if self.has_host_numbers:
            lines.append('Host: need ~%s, free ~%s, projected free after build ~%s'
                         % (paths.format_bytes(self.required_host_bytes),
                            paths.format_bytes(self.host_available_bytes),
                            paths.format_bytes(max(0, self.host_free_after_bytes
                                                   or 0))))
        if self.host_shortfall_bytes:
            lines.append('Shortfall: ~%s'
                         % paths.format_bytes(self.host_shortfall_bytes))
        if self.reserve_bytes:
            lines.append('Space that must stay free after the build: ~%s'
                         % paths.format_bytes(self.reserve_bytes))
        lines.extend(self._item_lines())
        guest_line = self._guest_line()
        if guest_line:
            lines.append(guest_line)
        lines.append('')
        lines.append('Building anyway can fill the disk and fail the build. '
                     'Free space (cleanup, smaller target) is recommended.')
        return '\n'.join(lines)

    def detail_text(self) -> str:
        lines = [self.summary_line(), '']
        if self.reserve_bytes:
            lines.append('Reserve kept free after the build: ~%s'
                         % paths.format_bytes(self.reserve_bytes))
        lines.extend(self._item_lines())
        guest_line = self._guest_line()
        if guest_line:
            lines.append(guest_line)
        if self.notes:
            lines.append('')
            for note in self.notes:
                lines.append('note: %s' % note)
        return '\n'.join(lines)

    def _item_lines(self) -> list[str]:
        lines = []
        for item in self.host_items:
            line = '  %s: need ~%s' % (
                item.name or 'item',
                paths.format_bytes(item.required_bytes))
            if item.available_bytes is not None:
                line += ', free ~%s' % paths.format_bytes(item.available_bytes)
            if item.free_after_bytes is not None:
                line += ', free after ~%s' % paths.format_bytes(
                    max(0, item.free_after_bytes))
            if item.ok is False:
                line += '  [INSUFFICIENT]'
            lines.append(line)
        return lines

    def _guest_line(self) -> str:
        guest = self.guest
        if guest is None:
            return ''
        line = 'Guest build estimate: ~%s' % paths.format_bytes(
            guest.estimated_required_bytes)
        if guest.available_bytes is not None:
            line += ', guest free ~%s' % paths.format_bytes(guest.available_bytes)
            if guest.ok is not None:
                line += ' [%s]' % ('ok' if guest.ok else 'INSUFFICIENT')
        elif guest.note:
            line += ' (%s)' % guest.note
        return line

    def __repr__(self) -> str:  # pragma: no cover
        return '<SpacePlan ok=%s required=%s>' % (
            self.ok, self.required_host_bytes)


# ---------------------------------------------------------------------------
# launcher bridge
# ---------------------------------------------------------------------------
class SpacePlanBridge:
    """``launcher/m2tw-latest-build --space-plan --json``."""

    def __init__(self, launcher_path):
        self.script = Path(launcher_path)

    @property
    def available(self) -> bool:
        return paths.tool_available(self.script)

    @property
    def missing_reason(self) -> str:
        return ('space plan not available yet: %s\n'
                '(the launcher is missing; workstream tool-core owns it)'
                % self.script)

    def argv(self, branch_args=None) -> list[str]:
        base = paths.script_argv(self.script)
        if base is None:
            return []
        return base + ['--space-plan', '--json'] + list(branch_args or ())

    def fetch(self, branch_args=None, env_extra=None, timeout: float = 300.0):
        """Synchronous fetch for tests/tools: ``(SpacePlan | None, CommandResult)``."""
        argv = self.argv(branch_args)
        if not argv:
            return None, runner.CommandResult([], returncode=127,
                                              error='launcher not available')
        result = runner.run_capture(argv, env_extra, timeout=timeout)
        payload, error = parse_json(result.stdout)
        if payload is None:
            result.error = result.error or ('cannot parse space plan: %s' % error)
            return None, result
        return SpacePlan.parse(payload), result


# ---------------------------------------------------------------------------
# host disk helpers (Games-tab install target check)
# ---------------------------------------------------------------------------
def nearest_existing_parent(path) -> Path:
    """Nearest existing parent directory of *path* (``path`` itself if it exists)."""
    candidate = Path(str(path or '.')).expanduser()
    for parent in [candidate] + list(candidate.parents):
        try:
            if parent.is_dir():
                return parent
        except OSError:
            continue
    return Path('/')


def host_free_bytes(path) -> int:
    """Free bytes on the filesystem holding *path* (walks up to a real parent)."""
    import shutil
    parent = nearest_existing_parent(path)
    try:
        return int(shutil.disk_usage(str(parent)).free)
    except OSError:
        return 0


def directory_size_bytes(path, max_entries: int = 400000):
    """Approximate recursive size of *path* (or None when unreadable/too big)."""
    root = Path(str(path or '')).expanduser()
    if not str(path or '').strip() or not root.is_dir():
        return None
    total = 0
    entries = 0
    stack = [str(root)]
    while stack:
        current = stack.pop()
        try:
            with os.scandir(current) as iterator:
                for entry in iterator:
                    entries += 1
                    if entries > max_entries:
                        return None
                    try:
                        if entry.is_symlink():
                            continue
                        if entry.is_dir(follow_symlinks=False):
                            stack.append(entry.path)
                        elif entry.is_file(follow_symlinks=False):
                            total += entry.stat(follow_symlinks=False).st_size
                    except OSError:
                        continue
        except OSError:
            continue
    return total


# ---------------------------------------------------------------------------
# installer target-space check (workstream D dry-run fields)
# ---------------------------------------------------------------------------
class InstallSpaceCheck:
    """Result of comparing an install dry run against the target's free space."""

    def __init__(self, required_bytes: int = 0, available_bytes=None,
                 ok: bool = True, known: bool = True, source: str = '',
                 text: str = ''):
        self.required_bytes = int(required_bytes or 0)
        self.available_bytes = _as_optional_int(available_bytes)
        self.ok = bool(ok)
        self.known = bool(known)
        self.source = source
        self.text = text

    @property
    def shortfall_bytes(self) -> int:
        if self.available_bytes is None or self.ok:
            return 0
        return max(0, self.required_bytes - self.available_bytes)

    def summary(self) -> str:
        if not self.known:
            return ('Target free space could not be determined; the installer '
                    'will check it again.')
        return ('Target space: need ~%s, free ~%s%s'
                % (paths.format_bytes(self.required_bytes),
                   paths.format_bytes(self.available_bytes),
                   '' if self.ok else
                   ' — shortfall ~%s' % paths.format_bytes(self.shortfall_bytes)))


def install_space_check(payload, target_dir, copy_from_size=0,
                        free_override=None) -> InstallSpaceCheck:
    """Compare an install dry-run payload with the target filesystem.

    Uses the installer's ``required_bytes``/``target_free_bytes``/``space_ok``
    when present (workstream D); otherwise falls back to
    ``extracted_bytes`` (+ copy-from tree size) versus the target's free space.
    """
    payload = payload if isinstance(payload, dict) else {}
    required = _as_int(payload.get('required_bytes'))
    source = 'installer'
    if required <= 0:
        source = 'gui estimate'
        required = _as_int(payload.get('extracted_bytes'))
        copy_from_size = _as_int(copy_from_size)
        if copy_from_size > 0:
            required += copy_from_size
    extracted = _as_int(payload.get('extracted_bytes'))
    if required <= 0 and extracted > 0:
        required = extracted
    # An explicit free_override (tests) wins over the payload measurement.
    available = _as_optional_int(free_override)
    if available is None:
        available = _as_optional_int(payload.get('target_free_bytes'))
    if available is None:
        try:
            available = host_free_bytes(target_dir)
        except Exception:  # pragma: no cover - defensive
            available = None
    known = required > 0 and available is not None
    ok = True
    # A stale/explicit installer ``space_ok: false`` still counts, unless the
    # caller supplied its own free-space figure (free_override, used by tests).
    if payload.get('space_ok') is False and free_override is None:
        ok = False
    if known:
        ok = ok and required <= available
    lines = []
    if not known:
        lines.append('Target free space could not be determined '
                     '(no size numbers available); the installer will re-check.')
    else:
        lines.append('Target space: need ~%s, free ~%s%s'
                     % (paths.format_bytes(required),
                        paths.format_bytes(available),
                        '' if ok else
                        ' — shortfall ~%s'
                        % paths.format_bytes(max(0, required - available))))
        if source:
            lines.append('(required size source: %s)' % source)
        if copy_from_size:
            lines.append('(includes ~%s for the base copy source)'
                         % paths.format_bytes(copy_from_size))
    return InstallSpaceCheck(required_bytes=required, available_bytes=available,
                             ok=ok, known=known, source=source,
                             text='\n'.join(lines))
