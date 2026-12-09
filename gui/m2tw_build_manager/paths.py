"""Paths, environment resolution and small formatting helpers for the GUI.

The GUI lives inside the build-tool repository, so everything is resolved
relative to it by default.  These environment variables are the supported path
overrides (used by tests, packaging and the workstream stubs):

===================  ===========================================================
``M2TW_REPO_DIR``    repository root (default: two directories above this file)
``M2TW_DEPS_SH``     dependency manager, ``launcher/m2tw-deps.sh``
``M2TW_INSTALL_SH``  game-dir installer, ``pipeline/rex-install-build.sh``
``M2TW_LAUNCHER_SH`` build launcher, ``launcher/m2tw-latest-build``
``M2TW_CLEANUP_SH``  retention cleanup, ``pipeline/rex-cleanup.sh``
``M2TW_CONFIG_FILE`` launcher env file (see :func:`config_path`)
===================  ===========================================================

Nothing here writes to disk.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

#: Last-resort fallback for the artifacts location.  Normally the pipeline's
#: ``pipeline/config.env`` is authoritative (and a share kit rewrites it to a
#: portable path); this fallback intentionally contains no build-machine path so
#: the GUI also works from an unpacked kit whose config is missing/unreadable.
DEFAULT_ARTIFACTS_ROOT = Path.home() / '.local' / 'share' / 'm2tw-builds'
DEFAULT_CONFIG_NAME = 'm2tw-latest-build.env'

#: Paths that must never be used as an install target (Steam libraries are
#: detection-only, see the team contract).
STEAM_HOME_DIRS = ('~/.steam', '~/.local/share/Steam')


# ---------------------------------------------------------------------------
# locations
# ---------------------------------------------------------------------------
def repo_dir(cli_value: str | None = None) -> Path:
    """Repository root: CLI flag > ``M2TW_REPO_DIR`` > this file's location."""
    if cli_value:
        return Path(cli_value).expanduser()
    override = os.environ.get('M2TW_REPO_DIR', '').strip()
    if override:
        return Path(override).expanduser()
    # .../gui/m2tw_build_manager/paths.py -> repository root
    return Path(__file__).resolve().parents[2]


def gui_dir(repo: Path | None = None) -> Path:
    return Path(repo or repo_dir()) / 'gui'


def package_dir() -> Path:
    return Path(__file__).resolve().parent


def config_path(cli_value: str | None = None) -> Path:
    """Launcher env file: ``--config`` > ``M2TW_CONFIG_FILE`` > XDG config dir."""
    if cli_value:
        return Path(cli_value).expanduser()
    override = os.environ.get('M2TW_CONFIG_FILE', '').strip()
    if override:
        return Path(override).expanduser()
    config_home = os.environ.get('XDG_CONFIG_HOME', '').strip()
    base = Path(config_home).expanduser() if config_home else Path.home() / '.config'
    return base / DEFAULT_CONFIG_NAME


def home() -> Path:
    return Path(os.environ.get('HOME') or Path.home())


def tool_paths(repo: Path | None = None) -> dict[str, Path]:
    """Resolve the CLI tools the GUI drives, honouring the env overrides."""
    root = Path(repo or repo_dir())
    return {
        'repo': root,
        'deps': _env_path('M2TW_DEPS_SH', root / 'launcher' / 'm2tw-deps.sh'),
        'install': _env_path('M2TW_INSTALL_SH',
                             root / 'pipeline' / 'rex-install-build.sh'),
        'launcher': _env_path('M2TW_LAUNCHER_SH',
                              root / 'launcher' / 'm2tw-latest-build'),
        'cleanup': _env_path('M2TW_CLEANUP_SH',
                             root / 'pipeline' / 'rex-cleanup.sh'),
        'gui_wrapper': root / 'gui' / 'm2tw-build-manager',
    }


def _env_path(variable: str, default: Path) -> Path:
    value = os.environ.get(variable, '').strip()
    return Path(value).expanduser() if value else default


def script_argv(path: Path | str) -> list[str] | None:
    """Command list to execute *path*, or None when the tool is missing.

    Fixed-contract tools are executable; the ``bash`` fallback makes the GUI
    tolerant of a checkout with the executable bit not set yet.
    """
    candidate = Path(path)
    try:
        if not candidate.is_file():
            return None
    except OSError:
        return None
    if os.access(candidate, os.X_OK):
        return [str(candidate)]
    if candidate.suffix == '.py':
        return [sys.executable, str(candidate)]
    if candidate.suffix in ('.sh', ''):
        return ['bash', str(candidate)]
    return [str(candidate)]


