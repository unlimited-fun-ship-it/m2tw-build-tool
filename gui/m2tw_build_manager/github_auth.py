"""GitHub authentication for the Build Manager (v0.0016) — GUI-only flows.

No terminal emulator is ever launched and the user never has to type a ``gh``
command.  Two sign-in methods are handled by the in-window dialog:

1. **Personal access token** (always available): pasted into a password field,
   validated against the GitHub API and then handed to the GitHub CLI on
   **stdin** so it lands in the system credential store.
2. **Browser device flow** (when ``M2TW_GITHUB_CLIENT_ID`` is configured): the
   OAuth device authorization grant (``/login/device/code`` +
   ``/login/oauth/access_token``, no client secret) is started, the dialog
   shows the user code and opens ``github.com/login/device`` in the browser,
   then polls in the background and stores the resulting token via ``gh``.

Security contract
-----------------
The token exists only in memory.  It is **never** placed in argv, the
environment, logs, status text, the clipboard, files or exception messages.
:func:`store_token_with_gh` writes it to the ``gh`` child process's stdin only
(:func:`runner.run_capture` ``stdin_text=``).  :func:`redact_secret` is a
defensive helper for any text that may contain it.

Configuration (read-only, tests override the endpoints)
-------------------------------------------------------
=====================  ==========================================================
``M2TW_GITHUB_API_URL``    API base, default ``https://api.github.com``
``M2TW_GITHUB_OAUTH_URL``  OAuth/browser base, default ``https://github.com``
``M2TW_GITHUB_CLIENT_ID``  public OAuth App client id enabling browser sign-in
``M2TW_GH_CMD``            gh executable override (tests use a fake gh)
=====================  ==========================================================

Implementation: standard library only (``urllib``), no new dependencies.  The
module is import-safe and inert: no network or subprocess happens at import or
construction time.
"""

from __future__ import annotations

import json
import os
import shutil
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

from . import github

DEFAULT_API_URL = 'https://api.github.com'
DEFAULT_OAUTH_URL = 'https://github.com'
DEFAULT_REPO_SLUG = '<owner>/<game-repo>'
USER_AGENT = 'M2TW-Build-Manager (REX/M2EX build tool)'
HTTP_TIMEOUT = 15.0
TOKEN_SCOPE = 'repo'
REDACTED = '[REDACTED]'
#: GUI path for creating a classic token with the repo scope.
TOKEN_DESCRIPTION = 'M2TW Build Tool'

_API_KINDS = (
    'invalid-token',
    'forbidden',
    'not-found',
    'network',
    'bad-client',
    'malformed',
    'http',
)

_MESSAGES = {
    'invalid-token': (
        'GitHub rejected the token (401): it is invalid or has expired. '
        'Create a new token and try again.'),
    'forbidden': (
        'GitHub refused the request (403): the token may be missing the '
        '"repo" scope, or the API rate limit was reached. Create a token with '
        'the "repo" scope and try again.'),
    'not-found': (
        'GitHub returned 404: the account has no access to the private '
        'repository ' + DEFAULT_REPO_SLUG + '.'),
    'network': (
        'Could not reach GitHub. Check the network or proxy connection and '
        'try again.'),
    'bad-client': (
        'Browser sign-in is not configured correctly: GitHub rejected the '
        'OAuth client id. Ask the tool owner to check M2TW_GITHUB_CLIENT_ID.'),
    'malformed': (
        'GitHub returned a response the tool could not read. Try again.'),
    'http': 'GitHub returned an unexpected response. Try again.',
    'gh-missing': (
        'The GitHub CLI (gh) is not installed. It is needed to keep the token '
        'in your system credential store — install it from the Dependencies '
        'tab, then try again.'),
    'store-failed': (
        'The GitHub CLI rejected the token. Create a fresh token and try '
        'again.'),
    'setup-git': (
        'The token was stored, but wiring git to the gh credential helper '
        'failed. Press "Sign in" again, and check the credential helper block '
        'on the GitHub tab.'),
    'verify': (
        'The token was stored but gh could not verify the sign-in. Try again; '
        'if it persists, check `gh auth status` from the launcher\'s '
        'troubleshooting section.'),
}


def describe_api_error(kind: str) -> str:
    """Token-free, user-facing message for an API/store failure kind."""
    return _MESSAGES.get(str(kind or ''), _MESSAGES['http'])


