"""Bridge to ``pipeline/rex-install-build.sh`` (workstream B's install engine).

Consumed fixed contract::

    rex-install-build.sh detect [--json] [--roots DIR[,DIR...]]
    rex-install-build.sh install --game rex|m2ex --run latest|<run-id> --dir PATH
            [--copy-from PATH] [--dry-run] [--json] [--force]
    rex-install-build.sh list [--json]

``detect --json`` output::

    {"schema":1,"steam_libraries":[...],
     "games":{"rex":{"candidates":[{"path":...,"kind":"steam|vanilla|patched-copy",
       "source":"steam|scan","exe":"RomeTW.exe","has_build":false,
       "writable":true}]},
              "m2ex":{...}}}

Steam candidates are read-only: the GUI refuses to install into them (the CLI
also refuses such targets, this is the second safety net).
"""

from __future__ import annotations

import json
from pathlib import Path

from . import paths, runner

GAMES = ('rex', 'm2ex')

GAME_TITLES = {
    'rex': 'REX — Rome: Total War',
    'm2ex': 'M2EX — Medieval II: Total War',
}

KIND_LABELS = {
    'steam': 'Steam - read-only',
    'vanilla': 'vanilla (no game build yet)',
    'patched-copy': 'patched build (has REX/M2EX)',
}


def extract_json(text: str):
    return_doc = (text or '').strip()
    if not return_doc:
        return None, 'no output'
    try:
        return json.loads(return_doc), ''
    except ValueError:
        pass
    start = return_doc.find('{')
    end = return_doc.rfind('}')
    if start >= 0 and end > start:
        try:
            return json.loads(return_doc[start:end + 1]), ''
        except ValueError as exc:
            return None, 'invalid JSON: %s' % exc
    return None, 'output was not JSON'


def _as_list(value) -> list:
    if value is None:
        return []
    if isinstance(value, (list, tuple)):
        return list(value)
    return [value]


def boolish(value, default: bool = False) -> bool:
    if value is None:
        return default
    if isinstance(value, bool):
        return value
    return str(value).strip().lower() in ('1', 'true', 'yes', 'on')


class GameCandidate:
    """One detected game directory."""

    def __init__(self, path: str = '', kind: str = '', source: str = '',
                 exe: str = '', has_build: bool = False,
                 writable: bool = True, extra: dict | None = None):
        self.path = str(path or '')
        self.kind = str(kind or 'unknown')
        self.source = str(source or '')
        self.exe = str(exe or '')
        self.has_build = bool(has_build)
        self.writable = bool(writable)
        if self.kind == 'steam':
            self.writable = False
        self.extra = extra or {}

    @classmethod
    def from_payload(cls, payload) -> 'GameCandidate':
        if not isinstance(payload, dict):
            return cls(path=str(payload), writable=False)
        writable = payload.get('writable')
        if writable is None:
            writable = payload.get('kind') != 'steam'
        return cls(
            path=payload.get('path', ''),
            kind=payload.get('kind', ''),
            source=payload.get('source', ''),
            exe=payload.get('exe', ''),
            has_build=boolish(payload.get('has_build')),
            writable=boolish(writable, True),
            extra=payload,
        )

    @property
    def is_steam(self) -> bool:
        return self.kind == 'steam' or not self.writable

    @property
    def kind_label(self) -> str:
        if not self.writable and self.kind != 'steam':
            return '%s - read-only' % (KIND_LABELS.get(self.kind) or self.kind or 'dir')
        return KIND_LABELS.get(self.kind, self.kind or 'directory')

    @property
    def display(self) -> str:
        suffix = self.kind_label
        if self.exe:
            suffix += ', %s' % self.exe
        return '%s  [%s]' % (self.path, suffix)

    def __repr__(self) -> str:  # pragma: no cover
        return '<GameCandidate %s kind=%s writable=%s>' % (
            self.path, self.kind, self.writable)


class DetectResult:
    """Parsed ``detect --json`` output."""

    def __init__(self, ok: bool = False, schema: int = 1,
                 steam_libraries=None, games=None, payload=None,
                 error: str = ''):
        self.ok = bool(ok)
        self.schema = int(schema or 1)
        self.steam_libraries = [str(item) for item in _as_list(steam_libraries)]
        self.games: dict[str, list[GameCandidate]] = {
            game: list(games.get(game, [])) if games else [] for game in GAMES
        }
        self.payload = payload or {}
        self.error = str(error or '')

    def candidates(self, game: str) -> list[GameCandidate]:
        return self.games.get(game, [])

    def writable_candidates(self, game: str) -> list[GameCandidate]:
        return [item for item in self.candidates(game) if item.writable]

    def vanilla_candidates(self, game: str) -> list[GameCandidate]:
        """Plain vanilla folders (no REX.exe/M2EX.exe) usable as copy sources."""
        return [item for item in self.candidates(game)
                if item.writable and item.kind == 'vanilla']

    def candidate_for(self, game: str, path: str):
        for item in self.candidates(game):
            if item.path == path:
                return item
        return None

    @property
    def summary(self) -> str:
        return 'REX: %d candidate(s), M2EX: %d candidate(s), %d Steam library(ies)' % (
            len(self.games.get('rex', [])), len(self.games.get('m2ex', [])),
            len(self.steam_libraries))