def tool_available(path: Path | str) -> bool:
    return script_argv(path) is not None


def tool_status(path: Path | str) -> str:
    """Short human status line for the About tab."""
    candidate = Path(path)
    if tool_available(candidate):
        return 'found'
    if candidate.exists():
        return 'present but not executable'
    return 'missing (not available yet)'


# ---------------------------------------------------------------------------
# tool version (v0.0015)
# ---------------------------------------------------------------------------
#: Last-resort version label; the GUI must always start, so resolution never raises.
UNKNOWN_TOOL_VERSION = 'unknown'
#: Recognised sources, most authoritative first (shown in the About tab).
VERSION_SOURCES = ('VERSION file', 'MANIFEST.json', 'git describe', 'unknown')

_TOOL_VERSION_CACHE: dict[str, tuple[str, str]] = {}
_GIT_DESCRIBE_TIMEOUT = 5.0


def tool_version(repo: Path | str | None = None) -> str:
    """The build tool's version, resolved VERSION-first (never raises)."""
    return tool_version_details(repo)[0]


def tool_version_details(repo: Path | str | None = None,
                         git_fallback: bool = True) -> tuple[str, str]:
    """``(version, source)`` for the build tool itself.

    Resolution order (v0.0015 contract):

    1. ``<repo>/VERSION`` (stripped, e.g. ``v0.0015``);
    2. ``<repo>/MANIFEST.json``'s ``tool_version`` (unpacked share kits);
    3. ``git -C <repo> describe --tags --always`` (a source checkout that
       predates the VERSION file), with a short timeout;
    4. ``("unknown", "unknown")``.

    ``git_fallback=False`` skips step 3 so callers that must stay inert (the
    main window constructor / first UI paint) never spawn a process; the About
    tab then obtains the ``git describe`` value through the async runner.

    The result is cached per repository path once resolved; an unresolved
    ``git_fallback=False`` lookup is deliberately not cached so a later full
    lookup can still find the version.  This helper never raises.
    ``source`` is one of :data:`VERSION_SOURCES`.
    """
    root = _repo_root(repo)
    key = str(root)
    cached = _TOOL_VERSION_CACHE.get(key)
    if cached is not None:
        return cached
    version, source = _resolve_tool_version(root, git_fallback=git_fallback)
    if source != 'unknown' or git_fallback:
        _TOOL_VERSION_CACHE[key] = (version, source)
    return version, source


def clear_tool_version_cache() -> None:
    """Drop the cached versions (used after a package update / by tests)."""
    _TOOL_VERSION_CACHE.clear()


def _repo_root(repo) -> Path:
    try:
        return Path(repo) if repo is not None else repo_dir()
    except (TypeError, ValueError):  # defensive: never raise from version lookup
        return repo_dir()


def _resolve_tool_version(root: Path,
                          git_fallback: bool = True) -> tuple[str, str]:
    version = _version_from_file(root / 'VERSION')
    if version:
        return version, 'VERSION file'
    version = _version_from_manifest(root / 'MANIFEST.json')
    if version:
        return version, 'MANIFEST.json'
    if git_fallback:
        version = _version_from_git(root)
        if version:
            return version, 'git describe'
    return UNKNOWN_TOOL_VERSION, 'unknown'


def _version_from_file(path: Path) -> str:
    try:
        text = path.read_text(encoding='utf-8', errors='replace')
    except OSError:
        return ''
    return _first_line(text)


def _version_from_manifest(path: Path) -> str:
    try:
        payload = json.loads(path.read_text(encoding='utf-8', errors='replace'))
    except (OSError, ValueError):
        return ''
    if not isinstance(payload, dict):
        return ''
    return _first_line(str(payload.get('tool_version') or ''))


def _version_from_git(root: Path) -> str:
    try:
        completed = subprocess.run(
            ['git', '-C', str(root), 'describe', '--tags', '--always'],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            errors='replace',
            timeout=_GIT_DESCRIBE_TIMEOUT,
        )
    except (OSError, subprocess.SubprocessError, ValueError):
        return ''
    if completed.returncode != 0:
        return ''
    return _first_line(completed.stdout or '')