def redact_secret(text, token) -> str:
    """Return *text* with every occurrence of *token* replaced by ``[REDACTED]``.

    Defensive only: the code never puts the token in text, but prompts from a
    remote service or an unexpected traceback must not leak it either.
    """
    text = str(text if text is not None else '')
    token = str(token or '').strip()
    if token:
        text = text.replace(token, REDACTED)
    return text


def _parse_scopes(value) -> list[str]:
    scopes: list[str] = []
    for part in str(value or '').split(','):
        cleaned = part.strip()
        if cleaned:
            scopes.append(cleaned)
    return scopes


# ---------------------------------------------------------------------------
# result objects
# ---------------------------------------------------------------------------
class TokenValidation:
    """Outcome of :meth:`GitHubApi.validate_token` (never carries the token)."""

    def __init__(self, ok: bool = False, login: str = '', scopes=None,
                 repo_access: bool = False, kind: str = '', message: str = ''):
        self.ok = bool(ok)
        self.login = str(login or '')
        self.scopes = [str(item) for item in (scopes or [])]
        self.repo_access = bool(repo_access)
        self.kind = str(kind or '')
        self.message = str(message or '')

    @property
    def display(self) -> str:
        if self.ok:
            access = 'with repository access' if self.repo_access else (
                'but no repository access')
            return '%s (%s)' % (self.login or 'GitHub account', access)
        return self.message

    def __repr__(self) -> str:  # pragma: no cover - debugging aid
        return '<TokenValidation ok=%s login=%r repo_access=%s kind=%r>' % (
            self.ok, self.login, self.repo_access, self.kind)


class DeviceCode:
    """A started device-flow session (the device code is not a user secret)."""

    def __init__(self, ok: bool = False, device_code: str = '',
                 user_code: str = '', verification_uri: str = '',
                 expires_in: int = 900, interval: int = 5,
                 kind: str = '', message: str = ''):
        self.ok = bool(ok)
        self.device_code = str(device_code or '')
        self.user_code = str(user_code or '')
        self.verification_uri = str(verification_uri or '')
        self.expires_in = int(expires_in or 900)
        self.interval = int(interval or 5)
        self.kind = str(kind or '')
        self.message = str(message or '')

    def __repr__(self) -> str:  # pragma: no cover - debugging aid
        return '<DeviceCode ok=%s user_code=%r kind=%r>' % (
            self.ok, self.user_code, self.kind)


class DevicePoll:
    """One device-flow poll: ``success``/``pending``/``slow_down``/``expired``/
    ``denied``/``error``.  ``token`` is only set for ``success`` and is never
    included in any message/repr."""

    def __init__(self, status: str = 'error', token: str = '',
                 interval: int | None = None, message: str = ''):
        self.status = str(status or 'error')
        self._token = str(token or '')
        self.interval = interval
        self.message = str(message or '')

    @property
    def token(self) -> str:
        return self._token

    @property
    def ok(self) -> bool:
        return self.status == 'success'

    def __repr__(self) -> str:  # pragma: no cover - debugging aid
        return '<DevicePoll status=%r>' % self.status


class GhTokenStoreResult:
    """Outcome of handing the token to the GitHub CLI credential store."""

    def __init__(self, ok: bool = False, account: str = '',
                 established_helper: bool = False, kind: str = '',
                 message: str = ''):
        self.ok = bool(ok)
        self.account = str(account or '')
        self.established_helper = bool(established_helper)
        self.kind = str(kind or '')
        self.message = str(message or '')

    def __repr__(self) -> str:  # pragma: no cover - debugging aid
        return '<GhTokenStoreResult ok=%s account=%r kind=%r>' % (
            self.ok, self.account, self.kind)


# ---------------------------------------------------------------------------
# HTTP client
# ---------------------------------------------------------------------------
class GitHubApiError(Exception):
    """Internal transport failure; ``message`` never contains the token."""

    def __init__(self, kind: str, message: str = ''):
        super().__init__(message or kind)
        self.kind = kind if kind in _API_KINDS or kind else 'http'
        self.message = message or describe_api_error(self.kind)


def _endpoint_from_env(name: str, default: str) -> str:
    value = os.environ.get(name, '').strip()
    return (value or default).rstrip('/')


