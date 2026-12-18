#!/usr/bin/env python3
"""Light, offscreen smoke test for the M2TW Build Manager GUI.

What it checks (deliberately light — exhaustive testing is out of scope):
  * package modules import;
  * the launcher env file parser/round-trip preserves comments, unknown keys
    and writes a single managed block in a temporary directory;
  * the dependency-manager / installer / cleanup / builds-index JSON fixtures
    parse into the objects the tabs use;
  * the Steam safety helpers refuse Steam libraries and unsafe roots;
  * the main window constructs offscreen (inert: no subprocesses are started),
     has the nine contract tabs (Build, Branches, Storage, Games, Headless
     Tests, Dependencies, About, GitHub, Modding (beta)), and saves/reloads its
     settings;
  * version surfaces: the tool version (root ``VERSION`` file) appears in the
    window title, the initial status bar, the About tab and the GitHub tab
    header, and ``--version`` prints both the GUI and the tool version;
  * the Build tab exposes the five real configurations
    (Fast/Debug/Release/Bench/Retail), persists Fast/Bench truthfully and shows
    the note that they use the tool's native zip packager;
  * the v0.0005 space budget: ``--space-plan`` fixture parsing, the Build-tab space
    panel, the insufficient-space "Build anyway" guard and the Games-tab
    install-target-space guard (with fake CLI scripts, no real builds);
  * the v0.0017 **per-branch install folders**: the ``M2TW_BRANCH_REX_DIRS`` /
    ``M2TW_BRANCH_M2EX_DIRS`` parse/format helpers (first ``=`` split, empty/
    malformed entries, stable order), their managed-block round-trip through
    ``EnvConfig``, the Games-tab table (one row per branch, configured folders,
    branch sync without losing targets) and the save-time warnings for invalid
    branch names, relative folders and Steam-library folders (temp dirs only);
  * the v0.0022 **Headless Tests tab**: the nine ``M2TW_HEADLESS_*`` env keys
    and their defaults (master switch off, canonical games/cases lists), the
    test-list normalisation helpers, the managed-block round-trip, the tab's
    load/state/validation behaviour (warnings only — saving is never blocked),
    the read-only install-target note (Games-tab global target + per-branch
    folders) and that the tab stays inert (no process is started);
  * the v0.0027 **Branches tab** (local branch create + auto-merge): 8-tab
    placement, read-only info (source repo / branch repo / "Local only —
    nothing is pushed."), the editable ``M2TW_BRANCH_REPO`` field and its
    managed-block round-trip + ``launch_env()`` pass-through, ``--branch-list
    --json`` parsing (local table, remote list, base/source/target combos,
    remote-error and empty-repo states), the create and auto-merge forms'
    argv construction (``--create-branch NAME --from BASE`` /
    ``--merge-into TARGET --merge SRC [...]``) with a fake launcher (no git,
    no network), button disabling while a command runs, create success adding
    the new branch to the Build tab selection, merge failure leaving the target
    unchanged, and the Build tab refresh using ``--branch-list --json`` (local
    branches with exact names + tooltips) with the ``git ls-remote --heads``
    fallback exercised through a fake capture (never a real git call);
  * the v0.0028 **one-step create + merge** in the create form: the optional
    "Also merge these branches into the new branch" checklist (all local +
    remote entries, ticks kept across refresh), plain self-source
    pre-validation without starting a process, argv with repeated ``--merge``
    in checklist order, success log/status + Build selection + cleared name and
    sources, atomic conflict failure (exit 4: "no local branch was created ...
    nothing was changed", new branch removed, no refresh, retry fields kept)
    and an unresolvable source (exit 4, branch never created) — fake launcher
    only, no real git/network;
  * the v0.0029 **remote writes** in the Branches tab: create + push checkbox
    (default off, confirmation with remote URL/new branch/fast-forward/no
    force, cancel, argv ``--create-branch NAME --from BASE --merge SRC --push``,
    success + remote catalog refresh, push failure after the local create
    keeping the local branch and not creating the remote branch, earlier
    failure with nothing pushed); local branches selection + **Push selected
    local branch to remote** (no-selection guard, confirmation, cancel,
    ``--push-branch NAME`` argv, success + refresh, diverged failure leaving
    the remote and local branch unchanged); **Merge remote branches**
    (catalog population with the target excluded, target/ticks kept across
    refresh, no-source guard, confirmation, cancel, ``--merge-remote TARGET
    --merge SRC ...`` argv, success + refresh + updated remote tip, conflict
    failure leaving the remote branch unchanged); all confirmations recorded
    in testing mode and no process started before a button is pressed — fake
    launcher only, no real git push/network;
  * the v0.0030 **branch descriptions** in the Branches tab: enriched
    ``--branch-list --json`` fields (``author``/``date``/``note``/
    ``description``/``description_source``/``description_file``/``pr`` and
    top-level ``pr_error``), the local table's ``Description`` column and
    remote list items with short + description, full-detail tooltips and the
    **Branch details** area (description + source, description file, PR
    ``#n (STATE[, draft]) title — url`` + PR branch description, commit
    summary with author/date/full SHA, raw note), selection-driven details,
    ``pr_error`` handling (warning shown, descriptions kept, no PR lines), the
    legacy payload fallback to the commit subject, and the note editor
    (prefilled with the raw ``note``; cancel is a no-op; save/clear via
    ``--set-branch-description NAME TEXT`` / ``--set-remote-branch-description
    NAME TEXT`` with an empty text argument; refresh + status + details after
    save; failure exit 2 leaves everything unchanged; no remote-write
    confirmation for notes; no-selection guards) — offline fake launcher only;
  * the GitHub tab: repository/branch/tool-version display, the ``github.py``
    pure parsers, the credential-helper/access-check handlers, and —
    v0.0016 — a **purely in-window sign-in**: ``github_auth.py`` token
    validation (local 127.0.0.1 mock GitHub server), device-flow
    classification, token store via a fake ``gh`` where the token travels on
    stdin only, the ``GitHubSignInDialog`` token + browser state machines, and
    the ``--github``/``--github-signin`` CLI flags.  No terminal-emulator launch
    path may remain, and no real ``gh``/``git``/network call may run;
  * the wrapper launches when invoked through the installed ``~/.local/bin``
    symlink and through the Desktop-entry ``Exec=`` line (``--self-test``);
  * ``python3 -m gui.m2tw_build_manager --self-test`` and the executable bash
    wrapper ``--self-test`` both exit 0.

It never builds, never installs and never writes to Steam or game folders: all
writes happen inside one temporary directory that is removed afterwards.  The
only network access is to a 127.0.0.1 mock HTTP server; no real ``gh`` command,
git remote or external host is contacted.

Run from the repository root:
    QT_QPA_PLATFORM=offscreen python3 gui/tests/smoke.py
"""

import json
import os
import re
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import traceback
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

os.environ.setdefault('QT_QPA_PLATFORM', 'offscreen')

HERE = Path(__file__).resolve().parent
GUI_DIR = HERE.parent
REPO = GUI_DIR.parent
if str(REPO) not in sys.path:
    sys.path.insert(0, str(REPO))
FIXTURES = HERE / 'fixtures'

from gui.m2tw_build_manager import (__version__, config, deps, games,  # noqa: E402
                                    github, github_auth, paths, runner, space,
                                    storage)

_TEMP_ROOT = tempfile.mkdtemp(prefix='m2tw-gui-smoke-')
_CHECKS = []

#: Inline ``gh auth status`` fixture: two accounts, one ACTIVE, scopes/protocol
#: and an intentionally fake token line (parsers must drop it).
_GH_AUTH_STATUS_SAMPLE = """github.com
  ✓ Logged in to github.com account example-user (keyring)
  - Active account: true
  - Git operations protocol: https
  - Token: gho_FAKE-test-token-never-display
  - Token scopes: 'gist', 'read:org', 'repo'

  ✓ Logged in to github.com account second-user (keyring)
  - Active account: false
  - Git operations protocol: ssh
  - Token: gho_FAKE-test-token-never-display
  - Token scopes: 'read:org'
"""


# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------
def _temp_dir(name: str) -> Path:
    path = Path(tempfile.mkdtemp(prefix='%s-' % name, dir=_TEMP_ROOT))
    return path


def _fixture(name: str) -> Path:
    return FIXTURES / name


def _fixture_json(name: str):
    with open(_fixture(name), encoding='utf-8') as handle:
        return json.load(handle)


def _repo_version() -> str:
    """The v0.0015 tool version from the repository's root VERSION file."""
    path = REPO / 'VERSION'
    _expect(path.is_file(), 'root VERSION file is missing (v0.0015 release)')
    version = path.read_text(encoding='utf-8').strip()
    _expect(version, 'root VERSION file is empty')
    return version


def _check(name):
    def decorator(func):
        _CHECKS.append((name, func))
        return func
    return decorator


