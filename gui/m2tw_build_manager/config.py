"""Read/write the launcher environment file without clobbering user edits.

The file is ``~/.config/m2tw-latest-build.env`` (overridable with ``--config``
or ``M2TW_CONFIG_FILE``).  It is sourced by the launcher with bash, so the GUI
only understands the simple format used by that file:

    # comment
    #M2TW_CONFIG=Release          <- ignored until uncommented
    M2TW_CONFIG=Retail           <- active assignment
    M2TW_INSTALL_ROOT=$HOME/builds   # inline comments are honoured

Writing policy
--------------
The GUI owns :data:`MANAGED_KEYS` only.  On save it rewrites **only** a marked
managed block appended at the end of the file; every other line (comments,
unknown keys, even malformed lines) is preserved byte-for-byte.  Bash executes
the file top-to-bottom, so the appended block wins over earlier assignments.

Values inside the block are written in resolved form (``$HOME`` expanded) and
quoted only when necessary.
"""

from __future__ import annotations

import os
import re
import stat
import tempfile
from pathlib import Path

#: Keys the GUI writes.  Everything else in the env file is user-owned.
MANAGED_KEYS = (
    'M2TW_REPO_URL',
    # v0.0027: local branch repository (empty = launcher default).
    'M2TW_BRANCH_REPO',
    'M2TW_BRANCHES',
    'M2TW_CONFIG',
    'M2TW_TARGET',
    'M2TW_FORCE',
    'M2TW_RETENTION_PER_BRANCH',
    'M2TW_RETENTION_RUNS',
    'M2TW_INSTALL_AFTER_BUILD',
    'M2TW_INSTALL_MODE',
    'M2TW_INSTALL_ROOT',
    'M2TW_REX_GAME_DIR',
    'M2TW_M2EX_GAME_DIR',
    'M2TW_REX_VANILLA_DIR',
    'M2TW_M2EX_VANILLA_DIR',
    'M2TW_BRANCH_REX_DIRS',
    'M2TW_BRANCH_M2EX_DIRS',
    'M2TW_INSTALL_MISSING',
    # v0.0022: opt-in headless game-load tests after a successful build+install.
    'M2TW_HEADLESS_TESTS',
    'M2TW_HEADLESS_TEST_GAMES',
    'M2TW_HEADLESS_TEST_CASES',
    'M2TW_HEADLESS_TEST_CAMPAIGN',
    'M2TW_HEADLESS_TEST_BATTLE',
    'M2TW_HEADLESS_TEST_MOD',
    'M2TW_HEADLESS_TEST_TIMEOUT',
    'M2TW_HEADLESS_TEST_OUT_ROOT',
    'M2TW_HEADLESS_TEST_DISPLAY',
)

#: Defaults for the GUI-managed keys (they mirror the launcher env template).
DEFAULTS = {
    'M2TW_REPO_URL': '',
    # v0.0027: empty = launcher default ($M2TW_CLONES_DIR/branch-repo).
    'M2TW_BRANCH_REPO': '',
    'M2TW_BRANCHES': '2022',
    'M2TW_CONFIG': 'Release',
    'M2TW_TARGET': 'all',
    'M2TW_FORCE': '0',
    'M2TW_RETENTION_PER_BRANCH': '1',
    'M2TW_RETENTION_RUNS': '1',
    'M2TW_INSTALL_AFTER_BUILD': '0',
    'M2TW_INSTALL_MODE': 'copy',
    'M2TW_INSTALL_ROOT': '$HOME/.local/share/m2tw-builds/installs',
    'M2TW_REX_GAME_DIR': '',
    'M2TW_M2EX_GAME_DIR': '',
    'M2TW_REX_VANILLA_DIR': '',
    'M2TW_M2EX_VANILLA_DIR': '',
    'M2TW_BRANCH_REX_DIRS': '',
    'M2TW_BRANCH_M2EX_DIRS': '',
    'M2TW_INSTALL_MISSING': 'prompt',
    # v0.0022: headless game-load tests are opt-in and off by default.
    'M2TW_HEADLESS_TESTS': '0',
    'M2TW_HEADLESS_TEST_GAMES': 'rex m2ex',
    'M2TW_HEADLESS_TEST_CASES': 'menu campaign battle',
    'M2TW_HEADLESS_TEST_CAMPAIGN': 'imperial_campaign',
    'M2TW_HEADLESS_TEST_BATTLE': '',
    'M2TW_HEADLESS_TEST_MOD': 'data',
    'M2TW_HEADLESS_TEST_TIMEOUT': '',
    'M2TW_HEADLESS_TEST_OUT_ROOT': '',
    'M2TW_HEADLESS_TEST_DISPLAY': '',
}