class GitHubApi:
    """Small GitHub REST/OAuth client used by the sign-in dialog.

    All endpoints are injectable through the environment (``M2TW_GITHUB_API_URL``
    / ``M2TW_GITHUB_OAUTH_URL``) so tests can point at a local mock server.
    Construction performs no I/O.
    """

    def __init__(self, api_url: str = '', oauth_url: str = '',
                 timeout: float | None = None,
                 repo_slug: str = DEFAULT_REPO_SLUG):
        self.api_url = ((api_url or _endpoint_from_env(
            'M2TW_GITHUB_API_URL', DEFAULT_API_URL))).rstrip('/')
        self.oauth_url = ((oauth_url or _endpoint_from_env(
            'M2TW_GITHUB_OAUTH_URL', DEFAULT_OAUTH_URL))).rstrip('/')
        self.timeout = float(timeout if timeout is not None else HTTP_TIMEOUT)
        self.repo_slug = str(repo_slug or DEFAULT_REPO_SLUG)

    # -- URLs shown to the user -------------------------------------------
    def token_creation_url(self) -> str:
        return ('%s/settings/tokens/new?scopes=%s&description=%s'
                % (self.oauth_url, TOKEN_SCOPE,
                   urllib.parse.quote(TOKEN_DESCRIPTION)))

    def device_login_url(self) -> str:
        return '%s/login/device' % self.oauth_url

    # -- transport --------------------------------------------------------
    def _request_json(self, url: str, token: str | None = None,
                      payload=None):
        """Return ``(json_payload, response_headers)`` or raise GitHubApiError.

        The token (when given) is sent in the ``Authorization`` header only —
        never in the URL, query string or path.
        """
        data = None
        headers = {
            'User-Agent': USER_AGENT,
            'Accept': 'application/json',
        }
        if payload is not None:
            data = json.dumps(payload).encode('utf-8')
            headers['Content-Type'] = 'application/json'
        if token:
            headers['Authorization'] = 'Bearer %s' % token
        request = urllib.request.Request(
            url, data=data, headers=headers,
            method='POST' if data is not None else 'GET')
        try:
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                body = response.read(1024 * 1024)
                response_headers = response.headers
        except urllib.error.HTTPError as exc:
            status = int(getattr(exc, 'code', 0) or 0)
            kind = {401: 'invalid-token', 403: 'forbidden',
                    404: 'not-found'}.get(status, 'http')
            raise GitHubApiError(kind, describe_api_error(kind)) from None
        except (urllib.error.URLError, TimeoutError, OSError):
            raise GitHubApiError('network',
                                 describe_api_error('network')) from None
        try:
            decoded = json.loads(body.decode('utf-8', 'replace'))
        except ValueError:
            raise GitHubApiError('malformed',
                                 describe_api_error('malformed')) from None
        return decoded, response_headers

    # -- personal access token -------------------------------------------
    def validate_token(self, token: str) -> TokenValidation:
        """Check a token, its scopes and read access to the configured repo.

        Uses ``GET /user`` then ``GET /repos/<owner>/<repo>``.  Never puts the
        token into a message or exception.
        """
        token = (token or '').strip()
        if not token:
            return TokenValidation(False, kind='invalid-token',
                                   message=describe_api_error('invalid-token'))
        try:
            user_payload, user_headers = self._request_json(
                self.api_url + '/user', token=token)
        except GitHubApiError as exc:
            return TokenValidation(False, kind=exc.kind,
                                   message=describe_api_error(exc.kind))
        login = ''
        if isinstance(user_payload, dict):
            login = str(user_payload.get('login') or '')
        scopes = _parse_scopes(
            user_headers.get('X-OAuth-Scopes') if user_headers else '')
        try:
            self._request_json(
                self.api_url + '/repos/' + self.repo_slug, token=token)
        except GitHubApiError as exc:
            if exc.kind == 'not-found':
                return TokenValidation(
                    True, login=login, scopes=scopes, repo_access=False,
                    kind='no-access',
                    message=(
                        'Signed in as %s, but that account has no read access '
                        'to %s (GitHub reports "Repository not found" for '
                        'private repositories). Sign in with an account or '
                        'token that has access.'
                        % (login or 'this account', self.repo_slug)))
            return TokenValidation(False, login=login, scopes=scopes,
                                   kind=exc.kind,
                                   message=describe_api_error(exc.kind))
        return TokenValidation(
            True, login=login, scopes=scopes, repo_access=True,
            message='Signed in as %s with access to %s.'
                    % (login or 'your GitHub account', self.repo_slug))

    # -- OAuth device flow (browser sign-in, no client secret) -----------
    def start_device_flow(self, client_id: str,
                          scope: str = TOKEN_SCOPE) -> DeviceCode:
        """POST /login/device/code and return the user-facing sign-in code."""
        client_id = (client_id or '').strip()
        if not client_id:
            return DeviceCode(False, kind='bad-client',
                              message=describe_api_error('bad-client'))
        try:
            payload, _headers = self._request_json(
                self.oauth_url + '/login/device/code',
                payload={'client_id': client_id,
                         'scope': scope or TOKEN_SCOPE})
        except GitHubApiError as exc:
            kind = exc.kind
            if kind in ('not-found', 'http', 'forbidden'):
                kind = 'bad-client'
            return DeviceCode(False, kind=kind,
                              message=describe_api_error(kind))
        if not isinstance(payload, dict):
            return DeviceCode(False, kind='malformed',
                              message=describe_api_error('malformed'))
        device_code = str(payload.get('device_code') or '')
        user_code = str(payload.get('user_code') or '')
        if not device_code or not user_code:
            return DeviceCode(False, kind='malformed',
                              message=describe_api_error('malformed'))
        verification_uri = str(payload.get('verification_uri') or '') \
            or self.device_login_url()
        try:
            expires_in = max(60, int(payload.get('expires_in') or 900))
        except (TypeError, ValueError):
            expires_in = 900
        try:
            interval = max(5, int(payload.get('interval') or 5))
        except (TypeError, ValueError):
            interval = 5
        return DeviceCode(True, device_code=device_code, user_code=user_code,
                          verification_uri=verification_uri,
                          expires_in=expires_in, interval=interval)

    def poll_device_flow(self, client_id: str,
                         device_code: str) -> DevicePoll:
        """Poll /login/oauth/access_token once and classify the response."""
        client_id = (client_id or '').strip()
        device_code = (device_code or '').strip()
        if not client_id or not device_code:
            return DevicePoll('error', message=(
                'The sign-in session is incomplete. Start the browser sign-in '
                'again.'))
        try:
            payload, _headers = self._request_json(
                self.oauth_url + '/login/oauth/access_token',
                payload={
                    'client_id': client_id,
                    'device_code': device_code,
                    'grant_type':
                        'urn:ietf:params:oauth:grant-type:device_code',
                })
        except GitHubApiError as exc:
            return DevicePoll('error', message=describe_api_error(exc.kind))
        if not isinstance(payload, dict):
            return DevicePoll('error', message=describe_api_error('malformed'))
        error = str(payload.get('error') or '').strip()
        if not error and payload.get('access_token'):
            return DevicePoll('success', token=str(payload.get('access_token')),
                              message='Signed in via the browser.')
        if error == 'authorization_pending':
            return DevicePoll('pending')
        if error == 'slow_down':
            return DevicePoll('slow_down')
        if error == 'expired_token':
            return DevicePoll('expired', message=(
                'The sign-in code expired. Start the browser sign-in again.'))
        if error == 'access_denied':
            return DevicePoll('denied', message=(
                'The browser sign-in was denied. Start it again if this was '
                'unintended.'))
        description = str(payload.get('error_description') or error
                          or 'unknown error').strip()
        return DevicePoll('error', message=(
            'GitHub reported: %s' % description[:200]))


