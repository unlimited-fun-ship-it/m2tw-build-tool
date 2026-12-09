"""GitHub helpers for the M2TW Build Manager (v0.0016).

This module builds command lines and parses the *non-secret* text that ``gh``
and ``git`` print; the actual sign-in flow lives in
:mod:`gui.m2tw_build_manager.github_auth` and runs entirely inside the window
(no terminal emulator is ever launched, v0.0016).  Token values are dropped by
the parsers and are never displayed, copied or persisted.

Effective repository configuration (read-only, from the launcher settings env):

==================  ==========================================================
``M2TW_REPO_URL``   source repository, default ``https://github.com/<owner>/<game-repo>.git``
``M2TW_BRANCH``     branch, default ``2022`` (falls back to the first of
                    ``M2TW_BRANCHES``)
==================  ==========================================================

Command contract used by the GitHub tab (all argv lists, no shell, no tokens)::

    gh --version                          -> parse_gh_version()
    gh auth status                        -> parse_gh_auth_status()
    git config --get credential.https://github.com.helper
                                          -> parse_credential_helper()
    gh auth setup-git                     -> wires git to gh's credential helper
    git ls-remote --heads <url> refs/heads/<branch>
                                          -> classify_ls_remote_error(),
                                             parse_ls_remote_heads()

``gh auth status`` is parsed for its non-secret summary only.  Everything in
this module is pure: no subprocesses and no network.  The Qt tab in
:mod:`gui.m2tw_build_manager.window` runs the commands through
:mod:`gui.m2tw_build_manager.runner` with timeouts.
"""

from __future__ import annotations

import os
import re
import shlex
import shutil

DEFAULT_REPO_URL = 'https://github.com/<owner>/<game-repo>.git'
DEFAULT_SSH_URL = 'git@github.com:<owner>/<game-repo>.git'
DEFAULT_BRANCH = '2022'
DEFAULT_HOST = 'github.com'
GITHUB_CREDENTIAL_KEY = 'credential.https://github.com.helper'
GENERIC_CREDENTIAL_KEY = 'credential.helper'

# ---------------------------------------------------------------------------
# effective configuration (repository URL / branch)
# ---------------------------------------------------------------------------
def effective_repo_url(config_values: dict | None = None) -> str:
    """``M2TW_REPO_URL`` from the settings file, the exported env, or the default."""
    values = config_values or {}
    configured = str(values.get('M2TW_REPO_URL') or '').strip()
    if not configured:
        configured = os.environ.get('M2TW_REPO_URL', '').strip()
    return configured or DEFAULT_REPO_URL


def effective_branch(config_values: dict | None = None) -> str:
    """``M2TW_BRANCH`` (or the first ``M2TW_BRANCHES`` entry), default ``2022``."""
    values = config_values or {}
    configured = str(values.get('M2TW_BRANCH') or '').strip()
    if not configured:
        configured = os.environ.get('M2TW_BRANCH', '').strip()
    if not configured:
        branches = (str(values.get('M2TW_BRANCHES') or '').strip()
                    or os.environ.get('M2TW_BRANCHES', '').strip())
        configured = branches.split(',')[0].strip() if branches else ''
    return configured or DEFAULT_BRANCH


# ---------------------------------------------------------------------------
# pure parsers: gh version / auth status
# ---------------------------------------------------------------------------
_GH_VERSION_RE = re.compile(
    r'gh\s+version\s+v?(?P<version>\d+(?:\.\d+)+(?:[-+][0-9A-Za-z.]+)?)', re.I)
_GH_HOST_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9.-]*(?::\d+)?$')
_GH_LOGIN_RE = re.compile(
    r'Logged in to (?P<host>\S+) (?:account|as) (?P<account>\S+)'
    r'(?:\s+\((?P<method>[^)]*)\))?', re.I)
_GH_FAILED_RE = re.compile(r'Failed to log in to (?P<host>\S+)', re.I)
_GH_ACTIVE_RE = re.compile(r'Active account:\s*(?P<active>true|false)', re.I)
_GH_PROTOCOL_RE = re.compile(r'Git operations protocol:\s*(?P<protocol>\S+)', re.I)
_GH_SCOPES_RE = re.compile(r'Token scopes:\s*(?P<scopes>.*)$', re.I)