#: The nine headless game-load test settings (v0.0022), in env-file order:
#: the master switch plus eight ``M2TW_HEADLESS_TEST_*`` values.
#: ``M2TW_HEADLESS_TESTS`` is the master switch; the launcher does nothing when
#: it is off regardless of the other values.
HEADLESS_KEYS = (
    'M2TW_HEADLESS_TESTS',
    'M2TW_HEADLESS_TEST_GAMES',
    'M2TW_HEADLESS_TEST_CASES',
    'M2TW_HEADLESS_TEST_CAMPAIGN',
    'M2TW_HEADLESS_TEST_BATTLE',
    'M2TW_HEADLESS_TEST_MOD',
    'M2TW_HEADLESS_TEST_TIMEOUT',
    'M2TW_HEADLESS_TEST_OUT_ROOT',
    'M2TW_HEADLESS_TEST_DISPLAY',
)

#: Games the headless tests can run against, in canonical order.
TEST_GAMES = ('rex', 'm2ex')

#: Game-load tests the launcher can run, in canonical order.
TEST_CASES = ('menu', 'campaign', 'battle')

#: Per-branch install target keys (v0.0017): game -> env-file key.
#: Format for both values: ``BRANCH=DIR;BRANCH=DIR`` (see
#: :func:`parse_branch_dirs` / :func:`format_branch_dirs`).
BRANCH_DIR_KEYS = {
    'rex': 'M2TW_BRANCH_REX_DIRS',
    'm2ex': 'M2TW_BRANCH_M2EX_DIRS',
}

#: Entry separator of the per-branch install target values.
BRANCH_DIR_SEPARATOR = ';'

BLOCK_BEGIN = '# >>> m2tw-build-manager managed block (configured in the GUI) >>>'
BLOCK_END = '# <<< m2tw-build-manager managed block <<<'

_FILE_HEADER = (
    '# m2tw-latest-build settings',
    '# ============================================================================',
    '# Sourced by launcher/m2tw-latest-build.  The M2TW Build Manager GUI keeps',
    '# its own values in the marked "managed block" at the end of this file and',
    '# leaves every other line untouched.  Keep it non-sensitive.',
    '# ============================================================================',
)

_KEY_RE = re.compile(r'^([A-Za-z_][A-Za-z0-9_]*)=(.*)$')
_SAFE_VALUE_RE = re.compile(r'^[A-Za-z0-9_@%+=:,./-]+$')
_TRUE_WORDS = frozenset(('1', 'yes', 'true', 'on'))


# ---------------------------------------------------------------------------
# parsing
# ---------------------------------------------------------------------------
def parse_env_text(text: str) -> tuple[dict[str, str], list[str], bool]:
    """Parse env-file text.

    Returns ``(values, warnings, managed_block_present)``.  ``values`` holds the
    active assignments in file order (later wins), with quotes removed, inline
    comments stripped and ``$HOME``/``~`` expanded so the GUI can display them.
    """
    values: dict[str, str] = {}
    warnings: list[str] = []
    block_present = False
    for line_number, raw in enumerate(text.splitlines(), start=1):
        stripped = raw.strip()
        if not stripped:
            continue
        if stripped == BLOCK_BEGIN:
            block_present = True
            continue
        if stripped == BLOCK_END or stripped.startswith('#'):
            continue
        candidate = stripped
        if candidate.startswith('export '):
            candidate = candidate[len('export '):].lstrip()
        match = _KEY_RE.match(candidate)
        if not match:
            warnings.append('line %d: unsupported shell syntax ignored: %s'
                            % (line_number, stripped[:80]))
            continue
        key, raw_value = match.group(1), match.group(2)
        try:
            value = expand_value(_unquote(_strip_inline_comment(raw_value)))
        except Exception:  # pragma: no cover - defensive
            value = raw_value.strip()
        values[key] = value
    return values, warnings, block_present


def _strip_inline_comment(raw: str) -> str:
    """Drop an unquoted ``#`` comment that starts a word, keep the value."""
    out: list[str] = []
    quote = ''
    index = 0
    while index < len(raw):
        char = raw[index]
        if quote:
            out.append(char)
            if char == quote:
                quote = ''
            elif char == '\\' and index + 1 < len(raw) and quote == '"':
                index += 1
                out.append(raw[index])
        elif char in ('"', "'"):
            quote = char
            out.append(char)
        elif char == '#' and (index == 0 or raw[index - 1].isspace()):
            break
        else:
            out.append(char)
        index += 1
    return ''.join(out).strip()


