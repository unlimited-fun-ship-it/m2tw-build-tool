"""Bridge to ``launcher/m2tw-deps.sh`` (workstream A's dependency manager).

The GUI consumes the fixed JSON contract:

* ``check --json --profile P`` -> present / missing / missing_optional lists
* ``plan  --json --profile P`` -> those lists plus packages, download/install
  sizes, per-command details, notes and the size source
* ``install --yes [--gui] --profile P`` -> installs via sudo/pkexec

Everything here is pure: command builders, JSON parsers and a thin bridge that
runs the CLI through :mod:`runner`.  If the script does not exist yet (the
tool-core workstream is still in progress) the bridge reports
"not available yet" instead of raising.
"""

from __future__ import annotations

import json
from pathlib import Path

from . import paths, runner

PROFILES = ('host', 'gui', 'all')


def extract_json(text: str):
    """Return ``(payload, error)`` from CLI output that may contain noise."""
    text = (text or '').strip()
    if not text:
        return None, 'no output'
    try:
        return json.loads(text), ''
    except ValueError:
        pass
    start = text.find('{')
    end = text.rfind('}')
    if start >= 0 and end > start:
        try:
            return json.loads(text[start:end + 1]), ''
        except ValueError as exc:
            return None, 'invalid JSON: %s' % exc
    return None, 'output was not JSON'


def _as_list(value) -> list:
    if value is None:
        return []
    if isinstance(value, (list, tuple)):
        return list(value)
    return [value]


def _as_int(value, default: int = 0) -> int:
    try:
        return int(value)
    except (TypeError, ValueError):
        return default


class DepEntry:
    """One missing (or optional) dependency row."""

    def __init__(self, command: str = '', packages=None, required: bool = True,
                 reason: str = '', download_bytes: int = 0,
                 install_bytes: int = 0):
        self.command = str(command or '')
        self.packages = [str(item) for item in _as_list(packages)]
        self.required = bool(required)
        self.reason = str(reason or '')
        self.download_bytes = int(download_bytes or 0)
        self.install_bytes = int(install_bytes or 0)

    @classmethod
    def from_payload(cls, payload) -> 'DepEntry':
        if not isinstance(payload, dict):
            return cls(command=str(payload))
        return cls(
            command=payload.get('command', ''),
            packages=payload.get('packages'),
            required=payload.get('required', True),
            reason=payload.get('reason', ''),
            download_bytes=_as_int(payload.get('download_bytes')),
            install_bytes=_as_int(payload.get('install_bytes')),
        )

    @property
    def package_text(self) -> str:
        return ', '.join(self.packages) if self.packages else '—'

    def __repr__(self) -> str:  # pragma: no cover
        return '<DepEntry %s packages=%r required=%s>' % (
            self.command, self.packages, self.required)


class DepsCheck:
    """Parsed ``check --json`` output."""

    def __init__(self, ok: bool = False, profile: str = '',
                 present=None, missing=None, missing_optional=None,
                 payload=None):
        self.ok = bool(ok)
        self.profile = str(profile or '')
        self.present = [str(item) for item in _as_list(present)]
        self.missing = list(missing or [])
        self.missing_optional = list(missing_optional or [])
        self.payload = payload or {}

    @property
    def required_missing(self) -> list[DepEntry]:
        return [entry for entry in self.missing if entry.required]

    @property
    def missing_count(self) -> int:
        return len(self.missing) + len(self.missing_optional)

    def __repr__(self) -> str:  # pragma: no cover
        return '<DepsCheck ok=%s missing=%d optional=%d>' % (
            self.ok, len(self.missing), len(self.missing_optional))


class DepsPlan:
    """Parsed ``plan --json`` output (a :class:`DepsCheck` plus sizes)."""

    def __init__(self, check: DepsCheck, packages=None,
                 download_bytes: int = 0, install_bytes: int = 0,
                 source: str = '', details=None, notes=None, payload=None):
        self.check = check
        self.packages = [str(item) for item in _as_list(packages)]
        self.download_bytes = int(download_bytes or 0)
        self.install_bytes = int(install_bytes or 0)
        self.source = str(source or '')
        self.details = [item for item in _as_list(details) if isinstance(item, dict)]
        self.notes = [str(item) for item in _as_list(notes)]
        self.payload = payload or {}

    def detail_for(self, command: str):
        """Per-command size details if the CLI provided them."""
        for detail in self.details:
            if str(detail.get('command', '')) == command:
                return detail
        return None

    @property
    def estimate_available(self) -> bool:
        """True when the plan actually carries a size estimate."""
        return (self.download_bytes > 0 or self.install_bytes > 0
                or bool(self.details))