# ---------------------------------------------------------------------------
# configuration helpers (read-only, never secret)
# ---------------------------------------------------------------------------
def client_id_from_config(config_values: dict | None = None) -> str:
    """``M2TW_GITHUB_CLIENT_ID`` from the settings file or the exported env."""
    values = config_values or {}
    for candidate in (values.get('M2TW_GITHUB_CLIENT_ID'),
                      os.environ.get('M2TW_GITHUB_CLIENT_ID')):
        value = str(candidate or '').strip()
        if value:
            return value
    return ''


def gh_command_from_env() -> str:
    """``M2TW_GH_CMD`` from the exported environment, empty when unset."""
    return os.environ.get('M2TW_GH_CMD', '').strip()


def gh_command_from_config(config_values: dict | None = None) -> str:
    """``M2TW_GH_CMD`` from the settings file or the exported env ('' if unset)."""
    values = config_values or {}
    for candidate in (values.get('M2TW_GH_CMD'),
                      os.environ.get('M2TW_GH_CMD')):
        value = str(candidate or '').strip()
        if value:
            return value
    return ''


def resolve_gh_command(gh: str | None = None) -> str:
    """Absolute path of the gh CLI, or ``''`` when it is not available."""
    candidate = str(gh).strip() if gh is not None else gh_command_from_env()
    if not candidate:
        candidate = 'gh'
    found = shutil.which(candidate)
    if found:
        return found
    path = Path(candidate).expanduser()
    try:
        if path.is_file() and os.access(path, os.X_OK):
            return str(path)
    except OSError:  # pragma: no cover - defensive
        return ''
    return ''