class GhAccount:
    """One account reported by ``gh auth status`` (never carries the token)."""

    def __init__(self, host: str = '', account: str = '', active: bool = False,
                 protocol: str = '', scopes=None, method: str = ''):
        self.host = str(host or '')
        self.account = str(account or '')
        self.active = bool(active)
        self.protocol = str(protocol or '')
        self.scopes = [str(item) for item in (scopes or [])]
        self.method = str(method or '')

    @property
    def display(self) -> str:
        text = '%s@%s' % (self.account, self.host) if self.host else self.account
        if self.active:
            text += ' (active)'
        return text

    def __repr__(self) -> str:  # pragma: no cover - debugging aid
        return '<GhAccount %s active=%s>' % (self.display, self.active)


class GhAuthStatus:
    """Parsed ``gh auth status`` text.

    Exposes ``accounts`` (list[:class:`GhAccount`]), ``hosts``, ``active``,
    ``host``, ``protocol`` and ``scopes`` for the active account.  Token lines
    are ignored during parsing.
    """

    def __init__(self, hosts=None, accounts=None, not_logged_in: bool = False):
        self.hosts = [str(item) for item in (hosts or [])]
        self.accounts = list(accounts or [])
        self.not_logged_in = bool(not_logged_in)

    # -- convenience ------------------------------------------------------
    @property
    def ok(self) -> bool:
        """True when at least one account is signed in."""
        return bool(self.accounts)

    @property
    def active(self) -> GhAccount | None:
        for account in self.accounts:
            if account.active:
                return account
        if len(self.accounts) == 1:
            return self.accounts[0]
        return None

    @property
    def host(self) -> str:
        active = self.active
        if active is not None and active.host:
            return active.host
        return self.hosts[0] if self.hosts else ''

    @property
    def protocol(self) -> str:
        active = self.active
        return active.protocol if active is not None else ''

    @property
    def scopes(self) -> list[str]:
        active = self.active
        return list(active.scopes) if active is not None else []

    def account_names(self) -> list[str]:
        return [account.account for account in self.accounts]

    def summary(self) -> str:
        """Human-readable, token-free sign-in summary for the tab label."""
        if not self.accounts:
            return 'Not signed in.'
        lines = ['Signed in to %s' % (self.host or DEFAULT_HOST)]
        active = self.active
        if active is not None:
            method = ' (%s)' % active.method if active.method else ''
            lines.append('Active account: %s%s' % (active.account, method))
            if active.protocol:
                lines.append('Git operations protocol: %s' % active.protocol)
            if active.scopes:
                lines.append('Token scopes: %s' % ', '.join(active.scopes))
            else:
                lines.append('Token scopes: (not reported)')
        others = [account.account for account in self.accounts
                  if account is not active]
        if others:
            lines.append('Other accounts: %s' % ', '.join(others))
        return '\n'.join(lines)

    def __repr__(self) -> str:  # pragma: no cover - debugging aid
        return '<GhAuthStatus accounts=%r not_logged_in=%s>' % (
            self.account_names(), self.not_logged_in)


def parse_gh_version(text: str) -> str | None:
    """``"gh version 2.45.0 (...)"`` -> ``"2.45.0"`` (None when unknown)."""
    match = _GH_VERSION_RE.search(text or '')
    return match.group('version') if match else None


def _parse_scopes(value: str) -> list[str]:
    value = (value or '').strip()
    if not value or value.strip("'\"").lower() == 'none':
        return []
    if value.startswith('[') and value.endswith(']'):
        value = value[1:-1]
    scopes: list[str] = []
    for part in value.split(','):
        cleaned = part.strip().strip("'\"")
        if cleaned:
            scopes.append(cleaned)
    return scopes