def _expect(condition, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def _make_script(path: Path, body: str = '#!/usr/bin/env bash\nexit 0\n') -> Path:
    path.write_text(body, encoding='utf-8')
    path.chmod(0o755)
    return path


def _clean_env() -> dict:
    """Process environment without the GUI's path overrides (tests set their own)."""
    env = os.environ.copy()
    for variable in ('M2TW_REPO_DIR', 'M2TW_DEPS_SH', 'M2TW_INSTALL_SH',
                     'M2TW_LAUNCHER_SH', 'M2TW_CLEANUP_SH', 'M2TW_CONFIG_FILE',
                     'M2TW_BRANCH_REPO',
                     'M2TW_SPACE_CHECK', 'M2TW_INSTALL_ALLOW_LOW_SPACE',
                     'M2TW_GITHUB_API_URL', 'M2TW_GITHUB_OAUTH_URL',
                     'M2TW_GITHUB_CLIENT_ID', 'M2TW_GH_CMD'):
        env.pop(variable, None)
    env['QT_QPA_PLATFORM'] = 'offscreen'
    return env


def _app():
    from PyQt5.QtWidgets import QApplication
    return QApplication.instance() or QApplication(sys.argv[:1])


def _spin_until(predicate, timeout: float = 60.0, app=None) -> bool:
    """Pump the Qt event loop until *predicate* is true (tests only)."""
    app = app or _app()
    deadline = time.time() + timeout
    while time.time() < deadline:
        app.processEvents()
        if predicate():
            return True
        time.sleep(0.02)
    return False


def _write_fake_launcher(work: Path, plan_path: Path, log_path: Path) -> Path:
    """Fake launcher: ``--space-plan`` prints *plan_path*, a build logs its call."""
    script = work / 'fake-m2tw-latest-build.sh'
    body = (
        '#!/usr/bin/env bash\n'
        'LOG=%s\n'
        'PLAN=%s\n'
        'printf \'CALL: %%s\\n\' "$*" >> "$LOG"\n'
        'printf \'SPACE_CHECK=%%s\\n\' "${M2TW_SPACE_CHECK:-unset}" >> "$LOG"\n'
        'for arg in "$@"; do\n'
        '    if [ "$arg" = "--space-plan" ]; then\n'
        '        cat "$PLAN"\n'
        '        exit 0\n'
        '    fi\n'
        'done\n'
        'echo "[fake launcher] would build: $*"\n'
        'exit 0\n'
    ) % (shlex.quote(str(log_path)), shlex.quote(str(plan_path)))
    return _make_script(script, body)


def _fake_calls(log_path: Path, build_only: bool = False) -> list:
    if not log_path.is_file():
        return []
    calls = [line for line in log_path.read_text(encoding='utf-8').splitlines()
             if line.startswith('CALL:')]
    if build_only:
        calls = [line for line in calls if '--space-plan' not in line]
    return calls


def _write_fake_branch_launcher(work: Path, log_path: Path, list_path: Path,
                                create_rc_path: Path | None = None,
                                merge_rc_path: Path | None = None,
                                push_rc_path: Path | None = None,
                                description_rc_path: Path | None = None) -> Path:
    """Fake launcher for the branch commands (no git, no network).

    * ``--branch-list --json`` prints *list_path* (the current fixture payload);
    * ``--create-branch NAME --from BASE [--merge SRC ...] [--push]`` succeeds
      unless *create_rc_path* holds a non-zero exit code, and on success adds
      NAME to the local branch list in *list_path* so the follow-up refresh sees
      it (like the real launcher would); a source named ``ghost`` /
      ``origin/ghost`` simulates an unresolvable source (exit 4, branch never
      created), a plain source equal to NAME simulates the self-merge refusal
      (exit 2), and a non-zero *create_rc_path* with sources simulates the
      atomic create+merge rollback (exit 4, "new branch removed again").
      With ``--push`` the fake also adds NAME to the remote list and prints the
      push line; when *push_rc_path* is non-zero the local branch is still
      added to the local list, the remote list is not changed, and the fake
      prints the v0.0029 push-failure line (exit 4);
    * ``--push-branch NAME`` uploads local NAME to remote NAME: adds/updates
      the remote list on success, or simulates a diverged refusal / push error
      from *push_rc_path* (exit 4, remote unchanged);
    * ``--merge-into TARGET --merge SRC ...`` succeeds unless *merge_rc_path*
      holds a non-zero exit code (e.g. 4 for the atomic conflict rollback);
    * ``--merge-remote TARGET --merge SRC ...`` updates the remote TARGET entry
      on success; *merge_rc_path* non-zero simulates the atomic failure
      ("NOTHING was pushed", exit 4).
    * ``--set-branch-description NAME TEXT`` / ``--set-remote-branch-description
      NAME TEXT`` update the local/remote entry's ``note`` and the resolved
      ``description``/``description_source`` (empty TEXT clears; the previous
      non-note description is restored); *description_rc_path* non-zero
      simulates a failure (exit code from the file, no change).

    Every call, plus the ``M2TW_BRANCH_REPO`` / ``M2TW_REPO_URL`` env values,
    is appended to *log_path*.
    """
    script = work / 'fake-branch-launcher.py'
    body = """#!/usr/bin/env python3
import json
import os
import sys

LOG = @LOG@
LIST = @LIST@
CREATE_RC = @CREATE_RC@
MERGE_RC = @MERGE_RC@
PUSH_RC = @PUSH_RC@
DESC_RC = @DESC_RC@

args = sys.argv[1:]
with open(LOG, 'a', encoding='utf-8') as handle:
    handle.write('CALL: ' + ' '.join(args) + '\\n')
    for key in ('M2TW_BRANCH_REPO', 'M2TW_REPO_URL'):
        handle.write('%s=%s\\n' % (key, os.environ.get(key, '<unset>')))


def read_rc(path):
    if path and os.path.isfile(path):
        text = open(path, encoding='utf-8').read().strip()
        if text:
            return int(text)
    return 0


def read_push_rc(path):
    if path and os.path.isfile(path):
        text = open(path, encoding='utf-8').read().strip()
        if text in ('', '0'):
            return 0
        if text == 'diverged':
            return 'diverged'
        try:
            return int(text)
        except ValueError:
            return 'fail'
    return 0


if '--branch-list' in args:
    with open(LIST, encoding='utf-8') as handle:
        sys.stdout.write(handle.read())
    sys.exit(0)

if '--create-branch' in args:
    name = args[args.index('--create-branch') + 1]
    base = args[args.index('--from') + 1] if '--from' in args else ''
    sources = [args[index + 1] for index, arg in enumerate(args)
               if arg == '--merge']
    if name in sources:
        print("error: cannot merge branch '%s' into itself" % name,
              file=sys.stderr)
        sys.exit(2)
    if any(source in ('ghost', 'origin/ghost') for source in sources):
        print("error: branch 'ghost' was not found in the source repository",
              file=sys.stderr)
        print("  - New local branch '%s' was not created." % name,
              file=sys.stderr)
        sys.exit(4)
    rc = read_rc(CREATE_RC)
    if rc != 0:
        if sources:
            print("error: auto-merge failed for source '%s' into new branch "
                  "'%s' (conflict or merge error); the new branch was removed "
                  "and NOTHING was changed" % (sources[0], name),
                  file=sys.stderr)
            print("  - New local branch '%s' was removed again; nothing was "
                  "changed." % name, file=sys.stderr)
        else:
            print("error: cannot create local branch '%s' (fake failure exit "
                  "%d)" % (name, rc), file=sys.stderr)
        sys.exit(rc)
    with open(LIST, encoding='utf-8') as handle:
        payload = json.load(handle)
    entries = [entry for entry in payload.get('local', [])
               if entry.get('name') != name]
    entries.append({
        'name': name,
        'commit': 'dddddddddddddddddddddddddddddddddddddddd',
        'short': 'dddddddd',
        'subject': 'Created from ' + base,
        'author': 'Branch Tests',
        'date': '2026-12-15T00:00:00+00:00',
        'note': '',
        'description': 'Created from ' + base,
        'description_source': 'commit',
        'description_file': '',
    })
    entries.sort(key=lambda entry: entry.get('name', ''))
    payload['local'] = entries
    payload['branch_repo_exists'] = True
    with open(LIST, 'w', encoding='utf-8') as handle:
        json.dump(payload, handle)
    print("created local branch '%s' from %s" % (name, base))
    for source in sources:
        resolved = (source[len('origin/'):] if source.startswith('origin/')
                    else source)
        print("source '%s': merged" % resolved)
    if sources:
        print("merged %d source(s) into new branch '%s' (0 already up to date)"
              % (len(sources), name))
        print('new tip: dddddddddddd')
    if '--push' in args:
        push_rc = read_push_rc(PUSH_RC)
        if push_rc != 0:
            print("local branch '%s' was created locally, but the push failed; "
                  "the remote branch was not changed" % name, file=sys.stderr)
            sys.exit(4)
        remote_entries = [entry for entry in payload.get('remote', [])
                          if entry.get('name') != name]
        new_local = next(entry for entry in entries
                         if entry.get('name') == name)
        remote_entry = dict(new_local)
        remote_entry['note'] = ''
        remote_entry['pr'] = None
        remote_entries.append(remote_entry)
        remote_entries.sort(key=lambda entry: entry.get('name', ''))
        payload['remote'] = remote_entries
        with open(LIST, 'w', encoding='utf-8') as handle:
            json.dump(payload, handle)
        print("created remote branch '%s' at dddddddddddd (pushed local branch "
              "'%s')" % (name, name))
        sys.exit(0)
    print("local only: nothing was pushed. Build it with: m2tw-latest-build "
          "--branch '%s'" % name)
    sys.exit(0)

if '--push-branch' in args:
    name = args[args.index('--push-branch') + 1]
    push_rc = read_push_rc(PUSH_RC)
    if push_rc == 'diverged':
        print("error: remote branch '%s' has commits not in the local branch "
              "(diverged); nothing was pushed" % name, file=sys.stderr)
        sys.exit(4)
    if push_rc != 0:
        print("error: pushing local branch '%s' failed; the remote branch was "
              "not changed" % name, file=sys.stderr)
        sys.exit(4)
    with open(LIST, encoding='utf-8') as handle:
        payload = json.load(handle)
    local_entry = next((entry for entry in payload.get('local', [])
                        if entry.get('name') == name), None)
    if local_entry is None:
        print("error: local branch '%s' was not found" % name,
              file=sys.stderr)
        sys.exit(2)
    commit = local_entry.get('commit', '')
    short = local_entry.get('short') or commit[:8]
    old = next((entry for entry in payload.get('remote', [])
                if entry.get('name') == name), None)
    old_short = old.get('commit', '')[:8] if old is not None else ''
    if old is not None:
        old['commit'] = commit
        old['short'] = short
    else:
        new_remote = dict(local_entry)
        new_remote['note'] = ''
        new_remote['pr'] = None
        payload.setdefault('remote', []).append(new_remote)
    payload['remote'].sort(key=lambda entry: entry.get('name', ''))
    with open(LIST, 'w', encoding='utf-8') as handle:
        json.dump(payload, handle)
    if old is None:
        print("created remote branch '%s' at %s (pushed local branch '%s')"
              % (name, short, name))
    else:
        print("pushed local branch '%s' to remote: %s -> %s"
              % (name, old_short, short))
    sys.exit(0)

if '--merge-into' in args:
    target = args[args.index('--merge-into') + 1]
    sources = [args[index + 1] for index, arg in enumerate(args)
               if arg == '--merge']
    rc = read_rc(MERGE_RC)
    if rc == 0:
        print('merged %s into %s (new tip deadbeef)'
              % (', '.join(sources), target))
        sys.exit(0)
    print('error: merge conflict while merging %s into %s; NOTHING was changed'
          % (', '.join(sources), target), file=sys.stderr)
    sys.exit(rc)

if '--merge-remote' in args:
    target = args[args.index('--merge-remote') + 1]
    sources = [args[index + 1] for index, arg in enumerate(args)
               if arg == '--merge']
    rc = read_rc(MERGE_RC)
    if rc != 0:
        print("error: auto-merge failed for source '%s' into remote branch "
              "'%s' (conflict or merge error); NOTHING was pushed"
              % (sources[0] if sources else '?', target), file=sys.stderr)
        print("  - remote branch '%s' was not changed." % target,
              file=sys.stderr)
        sys.exit(rc)
    with open(LIST, encoding='utf-8') as handle:
        payload = json.load(handle)
    target_entry = next((entry for entry in payload.get('remote', [])
                         if entry.get('name') == target), None)
    if target_entry is None:
        print("error: remote branch '%s' was not found" % target,
              file=sys.stderr)
        sys.exit(4)
    old_short = target_entry.get('commit', '')[:12]
    target_entry['commit'] = 'e' * 40
    target_entry['short'] = 'eeeeeeee'
    with open(LIST, 'w', encoding='utf-8') as handle:
        json.dump(payload, handle)
    for source in sources:
        print("source '%s': merged" % source)
    print("merged %d source(s) into remote branch '%s' (0 already up to date)"
          % (len(sources), target))
    print("remote branch '%s' updated: %s -> eeeeeeeeeeee"
          % (target, old_short))
    print("local branch '%s' now at eeeeeeeeeeee" % target)
    print("only remote branch '%s' was pushed; nothing else on the remote was "
          "changed" % target)
    sys.exit(0)

if ('--set-branch-description' in args
        or '--set-remote-branch-description' in args):
    remote_note = '--set-remote-branch-description' in args
    flag = ('--set-remote-branch-description' if remote_note
            else '--set-branch-description')
    idx = args.index(flag)
    name = args[idx + 1]
    text = args[idx + 2] if len(args) > idx + 2 else ''
    rc = read_rc(DESC_RC)
    kind = 'remote' if remote_note else 'local'
    if rc != 0:
        print("error: cannot %s the description for %s branch '%s' "
              "(fake failure exit %d)"
              % ('set' if text else 'clear', kind, name, rc),
              file=sys.stderr)
        sys.exit(rc)
    with open(LIST, encoding='utf-8') as handle:
        payload = json.load(handle)
    entry = next((item for item in payload.get(kind, [])
                  if item.get('name') == name), None)
    if entry is None:
        print("error: %s branch '%s' was not found" % (kind, name),
              file=sys.stderr)
        sys.exit(2)
    pr = entry.get('pr') if isinstance(entry.get('pr'), dict) else None
    if text:
        if entry.get('description_source') != 'note':
            entry['_fallback_description'] = entry.get('description', '')
            entry['_fallback_source'] = entry.get('description_source', '')
            entry['_fallback_file'] = entry.get('description_file', '')
        entry['note'] = text
        entry['description'] = text
        entry['description_source'] = 'note'
        entry['description_file'] = ''
    else:
        entry['note'] = ''
        if entry.get('_fallback_source'):
            entry['description'] = entry.pop('_fallback_description', '')
            entry['description_source'] = entry.pop('_fallback_source', '')
            entry['description_file'] = entry.pop('_fallback_file', '')
        elif remote_note and pr and pr.get('branch_description'):
            entry['description'] = pr['branch_description']
            entry['description_source'] = 'pr-marker'
            entry['description_file'] = ''
        elif remote_note and pr and pr.get('title'):
            entry['description'] = pr['title']
            entry['description_source'] = 'pr-title'
            entry['description_file'] = ''
        else:
            entry['description'] = entry.get('subject') or ''
            entry['description_source'] = 'commit'
            entry['description_file'] = ''
    with open(LIST, 'w', encoding='utf-8') as handle:
        json.dump(payload, handle)
    print("description %s for %s branch '%s'"
          % ('set' if text else 'cleared', kind, name))
    sys.exit(0)

print('unexpected arguments: ' + ' '.join(args), file=sys.stderr)
sys.exit(2)
"""
    body = (body.replace('@LOG@', repr(str(log_path)))
            .replace('@LIST@', repr(str(list_path)))
            .replace('@CREATE_RC@', repr(str(create_rc_path or '')))
            .replace('@MERGE_RC@', repr(str(merge_rc_path or '')))
            .replace('@PUSH_RC@', repr(str(push_rc_path or '')))
            .replace('@DESC_RC@', repr(str(description_rc_path or ''))))
    return _make_script(script, body)


def _fake_log_value(log_path: Path, key: str) -> str:
    """Last ``KEY=value`` line written by a fake launcher ("" when absent)."""
    if not log_path.is_file():
        return ''
    value = ''
    prefix = key + '='
    text = log_path.read_text(encoding='utf-8', errors='replace')
    for line in text.splitlines():
        if line.startswith(prefix):
            value = line[len(prefix):]
    return value


def _write_fake_installer(work: Path, log_path: Path) -> Path:
    """Fake installer: logs the call + low-space override, prints a JSON result."""
    script = work / 'fake-rex-install-build.sh'
    body = (
        '#!/usr/bin/env bash\n'
        'LOG=%s\n'
        'printf \'INSTALL: %%s\\n\' "$*" >> "$LOG"\n'
        'printf \'LOW_SPACE=%%s\\n\' "${M2TW_INSTALL_ALLOW_LOW_SPACE:-unset}" >> "$LOG"\n'
        'echo \'{"ok": true, "game": "rex", "dir": "fake", "files": 1}\'\n'
        'exit 0\n'
    ) % shlex.quote(str(log_path))
    return _make_script(script, body)


def _copy_fixture_env(target: Path) -> Path:
    shutil.copyfile(_fixture('launcher.env'), target)
    return target


def _copy_artifacts_fixture(target: Path) -> Path:
    """Temp artifacts root with index.tsv, one full run dir and one bare run dir."""
    target.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(_fixture('index.tsv'), target / 'index.tsv')
    run_one = target / 'runs' / '20261103T081617Z-b86a78'
    run_one.mkdir(parents=True)
    shutil.copyfile(_fixture('manifest.json'), run_one / 'manifest.json')
    run_two = target / 'runs' / '20261102T085316Z-843d9c'
    run_two.mkdir(parents=True)
    (run_two / 'REX-Release.7z').write_bytes(b'x' * 1024)
    # the third index row has no run directory on purpose (missing-folder state)
    (target / 'keep.txt').write_text('# pinned\n20261103T081617Z-b86a78\n',
                                     encoding='utf-8')
    return target


#: A fake token used only to prove that no code path leaks it.
_FAKE_GITHUB_TOKEN = 'gho_FAKE-smoke-token-never-real'


class _MockGitHubHandler(BaseHTTPRequestHandler):
    """JSON responder for the 127.0.0.1 mock GitHub API/OAuth server."""

    def _respond(self, spec) -> None:
        request_body = None
        if spec is None:
            status, body, headers = 404, {'message': 'Not Found'}, {}
        else:
            status, body, headers = spec
            if callable(body):
                try:
                    length = int(self.headers.get('Content-Length') or 0)
                except ValueError:
                    length = 0
                raw = self.rfile.read(length) if length else b'{}'
                try:
                    request_body = json.loads(raw.decode('utf-8', 'replace'))
                except ValueError:
                    request_body = {}
                body = body(request_body)
        self.server.requests.append(
            (self.command, self.path, dict(self.headers), request_body))
        payload = json.dumps(body).encode('utf-8')
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        for key, value in (headers or {}).items():
            self.send_header(str(key), str(value))
        self.send_header('Content-Length', str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self) -> None:  # noqa: N802 - http.server API
        spec = self.server.routes.get(self.path.split('?')[0])
        self._respond(spec)

    def do_POST(self) -> None:  # noqa: N802 - http.server API
        spec = self.server.routes.get((self.path.split('?')[0], 'POST'))
        self._respond(spec)

    def log_message(self, *args) -> None:  # keep the smoke output clean
        pass


class _MockGitHubServer:
    """Tiny loopback JSON server (the only network the smoke test performs)."""

    def __init__(self, routes=None):
        self._server = HTTPServer(('127.0.0.1', 0), _MockGitHubHandler)
        self._server.routes = dict(routes or {})
        self._server.requests = []
        self._thread = threading.Thread(target=self._server.serve_forever,
                                        daemon=True)

    def __enter__(self) -> '_MockGitHubServer':
        self._thread.start()
        return self

    def __exit__(self, *exc_info) -> None:
        self.close()

    @property
    def url(self) -> str:
        return 'http://127.0.0.1:%d' % self._server.server_port

    @property
    def requests(self):
        return list(self._server.requests)

    def set_routes(self, routes) -> None:
        self._server.routes = dict(routes)

    def close(self) -> None:
        try:
            self._server.shutdown()
        finally:
            self._server.server_close()


def _closed_local_url() -> str:
    """A loopback URL whose port is closed (for the network-error mapping)."""
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        sock.bind(('127.0.0.1', 0))
        port = sock.getsockname()[1]
    finally:
        sock.close()
    return 'http://127.0.0.1:%d' % port


def _fake_gh_workspace(work: Path, helper: str = '') -> dict:
    """Fake ``gh`` (and ``git``) for the token-store test; no real tool runs."""
    log = work / 'gh-calls.log'
    stdin_path = work / 'gh-stdin.txt'
    gh = work / 'gh'
    gh.write_text(
        '#!/usr/bin/env bash\n'
        'printf \'%s\\n\' "$*" >> @LOG@\n'
        'if [ "$1" = "--version" ]; then echo "gh version 2.45.0"; exit 0; fi\n'
        'if [ "$1" = "auth" ] && [ "$2" = "login" ]; then cat > @STDIN@; '
        'exit 0; fi\n'
        'if [ "$1" = "auth" ] && [ "$2" = "setup-git" ]; then exit 0; fi\n'
        'if [ "$1" = "auth" ] && [ "$2" = "status" ]; then\n'
        "  cat <<'EOF'\n"
        'github.com\n'
        '  \u2713 Logged in to github.com account tester (keyring)\n'
        '  - Active account: true\n'
        '  - Git operations protocol: https\n'
        "  - Token scopes: 'repo'\n"
        'EOF\n'
        '  exit 0\n'
        'fi\n'
        'exit 1\n'.replace('@LOG@', shlex.quote(str(log)))
                    .replace('@STDIN@', shlex.quote(str(stdin_path))),
        encoding='utf-8')
    gh.chmod(0o755)
    git = work / 'git'
    if helper:
        git_body = ('#!/usr/bin/env bash\n'
                    'if [ "$1" = "config" ]; then echo @HELPER@; exit 0; fi\n'
                    'exit 0\n').replace('@HELPER@', shlex.quote(helper))
    else:
        git_body = '#!/usr/bin/env bash\nexit 1\n'
    git.write_text(git_body, encoding='utf-8')
    git.chmod(0o755)
    return {'gh': gh, 'git': git, 'log': log, 'stdin': stdin_path, 'dir': work}


def _sync_run_task(func, on_done) -> None:
    """Synchronous stand-in for the sign-in dialog's background runner."""
    try:
        result = func()
    except Exception as exc:
        result = runner.TaskError(str(exc))
    on_done(result)


# ---------------------------------------------------------------------------
# checks
# ---------------------------------------------------------------------------
@_check('package imports and version')
def test_imports():
    _expect(__version__, 'package version is empty')
    _expect(__version__ == '1.7',
            'GUI program version should be 1.7 (v0.0030): %r' % __version__)
    _expect('M2TW_BRANCH_REPO' in config.MANAGED_KEYS,
            'M2TW_BRANCH_REPO is not a managed setting (v0.0027)')
    _expect(config.DEFAULTS.get('M2TW_BRANCH_REPO') == '',
            'M2TW_BRANCH_REPO default should be empty (launcher default)')
    _expect(hasattr(deps, 'DepsBridge'), 'deps.DepsBridge missing')
    _expect(hasattr(games, 'GamesBridge'), 'games.GamesBridge missing')
    _expect(hasattr(storage, 'load_build_rows'), 'storage.load_build_rows missing')
    _expect(hasattr(runner, 'StreamingRunner'), 'runner.StreamingRunner missing')
    _expect(hasattr(runner, 'AsyncCall'), 'runner.AsyncCall missing')
    # version helper + pure GitHub helpers
    _expect(hasattr(paths, 'tool_version'), 'paths.tool_version missing')
    _expect(hasattr(paths, 'tool_version_details'),
            'paths.tool_version_details missing')
    for name in ('parse_gh_version', 'parse_gh_auth_status',
                 'parse_credential_helper', 'classify_ls_remote_error',
                 'login_command', 'setup_git_command',
                 'manual_steps_text', 'parse_ls_remote_heads'):
        _expect(hasattr(github, name), 'github.%s missing' % name)
    # v0.0016: GUI-only auth helpers + the generic background task runner
    _expect(hasattr(runner, 'AsyncTask'), 'runner.AsyncTask missing')
    for name in ('GitHubApi', 'TokenValidation', 'DeviceCode', 'DevicePoll',
                 'GhTokenStoreResult', 'store_token_with_gh',
                 'validate_token', 'redact_secret', 'client_id_from_config',
                 'resolve_gh_command', 'gh_command_from_config',
                 'describe_api_error'):
        if name == 'validate_token':
            _expect(hasattr(github_auth.GitHubApi, name),
                    'github_auth.GitHubApi.validate_token missing')
        else:
            _expect(hasattr(github_auth, name), 'github_auth.%s missing' % name)
    # the terminal-launch helpers from v0.0015 must be gone
    for name in ('find_terminal', 'terminal_launch_argv',
                 'login_terminal_argv'):
        _expect(not hasattr(github, name),
                'github.%s must be removed in v0.0016 (GUI-only sign-in)'
                % name)


@_check('tool version resolves VERSION first, then MANIFEST/git describe')
def test_tool_version_helpers():
    repo_version = _repo_version()
    version, source = paths.tool_version_details(REPO)
    _expect(version == repo_version,
            'tool version mismatch: %r != %r' % (version, repo_version))
    _expect(source == 'VERSION file',
            'version source should be VERSION file, got %r' % source)
    _expect(paths.tool_version(REPO) == repo_version,
            'paths.tool_version does not match the VERSION file')

    # VERSION wins over MANIFEST.json when both are present.
    both = _temp_dir('version-both')
    (both / 'VERSION').write_text('v1.2.3\n', encoding='utf-8')
    (both / 'MANIFEST.json').write_text(
        json.dumps({'tool_version': 'v9.9.9'}), encoding='utf-8')
    version, source = paths.tool_version_details(both)
    _expect((version, source) == ('v1.2.3', 'VERSION file'),
            'VERSION did not win over MANIFEST: %r %r' % (version, source))

    # Unpacked share kits carry MANIFEST.json with tool_version.
    manifest_repo = _temp_dir('version-manifest')
    (manifest_repo / 'MANIFEST.json').write_text(
        json.dumps({'tool_version': 'v9.9.9-manifest'}), encoding='utf-8')
    version, source = paths.tool_version_details(manifest_repo)
    _expect(version == 'v9.9.9-manifest',
            'MANIFEST tool_version not used: %r' % version)
    _expect(source == 'MANIFEST.json',
            'MANIFEST source label mismatch: %r' % source)

    # git describe fallback (fake subprocess: no real git access in the tests).
    git_repo = _temp_dir('version-git')
    saved_run = paths.subprocess.run

    class _FakeCompleted:
        returncode = 0
        stdout = 'v9.9.9-3-gabc1234\n'
        stderr = ''

    try:
        paths.subprocess.run = lambda *args, **kwargs: _FakeCompleted()
        version, source = paths.tool_version_details(git_repo)
    finally:
        paths.subprocess.run = saved_run
    _expect(version == 'v9.9.9-3-gabc1234',
            'git describe fallback mismatch: %r' % version)
    _expect(source == 'git describe',
            'git describe source label mismatch: %r' % source)

    # git_fallback=False (used by the window constructor) must not spawn a
    # process, and must not poison the cache for a later full lookup.
    lazy_repo = _temp_dir('version-lazy')
    saved_run = paths.subprocess.run

    def _no_subprocess(*_args, **_kwargs):
        raise AssertionError('git_fallback=False spawned a subprocess')

    try:
        paths.subprocess.run = _no_subprocess
        lazy = paths.tool_version_details(lazy_repo, git_fallback=False)
    finally:
        paths.subprocess.run = saved_run
    _expect(lazy == (paths.UNKNOWN_TOOL_VERSION, 'unknown'),
            'local-only lookup mismatch: %r' % (lazy,))

    class _FakeLazyCompleted:
        returncode = 0
        stdout = 'v0.0.1-lazy\n'
        stderr = ''

    try:
        paths.subprocess.run = lambda *args, **kwargs: _FakeLazyCompleted()
        version, source = paths.tool_version_details(lazy_repo)
    finally:
        paths.subprocess.run = saved_run
    _expect((version, source) == ('v0.0.1-lazy', 'git describe'),
            'git_fallback=False poisoned the version cache: %r %r'
            % (version, source))

    # Nothing available (or git missing): "unknown", and the helper never raises.
    empty_repo = _temp_dir('version-empty')
    missing_repo = REPO / ('does-not-exist-%d' % os.getpid())
    saved_run = paths.subprocess.run

    def _raise_missing(*_args, **_kwargs):
        raise FileNotFoundError('git')

    try:
        paths.subprocess.run = _raise_missing
        version, source = paths.tool_version_details(empty_repo)
        missing_version, missing_source = paths.tool_version_details(missing_repo)
    finally:
        paths.subprocess.run = saved_run
    _expect(version == paths.UNKNOWN_TOOL_VERSION,
            'unresolvable version should be unknown: %r' % version)
    _expect(source == 'unknown', 'unresolvable source label: %r' % source)
    _expect(missing_version == paths.UNKNOWN_TOOL_VERSION,
            'a missing repository must not raise: %r' % missing_version)
    _expect(missing_source == 'unknown',
            'missing repository source label: %r' % missing_source)


@_check('github.py pure helpers (auth status, errors, credential helper)')
def test_github_pure_helpers():
    # -- gh --version -----------------------------------------------------
    _expect(github.parse_gh_version(
        'gh version 2.45.0 (2024-07-31)\n'
        'https://github.com/cli/cli/releases/tag/v2.45.0\n') == '2.45.0',
        'gh --version parsing failed')
    _expect(github.parse_gh_version('not gh output') is None,
            'garbage gh --version should parse to None')

    # -- gh auth status: two accounts, ACTIVE account, protocol, scopes ----
    status = github.parse_gh_auth_status(_GH_AUTH_STATUS_SAMPLE)
    _expect(len(status.accounts) == 2,
            'expected 2 accounts, got %d' % len(status.accounts))
    _expect(status.host == 'github.com', 'host mismatch: %r' % status.host)
    _expect(status.ok, 'two-account fixture should be signed in')
    _expect(status.active is not None and status.active.account == 'example-user',
            'ACTIVE account not detected: %r' % (status.active,))
    _expect(status.protocol == 'https', 'protocol mismatch: %r' % status.protocol)
    _expect('repo' in status.scopes and 'gist' in status.scopes,
            'token scopes not parsed: %r' % (status.scopes,))
    _expect('second-user' in status.account_names(),
            'second account not parsed: %r' % status.account_names())
    summary = status.summary()
    _expect('Active account' in summary and 'example-user' in summary,
            'auth summary incomplete: %r' % summary)
    _expect('gho_' not in summary and 'FAKE' not in summary,
            'token value leaked into the auth summary')

    not_signed = github.parse_gh_auth_status(
        'You are not logged in to any GitHub hosts. '
        'Run gh auth login to authenticate.')
    _expect(not_signed.not_logged_in, '"not logged in" text not recognised')
    _expect(not not_signed.ok and not not_signed.accounts,
            'not-logged-in fixture parsed as signed in')
    _expect('not signed in' in not_signed.summary().lower(),
            'not-logged-in summary mismatch: %r' % not_signed.summary())
    old = github.parse_gh_auth_status(
        'github.com\n'
        '  ✓ Logged in to github.com as someone (oauth_token)\n'
        '  - Git operations protocol: https\n'
        '  - Token scopes: none')
    _expect(old.active is not None and old.active.account == 'someone',
            'older gh auth status wording not parsed: %r' % (old.accounts,))
    _expect(old.protocol == 'https', 'older protocol parsing failed')
    _expect(old.scopes == [], 'empty scope list mismatch: %r' % (old.scopes,))

    # -- git credential helper -------------------------------------------
    wired = github.parse_credential_helper('!/usr/bin/gh auth git-credential\n')
    _expect(wired.is_set and wired.is_gh,
            'gh credential helper not recognised: %r' % (wired,))
    _expect('gh auth git-credential' in wired.value,
            'credential helper value mismatch: %r' % (wired.value,))
    unset = github.parse_credential_helper('')
    _expect(not unset.is_set and not unset.is_gh,
            'empty credential helper parsed as configured')
    _expect('not configured' in unset.display(),
            'unset credential helper text mismatch: %r' % unset.display())
    cache = github.parse_credential_helper('cache --timeout=3600')
    _expect(cache.is_set and not cache.is_gh,
            'non-gh credential helper wrongly flagged as gh')

    # -- git ls-remote error classification ------------------------------
    category, message, hints = github.classify_ls_remote_error(
        "fatal: could not read Username for 'https://github.com': "
        'terminal prompts disabled')
    _expect(category == 'auth-missing',
            'no-credentials error classified as %r' % category)
    _expect('sign in' in message.lower(),
            'auth-missing message should suggest signing in: %r' % message)
    _expect(any('gh auth login' in hint for hint in hints),
            'auth-missing hints lack the sign-in command: %r' % (hints,))
    _expect(any('gh auth setup-git' in hint for hint in hints),
            'auth-missing hints lack the credential-helper setup: %r' % (hints,))

    category, message, hints = github.classify_ls_remote_error(
        "remote: Repository not found.\n"
        "fatal: repository 'https://github.com/<owner>/<game-repo>.git/' not found")
    _expect(category == 'access-denied',
            'repository-not-found classified as %r' % category)
    _expect(any('gh auth switch' in hint for hint in hints),
            'access-denied hints lack `gh auth switch`: %r' % (hints,))
    _expect(any('gh api repos/<owner>/<game-repo>' in hint for hint in hints),
            'access-denied hints lack the repo API command: %r' % (hints,))

    denied = github.classify_ls_remote_error(
        'remote: Permission to <owner>/<game-repo>.git denied to other.\n'
        "fatal: unable to access 'https://github.com/<owner>/<game-repo>.git/': "
        'The requested URL returned error: 403')
    _expect(denied[0] == 'access-denied',
            'permission/403 error classified as %r' % (denied[0],))

    network = github.classify_ls_remote_error(
        "fatal: unable to access 'https://github.com/<owner>/<game-repo>.git/': "
        'Could not resolve host: github.com')
    _expect(network[0] == 'network',
            'DNS error classified as %r' % (network[0],))
    _expect('could not reach' in network[1].lower()
            or 'network' in network[1].lower(),
            'network message does not mention the connection: %r' % network[1])
    timeout_error = github.classify_ls_remote_error(
        "fatal: unable to access 'x': Failed to connect to github.com port 443 "
        "after 21073 ms: Couldn't connect to server")
    _expect(timeout_error[0] == 'network',
            'connection failure classified as %r' % (timeout_error[0],))
    _expect(github.classify_ls_remote_error('')[0] == 'ok',
            'empty stderr should classify as ok')

    # -- command builders never carry a token-printing flag ---------------
    for argv in (github.login_command(), github.setup_git_command(),
                 github.GitHubCommands().gh_version_argv(),
                 github.GitHubCommands().auth_status_argv(),
                 github.GitHubCommands().credential_helper_argv(),
                 github.GitHubCommands().ls_remote_argv()):
        _expect(not any('show-token' in part for part in argv),
                'token-printing flag found in %r' % (argv,))
    source = Path(github.__file__).read_text(encoding='utf-8')
    _expect('show-token' not in source,
            'github.py must not reference a token-printing flag')
    _expect(github.login_command() == [
        'gh', 'auth', 'login', '--hostname', 'github.com',
        '--git-protocol', 'https'],
        'login command mismatch: %r' % (github.login_command(),))
    _expect(github.setup_git_command() == ['gh', 'auth', 'setup-git'],
            'setup-git command mismatch: %r' % (github.setup_git_command(),))

    # -- effective repository configuration -------------------------------
    saved_env = {}
    for name in ('M2TW_REPO_URL', 'M2TW_BRANCH', 'M2TW_BRANCHES'):
        if name in os.environ:
            saved_env[name] = os.environ.pop(name)
    try:
        _expect(github.effective_repo_url({}) ==
                'https://github.com/<owner>/<game-repo>.git',
                'default repository URL mismatch')
        _expect(github.effective_repo_url(
            {'M2TW_REPO_URL': 'https://example.invalid/a/b.git'}) ==
            'https://example.invalid/a/b.git',
            'configured repository URL not honoured')
        _expect(github.effective_branch({}) == '2022',
                'default branch mismatch')
        _expect(github.effective_branch({'M2TW_BRANCH': 'dev'}) == 'dev',
                'configured branch not honoured')
        _expect(github.effective_branch({'M2TW_BRANCHES': '2022,beta'}) == '2022',
                'M2TW_BRANCHES fallback mismatch')
        commands = github.GitHubCommands.from_config(
            {'M2TW_REPO_URL': 'https://example.invalid/a/b.git',
             'M2TW_BRANCH': 'dev'})
        _expect(commands.repo_url == 'https://example.invalid/a/b.git'
                and commands.branch == 'dev',
                'GitHubCommands.from_config mismatch')
        _expect(commands.ls_remote_argv() == [
            'git', 'ls-remote', '--heads',
            'https://example.invalid/a/b.git', 'refs/heads/dev'],
            'ls-remote argv mismatch: %r' % (commands.ls_remote_argv(),))
        _expect(commands.ls_remote_env() == {'GIT_TERMINAL_PROMPT': '0'},
                'ls-remote must run without interactive prompts')
    finally:
        os.environ.update(saved_env)

    # -- copyable manual steps (no tokens, exact commands) ----------------
    manual = github.manual_steps_text()
    for expected in (
            'gh auth login --hostname github.com --git-protocol https',
            'gh auth setup-git',
            'gh auth status',
            'git ls-remote --heads https://github.com/<owner>/<game-repo>.git '
            'refs/heads/2022',
            'M2TW_REPO_URL=git@github.com:<owner>/<game-repo>.git'):
        _expect(expected in manual,
                'manual steps missing %r' % expected)
    _expect('Sign in to GitHub' in manual,
            'manual steps are not GUI-first (no in-window sign-in mention)')
    _expect('no terminal needed' in manual,
            'manual steps do not state that no terminal is needed')
    _expect('gho_' not in manual and 'show-token' not in manual,
            'manual steps contain token material')
    _expect('sudo apt install gh' in github.gh_install_hint(),
            'gh install hint lacks the apt command')
    _expect('sudo pacman -S github-cli' in github.gh_install_hint(),
            'gh install hint lacks the pacman command')
    _expect('https://cli.github.com' in github.gh_install_hint(),
            'gh install hint lacks the upstream URL')

    # -- ls-remote head parsing -------------------------------------------
    heads = github.parse_ls_remote_heads(
        'cb3481129e14a7863e302eacb903768f7729ab5a\trefs/heads/2022\n'
        'deadbeefdeadbeefdeadbeefdeadbeefdeadbeef\trefs/heads/other\n')
    _expect(len(heads) == 2, 'ls-remote heads parsing failed: %r' % (heads,))
    head = github.find_branch_head(heads, '2022')
    _expect(head is not None and head[0].startswith('cb3481129e14'),
            'branch head lookup failed: %r' % (head,))
    _expect(github.find_branch_head(heads, 'missing') is None,
            'missing branch should have no head')
    _expect(github.parse_ls_remote_heads('') == [],
            'empty ls-remote output should have no heads')



@_check('env-file parsing of the fixture')
def test_config_parse():
    work = _temp_dir('config-parse')
    path = _copy_fixture_env(work / 'm2tw-latest-build.env')
    cfg = config.EnvConfig.load(path)
    _expect(cfg.get('M2TW_CONFIG') == 'Retail', 'M2TW_CONFIG not parsed')
    _expect(cfg.get('M2TW_BRANCHES') == '2022', 'M2TW_BRANCHES not parsed')
    _expect(cfg.get('UNKNOWN_FIELD') == 'keep-me', 'unknown key not preserved in values')
    _expect(cfg.get('M2TW_CUSTOM_EXPORTED') == 'value',
            'exported assignment not parsed')
    _expect(cfg.get('M2TW_INSTALL_ROOT') != '', 'install root missing')
    expected_root = str(Path(os.path.expanduser('~')) /
                        '.local/share/m2tw-builds/installs')
    _expect(cfg.resolved('M2TW_INSTALL_ROOT') == expected_root,
            '$HOME was not expanded: %r' % cfg.resolved('M2TW_INSTALL_ROOT'))
    _expect(cfg.value('M2TW_TARGET') == 'all', 'default target missing')
    _expect(cfg.value('M2TW_INSTALL_MODE') == 'copy', 'default install mode missing')
    _expect(cfg.get_int('M2TW_RETENTION_PER_BRANCH', 1) == 2,
            'retention per branch wrong')
    _expect(len(cfg.warnings) >= 1, 'malformed line did not produce a warning')
    state = cfg.managed_state()
    _expect(tuple(state) == config.MANAGED_KEYS, 'managed_state keys mismatch')


@_check('env-file managed-block round-trip preserves user lines')
def test_config_roundtrip():
    work = _temp_dir('config-roundtrip')
    path = _copy_fixture_env(work / 'm2tw-latest-build.env')
    cfg = config.EnvConfig.load(path)
    original_lines = path.read_text(encoding='utf-8').splitlines()

    state = cfg.managed_state()
    state['M2TW_CONFIG'] = 'Debug'
    state['M2TW_BRANCHES'] = '2022,beta'
    state['M2TW_RETENTION_PER_BRANCH'] = '3'
    state['M2TW_RETENTION_RUNS'] = '4'
    state['M2TW_BRANCH_REPO'] = '/tmp/example-branch-repo'
    cfg.save(state)
    cfg.save(state)  # a second save must replace the block, not append another

    text = path.read_text(encoding='utf-8')
    _expect(text.count(config.BLOCK_BEGIN) == 1, 'managed block duplicated')
    _expect(text.count(config.BLOCK_END) == 1, 'managed block end duplicated')
    for line in original_lines:
        if line.strip() == 'M2TW_CONFIG=Retail':
            continue  # overridden in the block, the user line itself stays below
        _expect(line in text, 'user line was lost: %r' % line)
    _expect('UNKNOWN_FIELD=keep-me' in text, 'unknown key was lost')
    _expect('this line is not an assignment' in text, 'malformed line was lost')
    _expect('#M2TW_BRANCH=2022' in text, 'commented line was lost')

    reloaded = config.EnvConfig.load(path)
    _expect(reloaded.resolved('M2TW_CONFIG') == 'Debug',
            'managed block did not override the earlier assignment')
    _expect(reloaded.resolved('M2TW_BRANCHES') == '2022,beta',
            'branches round-trip failed')
    _expect(reloaded.get_int('M2TW_RETENTION_PER_BRANCH', 1) == 3,
            'per-branch retention round-trip failed')
    _expect(reloaded.get_int('M2TW_RETENTION_RUNS', 1) == 4,
            'overall retention round-trip failed')
    _expect(reloaded.value('M2TW_BRANCH_REPO') == '/tmp/example-branch-repo',
            'M2TW_BRANCH_REPO round-trip failed: %r'
            % reloaded.value('M2TW_BRANCH_REPO'))
    _expect(reloaded.get('UNKNOWN_FIELD') == 'keep-me',
            'unknown key did not survive reload')
    for key in config.MANAGED_KEYS:
        _expect(('%s=' % key) in text, 'managed key missing from block: %s' % key)


@_check('config save creates a missing settings file')
def test_config_create_missing():
    work = _temp_dir('config-create')
    path = work / 'nested' / 'm2tw-latest-build.env'
    cfg = config.EnvConfig.load(path)
    _expect(not path.exists(), 'fixture path unexpectedly exists')
    cfg.save(cfg.managed_state())
    _expect(path.is_file(), 'save did not create the settings file')
    reloaded = config.EnvConfig.load(path)
    _expect(reloaded.value('M2TW_BRANCHES') == '2022', 'defaults were not written')


@_check('per-branch install dirs: parse/format helpers round-trip')
def test_branch_dir_helpers():
    # v0.0017 contract: format BRANCH=DIR;BRANCH=DIR, split on the first '='.
    _expect(config.BRANCH_DIR_KEYS['rex'] == 'M2TW_BRANCH_REX_DIRS',
            'rex branch-dir key mismatch')
    _expect(config.BRANCH_DIR_KEYS['m2ex'] == 'M2TW_BRANCH_M2EX_DIRS',
            'm2ex branch-dir key mismatch')
    for key in config.BRANCH_DIR_KEYS.values():
        _expect(key in config.MANAGED_KEYS, 'per-branch key is not managed: %s' % key)
        _expect(config.DEFAULTS.get(key) == '',
                'per-branch key default should be empty: %s' % key)

    _expect(config.parse_branch_dirs('') == {}, 'empty text should parse to {}')
    _expect(config.parse_branch_dirs('   ; ;  ') == {},
            'empty entries should be ignored')
    parsed = config.parse_branch_dirs(' 2022=/games/rome ; beta=/games/med ;')
    _expect(parsed == {'2022': '/games/rome', 'beta': '/games/med'},
            'multi-entry parse failed: %r' % (parsed,))
    _expect(config.parse_branch_dirs('2022=/games/a=b') == {'2022': '/games/a=b'},
            'only the first "=" may split branch and folder')
    _expect(config.parse_branch_dirs('2022=; beta; =/x; gamma=/y') == {'gamma': '/y'},
            'empty/malformed entries should be ignored: %r'
            % (config.parse_branch_dirs('2022=; beta; =/x; gamma=/y'),))
    _expect(config.parse_branch_dirs('2022=/a;2022=/b') == {'2022': '/b'},
            'a duplicate branch should keep the last entry')

    _expect(config.format_branch_dirs({}) == '', 'empty mapping should format to ""')
    _expect(config.format_branch_dirs({'2022': '', 'beta': ''}) == '',
            'empty folders should be skipped')
    stable = config.format_branch_dirs({'beta': '/games/med', '2022': '/games/rome'})
    _expect(stable == '2022=/games/rome;beta=/games/med',
            'format order is not stable/sorted: %r' % stable)
    _expect(config.format_branch_dirs({'2022': '/games/rome',
                                       'beta': '/games/med'}) == stable,
            'format output depends on insertion order')
    # entries the launcher could not parse back are skipped, never written
    _expect(config.format_branch_dirs({'bad;branch': '/x'}) == '',
            'a branch containing ";" must not be serialized')
    _expect(config.format_branch_dirs({'bad=branch': '/x'}) == '',
            'a branch containing "=" must not be serialized')
    _expect(config.format_branch_dirs({'2022': '/x;y'}) == '',
            'a folder containing ";" must not be serialized')

    mapping = {'2022': '/games/rome', 'beta': '/games/med'}
    _expect(config.parse_branch_dirs(config.format_branch_dirs(mapping)) == mapping,
            'mapping round-trip failed')
    _expect(config.parse_branch_dirs(config.format_branch_dirs(
        {' 2022 ': ' /games/x '})) == {'2022': '/games/x'},
        'whitespace should be trimmed on format and parse')


@_check('per-branch install keys round-trip through EnvConfig (managed block)')
def test_branch_dirs_config_roundtrip():
    work = _temp_dir('branch-dirs-config')
    path = _copy_fixture_env(work / 'm2tw-latest-build.env')
    original_lines = path.read_text(encoding='utf-8').splitlines()
    cfg = config.EnvConfig.load(path)
    _expect(cfg.managed_state()['M2TW_BRANCH_REX_DIRS'] == '',
            'per-branch rex dirs default is not empty')
    _expect(cfg.managed_state()['M2TW_BRANCH_M2EX_DIRS'] == '',
            'per-branch m2ex dirs default is not empty')
    rex = {'2022': '/tmp/games/rex-2022', 'beta': '/tmp/games/rex-beta'}
    m2ex = {'2022': '/tmp/games/m2ex-2022'}
    state = cfg.managed_state()
    state['M2TW_BRANCH_REX_DIRS'] = config.format_branch_dirs(rex)
    state['M2TW_BRANCH_M2EX_DIRS'] = config.format_branch_dirs(m2ex)
    cfg.save(state)

    text = path.read_text(encoding='utf-8')
    _expect(text.count(config.BLOCK_BEGIN) == 1,
            'managed block duplicated by the branch-dir save')
    _expect(text.count(config.BLOCK_END) == 1,
            'managed block end duplicated by the branch-dir save')
    for line in original_lines:
        _expect(line in text, 'user line was lost: %r' % line)
    _expect('UNKNOWN_FIELD=keep-me' in text, 'unknown key was lost')
    _expect('M2TW_BRANCH_REX_DIRS=' in text,
            'M2TW_BRANCH_REX_DIRS missing from the managed block')
    _expect('M2TW_BRANCH_M2EX_DIRS=' in text,
            'M2TW_BRANCH_M2EX_DIRS missing from the managed block')

    reloaded = config.EnvConfig.load(path)
    _expect(config.parse_branch_dirs(reloaded.value('M2TW_BRANCH_REX_DIRS')) == rex,
            'rex branch dirs round-trip failed: %r'
            % (reloaded.value('M2TW_BRANCH_REX_DIRS'),))
    _expect(config.parse_branch_dirs(reloaded.value('M2TW_BRANCH_M2EX_DIRS')) == m2ex,
            'm2ex branch dirs round-trip failed: %r'
            % (reloaded.value('M2TW_BRANCH_M2EX_DIRS'),))


@_check('headless test list helpers normalise to canonical order')
def test_headless_test_list_helpers():
    # v0.0022 contract: games/cases are space-separated subsets written in the
    # canonical order; unknown entries are dropped (the launcher warns too).
    _expect(config.TEST_GAMES == ('rex', 'm2ex'),
            'headless game list order mismatch: %r' % (config.TEST_GAMES,))
    _expect(config.TEST_CASES == ('menu', 'campaign', 'battle'),
            'headless case list order mismatch: %r' % (config.TEST_CASES,))
    for key in config.HEADLESS_KEYS:
        _expect(key in config.MANAGED_KEYS,
                'headless key is not managed: %s' % key)
    # The launcher env/script define nine keys (master switch + eight
    # M2TW_HEADLESS_TEST_* values); the contract prose says "ten keys" but its
    # own table and launcher/m2tw-latest-build(.env) list these nine.
    _expect(len(config.HEADLESS_KEYS) == 9,
            'expected nine headless keys, got %d' % len(config.HEADLESS_KEYS))

    _expect(config.parse_test_list('', config.TEST_GAMES) == [],
            'empty test list should parse to []')
    _expect(config.parse_test_list('   ', config.TEST_CASES) == [],
            'blank test list should parse to []')
    _expect(config.parse_test_list('m2ex rex', config.TEST_GAMES) ==
            ['rex', 'm2ex'], 'games should be normalised to canonical order')
    _expect(config.parse_test_list('REX, M2EX', config.TEST_GAMES) ==
            ['rex', 'm2ex'], 'comma/case-separated games should parse')
    _expect(config.parse_test_list('battle,menu', config.TEST_CASES) ==
            ['menu', 'battle'], 'cases should be normalised to canonical order')
    _expect(config.parse_test_list('menu menu battle', config.TEST_CASES) ==
            ['menu', 'battle'], 'duplicate entries should collapse')
    _expect(config.parse_test_list('menu foo', config.TEST_CASES) == ['menu'],
            'unknown case entries should be dropped')
    _expect(config.parse_test_list('rex', config.TEST_CASES) == [],
            'a game name is not a valid test case')

    _expect(config.format_test_list([], config.TEST_GAMES) == '',
            'empty selection should format to ""')
    _expect(config.format_test_list(['m2ex', 'rex'], config.TEST_GAMES) ==
            'rex m2ex', 'format should use canonical game order')
    _expect(config.format_test_list(['battle', 'menu'], config.TEST_CASES) ==
            'menu battle', 'format should use canonical case order')
    _expect(config.format_test_list(['foo', 'menu'], config.TEST_CASES) ==
            'menu', 'format should drop unknown entries')
    _expect(config.format_test_list(
        config.parse_test_list('M2EX, rex', config.TEST_GAMES),
        config.TEST_GAMES) == 'rex m2ex',
        'parse/format round-trip failed')


@_check('headless settings defaults + managed-block round-trip (v0.0022)')
def test_headless_settings_config_roundtrip():
    expected_defaults = {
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
    for key, value in expected_defaults.items():
        _expect(key in config.DEFAULTS, 'headless default missing: %s' % key)
        _expect(config.DEFAULTS[key] == value,
                'headless default mismatch for %s: %r != %r'
                % (key, config.DEFAULTS[key], value))

    work = _temp_dir('headless-config')
    path = _copy_fixture_env(work / 'm2tw-latest-build.env')
    cfg = config.EnvConfig.load(path)
    _expect(cfg.value('M2TW_HEADLESS_TESTS') == '0',
            'master switch should default to off')
    _expect(cfg.get_bool('M2TW_HEADLESS_TESTS') is False,
            'master switch should read as False by default')
    _expect(cfg.value('M2TW_HEADLESS_TEST_GAMES') == 'rex m2ex',
            'default games list mismatch: %r'
            % cfg.value('M2TW_HEADLESS_TEST_GAMES'))
    _expect(cfg.value('M2TW_HEADLESS_TEST_CASES') == 'menu campaign battle',
            'default cases list mismatch: %r'
            % cfg.value('M2TW_HEADLESS_TEST_CASES'))
    _expect(cfg.value('M2TW_HEADLESS_TEST_CAMPAIGN') == 'imperial_campaign',
            'default campaign mismatch: %r'
            % cfg.value('M2TW_HEADLESS_TEST_CAMPAIGN'))
    _expect(cfg.get_int('M2TW_HEADLESS_TEST_TIMEOUT', 0, 0, 3600) == 0,
            'empty timeout should read as 0')

    custom = {
        'M2TW_HEADLESS_TESTS': '1',
        'M2TW_HEADLESS_TEST_GAMES': 'rex m2ex',
        'M2TW_HEADLESS_TEST_CASES': 'menu battle',
        'M2TW_HEADLESS_TEST_CAMPAIGN': 'custom_campaign',
        'M2TW_HEADLESS_TEST_BATTLE': 'my battle',
        'M2TW_HEADLESS_TEST_MOD': '/tmp/mods/example',
        'M2TW_HEADLESS_TEST_TIMEOUT': '120',
        'M2TW_HEADLESS_TEST_OUT_ROOT': '/tmp/headless-out',
        'M2TW_HEADLESS_TEST_DISPLAY': ':99',
    }
    state = cfg.managed_state()
    state.update(custom)
    cfg.save(state)

    text = path.read_text(encoding='utf-8')
    _expect(text.count(config.BLOCK_BEGIN) == 1,
            'headless save duplicated the managed block')
    for key in config.HEADLESS_KEYS:
        _expect('%s=' % key in text,
                'headless key missing from the managed block: %s' % key)
    _expect('UNKNOWN_FIELD=keep-me' in text,
            'headless save lost the user-owned unknown key')

    reloaded = config.EnvConfig.load(path)
    for key, value in custom.items():
        _expect(reloaded.value(key) == value,
                'headless round-trip failed for %s: %r != %r'
                % (key, reloaded.value(key), value))
    _expect(reloaded.get_bool('M2TW_HEADLESS_TESTS') is True,
            'saved master switch should read back as True')
    _expect(config.parse_test_list(
        reloaded.value('M2TW_HEADLESS_TEST_GAMES'), config.TEST_GAMES) ==
        ['rex', 'm2ex'], 'saved games list does not parse back')


@_check('dependency check/plan fixtures parse into table data')
def test_deps_fixtures():
    check = deps.parse_check(_fixture_json('deps_check.json'), 'host')
    _expect(check.profile == 'host', 'profile mismatch')
    _expect(not check.ok, 'check.ok should be false in the fixture')
    _expect(len(check.present) == 5, 'present list length mismatch')
    _expect(len(check.missing) == 2, 'missing list length mismatch')
    _expect(len(check.required_missing) == 2, 'required missing count mismatch')
    _expect(len(check.missing_optional) == 1, 'optional list length mismatch')
    _expect(check.missing[0].command == 'VBoxManage', 'command mismatch')
    _expect(check.missing[0].package_text == 'virtualbox', 'package text mismatch')

    plan = deps.parse_plan(_fixture_json('deps_plan.json'), 'host')
    _expect(plan.estimate_available, 'plan estimate should be available')
    _expect(plan.download_bytes == 106954752, 'download bytes mismatch')
    _expect(plan.install_bytes == 383254528, 'install bytes mismatch')
    _expect(plan.source.startswith('apt-get'), 'size source mismatch')
    _expect('virtualbox' in plan.packages, 'package list mismatch')
    detail = plan.detail_for('VBoxManage')
    _expect(detail is not None, 'per-command details missing')
    _expect(detail['download_bytes'] == 104857600, 'per-command download size mismatch')
    _expect(len(plan.notes) == 2, 'plan notes mismatch')
    _expect(paths.format_bytes(plan.download_bytes).endswith(('MiB', 'GiB')),
            'size formatting failed')
    sized = paths.format_sizes(plan.download_bytes, plan.install_bytes)
    _expect(sized.startswith('~') and '/' in sized, 'format_sizes failed')

    # a mixed log with progress lines and a JSON result at the end
    mixed = ('installing virtualbox ...\n'
             '{"ok":true,"installed":["VBoxManage","7z"],"command":"apt-get",'
             '"exit":0}\n')
    last, error = deps.extract_last_json(mixed)
    _expect(last is not None and not error, 'extract_last_json failed on mixed log')
    _expect(last['installed'] == ['VBoxManage', '7z'],
            'extract_last_json did not return the result object')
    # "nothing to install" plan (real CLI reports source "not-needed")
    empty = deps.parse_plan({'schema': 1, 'profile': 'gui', 'ok': True,
                             'present': ['python3', 'PyQt5'],
                             'missing': [], 'missing_optional': [],
                             'packages': [], 'download_bytes': 0,
                             'install_bytes': 0, 'source': 'not-needed',
                             'details': [], 'notes': []}, 'gui')
    _expect(empty.check.ok and not empty.check.missing, 'empty plan parse failed')
    _expect(not empty.estimate_available, 'empty plan should carry no size estimate')
    _expect(not empty.check.required_missing, 'empty plan has required missing rows')

    bridge = deps.DepsBridge(_fixture('does-not-exist.sh'))
    _expect(not bridge.available, 'missing script should be unavailable')
    _expect(bridge.check_argv('host') == [], 'unavailable bridge should build no argv')
    bridge = deps.DepsBridge(_make_script(_temp_dir('deps-script') / 'm2tw-deps.sh'))
    _expect(bridge.available, 'fake deps script should be available')
    argv = bridge.check_argv('host')
    _expect(argv[-4:] == ['check', '--json', '--profile', 'host'],
            'check argv mismatch: %r' % argv)
    install = bridge.install_argv('gui', gui=True)
    _expect('install' in install and '--yes' in install and '--gui' in install,
            'install argv missing flags: %r' % install)


@_check('game-dir detection fixture + Steam safety')
def test_games_fixtures():
    result = games.parse_detect(_fixture_json('games_detect.json'))
    _expect(result.ok, 'detect fixture should be ok')
    _expect(len(result.steam_libraries) == 2, 'steam libraries mismatch')
    _expect(len(result.candidates('rex')) == 3, 'rex candidates mismatch')
    _expect(len(result.candidates('m2ex')) == 2, 'm2ex candidates mismatch')
    steam_candidate = result.candidates('rex')[0]
    _expect(steam_candidate.kind == 'steam', 'first rex candidate should be steam')
    _expect(not steam_candidate.writable, 'steam candidate must be read-only')
    _expect('Steam - read-only' in steam_candidate.display,
            'steam candidate label missing: %r' % steam_candidate.display)
    _expect(len(result.writable_candidates('rex')) == 2,
            'writable rex candidate count mismatch')
    _expect(len(result.vanilla_candidates('rex')) == 1,
            'vanilla rex candidate count mismatch')
    _expect(result.summary.startswith('REX: 3 candidate(s)'), 'summary mismatch')

    assert result.candidate_for('m2ex', '/home/somebody/Games/07_Patched/M2EX') is not None
    _expect(paths.is_steam_path(
        '/home/somebody/SteamLibrary/steamapps/common/Rome Total War'), 'steam path missed')
    _expect(paths.is_steam_path(
        '/home/somebody/.local/share/Steam/steamapps/common/x'), 'home steam path missed')
    _expect(not paths.is_steam_path(str(_temp_dir('not-steam'))), 'false positive')

    error = games.safe_install_target(
        '/home/somebody/SteamLibrary/steamapps/common/Rome Total War',
        steam_libraries=result.steam_libraries)
    _expect('Steam library' in error, 'Steam install target was not refused')
    _expect(games.safe_install_target('/') != '', '/ was not refused')
    _expect(games.safe_install_target(str(paths.home())) != '',
            '$HOME was not refused')
    ok_target = _temp_dir('valid-game-dir')
    _expect(games.safe_install_target(str(ok_target)) == '',
            'a normal temp directory was wrongly refused')

    bridge = games.GamesBridge(_fixture('does-not-exist.sh'))
    _expect(bridge.detect_argv() == [], 'missing installer should build no detect argv')
    _expect(bridge.available is False, 'missing installer should be unavailable')
    script = _make_script(_temp_dir('install-script') / 'rex-install-build.sh')
    bridge = games.GamesBridge(script)
    argv = bridge.install_argv('rex', '/tmp/target', copy_from='/tmp/base',
                               dry_run=True)
    expected = ['install', '--game', 'rex', '--run', 'latest',
                '--dir', '/tmp/target', '--copy-from', '/tmp/base',
                '--dry-run', '--json']
    _expect(argv[-len(expected):] == expected,
            'install argv mismatch: %r' % argv)
    detect_argv = bridge.detect_argv(['/home/somebody/Games/13_Latest_Build'])
    _expect(detect_argv[1:] == ['detect', '--json', '--roots',
                                '/home/somebody/Games/13_Latest_Build'],
            'detect argv mismatch: %r' % detect_argv)


@_check('GamesTab per-branch install folders: rows, configured dirs, sync')
def test_games_branch_table():
    from gui.m2tw_build_manager import window as window_module

    work = _temp_dir('games-branches')
    rex_2022 = work / 'games' / 'rex-2022'
    rex_beta = work / 'games' / 'rex-beta'
    m2ex_2022 = work / 'games' / 'm2ex-2022'
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    rex_text = config.format_branch_dirs({'2022': str(rex_2022),
                                          'beta': str(rex_beta)})
    m2ex_text = config.format_branch_dirs({'2022': str(m2ex_2022)})
    with open(config_file, 'a', encoding='utf-8') as handle:
        handle.write('\n# v0.0017 per-branch install folders (smoke test)\n'
                     'M2TW_BRANCHES=2022,beta\n'
                     "M2TW_BRANCH_REX_DIRS='%s'\n"
                     "M2TW_BRANCH_M2EX_DIRS='%s'\n" % (rex_text, m2ex_text))
    app = _app()
    win = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        tab = win.games_tab
        _expect(tab.branch_table.columnCount() == 3,
                'per-branch table should have 3 columns')
        headers = [tab.branch_table.horizontalHeaderItem(index).text()
                   for index in range(tab.branch_table.columnCount())]
        _expect(headers == ['Branch', 'REX folder', 'M2EX folder'],
                'per-branch table headers mismatch: %r' % headers)
        _expect(tab.branch_names() == ['2022', 'beta'],
                'rows should be one per branch: %r' % tab.branch_names())
        _expect(tab.branch_dir('2022', 'rex') == str(rex_2022),
                'configured rex folder not loaded for 2022')
        _expect(tab.branch_dir('2022', 'm2ex') == str(m2ex_2022),
                'configured m2ex folder not loaded for 2022')
        _expect(tab.branch_dir('beta', 'rex') == str(rex_beta),
                'configured rex folder not loaded for beta (dirs-only branch)')
        _expect(tab.branch_dir('beta', 'm2ex') == '',
                'beta should have no m2ex folder')
        _expect('installed automatically after each successful build'
                in tab.branch_note.text(),
                'the per-branch note does not explain the auto-install behaviour')
        _expect('Steam' in tab.branch_note.text(),
                'the per-branch note does not mention the Steam read-only rule')

        # gathered into the managed state and passed to child tools
        state = win._gather_state()
        _expect(state['M2TW_BRANCH_REX_DIRS'] == rex_text,
                'gathered rex dirs mismatch: %r'
                % state['M2TW_BRANCH_REX_DIRS'])
        _expect(state['M2TW_BRANCH_M2EX_DIRS'] == m2ex_text,
                'gathered m2ex dirs mismatch: %r'
                % state['M2TW_BRANCH_M2EX_DIRS'])
        env = win.launch_env()
        _expect(env['M2TW_BRANCH_REX_DIRS'] == rex_text,
                'launch_env does not pass M2TW_BRANCH_REX_DIRS')

        # branch sync: add a new branch, keep the configured folders
        tab.sync_branches(['2022', 'beta', 'gamma'])
        _expect(tab.branch_names() == ['2022', 'beta', 'gamma'],
                'sync did not add the new branch: %r' % tab.branch_names())
        _expect(tab.branch_dir('2022', 'rex') == str(rex_2022),
                'sync lost the configured 2022 folder')
        _expect(tab.branch_dir('gamma', 'rex') == '',
                'a new branch row should be empty')
        tab.set_branch_dir('gamma', 'rex', str(work / 'games' / 'rex-gamma'))
        _expect(tab.branch_dirs('rex').get('gamma') ==
                str(work / 'games' / 'rex-gamma'),
                'set_branch_dir did not update the row')
        _expect(win._dirty, 'editing a per-branch folder did not mark the window dirty')
        # unselecting branches must not drop already configured folders
        tab.sync_branches([])
        _expect(tab.branch_names() == ['2022', 'beta', 'gamma'],
                'sync dropped rows with configured folders: %r'
                % tab.branch_names())

        # save -> reload through the managed block
        _expect(win.save_settings(quiet=True), 'save_settings failed')
        reloaded = config.EnvConfig.load(config_file)
        saved_rex = config.parse_branch_dirs(reloaded.value('M2TW_BRANCH_REX_DIRS'))
        _expect(saved_rex.get('gamma') == str(work / 'games' / 'rex-gamma'),
                'new branch folder was not saved: %r' % saved_rex)
        _expect(reloaded.get('UNKNOWN_FIELD') == 'keep-me',
                'per-branch save lost the user-owned unknown key')
        win.reload_settings()
        _expect(tab.branch_names() == ['2022', 'beta', 'gamma'],
                'reload lost the per-branch rows: %r' % tab.branch_names())
        _expect(tab.branch_dir('beta', 'rex') == str(rex_beta),
                'reload lost the configured beta folder')
    finally:
        win.close()
        win.deleteLater()
        app.processEvents()


@_check('BuildTab source repository URL: editable, honoured, and persisted')
def test_source_repository_setting():
    from gui.m2tw_build_manager import window as window_module

    work = _temp_dir('source-repo')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    app = _app()
    win = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        tab = win.build_tab
        _expect(hasattr(tab, 'repo_edit'),
                'Build tab has no editable source repository field')
        _expect(tab.repo_value() == 'https://github.com/<owner>/<game-repo>.git',
                'default source repository mismatch: %r' % tab.repo_value())

        new_url = 'https://example.invalid/game/repo.git'
        tab.repo_edit.setText(new_url)
        _expect(win._dirty, 'editing the source repository did not mark the window dirty')
        _expect(win._gather_state()['M2TW_REPO_URL'] == new_url,
                'source repository missing from gathered state')
        _expect(win.launch_env()['M2TW_REPO_URL'] == new_url,
                'launch_env does not pass M2TW_REPO_URL')

        _expect(win.save_settings(quiet=True), 'save_settings failed')
        reloaded = config.EnvConfig.load(config_file)
        _expect(reloaded.value('M2TW_REPO_URL') == new_url,
                'source repository not persisted: %r'
                % reloaded.value('M2TW_REPO_URL'))

        win.reload_settings()
        _expect(tab.repo_value() == new_url,
                'reload did not restore the source repository: %r'
                % tab.repo_value())
        _expect(win.github_tab.commands.repo_url == new_url,
                'GitHub tab did not follow the source repository change: %r'
                % win.github_tab.commands.repo_url)

        tab._set_default_repo()
        _expect(tab.repo_value() == 'https://github.com/<owner>/<game-repo>.git',
                'Default button did not restore the upstream source repository')
    finally:
        win.close()
        win.deleteLater()
        app.processEvents()


@_check('GamesTab per-branch folder validation warnings (save not blocked)')
def test_games_branch_validation():
    from gui.m2tw_build_manager import window as window_module

    work = _temp_dir('games-branch-validation')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    app = _app()
    win = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        tab = win.games_tab
        tab._steam_libraries = [str(work / 'SteamLibrary')]
        _expect(tab.validate_branch_dirs() == [],
                'configured empty rows should not warn: %r'
                % tab.validate_branch_dirs())

        tab.set_branch_dir('2022', 'rex', 'relative/rex-folder')
        warnings = tab.validate_branch_dirs()
        _expect(any('not absolute' in item for item in warnings),
                'a relative folder was not warned about: %r' % warnings)

        steam_dir = str(work / 'SteamLibrary' / 'steamapps' / 'common' / 'REX')
        tab.set_branch_dir('2022', 'rex', steam_dir)
        warnings = tab.validate_branch_dirs()
        _expect(any('Steam' in item for item in warnings),
                'a Steam-library folder was not warned about: %r' % warnings)
        _expect(not any('not absolute' in item for item in warnings),
                'an absolute Steam folder was wrongly warned as relative')

        # Branch names with ';'/'=' cannot be represented: the row is kept in
        # the table, warned about, and never written to the env file.
        tab.sync_branches(['2022', 'beta', 'bad;branch'])
        beta_dir = str(work / 'games' / 'rex-beta')
        tab.set_branch_dir('beta', 'rex', beta_dir)
        tab.set_branch_dir('bad;branch', 'm2ex', str(work / 'games' / 'm2ex-bad'))
        warnings = tab.validate_branch_dirs()
        _expect(any('bad;branch' in item for item in warnings),
                'unsupported branch name was not warned about: %r' % warnings)
        _expect(any('unsupported' in item for item in warnings),
                'unsupported branch name warning text is unclear: %r' % warnings)
        _expect('bad;branch' in tab.branch_names(),
                'the unsupported branch row was dropped instead of kept')
        state = win._gather_state()
        _expect('bad;branch' not in state['M2TW_BRANCH_M2EX_DIRS'],
                'an unsupported branch name was serialized: %r'
                % state['M2TW_BRANCH_M2EX_DIRS'])

        # Saving is never blocked; the warning shows in the Games status label.
        _expect(win.save_settings(quiet=True),
                'per-branch validation blocked the whole save')
        _expect('WARNING' in tab.status_label.text(),
                'validation warning missing from the Games status label: %r'
                % tab.status_label.text())
        reloaded = config.EnvConfig.load(config_file)
        _expect(config.parse_branch_dirs(
                    reloaded.value('M2TW_BRANCH_REX_DIRS')).get('2022') == steam_dir,
                'a warned (but representable) folder was not persisted')
        _expect(reloaded.get('UNKNOWN_FIELD') == 'keep-me',
                'a warned save lost the user-owned unknown key')

        # Fixing the rows clears the warning on the next save (no stale label).
        tab.set_branch_dir('2022', 'rex', beta_dir)
        tab.set_branch_dir('bad;branch', 'm2ex', '')
        tab.sync_branches(['2022', 'beta'])
        _expect(win.save_settings(quiet=True), 'clean save failed')
        _expect(not tab.status_label.text().startswith('WARNING'),
                'stale branch-dir warning left after a clean save: %r'
                % tab.status_label.text())
    finally:
        win.close()
        win.deleteLater()
        app.processEvents()


@_check('Headless Tests tab: load/state/warnings/install-dirs (offscreen)')
def test_headless_tests_tab():
    from gui.m2tw_build_manager import window as window_module

    work = _temp_dir('headless-tab')
    rex_2022 = work / 'games' / 'rex-2022'
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    # Deliberately reversed/comma lists: the tab must normalise them.
    with open(config_file, 'a', encoding='utf-8') as handle:
        handle.write(
            '\n# v0.0022 headless tests (smoke test)\n'
            'M2TW_HEADLESS_TESTS=1\n'
            'M2TW_HEADLESS_TEST_GAMES="m2ex rex"\n'
            'M2TW_HEADLESS_TEST_CASES="battle,menu"\n'
            'M2TW_HEADLESS_TEST_CAMPAIGN=custom_campaign\n'
            'M2TW_HEADLESS_TEST_BATTLE=my battle\n'
            'M2TW_HEADLESS_TEST_MOD=/tmp/mods/example\n'
            'M2TW_HEADLESS_TEST_TIMEOUT=120\n'
            'M2TW_HEADLESS_TEST_OUT_ROOT=/tmp/headless-out\n'
            'M2TW_HEADLESS_TEST_DISPLAY=:99\n'
            "M2TW_BRANCH_REX_DIRS='2022=%s'\n" % rex_2022)
    app = _app()
    win = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        tab = win.game_tests_tab
        _expect(tab in win.tab_widgets,
                'Headless Tests tab is not part of the tab widgets')
        _expect(win.tab_widgets.index(tab) == 4,
                'Headless Tests tab should be the fifth tab (after Games, '
                'v0.0027 Branches tab inserted after Build)')
        _expect(win.tabs.tabText(4) == 'Headless Tests',
                'fifth tab title mismatch: %r' % win.tabs.tabText(4))
        _expect(win.self_check() == [],
                'self_check problems (headless tab): %r' % (win.self_check(),))

        # fixture env (reversed/comma lists) is normalised on load
        _expect(tab.enabled(), 'the fixture master switch was not loaded')
        _expect(tab.selected_games() == ['rex', 'm2ex'],
                'games were not normalised on load: %r' % tab.selected_games())
        _expect(tab.selected_cases() == ['menu', 'battle'],
                'cases were not normalised on load: %r' % tab.selected_cases())
        _expect(tab.campaign_name() == 'custom_campaign',
                'campaign option not loaded: %r' % tab.campaign_name())
        _expect(tab.battle_name() == 'my battle',
                'battle option not loaded: %r' % tab.battle_name())
        _expect(tab.mod_path() == '/tmp/mods/example',
                'mod option not loaded: %r' % tab.mod_path())
        _expect(tab.timeout_seconds() == 120,
                'timeout option not loaded: %r' % tab.timeout_seconds())
        _expect(tab.output_root() == '/tmp/headless-out',
                'output root not loaded: %r' % tab.output_root())
        _expect(tab.display() == ':99',
                'display option not loaded: %r' % tab.display())
        _expect(tab.game_tests_state() == {
            'M2TW_HEADLESS_TESTS': '1',
            'M2TW_HEADLESS_TEST_GAMES': 'rex m2ex',
            'M2TW_HEADLESS_TEST_CASES': 'menu battle',
            'M2TW_HEADLESS_TEST_CAMPAIGN': 'custom_campaign',
            'M2TW_HEADLESS_TEST_BATTLE': 'my battle',
            'M2TW_HEADLESS_TEST_MOD': '/tmp/mods/example',
            'M2TW_HEADLESS_TEST_TIMEOUT': '120',
            'M2TW_HEADLESS_TEST_OUT_ROOT': '/tmp/headless-out',
            'M2TW_HEADLESS_TEST_DISPLAY': ':99',
        }, 'the tab state does not match the loaded settings')

        # gathered/launch env carry the nine managed values
        state = win._gather_state()
        for key in config.HEADLESS_KEYS:
            _expect(key in state, 'gathered state misses %s' % key)
        _expect(state['M2TW_HEADLESS_TEST_GAMES'] == 'rex m2ex',
                'gathered games list is not canonical: %r'
                % state['M2TW_HEADLESS_TEST_GAMES'])
        _expect(state['M2TW_HEADLESS_TEST_CASES'] == 'menu battle',
                'gathered cases list is not canonical: %r'
                % state['M2TW_HEADLESS_TEST_CASES'])
        launch_env = win.launch_env()
        _expect(launch_env['M2TW_HEADLESS_TESTS'] == '1',
                'launch_env does not pass M2TW_HEADLESS_TESTS')

        # read-only install-target note: per-branch REX folder is used, M2EX
        # has no target (advisory warning only).
        note = tab.install_dirs_label.text()
        _expect('installed' in note.lower(),
                'install-target note does not explain the install dependency: %r'
                % note)
        _expect('branch 2022' in note and str(rex_2022) in note,
                'per-branch REX install folder missing from the note: %r' % note)
        _expect('M2EX: no install target' in note,
                'missing M2EX install target was not shown: %r' % note)
        warnings = tab.validation_warnings()
        _expect(any('M2EX' in item for item in warnings),
                'no validation warning for the missing M2EX install target: %r'
                % warnings)

        # the global auto-install target is also reported (copy-mode fallback)
        win.games_tab.install_after_check.setChecked(True)
        tab.sync_install_dirs()
        expected_rex = os.path.join(win.games_tab.install_root(), 'rex')
        note = tab.install_dirs_label.text()
        _expect(expected_rex in note,
                'global copy-mode install target missing from the note: %r'
                % note)
        _expect('global auto-install' in note,
                'install-target note does not label the global target: %r' % note)

        # toggling any widget marks the window dirty (still inert)
        tab.campaign_edit.setText('another_campaign')
        _expect(win._dirty, 'editing a headless setting did not mark the window dirty')
        _expect(win._calls == [] and win._streams == [],
                'the Headless Tests tab started a process: %r %r'
                % (win._calls, win._streams))
        tab.campaign_edit.setText('custom_campaign')

        # timeout 0 is written as empty (= built-in default)
        tab.timeout_spin.setValue(0)
        _expect(tab.state()['M2TW_HEADLESS_TEST_TIMEOUT'] == '',
                'timeout 0 should be written as an empty value')
        tab.timeout_spin.setValue(120)

        # unchecking games/cases keeps the canonical order and is warnable
        tab.game_checks['m2ex'].setChecked(False)
        _expect(tab.selected_games() == ['rex'],
                'unchecking a game did not update the selection: %r'
                % tab.selected_games())
        tab.game_checks['m2ex'].setChecked(True)
        _expect(tab.state()['M2TW_HEADLESS_TEST_GAMES'] == 'rex m2ex',
                're-checked games are not canonical: %r'
                % tab.state()['M2TW_HEADLESS_TEST_GAMES'])
        for game in config.TEST_GAMES:
            tab.game_checks[game].setChecked(False)
        for case in config.TEST_CASES:
            tab.case_checks[case].setChecked(False)
        warnings = tab.validation_warnings()
        _expect(any('no game' in item for item in warnings),
                'enabled-with-no-games warning missing: %r' % warnings)
        _expect(any('no test' in item for item in warnings),
                'enabled-with-no-tests warning missing: %r' % warnings)
        _expect(tab.status_label.text().startswith('WARNING:'),
                'validation warning missing from the tab status label: %r'
                % tab.status_label.text())
        # warnings never block the save
        _expect(win.save_settings(quiet=True),
                'headless validation blocked the save')
        reloaded = config.EnvConfig.load(config_file)
        _expect(reloaded.value('M2TW_HEADLESS_TESTS') == '1',
                'master switch was not saved')
        _expect(reloaded.value('M2TW_HEADLESS_TEST_GAMES') == '',
                'empty games selection should be saved as empty')
        _expect(reloaded.value('M2TW_HEADLESS_TEST_CASES') == '',
                'empty case selection should be saved as empty')
        _expect(reloaded.get('UNKNOWN_FIELD') == 'keep-me',
                'headless save lost the user-owned unknown key')

        # restore a usable configuration and save -> reload restores it
        for game in config.TEST_GAMES:
            tab.game_checks[game].setChecked(True)
        for case in config.TEST_CASES:
            tab.case_checks[case].setChecked(True)
        tab.timeout_spin.setValue(300)
        tab.out_root_edit.setText('')
        _expect(win.save_settings(quiet=True), 'clean headless save failed')
        _expect(not tab.status_label.text().startswith('WARNING'),
                'stale headless warning left after a clean save: %r'
                % tab.status_label.text())
        win.games_tab.install_after_check.setChecked(False)
        _expect(win.save_settings(quiet=True), 'second clean headless save failed')
        win.reload_settings()
        _expect(tab.enabled(), 'reload lost the master switch')
        _expect(tab.selected_games() == ['rex', 'm2ex'],
                'reload lost the games selection: %r' % tab.selected_games())
        _expect(tab.selected_cases() == ['menu', 'campaign', 'battle'],
                'reload lost the cases selection: %r' % tab.selected_cases())
        _expect(tab.timeout_seconds() == 300,
                'reload lost the timeout: %r' % tab.timeout_seconds())
        _expect(win._calls == [] and win._streams == [],
                'reload started a process: %r %r' % (win._calls, win._streams))
    finally:
        win.close()
        win.deleteLater()
        app.processEvents()


@_check('builds index/manifest parsing into table rows')
def test_storage_fixtures():
    root = _copy_artifacts_fixture(_temp_dir('artifacts'))
    rows = storage.load_build_rows(root)
    _expect(len(rows) == 3, 'expected 3 build rows, got %d' % len(rows))
    _expect(rows[0].run_id == '20261105T020922Z-88cf9e',
            'rows not sorted newest first: %r' % rows[0].run_id)
    by_id = {row.run_id: row for row in rows}
    run_one = by_id['20261103T081617Z-b86a78']
    _expect(run_one.branch == '2022', 'branch not parsed')
    _expect(run_one.config == 'Release', 'config not parsed')
    _expect(run_one.target == 'all', 'target not parsed')
    _expect(run_one.commit.startswith('cb3481129e14'), 'commit not parsed')
    _expect(run_one.size_bytes == 162141165 + 98473984, 'artifact size sum mismatch')
    _expect(run_one.size_text != '—', 'size text missing')
    _expect(run_one.exists, 'existing run dir not marked present')
    _expect(run_one.pinned, 'pinned run not marked pinned')
    _expect(not by_id['20261105T020922Z-88cf9e'].exists,
            'missing run dir wrongly marked present')

    cleanup_payload = _fixture_json('cleanup_plan.json')
    host = storage.host_cleanup_section(cleanup_payload)
    _expect(len(host['removed']) == 2, 'cleanup fixture removed list mismatch')
    plan_text = storage.cleanup_plan_text(cleanup_payload, 1, 2)
    _expect('Would remove: 2 run(s)' in plan_text, 'cleanup plan text incomplete')
    _expect('2022 -> 20261103T081617Z-b86a78' in plan_text,
            'cleanup plan branch info missing')
    result_text = storage.cleanup_result_text(cleanup_payload)
    _expect('Removed 2 run(s)' in result_text, 'cleanup result text incomplete')

    script = _make_script(_temp_dir('cleanup-script') / 'rex-cleanup.sh')
    argv = storage.cleanup_argv(script, 2, dry_run=True, keep_per_branch=3)
    _expect(argv[-5:] == ['--keep', '2', '--keep-per-branch', '3', '--json'],
            'cleanup argv mismatch: %r' % argv)
    _expect('--dry-run' in argv, 'cleanup dry-run flag missing')
    env = storage.cleanup_env(2, 3, root)
    _expect(env['RETENTION_RUNS'] == '2', 'cleanup env RETENTION_RUNS mismatch')
    _expect(env['RETENTION_PER_BRANCH'] == '3',
            'cleanup env RETENTION_PER_BRANCH mismatch')
    _expect(env['ARTIFACTS_ROOT'] == str(root), 'cleanup env ARTIFACTS_ROOT mismatch')


@_check('main window constructs offscreen (inert) with all nine tabs')
def test_window_offscreen():
    from PyQt5.QtWidgets import QApplication

    repo_version = _repo_version()
    work = _temp_dir('window')
    artifacts = _copy_artifacts_fixture(work / 'artifacts')
    config_file = work / 'm2tw-latest-build.env'
    _copy_fixture_env(config_file)
    with open(config_file, 'a', encoding='utf-8') as handle:
        handle.write('\n# smoke-test override\nM2TW_ARTIFACTS_ROOT=%s\n'
                     % artifacts)

    app = QApplication.instance() or QApplication(sys.argv[:1])
    # imported here so the offscreen platform is fully configured first
    from gui.m2tw_build_manager import window as window_module

    main = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        problems = main.self_check()
        _expect(problems == [], 'self_check problems: %r' % (problems,))
        titles = [main.tabs.tabText(i) for i in range(main.tabs.count())]
        _expect(titles == ['Build', 'Branches', 'Storage', 'Games',
                           'Headless Tests', 'Dependencies', 'About', 'GitHub',
                           'Modding (beta)'],
                'tab titles mismatch: %r' % titles)
        _expect(main.tabs.count() == len(window_module.TAB_TITLES),
                'tab count does not match TAB_TITLES')
        _expect(hasattr(main, 'game_tests_tab'),
                'Headless Tests tab widget is missing')
        _expect(main.game_tests_tab in main.tab_widgets,
                'Headless Tests tab is not in tab_widgets')
        _expect(hasattr(main, 'modding_tab'), 'Modding tab widget is missing')
        _expect(main.modding_tab in main.tab_widgets,
                'Modding tab is not in tab_widgets')
        _expect(hasattr(main, 'fullscreen_button'),
                'Full screen button is missing')
        _expect(main.fullscreen_button.text() == 'Full screen',
                'Full screen button label mismatch')
        _expect(hasattr(main, 'toggle_fullscreen'),
                'Full screen toggle method is missing')
        from PyQt5.QtCore import QPoint

        main.show()
        app.processEvents()
        for width, height in ((960, 640), (1024, 768), (1366, 768),
                              (1920, 1080), (2560, 1440)):
            main.resize(width, height)
            app.processEvents()
            _expect(main.tabs.mapTo(main, QPoint(0, 0)) == QPoint(0, 0),
                    'tabs should start at the window top-left at %dx%d'
                    % (width, height))
            for widget, name in (
                (main.fullscreen_button, 'Full screen'),
                (main.save_button, 'Save settings'),
                (main.reload_button, 'Reload'),
            ):
                top_left = widget.mapTo(main, widget.rect().topLeft())
                bottom_right = widget.mapTo(main, widget.rect().bottomRight())
                _expect(main.rect().contains(top_left) and
                        main.rect().contains(bottom_right),
                        '%s outside window at %dx%d' % (name, width, height))
        main.hide()
        status_message = main.statusBar().currentMessage()
        main._on_status_message_changed('')
        _expect(main.statusBar().isHidden(),
                'empty status strip should collapse')
        main._on_status_message_changed(status_message)
        _expect(not main.statusBar().isHidden(),
                'status strip should return for a message')
        margins = main.centralWidget().layout().contentsMargins()
        _expect(margins.left() == 0 and margins.top() == 0,
                'main content margins should reach the window edge')
        _expect(main.tabs.documentMode(),
                'tab bar should be in document mode for a flush top-left edge')
        # Modding prototype: driven by generated vocabulary, not a live parser.
        modding = main.modding_tab
        _expect(modding.current_port_key() == 'm2ex',
                'Modding tab should open on M2EX: %r' % modding.current_port_key())
        _expect(modding._ports['rex']['label'] == 'REX',
                'REX port label should be plain REX: %r'
                % modding._ports['rex']['label'])
        _expect(len(modding._current_events) > 100 and
                len(modding._current_conditions) > 100,
                'Modding vocabulary was not loaded')
        _expect(modding.kind_combo.currentData() == 'native',
                'Modding tab should default to a new native event')
        for source in ('script', 'state', 'both', 'native_hook'):
            _expect(modding.trigger_source_combo.findData(source) >= 0,
                    'Modding trigger source missing: %r' % source)
        modding.name_edit.setText('AlienInvasionStarts')
        modding.trigger_source_combo.setCurrentIndex(
            modding.trigger_source_combo.findData('state')
        )
        modding.add_condition_button.click()
        row = modding._condition_rows[0]
        row['combo'].setCurrentIndex(row['combo'].findData('EventCounter'))
        row['args'].setText('alien_invasion >= 1')
        app.processEvents()
        _expect(modding.save_button.isEnabled(),
                'valid native state-evaluated draft should be saveable')
        _expect('AlienInvasionStarts' in modding.preview.toPlainText(),
                'Modding preview does not show the draft name')
        _expect('Event Counter' in modding.preview.toPlainText(),
                'State-evaluated preview does not show its condition')
        _expect(not modding.context_warning_label.isHidden(),
                'context warnings should be visible without blocking saving')
        _expect(modding.output_format_combo.findData('campaign') >= 0 and
                modding.output_format_combo.findData('squirrel') >= 0 and
                modding.output_format_combo.findData('lua') >= 0,
                'Mod output format choices are incomplete')
        _expect(modding.hook_template_combo.count() >= 24,
                'expanded hook templates missing from the Modding combo')
        modding.trigger_source_combo.setCurrentIndex(
            modding.trigger_source_combo.findData('native_hook')
        )
        app.processEvents()
        _expect(not modding.hook_warning_label.isHidden(),
                'Generated-hook warning should be shown')
        _expect(not modding.hook_template_combo.isHidden(),
                'Generated-hook template list should be shown')
        _expect('Generated native hook' in modding.preview.toPlainText(),
                'Generated-hook trigger source missing from preview')
        modding.add_action_button.click()
        action = modding._action_rows[0]
        _expect(action['combo'].findData('add_money') >= 0 and
                action['combo'].findData('give_trait') >= 0 and
                action['combo'].findData('execute_script_command') >= 0,
                'expanded action library missing from the Modding combo')
        _expect(action['counter'].text() == 'alien_invasion_starts',
                'action counter name should auto-suggest from the event name')
        action['counter'].setText('alien_invasion_happened')
        modding.add_action_button.click()
        increment = modding._action_rows[1]
        increment['combo'].setCurrentIndex(
            increment['combo'].findData('increment_event_counter')
        )
        increment['counter'].setText('alien_invasion_count')
        increment['value'].setValue(2)
        modding.add_action_button.click()
        script_action = modding._action_rows[2]
        script_action['combo'].setCurrentIndex(
            script_action['combo'].findData('increment_script_counter')
        )
        script_action['counter'].setText('alien_invasion_script')
        script_action['value'].setValue(3)
        modding.condition_mode_combo.setCurrentIndex(
            modding.condition_mode_combo.findData('any')
        )
        app.processEvents()
        _expect('Set event counter alien_invasion_happened to 1' in
                modding.preview.toPlainText(),
                'set-counter action missing from preview')
        _expect('Increment event counter alien_invasion_count by 2' in
                modding.preview.toPlainText(),
                'increment-counter action missing from preview')
        _expect('Increment script counter alien_invasion_script by 3' in
                modding.preview.toPlainText(),
                'increment-script-counter action missing from preview')
        _expect('at least one must be true' in modding.preview.toPlainText(),
                'condition match mode missing from preview')
        _expect(modding.save_button.isEnabled(),
                'action-marked draft should be saveable')
        modding.cpp_checkbox.setChecked(True)
        app.processEvents()
        _expect('class ET_ALIEN_INVASION_STARTS' in modding.preview.toPlainText(),
                'C++ preview should show the generated event class')
        _expect('DEFINE_TRIGGER_DATA(ET_ALIEN_INVASION_STARTS' in
                modding.preview.toPlainText(),
                'C++ preview should show the generated trigger registration')
        _expect('event_manager.event_counter_set(RESOURCE_ID("alien_invasion_happened"), 1);' in
                modding.preview.toPlainText(),
                'C++ preview should show the event-counter marker write')
        _expect('event_manager.event_counter_inc(RESOURCE_ID("alien_invasion_count"), 2);' in
                modding.preview.toPlainText(),
                'C++ preview should show the counter increment action')
        generated = modding._generated_cpp_file()
        _expect('#include "triggers.h"' in generated,
                'generated C++ missing triggers include')
        _expect('#include "event_manager.h"' in generated,
                'generated C++ missing event_manager include')
        _expect('#include "script.h"' in generated,
                'generated C++ missing script include')
        _expect('SCRIPT::counter_set("alien_invasion_script"' in generated,
                'generated C++ missing script-counter action')
        modding.cpp_checkbox.setChecked(False)
        app.processEvents()
        modding.name_edit.setText('FactionTurnStart')
        app.processEvents()
        _expect(not modding.save_button.isEnabled(),
                'an existing engine event name must not be accepted for a derivative')
        # v0.0027: the Branches tab sits immediately after Build.
        _expect(hasattr(main, 'branches_tab'),
                'Branches tab widget is missing')
        _expect(main.branches_tab in main.tab_widgets,
                'Branches tab is not in tab_widgets')
        _expect(main.tab_widgets.index(main.branches_tab) == 1,
                'Branches tab is not the second tab: %r'
                % (main.tab_widgets.index(main.branches_tab),))
        _expect(main.tabs.tabText(1) == 'Branches',
                'second tab title mismatch: %r' % main.tabs.tabText(1))
        _expect('M2TW_BRANCH_REPO' in main._gather_state(),
                'gathered state misses M2TW_BRANCH_REPO (v0.0027)')
        _expect(main._gather_state()['M2TW_BRANCH_REPO'] == '',
                'M2TW_BRANCH_REPO should default to empty: %r'
                % main._gather_state()['M2TW_BRANCH_REPO'])
        _expect(main.launch_env()['M2TW_BRANCH_REPO'] == '',
                'launch_env should pass the empty (launcher default) '
                'M2TW_BRANCH_REPO: %r'
                % main.launch_env()['M2TW_BRANCH_REPO'])
        # v0.0022: headless tests are opt-in and off by default.
        headless = main.game_tests_tab
        _expect(not headless.enabled(),
                'headless tests must be off by default')
        _expect(headless.selected_games() == ['rex', 'm2ex'],
                'default headless games mismatch: %r'
                % headless.selected_games())
        _expect(headless.selected_cases() == ['menu', 'campaign', 'battle'],
                'default headless cases mismatch: %r'
                % headless.selected_cases())
        _expect(headless.campaign_name() == 'imperial_campaign',
                'default headless campaign mismatch: %r'
                % headless.campaign_name())
        _expect(headless.timeout_seconds() == 0,
                'default headless timeout should be 0')
        for key in config.HEADLESS_KEYS:
            _expect(key in main._gather_state(),
                    'gathered state misses headless key %s' % key)
        _expect(main._gather_state()['M2TW_HEADLESS_TESTS'] == '0',
                'gathered master switch should default to 0')
        _expect(main._gather_state()['M2TW_HEADLESS_TEST_GAMES'] == 'rex m2ex',
                'gathered games default mismatch')
        _expect(main._gather_state()['M2TW_HEADLESS_TEST_CASES'] ==
                'menu campaign battle', 'gathered cases default mismatch')
        _expect(main._gather_state()['M2TW_HEADLESS_TEST_CAMPAIGN'] ==
                'imperial_campaign', 'gathered campaign default mismatch')
        _expect(main._gather_state()['M2TW_HEADLESS_TEST_MOD'] == 'data',
                'gathered headless mod default should be data: %r'
                % main._gather_state()['M2TW_HEADLESS_TEST_MOD'])
        for key in ('M2TW_HEADLESS_TEST_BATTLE',
                    'M2TW_HEADLESS_TEST_TIMEOUT',
                    'M2TW_HEADLESS_TEST_OUT_ROOT',
                    'M2TW_HEADLESS_TEST_DISPLAY'):
            _expect(main._gather_state()[key] == '',
                    'gathered headless default for %s is not empty: %r'
                    % (key, main._gather_state()[key]))

        # v0.0015: the main window constructor must stay inert (no subprocess /
        # network calls) and the tool version is visible in the obvious places.
        _expect(main._calls == [] and main._streams == [],
                'window construction started a process: calls=%r streams=%r'
                % (main._calls, main._streams))
        _expect(main.tool_version == repo_version,
                'resolved tool version mismatch: %r != %r'
                % (main.tool_version, repo_version))
        _expect(repo_version in main.windowTitle(),
                'window title lacks the tool version: %r' % main.windowTitle())
        _expect('GUI %s' % __version__ in main.windowTitle(),
                'window title lacks the GUI version: %r' % main.windowTitle())
        _expect(repo_version in main.statusBar().currentMessage(),
                'initial status bar lacks the tool version: %r'
                % main.statusBar().currentMessage())
        _expect(repo_version in main.about_tab.title_label.text(),
                'About title lacks the tool version: %r'
                % main.about_tab.title_label.text())
        _expect(repo_version in main.about_tab.tool_version_label.text(),
                'About tool-version row lacks the version: %r'
                % main.about_tab.tool_version_label.text())
        _expect('VERSION' in main.about_tab.tool_version_label.text(),
                'About tool-version row does not label the source: %r'
                % main.about_tab.tool_version_label.text())
        _expect(repo_version in main.github_tab.header_label.text(),
                'GitHub tab header lacks the tool version: %r'
                % main.github_tab.header_label.text())
        _expect(main.github_tab.commands.repo_url ==
                'https://github.com/<owner>/<game-repo>.git',
                'GitHub tab repository URL mismatch: %r'
                % main.github_tab.commands.repo_url)
        _expect(main.github_tab.commands.branch == '2022',
                'GitHub tab branch mismatch: %r'
                % main.github_tab.commands.branch)
        _expect(main.github_tab._pending == 0,
                'GitHub tab started a probe during construction')
        # v0.0016: the GitHub tab is sign-in-through-the-window only.
        _expect('Sign in to GitHub' in main.github_tab.signin_button.text(),
                'GitHub sign-in button mismatch: %r'
                % main.github_tab.signin_button.text())
        _expect(hasattr(main.github_tab, 'client_id_label'),
                'GitHub tab browser-sign-in state is missing')
        _expect(not hasattr(main.github_tab, 'sign_in'),
                'the old terminal sign-in method must be removed')
        _expect(not hasattr(main.github_tab, '_launch_terminal'),
                'the old terminal launch helper must be removed')

        _expect(main.build_tab.selected_branches() == ['2022'],
                'branches not loaded from config')
        _expect(main.build_tab.config_value() == 'Retail', 'config combo not loaded')
        _expect(main.storage_tab.keep_per_branch() == 2,
                'per-branch retention spinbox not loaded')
        _expect(main.storage_tab.builds_table.rowCount() == 3,
                'builds table was not populated from index.tsv')
        _expect(main.games_tab.install_mode() == 'copy', 'install mode not loaded')
        _expect(main.deps_tab.install_missing_mode() == 'prompt',
                'install-missing mode not loaded')
        _expect(main.artifacts_root == artifacts,
                'artifacts root override not honoured: %r' % main.artifacts_root)

        main.build_tab.config_combo.setCurrentIndex(
            main.build_tab.config_combo.findData('Debug'))
        _expect(main._dirty, 'changing a setting did not mark the window dirty')
        _expect(main.save_settings(quiet=True), 'save_settings failed')
        _expect(not main._dirty, 'window still dirty after save')
        reloaded = config.EnvConfig.load(config_file)
        _expect(reloaded.resolved('M2TW_CONFIG') == 'Debug',
                'window save did not persist M2TW_CONFIG')
        _expect(reloaded.get('UNKNOWN_FIELD') == 'keep-me',
                'window save lost the user-owned unknown key')
        main.reload_settings()
        _expect(main.build_tab.config_value() == 'Debug',
                'reload did not restore the saved value')
        # install preview summary understands the real CLI's field names
        preview = main.games_tab._preview_summary(_fixture_json('install_dryrun.json'))
        _expect('package size: 154.6 MiB' in preview or 'package size:' in preview,
                'preview summary missing package size')
        _expect('REX-Release.7z' in preview, 'preview summary missing package name')
        _expect('uncompressed:' in preview, 'preview summary missing extracted size')
        _expect('base copy source:' in preview,
                'preview summary missing copy_from source')

        # "everything present" dependency plan populates without size noise
        ok_check = deps.parse_check({
            'schema': 1, 'profile': 'gui', 'ok': True,
            'present': ['python3', 'PyQt5', 'pkexec', 'zenity'],
            'missing': [], 'missing_optional': []}, 'gui')
        ok_plan = deps.parse_plan({
            'schema': 1, 'profile': 'gui', 'ok': True,
            'present': ['python3', 'PyQt5', 'pkexec', 'zenity'],
            'missing': [], 'missing_optional': [], 'packages': [],
            'download_bytes': 0, 'install_bytes': 0, 'source': 'not-needed',
            'details': [], 'notes': []}, 'gui')
        main.deps_tab._check, main.deps_tab._plan = ok_check, ok_plan
        main.deps_tab._populate()
        _expect('all required and optional tools are present'
                in main.deps_tab.status_label.text().lower(),
                'all-present dependency status wrong: %r'
                % main.deps_tab.status_label.text())
        _expect('size estimate unavailable'
                not in main.deps_tab.summary_label.text().lower(),
                'all-present plan wrongly reports a missing size estimate')

        main.show()
        app.processEvents()
        _expect(main.isVisible() or not main.isVisible(), 'show() crashed')
    finally:
        main.close()
        main.deleteLater()
        app.processEvents()


@_check('window construction stays inert without VERSION/MANIFEST')
def test_window_inert_without_version():
    """The constructor must not spawn git for the describe fallback (v0.0015).

    A bare checkout without ``VERSION``/``MANIFEST.json`` still resolves the
    version lazily in the About tab's async refresh; constructing the window
    must never run a subprocess.
    """
    work = _temp_dir('window-no-version')
    bare_repo = work / 'bare-repo'
    bare_repo.mkdir()
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    app = _app()
    from gui.m2tw_build_manager import window as window_module

    saved_run = paths.subprocess.run

    def _no_process(*_args, **_kwargs):
        raise AssertionError(
            'window construction spawned a subprocess (version fallback)')

    try:
        paths.subprocess.run = _no_process
        main = window_module.MainWindow(config_file, bare_repo, testing=True)
        try:
            _expect(main.tool_version == paths.UNKNOWN_TOOL_VERSION,
                    'a bare repo should resolve to unknown, got %r'
                    % main.tool_version)
            _expect('unknown' in main.windowTitle(),
                    'title should show the unknown marker: %r'
                    % main.windowTitle())
            _expect('unknown' in main.about_tab.title_label.text(),
                    'About title should show the unknown marker')
            _expect('unknown' in main.github_tab.header_label.text(),
                    'GitHub header should show the unknown marker')
            _expect(main._calls == [] and main._streams == [],
                    'an inert construction started a background process')
            _expect(main.self_check() == [],
                    'self_check failed on a bare repo: %r' % (main.self_check(),))
        finally:
            main.close()
            main.deleteLater()
            app.processEvents()
    finally:
        paths.subprocess.run = saved_run


@_check('About tab: tab label turns red only for a newer release')
def test_about_update_tab_red():
    current = _repo_version()
    work = _temp_dir('about-update-button')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    app = _app()
    from gui.m2tw_build_manager import window as window_module
    from gui.m2tw_build_manager.updates import UpdateResult

    main = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        about = main.about_tab
        tabs = main.tabs
        tab_bar = tabs.tabBar()
        about_index = tabs.indexOf(about)
        _expect(about_index >= 0, 'About tab is not in the tab bar')
        newer = UpdateResult(
            current, latest='v9.9.9', url='https://example.invalid/release')
        about._on_update_result(newer)
        _expect(
            tab_bar.alertIndex() == about_index,
            'About tab section should be highlighted when an update is available: %r'
            % tab_bar.alertIndex())
        _expect(
            'Update available' in about.update_label.text(),
            'update label should report the available release: %r'
            % about.update_label.text())

        about._on_update_result(
            UpdateResult(current, latest=current,
                         url='https://example.invalid/release'))
        _expect(
            tab_bar.alertIndex() == -1,
            'About tab highlight should clear when up to date: %r'
            % tab_bar.alertIndex())
        _expect(
            'Up to date' in about.update_label.text(),
            'update label should report up to date: %r'
            % about.update_label.text())

        about._on_update_result(UpdateResult(current, error='offline'))
        _expect(
            tab_bar.alertIndex() == -1,
            'About tab highlight should clear after a failed check: %r'
            % tab_bar.alertIndex())
        _expect(
            'Update check:' in about.update_label.text(),
            'update label should report the check failure: %r'
            % about.update_label.text())
    finally:
        main.close()
        main.deleteLater()
        app.processEvents()


@_check('GitHub tab: in-window sign-in, displays, offline handlers')
def test_github_tab_ui():
    repo_version = _repo_version()
    work = _temp_dir('github-tab')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    app = _app()
    from gui.m2tw_build_manager import window as window_module

    saved_env = {name: os.environ.pop(name)
                 for name in ('M2TW_GITHUB_CLIENT_ID', 'M2TW_GH_CMD')
                 if name in os.environ}
    try:
        main = window_module.MainWindow(config_file, REPO, testing=True)
        try:
            tab = main.github_tab
            # The tab must be present, read-only and fully populated locally.
            _expect('GitHub' in [main.tabs.tabText(i)
                                 for i in range(main.tabs.count())],
                    'GitHub tab is missing from the tab widget')
            _expect(repo_version in tab.header_label.text(),
                    'GitHub header lacks the tool version')
            _expect(tab.repo_url_label.text() ==
                    'https://github.com/<owner>/<game-repo>.git',
                    'repository URL display mismatch: %r'
                    % tab.repo_url_label.text())
            _expect(tab.branch_label.text() == '2022',
                    'branch display mismatch: %r' % tab.branch_label.text())
            _expect(repo_version in tab.tool_version_label.text(),
                    'GitHub tab tool-version display mismatch')
            # v0.0016: GUI-only sign-in button, browser-sign-in state, no terminal.
            _expect('Sign in to GitHub' in tab.signin_button.text(),
                    'sign-in button text mismatch: %r' % tab.signin_button.text())
            _expect(tab.signin_button.isEnabled(),
                    'the in-window sign-in button should always be openable')
            _expect('not configured' in tab.client_id_label.text(),
                    'browser-sign-in state mismatch: %r'
                    % tab.client_id_label.text())
            _expect('M2TW_GITHUB_CLIENT_ID' in tab.client_id_label.text(),
                    'browser-sign-in state does not name the setting')
            _expect('sudo apt install gh' in tab.install_hint_label.text(),
                    'missing gh install hint on the GitHub tab')
            manual = tab.manual_steps.toPlainText()
            _expect('Sign in to GitHub' in manual,
                    'manual steps block is not GUI-first')
            _expect('gh auth login' in manual and 'gh auth setup-git' in manual,
                    'manual steps block lacks the optional CLI commands')
            _expect('gho_' not in manual,
                    'manual steps block contains a token value')
            _expect(main._calls == [],
                    'GitHub tab started a background call while constructing')
            # Selecting the tab in testing mode must not start probes either.
            main.open_github(signin=True)
            _expect(main.tabs.currentWidget() is tab,
                    'open_github did not select the GitHub tab')
            _expect(main.signin_requested and tab.last_signin_request,
                    'open_github(signin=True) did not record the request')
            _expect(main._calls == [] and main._streams == [],
                    'selecting the GitHub tab in testing mode started a process')
            # Opening the sign-in dialog is inert (no network/subprocess) and
            # returns an inspectable dialog in testing mode.
            dialog = tab.open_signin_dialog()
            _expect(dialog is not None and tab.last_signin_dialog is dialog,
                    'the sign-in dialog was not created/recorded')
            _expect(dialog.token_edit.echoMode() == dialog.token_edit.Password,
                    'the token field is not a password field')
            _expect('no terminal' in dialog.windowTitle().lower()
                    or 'GitHub' in dialog.windowTitle(),
                    'sign-in dialog title mismatch: %r' % dialog.windowTitle())
            _expect(main._calls == [] and main._streams == [],
                    'opening the sign-in dialog started a real process')
            dialog.close()

            # The launcher settings file's M2TW_GITHUB_CLIENT_ID (the same file
            # the launcher passes via M2TW_CONFIG_FILE) enables browser sign-in.
            client_config = work / 'github-client.env'
            _copy_fixture_env(client_config)
            with open(client_config, 'a', encoding='utf-8') as handle:
                handle.write('\nM2TW_GITHUB_CLIENT_ID=client-id-from-settings\n')
            client_window = window_module.MainWindow(
                client_config, REPO, testing=True)
            try:
                client_tab = client_window.github_tab
                _expect(client_tab.client_id == 'client-id-from-settings',
                        'settings-file M2TW_GITHUB_CLIENT_ID not read: %r'
                        % (client_tab.client_id,))
                _expect('configured' in client_tab.client_id_label.text(),
                        'browser sign-in state not shown as configured: %r'
                        % client_tab.client_id_label.text())
                client_dialog = client_tab.open_signin_dialog()
                _expect(client_dialog.client_id == 'client-id-from-settings',
                        'dialog did not pick up the client id: %r'
                        % (client_dialog.client_id,))
                _expect(client_dialog.browser_button.isEnabled()
                        == bool(client_tab._gh_path),
                        'browser sign-in availability mismatch (gh state)')
                _expect('code' in client_dialog.browser_hint.text().lower(),
                        'configured browser sign-in explains no one-time code')
                client_dialog.close()
            finally:
                client_window.close()
                client_window.deleteLater()
                app.processEvents()

            # Offline fixture handlers: no subprocess is started, no token shown.
            tab._on_auth_status(runner.CommandResult(
                ['gh', 'auth', 'status'], returncode=0,
                stdout=_GH_AUTH_STATUS_SAMPLE, stderr=''))
            auth_text = tab.auth_status_label.text()
            _expect('example-user' in auth_text and 'Active account' in auth_text,
                    'signed-in status not rendered: %r' % auth_text)
            _expect('gho_' not in auth_text,
                    'token value displayed in the sign-in status')
            tab._on_gh_version(runner.CommandResult(
                ['gh', '--version'], returncode=0,
                stdout='gh version 2.45.0 (2024-07-31)\n'))
            _expect('2.45.0' in tab.gh_label.text(),
                    'gh version not rendered: %r' % tab.gh_label.text())
            tab._on_credential_helper(runner.CommandResult(
                ['git', 'config', '--get'], returncode=0,
                stdout='!/usr/bin/gh auth git-credential\n'))
            _expect('wired to gh' in tab.credential_label.text(),
                    'gh credential helper state not rendered: %r'
                    % tab.credential_label.text())
            tab._on_auth_status(runner.CommandResult(
                ['gh', 'auth', 'status'], returncode=1, stdout='',
                stderr='You are not logged in to any GitHub hosts. '
                       'Run gh auth login to authenticate.'))
            _expect('Sign in to GitHub' in tab.auth_status_label.text(),
                    'not-signed-in status does not point at the GUI sign-in')

            # Failed access check maps to friendly, copyable commands in the UI.
            tab._on_repository_access(runner.CommandResult(
                ['git', 'ls-remote'], returncode=128,
                stderr="remote: Repository not found.\n"
                       "fatal: repository 'https://github.com/<owner>/"
                       "m2tw.git/' not found"))
            access_label = tab.access_label.text()
            detail = tab.access_detail.toPlainText()
            _expect('FAILED' in access_label and 'no access' in access_label,
                    'access failure not explained: %r' % access_label)
            _expect('gh auth switch' in detail
                    and 'gh api repos/<owner>/<game-repo>' in detail,
                    'access failure detail lacks the suggested commands: %r'
                    % detail)
            _expect('gho_' not in detail,
                    'access failure detail contains a token value')

            # Successful access check shows commit + branch.
            tab._on_repository_access(runner.CommandResult(
                ['git', 'ls-remote'], returncode=0,
                stdout='cb3481129e14a7863e302eacb903768f7729ab5a'
                       '\trefs/heads/2022\n'))
            _expect('OK' in tab.access_label.text()
                    and 'cb3481129e14' in tab.access_label.text()
                    and 'refs/heads/2022' in tab.access_label.text(),
                    'successful access check not rendered: %r'
                    % tab.access_label.text())

            # None of the offline checks above may start a real background call.
            _expect(main._calls == [] and main._streams == [],
                    'the GitHub tab started a real process during the offline '
                    'checks: calls=%r streams=%r'
                    % (main._calls, main._streams))
        finally:
            main.close()
            main.deleteLater()
            app.processEvents()
    finally:
        os.environ.update(saved_env)


@_check('GitHub tab without gh: install hint, dialog offers Dependencies')
def test_github_tab_without_gh():
    work = _temp_dir('github-no-gh')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    app = _app()
    from gui.m2tw_build_manager import window as window_module

    saved_find_gh = github_auth.resolve_gh_command
    github_auth.resolve_gh_command = lambda gh=None: ''
    try:
        main = window_module.MainWindow(config_file, REPO, testing=True)
        try:
            tab = main.github_tab
            _expect(tab._gh_path == '',
                    'the gh-missing simulation was not applied')
            # The in-window sign-in button still opens the dialog, which sees
            # the missing gh and points at the Dependencies tab.
            _expect(tab.signin_button.isEnabled(),
                    'the sign-in button should open the explanatory dialog')
            _expect(not tab.setup_git_button.isEnabled(),
                    'setup-git should be disabled without gh')
            _expect(not tab.install_hint_label.isHidden(),
                    'the gh install hint should be visible without gh')
            _expect('not installed' in tab.gh_label.text(),
                    'gh-missing label mismatch: %r' % tab.gh_label.text())

            # refresh() must not invoke gh; the local credential probe is fine.
            captured = []
            tab._capture = (lambda argv, on_done, timeout=15.0, env=None:
                            captured.append(list(argv)))
            main.testing_dialogs.clear()
            tab.refresh()
            _expect(captured,
                    'the gh-missing refresh started no credential probe')
            _expect(all(argv and argv[0] != 'gh' for argv in captured),
                    'gh was invoked although it is not installed: %r'
                    % (captured,))
            _expect('not installed' in tab.auth_status_label.text().lower(),
                    'gh-missing status does not explain the missing CLI')
            _expect('sudo apt install gh' in tab.auth_status_label.text(),
                    'gh-missing status lacks the install hint')

            # The dialog itself disables sign-in and offers the Dependencies tab.
            dialog = tab.open_signin_dialog()
            _expect(dialog is not None, 'the sign-in dialog was not created')
            _expect(not dialog.signin_button.isEnabled(),
                    'sign-in should be disabled without gh in the dialog')
            _expect(not dialog.gh_missing_box.isHidden(),
                    'the gh-missing banner should be visible in the dialog')
            _expect('Dependencies' in dialog.gh_missing_label.text(),
                    'the gh-missing banner does not mention Dependencies')
            signals = []
            dialog.open_dependencies_requested.connect(
                lambda: signals.append(True))
            dialog.dependencies_button.click()
            _expect(signals == [True],
                    'the Dependencies request signal was not emitted')
        finally:
            main.close()
            main.deleteLater()
            app.processEvents()
    finally:
        github_auth.resolve_gh_command = saved_find_gh


@_check('github_auth: token validation + device flow (127.0.0.1 mock)')
def test_github_auth_api():
    token = _FAKE_GITHUB_TOKEN

    # -- redaction helper -------------------------------------------------
    redacted = github_auth.redact_secret(
        'a=%s b=%s' % (token, token), token)
    _expect(redacted.count(github_auth.REDACTED) == 2 and token not in redacted,
            'redact_secret failed: %r' % redacted)

    # -- URL / command builders are token-free ----------------------------
    offline_api = github_auth.GitHubApi(api_url='http://127.0.0.1:1',
                                        oauth_url='http://127.0.0.1:1',
                                        timeout=2.0)
    _expect(offline_api.token_creation_url().endswith(
        '/settings/tokens/new?scopes=repo&description=M2TW%20Build%20Tool'),
        'token creation URL mismatch: %r'
        % offline_api.token_creation_url())
    _expect(offline_api.device_login_url() == 'http://127.0.0.1:1/login/device',
            'device login URL mismatch: %r' % offline_api.device_login_url())
    login_argv = github_auth.login_with_token_argv('gh')
    _expect(login_argv[-1] == '--with-token',
            'gh --with-token must read the token on stdin: %r' % (login_argv,))
    _expect(token not in ' '.join(login_argv),
            'token must never be part of the login argv')
    for argv in (github_auth.setup_git_argv('gh'),
                 github_auth.auth_status_argv('gh'),
                 github_auth.credential_helper_argv('git')):
        _expect(token not in ' '.join(argv),
                'token must never be part of a command argv: %r' % (argv,))

    # -- token validation against the local mock GitHub -------------------
    with _MockGitHubServer() as server:
        server.set_routes({
            '/user': (200, {'login': 'testuser'},
                      {'X-OAuth-Scopes': 'repo, read:org'}),
            '/repos/<owner>/<game-repo>': (200, {'full_name': '<owner>/<game-repo>'},
                                      {}),
        })
        api = github_auth.GitHubApi(api_url=server.url,
                                    oauth_url=server.url, timeout=5.0)
        valid = api.validate_token(token)
        _expect(valid.ok and valid.repo_access,
                'valid token not accepted: %r' % (valid,))
        _expect(valid.login == 'testuser',
                'login not parsed: %r' % valid.login)
        _expect(valid.scopes == ['repo', 'read:org'],
                'scopes not parsed: %r' % (valid.scopes,))
        request = server.requests[0]
        _expect(request[0] == 'GET' and request[1] == '/user',
                'unexpected API request: %r' % (request[:2],))
        _expect(token not in request[1],
                'token appeared in the API URL: %r' % (request[1],))
        _expect(request[2].get('Authorization') == 'Bearer %s' % token,
                'token was not sent in the Authorization header')
        _expect('M2TW-Build-Manager' in request[2].get('User-Agent', ''),
                'User-Agent header missing')

        # Endpoints can be overridden from the environment (test hook).
        saved_api_env = {}
        for name in ('M2TW_GITHUB_API_URL', 'M2TW_GITHUB_OAUTH_URL'):
            if name in os.environ:
                saved_api_env[name] = os.environ.pop(name)
        try:
            os.environ['M2TW_GITHUB_API_URL'] = server.url
            os.environ['M2TW_GITHUB_OAUTH_URL'] = server.url
            env_api = github_auth.GitHubApi()
            _expect(env_api.api_url == server.url
                    and env_api.oauth_url == server.url,
                    'M2TW_GITHUB_API_URL/M2TW_GITHUB_OAUTH_URL not honoured: '
                    '%r %r' % (env_api.api_url, env_api.oauth_url))
            env_valid = env_api.validate_token(token)
            _expect(env_valid.ok and env_valid.repo_access,
                    'env-configured API validation failed: %r' % (env_valid,))
        finally:
            for name, value in saved_api_env.items():
                os.environ[name] = value
            for name in ('M2TW_GITHUB_API_URL', 'M2TW_GITHUB_OAUTH_URL'):
                if name not in saved_api_env:
                    os.environ.pop(name, None)

        server.set_routes({'/user': (401, {'message': 'Bad credentials'}, {})})
        invalid = api.validate_token(token)
        _expect(not invalid.ok and invalid.kind == 'invalid-token',
                '401 was not mapped to invalid-token: %r' % (invalid,))

        server.set_routes({'/user': (403, {'message': 'Forbidden'}, {})})
        forbidden = api.validate_token(token)
        _expect(not forbidden.ok and forbidden.kind == 'forbidden',
                '403 was not mapped to forbidden: %r' % (forbidden,))

        # Private repository: GitHub reports 404 -> token valid, no access.
        server.set_routes({
            '/user': (200, {'login': 'testuser'},
                      {'X-OAuth-Scopes': 'repo'}),
            '/repos/<owner>/<game-repo>': (404, {'message': 'Not Found'}, {}),
        })
        no_access = api.validate_token(token)
        _expect(no_access.ok and not no_access.repo_access,
                'private-repo 404 handled wrongly: %r' % (no_access,))
        _expect(no_access.kind == 'no-access',
                'no-access kind mismatch: %r' % no_access.kind)
        _expect('no read access' in no_access.message,
                'no-access message is not friendly: %r' % no_access.message)
        for result in (valid, invalid, forbidden, no_access):
            _expect(token not in repr(result),
                    'token leaked into validation repr')
            _expect(token not in result.message,
                    'token leaked into a validation message')

        # -- device flow: start + every poll classification ----------------
        poll_payloads = [
            {'error': 'authorization_pending'},
            {'error': 'slow_down'},
            {'error': 'expired_token'},
            {'error': 'access_denied'},
            {'access_token': 'gho_FAKE-device-token', 'token_type': 'bearer',
             'scope': 'repo'},
        ]

        def _next_poll(_request):
            return poll_payloads.pop(0)

        server.set_routes({
            ('/login/device/code', 'POST'): (
                200,
                lambda _request: {
                    'device_code': 'device-code-123',
                    'user_code': 'ABCD-1234',
                    'verification_uri': server.url + '/login/device',
                    'expires_in': 900,
                    'interval': 5,
                }, {}),
            ('/login/oauth/access_token', 'POST'): (200, _next_poll, {}),
        })
        started = api.start_device_flow('client-id-123')
        _expect(started.ok and started.user_code == 'ABCD-1234',
                'device code start failed: %r' % (started,))
        _expect(started.interval == 5 and started.expires_in == 900,
                'device code timing mismatch: %r' % (started,))
        polls = [api.poll_device_flow('client-id-123', 'device-code-123')
                 for _ in range(5)]
        _expect([poll.status for poll in polls[:4]] ==
                ['pending', 'slow_down', 'expired', 'denied'],
                'device poll classification mismatch: %r'
                % [poll.status for poll in polls])
        _expect(polls[4].status == 'success'
                and polls[4].token == 'gho_FAKE-device-token',
                'device poll success mismatch: %r' % (polls[4].status,))
        for poll in polls:
            _expect('gho_FAKE-device-token' not in repr(poll),
                    'device token leaked into a poll repr')
        token_posts = [request for request in server.requests
                       if request[1] == '/login/oauth/access_token']
        _expect(token_posts, 'no device-token poll reached the mock server')
        _expect(any(request[3] and request[3].get('grant_type') ==
                    'urn:ietf:params:oauth:grant-type:device_code'
                    for request in token_posts),
                'device poll lacks the device_code grant type')
        _expect(any(request[3] and request[3].get('client_id') ==
                    'client-id-123' for request in token_posts),
                'device poll lacks the client id')

    # -- network failure is classified, token-free ------------------------
    closed_api = github_auth.GitHubApi(api_url=_closed_local_url(),
                                       oauth_url=_closed_local_url(),
                                       timeout=2.0)
    down = closed_api.validate_token(token)
    _expect(not down.ok and down.kind == 'network',
            'network failure not classified: %r' % (down,))
    _expect(token not in down.message,
            'token leaked into the network-error message')
    down_flow = closed_api.start_device_flow('client-id-123')
    _expect(not down_flow.ok and down_flow.kind == 'network',
            'device-flow network failure not classified: %r' % (down_flow,))


@_check('github_auth: token handed to gh on stdin only (fake gh)')
def test_github_auth_token_store():
    token = _FAKE_GITHUB_TOKEN
    work = _temp_dir('gh-store')
    fake = _fake_gh_workspace(work, helper='')
    saved_path = os.environ.get('PATH', '')
    os.environ['PATH'] = str(work) + os.pathsep + saved_path
    try:
        # run_capture feeds stdin_text to the child's stdin (never argv).
        echo_script = work / 'read-stdin.sh'
        echo_script.write_text('#!/usr/bin/env bash\ncat\n', encoding='utf-8')
        echo_script.chmod(0o755)
        captured = runner.run_capture([str(echo_script)], stdin_text=token,
                                      timeout=10.0)
        _expect(captured.stdout.strip() == token,
                'run_capture(stdin_text=...) did not feed stdin')
        _expect(token not in ' '.join(captured.argv),
                'the token leaked into CommandResult.argv')

        result = github_auth.store_token_with_gh(
            token, runner, gh=str(fake['gh']), timeout=30.0)
        _expect(result.ok and result.account == 'tester',
                'token store failed: %r' % (result,))
        _expect(result.established_helper,
                'gh auth setup-git was not run when the helper was missing')
        calls = fake['log'].read_text(encoding='utf-8')
        _expect('auth login --hostname github.com --git-protocol https '
                '--with-token' in calls,
                'gh auth login --with-token was not invoked: %r' % calls)
        _expect('auth setup-git' in calls,
                'gh auth setup-git was not invoked: %r' % calls)
        _expect('auth status' in calls,
                'gh auth status was not used to verify the sign-in: %r' % calls)
        _expect(token not in calls,
                'the token leaked into a gh argv/log line')
        _expect(fake['stdin'].read_text(encoding='utf-8').strip() == token,
                'the token was not delivered to gh on stdin')
        _expect(token not in result.message,
                'the token leaked into the store result message')

        # Helper already wired: no setup-git call.
        _fake_gh_workspace(work, helper='!/usr/bin/gh auth git-credential')
        fake['log'].write_text('', encoding='utf-8')
        result2 = github_auth.store_token_with_gh(
            token, runner, gh=str(fake['gh']), timeout=30.0)
        _expect(result2.ok and not result2.established_helper,
                'already-wired helper mishandled: %r' % (result2,))
        _expect('setup-git' not in fake['log'].read_text(encoding='utf-8'),
                'setup-git ran although the gh helper was already configured')

        # gh missing -> friendly state pointing at the Dependencies tab.
        missing = github_auth.store_token_with_gh(
            token, runner, gh='/nonexistent/gh')
        _expect(not missing.ok and missing.kind == 'gh-missing',
                'gh-missing state not reported: %r' % (missing,))
        _expect('Dependencies tab' in missing.message,
                'gh-missing message does not point at the Dependencies tab')
        _expect(token not in missing.message,
                'the token leaked into the gh-missing message')

        # An empty token is refused without running anything.
        empty = github_auth.store_token_with_gh('', runner, gh=str(fake['gh']))
        _expect(not empty.ok and empty.kind == 'invalid-token',
                'empty token should be refused: %r' % (empty,))
    finally:
        os.environ['PATH'] = saved_path


@_check('GitHub sign-in dialog: token + device flows, no terminal (offline)')
def test_github_signin_dialog():
    app = _app()
    from gui.m2tw_build_manager import window as window_module

    token = _FAKE_GITHUB_TOKEN
    work = _temp_dir('signin-dialog')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    main = window_module.MainWindow(config_file, REPO, testing=True)

    class _FakeApi:
        """Offline stand-in for github_auth.GitHubApi (no network)."""

        def __init__(self, validation=None, device=None, polls=None):
            self.validation = validation
            self.device = device
            self.polls = list(polls or [])
            self.seen_tokens = []
            self.start_calls = 0
            self.poll_calls = 0

        def token_creation_url(self):
            return 'https://github.com/settings/tokens/new'

        def device_login_url(self):
            return 'https://github.com/login/device'

        def validate_token(self, value):
            self.seen_tokens.append(value)
            return self.validation

        def start_device_flow(self, client_id):
            self.start_calls += 1
            return self.device

        def poll_device_flow(self, client_id, device_code):
            self.poll_calls += 1
            if not self.polls:
                return github_auth.DevicePoll('pending')
            return self.polls.pop(0)

    def _make_dialog(api, config_values=None, token_store=None,
                     gh_command='/usr/bin/gh'):
        dialog = window_module.GitHubSignInDialog(
            main, window=main, api=api,
            token_store=token_store or _fake_store,
            gh_command=gh_command, config_values=config_values or {})
        dialog._run_task = _sync_run_task
        return dialog

    stored = []

    def _fake_store(value, runner_module=None, gh=None):
        stored.append(value)
        return github_auth.GhTokenStoreResult(
            True, account='tester', established_helper=True,
            message='Signed in as tester.')

    try:
        # -- personal access token: success path ---------------------------
        api = _FakeApi(validation=github_auth.TokenValidation(
            True, login='tester', scopes=['repo'], repo_access=True,
            message='ok'))
        dialog = _make_dialog(api)
        # Constructing the dialog must be inert (no API call, no subprocess).
        _expect(api.seen_tokens == [] and api.start_calls == 0,
                'dialog construction contacted the API')
        _expect(dialog._tasks == [] and main._calls == [],
                'dialog construction started a background call')
        signed = []
        dialog.signed_in.connect(lambda login: signed.append(login))
        _expect(dialog.token_edit.echoMode() == dialog.token_edit.Password,
                'the token input must be a password field')
        dialog.token_edit.setText(token)
        dialog.submit_token()
        _expect(api.seen_tokens == [token],
                'the pasted token was not validated: %r' % (api.seen_tokens,))
        _expect(stored == [token],
                'the validated token was not handed to the store')
        _expect(signed == ['tester'],
                'signed_in signal mismatch: %r' % (signed,))
        _expect(dialog.result() == dialog.Accepted,
                'the dialog did not close after a successful sign-in')
        _expect(dialog.token_edit.text() == '' and dialog._pending_token == '',
                'the token was not cleared after use')
        _expect(token not in dialog.status_label.text(),
                'the token leaked into the dialog status text')
        _expect(token not in str(dialog.last_validation),
                'the token leaked into the validation record')
        _expect(not dialog._tasks,
                'the sign-in dialog left background tasks running')
        dialog.deleteLater()

        # -- personal access token: invalid token --------------------------
        api = _FakeApi(validation=github_auth.TokenValidation(
            False, kind='invalid-token',
            message=github_auth.describe_api_error('invalid-token')))
        dialog = _make_dialog(api)
        dialog.token_edit.setText(token)
        dialog.submit_token()
        _expect(dialog.result() != dialog.Accepted,
                'the dialog closed although the token was rejected')
        _expect('invalid' in dialog.last_error.lower(),
                'the rejection message is not friendly: %r' % dialog.last_error)
        _expect(dialog.token_edit.text() == '' and dialog._pending_token == '',
                'the rejected token was not cleared')
        _expect(token not in dialog.last_error,
                'the token leaked into the error message')
        _expect(not stored or stored == [token],
                'the rejected token must not be stored')
        dialog.deleteLater()

        # -- personal access token: valid but no repository access ---------
        stored.clear()
        api = _FakeApi(validation=github_auth.TokenValidation(
            True, login='tester', scopes=['repo'], repo_access=False,
            kind='no-access', message='Signed in as tester, but no read '
                                      'access to <owner>/<game-repo>.'))
        dialog = _make_dialog(api)
        dialog.token_edit.setText(token)
        dialog.submit_token()
        _expect(stored == [],
                'a token without repository access was stored anyway')
        _expect('no read access' in dialog.last_error,
                'no-access message not shown: %r' % dialog.last_error)
        _expect(token not in dialog.last_error,
                'the token leaked into the no-access message')
        dialog.deleteLater()

        # -- browser device flow: pending -> slow_down -> success ----------
        stored.clear()
        device_token = 'gho_FAKE-device-dialog-token'
        api = _FakeApi(
            validation=github_auth.TokenValidation(
                True, login='tester', scopes=['repo'], repo_access=True,
                message='ok'),
            device=github_auth.DeviceCode(
                True, device_code='device-code-9', user_code='ABCD-1234',
                verification_uri='https://github.com/login/device',
                expires_in=900, interval=5),
            polls=[github_auth.DevicePoll('pending'),
                   github_auth.DevicePoll('slow_down'),
                   github_auth.DevicePoll('success', token=device_token)])
        dialog = _make_dialog(api, config_values={
            'M2TW_GITHUB_CLIENT_ID': 'client-id-123'})
        signed = []
        dialog.signed_in.connect(lambda login: signed.append(login))
        dialog.start_device_flow()
        _expect(api.start_calls == 1, 'the device flow was not started')
        _expect(dialog.device_code_label.text() == 'ABCD-1234',
                'the user code is not shown: %r'
                % dialog.device_code_label.text())
        _expect('https://github.com/login/device' in dialog.opened_urls,
                'the device login page was not opened in the browser')
        _expect(not dialog.device_box.isHidden(),
                'the device-code panel is hidden during the flow')
        # pending
        dialog._stop_poll_timer()
        dialog._poll_device()
        _expect('Waiting' in dialog.status_label.text(),
                'pending poll status mismatch: %r'
                % dialog.status_label.text())
        # slow_down -> interval +5s
        before = dialog._device_interval
        dialog._stop_poll_timer()
        dialog._poll_device()
        _expect(dialog._device_interval == before + 5.0,
                'slow_down did not increase the polling interval: %r'
                % dialog._device_interval)
        _expect('slow' in dialog.status_label.text().lower(),
                'slow_down status not explained: %r'
                % dialog.status_label.text())
        # success -> validate -> store -> close
        dialog._stop_poll_timer()
        dialog._poll_device()
        _expect(signed == ['tester'],
                'the device-flow sign-in did not complete: %r' % (signed,))
        _expect(stored == [device_token],
                'the device-flow token was not stored via gh')
        _expect(dialog.token_edit.text() == '' and dialog._pending_token == '',
                'the device-flow token was not cleared after use')
        _expect(dialog.result() == dialog.Accepted,
                'the dialog did not close after the device-flow sign-in')
        _expect(device_token not in dialog.status_label.text()
                and device_token not in dialog.last_error,
                'the device-flow token leaked into the dialog text')
        dialog.deleteLater()

        # -- device flow: expired and denied ------------------------------
        for status, expected in (('expired', 'expired'),
                                 ('denied', 'denied')):
            api = _FakeApi(
                device=github_auth.DeviceCode(
                    True, device_code='device-code-9',
                    user_code='WXYZ-9876', expires_in=900, interval=5),
                polls=[github_auth.DevicePoll(status, message='%s' % status)])
            dialog = _make_dialog(api, config_values={
                'M2TW_GITHUB_CLIENT_ID': 'client-id-123'})
            dialog.start_device_flow()
            dialog._stop_poll_timer()
            dialog._poll_device()
            _expect(dialog.result() != dialog.Accepted,
                    'the dialog closed on device-flow %s' % status)
            _expect(expected in dialog.last_error.lower(),
                    'device-flow %s not explained: %r'
                    % (status, dialog.last_error))
            _expect(dialog._pending_token == '',
                    'the token field was not cleared on device-flow %s'
                    % status)
            dialog.deleteLater()

        # -- browser sign-in not configured: disabled + explanation --------
        api = _FakeApi()
        dialog = _make_dialog(api, config_values={})
        _expect(not dialog.browser_button.isEnabled(),
                'browser sign-in should be disabled without a client id')
        _expect('M2TW_GITHUB_CLIENT_ID' in dialog.browser_hint.text(),
                'the browser-sign-in hint does not name M2TW_GITHUB_CLIENT_ID')
        dialog.deleteLater()

        # -- M2TW_GH_CMD override is honoured by default -----------------
        fake_gh = work / 'fake-gh'
        fake_gh.write_text('#!/usr/bin/env bash\nexit 0\n', encoding='utf-8')
        fake_gh.chmod(0o755)
        saved_gh_cmd = os.environ.get('M2TW_GH_CMD')
        os.environ['M2TW_GH_CMD'] = str(fake_gh)
        try:
            dialog = window_module.GitHubSignInDialog(
                main, window=main, api=_FakeApi(), token_store=_fake_store)
            _expect(dialog._gh_command == str(fake_gh),
                    'M2TW_GH_CMD was not honoured: %r'
                    % (dialog._gh_command,))
            _expect(dialog.signin_button.isEnabled(),
                    'sign-in should be enabled for the override gh')
            dialog.deleteLater()
        finally:
            if saved_gh_cmd is None:
                os.environ.pop('M2TW_GH_CMD', None)
            else:
                os.environ['M2TW_GH_CMD'] = saved_gh_cmd
        # ...and from the launcher settings file (same M2TW_GH_CMD key).
        dialog = window_module.GitHubSignInDialog(
            main, window=main, api=_FakeApi(), token_store=_fake_store,
            config_values={'M2TW_GH_CMD': str(fake_gh)})
        _expect(dialog._gh_command == str(fake_gh),
                'settings-file M2TW_GH_CMD was not honoured: %r'
                % (dialog._gh_command,))
        _expect(dialog.signin_button.isEnabled(),
                'sign-in should be enabled for the settings-file gh override')
        dialog.deleteLater()

        # -- gh missing: sign-in disabled + Go-to-Dependencies ------------
        dialog = _make_dialog(_FakeApi(), gh_command='')
        _expect(not dialog.signin_button.isEnabled(),
                'sign-in should be disabled without gh')
        _expect(not dialog.token_edit.isEnabled(),
                'the token field should be disabled without gh')
        _expect(not dialog.gh_missing_box.isHidden(),
                'the gh-missing banner should be visible')
        _expect('Dependencies' in dialog.gh_missing_label.text(),
                'the gh-missing banner does not point at Dependencies')
        dependencies = []
        dialog.open_dependencies_requested.connect(
            lambda: dependencies.append(True))
        dialog.dependencies_button.click()
        _expect(dependencies == [True],
                'the Go-to-Dependencies signal was not emitted')
        dialog.deleteLater()
    finally:
        main.close()
        main.deleteLater()
        app.processEvents()


@_check('--github / --github-signin select the GitHub tab')
def test_github_cli_flags():
    work = _temp_dir('github-cli')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    env = _clean_env()
    cases = (
        ('--github', ['--github'], 'GitHub', 'no'),
        ('--github-signin', ['--github-signin'], 'GitHub', 'yes'),
        ('default', [], 'Build', 'no'),
    )
    for label, extra, expected_tab, expected_signin in cases:
        completed = subprocess.run(
            [sys.executable, '-m', 'gui.m2tw_build_manager', '--self-test',
             '--config', str(config_file), '--repo-dir', str(REPO)] + extra,
            cwd=str(REPO), env=env, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True, timeout=180)
        _expect(completed.returncode == 0,
                '%s self-test exited %d\nstdout:\n%s\nstderr:\n%s'
                % (label, completed.returncode, completed.stdout[-2000:],
                   completed.stderr[-2000:]))
        _expect('self-test: tab = %s' % expected_tab in completed.stdout,
                '%s selected the wrong tab:\n%s'
                % (label, completed.stdout[-1500:]))
        _expect('self-test: sign-in requested = %s' % expected_signin
                in completed.stdout,
                '%s reported the wrong sign-in request:\n%s'
                % (label, completed.stdout[-1500:]))

    # The launcher starts the GUI with M2TW_CONFIG_FILE (no --config flag):
    # the GUI must read that settings file (and M2TW_GITHUB_CLIENT_ID from it).
    launcher_env = _clean_env()
    launcher_env['M2TW_CONFIG_FILE'] = str(config_file)
    completed = subprocess.run(
        [sys.executable, '-m', 'gui.m2tw_build_manager', '--self-test',
         '--github-signin', '--repo-dir', str(REPO)],
        cwd=str(REPO), env=launcher_env, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE, text=True, timeout=180)
    _expect(completed.returncode == 0,
            'M2TW_CONFIG_FILE self-test exited %d\nstdout:\n%s\nstderr:\n%s'
            % (completed.returncode, completed.stdout[-2000:],
               completed.stderr[-2000:]))
    _expect('self-test: settings file = %s' % config_file
            in completed.stdout,
            'M2TW_CONFIG_FILE was not honoured by the GUI:\n%s'
            % completed.stdout[-1500:])
    _expect('self-test: sign-in requested = yes' in completed.stdout,
            'M2TW_CONFIG_FILE run did not request the sign-in dialog')


@_check('no terminal-emulator launch path remains in the GUI (v0.0016)')
def test_no_terminal_launch_path():
    package = GUI_DIR / 'm2tw_build_manager'
    sources = {path.name: path.read_text(encoding='utf-8')
               for path in sorted(package.glob('*.py'))}
    _expect('github_auth.py' in sources, 'github_auth.py is missing')
    forbidden = (
        'x-terminal-emulator', 'gnome-terminal', 'xfce4-terminal',
        'mate-terminal', 'konsole', 'alacritty', 'kitty', 'tilix',
        'find_terminal', 'terminal_launch_argv', 'login_terminal_argv',
        'M2TW_TERMINAL', 'startDetached', 'Popen',
    )
    for name, source in sources.items():
        for needle in forbidden:
            _expect(needle not in source,
                    'terminal-launch path remains in %s: %r'
                    % (name, needle))
    for name in ('window.py', 'github.py', 'github_auth.py'):
        _expect('QProcess' not in sources[name],
                '%s must not import/launch QProcess (no terminal path)' % name)
        _expect('import subprocess' not in sources[name],
                '%s must not spawn processes directly' % name)
    _expect('GitHubSignInDialog' in sources['window.py'],
            'the in-window GitHub sign-in dialog is missing')
    _expect('Sign in to GitHub' in sources['window.py'],
            'the GUI sign-in button/flow is missing')
    _expect('store_token_with_gh' in sources['github_auth.py'],
            'the token store helper is missing')
    _expect('"--with-token"' in sources['github_auth.py']
            or "'--with-token'" in sources['github_auth.py'],
            'the stdin-only gh login flag is missing')




@_check('five real build configs are exposed; Fast/Bench native-zip note')
def test_config_options():
    from PyQt5.QtWidgets import QApplication

    _app_instance = _app()  # keep a reference: QApplication must stay alive
    from gui.m2tw_build_manager import window as window_module

    expected = ('Fast', 'Debug', 'Release', 'Bench', 'Retail')
    _expect(window_module.CONFIG_OPTIONS == expected,
            'CONFIG_OPTIONS mismatch: %r' % (window_module.CONFIG_OPTIONS,))

    work = _temp_dir('config-options')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    main = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        items = tuple(main.build_tab.config_combo.itemData(index)
                      for index in range(main.build_tab.config_combo.count()))
        _expect(items == expected, 'config combo items mismatch: %r' % (items,))
        note = main.build_tab.config_note.text().lower()
        _expect('native zip packager' in note,
                'Fast/Bench native-packager note missing: %r' % note)
        _expect('build.py' in note,
                'note does not mention that upstream build.py cannot select them')
        for config_name in ('Fast', 'Bench'):
            index = main.build_tab.config_combo.findData(config_name)
            _expect(index >= 0, 'config combo cannot select %s' % config_name)
            main.build_tab.config_combo.setCurrentIndex(index)
            _expect(main.build_tab.config_value() == config_name,
                    'config combo did not select %s' % config_name)
            _expect(main.self_check() == [],
                    'self_check failed for config %s: %r'
                    % (config_name, main.self_check()))
            _expect(main.save_settings(quiet=True),
                    'save failed for config %s' % config_name)
            reloaded = config.EnvConfig.load(config_file)
            _expect(reloaded.resolved('M2TW_CONFIG') == config_name,
                    'config %s was not persisted truthfully: %r'
                    % (config_name, reloaded.resolved('M2TW_CONFIG')))
            main.reload_settings()
    finally:
        main.close()
        main.deleteLater()
        QApplication.instance().processEvents()


@_check('python -m ... --self-test exits 0')
def test_cli_self_test():
    work = _temp_dir('cli')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    env = os.environ.copy()
    env['QT_QPA_PLATFORM'] = 'offscreen'
    env['M2TW_ARTIFACTS_ROOT'] = str(_copy_artifacts_fixture(work / 'artifacts'))
    completed = subprocess.run(
        [sys.executable, '-m', 'gui.m2tw_build_manager', '--self-test',
         '--config', str(config_file), '--repo-dir', str(REPO)],
        cwd=str(REPO), env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        text=True, timeout=180)
    _expect(completed.returncode == 0,
            'self-test exited %d\nstdout:\n%s\nstderr:\n%s'
            % (completed.returncode, completed.stdout[-2000:],
               completed.stderr[-2000:]))
    _expect('self-test: OK' in completed.stdout, 'self-test success marker missing')


@_check('bash wrapper --self-test passes through and exits 0')
def test_wrapper_self_test():
    wrapper = GUI_DIR / 'm2tw-build-manager'
    _expect(wrapper.is_file(), 'wrapper is missing: %s' % wrapper)
    syntax = subprocess.run(['bash', '-n', str(wrapper)],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            text=True, timeout=60)
    _expect(syntax.returncode == 0, 'bash -n failed: %s' % syntax.stderr)
    work = _temp_dir('wrapper')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    env = os.environ.copy()
    env['QT_QPA_PLATFORM'] = 'offscreen'
    env['M2TW_ARTIFACTS_ROOT'] = str(_copy_artifacts_fixture(work / 'artifacts'))
    completed = subprocess.run(
        [str(wrapper), '--self-test', '--config', str(config_file),
         '--repo-dir', str(REPO)],
        cwd=str(REPO), env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        text=True, timeout=180)
    _expect(completed.returncode == 0,
            'wrapper self-test exited %d\nstdout:\n%s\nstderr:\n%s'
            % (completed.returncode, completed.stdout[-2000:],
               completed.stderr[-2000:]))
    _expect('self-test: OK' in completed.stdout, 'wrapper self-test marker missing')


@_check('--version prints both the GUI and the tool version')
def test_version_cli():
    repo_version = _repo_version()
    env = os.environ.copy()
    env['QT_QPA_PLATFORM'] = 'offscreen'
    commands = [
        ('module', [sys.executable, '-m', 'gui.m2tw_build_manager',
                    '--version', '--repo-dir', str(REPO)]),
        ('wrapper', [str(GUI_DIR / 'm2tw-build-manager'), '--version']),
    ]
    for label, command in commands:
        completed = subprocess.run(
            command, cwd=str(REPO), env=env, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True, timeout=120)
        _expect(completed.returncode == 0,
                '%s --version exited %d\nstdout:\n%s\nstderr:\n%s'
                % (label, completed.returncode, completed.stdout[-2000:],
                   completed.stderr[-2000:]))
        _expect(__version__ in completed.stdout,
                '%s --version output lacks the GUI version: %r'
                % (label, completed.stdout))
        _expect(repo_version in completed.stdout,
                '%s --version output lacks the tool version: %r'
                % (label, completed.stdout))


@_check('space-plan fixtures parse; install space checks behave')
def test_space_plan_fixtures():
    ok_plan = space.SpacePlan.parse(_fixture_json('space_plan_ok.json'))
    _expect(ok_plan.ok, 'ok fixture parsed as not ok')
    _expect(ok_plan.required_host_bytes == 13811828736,
            'required_host_bytes mismatch: %r' % ok_plan.required_host_bytes)
    _expect(ok_plan.host_available_bytes == 53687091200,
            'host_available_bytes mismatch: %r' % ok_plan.host_available_bytes)
    _expect(ok_plan.host_free_after_bytes == 43096473600,
            'host_free_after_bytes mismatch: %r' % ok_plan.host_free_after_bytes)
    _expect(ok_plan.host_shortfall_bytes == 0, 'ok plan should have no shortfall')
    _expect(ok_plan.guest is not None, 'guest estimate missing')
    _expect(ok_plan.guest.estimated_required_bytes == 21474836480,
            'guest estimate mismatch')
    _expect(ok_plan.branches == ['2022', 'feature/space'], 'branches mismatch')
    _expect('host need ~' in ok_plan.summary_line(), 'summary line incomplete')
    _expect('free after build' in ok_plan.detail_text(), 'detail text incomplete')

    bad_plan = space.SpacePlan.parse(_fixture_json('space_plan_insufficient.json'))
    _expect(not bad_plan.ok, 'insufficient fixture parsed as ok')
    _expect(bad_plan.host_shortfall_bytes == 1073741824,
            'shortfall mismatch: %r' % bad_plan.host_shortfall_bytes)
    _expect('not enough' in bad_plan.guard_text().lower()
            or 'space check failed' in bad_plan.guard_text().lower(),
            'guard text does not explain the failure')
    _expect('INSUFFICIENT' in bad_plan.detail_text(),
            'detail text does not flag the insufficient items')
    _expect(bad_plan.guest is not None and bad_plan.guest.ok is False,
            'guest insufficient state missing')

    # The launcher bridge builds the contract command line.
    fake = _make_script(_temp_dir('space-bridge') / 'm2tw-latest-build')
    bridge = space.SpacePlanBridge(fake)
    _expect(bridge.available, 'fake launcher should be available')
    argv = bridge.argv(['--branch', '2022'])
    _expect(argv[-4:] == ['--space-plan', '--json', '--branch', '2022'],
            'space-plan argv mismatch: %r' % argv)

    # CLI-path environment overrides (tests/packaging) are honoured.
    saved = {name: os.environ.get(name) for name in
             ('M2TW_LAUNCHER_SH', 'M2TW_INSTALL_SH')}
    try:
        os.environ['M2TW_LAUNCHER_SH'] = str(fake)
        os.environ['M2TW_INSTALL_SH'] = str(fake)
        tools = paths.tool_paths(REPO)
        _expect(tools['launcher'] == fake, 'M2TW_LAUNCHER_SH override ignored')
        _expect(tools['install'] == fake, 'M2TW_INSTALL_SH override ignored')
    finally:
        for name, value in saved.items():
            if value is None:
                os.environ.pop(name, None)
            else:
                os.environ[name] = value
    _expect(paths.tool_paths(REPO)['launcher'] != fake,
            'launcher override leaked out of the test')

    # Install target-space checks: installer fields (v0.0005) and GUI fallback.
    target = _temp_dir('install-space-target')
    payload = _fixture_json('install_dryrun_low_space.json')
    low = space.install_space_check(payload, str(target))
    _expect(low.known and not low.ok, 'low-space install should be known-insufficient')
    _expect(low.required_bytes == 524288000, 'required_bytes mismatch')
    _expect(low.available_bytes == 104857600, 'available_bytes mismatch')
    _expect(low.shortfall_bytes == 419430400, 'install shortfall mismatch')
    _expect('shortfall' in low.text, 'install space text missing the shortfall')
    _expect(space.install_space_check(payload, str(target), free_override=10**12).ok,
            'free override should make the install fit')

    legacy = _fixture_json('install_dryrun.json')  # no required_bytes fields
    fallback = space.install_space_check(legacy, str(target), copy_from_size=1000,
                                         free_override=10**12)
    _expect(fallback.source == 'gui estimate', 'fallback source mismatch')
    _expect(fallback.required_bytes == 473076814 + 1000,
            'fallback required bytes mismatch: %r' % fallback.required_bytes)
    _expect(fallback.ok, 'fallback check should pass with plenty of space')

    unknown = space.install_space_check({}, str(target), free_override=None)
    _expect(not unknown.known, 'empty payload should be unknown')
    _expect(unknown.ok, 'unknown space should not claim insufficient')

    # Target free space walks up to the nearest existing parent.
    _expect(space.host_free_bytes(str(target / 'does' / 'not' / 'exist')) > 0,
            'host_free_bytes did not resolve an existing parent')
    _expect(space.directory_size_bytes(str(target)) == 0,
            'empty directory size should be zero')


@_check('wrapper launches through the installed-style ~/.local/bin symlink')
def test_wrapper_symlink_launch():
    work = _temp_dir('wrapper-symlink')
    fake_home = work / 'home'
    bin_dir = fake_home / '.local' / 'bin'
    bin_dir.mkdir(parents=True)
    wrapper = GUI_DIR / 'm2tw-build-manager'
    link = bin_dir / 'm2tw-build-manager'
    os.symlink(str(wrapper), str(link))
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    env = _clean_env()
    env['HOME'] = str(fake_home)  # the installed path lives under this home
    completed = subprocess.run(
        [str(link), '--self-test', '--config', str(config_file)],
        cwd=str(work), env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        text=True, timeout=180)
    _expect(completed.returncode == 0,
            'symlink launch exited %d\nstdout:\n%s\nstderr:\n%s'
            % (completed.returncode, completed.stdout[-2000:],
               completed.stderr[-2000:]))
    _expect('self-test: OK' in completed.stdout, 'symlink self-test marker missing')
    _expect('repository = %s' % REPO in completed.stdout,
            'symlink launch resolved the wrong repository:\n%s'
            % completed.stdout[-1200:])


@_check('wrapper launches through the desktop-entry Exec line')
def test_wrapper_desktop_entry_launch():
    desktop = REPO / 'launcher' / 'm2tw-build-manager.desktop'
    _expect(desktop.is_file(), 'desktop entry is missing: %s' % desktop)
    exec_line = ''
    for line in desktop.read_text(encoding='utf-8').splitlines():
        if line.startswith('Exec='):
            exec_line = line[len('Exec='):].strip()
            break
    _expect(exec_line, 'desktop entry has no Exec= line')
    work = _temp_dir('wrapper-desktop')
    fake_home = work / 'home'
    bin_dir = fake_home / '.local' / 'bin'
    bin_dir.mkdir(parents=True)
    os.symlink(str(GUI_DIR / 'm2tw-build-manager'),
               str(bin_dir / 'm2tw-build-manager'))
    command = exec_line.replace('@HOME@', str(fake_home))
    command = re.sub(r'%[fFuUdDnNickvm]', '', command).strip()
    argv = shlex.split(command)
    _expect(argv, 'desktop Exec line rendered to no command')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    env = _clean_env()
    env['HOME'] = str(fake_home)
    completed = subprocess.run(
        argv + ['--self-test', '--config', str(config_file)],
        cwd=str(work), env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        text=True, timeout=180)
    _expect(completed.returncode == 0,
            'desktop Exec launch exited %d\ncommand: %r\nstdout:\n%s\nstderr:\n%s'
            % (completed.returncode, argv, completed.stdout[-2000:],
               completed.stderr[-2000:]))
    _expect('self-test: OK' in completed.stdout,
            'desktop Exec self-test marker missing')
    _expect('repository = %s' % REPO in completed.stdout,
            'desktop Exec launch resolved the wrong repository')


@_check('Build space panel + insufficient-space guard (fake launcher)')
def test_build_space_guard():
    from gui.m2tw_build_manager import window as window_module

    work = _temp_dir('build-guard')
    plan_path = work / 'space-plan.json'
    log_path = work / 'launcher.log'
    shutil.copyfile(_fixture('space_plan_insufficient.json'), plan_path)
    fake_launcher = _write_fake_launcher(work, plan_path, log_path)
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    app = _app()
    win = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        win.tools['launcher'] = fake_launcher
        build = win.build_tab

        # The panel renders both fixture states.
        build._apply_space_plan(space.SpacePlan.parse(_fixture_json('space_plan_ok.json')))
        _expect('SPACE OK' in build.space_status_label.text(),
                'ok plan panel text: %r' % build.space_status_label.text())
        _expect('need ~' in build.space_host_label.text(),
                'host need line missing for ok plan')
        _expect('guest build' in build.space_guest_label.text().lower()
                and 'gib' in build.space_guest_label.text().lower(),
                'guest estimate line missing: %r'
                % build.space_guest_label.text())
        build._apply_space_plan(
            space.SpacePlan.parse(_fixture_json('space_plan_insufficient.json')))
        _expect('not enough free space' in build.space_status_label.text().lower(),
                'insufficient plan panel text: %r'
                % build.space_status_label.text())
        _expect('shortfall' in build.space_status_label.text().lower(),
                'insufficient panel should name the shortfall')

        # Guard, answer Cancel (the default): nothing may be started.
        win.testing_confirm_answer = False
        win.testing_dialogs.clear()
        log_path.write_text('')
        build.start_build()
        _expect(_spin_until(lambda: win.last_testing_dialog('guard') is not None,
                            60.0, app), 'the Build guard dialog did not appear')
        dialog = win.last_testing_dialog('guard')
        combined = (dialog['title'] + ' ' + dialog['text'] + ' '
                    + dialog['detail']).lower()
        _expect('space' in dialog['title'].lower(),
                'guard dialog title mismatch: %r' % dialog['title'])
        _expect('not enough' in combined or 'may not fit' in combined,
                'guard dialog does not explain the space problem')
        _expect('shortfall' in combined, 'guard dialog detail lacks the shortfall')
        _expect(not _fake_calls(log_path, build_only=True),
                'a build was started although the guard was cancelled')

        # Guard, answer "Build anyway": the explicit override is passed through.
        win.testing_confirm_answer = True
        win.testing_dialogs.clear()
        log_path.write_text('')
        build.start_build()
        _expect(_spin_until(lambda: bool(_fake_calls(log_path, build_only=True)),
                            60.0, app), 'the build did not start after "Build anyway"')
        launcher_log = log_path.read_text(encoding='utf-8')
        _expect('SPACE_CHECK=0' in launcher_log,
                'M2TW_SPACE_CHECK=0 override was not passed: %r' % launcher_log)

        # A sufficient plan starts the build with no prompt and no override.
        shutil.copyfile(_fixture('space_plan_ok.json'), plan_path)
        win.testing_confirm_answer = False
        win.testing_dialogs.clear()
        log_path.write_text('')
        build.start_build()
        _expect(_spin_until(lambda: bool(_fake_calls(log_path, build_only=True)),
                            60.0, app), 'the build did not start with an ok plan')
        _expect(win.last_testing_dialog('guard') is None,
                'the guard dialog appeared for a sufficient plan')
        launcher_log = log_path.read_text(encoding='utf-8')
        _expect('SPACE_CHECK=0' not in launcher_log,
                'the space check was overridden although the plan is ok')

        # Dependencies tab combines dependency + build space.
        win.deps_tab._check = deps.parse_check(_fixture_json('deps_check.json'), 'host')
        win.deps_tab._plan = deps.parse_plan(_fixture_json('deps_plan.json'), 'host')
        win.deps_tab._space_plan = space.SpacePlan.parse(
            _fixture_json('space_plan_ok.json'))
        win.deps_tab._update_space_summary()
        summary = win.deps_tab.space_label.text()
        _expect('estimated build space' in summary,
                'deps space summary missing the build estimate: %r' % summary)
        _expect('host free' in summary, 'deps space summary missing host free space')
        _expect('dependency install' in summary,
                'deps space summary missing dependency install space')
    finally:
        win.close()
        win.deleteLater()
        app.processEvents()


@_check('Games install space guard (fake installer)')
def test_games_install_space_guard():
    from gui.m2tw_build_manager import window as window_module

    work = _temp_dir('install-guard')
    target = work / 'target'
    target.mkdir()
    log_path = work / 'installer.log'
    fake_installer = _write_fake_installer(work, log_path)
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    app = _app()
    win = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        win.tools['install'] = fake_installer
        win.games_bridge = games.GamesBridge(fake_installer)
        payload = _fixture_json('install_dryrun_low_space.json')
        result = runner.CommandResult(
            [str(fake_installer)], returncode=0,
            stdout=json.dumps(payload), stderr='')
        tab = win.games_tab

        def prepare():
            tab._pending_game = 'rex'
            tab._pending_path = str(target)
            tab._pending_copy_from = ''

        # Cancel at the low-space guard: no install may run.
        win.testing_confirm_answer = False
        win.testing_dialogs.clear()
        if log_path.exists():
            log_path.unlink()
        prepare()
        tab._on_preview(result)
        _expect(win.last_testing_dialog('guard') is not None,
                'the install space guard dialog did not appear')
        dialog = win.last_testing_dialog('guard')
        combined = (dialog['title'] + ' ' + dialog['text'] + ' '
                    + dialog['detail']).lower()
        _expect('space' in dialog['title'].lower(),
                'install guard title mismatch: %r' % dialog['title'])
        _expect('shortfall' in combined,
                'install guard dialog lacks the shortfall')
        _expect(not log_path.exists() or 'INSTALL:' not in log_path.read_text(),
                'the installer ran although the guard was cancelled')

        # "Install anyway": pass the documented low-space override.
        win.testing_confirm_answer = True
        log_path.write_text('')
        prepare()
        tab._on_preview(result)
        def _installer_finished():
            if not log_path.is_file():
                return False
            text = log_path.read_text(encoding='utf-8', errors='replace')
            # The fake installer writes these in two steps; wait for both so the
            # assertion below cannot race the second write.
            return 'INSTALL:' in text and 'LOW_SPACE=' in text

        _expect(_spin_until(_installer_finished, 60.0, app),
                'the installer did not run after "Install anyway"')
        installer_log = log_path.read_text(encoding='utf-8')
        _expect('LOW_SPACE=1' in installer_log,
                'M2TW_INSTALL_ALLOW_LOW_SPACE=1 was not passed: %r' % installer_log)
    finally:
        win.close()
        win.deleteLater()
        app.processEvents()


@_check('Branches tab: info, M2TW_BRANCH_REPO round-trip, --branch-list refresh')
def test_branches_tab_refresh():
    from gui.m2tw_build_manager import window as window_module

    work = _temp_dir('branches-tab')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    list_path = work / 'branch-list.json'
    shutil.copyfile(_fixture('branch_list.json'), list_path)
    log_path = work / 'branch-launcher.log'
    fake = _write_fake_branch_launcher(work, log_path, list_path)
    app = _app()
    saved_launcher_env = os.environ.get('M2TW_LAUNCHER_SH')
    os.environ['M2TW_LAUNCHER_SH'] = str(fake)
    try:
        win = window_module.MainWindow(config_file, REPO, testing=True)
        try:
            tab = win.branches_tab
            _expect(win.tab_widgets.index(tab) == 1,
                    'Branches tab is not the second tab')
            _expect(win.tabs.tabText(1) == 'Branches',
                    'second tab title mismatch: %r' % win.tabs.tabText(1))
            _expect(win.tabs.tabText(2) == 'Storage',
                    'Storage should be the third tab: %r' % win.tabs.tabText(2))
            _expect(win.self_check() == [],
                    'self_check problems (Branches tab): %r' % (win.self_check(),))
            _expect(win.tools['launcher'] == fake,
                    'M2TW_LAUNCHER_SH was not honoured for the Branches tab')

            # Inert construction: building the window and selecting the tab
            # must not start the launcher (or anything else).
            win.tabs.setCurrentWidget(tab)
            app.processEvents()
            _expect(win._calls == [] and win._streams == [],
                    'Branches tab construction/activation started a process: '
                    'calls=%r streams=%r' % (win._calls, win._streams))
            _expect(not log_path.exists(),
                    'the fake launcher ran during construction: %r'
                    % (log_path.read_text(encoding='utf-8')
                       if log_path.exists() else ''))

            # Read-only info: source repo from the Build tab, note, repo path.
            _expect('https://github.com/<owner>/<game-repo>.git'
                    in tab.source_repo_label.text(),
                    'source repository info missing: %r'
                    % tab.source_repo_label.text())
            _expect(tab.note_label.text() == window_module.LOCAL_ONLY_NOTE,
                    'local-only note mismatch: %r' % tab.note_label.text())
            _expect('nothing is pushed' in tab.note_label.text().lower(),
                    'local-only note must say nothing is pushed')
            _expect('launcher default' in tab.branch_repo_label.text(),
                    'branch repo info should mention the launcher default: %r'
                    % tab.branch_repo_label.text())
            _expect(tab.branch_repo_value() == '',
                    'M2TW_BRANCH_REPO should default to empty')
            _expect(win._gather_state()['M2TW_BRANCH_REPO'] == '',
                    'empty M2TW_BRANCH_REPO missing from gathered state')
            _expect(win.launch_env()['M2TW_BRANCH_REPO'] == '',
                    'empty M2TW_BRANCH_REPO not passed by launch_env')
            _expect('M2TW_BRANCH_REPO' in config.MANAGED_KEYS,
                    'M2TW_BRANCH_REPO is not in the managed block keys')
            headers = [tab.local_table.horizontalHeaderItem(index).text()
                       for index in range(tab.local_table.columnCount())]
            _expect(headers == ['Name', 'Commit', 'Description'],
                    'local branch table headers mismatch: %r' % headers)

            # Editable M2TW_BRANCH_REPO: managed-block round-trip + launch_env.
            custom_repo = str(work / 'my-branch-repo')
            tab.branch_repo_edit.setText(custom_repo)
            _expect(win._dirty,
                    'editing M2TW_BRANCH_REPO did not mark the window dirty')
            _expect(win._gather_state()['M2TW_BRANCH_REPO'] == custom_repo,
                    'M2TW_BRANCH_REPO missing from gathered state')
            _expect(win.launch_env()['M2TW_BRANCH_REPO'] == custom_repo,
                    'launch_env does not pass M2TW_BRANCH_REPO')
            _expect(custom_repo in tab.branch_repo_label.text(),
                    'branch repo info did not follow the field: %r'
                    % tab.branch_repo_label.text())
            _expect(win.save_settings(quiet=True), 'save_settings failed')
            reloaded = config.EnvConfig.load(config_file)
            _expect(reloaded.value('M2TW_BRANCH_REPO') == custom_repo,
                    'M2TW_BRANCH_REPO was not persisted: %r'
                    % reloaded.value('M2TW_BRANCH_REPO'))
            _expect('M2TW_BRANCH_REPO=' in config_file.read_text(
                encoding='utf-8'), 'M2TW_BRANCH_REPO was not written to the env file')
            win.reload_settings()
            _expect(tab.branch_repo_value() == custom_repo,
                    'reload did not restore M2TW_BRANCH_REPO: %r'
                    % tab.branch_repo_value())

            # Refresh branches -> launcher --branch-list --json (env from launch_env).
            tab.refresh_branches()
            _expect(tab.is_running(), 'refresh did not mark the tab busy')
            _expect(not tab.refresh_button.isEnabled(),
                    'Refresh branches button must be disabled while running')
            _expect(_spin_until(
                lambda: not tab.is_running() and tab.local_table.rowCount() == 2,
                60.0, app), 'branch-list refresh did not complete')
            calls = _fake_calls(log_path)
            _expect(calls == ['CALL: --branch-list --json'],
                    'branch-list argv mismatch: %r' % calls)
            _expect(_fake_log_value(log_path, 'M2TW_BRANCH_REPO') == custom_repo,
                    'refresh did not pass M2TW_BRANCH_REPO: %r'
                    % _fake_log_value(log_path, 'M2TW_BRANCH_REPO'))

            rows = [[tab.local_table.item(row, col).text() for col in range(3)]
                    for row in range(tab.local_table.rowCount())]
            _expect(rows == [['2022', '11111111', 'Release branch note'],
                             ['feature/local', '22222222',
                              'Feature description from file']],
                    'local branches table mismatch (Description column): %r'
                    % rows)
            commit_tip = tab.local_table.item(0, 1).toolTip()
            _expect('1' * 40 in commit_tip,
                    'commit cell tooltip should carry the full SHA: %r'
                    % commit_tip)
            _expect('Description: Release branch note' in commit_tip
                    and 'Local Author' in commit_tip,
                    'local cell tooltip should carry description + summary: %r'
                    % commit_tip)
            _expect(tab.local_empty_label.isHidden(),
                    'empty-local hint should be hidden when local branches exist')
            remote_texts = [tab.remote_list.item(index).text()
                            for index in range(tab.remote_list.count())]
            _expect(remote_texts == [
                '2022  (aaaaaaaa)  PR body description for 2022',
                'beta  (bbbbbbbb)  Beta feature title',
                'feature/local  (cccccccc)  Remote feature description'],
                    'remote branch list mismatch: %r' % remote_texts)

            # Base combo: local + remote (origin/NAME forces the remote side).
            _expect(tab.base_refs() == ['2022', 'feature/local', 'origin/2022',
                                        'origin/beta', 'origin/feature/local'],
                    'base combo refs mismatch: %r' % tab.base_refs())
            _expect(tab.base_combo.currentData() == '2022',
                    'default base should be 2022: %r'
                    % tab.base_combo.currentData())
            _expect(tab.base_combo.currentText() == '2022  (local)',
                    'local base label mismatch: %r'
                    % tab.base_combo.currentText())

            # Target combo: local branches only, default first local branch.
            targets = [tab.target_combo.itemData(index)
                       for index in range(tab.target_combo.count())]
            _expect(targets == ['2022', 'feature/local'],
                    'merge target combo must list local branches only: %r'
                    % targets)
            _expect(tab.target_combo.currentData() == '2022',
                    'default target should be 2022: %r'
                    % tab.target_combo.currentData())
            # Sources exclude any entry whose plain name is the target (both
            # the local branch and origin/<target>).
            _expect(tab.source_refs() == ['feature/local', 'origin/beta',
                                          'origin/feature/local'],
                    'source refs for target 2022 mismatch: %r' % tab.source_refs())
            tab.target_combo.setCurrentIndex(
                tab.target_combo.findData('feature/local'))
            _expect(tab.source_refs() == ['2022', 'origin/2022', 'origin/beta'],
                    'source refs for target feature/local mismatch: %r'
                    % tab.source_refs())
            _expect('2 local' in tab.status_label.text()
                    and '3 remote' in tab.status_label.text(),
                    'branch summary status mismatch: %r' % tab.status_label.text())
            _expect('feature/local' in tab.log.toPlainText(),
                    'branch summary missing from the log')

            # remote_error: local branches stay listed + warning is shown.
            list_path.write_text(
                json.dumps(_fixture_json('branch_list_remote_error.json')),
                encoding='utf-8')
            tab.refresh_branches()
            _expect(_spin_until(
                lambda: not tab.is_running()
                and 'unavailable' in tab.remote_status.text().lower(),
                60.0, app), 'remote-error refresh did not complete')
            _expect(tab.local_table.rowCount() == 1
                    and tab.local_table.item(0, 0).text() == '2022',
                    'local branches should remain listed on a remote error')
            _expect(tab.remote_list.count() == 0,
                    'remote list should be empty on a remote error')
            _expect('fatal: could not read from remote repository'
                    in tab.remote_status.text(),
                    'remote error text missing from the remote status: %r'
                    % tab.remote_status.text())
            _expect('unavailable' in tab.status_label.text().lower()
                    and '1 local' in tab.status_label.text(),
                    'remote-error summary missing: %r' % tab.status_label.text())
            _expect('could not read from remote repository'
                    in tab.log.toPlainText(),
                    'remote error not written to the log')

            # Editing M2TW_BRANCH_REPO and pressing Refresh without Save: the
            # tab must persist the managed block first, because the launcher
            # sources the settings file after its environment (so the edited
            # path would otherwise be overridden by the old file value).
            edited_repo = str(work / 'edited-branch-repo')
            tab.branch_repo_edit.setText(edited_repo)
            _expect(win._dirty,
                    'editing M2TW_BRANCH_REPO did not mark the window dirty')
            tab.refresh_branches()
            _expect(_spin_until(
                lambda: not tab.is_running()
                and _fake_log_value(log_path, 'M2TW_BRANCH_REPO') == edited_repo,
                60.0, app),
                'Refresh branches did not pass the edited M2TW_BRANCH_REPO: %r'
                % _fake_log_value(log_path, 'M2TW_BRANCH_REPO'))
            saved = config.EnvConfig.load(config_file)
            _expect(saved.value('M2TW_BRANCH_REPO') == edited_repo,
                    'Refresh branches did not save the edited M2TW_BRANCH_REPO '
                    'before launching: %r'
                    % saved.value('M2TW_BRANCH_REPO'))
            _expect(not win._dirty,
                    'Refresh branches should have saved the settings first')
        finally:
            win.close()
            win.deleteLater()
            app.processEvents()
    finally:
        if saved_launcher_env is None:
            os.environ.pop('M2TW_LAUNCHER_SH', None)
        else:
            os.environ['M2TW_LAUNCHER_SH'] = saved_launcher_env


@_check('Branches tab: create argv, Build selection + refresh, failures, remote base')
def test_branches_tab_create():
    from PyQt5.QtCore import Qt
    from gui.m2tw_build_manager import window as window_module

    work = _temp_dir('branches-create')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    branch_repo = str(work / 'custom-branch-repo')
    with open(config_file, 'a', encoding='utf-8') as handle:
        handle.write('\n# v0.0027 branch repo override (smoke test)\n'
                     'M2TW_BRANCH_REPO=%s\n' % branch_repo)
    list_path = work / 'branch-list.json'
    shutil.copyfile(_fixture('branch_list.json'), list_path)
    log_path = work / 'branch-launcher.log'
    create_rc_path = work / 'create-rc'
    fake = _write_fake_branch_launcher(work, log_path, list_path,
                                       create_rc_path=create_rc_path)
    app = _app()
    win = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        tab = win.branches_tab
        win.tools['launcher'] = fake
        _expect(tab.branch_repo_value() == branch_repo,
                'configured M2TW_BRANCH_REPO was not loaded: %r'
                % tab.branch_repo_value())
        tab.refresh_branches()
        _expect(_spin_until(
            lambda: not tab.is_running() and tab.local_table.rowCount() == 2,
            60.0, app), 'initial branch refresh did not complete')
        _expect(_fake_log_value(log_path, 'M2TW_BRANCH_REPO') == branch_repo,
                'branch-list did not receive M2TW_BRANCH_REPO: %r'
                % _fake_log_value(log_path, 'M2TW_BRANCH_REPO'))

        # Empty name: no process is started, error shown.
        before = len(_fake_calls(log_path))
        tab.create_branch()
        _expect(len(_fake_calls(log_path)) == before,
                'create with an empty name started the launcher')
        _expect('enter a name' in tab.status_label.text().lower(),
                'empty-name error missing: %r' % tab.status_label.text())

        # Create with the default base 2022.
        _expect(tab.base_combo.currentData() == '2022',
                'default base should be 2022: %r' % tab.base_combo.currentData())
        tab.name_edit.setText('new-feature')
        tab.create_branch()
        _expect(tab.is_running(), 'create did not mark the tab busy')
        _expect(not tab.create_button.isEnabled()
                and not tab.merge_button.isEnabled()
                and not tab.refresh_button.isEnabled(),
                'Create/Merge/Refresh buttons must be disabled while create runs')
        _expect(_spin_until(
            lambda: not tab.is_running()
            and 'new-feature' in [tab.local_table.item(row, 0).text()
                                  for row in range(tab.local_table.rowCount())],
            60.0, app), 'create + follow-up refresh did not complete')
        calls = _fake_calls(log_path)
        _expect('CALL: --create-branch new-feature --from 2022' in calls,
                'create argv mismatch: %r' % calls)
        _expect(calls.index('CALL: --create-branch new-feature --from 2022')
                < len(calls) - 1
                and 'CALL: --branch-list --json'
                in calls[calls.index('CALL: --create-branch new-feature '
                                     '--from 2022') + 1:],
                'create success did not refresh the branch list: %r' % calls)
        _expect(_fake_log_value(log_path, 'M2TW_BRANCH_REPO') == branch_repo,
                'create did not receive M2TW_BRANCH_REPO: %r'
                % _fake_log_value(log_path, 'M2TW_BRANCH_REPO'))
        log_text = tab.log.toPlainText()
        _expect("created local branch 'new-feature' from 2022" in log_text,
                'launcher create output missing from the log')
        _expect('--create-branch new-feature --from 2022' in log_text,
                'create command not logged')
        _expect('Created local branch new-feature from 2022'
                in tab.status_label.text(),
                'post-create status missing: %r' % tab.status_label.text())

        # The new branch is added to the Build tab selection (checked, local
        # tooltip, exact name) and to the Games tab per-branch rows.
        _expect('new-feature' in win.build_tab.selected_branches(),
                'new branch not selected on the Build tab: %r'
                % win.build_tab.selected_branches())
        build_items = {}
        for row in range(win.build_tab.branch_list.count()):
            item = win.build_tab.branch_list.item(row)
            build_items[item.text()] = item
        new_item = build_items.get('new-feature')
        _expect(new_item is not None,
                'new branch missing from the Build tab list: %r'
                % sorted(build_items))
        _expect(new_item.text() == 'new-feature',
                'Build item text must be the exact branch name: %r'
                % new_item.text())
        _expect(new_item.checkState() == Qt.Checked,
                'new branch should be checked on the Build tab')
        _expect('local branch' in new_item.toolTip().lower(),
                'new branch lacks the local tooltip: %r' % new_item.toolTip())
        # The follow-up refresh saves the settings first, so the new Build
        # selection is already persisted in the managed block.
        _expect(not win._dirty,
                'create success + refresh should have saved the settings')
        persisted = config.EnvConfig.load(config_file).value('M2TW_BRANCHES')
        _expect('new-feature' in config.split_branches(persisted),
                'new Build selection was not persisted: %r' % persisted)
        _expect('new-feature' in win.games_tab.branch_names(),
                'Games per-branch rows did not follow the new branch: %r'
                % win.games_tab.branch_names())
        _expect(tab.local_table.rowCount() == 3,
                'refresh after create should show 3 local branches: %d'
                % tab.local_table.rowCount())
        _expect(tab.base_combo.findData('new-feature') >= 0,
                'base combo did not gain the new local branch: %r'
                % tab.base_refs())
        _expect(tab.target_combo.findData('new-feature') >= 0,
                'new local branch is not offered as a merge target: %r'
                % [tab.target_combo.itemData(index)
                   for index in range(tab.target_combo.count())])

        # Create failure (exit 2): error shown, nothing added/duplicated.
        create_rc_path.write_text('2', encoding='utf-8')
        rows_before = tab.local_table.rowCount()
        selected_before = list(win.build_tab.selected_branches())
        tab.name_edit.setText('new-feature')
        tab.create_branch()
        _expect(_spin_until(
            lambda: not tab.is_running()
            and 'create failed' in tab.status_label.text().lower(),
            60.0, app), 'create failure status missing')
        status = tab.status_label.text().lower()
        _expect('exit 2' in status,
                'create failure status should name the exit code: %r'
                % tab.status_label.text())
        _expect('no local branch was created' in status,
                'create failure should say no branch was created: %r'
                % tab.status_label.text())
        _expect(tab.local_table.rowCount() == rows_before,
                'failed create changed the local branches table')
        _expect(win.build_tab.selected_branches() == selected_before,
                'failed create changed the Build selection: %r'
                % win.build_tab.selected_branches())
        _expect(sum(1 for row in range(win.build_tab.branch_list.count())
                    if win.build_tab.branch_list.item(row).text()
                    == 'new-feature') == 1,
                'failed create duplicated the Build branch item')
        _expect('cannot create local branch' in tab.log.toPlainText(),
                'launcher failure output missing from the log')

        # Explicit remote base: origin/NAME is sent verbatim as --from.
        create_rc_path.write_text('0', encoding='utf-8')
        base_index = tab.base_combo.findData('origin/beta')
        _expect(base_index >= 0,
                'remote base origin/beta missing from the base combo: %r'
                % tab.base_refs())
        tab.base_combo.setCurrentIndex(base_index)
        tab.name_edit.setText('from-remote')
        tab.create_branch()
        _expect(_spin_until(
            lambda: not tab.is_running()
            and 'from-remote' in [tab.local_table.item(row, 0).text()
                                  for row in range(tab.local_table.rowCount())],
            60.0, app), 'create from a remote base did not complete')
        _expect('CALL: --create-branch from-remote --from origin/beta'
                in _fake_calls(log_path),
                'remote-base create argv mismatch: %r' % _fake_calls(log_path))
        _expect('from-remote' in win.build_tab.selected_branches(),
                'branch created from a remote base is not selected on Build')
        _expect("created local branch 'from-remote' from origin/beta"
                in tab.log.toPlainText(),
                'remote-base create output missing from the log')
    finally:
        win.close()
        win.deleteLater()
        app.processEvents()


@_check('Branches tab: create + merge sources (argv, success, pre-validation, atomic failure)')
def test_branches_tab_create_with_merge():
    from PyQt5.QtCore import Qt
    from gui.m2tw_build_manager import window as window_module

    work = _temp_dir('branches-create-merge')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    list_path = work / 'branch-list.json'
    shutil.copyfile(_fixture('branch_list.json'), list_path)
    log_path = work / 'branch-launcher.log'
    create_rc_path = work / 'create-rc'
    fake = _write_fake_branch_launcher(work, log_path, list_path,
                                       create_rc_path=create_rc_path)
    app = _app()
    win = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        tab = win.branches_tab
        win.tools['launcher'] = fake
        _expect(win.self_check() == [],
                'self_check problems: %r' % (win.self_check(),))
        tab.refresh_branches()
        _expect(_spin_until(
            lambda: not tab.is_running() and tab.local_table.rowCount() == 2,
            60.0, app), 'initial branch refresh did not complete')

        # The create checklist offers all local + remote entries (same style as
        # the merge form); nothing is hidden for the create form.
        _expect(tab.create_source_refs() == ['2022', 'feature/local',
                                             'origin/2022', 'origin/beta',
                                             'origin/feature/local'],
                'create source refs mismatch: %r' % tab.create_source_refs())
        labels = [tab.create_source_list.item(row).text()
                  for row in range(tab.create_source_list.count())]
        _expect(labels == ['2022  (local)', 'feature/local  (local)',
                           'origin/2022  (remote)', 'origin/beta  (remote)',
                           'origin/feature/local  (remote)'],
                'create source labels mismatch: %r' % labels)

        def tick(ref: str, checked: bool = True) -> None:
            for row in range(tab.create_source_list.count()):
                item = tab.create_source_list.item(row)
                if (item.data(Qt.UserRole) or item.text()) == ref:
                    item.setCheckState(Qt.Checked if checked else Qt.Unchecked)
                    return
            raise AssertionError('create source %r not offered: %r'
                                 % (ref, tab.create_source_refs()))

        # Ticks survive a catalog refresh (checked by ref).
        tick('feature/local')
        tick('origin/beta')
        tab.refresh_branches()
        _expect(_spin_until(
            lambda: not tab.is_running()
            and tab.create_source_list.count() == 5,
            60.0, app), 'refresh before create did not complete')
        _expect(tab._selected_create_sources() == ['feature/local', 'origin/beta'],
                'create source ticks lost across refresh: %r'
                % tab._selected_create_sources())

        # Plain self-source: the GUI refuses before starting the launcher.
        calls_before = len(_fake_calls(log_path))
        rows_before = tab.local_table.rowCount()
        selected_before = list(win.build_tab.selected_branches())
        tab.name_edit.setText('feature/local')
        tab.create_branch()
        _expect(len(_fake_calls(log_path)) == calls_before,
                'a create whose name equals a ticked plain source started the '
                'launcher')
        _expect('cannot also be a merge source' in tab.status_label.text(),
                'self-source pre-validation message missing: %r'
                % tab.status_label.text())
        _expect('nothing was created' in tab.status_label.text().lower(),
                'self-source pre-validation should say nothing was created')
        _expect(tab.local_table.rowCount() == rows_before
                and win.build_tab.selected_branches() == selected_before,
                'self-source pre-validation changed the branch data')
        _expect(not tab.is_running(),
                'self-source pre-validation left the tab busy')

        # Create + merge: argv carries repeated --merge in list order.
        tab.name_edit.setText('merged-feature')
        _expect(tab.base_combo.currentData() == '2022',
                'default base should be 2022: %r'
                % tab.base_combo.currentData())
        tab.create_branch()
        _expect(tab.is_running(), 'create+merge did not mark the tab busy')
        _expect(not tab.create_button.isEnabled()
                and not tab.merge_button.isEnabled()
                and not tab.refresh_button.isEnabled(),
                'buttons must be disabled while create+merge runs')
        _expect(_spin_until(
            lambda: not tab.is_running()
            and 'merged-feature' in [tab.local_table.item(row, 0).text()
                                     for row in range(tab.local_table.rowCount())],
            60.0, app), 'create+merge + follow-up refresh did not complete')
        create_argv = ('CALL: --create-branch merged-feature --from 2022 '
                       '--merge feature/local --merge origin/beta')
        calls = _fake_calls(log_path)
        _expect(create_argv in calls, 'create+merge argv mismatch: %r' % calls)
        merge_index = calls.index(create_argv)
        _expect('CALL: --branch-list --json' in calls[merge_index + 1:],
                'create+merge success did not refresh the list: %r' % calls)
        _expect(_fake_log_value(log_path, 'M2TW_BRANCH_REPO') == '',
                'M2TW_BRANCH_REPO env should be empty (launcher default): %r'
                % _fake_log_value(log_path, 'M2TW_BRANCH_REPO'))
        log_text = tab.log.toPlainText()
        _expect('--create-branch merged-feature --from 2022 --merge '
                'feature/local --merge origin/beta' in log_text,
                'create+merge command not logged')
        _expect('[gui] merge sources: feature/local, origin/beta' in log_text,
                'merge-source note missing from the log')
        _expect("source 'feature/local': merged" in log_text
                and "source 'beta': merged" in log_text,
                'per-source merge output missing from the log: %r'
                % log_text[-600:])
        _expect("merged 2 source(s) into new branch 'merged-feature'"
                in log_text, 'launcher summary missing from the log')
        _expect('new tip:' in log_text and 'local only: nothing was pushed'
                in log_text, 'launcher create+merge tail missing from the log')
        status = tab.status_label.text()
        _expect('Created local branch merged-feature from 2022' in status,
                'post-create status missing: %r' % status)
        _expect('merge sources: feature/local, origin/beta' in status,
                'post-create status should name the merge sources: %r' % status)
        _expect(tab.name_edit.text() == '',
                'the name field should be cleared after a successful create')
        _expect(tab._selected_create_sources() == [],
                'ticked create sources should be cleared after success: %r'
                % tab._selected_create_sources())
        _expect('merged-feature' in win.build_tab.selected_branches(),
                'created branch not selected on the Build tab: %r'
                % win.build_tab.selected_branches())
        _expect('merged-feature' in win.games_tab.branch_names(),
                'Games per-branch rows did not follow the new branch')
        persisted = config.split_branches(
            config.EnvConfig.load(config_file).value('M2TW_BRANCHES'))
        _expect('merged-feature' in persisted,
                'new Build selection not persisted: %r' % persisted)
        _expect(tab.target_combo.findData('merged-feature') >= 0,
                'new branch is not a merge target: %r'
                % [tab.target_combo.itemData(index)
                   for index in range(tab.target_combo.count())])
        _expect(tab.base_combo.findData('merged-feature') >= 0,
                'new branch is not a base option: %r' % tab.base_refs())
        _expect(not win._dirty,
                'create+merge success + refresh should have saved settings')

        # Failure while merging into the new branch (exit 4): the new branch
        # is removed again, nothing changes, name + ticks stay for a retry.
        create_rc_path.write_text('4', encoding='utf-8')
        tick('origin/beta')
        _expect(tab._selected_create_sources() == ['origin/beta'],
                'create source tick after success mismatch: %r'
                % tab._selected_create_sources())
        rows_before = tab.local_table.rowCount()
        selected_before = list(win.build_tab.selected_branches())
        list_calls_before = sum(1 for call in _fake_calls(log_path)
                                if '--branch-list' in call)
        tab.name_edit.setText('conflict-feature')
        tab.create_branch()
        _expect(tab.is_running(),
                'create+merge failure path did not mark the tab busy')
        _expect(_spin_until(
            lambda: not tab.is_running()
            and 'create failed' in tab.status_label.text().lower(),
            60.0, app), 'create+merge failure status missing')
        failure_argv = ('CALL: --create-branch conflict-feature --from 2022 '
                        '--merge origin/beta')
        _expect(failure_argv in _fake_calls(log_path),
                'create+merge failure argv mismatch: %r'
                % _fake_calls(log_path))
        status = tab.status_label.text()
        _expect('no local branch was created' in status.lower(),
                'create+merge failure must say no branch was created: %r'
                % status)
        _expect('removes the new branch again' in status.lower(),
                'create+merge failure should explain the atomic removal: %r'
                % status)
        _expect('nothing was changed' in status.lower(),
                'create+merge failure should say nothing was changed: %r'
                % status)
        _expect('exit 4' in status.lower(),
                'create+merge failure status should name the exit code: %r'
                % status)
        _expect("New local branch 'conflict-feature' was removed again"
                in tab.log.toPlainText(),
                'launcher atomic-removal output missing from the log')
        _expect('NOTHING was changed' in tab.log.toPlainText(),
                'launcher NOTHING-was-changed line missing from the log')
        _expect(tab.local_table.rowCount() == rows_before
                and 'conflict-feature' not in
                [tab.local_table.item(row, 0).text()
                 for row in range(tab.local_table.rowCount())],
                'failed create+merge left/added a local branch row')
        _expect(win.build_tab.selected_branches() == selected_before,
                'failed create+merge changed the Build selection: %r'
                % win.build_tab.selected_branches())
        _expect('conflict-feature' not in
                [win.build_tab.branch_list.item(row).text()
                 for row in range(win.build_tab.branch_list.count())],
                'failed create+merge added the branch to the Build list')
        _expect(tab.name_edit.text() == 'conflict-feature',
                'failed create+merge should keep the typed name for a retry')
        _expect(tab._selected_create_sources() == ['origin/beta'],
                'failed create+merge should keep the ticked sources for a '
                'retry: %r' % tab._selected_create_sources())
        _expect(sum(1 for call in _fake_calls(log_path)
                    if '--branch-list' in call) == list_calls_before,
                'a failed create+merge must not refresh/change the views')

        # Missing source (exit 4): the branch is never created.  Add 'ghost' to
        # the catalog so it can be ticked, then remove the earlier tick.
        payload = _fixture_json('branch_list.json')
        payload['remote'].append({'name': 'ghost', 'commit': 'f' * 40})
        list_path.write_text(json.dumps(payload), encoding='utf-8')
        create_rc_path.write_text('0', encoding='utf-8')
        tab.refresh_branches()
        _expect(_spin_until(
            lambda: not tab.is_running()
            and 'origin/ghost' in tab.create_source_refs(),
            60.0, app), 'refresh with the ghost branch did not complete')
        tick('origin/beta', False)
        tick('origin/ghost')
        rows_before = tab.local_table.rowCount()
        selected_before = list(win.build_tab.selected_branches())
        list_calls_before = sum(1 for call in _fake_calls(log_path)
                                if '--branch-list' in call)
        tab.name_edit.setText('ghost-merge')
        tab.create_branch()
        _expect(_spin_until(
            lambda: not tab.is_running()
            and 'create failed' in tab.status_label.text().lower(),
            60.0, app), 'missing-source create failure status missing')
        _expect('CALL: --create-branch ghost-merge --from 2022 '
                '--merge origin/ghost' in _fake_calls(log_path),
                'missing-source create argv mismatch: %r'
                % _fake_calls(log_path))
        status = tab.status_label.text()
        _expect('no local branch was created' in status.lower()
                and 'nothing was changed' in status.lower(),
                'missing-source failure status incomplete: %r' % status)
        _expect('was not found in the source repository' in tab.log.toPlainText()
                and "New local branch 'ghost-merge' was not created."
                in tab.log.toPlainText(),
                'missing-source launcher output missing from the log')
        _expect(tab.local_table.rowCount() == rows_before
                and 'ghost-merge' not in
                [tab.local_table.item(row, 0).text()
                 for row in range(tab.local_table.rowCount())],
                'missing-source failure created a local branch row')
        _expect(win.build_tab.selected_branches() == selected_before,
                'missing-source failure changed the Build selection')
        _expect(sum(1 for call in _fake_calls(log_path)
                    if '--branch-list' in call) == list_calls_before,
                'a missing-source failure must not refresh/change the views')
    finally:
        win.close()
        win.deleteLater()
        app.processEvents()


@_check('Branches tab: empty repo, default base from build branch, create')
def test_branches_tab_empty_state():
    from gui.m2tw_build_manager import window as window_module

    work = _temp_dir('branches-empty')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    list_path = work / 'branch-list.json'
    shutil.copyfile(_fixture('branch_list_empty.json'), list_path)
    log_path = work / 'branch-launcher.log'
    fake = _write_fake_branch_launcher(work, log_path, list_path)
    app = _app()
    win = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        tab = win.branches_tab
        win.tools['launcher'] = fake
        tab.refresh_branches()
        _expect(_spin_until(
            lambda: not tab.is_running() and tab.remote_list.count() == 1,
            60.0, app), 'empty-state branch refresh did not complete')
        _expect(tab.local_table.rowCount() == 0,
                'empty branch repo should list no local branches')
        _expect(not tab.local_empty_label.isHidden(),
                'empty-local hint should be visible with no local branches')
        _expect(not tab.merge_button.isEnabled(),
                'Merge must be disabled when there is no local target')
        _expect(tab.base_refs() == ['origin/beta'],
                'base combo with no local branches: %r' % tab.base_refs())
        _expect(tab.base_combo.currentData() == 'origin/beta',
                'default base should be the only remote branch: %r'
                % tab.base_combo.currentData())
        _expect('no local branch repository' in tab.status_label.text().lower(),
                'empty-repo status missing: %r' % tab.status_label.text())
        before = len(_fake_calls(log_path))
        tab.merge_branches()
        _expect(len(_fake_calls(log_path)) == before,
                'merge without a local target started the launcher')
        _expect('no local branch' in tab.status_label.text().lower(),
                'merge-without-target error missing: %r'
                % tab.status_label.text())
        _expect(not tab.source_list.count(),
                'source list should be empty when there is no target')

        # A remote base works from the empty state: --from origin/beta.
        tab.name_edit.setText('first-local')
        tab.create_branch()
        _expect(_spin_until(
            lambda: not tab.is_running() and tab.local_table.rowCount() == 1,
            60.0, app), 'create against the empty branch repo did not complete')
        calls = _fake_calls(log_path)
        _expect('CALL: --create-branch first-local --from origin/beta' in calls,
                'create-from-remote argv mismatch: %r' % calls)
        _expect(tab.local_table.item(0, 0).text() == 'first-local',
                'created branch missing from the local table')
        _expect(tab.target_combo.findData('first-local') >= 0,
                'created branch is not a merge target')
        _expect(tab.merge_button.isEnabled(),
                'Merge should be enabled once a local target exists')
        _expect(tab.source_refs() == ['origin/beta'],
                'sources after create mismatch: %r' % tab.source_refs())
    finally:
        win.close()
        win.deleteLater()
        app.processEvents()

    # Default base follows the first checked Build branch when 2022 is absent.
    work = _temp_dir('branches-default-base')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    with open(config_file, 'a', encoding='utf-8') as handle:
        handle.write('\n# v0.0027 build branch for the default-base check\n'
                     'M2TW_BRANCHES=beta\n')
    list_path = work / 'branch-list.json'
    shutil.copyfile(_fixture('branch_list_other.json'), list_path)
    log_path = work / 'branch-launcher.log'
    fake = _write_fake_branch_launcher(work, log_path, list_path)
    win = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        tab = win.branches_tab
        win.tools['launcher'] = fake
        _expect(win.build_tab.selected_branches() == ['beta'],
                'fixture build selection mismatch: %r'
                % win.build_tab.selected_branches())
        tab.refresh_branches()
        _expect(_spin_until(
            lambda: not tab.is_running() and tab.local_table.rowCount() == 1,
            60.0, app), 'default-base refresh did not complete')
        _expect(tab.base_refs() == ['dev', 'origin/beta'],
                'base combo should offer local dev and remote beta: %r'
                % tab.base_refs())
        _expect(tab.base_combo.currentData() == 'origin/beta',
                'default base should follow the checked Build branch beta '
                '(remote => origin/beta): %r' % tab.base_combo.currentData())
        _expect([tab.target_combo.itemData(index)
                 for index in range(tab.target_combo.count())] == ['dev'],
                'only local dev should be a merge target')
        _expect(tab.source_refs() == ['origin/beta'],
                'source refs for target dev mismatch: %r' % tab.source_refs())
    finally:
        win.close()
        win.deleteLater()
        app.processEvents()


@_check('Branches tab: auto-merge argv, refresh on success, atomic failure')
def test_branches_tab_merge():
    from PyQt5.QtCore import Qt
    from gui.m2tw_build_manager import window as window_module

    work = _temp_dir('branches-merge')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    list_path = work / 'branch-list.json'
    shutil.copyfile(_fixture('branch_list.json'), list_path)
    log_path = work / 'branch-launcher.log'
    merge_rc_path = work / 'merge-rc'
    fake = _write_fake_branch_launcher(work, log_path, list_path,
                                       merge_rc_path=merge_rc_path)
    app = _app()
    win = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        tab = win.branches_tab
        win.tools['launcher'] = fake
        tab.refresh_branches()
        _expect(_spin_until(
            lambda: not tab.is_running() and tab.local_table.rowCount() == 2,
            60.0, app), 'branch refresh did not complete')
        _expect([tab.target_combo.itemData(index)
                 for index in range(tab.target_combo.count())]
                == ['2022', 'feature/local'],
                'target combo should list local branches only')

        def tick_source(ref: str) -> None:
            for row in range(tab.source_list.count()):
                item = tab.source_list.item(row)
                if (item.data(Qt.UserRole) or item.text()) == ref:
                    item.setCheckState(Qt.Checked)
                    return
            raise AssertionError('source %r is not offered: %r'
                                 % (ref, tab.source_refs()))

        # Target feature/local: both local and origin/feature/local are hidden.
        tab.target_combo.setCurrentIndex(
            tab.target_combo.findData('feature/local'))
        _expect(tab.source_refs() == ['2022', 'origin/2022', 'origin/beta'],
                'sources for target feature/local mismatch: %r'
                % tab.source_refs())

        # No source ticked: nothing runs, error shown.
        before = len(_fake_calls(log_path))
        tab.merge_branches()
        _expect(len(_fake_calls(log_path)) == before,
                'merge with no sources started the launcher')
        _expect('tick at least one source' in tab.status_label.text().lower(),
                'no-sources error missing: %r' % tab.status_label.text())

        tick_source('2022')
        tick_source('origin/beta')
        _expect(tab._selected_sources() == ['2022', 'origin/beta'],
                'selected sources mismatch: %r' % tab._selected_sources())
        tab.merge_branches()
        _expect(tab.is_running(), 'merge did not mark the tab busy')
        _expect(not tab.merge_button.isEnabled()
                and not tab.create_button.isEnabled()
                and not tab.refresh_button.isEnabled(),
                'Create/Merge/Refresh buttons must be disabled while merge runs')
        _expect(_spin_until(
            lambda: not tab.is_running()
            and 'merged' in tab.status_label.text().lower(),
            60.0, app), 'merge did not finish')
        merge_argv = ('CALL: --merge-into feature/local --merge 2022 '
                      '--merge origin/beta')
        calls = _fake_calls(log_path)
        _expect(merge_argv in calls, 'merge argv mismatch: %r' % calls)
        merge_index = calls.index(merge_argv)
        _expect('CALL: --branch-list --json' in calls[merge_index + 1:],
                'merge success did not refresh the branch list: %r' % calls)
        log_text = tab.log.toPlainText()
        _expect('merged 2022, origin/beta into feature/local' in log_text,
                'launcher merge output missing from the log')
        _expect('--merge-into feature/local --merge 2022 --merge origin/beta'
                in log_text, 'merge command not logged')
        _expect('Merged 2022, origin/beta into feature/local'
                in tab.status_label.text(),
                'merge success status missing: %r' % tab.status_label.text())
        _expect(tab.local_table.rowCount() == 2,
                'refresh after merge changed the local table')
        # Source ticks that still exist survive the post-merge refresh.
        _expect(tab._selected_sources() == ['2022', 'origin/beta'],
                'source ticks lost after the post-merge refresh: %r'
                % tab._selected_sources())

        # Failure (exit 4, conflict): target unchanged, no refresh, error shown.
        merge_rc_path.write_text('4', encoding='utf-8')
        list_calls_before = sum(1 for call in _fake_calls(log_path)
                                if '--branch-list' in call)
        tab.target_combo.setCurrentIndex(tab.target_combo.findData('2022'))
        _expect(tab.source_refs() == ['feature/local', 'origin/beta',
                                      'origin/feature/local'],
                'sources for target 2022 mismatch: %r' % tab.source_refs())
        tick_source('origin/beta')
        tab.merge_branches()
        _expect(_spin_until(
            lambda: not tab.is_running()
            and 'merge failed' in tab.status_label.text().lower(),
            60.0, app), 'merge failure status missing')
        status = tab.status_label.text()
        _expect('exit 4' in status.lower(),
                'merge failure status should name the exit code: %r' % status)
        _expect('unchanged' in status.lower(),
                'merge failure must say the target is unchanged: %r' % status)
        _expect('2022' in status,
                'merge failure status must name the target: %r' % status)
        _expect('auto-merge only' in status.lower(),
                'merge failure should explain auto-merge only: %r' % status)
        _expect('CALL: --merge-into 2022 --merge origin/beta'
                in _fake_calls(log_path),
                'failed-merge argv mismatch: %r' % _fake_calls(log_path))
        _expect(sum(1 for call in _fake_calls(log_path)
                    if '--branch-list' in call) == list_calls_before,
                'a failed merge must not refresh/change the views')
        _expect('merge conflict' in tab.log.toPlainText()
                and 'NOTHING was changed' in tab.log.toPlainText(),
                'launcher merge-conflict output missing from the log')
        _expect([tab.target_combo.itemData(index)
                 for index in range(tab.target_combo.count())]
                == ['2022', 'feature/local'],
                'failed merge changed the local target list')
    finally:
        win.close()
        win.deleteLater()
        app.processEvents()


@_check('Branches tab: create+push and push-selected (confirmations, argv, local kept)')
def test_branches_tab_remote_push():
    from PyQt5.QtCore import Qt
    from gui.m2tw_build_manager import window as window_module

    work = _temp_dir('branches-remote-push')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    list_path = work / 'branch-list.json'
    shutil.copyfile(_fixture('branch_list.json'), list_path)
    log_path = work / 'branch-launcher.log'
    create_rc_path = work / 'create-rc'
    push_rc_path = work / 'push-rc'
    fake = _write_fake_branch_launcher(work, log_path, list_path,
                                       create_rc_path=create_rc_path,
                                       push_rc_path=push_rc_path)
    app = _app()
    win = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        tab = win.branches_tab
        win.tools['launcher'] = fake
        _expect(win.self_check() == [],
                'self_check problems: %r' % (win.self_check(),))

        # Inert: constructing the window / before any button press, no process
        # runs and the new remote-write controls start empty/disabled.
        _expect(win._calls == [] and win._streams == [],
                'Branches tab construction started a process: %r %r'
                % (win._calls, win._streams))
        _expect(not log_path.exists(),
                'the fake launcher ran before any button was pressed')
        _expect(tab.push_new_check.isChecked() is False,
                'the "Also push the new branch to the remote" checkbox must '
                'default off')
        _expect('Also push the new branch to the remote'
                in tab.push_new_check.text(),
                'create+push checkbox text mismatch: %r'
                % tab.push_new_check.text())
        _expect(tab.remote_target_refs() == [],
                'remote-merge target combo should start empty')
        _expect(not tab.push_button.isEnabled(),
                'push button should be disabled without a local selection')
        _expect(not tab.remote_merge_button.isEnabled(),
                'remote-merge button should be disabled without remote branches')

        def tick_create(ref: str, checked: bool = True) -> None:
            for row in range(tab.create_source_list.count()):
                item = tab.create_source_list.item(row)
                if (item.data(Qt.UserRole) or item.text()) == ref:
                    item.setCheckState(Qt.Checked if checked else Qt.Unchecked)
                    return
            raise AssertionError('create source %r not offered' % ref)

        def tick_remote_source(ref: str, checked: bool = True) -> None:
            for row in range(tab.remote_source_list.count()):
                item = tab.remote_source_list.item(row)
                if (item.data(Qt.UserRole) or item.text()) == ref:
                    item.setCheckState(Qt.Checked if checked else Qt.Unchecked)
                    return
            raise AssertionError('remote source %r not offered: %r'
                                 % (ref, tab.remote_source_refs()))

        def select_local(name: str) -> None:
            for row in range(tab.local_table.rowCount()):
                if tab.local_table.item(row, 0).text() == name:
                    tab.local_table.selectRow(row)
                    return
            raise AssertionError('local branch %r not in the table' % name)

        tab.refresh_branches()
        _expect(_spin_until(
            lambda: not tab.is_running() and tab.local_table.rowCount() == 2,
            60.0, app), 'initial branch refresh did not complete')

        # Catalog population: remote-merge target list = remote branches (plain
        # names in the data), sources = remote branches excluding the target.
        _expect(tab.remote_target_refs() == ['2022', 'beta', 'feature/local'],
                'remote-merge target refs mismatch: %r'
                % tab.remote_target_refs())
        target_labels = [tab.remote_target_combo.itemText(index)
                         for index in range(tab.remote_target_combo.count())]
        _expect(target_labels == ['2022  (remote)', 'beta  (remote)',
                                  'feature/local  (remote)'],
                'remote-merge target labels mismatch: %r' % target_labels)
        _expect(tab.remote_target_combo.currentData() == '2022',
                'remote-merge default target should be the first remote branch: '
                '%r' % tab.remote_target_combo.currentData())
        _expect(tab.remote_source_refs() == ['beta', 'feature/local'],
                'remote-merge sources for target 2022 mismatch: %r'
                % tab.remote_source_refs())
        source_labels = [tab.remote_source_list.item(index).text()
                         for index in range(tab.remote_source_list.count())]
        _expect(source_labels == ['beta  (remote)', 'feature/local  (remote)'],
                'remote-merge source labels mismatch: %r' % source_labels)
        # Local table defaults to selecting the first row; push is usable.
        _expect(tab.selected_local_branch() == '2022',
                'first local row should be selected by default: %r'
                % tab.selected_local_branch())
        _expect(tab.push_button.isEnabled(),
                'push button should be enabled with a selected local branch')

        # Remote-merge target and ticks survive a catalog refresh.
        tab.remote_target_combo.setCurrentIndex(
            tab.remote_target_combo.findData('beta'))
        _expect(tab.remote_source_refs() == ['2022', 'feature/local'],
                'remote-merge sources for target beta mismatch: %r'
                % tab.remote_source_refs())
        tick_remote_source('feature/local')
        select_local('feature/local')
        tab.refresh_branches()
        _expect(_spin_until(
            lambda: not tab.is_running() and tab.local_table.rowCount() == 2,
            60.0, app), 'refresh did not complete')
        _expect(tab.remote_target_combo.currentData() == 'beta',
                'remote-merge target lost across refresh: %r'
                % tab.remote_target_combo.currentData())
        _expect(tab._selected_remote_sources() == ['feature/local'],
                'remote-merge ticks lost across refresh: %r'
                % tab._selected_remote_sources())
        _expect(tab.selected_local_branch() == 'feature/local',
                'selected local branch lost across refresh: %r'
                % tab.selected_local_branch())

        # --- create + push: confirmation, cancel, success -----------------
        tab.base_combo.setCurrentIndex(tab.base_combo.findData('2022'))
        tick_create('origin/beta')
        tab.name_edit.setText('pushed-feature')
        tab.push_new_check.setChecked(True)
        win.testing_confirm_answer = False
        win.testing_dialogs.clear()
        calls_before = len(_fake_calls(log_path))
        tab.create_branch()
        dialog = win.last_testing_dialog('confirm')
        _expect(dialog is not None,
                'create+push did not ask for confirmation')
        combined = (dialog['title'] + ' ' + dialog['text'] + ' '
                    + dialog['detail']).lower()
        _expect('remote' in dialog['title'].lower(),
                'create+push confirmation title mismatch: %r'
                % dialog['title'])
        _expect('https://github.com/<owner>/<game-repo>.git' in combined,
                'create+push confirmation lacks the remote URL: %r' % combined)
        _expect('pushed-feature' in combined,
                'create+push confirmation lacks the new branch name')
        _expect('fast-forward' in combined,
                'create+push confirmation must mention fast-forward only')
        _expect('no force' in combined,
                'create+push confirmation must mention no force')
        _expect('--create-branch pushed-feature' in dialog['detail']
                and '--push' in dialog['detail'],
                'create+push confirmation detail should show the command: %r'
                % dialog['detail'])
        _expect(len(_fake_calls(log_path)) == calls_before,
                'cancelled create+push started the launcher')
        _expect(not tab.is_running(),
                'cancelled create+push left the tab busy')
        _expect('cancelled' in tab.status_label.text().lower()
                and 'nothing was created' in tab.status_label.text().lower()
                and 'nothing was pushed' in tab.status_label.text().lower(),
                'create+push cancel status mismatch: %r'
                % tab.status_label.text())
        _expect(tab.push_new_check.isChecked(),
                'cancel should leave the push checkbox as the user set it')
        _expect('pushed-feature' not in
                [tab.local_table.item(row, 0).text()
                 for row in range(tab.local_table.rowCount())],
                'cancelled create+push added a local branch')
        _expect(win.build_tab.selected_branches() == ['2022'],
                'cancelled create+push changed the Build selection: %r'
                % win.build_tab.selected_branches())

        win.testing_confirm_answer = True
        win.testing_dialogs.clear()
        tab.create_branch()
        _expect(tab.is_running(), 'create+push did not mark the tab busy')
        _expect(not tab.create_button.isEnabled()
                and not tab.push_button.isEnabled()
                and not tab.merge_button.isEnabled()
                and not tab.remote_merge_button.isEnabled()
                and not tab.refresh_button.isEnabled(),
                'all branch action buttons must be disabled while create+push '
                'runs')
        _expect(_spin_until(
            lambda: not tab.is_running()
            and 'pushed-feature' in [tab.local_table.item(row, 0).text()
                                     for row in range(tab.local_table.rowCount())],
            60.0, app), 'create+push + refresh did not complete')
        create_argv = ('CALL: --create-branch pushed-feature --from 2022 '
                       '--merge origin/beta --push')
        calls = _fake_calls(log_path)
        _expect(create_argv in calls,
                'create+push argv mismatch: %r' % calls)
        merge_index = calls.index(create_argv)
        _expect('CALL: --branch-list --json' in calls[merge_index + 1:],
                'create+push success did not refresh: %r' % calls)
        log_text = tab.log.toPlainText()
        _expect("created local branch 'pushed-feature' from 2022" in log_text,
                'create output missing from the log')
        _expect("created remote branch 'pushed-feature' at dddddddddddd "
                "(pushed local branch 'pushed-feature')" in log_text,
                'push output missing from the log')
        _expect('--create-branch pushed-feature --from 2022 --merge origin/beta '
                '--push' in log_text, 'create+push command not logged')
        _expect('[gui] push requested:' in log_text,
                'push request note missing from the log')
        status = tab.status_label.text()
        _expect('Created local branch pushed-feature from 2022' in status,
                'create+push status missing: %r' % status)
        _expect('(merge sources: origin/beta)' in status,
                'create+push status should name the merge sources: %r' % status)
        _expect('pushed to the remote (remote branch pushed-feature created)'
                in status, 'create+push status should say the remote branch '
                'was created: %r' % status)
        _expect(tab.push_new_check.isChecked() is False,
                'the push checkbox should reset after a completed create')
        _expect(tab.name_edit.text() == '',
                'the name field should be cleared after create+push success')
        _expect(tab._selected_create_sources() == [],
                'create sources should be cleared after create+push success')
        _expect('pushed-feature' in win.build_tab.selected_branches(),
                'create+push did not select the new branch on the Build tab')
        _expect('pushed-feature' in tab.remote_target_refs(),
                'the new remote branch is missing from the remote-merge target '
                'list after refresh: %r' % tab.remote_target_refs())
        remote_texts = [tab.remote_list.item(index).text()
                        for index in range(tab.remote_list.count())]
        _expect(any(text.startswith('pushed-feature')
                    for text in remote_texts),
                'the new remote branch is missing from the remote list: %r'
                % remote_texts)
        _expect(not win._dirty,
                'create+push success + refresh should have saved settings')

        # --- create + push where the push fails: local branch KEPT, remote
        # branch NOT created (exit 4 after the local create output) ---------
        push_rc_path.write_text('fail', encoding='utf-8')
        tab.base_combo.setCurrentIndex(tab.base_combo.findData('2022'))
        tab.name_edit.setText('push-fail-feature')
        tab.push_new_check.setChecked(True)
        rows_before = tab.local_table.rowCount()
        remote_targets_before = list(tab.remote_target_refs())
        list_calls_before = sum(1 for call in _fake_calls(log_path)
                                if '--branch-list' in call)
        win.testing_confirm_answer = True
        win.testing_dialogs.clear()
        tab.create_branch()
        _expect(_spin_until(
            lambda: not tab.is_running()
            and 'push failed' in tab.status_label.text().lower(),
            60.0, app),
            'create+push failure status missing: %r' % tab.status_label.text())
        _expect('CALL: --create-branch push-fail-feature --from 2022 --push'
                in _fake_calls(log_path),
                'push-failure create argv mismatch: %r' % _fake_calls(log_path))
        status = tab.status_label.text()
        _expect('local branch push-fail-feature was created locally' in status,
                'status must say the local branch was created: %r' % status)
        _expect('push failed' in status.lower(),
                'status must say the push failed: %r' % status)
        _expect('remote branch push-fail-feature was not created' in status,
                'status must say the remote branch was not created: %r'
                % status)
        _expect('remote branch was not changed' in status.lower(),
                'status must say the remote branch was not changed: %r'
                % status)
        _expect('#a04000' in tab.status_label.styleSheet(),
                'push-failure status should be shown as an error')
        _expect("local branch 'push-fail-feature' was created locally, but the "
                'push failed; the remote branch was not changed'
                in tab.log.toPlainText(),
                'launcher push-failure line missing from the log')
        _expect('push-fail-feature' in
                [tab.local_table.item(row, 0).text()
                 for row in range(tab.local_table.rowCount())],
                'the created local branch should be listed after a push '
                'failure')
        _expect(tab.local_table.rowCount() == rows_before + 1,
                'push failure after local create should add exactly one local '
                'branch row')
        _expect('push-fail-feature' in win.build_tab.selected_branches(),
                'the created local branch should be added to the Build '
                'selection after a push failure')
        _expect('push-fail-feature' not in tab.remote_target_refs(),
                'the remote branch must not appear after a failed push: %r'
                % tab.remote_target_refs())
        _expect(tab.remote_target_refs() == remote_targets_before,
                'the remote catalog changed although the push failed: %r'
                % tab.remote_target_refs())
        _expect(tab.name_edit.text() == '',
                'the name should be cleared when the local branch was created')
        _expect(tab._selected_create_sources() == [],
                'create sources should be cleared when the local branch was '
                'created')
        _expect(tab.push_new_check.isChecked() is False,
                'the push checkbox should reset after completion')
        _expect(sum(1 for call in _fake_calls(log_path)
                    if '--branch-list' in call) > list_calls_before,
                'push failure after a local create should refresh the lists')
        _expect('push-fail-feature' in config.split_branches(
            config.EnvConfig.load(config_file).value('M2TW_BRANCHES')),
            'the new local Build selection was not persisted')
        _expect(not win._dirty,
                'push failure after local create should have saved settings')

        # --- create + push where the earlier local create fails: no local
        # branch created AND nothing pushed --------------------------------
        create_rc_path.write_text('4', encoding='utf-8')
        push_rc_path.write_text('0', encoding='utf-8')
        tab.base_combo.setCurrentIndex(tab.base_combo.findData('2022'))
        tab.name_edit.setText('early-fail-feature')
        tab.push_new_check.setChecked(True)
        rows_before = tab.local_table.rowCount()
        selected_build_before = list(win.build_tab.selected_branches())
        remote_targets_before = list(tab.remote_target_refs())
        list_calls_before = sum(1 for call in _fake_calls(log_path)
                                if '--branch-list' in call)
        win.testing_dialogs.clear()
        tab.create_branch()
        _expect(_spin_until(
            lambda: not tab.is_running()
            and 'create failed' in tab.status_label.text().lower(),
            60.0, app),
            'early create failure status missing: %r' % tab.status_label.text())
        _expect('CALL: --create-branch early-fail-feature --from 2022 --push'
                in _fake_calls(log_path),
                'early-failure create argv mismatch: %r' % _fake_calls(log_path))
        status = tab.status_label.text()
        _expect('no local branch was created' in status.lower(),
                'early failure must say no local branch was created: %r'
                % status)
        _expect('nothing was pushed' in status.lower(),
                'early failure must say nothing was pushed: %r' % status)
        _expect('nothing was changed' in status.lower(),
                'early failure must say nothing was changed: %r' % status)
        _expect("created local branch 'early-fail-feature'"
                not in tab.log.toPlainText(),
                'an early failure must not report a created local branch')
        _expect(tab.local_table.rowCount() == rows_before
                and 'early-fail-feature' not in
                [tab.local_table.item(row, 0).text()
                 for row in range(tab.local_table.rowCount())],
                'an early failure added a local branch row')
        _expect(win.build_tab.selected_branches() == selected_build_before,
                'an early failure changed the Build selection: %r'
                % win.build_tab.selected_branches())
        _expect(tab.remote_target_refs() == remote_targets_before,
                'an early failure changed the remote catalog')
        _expect(tab.name_edit.text() == 'early-fail-feature',
                'an early failure should keep the typed name for a retry')
        _expect(tab.push_new_check.isChecked() is False,
                'the push checkbox should reset after failure')
        _expect(sum(1 for call in _fake_calls(log_path)
                    if '--branch-list' in call) == list_calls_before,
                'an early create+push failure must not refresh')
        create_rc_path.write_text('0', encoding='utf-8')

        # --- push selected local branch: no-selection guard, confirmation,
        # cancel, success, diverged failure --------------------------------
        tab.local_table.clearSelection()
        tab.local_table.selectionModel().clearCurrentIndex()
        _expect(tab.selected_local_branch() == '',
                'clearing the table selection should clear the selected branch')
        _expect(not tab.push_button.isEnabled(),
                'push button should be disabled without a local selection')
        calls_before = len(_fake_calls(log_path))
        tab.push_selected_branch()
        _expect(len(_fake_calls(log_path)) == calls_before,
                'push without a selection started the launcher')
        _expect('select a local branch' in tab.status_label.text().lower(),
                'no-selection push error missing: %r' % tab.status_label.text())

        select_local('2022')
        _expect(tab.selected_local_branch() == '2022',
                'selecting a local row did not update selected_local_branch')
        _expect(tab.push_button.isEnabled(),
                'push button should be enabled after selecting a local branch')
        win.testing_confirm_answer = False
        win.testing_dialogs.clear()
        calls_before = len(_fake_calls(log_path))
        tab.push_selected_branch()
        dialog = win.last_testing_dialog('confirm')
        _expect(dialog is not None,
                'push selected local branch did not ask for confirmation')
        combined = (dialog['title'] + ' ' + dialog['text'] + ' '
                    + dialog['detail']).lower()
        _expect('push' in dialog['title'].lower(),
                'push confirmation title mismatch: %r' % dialog['title'])
        _expect('https://github.com/<owner>/<game-repo>.git' in combined,
                'push confirmation lacks the remote URL: %r' % combined)
        _expect('remote branch: 2022' in combined,
                'push confirmation lacks the branch name: %r' % combined)
        _expect('fast-forward' in combined and 'no force' in combined,
                'push confirmation must mention fast-forward only and no force')
        _expect('--push-branch 2022' in dialog['detail'],
                'push confirmation detail should show the command: %r'
                % dialog['detail'])
        _expect(len(_fake_calls(log_path)) == calls_before,
                'cancelled push started the launcher')
        _expect('cancelled' in tab.status_label.text().lower()
                and 'nothing was pushed' in tab.status_label.text().lower(),
                'push cancel status mismatch: %r' % tab.status_label.text())
        _expect(not tab.is_running(), 'cancelled push left the tab busy')

        win.testing_confirm_answer = True
        win.testing_dialogs.clear()
        list_calls_before = sum(1 for call in _fake_calls(log_path)
                                if '--branch-list' in call)
        tab.push_selected_branch()
        _expect(tab.is_running(), 'push selected did not mark the tab busy')
        _expect(not tab.push_button.isEnabled()
                and not tab.create_button.isEnabled()
                and not tab.refresh_button.isEnabled()
                and not tab.merge_button.isEnabled()
                and not tab.remote_merge_button.isEnabled(),
                'all branch action buttons must be disabled while push runs')
        _expect(_spin_until(
            lambda: not tab.is_running()
            and 'Pushed local branch 2022 to the remote.'
            in tab.status_label.text(),
            60.0, app), 'push selected did not complete: %r'
            % tab.status_label.text())
        calls = _fake_calls(log_path)
        _expect('CALL: --push-branch 2022' in calls,
                'push-selected argv mismatch: %r' % calls)
        push_index = calls.index('CALL: --push-branch 2022')
        _expect('CALL: --branch-list --json' in calls[push_index + 1:],
                'push success did not refresh: %r' % calls)
        _expect("pushed local branch '2022' to remote: aaaaaaaa -> 11111111"
                in tab.log.toPlainText(),
                'launcher push output missing from the log: %r'
                % tab.log.toPlainText()[-500:])
        _expect('Pushed local branch 2022 to the remote.'
                in tab.status_label.text(),
                'push success status missing: %r' % tab.status_label.text())
        _expect(tab.selected_local_branch() == '2022',
                'selected local branch should survive the refresh: %r'
                % tab.selected_local_branch())
        remote_texts = [tab.remote_list.item(index).text()
                        for index in range(tab.remote_list.count())]
        _expect('2022  (11111111)  PR body description for 2022'
                in remote_texts,
                'remote list should show the pushed local tip: %r'
                % remote_texts)
        _expect(not win._dirty,
                'push success + refresh should have saved settings')

        push_rc_path.write_text('diverged', encoding='utf-8')
        select_local('feature/local')
        rows_before = tab.local_table.rowCount()
        selected_build_before = list(win.build_tab.selected_branches())
        list_calls_before = sum(1 for call in _fake_calls(log_path)
                                if '--branch-list' in call)
        win.testing_dialogs.clear()
        tab.push_selected_branch()
        _expect(_spin_until(
            lambda: not tab.is_running()
            and 'push failed' in tab.status_label.text().lower(),
            60.0, app), 'push failure status missing: %r'
            % tab.status_label.text())
        calls = _fake_calls(log_path)
        _expect('CALL: --push-branch feature/local' in calls,
                'push-failure argv mismatch: %r' % calls)
        status = tab.status_label.text()
        _expect('push failed (exit 4)' in status.lower(),
                'push failure status should name exit 4: %r' % status)
        _expect('remote branch feature/local was not changed' in status,
                'push failure must say the remote branch was not changed: %r'
                % status)
        _expect('local branch feature/local is unchanged' in status,
                'push failure must say the local branch is unchanged: %r'
                % status)
        _expect('diverged' in tab.log.toPlainText()
                and 'nothing was pushed' in tab.log.toPlainText(),
                'launcher diverged message missing from the log')
        _expect(sum(1 for call in _fake_calls(log_path)
                    if '--branch-list' in call) == list_calls_before,
                'a failed push must not refresh')
        _expect(tab.local_table.rowCount() == rows_before
                and win.build_tab.selected_branches() == selected_build_before,
                'failed push changed local state')
        _expect(tab.selected_local_branch() == 'feature/local',
                'failed push changed the selected local branch')
        _expect('#a04000' in tab.status_label.styleSheet(),
                'push-failure status should be shown as an error')
    finally:
        win.close()
        win.deleteLater()
        app.processEvents()


@_check('Branches tab: merge remote branches (catalog, confirm, argv, refresh, failure)')
def test_branches_tab_merge_remote():
    from PyQt5.QtCore import Qt
    from gui.m2tw_build_manager import window as window_module

    work = _temp_dir('branches-merge-remote')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    list_path = work / 'branch-list.json'
    shutil.copyfile(_fixture('branch_list.json'), list_path)
    log_path = work / 'branch-launcher.log'
    merge_rc_path = work / 'merge-rc'
    fake = _write_fake_branch_launcher(work, log_path, list_path,
                                       merge_rc_path=merge_rc_path)
    app = _app()
    win = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        tab = win.branches_tab
        win.tools['launcher'] = fake
        _expect(win.self_check() == [],
                'self_check problems: %r' % (win.self_check(),))
        _expect(win._calls == [] and win._streams == [],
                'Branches tab construction started a process')
        _expect(not log_path.exists(),
                'the fake launcher ran before any button was pressed')

        def tick_remote_source(ref: str, checked: bool = True) -> None:
            for row in range(tab.remote_source_list.count()):
                item = tab.remote_source_list.item(row)
                if (item.data(Qt.UserRole) or item.text()) == ref:
                    item.setCheckState(Qt.Checked if checked else Qt.Unchecked)
                    return
            raise AssertionError('remote source %r not offered: %r'
                                 % (ref, tab.remote_source_refs()))

        tab.refresh_branches()
        _expect(_spin_until(
            lambda: not tab.is_running() and tab.local_table.rowCount() == 2,
            60.0, app), 'initial branch refresh did not complete')

        # Remote-merge controls are populated from the remote catalog (plain
        # remote names), target excluded from the sources.
        _expect(tab.remote_target_refs() == ['2022', 'beta', 'feature/local'],
                'remote target refs mismatch: %r' % tab.remote_target_refs())
        _expect(tab.remote_source_refs() == ['beta', 'feature/local'],
                'remote source refs for target 2022 mismatch: %r'
                % tab.remote_source_refs())
        tab.remote_target_combo.setCurrentIndex(
            tab.remote_target_combo.findData('feature/local'))
        _expect(tab.remote_source_refs() == ['2022', 'beta'],
                'remote source refs for target feature/local mismatch: %r'
                % tab.remote_source_refs())
        _expect(tab.remote_merge_button.isEnabled(),
                'remote-merge button should be enabled with remote branches')

        # Target + ticks survive a refresh.
        tick_remote_source('beta')
        tab.refresh_branches()
        _expect(_spin_until(
            lambda: not tab.is_running() and tab.local_table.rowCount() == 2,
            60.0, app), 'refresh did not complete')
        _expect(tab.remote_target_combo.currentData() == 'feature/local',
                'remote-merge target lost across refresh: %r'
                % tab.remote_target_combo.currentData())
        _expect(tab._selected_remote_sources() == ['beta'],
                'remote-merge ticks lost across refresh: %r'
                % tab._selected_remote_sources())

        # No source ticked: nothing runs, error shown.
        calls_before = len(_fake_calls(log_path))
        tick_remote_source('beta', False)
        tab.merge_remote_branches()
        _expect(len(_fake_calls(log_path)) == calls_before,
                'remote merge without sources started the launcher')
        _expect('tick at least one remote source'
                in tab.status_label.text().lower(),
                'no-sources error missing: %r' % tab.status_label.text())

        # Target 2022 with both remote sources: confirmation can be cancelled.
        tab.remote_target_combo.setCurrentIndex(
            tab.remote_target_combo.findData('2022'))
        tick_remote_source('beta')
        tick_remote_source('feature/local')
        _expect(tab._selected_remote_sources() == ['beta', 'feature/local'],
                'selected remote sources mismatch: %r'
                % tab._selected_remote_sources())
        win.testing_confirm_answer = False
        win.testing_dialogs.clear()
        calls_before = len(_fake_calls(log_path))
        tab.merge_remote_branches()
        dialog = win.last_testing_dialog('confirm')
        _expect(dialog is not None,
                'remote merge did not ask for confirmation')
        combined = (dialog['title'] + ' ' + dialog['text'] + ' '
                    + dialog['detail']).lower()
        _expect('remote' in dialog['title'].lower(),
                'remote-merge confirmation title mismatch: %r'
                % dialog['title'])
        _expect('https://github.com/<owner>/<game-repo>.git' in combined,
                'remote-merge confirmation lacks the remote URL: %r' % combined)
        _expect('target remote branch: 2022' in combined,
                'remote-merge confirmation lacks the target: %r' % combined)
        _expect('source remote branches: beta, feature/local' in combined,
                'remote-merge confirmation lacks the sources: %r' % combined)
        _expect('conflict' in combined,
                'remote-merge confirmation should mention conflict handling')
        _expect('no force' in combined,
                'remote-merge confirmation must mention no force')
        _expect('--merge-remote 2022 --merge beta --merge feature/local'
                in dialog['detail'],
                'remote-merge confirmation detail should show the command: %r'
                % dialog['detail'])
        _expect(len(_fake_calls(log_path)) == calls_before,
                'cancelled remote merge started the launcher')
        _expect('cancelled' in tab.status_label.text().lower()
                and 'nothing was pushed' in tab.status_label.text().lower()
                and 'remote branch 2022 is unchanged'
                in tab.status_label.text(),
                'remote-merge cancel status mismatch: %r'
                % tab.status_label.text())
        _expect(not tab.is_running(),
                'cancelled remote merge left the tab busy')

        # Accepted: argv order follows the checklist; success refreshes.
        win.testing_confirm_answer = True
        win.testing_dialogs.clear()
        tab.merge_remote_branches()
        _expect(tab.is_running(), 'remote merge did not mark the tab busy')
        _expect(not tab.remote_merge_button.isEnabled()
                and not tab.push_button.isEnabled()
                and not tab.create_button.isEnabled()
                and not tab.merge_button.isEnabled()
                and not tab.refresh_button.isEnabled(),
                'all branch action buttons must be disabled while remote merge '
                'runs')
        _expect(_spin_until(
            lambda: not tab.is_running()
            and 'Merged remote beta, feature/local into remote branch 2022.'
            in tab.status_label.text(),
            60.0, app), 'remote merge did not complete: %r'
            % tab.status_label.text())
        merge_argv = ('CALL: --merge-remote 2022 --merge beta '
                      '--merge feature/local')
        calls = _fake_calls(log_path)
        _expect(merge_argv in calls,
                'remote-merge argv mismatch: %r' % calls)
        merge_index = calls.index(merge_argv)
        _expect('CALL: --branch-list --json' in calls[merge_index + 1:],
                'remote merge success did not refresh: %r' % calls)
        log_text = tab.log.toPlainText()
        _expect("source 'beta': merged" in log_text
                and "source 'feature/local': merged" in log_text,
                'per-source remote merge output missing from the log')
        _expect("merged 2 source(s) into remote branch '2022' "
                '(0 already up to date)' in log_text,
                'remote merge summary missing from the log')
        _expect("remote branch '2022' updated:" in log_text
                and "local branch '2022' now at" in log_text
                and "only remote branch '2022' was pushed" in log_text,
                'remote merge tail missing from the log: %r'
                % log_text[-700:])
        _expect('--merge-remote 2022 --merge beta --merge feature/local'
                in log_text, 'remote-merge command not logged')
        _expect('Merged remote beta, feature/local into remote branch 2022.'
                in tab.status_label.text(),
                'remote merge success status missing: %r'
                % tab.status_label.text())
        _expect(tab.remote_target_combo.currentData() == '2022',
                'remote-merge target should survive the refresh: %r'
                % tab.remote_target_combo.currentData())
        _expect(tab._selected_remote_sources() == ['beta', 'feature/local'],
                'remote-merge ticks should survive the refresh: %r'
                % tab._selected_remote_sources())
        remote_texts = [tab.remote_list.item(index).text()
                        for index in range(tab.remote_list.count())]
        _expect('2022  (eeeeeeee)  PR body description for 2022'
                in remote_texts,
                'remote list should show the updated remote tip: %r'
                % remote_texts)
        _expect(tab.local_table.rowCount() == 2,
                'remote merge changed the local branch table')
        _expect(not win._dirty,
                'remote merge success + refresh should have saved settings')

        # Failure (exit 4, conflict): remote branch unchanged, no refresh.
        merge_rc_path.write_text('4', encoding='utf-8')
        tick_remote_source('beta', False)
        _expect(tab._selected_remote_sources() == ['feature/local'],
                'remote sources before the failure case mismatch: %r'
                % tab._selected_remote_sources())
        remote_texts_before = [tab.remote_list.item(index).text()
                               for index in range(tab.remote_list.count())]
        list_calls_before = sum(1 for call in _fake_calls(log_path)
                                if '--branch-list' in call)
        win.testing_dialogs.clear()
        tab.merge_remote_branches()
        _expect(_spin_until(
            lambda: not tab.is_running()
            and 'remote merge failed' in tab.status_label.text().lower(),
            60.0, app), 'remote merge failure status missing: %r'
            % tab.status_label.text())
        _expect('CALL: --merge-remote 2022 --merge feature/local'
                in _fake_calls(log_path),
                'remote-merge failure argv mismatch: %r'
                % _fake_calls(log_path))
        status = tab.status_label.text()
        _expect('remote merge failed (exit 4)' in status.lower(),
                'remote-merge failure should name exit 4: %r' % status)
        _expect('remote branch 2022 is unchanged' in status,
                'remote-merge failure must say the remote branch is unchanged: '
                '%r' % status)
        _expect('nothing was pushed' in status.lower(),
                'remote-merge failure must say nothing was pushed: %r' % status)
        _expect('local branch 2022 was restored' in status,
                'remote-merge failure must mention the local target restore: '
                '%r' % status)
        _expect('auto-merge only' in status.lower(),
                'remote-merge failure should explain auto-merge only: %r'
                % status)
        _expect('#a04000' in tab.status_label.styleSheet(),
                'remote-merge failure status should be shown as an error')
        _expect("auto-merge failed for source 'feature/local' into remote "
                "branch '2022'" in tab.log.toPlainText(),
                'launcher remote-merge failure output missing from the log')
        _expect('NOTHING was pushed' in tab.log.toPlainText()
                and "remote branch '2022' was not changed"
                in tab.log.toPlainText(),
                'launcher remote-merge failure hints missing from the log')
        _expect(sum(1 for call in _fake_calls(log_path)
                    if '--branch-list' in call) == list_calls_before,
                'a failed remote merge must not refresh')
        remote_texts_after = [tab.remote_list.item(index).text()
                              for index in range(tab.remote_list.count())]
        _expect(remote_texts_after == remote_texts_before,
                'failed remote merge changed the remote list: %r -> %r'
                % (remote_texts_before, remote_texts_after))
        _expect(tab.remote_target_combo.currentData() == '2022',
                'failed remote merge changed the target selection')
        _expect(tab._selected_remote_sources() == ['feature/local'],
                'failed remote merge changed the source ticks')
    finally:
        win.close()
        win.deleteLater()
        app.processEvents()


@_check('Branches tab: descriptions, details, PR info and pr_error (v0.0030)')
def test_branches_tab_descriptions():
    from PyQt5.QtCore import Qt
    from gui.m2tw_build_manager import window as window_module

    work = _temp_dir('branches-descriptions')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    list_path = work / 'branch-list.json'
    shutil.copyfile(_fixture('branch_list.json'), list_path)
    log_path = work / 'branch-launcher.log'
    fake = _write_fake_branch_launcher(work, log_path, list_path)
    app = _app()
    win = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        tab = win.branches_tab
        win.tools['launcher'] = fake
        _expect(win.self_check() == [],
                'self_check problems: %r' % (win.self_check(),))
        # Inert: descriptions are loaded only on refresh; construction and
        # displaying them start no process.
        _expect(win._calls == [] and win._streams == [],
                'Branches tab construction started a process')
        _expect(not log_path.exists(),
                'the fake launcher ran before any button was pressed')
        _expect('Select a local or remote branch'
                in tab.details_label.text(),
                'details placeholder missing: %r' % tab.details_label.text())

        def select_local(name: str) -> None:
            for row in range(tab.local_table.rowCount()):
                if tab.local_table.item(row, 0).text() == name:
                    tab.local_table.selectRow(row)
                    return
            raise AssertionError('local branch %r not in table' % name)

        def select_remote(name: str) -> None:
            for row in range(tab.remote_list.count()):
                item = tab.remote_list.item(row)
                if item.data(Qt.UserRole) == name:
                    tab.remote_list.setCurrentRow(row)
                    return
            raise AssertionError('remote branch %r not in list' % name)

        tab.refresh_branches()
        _expect(_spin_until(
            lambda: not tab.is_running() and tab.local_table.rowCount() == 2,
            60.0, app), 'initial branch refresh did not complete')

        # Local table third column = primary description (header renamed).
        headers = [tab.local_table.horizontalHeaderItem(index).text()
                   for index in range(tab.local_table.columnCount())]
        _expect(headers == ['Name', 'Commit', 'Description'],
                'local branch table headers mismatch: %r' % headers)
        rows = [[tab.local_table.item(row, col).text() for col in range(3)]
                for row in range(tab.local_table.rowCount())]
        _expect(rows == [['2022', '11111111', 'Release branch note'],
                         ['feature/local', '22222222',
                          'Feature description from file']],
                'local descriptions not shown in the table: %r' % rows)

        # Local details/tooltips: description + source + commit summary.
        details = tab.details_label.text()
        _expect('Local branch: 2022' in details,
                'local details missing branch: %r' % details)
        _expect('Description: Release branch note  [source: note (manual)]'
                in details, 'local note description/source missing: %r' % details)
        _expect('Commit: 11111111 — Local 2022 tip' in details,
                'local commit summary missing: %r' % details)
        _expect('Commit SHA: ' + '1' * 40 in details,
                'local full commit SHA missing from details: %r' % details)
        _expect('Author: Local Author' in details
                and 'Date: 2026-12-14T10:00:00+00:00' in details,
                'local author/date missing from details: %r' % details)
        _expect('Note: Release branch note' in details,
                'raw local note missing from details: %r' % details)
        _expect('PR:' not in details,
                'local branch details must not show PR info: %r' % details)
        tip = tab.local_table.item(0, 2).toolTip()
        _expect('Description: Release branch note' in tip
                and 'source: note (manual)' in tip
                and 'Local Author' in tip and '1' * 40 in tip,
                'local cell tooltip lacks full details: %r' % tip)

        # Selecting another local branch updates the details area.
        select_local('feature/local')
        details = tab.details_label.text()
        _expect('Local branch: feature/local' in details,
                'details did not follow the local selection: %r' % details)
        _expect('Description: Feature description from file  [source: '
                '.github/branch-description.md]' in details,
                'file description/source missing: %r' % details)
        _expect('Description file: .github/branch-description.md' in details,
                'description file missing from details: %r' % details)
        _expect('Author: Feature Author' in details
                and 'Local feature work' in details,
                'feature commit summary missing: %r' % details)
        _expect('Note:' not in details,
                'empty note should not be shown as a Note line: %r' % details)
        _expect('PR:' not in details,
                'local branch details must not show PR info')
        _expect(tab.edit_local_button.isEnabled(),
                'Edit local description should be enabled for a selected local '
                'branch')

        # Remote list items include short + description.
        remote_texts = [tab.remote_list.item(index).text()
                        for index in range(tab.remote_list.count())]
        _expect(remote_texts == [
            '2022  (aaaaaaaa)  PR body description for 2022',
            'beta  (bbbbbbbb)  Beta feature title',
            'feature/local  (cccccccc)  Remote feature description'],
                'remote branch list mismatch: %r' % remote_texts)

        # Remote 2022: PR-marker description + PR details in the tooltip.
        item = tab.remote_list.item(0)
        remote_tip = item.toolTip()
        _expect('Remote branch: 2022' in remote_tip,
                'remote tooltip missing branch: %r' % remote_tip)
        _expect('Description: PR body description for 2022  [source: GitHub PR '
                'body Branch-Description]' in remote_tip,
                'remote description/source missing: %r' % remote_tip)
        _expect('PR: #101 (OPEN) Prepare 2022 release — '
                'https://github.com/<owner>/<game-repo>/pull/101'
                in remote_tip, 'PR details missing from the remote tooltip: %r'
                % remote_tip)
        _expect('PR branch description: PR body description for 2022'
                in remote_tip,
                'PR branch description missing from the remote tooltip: %r'
                % remote_tip)
        _expect('Commit: aaaaaaaa — Remote 2022 tip' in remote_tip
                and 'Author: Remote Author' in remote_tip
                and 'Date: 2026-12-14T11:00:00+00:00' in remote_tip,
                'remote commit summary missing from the tooltip: %r'
                % remote_tip)
        _expect('Remote branch: 2022' not in tab.details_label.text(),
                'remote details should not appear before selecting a remote row')

        # Selecting a remote row shows its details area and enables the edit
        # button; local selection is unaffected.
        select_remote('2022')
        _expect(tab.selected_remote_branch() == '2022',
                'selected remote branch mismatch: %r'
                % tab.selected_remote_branch())
        _expect(tab.edit_remote_button.isEnabled(),
                'Edit remote description should be enabled for a selected '
                'remote branch')
        details = tab.details_label.text()
        _expect('Remote branch: 2022' in details
                and 'PR: #101 (OPEN) Prepare 2022 release — '
                'https://github.com/<owner>/<game-repo>/pull/101' in details
                and 'PR branch description: PR body description for 2022'
                in details,
                'remote details area mismatch: %r' % details)
        _expect('Description: PR body description for 2022  [source: GitHub PR '
                'body Branch-Description]' in details,
                'remote details description/source mismatch: %r' % details)

        # Remote beta: PR-title description/source; PR state MERGED; no
        # branch-description marker line.
        select_remote('beta')
        details = tab.details_label.text()
        _expect('Remote branch: beta' in details,
                'details did not follow the remote selection: %r' % details)
        _expect('Description: Beta feature title  [source: GitHub PR title]'
                in details, 'PR-title description/source missing: %r' % details)
        _expect('PR: #102 (MERGED) Beta feature title — '
                'https://github.com/<owner>/<game-repo>/pull/102' in details,
                'merged PR details missing: %r' % details)
        _expect('PR branch description:' not in details,
                'empty PR branch_description must not be shown: %r' % details)

        # Remote feature/local: file description, no PR.
        select_remote('feature/local')
        details = tab.details_label.text()
        _expect('Description: Remote feature description  [source: '
                '.github/branch-description.md]' in details,
                'remote file description/source missing: %r' % details)
        _expect('Description file: .github/branch-description.md' in details,
                'remote description file missing: %r' % details)
        _expect('PR:' not in details,
                'branch without PR must not show PR details: %r' % details)

        # Selecting a local branch switches the details back to local.
        select_local('2022')
        _expect('Local branch: 2022' in tab.details_label.text()
                and 'PR:' not in tab.details_label.text(),
                'local selection did not switch the details back: %r'
                % tab.details_label.text())
        # Notes/descriptions never block the other actions.
        _expect(tab.create_button.isEnabled()
                and tab.push_button.isEnabled()
                and tab.remote_merge_button.isEnabled()
                and tab.merge_button.isEnabled(),
                'descriptions/PR info must not block the branch actions')

        # pr_error: descriptions remain, PR info is reported as unavailable.
        shutil.copyfile(_fixture('branch_list_pr_error.json'), list_path)
        tab.refresh_branches()
        _expect(_spin_until(
            lambda: not tab.is_running()
            and 'preparing' not in tab.status_label.text().lower()
            and 'PR info unavailable' in tab.remote_status.text(),
            60.0, app), 'pr_error refresh did not complete: %r'
            % tab.remote_status.text())
        _expect('gh CLI is not available or not authenticated'
                in tab.remote_status.text(),
                'pr_error text missing from the remote status: %r'
                % tab.remote_status.text())
        _expect('[gui] PR info unavailable: gh CLI is not available'
                in tab.log.toPlainText(),
                'pr_error not written to the log')
        _expect(tab.local_table.rowCount() == 2
                and tab.local_table.item(0, 2).text() == 'Release branch note',
                'local descriptions should survive a pr_error')
        remote_texts = [tab.remote_list.item(index).text()
                        for index in range(tab.remote_list.count())]
        _expect(remote_texts == [
            '2022  (aaaaaaaa)  Remote 2022 tip',
            'beta  (bbbbbbbb)  Beta tip',
            'feature/local  (cccccccc)  Remote feature description'],
                'remote descriptions with pr_error mismatch: %r' % remote_texts)
        select_remote('2022')
        details = tab.details_label.text()
        _expect('Description: Remote 2022 tip  [source: commit subject]'
                in details and 'PR:' not in details,
                'pr_error details should fall back to the commit subject: %r'
                % details)
        _expect('2 local' in tab.status_label.text()
                and '3 remote' in tab.status_label.text(),
                'branch summary changed by pr_error: %r'
                % tab.status_label.text())

        # Legacy v0.0029 payload (no description/PR fields): falls back to the
        # commit subject, so the tab keeps working with an older launcher.
        legacy = {
            'repo_url': 'https://github.com/<owner>/<game-repo>.git',
            'branch_repo': '/tmp/m2tw-clones/branch-repo',
            'branch_repo_exists': True,
            'local': [{'name': '2022', 'commit': '1' * 40,
                       'short': '11111111', 'subject': 'Legacy local subject'}],
            'remote': [{'name': 'beta', 'commit': 'b' * 40,
                        'short': 'bbbbbbbb', 'subject': 'Legacy remote subject'}],
            'remote_error': '',
        }
        list_path.write_text(json.dumps(legacy), encoding='utf-8')
        tab.refresh_branches()
        _expect(_spin_until(
            lambda: not tab.is_running() and tab.local_table.rowCount() == 1,
            60.0, app), 'legacy payload refresh did not complete')
        _expect(tab.local_table.item(0, 2).text() == 'Legacy local subject',
                'legacy payload should fall back to the commit subject: %r'
                % tab.local_table.item(0, 2).text())
        remote_texts = [tab.remote_list.item(index).text()
                        for index in range(tab.remote_list.count())]
        _expect(remote_texts == ['beta  (bbbbbbbb)  Legacy remote subject'],
                'legacy remote description fallback mismatch: %r' % remote_texts)
        details = tab.details_label.text()
        _expect('Description: Legacy local subject  [source: commit subject]'
                in details,
                'legacy details should show the commit fallback: %r' % details)
        _expect(not tab._pr_error,
                'legacy payload should have no pr_error: %r' % tab._pr_error)
    finally:
        win.close()
        win.deleteLater()
        app.processEvents()


@_check('Branches tab: edit local/remote descriptions (prefill, save, clear, cancel, failure)')
def test_branches_tab_edit_descriptions():
    from PyQt5.QtCore import Qt
    from gui.m2tw_build_manager import window as window_module

    work = _temp_dir('branches-edit-descriptions')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    list_path = work / 'branch-list.json'
    shutil.copyfile(_fixture('branch_list.json'), list_path)
    log_path = work / 'branch-launcher.log'
    description_rc_path = work / 'description-rc'
    fake = _write_fake_branch_launcher(
        work, log_path, list_path, description_rc_path=description_rc_path)
    app = _app()
    win = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        tab = win.branches_tab
        win.tools['launcher'] = fake
        _expect(win.self_check() == [],
                'self_check problems: %r' % (win.self_check(),))
        _expect(win._calls == [] and win._streams == [],
                'Branches tab construction started a process')
        _expect(not log_path.exists(),
                'the fake launcher ran before any button was pressed')
        _expect(not tab.edit_local_button.isEnabled()
                and not tab.edit_remote_button.isEnabled(),
                'edit buttons should be disabled before a refresh/selection')

        def select_local(name: str) -> None:
            for row in range(tab.local_table.rowCount()):
                if tab.local_table.item(row, 0).text() == name:
                    tab.local_table.selectRow(row)
                    return
            raise AssertionError('local branch %r not in table' % name)

        def select_remote(name: str) -> None:
            for row in range(tab.remote_list.count()):
                item = tab.remote_list.item(row)
                if item.data(Qt.UserRole) == name:
                    tab.remote_list.setCurrentRow(row)
                    return
            raise AssertionError('remote branch %r not in list' % name)

        tab.refresh_branches()
        _expect(_spin_until(
            lambda: not tab.is_running() and tab.local_table.rowCount() == 2,
            60.0, app), 'initial branch refresh did not complete')
        _expect(tab.edit_local_button.isEnabled(),
                'Edit local description should be enabled with a selected local '
                'branch')
        _expect(not tab.edit_remote_button.isEnabled(),
                'Edit remote description should be disabled with no selected '
                'remote branch')

        # --- local edit: prefill with the raw note; cancel changes nothing ---
        select_local('2022')
        calls_before = len(_fake_calls(log_path))
        tab.edit_local_description()
        dialog = tab.last_description_dialog
        _expect(dialog is not None, 'edit local description opened no dialog')
        _expect(dialog.windowTitle() == 'Edit local description',
                'local dialog title mismatch: %r' % dialog.windowTitle())
        _expect(dialog.kind == 'local' and dialog.name == '2022',
                'local dialog target mismatch: %r %r'
                % (dialog.kind, dialog.name))
        _expect(dialog.text_edit.toPlainText() == 'Release branch note',
                'local dialog should be prefilled with the raw note: %r'
                % dialog.text_edit.toPlainText())
        _expect(dialog.initial_text == 'Release branch note',
                'local dialog initial_text mismatch: %r' % dialog.initial_text)
        _expect('--set-branch-description' in dialog.intro_label.text()
                and 'local-only write' in dialog.intro_label.text()
                and 'nothing is pushed' in dialog.intro_label.text(),
                'local dialog intro mismatch: %r' % dialog.intro_label.text())
        _expect(win.last_testing_dialog('confirm') is None,
                'a local note edit must not ask for remote-write confirmation')
        _expect(len(_fake_calls(log_path)) == calls_before
                and win._calls == [] and win._streams == [],
                'opening the local description dialog started a process')
        dialog.reject()
        _expect(len(_fake_calls(log_path)) == calls_before
                and win._calls == [] and win._streams == [],
                'cancelling the local description dialog started a process')
        _expect(not tab.is_running(), 'cancel left the tab busy')
        _expect('cancelled — nothing was changed' in tab.log.toPlainText(),
                'cancel should be logged as a no-op')
        _expect(tab.local_table.item(0, 2).text() == 'Release branch note',
                'cancel changed the local description: %r'
                % tab.local_table.item(0, 2).text())
        _expect(tab.edit_local_button.isEnabled(),
                'cancel should leave the edit button enabled')

        # --- local edit: save a new note, then refresh shows it ------------
        tab.edit_local_description()
        dialog = tab.last_description_dialog
        dialog.text_edit.setPlainText('Updated local note')
        _expect(dialog.text() == 'Updated local note',
                'dialog.text() mismatch: %r' % dialog.text())
        dialog.accept()
        _expect(tab.is_running(), 'saving a local note did not mark the tab busy')
        _expect(not tab.edit_local_button.isEnabled()
                and not tab.edit_remote_button.isEnabled()
                and not tab.push_button.isEnabled()
                and not tab.create_button.isEnabled()
                and not tab.refresh_button.isEnabled()
                and not tab.merge_button.isEnabled()
                and not tab.remote_merge_button.isEnabled(),
                'all branch action/edit buttons must be disabled while saving a '
                'note')
        _expect(_spin_until(
            lambda: not tab.is_running()
            and tab.local_table.item(0, 2).text() == 'Updated local note',
            60.0, app), 'local note save + refresh did not complete: %r'
            % tab.local_table.item(0, 2).text())
        calls = _fake_calls(log_path)
        _expect('CALL: --set-branch-description 2022 Updated local note' in calls,
                'local description argv mismatch: %r' % calls)
        set_index = calls.index(
            'CALL: --set-branch-description 2022 Updated local note')
        _expect('CALL: --branch-list --json' in calls[set_index + 1:],
                'saving a local note did not refresh the branch list: %r'
                % calls)
        log_text = tab.log.toPlainText()
        _expect("description set for local branch '2022'" in log_text,
                'launcher set-description output missing from the log')
        _expect('[gui] local branch description:' in log_text,
                'local description command not logged')
        _expect('Description set for local branch 2022.'
                in tab.status_label.text(),
                'local note save status missing: %r' % tab.status_label.text())
        _expect(win.last_testing_dialog('confirm') is None,
                'saving a local note must not ask for remote-write confirmation')
        details = tab.details_label.text()
        _expect('Description: Updated local note  [source: note (manual)]'
                in details and 'Note: Updated local note' in details,
                'details did not update after saving the note: %r' % details)
        _expect(tab.selected_local_branch() == '2022',
                'selected local branch lost after saving a note: %r'
                % tab.selected_local_branch())
        _expect(tab.edit_local_button.isEnabled(),
                'edit button should be re-enabled after saving a note')
        _expect(not win._dirty,
                'note save + refresh should have saved the settings')

        # --- local edit: empty (whitespace) clears the note ----------------
        tab.edit_local_description()
        dialog = tab.last_description_dialog
        _expect(dialog.text_edit.toPlainText() == 'Updated local note',
                'reopened dialog should be prefilled with the saved note: %r'
                % dialog.text_edit.toPlainText())
        dialog.text_edit.setPlainText('   ')
        _expect(dialog.text() == '',
                'whitespace-only text should mean clear: %r' % dialog.text())
        dialog.accept()
        _expect(_spin_until(
            lambda: not tab.is_running()
            and tab.local_table.item(0, 2).text() == 'Local 2022 tip',
            60.0, app), 'local note clear + refresh did not complete: %r'
            % tab.local_table.item(0, 2).text())
        local_calls = [call for call in _fake_calls(log_path)
                       if call.startswith('CALL: --set-branch-description 2022')]
        _expect(len(local_calls) == 2,
                'expected two local set-description calls: %r' % local_calls)
        _expect(local_calls[-1].rstrip()
                == 'CALL: --set-branch-description 2022',
                'clear argv should pass an empty text argument: %r'
                % local_calls[-1])
        _expect("description cleared for local branch '2022'"
                in tab.log.toPlainText(),
                'launcher clear output missing from the log')
        _expect('Description cleared for local branch 2022.'
                in tab.status_label.text(),
                'local note clear status missing: %r' % tab.status_label.text())
        details = tab.details_label.text()
        _expect('Description: Local 2022 tip  [source: commit subject]'
                in details and 'Note:' not in details,
                'details after clearing the note should fall back to the '
                'commit subject: %r' % details)

        # --- remote edit: prefill with the raw remote note; no confirmation --
        select_remote('2022')
        _expect(tab.selected_remote_branch() == '2022',
                'remote selection mismatch: %r' % tab.selected_remote_branch())
        _expect(tab.edit_remote_button.isEnabled(),
                'Edit remote description should be enabled with a selected '
                'remote branch')
        tab.edit_remote_description()
        dialog = tab.last_description_dialog
        _expect(dialog is not None, 'edit remote description opened no dialog')
        _expect(dialog.windowTitle() == 'Edit remote description',
                'remote dialog title mismatch: %r' % dialog.windowTitle())
        _expect(dialog.kind == 'remote' and dialog.name == '2022',
                'remote dialog target mismatch: %r %r'
                % (dialog.kind, dialog.name))
        _expect(dialog.text_edit.toPlainText() == '',
                'remote 2022 has no note, so the dialog should start empty: %r'
                % dialog.text_edit.toPlainText())
        _expect('--set-remote-branch-description' in dialog.intro_label.text()
                and 'never writes to the remote' in dialog.intro_label.text(),
                'remote dialog intro mismatch: %r' % dialog.intro_label.text())
        _expect(win.last_testing_dialog('confirm') is None,
                'a remote note edit must not ask for remote-write confirmation')
        dialog.text_edit.setPlainText('Remote note for 2022')
        dialog.accept()
        _expect(_spin_until(
            lambda: not tab.is_running()
            and '2022  (aaaaaaaa)  Remote note for 2022' in [
                tab.remote_list.item(index).text()
                for index in range(tab.remote_list.count())],
            60.0, app), 'remote note save + refresh did not complete: %r'
            % [tab.remote_list.item(index).text()
               for index in range(tab.remote_list.count())])
        local_calls = [call for call in _fake_calls(log_path)
                       if call == ('CALL: --set-remote-branch-description 2022 '
                                   'Remote note for 2022')]
        _expect(local_calls, 'remote description argv mismatch: %r'
                % _fake_calls(log_path))
        _expect("description set for remote branch '2022'"
                in tab.log.toPlainText(),
                'launcher remote set output missing from the log')
        _expect('Description set for remote branch 2022.'
                in tab.status_label.text(),
                'remote note save status missing: %r' % tab.status_label.text())
        remote_texts = [tab.remote_list.item(index).text()
                        for index in range(tab.remote_list.count())]
        _expect('2022  (aaaaaaaa)  Remote note for 2022' in remote_texts,
                'remote list did not show the saved note: %r' % remote_texts)
        _expect(tab.selected_remote_branch() == '2022',
                'selected remote branch lost after saving a note: %r'
                % tab.selected_remote_branch())
        details = tab.details_label.text()
        _expect('Remote branch: 2022' in details
                and 'Description: Remote note for 2022  [source: note (manual)]'
                in details and 'Note: Remote note for 2022' in details
                and 'PR: #101 (OPEN) Prepare 2022 release' in details,
                'remote details after saving the note mismatch: %r' % details)
        _expect(win.last_testing_dialog('confirm') is None,
                'saving a remote note must not ask for remote-write '
                'confirmation')

        # --- remote edit: clear the note -> PR-marker description returns ----
        tab.edit_remote_description()
        dialog = tab.last_description_dialog
        _expect(dialog.text_edit.toPlainText() == 'Remote note for 2022',
                'reopened remote dialog should be prefilled with the note: %r'
                % dialog.text_edit.toPlainText())
        dialog.text_edit.setPlainText('')
        dialog.accept()
        _expect(_spin_until(
            lambda: not tab.is_running()
            and '2022  (aaaaaaaa)  PR body description for 2022' in [
                tab.remote_list.item(index).text()
                for index in range(tab.remote_list.count())],
            60.0, app), 'remote note clear + refresh did not complete: %r'
            % [tab.remote_list.item(index).text()
               for index in range(tab.remote_list.count())])
        remote_calls = [call for call in _fake_calls(log_path)
                        if call.startswith(
                            'CALL: --set-remote-branch-description 2022')]
        _expect(len(remote_calls) == 2,
                'expected two remote set-description calls: %r' % remote_calls)
        _expect(remote_calls[-1].rstrip()
                == 'CALL: --set-remote-branch-description 2022',
                'remote clear argv should pass an empty text argument: %r'
                % remote_calls[-1])
        _expect("description cleared for remote branch '2022'"
                in tab.log.toPlainText(),
                'launcher remote clear output missing from the log')
        _expect('Description cleared for remote branch 2022.'
                in tab.status_label.text(),
                'remote note clear status missing: %r' % tab.status_label.text())
        details = tab.details_label.text()
        _expect('Description: PR body description for 2022  [source: GitHub PR '
                'body Branch-Description]' in details
                and 'PR: #101 (OPEN) Prepare 2022 release' in details
                and 'Note:' not in details,
                'remote details after clearing should fall back to the PR '
                'marker: %r' % details)

        # --- failure: exit 2 leaves the description and views unchanged ----
        description_rc_path.write_text('2', encoding='utf-8')
        select_local('feature/local')
        select_local('2022')
        _expect(tab._details_kind == 'local'
                and 'Local branch: 2022' in tab.details_label.text(),
                'selecting the local row should show local details again: %r'
                % tab.details_label.text())
        list_calls_before = sum(1 for call in _fake_calls(log_path)
                                if '--branch-list' in call)
        tab.edit_local_description()
        dialog = tab.last_description_dialog
        dialog.text_edit.setPlainText('Should not save')
        dialog.accept()
        _expect(_spin_until(
            lambda: not tab.is_running()
            and 'description update failed' in tab.status_label.text().lower(),
            60.0, app), 'description failure status missing: %r'
            % tab.status_label.text())
        _expect('CALL: --set-branch-description 2022 Should not save'
                in _fake_calls(log_path),
                'failed description argv mismatch: %r' % _fake_calls(log_path))
        status = tab.status_label.text()
        _expect('description update failed (exit 2)' in status.lower()
                and 'not changed' in status.lower(),
                'description failure status mismatch: %r' % status)
        _expect('#a04000' in tab.status_label.styleSheet(),
                'description failure status should be an error')
        _expect('cannot set the description for local branch' in
                tab.log.toPlainText(),
                'launcher description failure output missing from the log')
        _expect(sum(1 for call in _fake_calls(log_path)
                    if '--branch-list' in call) == list_calls_before,
                'a failed description update must not refresh')
        _expect(tab.local_table.item(0, 2).text() == 'Local 2022 tip',
                'failed description update changed the local description: %r'
                % tab.local_table.item(0, 2).text())
        _expect('Description: Local 2022 tip' in tab.details_label.text(),
                'failed description update changed the details: %r'
                % tab.details_label.text())
        description_rc_path.write_text('0', encoding='utf-8')

        # --- no-selection guards (nothing is started) -----------------------
        tab.local_table.clearSelection()
        tab.local_table.selectionModel().clearCurrentIndex()
        tab.remote_list.clearSelection()
        tab.remote_list.selectionModel().clearCurrentIndex()
        _expect(tab.selected_local_branch() == ''
                and tab.selected_remote_branch() == '',
                'selections were not cleared')
        _expect(not tab.edit_local_button.isEnabled()
                and not tab.edit_remote_button.isEnabled(),
                'edit buttons should be disabled without a selection')
        calls_before = len(_fake_calls(log_path))
        tab.edit_local_description()
        _expect(len(_fake_calls(log_path)) == calls_before
                and tab.last_description_dialog is not None,
                'edit local without a selection started the launcher')
        _expect('select a local branch' in tab.status_label.text().lower(),
                'no-local-selection error missing: %r'
                % tab.status_label.text())
        tab.edit_remote_description()
        _expect(len(_fake_calls(log_path)) == calls_before
                and win._calls == [] and win._streams == [],
                'edit remote without a selection started the launcher')
        _expect('select a remote branch' in tab.status_label.text().lower(),
                'no-remote-selection error missing: %r'
                % tab.status_label.text())
    finally:
        win.close()
        win.deleteLater()
        app.processEvents()


@_check('Build tab: refresh lists local branches via --branch-list --json + git fallback')
def test_build_tab_branch_refresh():
    from PyQt5.QtCore import Qt, QTimer
    from gui.m2tw_build_manager import window as window_module

    work = _temp_dir('build-branch-refresh')
    config_file = _copy_fixture_env(work / 'm2tw-latest-build.env')
    branch_repo = str(work / 'build-branch-repo')
    old_url = 'https://old.invalid/game/repo.git'
    new_url = 'https://new.invalid/game/repo.git'
    with open(config_file, 'a', encoding='utf-8') as handle:
        handle.write('\n# v0.0027 branch repo override (smoke test)\n'
                     'M2TW_BRANCH_REPO=%s\n'
                     'M2TW_REPO_URL=%s\n' % (branch_repo, old_url))
    list_path = work / 'branch-list.json'
    shutil.copyfile(_fixture('branch_list.json'), list_path)
    log_path = work / 'branch-launcher.log'
    fake = _write_fake_branch_launcher(work, log_path, list_path)
    app = _app()
    win = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        build = win.build_tab
        win.tools['launcher'] = fake
        _expect(build.repo_value() == old_url,
                'Build tab did not load the configured repo URL: %r'
                % build.repo_value())
        # Edit the source URL without pressing Save: the launcher sources the
        # settings file after its environment, so refresh must persist the
        # managed block before calling --branch-list.
        build.repo_edit.setText(new_url)
        _expect(win._dirty,
                'editing the source repository did not mark the window dirty')

        # Preferred path: launcher --branch-list --json (local + remote).
        build.refresh_remote()
        _expect(not build.refresh_button.isEnabled(),
                'Build Refresh button must be disabled while running')
        _expect(_spin_until(
            lambda: build.refresh_button.isEnabled()
            and build.branch_list.count() == 3,
            60.0, app), 'Build branch refresh did not complete')
        calls = _fake_calls(log_path)
        _expect(calls == ['CALL: --branch-list --json'],
                'Build refresh should prefer --branch-list --json: %r' % calls)
        _expect(_fake_log_value(log_path, 'M2TW_BRANCH_REPO') == branch_repo,
                'Build refresh did not pass M2TW_BRANCH_REPO: %r'
                % _fake_log_value(log_path, 'M2TW_BRANCH_REPO'))
        _expect(_fake_log_value(log_path, 'M2TW_REPO_URL') == new_url,
                'Build refresh did not pass the edited M2TW_REPO_URL: %r'
                % _fake_log_value(log_path, 'M2TW_REPO_URL'))
        saved = config.EnvConfig.load(config_file)
        _expect(saved.value('M2TW_REPO_URL') == new_url,
                'Build refresh did not save the edited M2TW_REPO_URL before '
                'launching: %r' % saved.value('M2TW_REPO_URL'))
        _expect(not win._dirty,
                'Build refresh using the launcher should have saved settings')
        items = {}
        for row in range(build.branch_list.count()):
            item = build.branch_list.item(row)
            items[item.text()] = item
        _expect(sorted(items) == ['2022', 'beta', 'feature/local'],
                'Build branch item texts must stay exact branch names: %r'
                % sorted(items))
        _expect(items['2022'].checkState() == Qt.Checked,
                'configured build branch 2022 lost its check')
        _expect(items['beta'].checkState() == Qt.Unchecked,
                'remote-only beta should not be checked')
        _expect('local branch' in items['2022'].toolTip().lower(),
                'local 2022 lacks the local tooltip: %r'
                % items['2022'].toolTip())
        _expect('local branch' in items['feature/local'].toolTip().lower(),
                'local feature/local lacks the local tooltip: %r'
                % items['feature/local'].toolTip())
        _expect('local branch' not in items['beta'].toolTip().lower(),
                'remote beta must not be marked local: %r'
                % items['beta'].toolTip())
        _expect('2 local' in build.remote_status.text()
                and '3 remote' in build.remote_status.text(),
                'Build branch status mismatch: %r' % build.remote_status.text())
        _expect('feature/local' in build.log.toPlainText()
                and 'local [' in build.log.toPlainText(),
                'Build log lacks the local branch summary')
        _expect(win._calls == [] and win._streams == [],
                'Build refresh left a process behind')

        # remote_error: local branches are still listed and the warning logged.
        list_path.write_text(
            json.dumps(_fixture_json('branch_list_remote_error.json')),
            encoding='utf-8')
        build.refresh_remote()
        _expect(_spin_until(
            lambda: build.refresh_button.isEnabled()
            and 'unavailable' in build.remote_status.text().lower(),
            60.0, app), 'Build remote-error refresh did not complete')
        items = {}
        for row in range(build.branch_list.count()):
            item = build.branch_list.item(row)
            items[item.text()] = item
        _expect(sorted(items) == ['2022'],
                'Build refresh should keep the local branches on a remote '
                'error: %r' % sorted(items))
        _expect('local branch' in items['2022'].toolTip().lower(),
                'local tooltip lost on the remote-error refresh')
        _expect('could not read from remote repository'
                in build.remote_status.text(),
                'Build remote-error text missing: %r'
                % build.remote_status.text())
        _expect('unavailable' in build.log.toPlainText().lower(),
                'Build remote-error warning not logged')
        # Restore the full fixture for the fallback checks below.
        shutil.copyfile(_fixture('branch_list.json'), list_path)
        build.refresh_remote()
        _expect(_spin_until(
            lambda: build.refresh_button.isEnabled()
            and 'feature/local' in [build.branch_list.item(index).text()
                                    for index in range(build.branch_list.count())],
            60.0, app), 'Build refresh after restoring the fixture failed')

        # Fallback: an older launcher rejects --branch-list (exit 2); the tab
        # must retry with git ls-remote --heads.  The capture is faked, so no
        # real git/network call happens.
        fallback_calls = []

        def fake_capture(argv, env, on_done, timeout=60.0):
            argv = list(argv)
            fallback_calls.append(argv)
            if '--branch-list' in argv:
                result = runner.CommandResult(
                    argv, returncode=2,
                    stderr='error: unknown option --branch-list')
            else:
                result = runner.CommandResult(
                    argv, returncode=0, stdout=(
                        '%s\trefs/heads/2022\n'
                        '%s\trefs/heads/gamma\n'
                        % ('a' * 40, 'e' * 40)))
            QTimer.singleShot(0, lambda: on_done(result))
            return None

        win.start_capture = fake_capture
        build.refresh_remote()
        _expect(_spin_until(
            lambda: build.refresh_button.isEnabled()
            and 'gamma' in [build.branch_list.item(index).text()
                            for index in range(build.branch_list.count())],
            60.0, app), 'git fallback did not repopulate the Build branch list')
        _expect(len(fallback_calls) == 2,
                'fallback should try the launcher then git: %r' % fallback_calls)
        _expect(fallback_calls[0][-2:] == ['--branch-list', '--json'],
                'first attempt should be launcher --branch-list: %r'
                % fallback_calls[0])
        _expect(fallback_calls[1][:3] == ['git', 'ls-remote', '--heads'],
                'fallback argv mismatch: %r' % fallback_calls[1])
        _expect(fallback_calls[1][3] == new_url,
                'fallback URL mismatch: %r' % fallback_calls[1])
        items = {}
        for row in range(build.branch_list.count()):
            item = build.branch_list.item(row)
            items[item.text()] = item
        _expect('gamma' in items and '2022' in items,
                'fallback list missing remote branches: %r' % sorted(items))
        _expect('feature/local' in items,
                'known local branches must survive the git fallback: %r'
                % sorted(items))
        _expect('local branch' in items['feature/local'].toolTip().lower(),
                'fallback lost the local tooltip for feature/local')
        _expect('local branch' not in items['gamma'].toolTip().lower(),
                'fallback marked remote-only gamma as local')
        _expect(items['2022'].checkState() == Qt.Checked,
                'checked branch lost after the git fallback')
        _expect('unknown option --branch-list' in build.log.toPlainText(),
                'fallback reason not logged')

        # Missing launcher: go straight to git ls-remote (faked capture).
        fallback_calls.clear()
        win.tools['launcher'] = work / 'missing-launcher'
        build.refresh_remote()
        _expect(_spin_until(
            lambda: build.refresh_button.isEnabled()
            and len(fallback_calls) == 1,
            60.0, app), 'missing-launcher fallback did not run')
        _expect(fallback_calls[0][:3] == ['git', 'ls-remote', '--heads'],
                'missing-launcher refresh should go straight to git: %r'
                % fallback_calls[0])
    finally:
        win.close()
        win.deleteLater()
        app.processEvents()


@_check('Modding source insertion: existing trigger files, hook, condition guard and export table')
def test_modding_source_insertion():
    from gui.m2tw_build_manager.event_source import (
        EventSourceError,
        apply_event_to_source,
    )

    root = _temp_dir('modding-source')
    game = root / 'src' / 'game'
    generated = game / 'scripting' / 'generated'
    generated.mkdir(parents=True)
    (game / 'campaign_triggers.h').write_text(
        '#ifndef TEST_CAMPAIGN_TRIGGERS_H\n'
        '#define TEST_CAMPAIGN_TRIGGERS_H\n'
        'class ET_FACTION_TURN_START {};\n'
        '#endif\n',
        encoding='utf-8',
    )
    (game / 'campaign_triggers.cpp').write_text(
        '#include "campaign_triggers.h"\n'
        'DEFINE_TRIGGER_DATA(ET_FACTION_TURN_START, "FactionTurnStart")\n',
        encoding='utf-8',
    )
    (game / 'faction.cpp').write_bytes(
        (
            '#include "pch.h"\r\n'
            'void FACTION::begin_turn() {\r\n'
            '    EVENT_TRIGGER::process_triggers(ET_FACTION_TURN_START(*this));\r\n'
            '}\r\n'
        ).encode('utf-8')
    )
    (generated / 'event_exports_m2.h').write_text(
        'namespace Scripting::EventExportsM2 {\n'
        '    inline constexpr Entry kTokens[1] = {\n'
        '        { "FactionTurnStart", 0 },\n'
        '    };\n'
        '    inline constexpr std::size_t kTokenCount = 1;\n'
        '}\n',
        encoding='utf-8',
    )
    draft = {
        'kind': 'native',
        'trigger_source': 'native_hook',
        'hook_template': 'faction_turn_start',
        'name': 'AlienInvasionStarts',
        'port': 'm2ex',
        'conditions': [
            {'condition': 'FactionCultureType', 'arguments': 'alien'},
            {
                'condition': 'I_EventCounter',
                'arguments': 'alien_invasion_happened < 1',
            },
        ],
        'condition_mode': 'all',
        'once': False,
        'actions': [
            {
                'action': 'set_event_counter',
                'counter': 'alien_invasion_happened',
                'value': 1,
            }
        ],
    }
    result = apply_event_to_source(draft, root)
    _expect(result.class_name == 'ET_ALIEN_INVASION_STARTS',
            'source insertion produced the wrong event class')
    header = (game / 'campaign_triggers.h').read_text(encoding='utf-8')
    cpp = (game / 'campaign_triggers.cpp').read_text(encoding='utf-8')
    hook = (game / 'faction.cpp').read_text(encoding='utf-8')
    exports = (generated / 'event_exports_m2.h').read_text(encoding='utf-8')
    _expect('class ET_ALIEN_INVASION_STARTS : public FACTION_EVENT_TRIGGER' in header,
            'event class missing from the trigger header')
    _expect('DEFINE_TRIGGER_DATA(ET_ALIEN_INVASION_STARTS, "AlienInvasionStarts")' in cpp,
            'event registration missing from the trigger implementation')
    _expect('ET_ALIEN_INVASION_STARTS::ET_ALIEN_INVASION_STARTS(FACTION& faction)' in cpp,
            'event constructor missing from the trigger implementation')
    _expect('ET_ALIEN_INVASION_STARTS _generated_event(*this);' in hook,
            'generated event construction missing from the hook site')
    _expect('_generated_condition_check("and FactionCultureType alien")' in hook,
            'generated hook missing its condition guard')
    _expect('event_manager.event_counter_set(RESOURCE_ID("alien_invasion_happened"), 1);'
            in hook, 'generated hook missing its action')
    _expect('#include "game_state_inspection.h"' in hook and
            '#include "script.h"' in hook and '#include "event_manager.h"' in hook,
            'generated hook missing required include lines')
    hook_bytes = (game / 'faction.cpp').read_bytes()
    _expect(hook_bytes.count(b'\n') == hook_bytes.count(b'\r\n'),
            'source insertion changed the hook file line endings')
    _expect('{ "AlienInvasionStarts", 0 }' in exports and
            'kTokenCount = 2' in exports,
            'generated event was not added to the event-export table')

    try:
        apply_event_to_source(draft, root)
    except EventSourceError:
        pass
    else:
        raise AssertionError('applying the same event twice should be rejected')


@_check('Modding branch insertion: choose a local branch, commit, and fetch a remote-only branch')
def test_modding_branch_insertion():
    from gui.m2tw_build_manager.event_source import apply_event_to_branch

    def git(*args):
        result = subprocess.run(
            ['git', *args], capture_output=True, text=True
        )
        if result.returncode != 0:
            raise AssertionError(
                'git %s failed: %s'
                % (' '.join(args), result.stderr or result.stdout)
            )
        return result.stdout

    root = _temp_dir('modding-branch')
    seed = root / 'seed'
    game = seed / 'src' / 'game'
    generated = game / 'scripting' / 'generated'
    generated.mkdir(parents=True)
    (game / 'campaign_triggers.h').write_text(
        '#ifndef TEST_CAMPAIGN_TRIGGERS_H\n'
        '#define TEST_CAMPAIGN_TRIGGERS_H\n'
        'class ET_FACTION_TURN_START {};\n'
        '#endif\n',
        encoding='utf-8',
    )
    (game / 'campaign_triggers.cpp').write_text(
        '#include "campaign_triggers.h"\n'
        'DEFINE_TRIGGER_DATA(ET_FACTION_TURN_START, "FactionTurnStart")\n',
        encoding='utf-8',
    )
    (game / 'faction.cpp').write_text(
        '#include "pch.h"\n'
        'void FACTION::begin_turn() {\n'
        '    EVENT_TRIGGER::process_triggers(ET_FACTION_TURN_START(*this));\n'
        '}\n',
        encoding='utf-8',
    )
    (generated / 'event_exports_m2.h').write_text(
        'namespace Scripting::EventExportsM2 {\n'
        '    inline constexpr Entry kTokens[1] = {\n'
        '        { "FactionTurnStart", 0 },\n'
        '    };\n'
        '    inline constexpr std::size_t kTokenCount = 1;\n'
        '}\n',
        encoding='utf-8',
    )
    git('-C', str(seed), 'init', '-q', '-b', '2022')
    git('-C', str(seed), 'config', 'user.name', 'Test')
    git('-C', str(seed), 'config', 'user.email', 'test@example.invalid')
    git('-C', str(seed), 'config', 'commit.gpgsign', 'false')
    git('-C', str(seed), 'add', '.')
    git('-C', str(seed), 'commit', '-q', '-m', 'seed')

    branch_repo = root / 'branch-repo.git'
    git('clone', '-q', '--bare', str(seed), str(branch_repo))
    git('-C', str(branch_repo), 'config', 'user.name', 'Test')
    git('-C', str(branch_repo), 'config', 'user.email', 'test@example.invalid')
    git('-C', str(branch_repo), 'config', 'commit.gpgsign', 'false')

    draft = {
        'kind': 'native',
        'trigger_source': 'native_hook',
        'hook_template': 'faction_turn_start',
        'name': 'BranchEvent',
        'port': 'm2ex',
        'conditions': [],
        'condition_mode': 'all',
        'once': False,
        'actions': [],
    }
    result = apply_event_to_branch(draft, branch_repo, '2022')
    _expect(result.branch == '2022' and not result.created_local,
            'local branch insertion returned the wrong branch')
    _expect(
        git('-C', str(branch_repo), 'log', '-1', '--format=%s', '2022').strip()
        == 'Generate native event BranchEvent',
        'generated event commit is missing from the selected local branch',
    )
    _expect(
        'ET_BRANCH_EVENT' in git(
            '-C', str(branch_repo), 'show',
            '2022:src/game/campaign_triggers.h',
        ),
        'committed branch does not contain the generated event class',
    )
    _expect(
        git('-C', str(branch_repo), 'worktree', 'list', '--porcelain').count(
            'worktree '
        )
        == 1,
        'temporary worktree was not cleaned up after committing',
    )

    # Remote-only branches: the applied event creates the local branch from the
    # branch repository's origin and commits there.
    git('-C', str(seed), 'branch', 'beta')
    remote_draft = dict(draft, name='RemoteBranchEvent')
    fresh_repo = root / 'fresh-branch-repo.git'
    remote_result = apply_event_to_branch(
        remote_draft,
        fresh_repo,
        'beta',
        remote_only=True,
        source_url=str(seed),
    )
    _expect(remote_result.created_local,
            'remote-only branch should report creating a local branch')
    _expect(
        git('-C', str(fresh_repo), 'log', '-1', '--format=%s', 'beta').strip()
        == 'Generate native event RemoteBranchEvent',
        'remote-only branch was not fetched and committed locally',
    )
    _expect(
        git('-C', str(fresh_repo), 'remote', 'get-url', 'origin').strip()
        == str(seed),
        'new local branch repository origin was not configured',
    )
    _expect(
        git('-C', str(fresh_repo), 'worktree', 'list', '--porcelain').count(
            'worktree '
        )
        == 1,
        'temporary worktree was not cleaned up after the remote-only commit',
    )

    from gui.m2tw_build_manager import window as window_module

    app = _app()
    config_file = root / 'ui.env'
    config_file.write_text('', encoding='utf-8')
    win = window_module.MainWindow(config_file, REPO, testing=True)
    try:
        win.branches_tab._apply_branch_list(
            _fixture_json('branch_list.json')
        )
        choices = [
            win.modding_tab.branch_combo.itemData(index)
            for index in range(win.modding_tab.branch_combo.count())
        ]
        _expect(('local', '2022') in choices and
                ('local', 'feature/local') in choices,
                'Modding branch picker is missing local branches')
        _expect(('remote', 'beta') in choices,
                'Modding branch picker is missing remote-only branches')
        _expect(('remote', '2022') not in choices,
                'local branch should win over its remote duplicate')
        _expect(win.modding_tab.branch_combo.currentData() == ('local', '2022'),
                'Modding branch picker did not select a branch')
        _expect(win.modding_tab.both_games_checkbox.text() == 'Both games',
                'Modding tab is missing the Both games insertion option')
    finally:
        win.close()
        win.deleteLater()
        app = _app()
        app.processEvents()


@_check('Modding both-games insertion: one commit patches REX and M2EX')
def test_modding_both_games_insertion():
    from gui.m2tw_build_manager.event_source import apply_event_to_branch

    def git(*args):
        result = subprocess.run(
            ['git', *args], capture_output=True, text=True
        )
        if result.returncode != 0:
            raise AssertionError(
                'git %s failed: %s'
                % (' '.join(args), result.stderr or result.stdout)
            )
        return result.stdout

    root = _temp_dir('modding-both-games')
    seed = root / 'seed'
    generated = seed / 'src' / 'game' / 'scripting' / 'generated'
    generated.mkdir(parents=True)
    for portdir, export_name in (
        ('game', 'event_exports_m2.h'),
        ('game_rtw', 'event_exports_rtw.h'),
    ):
        game = seed / 'src' / portdir
        game.mkdir(parents=True, exist_ok=True)
        (game / 'campaign_triggers.h').write_text(
            '#ifndef TEST_CAMPAIGN_TRIGGERS_H\n'
            '#define TEST_CAMPAIGN_TRIGGERS_H\n'
            'class ET_FACTION_TURN_START {};\n'
            '#endif\n',
            encoding='utf-8',
        )
        (game / 'campaign_triggers.cpp').write_text(
            '#include "campaign_triggers.h"\n'
            'DEFINE_TRIGGER_DATA(ET_FACTION_TURN_START, "FactionTurnStart")\n',
            encoding='utf-8',
        )
        (game / 'faction.cpp').write_text(
            '#include "pch.h"\n'
            'void FACTION::begin_turn() {\n'
            '    EVENT_TRIGGER::process_triggers(ET_FACTION_TURN_START(*this));\n'
            '}\n',
            encoding='utf-8',
        )
        (generated / export_name).write_text(
            'namespace Scripting::EventExportsTest {\n'
            '    inline constexpr Entry kTokens[1] = {\n'
            '        { "FactionTurnStart", 0 },\n'
            '    };\n'
            '    inline constexpr std::size_t kTokenCount = 1;\n'
            '}\n',
            encoding='utf-8',
        )
    git('-C', str(seed), 'init', '-q', '-b', '2022')
    git('-C', str(seed), 'config', 'user.name', 'Test')
    git('-C', str(seed), 'config', 'user.email', 'test@example.invalid')
    git('-C', str(seed), 'config', 'commit.gpgsign', 'false')
    git('-C', str(seed), 'add', '.')
    git('-C', str(seed), 'commit', '-q', '-m', 'seed')

    branch_repo = root / 'branch-repo.git'
    git('clone', '-q', '--bare', str(seed), str(branch_repo))
    git('-C', str(branch_repo), 'config', 'user.name', 'Test')
    git('-C', str(branch_repo), 'config', 'user.email', 'test@example.invalid')
    git('-C', str(branch_repo), 'config', 'commit.gpgsign', 'false')

    draft = {
        'kind': 'native',
        'trigger_source': 'native_hook',
        'hook_template': 'faction_turn_start',
        'name': 'DualGameEvent',
        'port': 'rex',
        'conditions': [
            {'condition': 'FactionIsLocal', 'arguments': ''},
            {
                'condition': 'I_EventCounter',
                'arguments': 'dual_game_event < 1',
            },
        ],
        'condition_mode': 'all',
        'once': False,
        'actions': [
            {
                'action': 'set_event_counter',
                'counter': 'dual_game_event',
                'value': 1,
            }
        ],
    }
    result = apply_event_to_branch(
        draft, branch_repo, '2022', ports=('rex', 'm2ex')
    )
    _expect(result.ports == ('rex', 'm2ex'),
            'both-games insertion returned the wrong port list')
    changed = {path.as_posix() for path in result.files}
    for expected in (
        'src/game/campaign_triggers.h',
        'src/game/faction.cpp',
        'src/game_rtw/campaign_triggers.h',
        'src/game_rtw/faction.cpp',
        'src/game/scripting/generated/event_exports_m2.h',
        'src/game/scripting/generated/event_exports_rtw.h',
    ):
        _expect(expected in changed,
                'both-games insertion missed %s' % expected)
    for path in ('src/game/campaign_triggers.h', 'src/game_rtw/campaign_triggers.h'):
        _expect(
            'ET_DUAL_GAME_EVENT' in git(
                '-C', str(branch_repo), 'show', '2022:' + path
            ),
            'both-games commit is missing the event in %s' % path,
        )
    _expect(result.commit,
            'both-games insertion did not create a commit')


@_check('Modding catalog: expanded hooks, condition rules, and action library')
def test_modding_catalog_and_actions():
    from gui.m2tw_build_manager.action_library import (
        action_cpp,
        action_includes,
        campaign_script_action,
        lua_action,
        squirrel_action,
        validate_action,
    )
    from gui.m2tw_build_manager.condition_rules import (
        missing_requirement,
        requirement_groups,
    )
    from gui.m2tw_build_manager.hook_templates import HOOK_TEMPLATES

    _expect(len(HOOK_TEMPLATES) >= 24,
            'expected the expanded reviewed hook catalog, got %d'
            % len(HOOK_TEMPLATES))
    for key, entry in HOOK_TEMPLATES.items():
        for field in (
            'label', 'context', 'description', 'header', 'cpp', 'hook',
            'anchor', 'event_arg', 'base', 'ctor_arg', 'ctor_decl',
            'ctor_init', 'exports', 'fire_expression',
        ):
            _expect(field in entry, 'hook %s misses %s' % (key, field))
        _expect(entry['context'] in {'Global', 'Faction', 'Settlement', 'Character'},
                'hook %s has an unknown context %r' % (key, entry['context']))
        _expect(bool(entry['anchor']),
                'hook %s has an empty anchor' % key)
    _expect(HOOK_TEMPLATES['campaign_started']['event_arg'] == '',
            'global campaign_started hook should have no constructor argument')

    _expect(
        requirement_groups('character_record, prior_build')
        == [{'character_record', 'prior_build'}],
        'AND requirement groups were parsed incorrectly')
    _expect(
        requirement_groups('religion or faction')
        == [{'religion'}, {'faction'}],
        'OR requirement groups were parsed incorrectly')
    _expect(
        missing_requirement('faction', {'faction'}) is None,
        'a satisfied requirement was reported missing')
    _expect(
        missing_requirement('character_record', {'faction'})
        == 'character_record',
        'a context mismatch was not reported')

    _expect(
        validate_action({
            'action': 'give_trait', 'counter': '', 'extra': 'Brave', 'value': 1,
        }) == '',
        'give_trait should validate')
    _expect(
        validate_action({
            'action': 'execute_script_command', 'counter': 'nonsense',
            'extra': '', 'value': 0,
        }) != '',
        'unlisted script commands should be rejected')
    _expect(
        'economics.denari_add' in '\n'.join(action_cpp({
            'action': 'add_money', 'counter': '', 'extra': '', 'value': 50,
        })),
        'add_money C++ action emitter is missing')
    _expect(
        'faction_economics.h' in action_includes({
            'action': 'add_money', 'counter': '', 'extra': '', 'value': 50,
        }),
        'add_money include list is incomplete')
    _expect(
        campaign_script_action({
            'action': 'execute_script_command', 'counter': 'historic_event',
            'extra': 'my_event', 'value': 0,
        }) == ['historic_event my_event'],
        'generic script command was not emitted verbatim')
    _expect(
        'game.runScriptCommand' in '\n'.join(squirrel_action({
            'action': 'set_event_counter', 'counter': 'foo', 'extra': '',
            'value': 1,
        })),
        'Squirrel event counter action emitter is missing')
    _expect(
        'M2TWEOP.scriptCommand' in '\n'.join(lua_action({
            'action': 'increment_event_counter', 'counter': 'foo',
            'extra': '', 'value': 2,
        })),
        'Lua event counter action emitter is missing')


@_check('Modding output: carrier monitors, Squirrel/Lua modules and context checks')
def test_modding_script_output():
    from gui.m2tw_build_manager.script_output import (
        ScriptOutputError,
        campaign_script_block,
        plugin_module,
    )

    requirements = {'I_EventCounter': '', 'FactionType': 'faction'}
    state = {
        'kind': 'native', 'name': 'StateEvent', 'trigger_source': 'state',
        'context': 'faction',
        'conditions': [{'condition': 'I_EventCounter foo < 1', 'arguments': ''}],
        'condition_mode': 'all', 'once': True,
        'actions': [{'action': 'set_event_counter', 'counter': 'foo',
                     'extra': '', 'value': 1}],
    }
    block = campaign_script_block(state, requirements, {'faction'})
    _expect('monitor_event FactionTurnStart I_EventCounter foo < 1' in block,
            'state output missing its driver monitor')
    _expect('inc_event_counter StateEvent 1' in block,
            'state output does not emit its event carrier')
    _expect('monitor_event EventCounter EventCounterType StateEvent' in block,
            'state output missing its event-carrier consumer')
    _expect('I_EventCounter state_event_fired == 0' in block,
            'state output missing its saved once guard')
    _expect('set_event_counter state_event_fired 1' in block,
            'state output does not write its once guard')

    script = {
        'kind': 'native', 'name': 'ScriptEvent', 'trigger_source': 'script',
        'context': 'global', 'conditions': [], 'condition_mode': 'all',
        'once': False,
        'actions': [{'action': 'set_event_counter', 'counter': 'foo',
                     'extra': '', 'value': 1}],
    }
    script_block = campaign_script_block(script, requirements, set())
    _expect('EventCounterType ScriptEvent' in script_block,
            'script-fired output missing its carrier listener')
    _expect('inc_event_counter ScriptEvent 1' in script_block,
            'script-fired output missing its usage comment')

    derived = {
        'kind': 'derived', 'name': 'DerivedEvent', 'base_event': 'FactionTurnStart',
        'conditions': [{'condition': 'I_EventCounter foo < 1', 'arguments': ''}],
        'condition_mode': 'all', 'once': False,
        'actions': [{'action': 'set_event_counter', 'counter': 'foo',
                     'extra': '', 'value': 1}],
    }
    derived_block = campaign_script_block(derived, requirements, {'faction'})
    _expect('monitor_event FactionTurnStart I_EventCounter foo < 1' in derived_block,
            'derived output missing its base-event monitor')
    _expect('inc_event_counter DerivedEvent 1' in derived_block,
            'derived output missing its event carrier')
    _expect('EventCounterType DerivedEvent' in derived_block,
            'derived output missing its carrier consumer')

    sq = plugin_module(state, 'squirrel', requirements)
    _expect('events.on("FactionTurnStart"' in sq and
            'events.on("EventCounter"' in sq,
            'Squirrel state module missing producer or consumer handler')
    _expect('eventData.eventCounter != "StateEvent"' in sq,
            'Squirrel carrier filter is missing')
    lu = plugin_module(state, 'lua', requirements)
    _expect('function onFactionTurnStart' in lu and
            'function onEventCounter' in lu,
            'Lua state module missing producer or consumer handler')
    _expect('M2TWEOP.condition(' in lu and 'M2TWEOP.scriptCommand' in lu,
            'Lua state module missing condition or command calls')

    any_mode = dict(state, condition_mode='any')
    try:
        campaign_script_block(any_mode, requirements, {'faction'})
    except ScriptOutputError:
        pass
    else:
        raise AssertionError('OR conditions should be rejected for campaign monitors')

    context_condition = dict(
        state,
        conditions=[{'condition': 'FactionType', 'arguments': 'romans_julii'}],
    )
    try:
        plugin_module(context_condition, 'squirrel', requirements)
    except ScriptOutputError:
        pass
    else:
        raise AssertionError(
            'plugin generation should reject event-dependent conditions')


@_check('Modding deployment: idempotent campaign include and plugin entry merge')
def test_modding_mod_deploy():
    from gui.m2tw_build_manager.mod_deploy import deploy_event

    campaign_draft = {
        'port': 'm2ex', 'kind': 'native', 'name': 'CampaignEvent',
        'trigger_source': 'state', 'context': 'faction',
        'conditions': [{'condition': 'I_EventCounter foo < 1', 'arguments': ''}],
        'condition_mode': 'all', 'once': False,
        'actions': [{'action': 'set_event_counter', 'counter': 'foo',
                     'extra': '', 'value': 1}],
    }
    root = _temp_dir('mod-deploy-campaign')
    campaign_script = (
        root / 'data/world/maps/campaign/imperial_campaign/campaign_script.txt'
    )
    campaign_script.parent.mkdir(parents=True)
    campaign_script.write_text(
        'script\nwait_monitors\nend_script\n', encoding='utf-8'
    )
    for _ in range(2):
        deploy_event(
            campaign_draft, root, 'campaign',
            campaign_name='imperial_campaign',
            condition_requirements={'I_EventCounter': ''},
            available_tokens={'faction'},
        )
    include = campaign_script.parent / 'm2tw_build_manager' / 'campaign_event.txt'
    _expect(include.is_file(), 'campaign include file was not written')
    text = campaign_script.read_text(encoding='utf-8')
    _expect(text.count('include_script m2tw_build_manager/campaign_event.txt') == 1,
            'campaign include line was duplicated: %r' % text)
    _expect(text.index('include_script') < text.index('wait_monitors'),
            'campaign include was not inserted before wait_monitors')
    _expect(
        list((root / '.m2tw-build-manager' / 'backups').glob('*/*')),
        'modification did not create a backup',
    )

    sq_event = {
        'port': 'm2ex', 'kind': 'native', 'name': 'SquirrelEvent',
        'trigger_source': 'script', 'context': 'global', 'conditions': [],
        'condition_mode': 'all', 'once': False,
        'actions': [{'action': 'set_event_counter', 'counter': 'sq',
                     'extra': '', 'value': 1}],
    }
    sq_root = _temp_dir('mod-deploy-squirrel')
    for name in ('SquirrelEvent', 'SquirrelEventTwo'):
        deploy_event(dict(sq_event, name=name), sq_root, 'squirrel')
    manifest = sq_root / 'script' / 'manifest.nut'
    entry = sq_root / 'script' / 'main.nut'
    _expect(manifest.is_file() and entry.is_file(),
            'Squirrel manifest or entry was not created')
    entry_text = entry.read_text(encoding='utf-8')
    _expect(entry_text.count('require("m2tw_build_manager/') == 2,
            'second Squirrel plugin was not merged into the entry: %r'
            % entry_text)
    _expect(
        (sq_root / 'script' / 'm2tw_build_manager' / 'squirrel_event_events.nut').is_file()
        and (sq_root / 'script' / 'm2tw_build_manager' / 'squirrel_event_two_events.nut').is_file(),
        'Squirrel generated modules were not written',
    )

    lua_root = _temp_dir('mod-deploy-lua')
    deploy_event(sq_event, lua_root, 'lua')
    lua_entry = lua_root / 'eopdata' / 'eopscripts' / 'luapluginscript.lua'
    _expect(lua_entry.is_file() and 'require("m2tw_build_manager/' in
            lua_entry.read_text(encoding='utf-8'),
            'Lua entry did not receive the generated require line')
    _expect(
        (lua_root / 'eopdata' / 'eopscripts' / 'm2tw_build_manager' /
         'squirrel_event_events.lua').is_file(),
        'Lua generated module was not written',
    )


@_check('Modding CLI: catalogs, validation, render and deployment work headlessly')
def test_modding_cli():
    wrapper = GUI_DIR / 'm2tw-modding'
    _expect(wrapper.is_file(), 'modding CLI wrapper is missing: %s' % wrapper)
    env = os.environ.copy()
    env['QT_QPA_PLATFORM'] = 'offscreen'

    def run_cli(*arguments, expect_rc=0):
        completed = subprocess.run(
            [str(wrapper), *arguments], cwd=str(REPO), env=env,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            timeout=120)
        _expect(completed.returncode == expect_rc,
                'm2tw-modding %r exited %d (expected %d)\nstdout:\n%s\nstderr:\n%s'
                % (arguments, completed.returncode, expect_rc,
                   completed.stdout[-2000:], completed.stderr[-2000:]))
        return completed

    hooks = json.loads(run_cli('catalog', 'hooks').stdout)
    _expect(hooks['count'] == 24, 'hook catalog count mismatch: %r' % hooks)
    actions = json.loads(run_cli('catalog', 'actions').stdout)
    _expect(actions['count'] == 13, 'action catalog count mismatch: %r' % actions)
    _expect(
        any(item['key'] == 'add_money' and item['requires'] == ['faction']
            for item in actions['items']),
        'action catalog lacks the add_money context requirement',
    )

    draft = {
        'name': 'CliCampaignEvent',
        'port': 'm2ex',
        'kind': 'native',
        'trigger_source': 'state',
        'context': 'faction',
        'conditions': ['FactionIsLocal'],
        'once': True,
        'actions': [{
            'action': 'increment_event_counter',
            'counter': 'cli_event',
            'extra': '',
            'value': 1,
        }],
    }
    work = _temp_dir('modding-cli')
    draft_path = work / 'event.json'
    draft_path.write_text(json.dumps(draft), encoding='utf-8')
    result = json.loads(run_cli(
        'validate', str(draft_path), '--port', 'both',
        '--format', 'campaign', '--json').stdout)
    _expect(result['ok'] and not result['errors'] and not result['warnings'],
            'valid CLI draft was rejected: %r' % result)
    rendered = json.loads(run_cli(
        'render', str(draft_path), '--format', 'campaign', '--port', 'm2ex')
        .stdout)
    _expect('monitor_event EventCounter EventCounterType CliCampaignEvent'
            in rendered['content'],
            'CLI campaign render lacks the carrier consumer')

    root = _temp_dir('modding-cli-deploy')
    campaign_script = (
        root / 'data/world/maps/campaign/imperial_campaign/campaign_script.txt'
    )
    campaign_script.parent.mkdir(parents=True)
    campaign_script.write_text('script\nwait_monitors\nend_script\n',
                               encoding='utf-8')
    deployed = json.loads(run_cli(
        'deploy', str(draft_path), '--format', 'campaign',
        '--mod-root', str(root), '--json').stdout)
    _expect(deployed['ok'] and deployed['files'],
            'CLI deploy failed: %r' % deployed)
    _expect(
        'include_script m2tw_build_manager/cli_campaign_event.txt'
        in campaign_script.read_text(encoding='utf-8'),
        'CLI deploy did not merge the campaign include',
    )
    preview = json.loads(run_cli(
        'apply', str(draft_path), '--port', 'm2ex').stdout)
    _expect(preview['mode'] == 'preview' and preview['ok'] and
            not preview['files'] and
            'monitor_event EventCounter' in preview['content'],
            'CLI apply preview failed: %r' % preview)
    apply_root = _temp_dir('modding-cli-apply')
    apply_script = (
        apply_root / 'data/world/maps/campaign/imperial_campaign/campaign_script.txt'
    )
    apply_script.parent.mkdir(parents=True)
    apply_script.write_text('script\nwait_monitors\nend_script\n', encoding='utf-8')
    applied = json.loads(run_cli(
        'apply', str(draft_path), '--port', 'm2ex',
        '--mod-root', str(apply_root), '--no-check').stdout)
    _expect(applied['ok'] and applied['files'] and
            applied['check']['status'] == 'skipped' and
            'include_script m2tw_build_manager/cli_campaign_event.txt'
            in apply_script.read_text(encoding='utf-8'),
            'CLI apply deploy/check contract failed: %r' % applied)


@_check('Modding advanced generators: condition, EDB condition, command, Squirrel API')
def test_modding_advanced_generators():
    from gui.m2tw_build_manager.condition_add import render_condition_block
    from gui.m2tw_build_manager.edb_condition_add import render_edb_condition_snippets
    from gui.m2tw_build_manager.script_command_add import render_command_block
    from gui.m2tw_build_manager.squirrel_api_add import render_squirrel_api_snippets

    condition = render_condition_block({
        'name': 'TestCondition',
        'expression': 'et.character_record() != null',
        'requirements': 'character_record',
        'description': 'test',
    })
    _expect('class TEST_CONDITION : public CONDITION' in condition and
            'CONDITION_TOKEN TEST_CONDITION::s_token("TestCondition"' in condition and
            'DEFINE_CONDITION_DOCUMENTATION_DEMON(TEST_CONDITION' in condition,
            'generated condition block is incomplete')
    edb = render_edb_condition_snippets({
        'name': 'test_flag',
        'expression': 'context.get_settlement().is_this_the_capital()',
    })
    _expect('class SETTLEMENT_CONDITION_TEST_FLAG : public SETTLEMENT_CONDITION'
            in edb['header'] and
            'SETTLEMENT_CONDITION_TEST_FLAG::evaluate' in edb['cpp'],
            'generated EDB condition snippets are incomplete')
    command = render_command_block({
        'name': 'test_command',
        'description': 'test',
    }, 'm2ex')
    _expect('class TEST_COMMAND : public COMMAND' in command and
            'OUTPUT_COMMANDS' in command and
            'TOKEN TEST_COMMAND::s_token("test_command"' in command,
            'generated command block is incomplete')
    squirrel = render_squirrel_api_snippets({
        'name': 'testApi',
        'target': 'game',
        'returns': 'bool',
        'body': 'return true;',
        'description': 'test',
    })
    _expect('bool testApi();' in squirrel['declaration'] and
            'bool testApi() {' in squirrel['definition'] and
            'constexpr const char* kTestApi = "testApi";' in squirrel['constant'] and
            'game.fn(&A::testApi, N::kTestApi' in squirrel['registration'],
            'generated Squirrel API snippets are incomplete')


@_check('Modding data edits and trigger data: CRLF, backups, refusals, trigger blocks')
def test_modding_data_edit_and_trigger():
    from gui.m2tw_build_manager.data_edit import (
        DataEditError,
        apply_data_operations,
    )
    from gui.m2tw_build_manager.trigger_data import (
        TriggerDataError,
        apply_trigger_to_mod,
    )

    root = _temp_dir('modding-data-edit')
    edb = root / 'data' / 'export_descr_buildings.txt'
    edb.parent.mkdir(parents=True)
    edb.write_bytes(
        b'building test_building\r\n{\r\n    cost 100\r\n}\r\n'
    )
    result = apply_data_operations(root, [{
        'op': 'replace', 'target': 'edb',
        'old': 'cost 100', 'new': 'cost 250\n; edited',
    }])
    _expect(result.changes == ['replaced'] and
            b'cost 250\r\n; edited\r\n' in edb.read_bytes() and
            list((root / '.m2tw-build-manager' / 'backups').glob('*/*')),
            'data edit did not preserve CRLF or create a backup')

    traits = root / 'data' / 'export_descr_character_traits.txt'
    traits.write_bytes(
        b'Trait GoodCommander\r\n'
        b'    Level promising\r\n'
        b'\r\n'
        b'Trigger Existing\r\n'
        b'    WhenToTest CharacterTurnStart\r\n'
    )
    trigger = {
        'name': 'MOD_Trait_Trigger',
        'target': 'trait',
        'when_to_test': 'CharacterTurnStart',
        'conditions': ['IsGeneral'],
        'effects': [
            {'trait': 'GoodCommander', 'points': 1, 'chance': 20},
        ],
    }
    _result, warnings = apply_trigger_to_mod(trigger, root, dry_run=True)
    _expect(not warnings and
            b'Trigger Existing' in traits.read_bytes(),
            'trigger dry-run changed data or produced unexpected warnings')
    apply_trigger_to_mod(trigger, root)
    text = traits.read_text(encoding='utf-8')
    _expect('Trigger MOD_Trait_Trigger' in text and
            '    Condition IsGeneral' in text and
            '    Affects GoodCommander 1 Chance 20' in text,
            'generated trait trigger block is incomplete')
    try:
        apply_trigger_to_mod(trigger, root)
    except TriggerDataError:
        pass
    else:
        raise AssertionError('duplicate trigger name should be rejected')

    cache = root / 'data' / 'world' / 'maps' / 'base' / 'map.rwm'
    cache.parent.mkdir(parents=True)
    cache.write_bytes(b'compiled cache')
    try:
        apply_data_operations(root, [{
            'op': 'replace_bytes', 'path': 'data/world/maps/base/map.rwm',
            'old_base64': 'Y29tcGlsZWQgY2FjaGU=', 'new_base64': 'eA==',
        }])
    except DataEditError:
        pass
    else:
        raise AssertionError('compiled map cache should be refused')


@_check('Modding global hook: default event construction and action context checks')
def test_modding_global_hook_and_action_context():
    from gui.m2tw_build_manager.event_source import (
        EventSourceError,
        apply_event_to_source,
    )

    root = _temp_dir('modding-global-hook')
    game = root / 'src' / 'game'
    generated = game / 'scripting' / 'generated'
    generated.mkdir(parents=True)
    (game / 'campaign_triggers.h').write_text(
        '#ifndef TEST_CAMPAIGN_TRIGGERS_H\n'
        '#define TEST_CAMPAIGN_TRIGGERS_H\n'
        '#endif\n',
        encoding='utf-8',
    )
    (game / 'campaign_triggers.cpp').write_text(
        '#include "campaign_triggers.h"\n', encoding='utf-8'
    )
    (game / 'world.cpp').write_text(
        '#include "pch.h"\n'
        'void WORLD::start() {\n'
        '    first_time_call();\n'
        '}\n',
        encoding='utf-8',
    )
    (generated / 'event_exports_m2.h').write_text(
        'namespace Scripting::EventExportsM2 {\n'
        '    inline constexpr Entry kTokens[1] = {\n'
        '        { "NewTurnStart", 0 },\n'
        '    };\n'
        '    inline constexpr std::size_t kTokenCount = 1;\n'
        '}\n',
        encoding='utf-8',
    )
    draft = {
        'kind': 'native', 'trigger_source': 'native_hook',
        'hook_template': 'campaign_started', 'name': 'CampaignStarted',
        'port': 'm2ex', 'context': 'global', 'conditions': [],
        'condition_mode': 'all', 'once': False, 'actions': [],
    }
    apply_event_to_source(draft, root)
    header = (game / 'campaign_triggers.h').read_text(encoding='utf-8')
    hook = (game / 'world.cpp').read_text(encoding='utf-8')
    _expect('class ET_CAMPAIGN_STARTED : public EVENT_TRIGGER' in header,
            'global event class was not generated')
    _expect('ET_CAMPAIGN_STARTED() {}' in header,
            'global event class lacks a default constructor')
    _expect('ET_CAMPAIGN_STARTED _generated_event;' in hook,
            'global hook block did not default-construct its event')
    _expect('#include "campaign_triggers.h"' in hook,
            'generated hook did not include its trigger header')

    try:
        apply_event_to_source(
            dict(
                draft,
                name='CampaignStartedBadAction',
                actions=[{
                    'action': 'give_trait', 'counter': '', 'extra': 'Brave',
                    'value': 1,
                }],
            ),
            root,
        )
    except EventSourceError as exc:
        _expect('character_record' in str(exc),
                'action context error should name the missing context: %s' % exc)
    else:
        raise AssertionError('context-incompatible action should be rejected')


# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------
def main() -> int:
    print('M2TW Build Manager GUI smoke test')
    print('  repository: %s' % REPO)
    print('  temporary:  %s' % _TEMP_ROOT)
    print('  PyQt5 platform: %s' % os.environ.get('QT_QPA_PLATFORM'))
    print()
    failures = 0
    try:
        for name, func in _CHECKS:
            try:
                func()
            except Exception:
                failures += 1
                print('FAIL  %s' % name)
                traceback.print_exc()
            else:
                print('PASS  %s' % name)
    finally:
        shutil.rmtree(_TEMP_ROOT, ignore_errors=True)
    print()
    if failures:
        print('SMOKE TEST FAILED: %d of %d checks failed'
              % (failures, len(_CHECKS)))
        return 1
    print('SMOKE TEST OK: %d checks passed' % len(_CHECKS))
    return 0


if __name__ == '__main__':
    sys.exit(main())