def gh_missing_message() -> str:
    return describe_api_error('gh-missing')


# ---------------------------------------------------------------------------
# token store via the GitHub CLI (stdin only)
# ---------------------------------------------------------------------------
def login_with_token_argv(gh: str = 'gh') -> list[str]:
    """``gh auth login --with-token`` reads the token from stdin only."""
    return [str(gh), 'auth', 'login', '--hostname', 'github.com',
            '--git-protocol', 'https', '--with-token']


def setup_git_argv(gh: str = 'gh') -> list[str]:
    return [str(gh), 'auth', 'setup-git']


def auth_status_argv(gh: str = 'gh') -> list[str]:
    return [str(gh), 'auth', 'status']


def credential_helper_argv(git: str = 'git') -> list[str]:
    return [str(git), 'config', '--get', github.GITHUB_CREDENTIAL_KEY]


def store_token_with_gh(token, runner, gh: str | None = None,
                        timeout: float = 60.0) -> GhTokenStoreResult:
    """Hand a validated token to ``gh`` on stdin, then wire git and verify.

    Synchronous by design (call it off the GUI thread, e.g. via
    :class:`runner.AsyncTask`).  The token is only ever passed as
    ``run_capture(..., stdin_text=token)``; it is never in argv, the
    environment, log/status text or the returned object's message.
    """
    token = str(token or '').strip()
    command = resolve_gh_command(gh)
    if not command:
        return GhTokenStoreResult(False, kind='gh-missing',
                                  message=gh_missing_message())
    if not token:
        return GhTokenStoreResult(False, kind='invalid-token',
                                  message=describe_api_error('invalid-token'))
    try:
        login = runner.run_capture(login_with_token_argv(command),
                                   stdin_text=token, timeout=timeout)
        if not login.ok:
            detail = redact_secret(
                (login.stderr or login.stdout or login.error or '').strip(),
                token)
            message = describe_api_error('store-failed')
            if detail:
                message = '%s (%s)' % (message, detail[-300:])
            return GhTokenStoreResult(False, kind='store-failed',
                                      message=message)
        established_helper = False
        helper = runner.run_capture(credential_helper_argv(), timeout=10.0)
        helper_text = redact_secret(
            (helper.stdout or '') + '\n' + (helper.stderr or ''), token)
        if not github.parse_credential_helper(helper_text).is_gh:
            setup = runner.run_capture(setup_git_argv(command),
                                       timeout=timeout)
            if not setup.ok:
                return GhTokenStoreResult(False, kind='setup-git',
                                          message=describe_api_error('setup-git'))
            established_helper = True
        status = runner.run_capture(auth_status_argv(command), timeout=15.0)
        status_text = redact_secret(
            (status.stdout or '') + '\n' + (status.stderr or ''), token)
        auth = github.parse_gh_auth_status(status_text)
        if not auth.ok:
            return GhTokenStoreResult(False, kind='verify',
                                      message=describe_api_error('verify'))
        account = auth.active.account if auth.active is not None else ''
        return GhTokenStoreResult(
            True, account=account, established_helper=established_helper,
            message=('Signed in as %s and wired git to the gh credential '
                     'helper.' % (account or 'your GitHub account'))
            if established_helper else
            'Signed in as %s.' % (account or 'your GitHub account'))
    finally:
        # Python strings are immutable: drop the function's reference as early
        # as possible; the caller clears its own reference after this returns.
        token = ''