def parse_detect(payload) -> DetectResult:
    if not isinstance(payload, dict):
        return DetectResult(ok=False, error='detect output was not a JSON object')
    steam_libraries: list[str] = []
    for item in _as_list(payload.get('steam_libraries')):
        if isinstance(item, dict):
            steam_libraries.append(str(item.get('path') or item.get('library') or ''))
        else:
            steam_libraries.append(str(item))
    steam_libraries = [item for item in steam_libraries if item]
    games_payload = payload.get('games') or {}
    games: dict[str, list[GameCandidate]] = {}
    for game in GAMES:
        raw = games_payload.get(game) or {}
        raw_candidates = raw.get('candidates') if isinstance(raw, dict) else raw
        games[game] = [GameCandidate.from_payload(item)
                       for item in _as_list(raw_candidates)]
    ok = payload.get('ok')
    return DetectResult(ok=boolish(ok, not payload.get('error')),
                        schema=payload.get('schema') or 1,
                        steam_libraries=steam_libraries,
                        games=games, payload=payload)


def parse_install_result(payload) -> dict:
    return payload if isinstance(payload, dict) else {}


class GamesBridge:
    """The game-dir detector/installer CLI, with availability checking."""

    def __init__(self, script_path):
        self.script = Path(script_path)

    @property
    def available(self) -> bool:
        return paths.tool_available(self.script)

    @property
    def missing_reason(self) -> str:
        return ('game-dir detector/installer not available yet: %s\n'
                '(workstream engine-dev owns pipeline/rex-install-build.sh)'
                % self.script)

    # -- command builders -------------------------------------------------
    def _argv(self, *args) -> list[str]:
        base = paths.script_argv(self.script)
        if base is None:
            return []
        return base + [str(arg) for arg in args]

    def detect_argv(self, roots=None) -> list[str]:
        flags: list[str] = []
        if roots:
            roots_text = ','.join(str(item) for item in _as_list(roots) if str(item))
            if roots_text:
                flags = ['--roots', roots_text]
        return self._argv('detect', '--json', *flags)

    def install_argv(self, game: str, game_dir: str, run: str = 'latest',
                     copy_from: str = '', dry_run: bool = False,
                     force: bool = False) -> list[str]:
        if game not in GAMES:
            raise ValueError('unknown game: %s' % game)
        if not str(game_dir or '').strip():
            raise ValueError('install target directory is required')
        args = ['install', '--game', game, '--run', str(run or 'latest'),
                '--dir', str(game_dir)]
        if copy_from:
            args.extend(['--copy-from', str(copy_from)])
        if dry_run:
            args.append('--dry-run')
        if force:
            args.append('--force')
        args.append('--json')
        return self._argv(*args)

    def list_argv(self) -> list[str]:
        return self._argv('list', '--json')

    # -- one-shot calls ---------------------------------------------------
    def detect(self, roots=None, timeout: float = 120.0):
        """Return ``(DetectResult | None, CommandResult)``."""
        argv = self.detect_argv(roots)
        if not argv:
            return None, _missing_result(self.script)
        result = runner.run_capture(argv, timeout=timeout)
        payload, error = extract_json(result.stdout)
        if payload is None:
            result.error = result.error or ('cannot parse detect output: %s' % error)
            return None, result
        return parse_detect(payload), result


def _missing_result(script) -> runner.CommandResult:
    return runner.CommandResult([], returncode=127,
                                error='game-dir tool not available: %s' % script)


def safe_install_target(path: str, extra_roots=(), steam_libraries=(),
                        require_exists: bool = True) -> str:
    """Return an error message when *path* must not be used as install target."""
    text = str(path or '').strip()
    if not text:
        return 'choose a game folder first'
    if paths.is_unsafe_install_root(text):
        return 'refusing to install into %s (not a game folder)' % text
    if paths.is_steam_path(text, extra_roots=extra_roots,
                           steam_libraries=steam_libraries):
        return ('refusing to install into a Steam library: %s\n'
                'Steam libraries are detection-only (read-only).' % text)
    if require_exists and not Path(text).expanduser().is_dir():
        return 'game folder does not exist: %s' % text
    return ''