def parse_check(payload, profile: str = '') -> DepsCheck:
    payload = payload if isinstance(payload, dict) else {}
    return DepsCheck(
        ok=payload.get('ok', False),
        profile=payload.get('profile', profile),
        present=payload.get('present'),
        missing=[DepEntry.from_payload(item) for item in _as_list(payload.get('missing'))],
        missing_optional=[DepEntry.from_payload(item)
                          for item in _as_list(payload.get('missing_optional'))],
        payload=payload,
    )


def parse_plan(payload, profile: str = '') -> DepsPlan:
    payload = payload if isinstance(payload, dict) else {}
    check = parse_check(payload, profile)
    details = [item for item in _as_list(payload.get('details'))
               if isinstance(item, dict)]
    return DepsPlan(
        check=check,
        packages=payload.get('packages'),
        download_bytes=_as_int(payload.get('download_bytes')),
        install_bytes=_as_int(payload.get('install_bytes')),
        source=payload.get('source', ''),
        details=details,
        notes=payload.get('notes'),
        payload=payload,
    )


class DepsBridge:
    """The dependency manager CLI, with availability checking."""

    def __init__(self, script_path):
        self.script = Path(script_path)

    # -- availability -----------------------------------------------------
    @property
    def available(self) -> bool:
        return paths.tool_available(self.script)

    @property
    def missing_reason(self) -> str:
        return ('dependency manager not available yet: %s\n'
                '(workstream tool-core owns launcher/m2tw-deps.sh)'
                % self.script)

    # -- command builders -------------------------------------------------
    def _argv(self, *args) -> list[str]:
        base = paths.script_argv(self.script)
        if base is None:
            return []
        return base + [str(arg) for arg in args]

    def check_argv(self, profile: str = 'host') -> list[str]:
        return self._argv('check', '--json', '--profile', _clean_profile(profile))

    def plan_argv(self, profile: str = 'host') -> list[str]:
        return self._argv('plan', '--json', '--profile', _clean_profile(profile))

    def install_argv(self, profile: str = 'host', gui: bool = True) -> list[str]:
        args = ['install', '--yes', '--profile', _clean_profile(profile)]
        if gui:
            args.insert(2, '--gui')
        args.append('--json')
        return self._argv(*args)

    # -- one-shot calls ---------------------------------------------------
    def check(self, profile: str = 'host', timeout: float = 60.0):
        """Return ``(DepsCheck | None, CommandResult)``."""
        argv = self.check_argv(profile)
        if not argv:
            return None, _missing_result(self.script)
        result = runner.run_capture(argv, timeout=timeout)
        payload, error = extract_json(result.stdout)
        if payload is None:
            result.error = result.error or ('cannot parse check output: %s' % error)
            return None, result
        return parse_check(payload, profile), result

    def plan(self, profile: str = 'host', timeout: float = 120.0):
        """Return ``(DepsPlan | None, CommandResult)``."""
        argv = self.plan_argv(profile)
        if not argv:
            return None, _missing_result(self.script)
        result = runner.run_capture(argv, timeout=timeout)
        payload, error = extract_json(result.stdout)
        if payload is None:
            result.error = result.error or ('cannot parse plan output: %s' % error)
            return None, result
        return parse_plan(payload, profile), result

    def install(self, profile: str = 'host', timeout: float = 1800.0):
        argv = self.install_argv(profile, gui=True)
        if not argv:
            return None, _missing_result(self.script)
        result = runner.run_capture(argv, timeout=timeout)
        payload, _error = extract_json(result.stdout)
        return payload, result


def extract_last_json(text: str):
    """Like :func:`extract_json` but prefers the last JSON object in mixed output."""
    lines = (text or '').splitlines()
    for index in range(len(lines) - 1, -1, -1):
        if lines[index].lstrip().startswith('{'):
            try:
                return json.loads('\n'.join(lines[index:])), ''
            except ValueError:
                continue
    return extract_json(text)


def _clean_profile(profile: str) -> str:
    return profile if profile in PROFILES else 'host'


def _missing_result(script) -> runner.CommandResult:
    return runner.CommandResult([], returncode=127,
                                error='dependency manager not available: %s' % script)