def _first_line(text: str) -> str:
    for line in (text or '').splitlines():
        cleaned = line.strip()
        if cleaned:
            return cleaned
    return ''


# ---------------------------------------------------------------------------
# pipeline configuration (ARTIFACTS_ROOT, REX_WORK_ROOT, ...)
# ---------------------------------------------------------------------------
_PIPELINE_DEFAULT_RE = re.compile(
    r'^: "\$\{([A-Za-z_][A-Za-z0-9_]*):=([^}]*)\}"')
_PIPELINE_ASSIGN_RE = re.compile(r'^([A-Za-z_][A-Za-z0-9_]*)=(.*)$')


def parse_pipeline_config(text: str) -> dict[str, str]:
    """Best-effort parse of ``pipeline/config.env`` (``: "${K:=default}"`` lines)."""
    values: dict[str, str] = {}
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith('#'):
            continue
        match = _PIPELINE_DEFAULT_RE.match(line)
        if match:
            values[match.group(1)] = _clean_pipeline_value(match.group(2))
            continue
        match = _PIPELINE_ASSIGN_RE.match(line)
        if match:
            values[match.group(1)] = _clean_pipeline_value(match.group(2))
    return values


def _clean_pipeline_value(value: str) -> str:
    value = value.strip()
    if ' #' in value:
        value = value.split(' #', 1)[0].rstrip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in ('"', "'"):
        value = value[1:-1]
    return value


def pipeline_config(repo: Path | None = None) -> dict[str, str]:
    path = Path(repo or repo_dir()) / 'pipeline' / 'config.env'
    try:
        text = path.read_text(encoding='utf-8', errors='replace')
    except OSError:
        return {}
    return parse_pipeline_config(text)


def pipeline_value(key: str, repo: Path | None = None, default: str = '') -> str:
    """Effective pipeline value: exported env wins over config.env's ``:=`` default."""
    exported = os.environ.get(key, '')
    if exported:
        return exported
    return pipeline_config(repo).get(key, '') or default


def artifacts_root(repo: Path | None = None,
                   config_values: dict[str, str] | None = None) -> Path:
    """Where published builds live.

    Mirrors the launcher: an env-file ``M2TW_ARTIFACTS_ROOT`` first, then the
    exported ``M2TW_ARTIFACTS_ROOT``, then the pipeline's ``ARTIFACTS_ROOT``.
    """
    values = config_values or {}
    configured = values.get('M2TW_ARTIFACTS_ROOT', '')
    if not configured:
        configured = os.environ.get('M2TW_ARTIFACTS_ROOT', '')
    if configured:
        return _expand_path(configured)
    from_pipeline = pipeline_value('ARTIFACTS_ROOT', repo)
    if from_pipeline:
        return _expand_path(from_pipeline)
    return DEFAULT_ARTIFACTS_ROOT


def state_dir(repo: Path | None = None,
              config_values: dict[str, str] | None = None) -> Path:
    values = config_values or {}
    configured = values.get('M2TW_STATE_DIR', '')
    if not configured:
        configured = os.environ.get('M2TW_STATE_DIR', '')
    if configured:
        return _expand_path(configured)
    xdg_state = os.environ.get('XDG_STATE_HOME', '').strip()
    base = Path(xdg_state).expanduser() if xdg_state else Path.home() / '.local' / 'state'
    return base / 'm2tw-latest-build'


def repo_url(config_values: dict[str, str] | None = None) -> str:
    values = config_values or {}
    return values.get('M2TW_REPO_URL') or 'https://github.com/<owner>/<game-repo>.git'


def clone_dir(repo: Path | None = None,
              config_values: dict[str, str] | None = None) -> Path:
    """Pipeline-owned source mirror(s), as configured by the launcher."""
    values = config_values or {}
    for variable, configured in (
            ('M2TW_CLONE_DIR', values.get('M2TW_CLONE_DIR')
             or os.environ.get('M2TW_CLONE_DIR', '')),
            ('M2TW_CLONES_DIR', values.get('M2TW_CLONES_DIR')
             or os.environ.get('M2TW_CLONES_DIR', ''))):
        if configured:
            return _expand_path(configured)
    return Path(repo or repo_dir()) / 'clones'