def _unquote(value: str) -> str:
    value = value.strip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in ('"', "'"):
        return value[1:-1]
    return value


def expand_value(value: str) -> str:
    """Expand ``$VAR``/``${VAR}`` and a leading ``~`` for display."""
    text = os.path.expandvars(str(value))
    if text.startswith('~'):
        text = os.path.expanduser(text)
    return text


def as_bool(value, default: bool = False) -> bool:
    if value is None or value == '':
        return default
    return str(value).strip().lower() in _TRUE_WORDS


def split_branches(value: str) -> list[str]:
    """Split ``2022,beta feature/x`` into a de-duplicated branch list."""
    branches: list[str] = []
    for item in re.split(r'[,\s]+', (value or '').strip()):
        if item and item not in branches:
            branches.append(item)
    return branches


def parse_test_list(value: str, allowed) -> list[str]:
    """Parse a headless-test list value into canonical-order valid entries.

    ``value`` is the env-file form: comma/space separated, case-insensitive
    (e.g. ``"rex m2ex"`` or ``"Battle, MENU"``).  Entries not in *allowed* are
    dropped (the launcher warns about them as well), duplicates collapse and
    the result follows the canonical *allowed* order, so the GUI always writes
    ``"rex m2ex"`` / ``"menu campaign battle"`` no matter how the user typed
    them.  An empty/unknown value parses to ``[]``.
    """
    order = [str(item) for item in allowed]
    valid = set(order)
    found: set[str] = set()
    for item in re.split(r'[,\s]+', str(value or '').strip().lower()):
        if item in valid:
            found.add(item)
    return [item for item in order if item in found]


def format_test_list(values, order) -> str:
    """Serialize selected *values* as a canonical space-separated list.

    Only entries in *order* are written, in *order* order; duplicates and
    unknown entries are dropped.  An empty selection formats to ``''``.
    """
    order = [str(item) for item in order]
    selected = {str(item).strip().lower() for item in (values or ())}
    return ' '.join(item for item in order if item in selected)


def parse_branch_dirs(text: str) -> dict[str, str]:
    """Parse ``BRANCH=DIR;BRANCH=DIR`` into a ``{branch: dir}`` mapping.

    Entries are split on :data:`BRANCH_DIR_SEPARATOR` and each entry on its
    **first** ``=`` only, so a directory may itself contain ``=``.  Whitespace
    around branches/dirs is trimmed; empty entries, entries without ``=`` and
    empty branches/dirs are ignored.  A duplicate branch keeps the last entry
    (the launcher's shell-style "later wins" order).

    Nothing is expanded (no ``~``/``$VAR``): callers decide whether to
    :func:`expand_value`.  Relative dirs are kept so the GUI can display and
    warn about them; the launcher ignores them at install time.
    """
    mapping: dict[str, str] = {}
    for entry in str(text or '').split(BRANCH_DIR_SEPARATOR):
        if '=' not in entry:
            continue
        branch, directory = entry.split('=', 1)
        branch = branch.strip()
        directory = directory.strip()
        if branch and directory:
            mapping[branch] = directory
    return mapping


def format_branch_dirs(mapping: dict[str, str]) -> str:
    """Serialize a ``{branch: dir}`` mapping to ``BRANCH=DIR;BRANCH=DIR``.

    The output is **stable**: entries are sorted by branch name and empty
    branch/dir pairs are skipped.  Entries the launcher format cannot
    represent are skipped too (a branch name containing ``;`` or ``=``, or a
    directory containing ``;``); the Games tab warns about them instead of
    writing a value that would be parsed back incorrectly.  A mapping with no
    usable entries formats to ``''`` (no branch targets).
    """
    source = mapping or {}
    entries: list[str] = []
    for key in sorted(source, key=lambda item: str(item)):
        branch = str(key or '').strip()
        directory = str(source.get(key) or '').strip()
        if not branch or not directory:
            continue
        if ';' in branch or '=' in branch or ';' in directory:
            continue
        entries.append('%s=%s' % (branch, directory))
    return BRANCH_DIR_SEPARATOR.join(entries)