def parse_gh_auth_status(text: str) -> GhAuthStatus:
    """Parse the output of ``gh auth status`` (stdout and/or stderr combined).

    Handles both the current ``account`` wording and the older ``as`` wording,
    multiple hosts and multiple accounts per host, the ACTIVE marker,
    ``Git operations protocol`` and ``Token scopes``.  ``Token:`` lines are
    deliberately ignored so a token can never leak into a label or a test.
    """
    hosts: list[str] = []
    accounts: list[GhAccount] = []
    not_logged_in = False
    host = ''
    current: GhAccount | None = None

    for raw in (text or '').splitlines():
        stripped = raw.strip()
        if not stripped:
            continue
        if 'not logged in' in stripped.lower():
            not_logged_in = True
            continue
        login = _GH_LOGIN_RE.search(stripped)
        if login:
            host = login.group('host')
            if host not in hosts:
                hosts.append(host)
            current = GhAccount(host=host, account=login.group('account'),
                                method=login.group('method') or '')
            accounts.append(current)
            continue
        if _GH_FAILED_RE.search(stripped):
            current = None
            continue
        if ' ' not in stripped and _GH_HOST_RE.match(stripped):
            host = stripped
            current = None
            if host not in hosts:
                hosts.append(host)
            continue
        if current is None:
            continue
        active_match = _GH_ACTIVE_RE.search(stripped)
        if active_match:
            current.active = active_match.group('active').lower() == 'true'
            continue
        protocol_match = _GH_PROTOCOL_RE.search(stripped)
        if protocol_match:
            current.protocol = protocol_match.group('protocol')
            continue
        scopes_match = _GH_SCOPES_RE.search(stripped)
        if scopes_match:
            current.scopes = _parse_scopes(scopes_match.group('scopes'))
            continue
        # Any remaining line (e.g. the raw credential line) is ignored on
        # purpose: token material never reaches a label, log or test.
    return GhAuthStatus(hosts=hosts, accounts=accounts,
                        not_logged_in=not_logged_in)


# ---------------------------------------------------------------------------
# git credential helper parsing
# ---------------------------------------------------------------------------
_GH_HELPER_RE = re.compile(r'(?:^|[/\s])gh\s+auth\s+git-credential(?:\s|$)')


def _looks_like_gh_helper(value: str) -> bool:
    cleaned = str(value or '').strip().strip('"')
    if cleaned.startswith('!'):
        cleaned = cleaned[1:].strip()
    if not cleaned:
        return False
    if _GH_HELPER_RE.search(cleaned):
        return True
    return cleaned in ('gh auth git-credential', 'gh-auth-git-credential')


class GitCredentialHelper:
    """Parsed ``git config --get credential.https://github.com.helper`` output."""

    def __init__(self, values=None):
        self.values = [str(item).strip() for item in (values or [])
                       if str(item).strip()]

    @property
    def value(self) -> str:
        return self.values[0] if self.values else ''

    @property
    def is_set(self) -> bool:
        return bool(self.values)

    @property
    def is_gh(self) -> bool:
        return any(_looks_like_gh_helper(value) for value in self.values)

    def display(self) -> str:
        if not self.values:
            return ('not configured (git will ask for credentials; sign-in '
                    'with gh and run "gh auth setup-git")')
        if self.is_gh:
            return 'wired to gh (%s)' % self.value
        return 'configured: %s (not the gh credential helper)' % self.value

    def __repr__(self) -> str:  # pragma: no cover - debugging aid
        return '<GitCredentialHelper values=%r is_gh=%s>' % (
            self.values, self.is_gh)


def parse_credential_helper(text: str) -> GitCredentialHelper:
    """Parse one or more helper values (empty output = not configured)."""
    return GitCredentialHelper([line for line in (text or '').splitlines()])


# ---------------------------------------------------------------------------
# repository access (git ls-remote)
# ---------------------------------------------------------------------------
_HEX_RE = re.compile(r'^[0-9a-fA-F]{7,64}$')

_AUTH_ERROR_HINTS = (
    'could not read username',
    'could not read password',
    'terminal prompts disabled',
    'authentication failed',
    'no credential',
    'not logged in',
    'invalid username or password',
    'password authentication was removed',
)
_ACCESS_ERROR_HINTS = (
    'repository not found',
    'permission to',
    'denied to',
    'error: 403',
    'returned error: 403',
    '403 forbidden',
    'not authorized',
    'could not read from remote repository',
)
_NETWORK_ERROR_HINTS = (
    'could not resolve host',
    'failed to connect',
    'could not connect',
    'connection timed out',
    'connection refused',
    'network is unreachable',
    'no route to host',
    'temporary failure in name resolution',
    'operation timed out',
    'proxy',
    'ssl',
)


def _matches(lowered: str, needles) -> bool:
    return any(needle in lowered for needle in needles)