def pipeline_dir(repo: Path | None = None,
                 config_values: dict[str, str] | None = None) -> Path:
    values = config_values or {}
    configured = values.get('M2TW_PIPELINE_DIR') or os.environ.get('M2TW_PIPELINE_DIR', '')
    if configured:
        return _expand_path(configured)
    return Path(repo or repo_dir())


# ---------------------------------------------------------------------------
# Steam safety
# ---------------------------------------------------------------------------
def steam_roots(extra_roots=()) -> list[Path]:
    """Steam library roots that the GUI must never write into."""
    roots: list[Path] = [Path(os.path.expanduser(p)) for p in STEAM_HOME_DIRS]
    for item in os.environ.get('M2TW_STEAM_ROOTS', '').split(':'):
        item = item.strip()
        if item:
            roots.append(Path(item).expanduser())
    for item in extra_roots or ():
        if item:
            roots.append(Path(str(item)).expanduser())
    return roots


def is_within(path: Path | str, root: Path | str) -> bool:
    try:
        candidate = Path(str(path)).expanduser().resolve(strict=False)
        parent = Path(str(root)).expanduser().resolve(strict=False)
    except (OSError, RuntimeError, ValueError):
        return False
    return candidate == parent or parent in candidate.parents


def is_steam_path(path: Path | str, extra_roots=(), steam_libraries=()) -> bool:
    """True when *path* resolves inside a Steam library (never install there)."""
    if not str(path or '').strip():
        return False
    roots = steam_roots(list(extra_roots or ()) + list(steam_libraries or ()))
    for root in roots:
        if is_within(path, root):
            return True
    try:
        parts = [part.lower() for part in Path(str(path)).expanduser().parts]
    except (OSError, ValueError):
        return False
    if 'steamapps' in parts:
        return True
    if any(part.startswith('steamlibrary') for part in parts):
        return True
    return False


def is_unsafe_install_root(path: Path | str) -> bool:
    """True for targets the installer itself refuses (``/`` and ``$HOME``)."""
    try:
        candidate = Path(str(path)).expanduser().resolve(strict=False)
    except (OSError, RuntimeError, ValueError):
        return True
    return candidate == Path('/') or candidate == home().resolve(strict=False)


# ---------------------------------------------------------------------------
# formatting
# ---------------------------------------------------------------------------
_BYTE_UNITS = ('B', 'KiB', 'MiB', 'GiB', 'TiB')


def format_bytes(value) -> str:
    """Human byte size, e.g. ``406.5 MiB``; em dash for unknown values."""
    try:
        number = int(value)
    except (TypeError, ValueError):
        return '—'
    if number < 0:
        return '—'
    amount = float(number)
    unit = 0
    while amount >= 1024.0 and unit < len(_BYTE_UNITS) - 1:
        amount /= 1024.0
        unit += 1
    if unit == 0:
        return '%d B' % number
    return '%.1f %s' % (amount, _BYTE_UNITS[unit])


def format_sizes(download_bytes, install_bytes) -> str:
    """``~1.2 MiB / ~3.4 MiB`` (download / installed) with an approximate marker."""
    return '~%s / ~%s' % (format_bytes(download_bytes), format_bytes(install_bytes))


def format_commit(commit: str, length: int = 12) -> str:
    commit = (commit or '').strip()
    return commit[:length] if commit else '—'


def format_timestamp(value: str) -> str:
    """Render an ISO-8601 UTC timestamp in a compact local form (best effort)."""
    text = (value or '').strip()
    if not text:
        return '—'
    try:
        from datetime import datetime, timezone
        if text.endswith('Z'):
            text = text[:-1] + '+00:00'
        moment = datetime.fromisoformat(text)
        if moment.tzinfo is None:
            moment = moment.replace(tzinfo=timezone.utc)
        return moment.astimezone().strftime('%Y-%m-%d %H:%M')
    except (ValueError, TypeError):
        return text


def format_command(argv) -> str:
    """Shell-ish rendering of an argv list for log panes."""
    try:
        import shlex
        return shlex.join([str(item) for item in argv])
    except Exception:  # pragma: no cover - shlex.join is available on 3.8+
        return ' '.join(str(item) for item in argv)


def _expand_path(value: str) -> Path:
    text = os.path.expandvars(str(value).strip())
    return Path(os.path.expanduser(text))


def which(command: str) -> str | None:
    return shutil.which(command)


def eprint(*args, **kwargs) -> None:
    print(*args, file=sys.stderr, **kwargs)