# ---------------------------------------------------------------------------
# config object
# ---------------------------------------------------------------------------
class EnvConfig:
    """The launcher env file, with preserved raw text for safe rewriting."""

    def __init__(self, path, raw_text: str = '',
                 values: dict[str, str] | None = None,
                 warnings: list[str] | None = None,
                 block_present: bool = False):
        self.path = Path(path)
        self.raw_text = raw_text
        self.values = dict(values or {})
        self.warnings = list(warnings or [])
        self.block_present = block_present

    @classmethod
    def load(cls, path) -> 'EnvConfig':
        config = cls(path)
        config.reload()
        return config

    def reload(self) -> None:
        try:
            text = self.path.read_text(encoding='utf-8', errors='replace')
        except FileNotFoundError:
            text = ''
        except OSError as exc:
            text = ''
            self.warnings = ['cannot read %s: %s' % (self.path, exc)]
        self.raw_text = text
        self.values, parsed_warnings, self.block_present = parse_env_text(text)
        self.warnings = list(self.warnings) + parsed_warnings

    # -- reading ----------------------------------------------------------
    def get(self, key: str, default: str = '') -> str:
        """Active value, else *default* (does not fall back to DEFAULTS)."""
        return self.values.get(key, default)

    def value(self, key: str) -> str:
        """Effective GUI value: active file value, else built-in default."""
        return self.values.get(key, DEFAULTS.get(key, ''))

    def resolved(self, key: str) -> str:
        return expand_value(self.value(key))

    def get_int(self, key: str, default: int,
                minimum: int | None = None,
                maximum: int | None = None) -> int:
        try:
            number = int(str(self.resolved(key)).strip())
        except (TypeError, ValueError):
            number = default
        if minimum is not None:
            number = max(minimum, number)
        if maximum is not None:
            number = min(maximum, number)
        return number

    def get_bool(self, key: str, default: bool = False) -> bool:
        raw = self.values.get(key)
        if raw is None:
            return as_bool(DEFAULTS.get(key), default)
        return as_bool(raw, default)

    def has_active_line(self, key: str) -> bool:
        return key in self.values

    def managed_state(self) -> dict[str, str]:
        """Resolved values for every GUI-managed key (defaults applied)."""
        return {key: self.resolved(key) for key in MANAGED_KEYS}

    # -- writing ----------------------------------------------------------
    def save(self, managed_values: dict[str, str]) -> Path:
        """Rewrite the managed block with *managed_values*; return the path."""
        state: dict[str, str] = {}
        for key in MANAGED_KEYS:
            value = managed_values.get(key)
            if value is None:
                value = self.value(key)
            state[key] = expand_value(str(value)).replace('\r', ' ').replace('\n', ' ')
        text = self._compose(state)
        self._atomic_write(text)
        self.raw_text = text
        self.values, parsed_warnings, self.block_present = parse_env_text(text)
        self.warnings = list(parsed_warnings)
        return self.path

    def _compose(self, state: dict[str, str]) -> str:
        kept: list[str] = []
        lines = self.raw_text.splitlines()
        index = 0
        while index < len(lines):
            line = lines[index]
            if line.strip() == BLOCK_BEGIN:
                index += 1
                while index < len(lines) and lines[index].strip() != BLOCK_END:
                    index += 1
                if index < len(lines):
                    index += 1
                continue
            if line.strip() == BLOCK_END:  # stray end marker: drop it too
                index += 1
                continue
            kept.append(line)
            index += 1
        while kept and not kept[-1].strip():
            kept.pop()
        if not kept:
            kept = list(_FILE_HEADER)
        block = [
            BLOCK_BEGIN,
            '# Values below are written by the M2TW Build Manager GUI.',
            '# Lines above are user-owned and preserved by the GUI.',
        ]
        block.extend(_format_assignment(key, state[key]) for key in MANAGED_KEYS)
        block.append(BLOCK_END)
        return '\n'.join(kept + [''] + block) + '\n'

    def _atomic_write(self, text: str) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        mode = 0o600
        try:
            if self.path.exists():
                mode = stat.S_IMODE(self.path.stat().st_mode)
        except OSError:
            pass
        handle = tempfile.NamedTemporaryFile(
            mode='w', encoding='utf-8', dir=str(self.path.parent),
            prefix='.%s.tmp-' % self.path.name, delete=False)
        temp_path = handle.name
        try:
            with handle:
                handle.write(text)
            os.chmod(temp_path, mode)
            os.replace(temp_path, self.path)
        finally:
            try:
                if os.path.exists(temp_path):
                    os.unlink(temp_path)
            except OSError:
                pass


def _format_assignment(key: str, value: str) -> str:
    value = (value or '').replace('\r', ' ').replace('\n', ' ')
    if value == '':
        return '%s=' % key
    if _SAFE_VALUE_RE.match(value):
        return '%s=%s' % (key, value)
    return "%s='%s'" % (key, value.replace("'", "'\\''"))


def new_config(path) -> EnvConfig:
    """Create a fresh config object for *path* (not written until ``save``)."""
    return EnvConfig(path)