def classify_ls_remote_error(stderr: str, repo_url: str = '',
                             branch: str = '') -> tuple[str, str, list[str]]:
    """Classify a failed ``git ls-remote`` into a friendly, command-bearing hint.

    Returns ``(category, message, hints)`` where category is ``'ok'`` (no error
    text), ``'auth-missing'``, ``'access-denied'``, ``'network'`` or
    ``'unknown'``; ``hints`` is a list of exact commands to run in a terminal.
    """
    text = (stderr or '').strip()
    if not text:
        return 'ok', 'Repository access OK.', []
    lowered = text.lower()
    url = (repo_url or DEFAULT_REPO_URL).strip() or DEFAULT_REPO_URL
    branch = (branch or DEFAULT_BRANCH).strip() or DEFAULT_BRANCH
    slug = repo_slug(url)
    ls_remote = 'git ls-remote --heads %s refs/heads/%s' % (url, branch)

    if _matches(lowered, _AUTH_ERROR_HINTS):
        return (
            'auth-missing',
            'Git has no GitHub credentials for this remote yet (or they are '
            'not being used). Sign in with the GitHub CLI, then try again.',
            [
                shlex.join(login_command()),
                'gh auth setup-git',
                'gh auth status',
            ],
        )
    if _matches(lowered, _ACCESS_ERROR_HINTS):
        return (
            'access-denied',
            'Signed in, but this account has no access to %s (private '
            'repository?) or the wrong account is active. Check the active '
            'account and retry.' % slug,
            [
                'gh auth status',
                'gh auth switch',
                'gh api repos/%s' % slug,
                ls_remote,
            ],
        )
    if _matches(lowered, _NETWORK_ERROR_HINTS):
        return (
            'network',
            'Could not reach %s. Check the network connection (or proxy) and '
            'try again.' % url,
            [
                ls_remote,
                'gh api rate_limit',
            ],
        )
    return (
        'unknown',
        'Repository access failed for an unexpected reason; the raw error is '
        'shown below.',
        [ls_remote],
    )


def parse_ls_remote_heads(text: str) -> list[tuple[str, str]]:
    """Parse ``git ls-remote --heads`` output into ``(commit, ref)`` pairs."""
    heads: list[tuple[str, str]] = []
    for line in (text or '').splitlines():
        parts = line.split('\t', 1)
        if len(parts) != 2:
            parts = line.split()
        if len(parts) < 2:
            continue
        commit, ref = parts[0].strip(), parts[1].strip()
        if _HEX_RE.match(commit) and ref:
            heads.append((commit, ref))
    return heads


def find_branch_head(heads, branch: str = DEFAULT_BRANCH):
    """``(commit, ref)`` for ``refs/heads/<branch>``, or None."""
    wanted = 'refs/heads/%s' % ((branch or DEFAULT_BRANCH).strip()
                                or DEFAULT_BRANCH)
    for commit, ref in heads or ():
        if ref == wanted:
            return commit, ref
    return None


# ---------------------------------------------------------------------------
# command builders (pure; the tab runs these through runner)
# ---------------------------------------------------------------------------
def login_command() -> list[str]:
    """The interactive sign-in command (never carries a token)."""
    return ['gh', 'auth', 'login', '--hostname', DEFAULT_HOST,
            '--git-protocol', 'https']


def setup_git_command() -> list[str]:
    """Wire git's HTTPS credential handling to the gh credential helper."""
    return ['gh', 'auth', 'setup-git']


class GitHubCommands:
    """argv builders for the GitHub tab; no subprocess is started here."""

    def __init__(self, repo_url: str = '', branch: str = '',
                 gh: str = 'gh', git: str = 'git'):
        self.repo_url = (str(repo_url).strip() or DEFAULT_REPO_URL)
        self.branch = (str(branch).strip() or DEFAULT_BRANCH)
        self.gh = str(gh or 'gh')
        self.git = str(git or 'git')

    @classmethod
    def from_config(cls, config_values: dict | None = None) -> 'GitHubCommands':
        return cls(effective_repo_url(config_values),
                   effective_branch(config_values))

    def gh_version_argv(self) -> list[str]:
        return [self.gh, '--version']

    def auth_status_argv(self) -> list[str]:
        # Only the non-secret summary is used; no token-printing flag is added.
        return [self.gh, 'auth', 'status']

    def credential_helper_argv(self) -> list[str]:
        return [self.git, 'config', '--get', GITHUB_CREDENTIAL_KEY]

    def generic_credential_helper_argv(self) -> list[str]:
        return [self.git, 'config', '--get', GENERIC_CREDENTIAL_KEY]

    def setup_git_argv(self) -> list[str]:
        return [self.gh, 'auth', 'setup-git']

    def ls_remote_argv(self) -> list[str]:
        return [self.git, 'ls-remote', '--heads', self.repo_url,
                'refs/heads/%s' % self.branch]

    @staticmethod
    def ls_remote_env() -> dict[str, str]:
        """Environment for ``git ls-remote``: never prompt interactively."""
        return {'GIT_TERMINAL_PROMPT': '0'}

    def check_command_text(self) -> str:
        return shlex.join(self.ls_remote_argv())


