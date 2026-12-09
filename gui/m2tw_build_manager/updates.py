"""GitHub release update checker for the M2TW Build Manager.

Standard library only (``urllib``), no new dependencies.  The checker is
on-demand: the About tab exposes a button and a one-time automatic check when
the tab is first shown; nothing else makes network requests.

The public repository is ``unlimited-fun-ship-it/m2tw-build-tool`` and its
latest GitHub release tag is compared with ``<repo>/VERSION``.
"""
from __future__ import annotations

import json
import re
import urllib.error
import urllib.request

TOOL_REPO = 'unlimited-fun-ship-it/m2tw-build-tool'
RELEASES_LATEST_URL = 'https://api.github.com/repos/%s/releases/latest' % TOOL_REPO
RELEASES_PAGE_URL = 'https://github.com/%s/releases/latest' % TOOL_REPO

_VERSION_RE = re.compile(r'(\d+)')


def parse_version(text: str) -> tuple[int, int, int]:
    """``v0.0025`` / ``0.24.1-rc1`` -> comparable ``(0, 25, 0)`` tuple."""
    numbers = [int(part) for part in _VERSION_RE.findall(text or '')][:3]
    while len(numbers) < 3:
        numbers.append(0)
    return numbers[0], numbers[1], numbers[2]


def is_newer(latest: str, current: str) -> bool:
    return parse_version(latest) > parse_version(current)


class UpdateResult:
    """Result of a check; truthy ``ok`` means the request completed."""

    def __init__(self, current: str, latest: str = '', url: str = '',
                 error: str = '') -> None:
        self.current = current
        self.latest = latest
        self.url = url or RELEASES_PAGE_URL
        self.error = error
        self.ok = not error

    @property
    def newer(self) -> bool:
        return self.ok and bool(self.latest) and is_newer(self.latest, self.current)

    def message(self) -> str:
        if not self.ok:
            return 'Update check failed: %s' % self.error
        if self.newer:
            return ('Update available: %s (you have %s) — %s'
                    % (self.latest, self.current, self.url))
        return 'Up to date: %s (latest %s)' % (self.current, self.latest)


def check_for_updates(current_version: str, fopen=None, timeout: float = 8.0) -> UpdateResult:
    """Fetch the latest release tag and compare it with *current_version*.

    *fopen* is injectable for tests: it receives an ``urllib.request.Request``
    and must return a file-like object (or raise).  Network/JSON problems are
    returned as ``UpdateResult.error`` instead of raising.
    """
    opener = fopen or urllib.request.urlopen
    request = urllib.request.Request(
        RELEASES_LATEST_URL,
        headers={'User-Agent': 'm2tw-build-tool-update-check',
                 'Accept': 'application/vnd.github+json'})
    try:
        with opener(request, timeout=timeout) as response:
            payload = json.load(response)
    except urllib.error.HTTPError as exc:
        if exc.code == 404:
            return UpdateResult(current_version, error='no public release found')
        return UpdateResult(current_version, error='GitHub returned HTTP %s' % exc.code)
    except (urllib.error.URLError, TimeoutError, OSError):
        return UpdateResult(current_version, error='could not reach GitHub')
    except (ValueError, TypeError):
        return UpdateResult(current_version, error='invalid GitHub response')
    latest = str(payload.get('tag_name', '') or '').strip()
    if not latest:
        return UpdateResult(current_version, error='release JSON had no tag_name')
    return UpdateResult(current_version, latest=latest)