def repo_slug(repo_url: str = '') -> str:
    """``"<owner>/<game-repo>"`` for the configured remote (fallback default)."""
    url = (repo_url or DEFAULT_REPO_URL).strip() or DEFAULT_REPO_URL
    match = re.search(r'[:/]([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$',
                      url)
    if match:
        return '%s/%s' % (match.group(1), match.group(2))
    return '<owner>/<game-repo>'


def ssh_url(repo_url: str = '') -> str:
    """SSH equivalent of an HTTPS remote (used in the manual steps)."""
    url = (repo_url or DEFAULT_REPO_URL).strip() or DEFAULT_REPO_URL
    match = re.match(r'^https?://(?P<host>[^/]+)/(?P<path>[^/]+/[^/]+?)(?:\.git)?/?$',
                     url)
    if match:
        return 'git@%s:%s.git' % (match.group('host'), match.group('path'))
    if url.startswith('git@'):
        return url
    return DEFAULT_SSH_URL


# ---------------------------------------------------------------------------
# gh availability
# ---------------------------------------------------------------------------
def find_gh() -> str:
    """Path of the ``gh`` CLI, or an empty string when it is not installed."""
    return shutil.which('gh') or ''


# ---------------------------------------------------------------------------
# user-facing texts
# ---------------------------------------------------------------------------
def login_command_text() -> str:
    return shlex.join(login_command())


def setup_git_command_text() -> str:
    return shlex.join(setup_git_command())


def gh_install_hint() -> str:
    """Installation instructions for the missing ``gh`` CLI."""
    return '\n'.join([
        'The GitHub CLI (gh) is not installed. The Build Manager needs it to',
        'keep the GitHub token in your system credential store.',
        'Install it from the Dependencies tab, or manually:',
        '  Debian/Ubuntu:   sudo apt install gh',
        '  Arch/Manjaro:    sudo pacman -S github-cli',
        '  Other systems:   https://cli.github.com',
        '',
        'Then sign in:',
        '  %s' % login_command_text(),
    ])


def manual_steps_text(repo_url: str = '', branch: str = '') -> str:
    """Copyable instructions: GUI-first, CLI/SSH alternatives clearly secondary."""
    url = (repo_url or DEFAULT_REPO_URL).strip() or DEFAULT_REPO_URL
    branch = (branch or DEFAULT_BRANCH).strip() or DEFAULT_BRANCH
    return '\n'.join([
        'Signing in to GitHub (no terminal needed)',
        '=========================================',
        '',
        '1. Open the Build Manager and select the GitHub tab.',
        '2. Press "Sign in to GitHub...".',
        '3. Paste a personal access token with the "repo" scope (use the',
        '   "Create token on GitHub" button), or use browser sign-in when the',
        '   tool owner has configured M2TW_GITHUB_CLIENT_ID.',
        '4. The window validates the token, then hands it to the GitHub CLI',
        '   (gh) on stdin; gh keeps it in your system credential store. The',
        '   Build Manager never stores, displays or logs the token.',
        '',
        'Optional command-line alternative (for CLI users only, not needed by',
        'the GUI):',
        '     %s' % login_command_text(),
        '     %s' % setup_git_command_text(),
        '     gh auth status',
        '',
        'Check read access to the repository (the GUI has a button for this):',
        '     git ls-remote --heads %s refs/heads/%s' % (url, branch),
        '',
        'SSH alternative (no gh credential helper needed):',
        '     export M2TW_REPO_URL=%s' % ssh_url(url),
        '     (add an SSH key to GitHub, then restart the Build Manager)',
    ])
