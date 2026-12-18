"""The M2TW Build Manager main window and its nine tabs.

Tabs (fixed contract):
  1. Build         branch checkboxes + refresh (local branch repo via
                   ``--branch-list --json``, ``git ls-remote`` fallback),
                   config/target/force, Build / Dry run / Stop, streaming log
  2. Branches      local branch repository info, editable ``M2TW_BRANCH_REPO``,
                   "Refresh branches" (``--branch-list --json``), local/remote
                   lists, create-local-branch form (``--create-branch``),
                   auto-merge form (``--merge-into ... --merge ...``), log
                   (v0.0027)
  3. Storage       per-branch + overall retention, published-builds table,
                   cleanup (dry-run -> confirm -> run)
  4. Games         detect game folders (Steam read-only), choose targets and
                   base-copy sources, install-after-build, install-now,
                   per-branch install folders (v0.0017)
  5. Headless Tests  opt-in headless REX/M2EX game-load tests after a
                   successful build+install (games, tests and test options;
                   v0.0022)
  6. Dependencies   present/missing/optional table with planned sizes,
                   install via the dependency manager (pkexec path)
  7. About         tool version (VERSION-first, git describe fallback), paths,
                   runtime
  8. GitHub        repository/branch, gh sign-in status, git credential helper,
                   repository access check and a purely in-window sign-in
                   (personal access token; optional browser device flow)
  9. Modding (beta) plain-language engine event/condition browser and a draft
                   derived-event designer (prototype; saved definitions are not
                   loaded by the engine yet)

The window only reads/writes the launcher env file.  All actions are delegated
to the fixed-contract command line tools, with ``M2TW_DEPS_SH`` /
``M2TW_INSTALL_SH`` / ``M2TW_LAUNCHER_SH`` / ``M2TW_CLEANUP_SH`` overrides so
tests can point at fixtures.  Missing tools are reported as
"not available yet" instead of crashing.  The tool version comes from the
repository's ``VERSION`` file (see :func:`paths.tool_version_details`).

v0.0016: GitHub sign-in is GUI-only.  No terminal emulator is launched and the
user never types a ``gh`` command; the in-window dialog validates a personal
access token (or an OAuth device-flow browser sign-in) and hands it to ``gh``
on stdin (see :mod:`gui.m2tw_build_manager.github_auth`).
"""

from __future__ import annotations

import argparse
import json
import os
import shlex
import sys
import threading
import time
import traceback
from pathlib import Path

from PyQt5 import sip
from PyQt5.QtCore import QTimer, QUrl, Qt, pyqtSignal
from PyQt5.QtGui import (QColor, QDesktopServices, QFont, QFontDatabase, QIcon,
                         QKeySequence, QPainter, QStandardItem, QStandardItemModel,
                         QTextCursor)
from PyQt5.QtWidgets import (QAbstractItemView, QApplication, QCheckBox, QComboBox,
                             QDialog, QFileDialog, QFormLayout, QFrame, QGroupBox,
                             QHBoxLayout, QHeaderView, QLabel, QLineEdit,
                             QListWidget, QListWidgetItem, QMainWindow,
                             QMessageBox, QPlainTextEdit, QProgressBar,
                             QPushButton, QScrollArea, QShortcut, QSizePolicy,
                             QSpinBox, QSplitter, QTabBar, QTabWidget, QTableWidget,
                             QTableWidgetItem, QVBoxLayout, QWidget)

from . import (__app_name__, __version__, config, deps, games, github,
               github_auth, paths, runner, space, storage, updates)
from .modding import ModdingTab

TAB_TITLES = ('Build', 'Branches', 'Storage', 'Games', 'Headless Tests',
              'Dependencies', 'About', 'GitHub', 'Modding (beta)')
_UPDATE_AVAILABLE_TAB_COLOR = '#f5c2c7'
_UPDATE_AVAILABLE_TAB_TEXT_COLOR = '#842029'
#: Game-load tests offered by the Headless Tests tab (v0.0022).
HEADLESS_TEST_CASE_LABELS = (
    ('menu', 'Main menu'),
    ('campaign', 'Campaign'),
    ('battle', 'Battle'),
)
# The five real upstream MSBuild configurations, in the contract order.
# Fast/Bench are dev configs: upstream build.py cannot select them, so the
# engine packages them with the tool's native zip packager (<GAME>-<Config>.zip).
CONFIG_OPTIONS = ('Fast', 'Debug', 'Release', 'Bench', 'Retail')
TARGET_OPTIONS = (('REX only', 'rex'), ('M2EX only', 'm2ex'), ('Both', 'all'))
INSTALL_MODE_OPTIONS = (
    ('copy (copy a vanilla base, then overlay the build)', 'copy'),
    ('inplace (overlay the build onto the existing folder)', 'inplace'),
)
INSTALL_MISSING_OPTIONS = (
    ('prompt (ask on the terminal)', 'prompt'),
    ('yes (install automatically)', 'yes'),
    ('no (fail with instructions)', 'no'),
)
PROFILE_OPTIONS = (('host (what the build needs)', 'host'),
                   ('gui (what this GUI needs)', 'gui'),
                   ('all (host + gui)', 'all'))
MAX_RETENTION = 10
#: Games tab: per-branch install folder table (v0.0017).
BRANCH_TABLE_HEADERS = ('Branch', 'REX folder', 'M2EX folder')
#: Branches tab: local branch table (v0.0027; third column shows the primary
#: description since v0.0030), mirrors ``--branch-list --json``.
LOCAL_BRANCH_HEADERS = ('Name', 'Commit', 'Description')
#: Human labels for ``description_source`` values (v0.0030).
DESCRIPTION_SOURCE_LABELS = {
    'note': 'note (manual)',
    'file': '.github/branch-description.md',
    'commit': 'commit subject',
    'pr-marker': 'GitHub PR body Branch-Description',
    'pr-title': 'GitHub PR title',
}
#: Branches tab: read-only note about local-only vs explicit remote writes.
#: v0.0027: local operations never pushed; v0.0029 adds explicit, confirmed
#: remote writes (create+push, push selected local branch, merge remote branches).
LOCAL_ONLY_NOTE = (
    'Local only — nothing is pushed by local create/merge; remote writes are '
    'separate, explicit and confirmed.')
#: Build tab tooltip for a branch found in the local branch repository.
LOCAL_BRANCH_TOOLTIP = (
    'local branch (local branch repository) — built from its local tip; '
    'wins over a same-named remote branch')
#: Build tab tooltip for a branch that only exists on the remote.
REMOTE_BRANCH_TOOLTIP = 'remote branch: fetched from the source repository'


# ---------------------------------------------------------------------------
# small widget helpers
# ---------------------------------------------------------------------------
def monospace_font() -> QFont:
    return QFontDatabase.systemFont(QFontDatabase.FixedFont)


def _button(text: str, slot=None, tooltip: str = '') -> QPushButton:
    button = QPushButton(text)
    if slot is not None:
        button.clicked.connect(slot)
    if tooltip:
        button.setToolTip(tooltip)
    return button


def _label(text: str = '', wrap: bool = False, bold: bool = False) -> QLabel:
    label = QLabel(text)
    label.setWordWrap(wrap)
    if bold:
        font = label.font()
        font.setBold(True)
        label.setFont(font)
    return label


def _muted(text: str = '', wrap: bool = True) -> QLabel:
    label = _label(text, wrap=wrap)
    label.setStyleSheet('color: #666666;')
    return label


def _combo(options, selected=None, tooltip: str = '') -> QComboBox:
    combo = QComboBox()
    for option in options:
        if isinstance(option, (tuple, list)):
            label, value = option[0], option[1]
        else:
            label, value = str(option), str(option)
        combo.addItem(str(label), value)
    if tooltip:
        combo.setToolTip(tooltip)
    if selected is not None:
        index = combo.findData(selected)
        if index >= 0:
            combo.setCurrentIndex(index)
    return combo


def _spin(minimum: int, maximum: int, value: int, tooltip: str = '') -> QSpinBox:
    spin = QSpinBox()
    spin.setRange(minimum, maximum)
    spin.setValue(value)
    if tooltip:
        spin.setToolTip(tooltip)
    return spin


def _table(headers, stretch_columns=(), right_columns=()) -> QTableWidget:
    table = QTableWidget(0, len(headers))
    table.setHorizontalHeaderLabels([str(item) for item in headers])
    table.setEditTriggers(QAbstractItemView.NoEditTriggers)
    table.setSelectionBehavior(QAbstractItemView.SelectRows)
    table.setSelectionMode(QAbstractItemView.SingleSelection)
    table.setAlternatingRowColors(True)
    table.verticalHeader().setVisible(False)
    header = table.horizontalHeader()
    header.setSectionResizeMode(QHeaderView.Interactive)
    for column in stretch_columns:
        header.setSectionResizeMode(int(column), QHeaderView.Stretch)
    for column in right_columns:
        header.setSectionResizeMode(int(column), QHeaderView.ResizeToContents)
    return table


def _fill_table(table: QTableWidget, rows) -> None:
    table.setRowCount(0)
    for row in rows or ():
        row_index = table.rowCount()
        table.insertRow(row_index)
        for column, value in enumerate(row):
            if isinstance(value, QTableWidgetItem):
                item = value
            else:
                item = QTableWidgetItem('' if value is None else str(value))
                item.setFlags(item.flags() & ~Qt.ItemIsEditable)
            table.setItem(row_index, column, item)


def _make_item(text, tooltip: str = '', align_right: bool = False) -> QTableWidgetItem:
    item = QTableWidgetItem('' if text is None else str(text))
    item.setFlags(item.flags() & ~Qt.ItemIsEditable)
    if tooltip:
        item.setToolTip(str(tooltip))
    if align_right:
        item.setTextAlignment(Qt.AlignRight | Qt.AlignVCenter)
    return item


def _parse_json(text: str):
    """``(payload, error)`` from possibly noisy CLI stdout (reuses deps helper)."""
    return deps.extract_json(text)


def _branch_entries(entries) -> list[dict]:
    """Normalise a ``--branch-list --json`` ``local``/``remote`` list.

    Accepts the documented object form and bare name strings; entries without
    a name and duplicate names are dropped and the result is sorted by branch
    name (v0.0027).  v0.0030 also carries the description metadata
    (``author``/``date``/``note``/``description``/``description_source``/
    ``description_file``/``pr``); an older launcher payload without those
    fields falls back to the commit ``subject`` as the description
    (``description_source`` ``commit``) and to empty metadata, so the tab
    keeps working with a v0.0029 launcher.
    """
    result: list[dict] = []
    seen: set[str] = set()
    for entry in entries or ():
        if isinstance(entry, dict):
            name = str(entry.get('name') or '').strip()
            commit = str(entry.get('commit') or '').strip()
            short = str(entry.get('short') or '').strip()
            subject = str(entry.get('subject') or '').strip()
            author = str(entry.get('author') or '').strip()
            date = str(entry.get('date') or '').strip()
            note = str(entry.get('note') or '')
            description = str(entry.get('description') or '').strip()
            description_source = str(
                entry.get('description_source') or '').strip()
            description_file = str(
                entry.get('description_file') or '').strip()
            raw_pr = entry.get('pr')
            pr = None
            if isinstance(raw_pr, dict):
                pr = {
                    'number': raw_pr.get('number'),
                    'title': str(raw_pr.get('title') or ''),
                    'state': str(raw_pr.get('state') or ''),
                    'is_draft': bool(raw_pr.get('is_draft')),
                    'url': str(raw_pr.get('url') or ''),
                    'branch_description': str(
                        raw_pr.get('branch_description') or ''),
                }
        elif isinstance(entry, str):
            name, commit, short, subject = entry.strip(), '', '', ''
            author = date = description_source = description_file = ''
            note = description = ''
            pr = None
        else:
            continue
        if not name or name in seen:
            continue
        seen.add(name)
        if not description:
            # Backward compatible fallback: commit subject is the primary
            # description when the launcher payload has no description fields.
            description = subject
            description_source = 'commit' if subject else ''
        result.append({
            'name': name, 'commit': commit,
            'short': short or commit[:8], 'subject': subject,
            'author': author, 'date': date, 'note': note,
            'description': description,
            'description_source': description_source,
            'description_file': description_file,
            'pr': pr,
        })
    result.sort(key=lambda item: item['name'])
    return result


def _branch_names(entries) -> list[str]:
    """Sorted unique branch names from a ``--branch-list --json`` list."""
    return [entry['name'] for entry in _branch_entries(entries)]


def _pretty_json(payload) -> str:
    try:
        return json.dumps(payload, indent=2, sort_keys=True)
    except (TypeError, ValueError):
        return str(payload)


class LogPane(QPlainTextEdit):
    """Read-only monospace log used by the Build and Dependencies tabs."""

    def __init__(self, parent=None, max_blocks: int = 20000):
        super().__init__(parent)
        self.setReadOnly(True)
        self.setFont(monospace_font())
        self.setLineWrapMode(QPlainTextEdit.NoWrap)
        self.setMaximumBlockCount(max_blocks)
        self.setPlaceholderText('Command output will appear here.')

    def append(self, text: str) -> None:  # type: ignore[override]
        if not text:
            return
        cursor = self.textCursor()
        cursor.movePosition(QTextCursor.End)
        cursor.insertText(text)
        self.setTextCursor(cursor)
        self.ensureCursorVisible()

    def line(self, text: str = '') -> None:
        self.append(str(text) + '\n')


# ---------------------------------------------------------------------------
# main window
# ---------------------------------------------------------------------------
class _UpdateAlertTabBar(QTabBar):
    """Tab bar that can paint one tab section with a soft red update alert."""

    def __init__(self, parent=None):
        super().__init__(parent)
        self._alert_index = -1

    def alertIndex(self) -> int:
        return self._alert_index

    def setAlertIndex(self, index: int) -> None:
        index = int(index)
        if index < 0 or index >= self.count():
            index = -1
        if index == self._alert_index:
            return
        self._alert_index = index
        self.update()

    def paintEvent(self, event):  # noqa: N802 - Qt API name
        super().paintEvent(event)
        index = self._alert_index
        if index < 0 or index >= self.count():
            return
        rect = self.tabRect(index)
        if not rect.isValid():
            return
        painter = QPainter(self)
        painter.setRenderHint(QPainter.Antialiasing, True)
        painter.setPen(Qt.NoPen)
        painter.setBrush(QColor(_UPDATE_AVAILABLE_TAB_COLOR))
        painter.drawRoundedRect(rect.adjusted(1, 2, -1, -1), 3, 3)
        painter.setPen(QColor(_UPDATE_AVAILABLE_TAB_TEXT_COLOR))
        painter.drawText(rect, Qt.AlignCenter, self.tabText(index))


class MainWindow(QMainWindow):
    def __init__(self, config_path, repo=None, testing: bool = False, parent=None):
        super().__init__(parent)
        self.testing = bool(testing)
        self.repo = Path(repo) if repo else paths.repo_dir()
        self.tools = paths.tool_paths(self.repo)
        self.config_path = Path(config_path)
        self.cfg = config.EnvConfig.load(self.config_path)
        self.artifacts_root = paths.artifacts_root(self.repo, self.cfg.values)
        self.deps_bridge = deps.DepsBridge(self.tools['deps'])
        self.games_bridge = games.GamesBridge(self.tools['install'])
        self._loading = True
        self._dirty = False
        self._closing = False
        self._streams: list[runner.StreamingRunner] = []
        self._calls: list[runner.AsyncCall] = []
        # Test hooks: when testing, dialogs never open; they are recorded here
        # and answered with ``testing_confirm_answer`` (None = yes).
        self.testing_dialogs: list[dict] = []
        self.testing_confirm_answer = None
        # v0.0016: set by --github / --github-signin (and testable directly).
        self.signin_requested = False

        # v0.0015: the window title shows the *tool* version (VERSION-first,
        # see paths.tool_version_details) and the GUI program version distinctly.
        self.tool_version, self.tool_version_source = paths.tool_version_details(
            self.repo, git_fallback=False)
        self.setWindowTitle('%s %s — REX/M2EX build tool (GUI %s)'
                            % (__app_name__, self.tool_version, __version__))
        # The repository path is already resolved (symlink-safe); reuse its icon.
        icon_path = self.repo / 'launcher' / 'm2tw-autobuild.svg'
        try:
            if icon_path.is_file():
                self.setWindowIcon(QIcon(str(icon_path)))
        except OSError:
            pass
        self.resize(1140, 880)
        self.setMinimumSize(960, 640)
        self._build_ui()
        self._load_from_config()
        self._loading = False
        self._update_dirty_ui()
        if self.cfg.warnings:
            self.statusBar().showMessage(
                '%s %s (GUI %s) — config warnings: %s'
                % (__app_name__, self.tool_version, __version__,
                   '; '.join(self.cfg.warnings[:2])), 8000)

    # -- UI construction --------------------------------------------------
    def _build_ui(self) -> None:
        central = QWidget(self)
        layout = QVBoxLayout(central)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.setSpacing(0)

        self.tabs = QTabWidget(self)
        self.tabs.setTabBar(_UpdateAlertTabBar(self.tabs))
        self.tabs.setDocumentMode(True)
        self.build_tab = BuildTab(self)
        self.branches_tab = BranchesTab(self)
        self.storage_tab = StorageTab(self)
        self.games_tab = GamesTab(self)
        self.game_tests_tab = GameTestsTab(self)
        self.deps_tab = DependenciesTab(self)
        self.about_tab = AboutTab(self)
        self.github_tab = GitHubTab(self)
        self.modding_tab = ModdingTab(self)
        self.tab_widgets = (self.build_tab, self.branches_tab, self.storage_tab,
                            self.games_tab, self.game_tests_tab, self.deps_tab,
                            self.about_tab, self.github_tab, self.modding_tab)
        for title, widget in zip(TAB_TITLES, self.tab_widgets):
            self.tabs.addTab(widget, title)
        self.tabs.currentChanged.connect(self._on_tab_changed)
        layout.addWidget(self.tabs, 1)

        bottom = QHBoxLayout()
        bottom.setContentsMargins(4, 0, 4, 0)
        self.config_label = QLabel('Settings file: %s' % self.config_path)
        self.config_label.setToolTip(str(self.config_path))
        self.config_label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        self.config_label.setStyleSheet('color: #555555;')
        self.save_button = _button('Save settings', self.save_settings,
                                   'Write the GUI values to the launcher env file (Ctrl+S)')
        self.reload_button = _button('Reload', self.reload_settings,
                                     'Discard unsaved edits and reload the env file')
        self.fullscreen_button = _button(
            'Full screen', self.toggle_fullscreen,
            'Toggle full screen (F11)')
        self.dirty_label = QLabel('')
        bottom.addWidget(self.config_label, 1)
        bottom.addWidget(self.dirty_label)
        bottom.addWidget(self.fullscreen_button)
        bottom.addWidget(self.save_button)
        bottom.addWidget(self.reload_button)
        layout.addLayout(bottom)
        self.setCentralWidget(central)

        self._save_shortcut = QShortcut(QKeySequence('Ctrl+S'), self)
        self._save_shortcut.activated.connect(self.save_settings)
        self._fullscreen_shortcut = QShortcut(QKeySequence('F11'), self)
        self._fullscreen_shortcut.activated.connect(self.toggle_fullscreen)
        self.statusBar().messageChanged.connect(self._on_status_message_changed)
        self.statusBar().showMessage(
            '%s %s (GUI %s) ready — settings file: %s'
            % (__app_name__, self.tool_version, __version__, self.config_path), 5000)

    def _on_status_message_changed(self, message: str) -> None:
        self.statusBar().setVisible(bool(message))

    def toggle_fullscreen(self) -> None:
        if self.isFullScreen():
            self.showNormal()
            self.fullscreen_button.setText('Full screen')
        else:
            self.showFullScreen()
            self.fullscreen_button.setText('Exit full screen')

    def _load_from_config(self) -> None:
        previous = self._loading
        self._loading = True
        try:
            self.build_tab.load(self.cfg)
            self.branches_tab.load(self.cfg)
            self.storage_tab.set_artifacts_root(self.artifacts_root)
            self.storage_tab.load(self.cfg)
            self.games_tab.load(self.cfg)
            self.game_tests_tab.load(self.cfg)
            self.sync_games_branches()
            self.deps_tab.load(self.cfg)
            self.about_tab.refresh_static()
            self.github_tab.load(self.cfg)
            self.config_label.setText('Settings file: %s' % self.config_path)
            self.config_label.setToolTip(str(self.config_path))
        finally:
            self._loading = previous

    # -- dirty state / saving --------------------------------------------
    def mark_dirty(self, dirty: bool = True) -> None:
        if self._loading:
            return
        if self._dirty == bool(dirty):
            return
        self._dirty = bool(dirty)
        self._update_dirty_ui()

    def _update_dirty_ui(self) -> None:
        self.save_button.setEnabled(self._dirty)
        self.dirty_label.setText('Unsaved changes' if self._dirty else 'No unsaved changes')
        self.dirty_label.setStyleSheet(
            'color: #a04000;' if self._dirty else 'color: #4a7a4a;')

    def _gather_state(self) -> dict[str, str]:
        branches = self.build_tab.selected_branches()
        if not branches:
            branches = config.split_branches(self.cfg.value('M2TW_BRANCHES'))
        state = {
            'M2TW_REPO_URL': self.build_tab.repo_value(),
            # v0.0027: local branch repository; empty = launcher default
            # ($M2TW_CLONES_DIR/branch-repo).  Passed to every child launcher.
            'M2TW_BRANCH_REPO': self.branches_tab.branch_repo_value(),
            'M2TW_BRANCHES': ','.join(branches),
            'M2TW_CONFIG': self.build_tab.config_value(),
            'M2TW_TARGET': self.build_tab.target_value(),
            'M2TW_FORCE': '1' if self.build_tab.force_checked() else '0',
            'M2TW_RETENTION_PER_BRANCH': str(self.storage_tab.keep_per_branch()),
            'M2TW_RETENTION_RUNS': str(self.storage_tab.keep_runs()),
            'M2TW_INSTALL_AFTER_BUILD': '1' if self.games_tab.install_after() else '0',
            'M2TW_INSTALL_MODE': self.games_tab.install_mode(),
            'M2TW_INSTALL_ROOT': self.games_tab.install_root(),
            'M2TW_REX_GAME_DIR': self.games_tab.selected_dir('rex'),
            'M2TW_M2EX_GAME_DIR': self.games_tab.selected_dir('m2ex'),
            'M2TW_REX_VANILLA_DIR': self.games_tab.selected_vanilla('rex'),
            'M2TW_M2EX_VANILLA_DIR': self.games_tab.selected_vanilla('m2ex'),
            'M2TW_INSTALL_MISSING': self.deps_tab.install_missing_mode(),
        }
        # v0.0017: per-branch install folders (M2TW_BRANCH_REX_DIRS /
        # M2TW_BRANCH_M2EX_DIRS) are gathered from the Games tab table.
        state.update(self.games_tab.branch_dirs_state())
        # v0.0022: opt-in headless game-load test settings (Headless Tests tab).
        state.update(self.game_tests_tab.state())
        return state

    def save_settings(self, quiet: bool = False) -> bool:
        """Write GUI state to the env file's managed block."""
        if self._loading:
            return True
        state = self._gather_state()
        try:
            self.cfg.save(state)
        except OSError as exc:
            self._error('Cannot save settings', 'Could not write %s:\n%s'
                        % (self.config_path, exc))
            return False
        self.artifacts_root = paths.artifacts_root(self.repo, self.cfg.values)
        self.storage_tab.set_artifacts_root(self.artifacts_root)
        # v0.0017: per-branch folders are validated on save; a warning is shown
        # in the Games tab status label and never blocks the save itself.
        self.show_branch_dir_warnings()
        # v0.0022: the Headless Tests tab warnings are advisory only (the
        # launcher warns and skips the tests); the save is never blocked.
        self.show_game_tests_warnings()
        self.sync_games_branches()
        self._dirty = False
        self._update_dirty_ui()
        if not quiet:
            self.statusBar().showMessage('Settings saved to %s' % self.config_path, 5000)
        return True

    def show_branch_dir_warnings(self) -> list[str]:
        """Validate the Games tab per-branch folders; show warnings there."""
        try:
            warnings = self.games_tab.validate_branch_dirs()
        except Exception:  # pragma: no cover - defensive (never block a save)
            warnings = []
        if warnings:
            self.games_tab.status_label.setText(
                'WARNING: %s (settings saved anyway; fix these rows before the '
                'launcher can use them).' % '; '.join(warnings))
            self.statusBar().showMessage(
                'Per-branch install folder warning: %s' % warnings[0], 10000)
        elif self.games_tab.status_label.text().startswith('WARNING:'):
            # Do not leave an old validation warning visible after a clean save.
            self.games_tab.status_label.setText('')
        return warnings

    def show_game_tests_warnings(self) -> list[str]:
        """Validate the Headless Tests tab; show advisory warnings (never blocks)."""
        tab = getattr(self, 'game_tests_tab', None)
        if tab is None:  # pragma: no cover - very early construction
            return []
        try:
            warnings = tab.refresh_validation()
        except Exception:  # pragma: no cover - defensive (never block a save)
            warnings = []
        if warnings:
            self.statusBar().showMessage(
                'Headless Tests warning: %s' % warnings[0], 10000)
        return warnings

    def sync_games_branches(self) -> None:
        """Re-sync the Games tab per-branch rows (lazy, never raises).

        v0.0022: also refreshes the Headless Tests "installed build" info, since
        it depends on the Games tab install targets and per-branch folders.
        """
        games_tab = getattr(self, 'games_tab', None)
        if games_tab is not None:  # pragma: no cover - very early construction
            try:
                games_tab.sync_branches(self.build_tab.selected_branches())
            except Exception:  # pragma: no cover - defensive UI refresh
                pass
        self.sync_game_tests_info()

    def sync_game_tests_info(self) -> None:
        """Refresh the Headless Tests install-target note (lazy, never raises)."""
        tab = getattr(self, 'game_tests_tab', None)
        if tab is None:  # pragma: no cover - very early construction
            return
        try:
            tab.sync_install_dirs()
        except Exception:  # pragma: no cover - defensive UI refresh
            pass

    def reload_settings(self) -> None:
        if self._dirty:
            if not self.confirm('Discard unsaved changes?',
                                'Reload the settings file and discard your edits?'):
                return
        self.cfg = config.EnvConfig.load(self.config_path)
        self.artifacts_root = paths.artifacts_root(self.repo, self.cfg.values)
        self._load_from_config()
        self._dirty = False
        self._update_dirty_ui()
        self.statusBar().showMessage('Reloaded %s' % self.config_path, 5000)

    # -- environment for child tools --------------------------------------
    def launch_env(self, extra: dict | None = None) -> dict[str, str]:
        """Environment for the build launcher: GUI state overrides the file."""
        env = dict(self._gather_state())
        env['M2TW_CONFIG_FILE'] = str(self.config_path)
        env['M2TW_PIPELINE_DIR'] = str(paths.pipeline_dir(self.repo, self.cfg.values))
        env['M2TW_ARTIFACTS_ROOT'] = str(self.artifacts_root)
        env.update({key: str(value) for key, value in (extra or {}).items()
                    if value is not None})
        return env

    def cleanup_env(self) -> dict[str, str]:
        return storage.cleanup_env(self.storage_tab.keep_runs(),
                                   self.storage_tab.keep_per_branch(),
                                   self.artifacts_root)

    # -- space budget (launcher --space-plan) ----------------------------
    def branch_args(self) -> list[str]:
        """``--branch X``/``--branches a,b`` for the currently checked branches."""
        branches = self.build_tab.selected_branches()
        if not branches:
            return []
        if len(branches) == 1:
            return ['--branch', branches[0]]
        return ['--branches', ','.join(branches)]

    def space_reserve_bytes(self) -> int:
        """``M2TW_MIN_FREE_GIB`` (default 10) in bytes, for shortfall display."""
        raw = (self.cfg.values.get('M2TW_MIN_FREE_GIB')
               or os.environ.get('M2TW_MIN_FREE_GIB') or '10')
        try:
            gibi = max(0, int(str(raw).strip()))
        except (TypeError, ValueError):
            gibi = 10
        return gibi * 1024 ** 3

    def fetch_space_plan(self, on_done, timeout: float = 300.0):
        """Run ``launcher --space-plan --json`` off the GUI thread.

        ``on_done(plan_or_None, error_message)`` is called on the GUI thread.
        Parsing happens even when the command exits non-zero (ok=false plans
        are still JSON reports).
        """
        bridge = space.SpacePlanBridge(self.tools['launcher'])
        if not bridge.available:
            message = bridge.missing_reason
            QTimer.singleShot(0, lambda: on_done(None, message))
            return None
        argv = bridge.argv(self.branch_args())
        if not argv:
            QTimer.singleShot(0, lambda: on_done(None, bridge.missing_reason))
            return None
        env = self.launch_env()

        def _done(result) -> None:
            payload, error = space.parse_json(result.stdout)
            if payload is None:
                message = ('space plan not available yet: %s'
                           % result.describe())
                tail = result.tail(lines=6)
                if tail:
                    message += '\n' + tail
                on_done(None, message)
                return
            on_done(space.SpacePlan.parse(
                payload, reserve_bytes=self.space_reserve_bytes()), '')

        return self.start_capture(argv, env, _done, timeout=timeout)

    def start_initial_background_checks(self) -> None:
        """Kick off lazy background probes once the window is shown."""
        try:
            self.build_tab.on_activated()
        except Exception:  # pragma: no cover - defensive
            pass

    # -- GitHub tab entry points (v0.0016) -------------------------------
    def open_github(self, signin: bool = False) -> None:
        """Select the GitHub tab; optionally request the sign-in dialog.

        Used by ``--github`` / ``--github-signin``.  In testing/self-test mode
        nothing modal is opened: the request is only recorded (``signin_requested``
        and ``github_tab.last_signin_request``), so construction stays inert.
        """
        self.tabs.setCurrentWidget(self.github_tab)
        self.signin_requested = bool(signin)
        self.github_tab.last_signin_request = bool(signin)
        if signin and not self.testing:
            QTimer.singleShot(0, self.github_tab.open_signin_dialog)

    # -- background helpers ----------------------------------------------
    def start_stream(self, argv, env_extra, on_output, on_finished,
                     on_failed=None) -> runner.StreamingRunner | None:
        if not argv:
            self._error('Nothing to run', 'The requested tool is not available.')
            return None
        process = runner.StreamingRunner(self)
        expected = list(argv)

        def _finished(code: int) -> None:
            try:
                on_finished(code)
            finally:
                if process in self._streams:
                    self._streams.remove(process)
                process.deleteLater()

        process.output.connect(on_output)
        process.finished.connect(_finished)
        if on_failed is not None:
            process.failed.connect(on_failed)
        process.failed.connect(lambda message: self.statusBar().showMessage(message, 8000))
        self._streams.append(process)
        self.statusBar().showMessage('Running: %s' % runner.describe_argv(expected), 4000)
        process.start(list(expected), env_extra)
        return process

    def start_capture(self, argv, env_extra, on_done, timeout: float = 60.0):
        if not argv:
            result = runner.CommandResult([], returncode=127,
                                          error='the requested tool is not available')
            QTimer.singleShot(0, lambda: on_done(result))
            return None
        call = runner.AsyncCall(list(argv), env_extra, timeout=timeout, parent=self)
        self._calls.append(call)

        def _completed(result) -> None:
            if self._closing or sip.isdeleted(self):
                return
            try:
                on_done(result)
            finally:
                if call in self._calls:
                    self._calls.remove(call)
                if not sip.isdeleted(call):
                    call.deleteLater()

        call.completed.connect(_completed)
        self.statusBar().showMessage('Running: %s' % runner.describe_argv(argv), 4000)
        call.start()
        return call

    def stop_all_streams(self) -> None:
        for process in list(self._streams):
            try:
                process.stop()
            except RuntimeError:
                pass

    def has_running_streams(self) -> bool:
        return any(process.is_running() for process in list(self._streams))

    # -- dialogs ----------------------------------------------------------
    def info(self, title: str, text: str) -> None:
        if self.testing:
            return
        QMessageBox.information(self, title, text)

    def warn(self, title: str, text: str) -> None:
        if self.testing:
            return
        QMessageBox.warning(self, title, text)

    def _error(self, title: str, text: str) -> None:
        if self.testing:
            paths.eprint('[gui] %s: %s' % (title, text))
            return
        QMessageBox.critical(self, title, text)

    def _record_testing_dialog(self, kind: str, title: str, text: str,
                               detail: str = '') -> bool:
        self.testing_dialogs.append({'kind': kind, 'title': title,
                                     'text': text, 'detail': detail})
        if self.testing_confirm_answer is None:
            return True
        return bool(self.testing_confirm_answer)

    def confirm(self, title: str, text: str, detail: str = '',
                default_no: bool = True) -> bool:
        if self.testing:
            return self._record_testing_dialog('confirm', title, text, detail)
        box = QMessageBox(self)
        box.setIcon(QMessageBox.Question)
        box.setWindowTitle(title)
        box.setText(text)
        if detail:
            box.setDetailedText(detail)
        box.setStandardButtons(QMessageBox.Yes | QMessageBox.No)
        box.setDefaultButton(QMessageBox.No if default_no else QMessageBox.Yes)
        return box.exec_() == QMessageBox.Yes

    def confirm_guard(self, title: str, text: str, detail: str = '',
                      yes_label: str = 'Continue anyway') -> bool:
        """Blocking warning dialog whose default button is the safe "Cancel".

        Used when the theoretical space budget says the operation may not fit:
        the override button is explicit and the default answer is cancel.
        """
        if self.testing:
            return self._record_testing_dialog('guard', title, text, detail)
        box = QMessageBox(self)
        box.setIcon(QMessageBox.Warning)
        box.setWindowTitle(title)
        box.setText(text)
        if detail:
            box.setDetailedText(detail)
        continue_button = box.addButton(yes_label, QMessageBox.AcceptRole)
        cancel_button = box.addButton('Cancel', QMessageBox.RejectRole)
        box.setDefaultButton(cancel_button)
        box.setEscapeButton(cancel_button)
        box.exec_()
        return box.clickedButton() is continue_button

    def last_testing_dialog(self, kind: str | None = None):
        for dialog in reversed(self.testing_dialogs):
            if kind is None or dialog.get('kind') == kind:
                return dialog
        return None

    # -- tab activation ---------------------------------------------------
    def _on_tab_changed(self, index: int) -> None:
        widget = self.tabs.widget(index)
        handler = getattr(widget, 'on_activated', None)
        if callable(handler):
            handler()

    # -- closing ----------------------------------------------------------
    def closeEvent(self, event) -> None:  # noqa: N802 - Qt override
        self._closing = True
        if not self.testing:
            if self.has_running_streams():
                if not self.confirm('A command is still running',
                                    'Close anyway and stop the running command?'):
                    event.ignore()
                    return
            if self._dirty:
                choice = QMessageBox.question(
                    self, 'Unsaved settings',
                    'Save your changes to %s before closing?' % self.config_path,
                    QMessageBox.Save | QMessageBox.Discard | QMessageBox.Cancel,
                    QMessageBox.Save)
                if choice == QMessageBox.Cancel:
                    event.ignore()
                    return
                if choice == QMessageBox.Save and not self.save_settings(quiet=True):
                    event.ignore()
                    return
        self.stop_all_streams()
        for call in list(self._calls):
            if call.isRunning():
                call.wait(3000)
        event.accept()

    # -- self-test --------------------------------------------------------
    def self_check(self) -> list[str]:
        problems: list[str] = []
        if self.tabs.count() != len(TAB_TITLES):
            problems.append('expected %d tabs, found %d'
                            % (len(TAB_TITLES), self.tabs.count()))
        actual_titles = tuple(self.tabs.tabText(index)
                              for index in range(self.tabs.count()))
        if actual_titles != TAB_TITLES:
            problems.append('tab titles are %r' % (actual_titles,))
        state = self._gather_state()
        missing_keys = [key for key in config.MANAGED_KEYS if key not in state]
        if missing_keys:
            problems.append('managed state is missing: %s' % ', '.join(missing_keys))
        if not state.get('M2TW_BRANCHES'):
            problems.append('no build branches are selected')
        if self.build_tab.config_value() not in CONFIG_OPTIONS:
            problems.append('invalid build config: %r' % self.build_tab.config_value())
        if self.build_tab.target_value() not in ('rex', 'm2ex', 'all'):
            problems.append('invalid build target: %r' % self.build_tab.target_value())
        for key in config.MANAGED_KEYS:
            if '\n' in str(state.get(key, '')):
                problems.append('managed value contains a newline: %s' % key)
        if not hasattr(self.build_tab, 'space_status_label'):
            problems.append('Build tab space panel is missing')
        if not hasattr(self.deps_tab, 'space_label'):
            problems.append('Dependencies tab space summary is missing')
        # v0.0017: the Games tab must expose the per-branch install folder table
        # with one row for every selected build branch.
        branch_table = getattr(self.games_tab, 'branch_table', None)
        if branch_table is None:
            problems.append('Games tab per-branch install table is missing')
        else:
            if branch_table.columnCount() != len(BRANCH_TABLE_HEADERS):
                problems.append('per-branch install table has %d column(s)'
                                % branch_table.columnCount())
            missing_rows = [branch for branch in self.build_tab.selected_branches()
                            if branch not in self.games_tab.branch_names()]
            if missing_rows:
                problems.append('per-branch install rows are missing: %s'
                                % ', '.join(missing_rows))
        # v0.0022: the Headless Tests tab must exist with its widgets and show
        # the nine headless managed settings in the gathered state.
        game_tests_tab = getattr(self, 'game_tests_tab', None)
        if game_tests_tab is None:
            problems.append('Headless Tests tab is missing')
        else:
            if game_tests_tab not in self.tab_widgets:
                problems.append('Headless Tests tab is not in the tab list')
            required_widgets = ('enabled_check', 'game_checks', 'case_checks',
                                'campaign_edit', 'battle_edit', 'mod_edit',
                                'timeout_spin', 'out_root_edit', 'display_edit',
                                'install_dirs_label', 'status_label')
            missing_widgets = [name for name in required_widgets
                               if not hasattr(game_tests_tab, name)]
            if missing_widgets:
                problems.append('Headless Tests tab widgets are missing: %s'
                                % ', '.join(missing_widgets))
            else:
                if tuple(game_tests_tab.game_checks) != config.TEST_GAMES:
                    problems.append('Headless Tests game checkboxes are %r'
                                    % (tuple(game_tests_tab.game_checks),))
                if tuple(game_tests_tab.case_checks) != config.TEST_CASES:
                    problems.append('Headless Tests case checkboxes are %r'
                                    % (tuple(game_tests_tab.case_checks),))
                if game_tests_tab.timeout_spin.minimum() != 0 \
                        or game_tests_tab.timeout_spin.maximum() != 3600:
                    problems.append('Headless Tests timeout range is unexpected')
                if 'installed' not in game_tests_tab.install_dirs_label.text().lower():
                    problems.append('Headless Tests install-target note is missing')
        # v0.0027: the Branches tab must exist with its widgets and expose the
        # local branch repository setting in the gathered state.
        branches_tab = getattr(self, 'branches_tab', None)
        if branches_tab is None:
            problems.append('Branches tab is missing')
        else:
            if branches_tab not in self.tab_widgets:
                problems.append('Branches tab is not in the tab list')
            elif self.tab_widgets.index(branches_tab) != 1:
                problems.append('Branches tab should immediately follow Build')
            required_branch_widgets = (
                'branch_repo_edit', 'refresh_button', 'local_table',
                'remote_list', 'name_edit', 'base_combo',
                'create_source_list', 'create_button', 'push_new_check',
                'push_button', 'remote_target_combo', 'remote_source_list',
                'remote_merge_button', 'details_label',
                'edit_local_button', 'edit_remote_button',
                'target_combo', 'source_list', 'merge_button', 'log',
                'status_label', 'source_repo_label', 'branch_repo_label',
                'note_label')
            missing_branch_widgets = [name for name in required_branch_widgets
                                      if not hasattr(branches_tab, name)]
            if missing_branch_widgets:
                problems.append('Branches tab widgets are missing: %s'
                                % ', '.join(missing_branch_widgets))
            if 'M2TW_BRANCH_REPO' not in state:
                problems.append('M2TW_BRANCH_REPO is missing from managed state')
        # v0.0016: GitHub sign-in is in-window only (no terminal launch path).
        github_tab = getattr(self, 'github_tab', None)
        if github_tab is not None:
            if not hasattr(github_tab, 'signin_button'):
                problems.append('GitHub tab sign-in button is missing')
            elif 'Sign in to GitHub' not in github_tab.signin_button.text():
                problems.append('GitHub sign-in button text is unexpected: %r'
                                % github_tab.signin_button.text())
            if not hasattr(github_tab, 'client_id_label'):
                problems.append('GitHub tab browser-sign-in state is missing')
        # v0.0015: the tool version must be visible in the version surfaces.
        if not hasattr(self, 'github_tab'):
            problems.append('GitHub tab is missing')
        elif self.tool_version and self.tool_version != paths.UNKNOWN_TOOL_VERSION:
            if self.tool_version not in self.windowTitle():
                problems.append('window title does not show the tool version')
            if not hasattr(self.about_tab, 'tool_version_label') \
                    or self.tool_version not in self.about_tab.tool_version_label.text():
                problems.append('About tab does not show the tool version')
            if not hasattr(self.github_tab, 'header_label') \
                    or self.tool_version not in self.github_tab.header_label.text():
                problems.append('GitHub tab header does not show the tool version')
        return problems


# ---------------------------------------------------------------------------
# Tab 1: Build
# ---------------------------------------------------------------------------
class BuildTab(QWidget):
    def __init__(self, win: MainWindow):
        super().__init__()
        self.win = win
        self._runner: runner.StreamingRunner | None = None
        self._rebuilding = False
        self._space_plan: space.SpacePlan | None = None
        self._space_loading = False
        self._space_loaded_once = False
        self._space_dirty = False
        self._last_was_dry_run = False
        # v0.0027: branch names known to exist in the local branch repository
        # (from ``launcher --branch-list --json``); used for tooltips and to
        # keep local branches visible when the git ls-remote fallback runs.
        self._local_branches: set[str] = set()
        self._space_timer = QTimer(self)
        self._space_timer.setSingleShot(True)
        self._space_timer.setInterval(600)
        self._space_timer.timeout.connect(self.refresh_space_plan)

        layout = QVBoxLayout(self)
        splitter = QSplitter(Qt.Horizontal)

        left = QWidget()
        left_layout = QVBoxLayout(left)
        left_layout.setContentsMargins(0, 0, 0, 0)

        # The upper half scrolls if the window is short; the action buttons stay
        # pinned at the bottom so Build/Dry run/Stop are always reachable.
        left_content = QWidget()
        content_layout = QVBoxLayout(left_content)
        content_layout.setContentsMargins(0, 0, 0, 0)

        branches_box = QGroupBox('Branches to fetch and build')
        branches_layout = QVBoxLayout(branches_box)
        source_row = QHBoxLayout()
        source_row.addWidget(_label('Source repository'))
        self.repo_edit = QLineEdit()
        self.repo_edit.setPlaceholderText(
            'https://github.com/<owner>/<game-repo>.git or git@github.com:<owner>/<game-repo>.git')
        self.repo_edit.setToolTip(
            'M2TW_REPO_URL: the private game source repository that the launcher '
            'fetches. Use any repository whose branch has the dual-game layout '
            '(romans.sln + medieval2.sln).')
        self.repo_edit.textChanged.connect(self._source_repo_changed)
        source_row.addWidget(self.repo_edit, 1)
        self.repo_default_button = _button(
            'Default', self._set_default_repo,
            'Reset the source repository to the upstream default')
        source_row.addWidget(self.repo_default_button)
        branches_layout.addLayout(source_row)
        self.branch_list = QListWidget()
        self.branch_list.setMinimumHeight(90)
        self.branch_list.setToolTip('Checked branches are built by the launcher. '
                                    'M2TW_BRANCHES')
        self.branch_list.itemChanged.connect(self._on_branch_changed)
        branches_layout.addWidget(self.branch_list, 1)
        refresh_row = QHBoxLayout()
        self.refresh_button = _button('Refresh from remote', self.refresh_remote,
                                      'git ls-remote --heads <repo url>')
        self.refresh_button.setToolTip('List branches from the remote repository '
                                       '(git ls-remote --heads)')
        self.remote_status = _muted('')
        refresh_row.addWidget(self.refresh_button)
        refresh_row.addWidget(self.remote_status, 1)
        branches_layout.addLayout(refresh_row)
        content_layout.addWidget(branches_box, 1)

        options_box = QGroupBox('Build options')
        options_outer = QVBoxLayout(options_box)
        options_form = QFormLayout()
        self.config_combo = _combo(CONFIG_OPTIONS,
                                   tooltip='M2TW_CONFIG (MSBuild configuration)')
        self.config_combo.setToolTip(
            'M2TW_CONFIG: Fast, Debug, Release, Bench or Retail. '
            'Fast/Bench use the native zip packager.')
        self.config_combo.currentIndexChanged.connect(self._changed)
        self.target_combo = _combo(TARGET_OPTIONS,
                                   tooltip='M2TW_TARGET (what to build)')
        self.target_combo.currentIndexChanged.connect(self._changed)
        options_form.addRow('Configuration', self.config_combo)
        options_form.addRow('Target', self.target_combo)
        options_outer.addLayout(options_form)
        self.config_note = _muted(
            'Fast and Bench are development configurations: upstream build.py '
            'cannot select them, so the pipeline uses the tool\'s native zip '
            'packager and publishes <GAME>-<Config>.zip. Debug/Release/Retail '
            'keep the upstream build.py packaging.')
        options_outer.addWidget(self.config_note)
        self.force_check = QCheckBox('Force rebuild if already published')
        self.force_check.setToolTip('M2TW_FORCE / launcher --force')
        self.force_check.stateChanged.connect(self._changed)
        options_outer.addWidget(self.force_check)
        content_layout.addWidget(options_box)

        space_box = QGroupBox('Space budget (theoretical estimate)')
        space_layout = QVBoxLayout(space_box)
        self.space_status_label = QLabel('Space plan not checked yet.')
        self.space_status_label.setWordWrap(True)
        self.space_host_label = _muted('')
        self.space_guest_label = _muted('')
        space_buttons = QHBoxLayout()
        self.space_refresh_button = _button(
            'Refresh space estimate', self.refresh_space_plan,
            'launcher/m2tw-latest-build --space-plan --json')
        space_buttons.addWidget(self.space_refresh_button)
        space_buttons.addStretch(1)
        space_layout.addWidget(self.space_status_label)
        space_layout.addWidget(self.space_host_label)
        space_layout.addWidget(self.space_guest_label)
        space_layout.addLayout(space_buttons)
        content_layout.addWidget(space_box)

        # A Minimum vertical policy keeps the wrapped labels readable: the
        # scroll area (not the labels) gives way when the window is short.
        for box in (branches_box, options_box, space_box):
            box.setSizePolicy(QSizePolicy.Preferred, QSizePolicy.Minimum)

        left_scroll = QScrollArea()
        left_scroll.setWidgetResizable(True)
        left_scroll.setFrameShape(QFrame.NoFrame)
        left_scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        left_scroll.setWidget(left_content)
        left_layout.addWidget(left_scroll, 1)

        buttons_row = QHBoxLayout()
        self.build_button = _button('Build', self.start_build,
                                    'Run the launcher for the checked branches')
        self.build_button.setStyleSheet('font-weight: bold;')
        self.dry_run_button = _button('Dry run', self.start_dry_run,
                                      'Fetch/validate only; do not build')
        self.stop_button = _button('Stop', self.stop_build,
                                   'Stop the running launcher/build')
        self.stop_button.setEnabled(False)
        buttons_row.addWidget(self.build_button)
        buttons_row.addWidget(self.dry_run_button)
        buttons_row.addWidget(self.stop_button)
        buttons_row.addStretch(1)
        left_layout.addLayout(buttons_row)
        self.run_status = _muted('Idle.')
        left_layout.addWidget(self.run_status)
        left.setMinimumWidth(400)
        splitter.addWidget(left)

        log_box = QGroupBox('Build log')
        log_layout = QVBoxLayout(log_box)
        self.log = LogPane()
        log_layout.addWidget(self.log, 1)
        log_buttons = QHBoxLayout()
        log_buttons.addStretch(1)
        clear_button = _button('Clear log', self.log.clear)
        log_buttons.addWidget(clear_button)
        log_layout.addLayout(log_buttons)
        splitter.addWidget(log_box)
        splitter.setStretchFactor(0, 0)
        splitter.setStretchFactor(1, 1)
        splitter.setSizes([430, 660])
        layout.addWidget(splitter)

    # -- state ------------------------------------------------------------
    def load(self, cfg: config.EnvConfig) -> None:
        branches = config.split_branches(cfg.value('M2TW_BRANCHES'))
        if not branches:
            single = cfg.value('M2TW_BRANCH').strip()
            branches = [single] if single else ['2022']
        checked = set(branches)
        self._local_branches = set()
        self._rebuild_branch_list(branches, checked)
        repo_url = cfg.value('M2TW_REPO_URL').strip() or paths.repo_url(cfg.values)
        self.repo_edit.blockSignals(True)
        try:
            self.repo_edit.setText(repo_url)
        finally:
            self.repo_edit.blockSignals(False)
        index = self.config_combo.findData(cfg.resolved('M2TW_CONFIG'))
        if index < 0:
            index = self.config_combo.findData('Release')
        self.config_combo.setCurrentIndex(index)
        index = self.target_combo.findData(cfg.resolved('M2TW_TARGET'))
        if index < 0:
            index = self.target_combo.findData('all')
        self.target_combo.setCurrentIndex(index)
        self.force_check.setChecked(cfg.get_bool('M2TW_FORCE'))

    def selected_branches(self) -> list[str]:
        branches: list[str] = []
        for row in range(self.branch_list.count()):
            item = self.branch_list.item(row)
            if item.checkState() == Qt.Checked:
                name = item.data(Qt.UserRole) or item.text()
                if name not in branches:
                    branches.append(name)
        return branches

    def config_value(self) -> str:
        return str(self.config_combo.currentData() or 'Release')

    def target_value(self) -> str:
        return str(self.target_combo.currentData() or 'all')

    def force_checked(self) -> bool:
        return self.force_check.isChecked()

    def repo_value(self) -> str:
        return self.repo_edit.text().strip()

    def _source_repo_changed(self, *_args) -> None:
        if self.win._loading:
            return
        self.win.mark_dirty()
        self.remote_status.setText(
            'source repository changed — use "Refresh from remote" to list its branches')

    def _set_default_repo(self) -> None:
        self.repo_edit.setText(paths.repo_url({}))

    def _rebuild_branch_list(self, names, checked, local_names=()) -> None:
        """Rebuild the branch list; item text stays the exact branch name.

        *local_names* (v0.0027) are branches found in the local branch
        repository: they get :data:`LOCAL_BRANCH_TOOLTIP` so the user can tell
        them apart from same-named remote branches.
        """
        local = set(local_names or ())
        previous = self._rebuilding
        self._rebuilding = True
        try:
            self.branch_list.clear()
            for name in names:
                item = QListWidgetItem(name)
                item.setFlags(item.flags() | Qt.ItemIsUserCheckable)
                item.setCheckState(Qt.Checked if name in checked else Qt.Unchecked)
                item.setData(Qt.UserRole, name)
                item.setToolTip(LOCAL_BRANCH_TOOLTIP if name in local
                                else REMOTE_BRANCH_TOOLTIP)
                self.branch_list.addItem(item)
        finally:
            self._rebuilding = previous

    def add_branch_selection(self, name: str, checked: bool = True) -> bool:
        """Add *name* to the branch list (v0.0027); return True when new.

        Called by the Branches tab after a successful ``--create-branch`` so
        the new local branch can be built immediately: the item is checked by
        default and marked as a local branch.
        """
        name = str(name or '').strip()
        if not name:
            return False
        self._local_branches.add(name)
        previous = self._rebuilding
        self._rebuilding = True
        try:
            for row in range(self.branch_list.count()):
                item = self.branch_list.item(row)
                if (item.data(Qt.UserRole) or item.text()) != name:
                    continue
                item.setToolTip(LOCAL_BRANCH_TOOLTIP)
                if checked and item.checkState() != Qt.Checked:
                    item.setCheckState(Qt.Checked)
                    self.win.mark_dirty()
                    self._schedule_space_refresh()
                self.win.sync_games_branches()
                return False
            item = QListWidgetItem(name)
            item.setFlags(item.flags() | Qt.ItemIsUserCheckable)
            item.setCheckState(Qt.Checked if checked else Qt.Unchecked)
            item.setData(Qt.UserRole, name)
            item.setToolTip(LOCAL_BRANCH_TOOLTIP)
            self.branch_list.addItem(item)
        finally:
            self._rebuilding = previous
        self.win.mark_dirty()
        self._schedule_space_refresh()
        self.win.sync_games_branches()
        return True

    # -- slots ------------------------------------------------------------
    def _changed(self, *_args) -> None:
        self.win.mark_dirty()
        self._schedule_space_refresh()

    def _on_branch_changed(self, item) -> None:
        if not self._rebuilding:
            self.win.mark_dirty()
            self._schedule_space_refresh()
            # v0.0017: keep the per-branch install rows in sync with the
            # checked branches (never loses already configured folders).
            self.win.sync_games_branches()

    # -- space budget panel ----------------------------------------------
    def on_activated(self) -> None:
        if not self._space_loaded_once and not self._space_loading:
            self.refresh_space_plan()

    def _schedule_space_refresh(self, *_args) -> None:
        if self.win._loading:
            return
        self._space_timer.start()

    def _set_space_status_style(self, colour: str) -> None:
        self.space_status_label.setStyleSheet('color: %s;' % colour)

    def refresh_space_plan(self) -> None:
        if self._space_loading:
            self._space_dirty = True
            return
        branches = self.selected_branches()
        if not branches:
            self._apply_space_unavailable(
                'select at least one branch to estimate the space budget.')
            return
        bridge = space.SpacePlanBridge(self.win.tools['launcher'])
        if not bridge.available:
            self._apply_space_unavailable(
                'launcher/m2tw-latest-build not found (%s); build continues '
                'without the pre-check.' % bridge.script)
            return
        self._space_loading = True
        self._space_dirty = False
        self.space_refresh_button.setEnabled(False)
        self.space_status_label.setText('Checking the space budget...')
        self._set_space_status_style('#666666')
        self.win.fetch_space_plan(self._on_space_plan, timeout=300.0)

    def _on_space_plan(self, plan, error: str) -> None:
        self._space_loading = False
        self._space_loaded_once = True
        self.space_refresh_button.setEnabled(True)
        if plan is None:
            self._apply_space_unavailable(
                error or 'space plan not available yet (launcher has no '
                         '--space-plan command); build continues without the '
                         'pre-check.')
        else:
            self._apply_space_plan(plan)
        if self._space_dirty:
            self._space_dirty = False
            self._space_timer.start()

    def _apply_space_plan(self, plan: space.SpacePlan) -> None:
        self._space_plan = plan
        title = plan.detail_text()
        if plan.has_host_numbers:
            available = plan.host_available_bytes
            free_after = plan.host_free_after_bytes
            self.space_host_label.setText(
                'Host: need ~%s · free ~%s · after build ~%s'
                % (paths.format_bytes(plan.required_host_bytes),
                   paths.format_bytes(available) if available is not None
                   else 'unknown',
                   paths.format_bytes(max(0, free_after))
                   if free_after is not None else 'unknown'))
        else:
            self.space_host_label.setText(
                'Host: no space numbers reported by the launcher.')
        if plan.guest is not None:
            guest = plan.guest
            text = ('Guest build: ~%s'
                    % paths.format_bytes(guest.estimated_required_bytes))
            if guest.available_bytes is not None:
                text += ' · free ~%s' % paths.format_bytes(guest.available_bytes)
                if guest.ok is not None:
                    text += ' (%s)' % ('ok' if guest.ok else 'INSUFFICIENT')
            elif guest.note:
                text += ' (not checked)'
            self.space_guest_label.setText(text)
        else:
            self.space_guest_label.setText('Guest build: not reported.')
        self.space_status_label.setToolTip(title)
        self.space_host_label.setToolTip(title)
        self.space_guest_label.setToolTip(title)
        if plan.ok:
            self.space_status_label.setText(
                'SPACE OK — enough free space (theoretical estimate).')
            self._set_space_status_style('#2e6b2e')
        else:
            self.space_status_label.setText(
                'WARNING: not enough free space — shortfall ~%s.'
                % paths.format_bytes(plan.host_shortfall_bytes))
            self._set_space_status_style('#a03000')
        self.space_refresh_button.setEnabled(True)

    def _apply_space_unavailable(self, message: str) -> None:
        self._space_plan = None
        self._space_loaded_once = True
        short = message.splitlines()[0] if message else 'not available'
        self.space_status_label.setText('Space plan not available: %s' % short)
        self.space_host_label.setText('')
        self.space_guest_label.setText('')
        self.space_guest_label.setToolTip('')
        self.space_status_label.setToolTip(message)
        self._set_space_status_style('#666666')
        self.space_refresh_button.setEnabled(True)

    def is_running(self) -> bool:
        return self._runner is not None and self._runner.is_running()

    def _set_running(self, running: bool) -> None:
        self.build_button.setEnabled(not running)
        self.dry_run_button.setEnabled(not running)
        self.stop_button.setEnabled(running)
        if running:
            self.run_status.setText('Running — press Stop to cancel.')
        else:
            self.run_status.setText('Idle.')

    def append_log(self, text: str) -> None:
        self.log.append(text)

    def log_line(self, text: str = '') -> None:
        self.log.line(text)

    def refresh_remote(self) -> None:
        """Refresh the buildable branches.

        v0.0027: the launcher's ``--branch-list --json`` lists both the local
        branch repository and the remote branches.  ``git ls-remote --heads``
        is only a fallback (launcher missing or it does not support the
        option), so an older launcher still works.
        """
        url = self.repo_value() or paths.repo_url(self.win.cfg.values)
        launcher = self.win.tools['launcher']
        argv = paths.script_argv(launcher)
        if argv is not None:
            # The launcher sources M2TW_CONFIG_FILE after its own environment,
            # so save the edited M2TW_REPO_URL / M2TW_BRANCH_REPO before the
            # --branch-list call for it to see the same values we pass.
            if not self.win.save_settings(quiet=True):
                self.remote_status.setText(
                    'refresh failed — could not save the settings file')
                return
        self.refresh_button.setEnabled(False)
        if argv is not None:
            args = list(argv) + ['--branch-list', '--json']
            self.remote_status.setText('querying local + remote branches ...')
            self.log_line('[gui] %s' % runner.describe_argv(args))
            self.win.start_capture(args, self.win.launch_env(),
                                   self._on_branch_list_result, timeout=90.0)
            return
        self.log_line('[gui] build launcher not available yet: %s; listing '
                      'remote branches with git ls-remote only.' % launcher)
        self._refresh_remote_via_git(url)

    def _refresh_remote_via_git(self, url: str) -> None:
        self.refresh_button.setEnabled(False)
        self.remote_status.setText('querying remote ...')
        self.log_line('[gui] git ls-remote --heads %s' % url)
        self.win.start_capture(['git', 'ls-remote', '--heads', url],
                               {}, self._on_remote_result, timeout=90.0)

    def _on_branch_list_result(self, result: runner.CommandResult) -> None:
        """Handle ``launcher --branch-list --json`` for the Build tab."""
        if result.ok:
            payload, _error = _parse_json(result.stdout)
            if isinstance(payload, dict) and ('local' in payload
                                              or 'remote' in payload):
                if result.stderr.strip():
                    for line in result.stderr.strip().splitlines():
                        self.log_line('[gui] launcher warning: ' + line)
                self._apply_branch_list(payload)
                return
            self.log_line('[gui] launcher --branch-list --json returned no '
                          'usable JSON; falling back to git ls-remote --heads.')
        else:
            self.log_line('[gui] launcher --branch-list failed (%s); falling '
                          'back to git ls-remote --heads.' % result.describe())
            tail = result.tail(lines=3)
            if tail:
                for line in tail.splitlines():
                    self.log_line('  ' + line)
        url = self.repo_value() or paths.repo_url(self.win.cfg.values)
        self._refresh_remote_via_git(url)

    def _apply_branch_list(self, payload: dict) -> None:
        """Populate the Build tab from a ``--branch-list --json`` payload."""
        local_names = _branch_names(payload.get('local'))
        remote_names = _branch_names(payload.get('remote'))
        remote_error = str(payload.get('remote_error') or '').strip()
        # The launcher's local inventory is authoritative: replace it (known
        # local names only survive the git ls-remote fallback).
        self._local_branches = set(local_names)
        checked = set(self.selected_branches())
        merged = sorted(set(local_names) | set(remote_names))
        for extra in sorted(self._local_branches | checked):
            if extra not in merged:
                merged.append(extra)
        if not merged:
            self.refresh_button.setEnabled(True)
            self.remote_status.setText(
                'remote unavailable — %s' % remote_error if remote_error
                else 'no branches found (local or remote)')
            self.log_line('[gui] no branches found in the local branch '
                          'repository or on the remote%s'
                          % ((' (remote error: %s)' % remote_error)
                             if remote_error else ''))
            return
        default_checked = checked or set(local_names[:1] or remote_names[:1])
        self._rebuild_branch_list(merged, default_checked,
                                  local_names=self._local_branches)
        self.win.sync_games_branches()
        self.refresh_button.setEnabled(True)
        status = ('%d local, %d remote; %d checked'
                  % (len(local_names), len(remote_names),
                     len(self.selected_branches())))
        if remote_error:
            status = 'remote unavailable (%s) — %s' % (remote_error, status)
            self.log_line('[gui] remote branches unavailable: %s' % remote_error)
        self.remote_status.setText(status)
        self.remote_status.setToolTip(remote_error)
        self.log_line('[gui] branches: local [%s]; remote [%s]'
                      % (', '.join(sorted(local_names)) or 'none',
                         ', '.join(sorted(remote_names)) or 'none'))

    def _on_remote_result(self, result: runner.CommandResult) -> None:
        self.refresh_button.setEnabled(True)
        if not result.ok:
            self.remote_status.setText('remote refresh failed — see log')
            self.log_line('[gui] remote refresh failed: %s' % result.describe())
            tail = result.tail(lines=4)
            if tail:
                for line in tail.splitlines():
                    self.log_line('  ' + line)
            return
        names: list[str] = []
        for line in result.stdout.splitlines():
            parts = line.split()
            if len(parts) < 2:
                continue
            ref = parts[1]
            if ref.startswith('refs/heads/'):
                name = ref[len('refs/heads/'):]
                if name and name not in names:
                    names.append(name)
        checked = set(self.selected_branches())
        merged = sorted(names)
        for extra in sorted(self._local_branches | checked):
            if extra not in merged:
                merged.append(extra)
        if not merged:
            self.remote_status.setText('remote returned no branches')
            self.log_line('[gui] no refs/heads/* found in git ls-remote output')
            return
        self._rebuild_branch_list(merged, checked or set(names[:1]),
                                  local_names=self._local_branches)
        self.win.sync_games_branches()
        self.remote_status.setText('%d branch(es) on remote; %d checked'
                                   % (len(names), len(self.selected_branches())))
        self.log_line('[gui] remote branches: %s'
                      % (', '.join(names) or 'none'))

    def stop_build(self) -> None:
        if self._runner is not None and self._runner.is_running():
            self.log_line('[gui] stop requested; terminating the build command...')
            self._runner.stop()
        else:
            self.log_line('[gui] nothing is running.')

    def start_build(self) -> None:
        self._start(dry_run=False)

    def start_dry_run(self) -> None:
        self._start(dry_run=True)

    def _start(self, dry_run: bool) -> None:
        branches = self.selected_branches()
        if not branches:
            self.win.warn('No branches selected',
                          'Check at least one branch to build, or use '
                          '"Refresh from remote".')
            return
        if not self.win.save_settings(quiet=True):
            return
        launcher = self.win.tools['launcher']
        if paths.script_argv(launcher) is None:
            self.log_line('[gui] build launcher not available yet: %s' % launcher)
            self.run_status.setText('Build launcher not available yet.')
            self.win.info('Build launcher not available yet',
                          'The launcher is not present at:\n%s\n\n'
                          'It is part of the launcher workstream (v0.0002).' % launcher)
            return
        if dry_run:
            # The launcher's own dry-run prints the space plan, no guard needed.
            self._launch(dry_run=True, branches=branches)
            return
        self._check_space_then_build(branches)

    def _check_space_then_build(self, branches) -> None:
        """Fetch a fresh space plan, warn if insufficient, then start the build."""
        bridge = space.SpacePlanBridge(self.win.tools['launcher'])
        if not bridge.available:
            self.log_line('[gui] space plan not available yet; starting the '
                          'build without the pre-check.')
            self._launch(dry_run=False, branches=branches)
            return
        self.log_line('[gui] checking the theoretical space budget before '
                      'starting the build...')
        self.run_status.setText('Checking the space budget...')
        self._set_checking_space(True)
        self.win.fetch_space_plan(self._on_guard_space_plan, timeout=300.0)

    def _on_guard_space_plan(self, plan, error: str) -> None:
        self._set_checking_space(False)
        branches = self.selected_branches()
        if not branches:
            self.run_status.setText('No branches selected.')
            return
        if plan is None:
            self.log_line('[gui] space plan unavailable (%s); starting the '
                          'build without the pre-check.' % (error or 'unknown'))
            self._launch(dry_run=False, branches=branches)
            return
        self._apply_space_plan(plan)
        if plan.ok:
            self.log_line('[gui] space budget ok: %s' % plan.summary_line())
            self._launch(dry_run=False, branches=branches)
            return
        self.log_line('[gui] WARNING: space budget insufficient: %s'
                      % plan.summary_line())
        proceed = self.win.confirm_guard(
            'Not enough free space?',
            'The theoretical space budget says this build may not fit.\n\n'
            + plan.guard_text(),
            detail=plan.detail_text(),
            yes_label='Build anyway')
        if not proceed:
            self.log_line('[gui] build cancelled because of the space budget '
                          '(nothing was started).')
            self.run_status.setText('Build cancelled: not enough free space.')
            self.win.statusBar().showMessage(
                'Build cancelled: not enough free space.', 8000)
            return
        self.log_line('[gui] building anyway: the launcher space check is '
                      'overridden (M2TW_SPACE_CHECK=0).')
        self._launch(dry_run=False, branches=branches,
                     extra_env={'M2TW_SPACE_CHECK': '0'})

    def _set_checking_space(self, checking: bool) -> None:
        self.build_button.setEnabled(not checking)
        self.dry_run_button.setEnabled(not checking)
        self.stop_button.setEnabled(False)
        self.space_refresh_button.setEnabled(not checking)
        if not checking and self.run_status.text() == 'Checking the space budget...':
            self.run_status.setText('Idle.')

    def _launch(self, dry_run: bool, branches=None, extra_env=None) -> None:
        launcher = self.win.tools['launcher']
        argv = paths.script_argv(launcher)
        if argv is None:
            self.log_line('[gui] build launcher not available yet: %s' % launcher)
            self.run_status.setText('Build launcher not available yet.')
            return
        branches = list(branches or self.selected_branches())
        if not branches:
            self.win.warn('No branches selected', 'Check at least one branch.')
            return
        args = list(argv) + ['--no-wait']
        if len(branches) == 1:
            args.extend(['--branch', branches[0]])
        else:
            args.extend(['--branches', ','.join(branches)])
        if dry_run:
            args.append('--dry-run')
        if self.force_checked():
            args.append('--force')
        env_overrides = {
            'M2TW_BRANCHES': ','.join(branches),
            'M2TW_FORCE': '1' if self.force_checked() else '0',
        }
        env_overrides.update(extra_env or {})
        env = self.win.launch_env(env_overrides)
        self.log_line('')
        self.log_line('=' * 78)
        self.log_line('[gui] %s %s' % ('dry run:' if dry_run else 'build:',
                                       runner.describe_argv(args)))
        if self.config_value() in ('Fast', 'Bench'):
            self.log_line('[gui] note: %s uses the tool\'s native zip packager '
                          '(upstream build.py cannot select it); packages are '
                          '<GAME>-%s.zip.'
                          % (self.config_value(), self.config_value()))
        self.log_line('=' * 78)
        self._set_running(True)
        self._last_was_dry_run = dry_run
        self._runner = self.win.start_stream(
            args, env, self.append_log, self._on_finished, self._on_failed)

    def _on_failed(self, message: str) -> None:
        self.log_line('[gui] warning: %s' % message)

    def _on_finished(self, exit_code: int) -> None:
        self._runner = None
        self._set_running(False)
        self.log_line('')
        if exit_code == 0:
            self.log_line('[gui] finished successfully (exit 0).')
            self.run_status.setText('Finished successfully.')
            self.win.statusBar().showMessage('Build command finished successfully.', 6000)
        else:
            self.log_line('[gui] finished with exit code %d.' % exit_code)
            self.run_status.setText('Finished with exit code %d.' % exit_code)
            self.win.statusBar().showMessage(
                'Build command failed (exit %d) — see the build log.' % exit_code, 8000)
        self.win.storage_tab.refresh()
        self._schedule_space_refresh()


# ---------------------------------------------------------------------------
# Branch description dialog (v0.0030 — local-only note editing)
# ---------------------------------------------------------------------------
class BranchDescriptionDialog(QDialog):
    """Small dialog to edit a branch note (local-only config write, v0.0030).

    The prefilled text is the current manual ``note`` (raw local note from
    ``--branch-list --json``); saving an empty/whitespace-only text clears the
    note.  The dialog only collects text — the Branches tab submits it to the
    launcher (``--set-branch-description`` / ``--set-remote-branch-description``)
    and refreshes.  In testing/self-test mode the tab returns the dialog without
    ``exec_()`` so no modal opens offscreen.
    """

    def __init__(self, parent=None, kind: str = 'local', name: str = '',
                 initial_text: str = ''):
        super().__init__(parent)
        self.kind = 'remote' if kind == 'remote' else 'local'
        self.name = str(name or '')
        self.initial_text = str(initial_text or '')
        label = 'local' if self.kind == 'local' else 'remote'
        self.setWindowTitle('Edit %s description' % label)
        self.setMinimumWidth(460)
        layout = QVBoxLayout(self)
        if self.kind == 'local':
            intro = ("Local note for local branch '%s'.\n"
                     'Stored in the branch repository config (launcher '
                     '--set-branch-description NAME TEXT); it takes precedence '
                     'over the description file and the commit subject. This '
                     'is a local-only write — nothing is pushed to the remote.\n'
                     'Leave empty and save to clear the note.' % self.name)
        else:
            intro = ("Local-only note about remote branch '%s'.\n"
                     'Stored in the branch repository config (launcher '
                     '--set-remote-branch-description NAME TEXT); it never '
                     'writes to the remote and takes precedence over the PR '
                     'marker, description file, PR title and commit subject.\n'
                     'Leave empty and save to clear the note.' % self.name)
        self.intro_label = _label(intro, wrap=True)
        layout.addWidget(self.intro_label)
        self.text_edit = QPlainTextEdit()
        self.text_edit.setPlaceholderText(
            'Branch description / note (empty = clear)')
        self.text_edit.setPlainText(self.initial_text)
        self.text_edit.setMinimumHeight(120)
        layout.addWidget(self.text_edit, 1)
        layout.addWidget(_muted(
            'Saving only updates the local branch repository note for this '
            'branch; remote branches are not modified and nothing is pushed. '
            'Cancel changes nothing.'))
        row = QHBoxLayout()
        row.addStretch(1)
        self.cancel_button = _button(
            'Cancel', self.reject,
            'Close without changing the description')
        self.save_button = _button(
            'Save description', self.accept,
            'Save the note (empty clears it) and refresh')
        self.save_button.setStyleSheet('font-weight: bold;')
        row.addWidget(self.cancel_button)
        row.addWidget(self.save_button)
        layout.addLayout(row)

    def text(self) -> str:
        """The note to save (outer whitespace trimmed; '' = clear)."""
        return self.text_edit.toPlainText().strip()


# ---------------------------------------------------------------------------
# Tab 2: Branches (v0.0027 — local branch create + auto-merge)
# ---------------------------------------------------------------------------
class BranchesTab(QWidget):
    """Local branch repository info, create-local-branch and auto-merge forms.

    Thin front-end only: every action runs ``launcher/m2tw-latest-build`` with
    an argv list (never a shell), and no git branch operation is issued here.
    The launcher owns the local branch repository; the GUI edits
    ``M2TW_BRANCH_REPO`` and displays what ``--branch-list --json`` reports.
    Construction is inert (no process is started until the user presses a
    button), so the offscreen smoke/self-test can build the window safely.
    """

    branchesChanged = pyqtSignal()

    def __init__(self, win: MainWindow):
        super().__init__()
        self.win = win
        self._busy = False
        self._busy_kind = ''
        self._refresh_call = None
        self._runner: runner.StreamingRunner | None = None
        self._last_payload: dict | None = None
        self._branch_repo_shown = ''
        self._local: list[dict] = []
        self._remote: list[dict] = []
        self._remote_error = ''
        self._syncing = False
        self._pending_create = ''
        self._pending_create_base = ''
        self._pending_create_sources: list[str] = []
        self._pending_create_push = False
        self._pending_merge: dict | None = None
        self._pending_push = ''
        self._pending_remote_merge: dict | None = None
        self._pending_description: dict | None = None
        self.last_description_dialog = None
        self._details_kind = 'local'
        self._pr_error = ''
        self._pending_refresh_note = ''
        self._pending_refresh_error = ''
        self._status_summary = ''
        #: Output text of the current streamed operation (used to tell whether
        #: a create+push failure happened before or after the local branch was
        #: created; the launcher prints the documented push-failure line).
        self._run_output = ''

        layout = QVBoxLayout(self)
        splitter = QSplitter(Qt.Horizontal)

        left = QWidget()
        left_layout = QVBoxLayout(left)
        left_layout.setContentsMargins(0, 0, 0, 0)

        left_content = QWidget()
        content_layout = QVBoxLayout(left_content)
        content_layout.setContentsMargins(0, 0, 0, 0)

        info_box = QGroupBox('Local branch repository')
        info_layout = QVBoxLayout(info_box)
        self.source_repo_label = QLabel('Source repository: —')
        self.source_repo_label.setWordWrap(True)
        self.source_repo_label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        self.branch_repo_label = QLabel('Branch repository: launcher default')
        self.branch_repo_label.setWordWrap(True)
        self.branch_repo_label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        self.note_label = _label(LOCAL_ONLY_NOTE, wrap=True, bold=True)
        self.note_label.setToolTip(
            'Local create and local merge only touch the local branch '
            'repository on this machine; they never push. Remote writes '
            'happen only from the explicit, confirmed actions: pushing the '
            'selected local branch, creating + pushing a new branch, or '
            'merging remote branches into a remote branch. No force push, no '
            'tags/PRs/releases.')
        repo_row = QHBoxLayout()
        repo_row.addWidget(_label('M2TW_BRANCH_REPO'))
        self.branch_repo_edit = QLineEdit()
        self.branch_repo_edit.setPlaceholderText(
            'launcher default ($M2TW_CLONES_DIR/branch-repo)')
        self.branch_repo_edit.setToolTip(
            'M2TW_BRANCH_REPO: path of the tool-managed BARE git repository '
            'that holds the local branches. Leave empty to use the launcher '
            'default ($M2TW_CLONES_DIR/branch-repo).')
        self.branch_repo_edit.textChanged.connect(self._branch_repo_changed)
        repo_row.addWidget(self.branch_repo_edit, 1)
        info_layout.addWidget(self.source_repo_label)
        info_layout.addWidget(self.branch_repo_label)
        info_layout.addWidget(self.note_label)
        info_layout.addLayout(repo_row)
        info_layout.addWidget(_muted(
            'Leave M2TW_BRANCH_REPO empty to use the launcher default. The '
            'remote source repository is read for listing/fetching and written '
            'only by the explicit, confirmed remote actions below (fast-forward '
            'only, no force). Local branches live in the local branch '
            'repository on this machine.'))
        content_layout.addWidget(info_box)

        refresh_row = QHBoxLayout()
        self.refresh_button = _button(
            'Refresh branches', self.refresh_branches,
            'launcher/m2tw-latest-build --branch-list --json')
        self.refresh_button.setToolTip(
            'List local branches (local branch repository) and remote branches: '
            'launcher/m2tw-latest-build --branch-list --json')
        refresh_row.addWidget(self.refresh_button)
        refresh_row.addStretch(1)
        content_layout.addLayout(refresh_row)
        self.status_label = _muted(
            'Branches not loaded yet — press "Refresh branches".')
        self.status_label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        self.status_label.setWordWrap(True)
        content_layout.addWidget(self.status_label)

        local_box = QGroupBox('Local branches (in the local branch repository)')
        local_layout = QVBoxLayout(local_box)
        self.local_table = _table(LOCAL_BRANCH_HEADERS, stretch_columns=(0, 2))
        self.local_table.setMinimumHeight(110)
        self.local_table.setToolTip(
            'Select a local branch row to push it to the remote (creates the '
            'remote branch if missing; fast-forward only, no force).')
        self.local_table.itemSelectionChanged.connect(self._local_selection_changed)
        self.local_table.itemClicked.connect(self._local_item_clicked)
        local_layout.addWidget(self.local_table, 1)
        self.local_empty_label = _muted(
            'No local branches yet — create one below (or press "Refresh branches").')
        local_layout.addWidget(self.local_empty_label)
        push_row = QHBoxLayout()
        self.push_button = _button(
            'Push selected local branch to remote', self.push_selected_branch,
            'Push the selected local branch to the remote (launcher '
            '--push-branch NAME; fast-forward only, creates the remote branch '
            'if missing, no force)')
        self.push_button.setEnabled(False)
        push_row.addWidget(self.push_button)
        push_row.addStretch(1)
        local_layout.addLayout(push_row)
        local_layout.addWidget(_muted(
            'Pushing uploads the selected local branch to the remote branch of '
            'the same name: the remote branch is created if missing, otherwise '
            'it is fast-forwarded only when the local branch is ahead. No '
            'force; a diverged remote branch is refused and nothing is pushed. '
            'You will be asked to confirm the remote URL and branch first.'))
        content_layout.addWidget(local_box, 1)

        remote_box = QGroupBox('Remote branches (source repository)')
        remote_layout = QVBoxLayout(remote_box)
        self.remote_list = QListWidget()
        self.remote_list.setMinimumHeight(90)
        self.remote_list.setToolTip(
            'Branches on the source repository. They are listed and fetched as '
            'bases/sources; remote branches are written only by the explicit, '
            'confirmed remote actions below (fast-forward only, no force). '
            'Select a row to see its description, commit summary and PR info '
            'below (and to edit its local note).')
        self.remote_list.itemSelectionChanged.connect(
            self._remote_selection_changed)
        self.remote_list.itemClicked.connect(self._remote_item_clicked)
        remote_layout.addWidget(self.remote_list, 1)
        self.remote_status = _muted('')
        self.remote_status.setWordWrap(True)
        remote_layout.addWidget(self.remote_status)
        content_layout.addWidget(remote_box, 1)

        details_box = QGroupBox(
            'Branch details (description, commit summary, GitHub PR)')
        details_layout = QVBoxLayout(details_box)
        self.details_label = QLabel(
            'Select a local or remote branch to see its details.')
        self.details_label.setWordWrap(True)
        self.details_label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        self.details_label.setStyleSheet('color: #444444;')
        self.details_label.setMinimumHeight(90)
        details_layout.addWidget(self.details_label)
        details_buttons = QHBoxLayout()
        self.edit_local_button = _button(
            'Edit local description...', self.edit_local_description,
            'Edit/clear the local note for the selected local branch '
            '(launcher --set-branch-description NAME TEXT; empty clears; '
            'local-only write, nothing is pushed)')
        self.edit_remote_button = _button(
            'Edit remote description...', self.edit_remote_description,
            'Edit/clear the local-only note for the selected remote branch '
            '(launcher --set-remote-branch-description NAME TEXT; empty '
            'clears; never writes to the remote)')
        details_buttons.addWidget(self.edit_local_button)
        details_buttons.addWidget(self.edit_remote_button)
        details_buttons.addStretch(1)
        details_layout.addLayout(details_buttons)
        content_layout.addWidget(details_box)

        create_box = QGroupBox('Create local branch')
        create_layout = QVBoxLayout(create_box)
        create_form = QFormLayout()
        self.name_edit = QLineEdit()
        self.name_edit.setPlaceholderText('new-branch-name')
        self.name_edit.setToolTip(
            'Name of the new LOCAL branch (launcher --create-branch NAME)')
        self.name_edit.returnPressed.connect(self.create_branch)
        self.base_combo = _combo(
            [], tooltip='Base commit for the new branch (launcher --from BASE)')
        self.base_combo.setToolTip(
            'Base branch (launcher --from BASE). Local entries are sent as '
            'NAME; remote entries are sent as origin/NAME to force the remote '
            'branch. Defaults to 2022, or the first checked build branch.')
        create_form.addRow('New branch name', self.name_edit)
        create_form.addRow('Base branch', self.base_combo)
        create_layout.addLayout(create_form)
        create_layout.addWidget(_muted(
            'Also merge these branches into the new branch (optional; local '
            '+ remote, same entries as the merge form — leave all unticked to '
            'only create the branch):'))
        self.create_source_list = QListWidget()
        self.create_source_list.setMinimumHeight(95)
        self.create_source_list.setToolTip(
            'Optional merge sources for the new branch (launcher '
            '--create-branch NAME --from BASE --merge SOURCE ...). Local '
            'entries are sent as NAME; remote entries as origin/NAME. Leave '
            'all unticked to only create the branch. Auto-merge only: a '
            'conflict removes the new branch again and nothing is changed.')
        create_layout.addWidget(self.create_source_list, 1)
        self.push_new_check = QCheckBox(
            'Also push the new branch to the remote (create remote branch)')
        self.push_new_check.setToolTip(
            'When ticked, the new branch is pushed to the remote after the '
            'local create(+merge) succeeds, creating remote branch NAME '
            '(launcher --create-branch ... --push). Fast-forward only, no '
            'force; the remote branch NAME must not already exist. You will be '
            'asked to confirm the remote URL and new branch first. If the push '
            'fails, the local branch is kept and the remote branch is not '
            'created.')
        create_layout.addWidget(self.push_new_check)
        create_layout.addWidget(_muted(
            'Creates a local branch; nothing is pushed unless "Also push the '
            'new branch to the remote" is ticked (then the remote branch of '
            'the same name is created; fast-forward only, no force). The base '
            'defaults to 2022, or the first checked branch on the Build tab '
            'when 2022 is not available. Ticked branches are merged into the '
            'new branch in the same step (auto-merge only: a conflict or merge '
            'failure removes the new branch again and nothing is changed).'))
        create_row = QHBoxLayout()
        self.create_button = _button(
            'Create local branch', self.create_branch,
            'launcher/m2tw-latest-build --create-branch NAME --from BASE '
            '[--merge SOURCE ...] [--push]')
        create_row.addWidget(self.create_button)
        create_row.addStretch(1)
        create_layout.addLayout(create_row)
        content_layout.addWidget(create_box)

        merge_box = QGroupBox('Merge into local branch (auto-merge only)')
        merge_layout = QVBoxLayout(merge_box)
        merge_form = QFormLayout()
        self.target_combo = _combo(
            [], tooltip='Target: an existing LOCAL branch (launcher --merge-into TARGET)')
        self.target_combo.setToolTip(
            'Target of the merge: only existing local branches are listed '
            '(launcher --merge-into TARGET).')
        self.target_combo.currentIndexChanged.connect(self._target_changed)
        merge_form.addRow('Target local branch', self.target_combo)
        merge_layout.addLayout(merge_form)
        merge_layout.addWidget(_muted(
            'Sources to merge into the target (local + remote branches; the '
            'target itself is excluded):'))
        self.source_list = QListWidget()
        self.source_list.setMinimumHeight(95)
        self.source_list.setToolTip(
            'Source branches (launcher --merge SOURCE ...). Local entries are '
            'merged by name; remote entries as origin/NAME. The target is '
            'excluded.')
        merge_layout.addWidget(self.source_list, 1)
        self.merge_note = _muted(
            'Auto-merge only: a conflict (or any other merge failure) cancels '
            'the whole merge and leaves the target unchanged. All ticked '
            'sources are merged together, or none are. Nothing is pushed.')
        merge_layout.addWidget(self.merge_note)
        merge_row = QHBoxLayout()
        self.merge_button = _button(
            'Merge into target', self.merge_branches,
            'launcher/m2tw-latest-build --merge-into TARGET --merge SOURCE [...]')
        merge_row.addWidget(self.merge_button)
        merge_row.addStretch(1)
        merge_layout.addLayout(merge_row)
        content_layout.addWidget(merge_box)

        remote_merge_box = QGroupBox(
            'Merge remote branches into a remote branch (push on success)')
        remote_merge_layout = QVBoxLayout(remote_merge_box)
        remote_merge_form = QFormLayout()
        self.remote_target_combo = _combo(
            [], tooltip='Target: an existing REMOTE branch (launcher '
                        '--merge-remote TARGET)')
        self.remote_target_combo.setToolTip(
            'Target of the remote merge: remote branches only (plain names; '
            'launcher --merge-remote TARGET). The target must exist on the '
            'remote.')
        self.remote_target_combo.currentIndexChanged.connect(
            self._remote_target_changed)
        remote_merge_form.addRow('Target remote branch', self.remote_target_combo)
        remote_merge_layout.addLayout(remote_merge_form)
        remote_merge_layout.addWidget(_muted(
            'Remote source branches to merge into the remote target (remote '
            'branches only; the target itself is excluded):'))
        self.remote_source_list = QListWidget()
        self.remote_source_list.setMinimumHeight(90)
        self.remote_source_list.setToolTip(
            'Remote source branches (launcher --merge-remote TARGET --merge '
            'SOURCE ...). Can be empty or one/more; the target is excluded.')
        remote_merge_layout.addWidget(self.remote_source_list, 1)
        self.remote_merge_note = _muted(
            'Auto-merge only: a conflict (or any other merge failure) cancels '
            'the whole merge, restores the local target branch and leaves the '
            'remote branch unchanged. Only the target remote branch is pushed, '
            'and only on success. No force push; nothing else on the remote is '
            'changed. A local branch named like the target is created or '
            'fast-forwarded as part of the merge, or the merge is refused if '
            'it has unpushed commits. You will be asked to confirm the remote '
            'URL, target and sources first.')
        remote_merge_layout.addWidget(self.remote_merge_note)
        remote_merge_row = QHBoxLayout()
        self.remote_merge_button = _button(
            'Merge remote branches', self.merge_remote_branches,
            'launcher/m2tw-latest-build --merge-remote TARGET --merge '
            'SOURCE [...] (no force; remote updated only on success)')
        remote_merge_row.addWidget(self.remote_merge_button)
        remote_merge_row.addStretch(1)
        remote_merge_layout.addLayout(remote_merge_row)
        content_layout.addWidget(remote_merge_box)

        # Keep wrapped labels readable: the scroll area gives way on short
        # windows instead of squashing the boxes.
        for box in (info_box, local_box, remote_box, details_box, create_box,
                    merge_box, remote_merge_box):
            box.setSizePolicy(QSizePolicy.Preferred, QSizePolicy.Minimum)

        left_scroll = QScrollArea()
        left_scroll.setWidgetResizable(True)
        left_scroll.setFrameShape(QFrame.NoFrame)
        left_scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        left_scroll.setWidget(left_content)
        left_layout.addWidget(left_scroll, 1)
        left.setMinimumWidth(430)
        splitter.addWidget(left)

        log_box = QGroupBox('Branches log')
        log_layout = QVBoxLayout(log_box)
        self.log = LogPane()
        log_layout.addWidget(self.log, 1)
        log_buttons = QHBoxLayout()
        log_buttons.addStretch(1)
        log_buttons.addWidget(_button('Clear log', self.log.clear))
        log_layout.addLayout(log_buttons)
        splitter.addWidget(log_box)
        splitter.setStretchFactor(0, 0)
        splitter.setStretchFactor(1, 1)
        splitter.setSizes([500, 600])
        layout.addWidget(splitter)

        self._update_action_buttons()

    # -- state ------------------------------------------------------------
    def load(self, cfg: config.EnvConfig) -> None:
        """Load M2TW_BRANCH_REPO; never starts a process (inert)."""
        self._syncing = True
        try:
            self.branch_repo_edit.setText(cfg.value('M2TW_BRANCH_REPO').strip())
        finally:
            self._syncing = False
        self._last_payload = None
        self._branch_repo_shown = ''
        self._local = []
        self._remote = []
        self._remote_error = ''
        self._pr_error = ''
        self._pending_refresh_note = ''
        self._pending_refresh_error = ''
        self._status_summary = ''
        self._pending_description = None
        self.last_description_dialog = None
        self._details_kind = 'local'
        self.push_new_check.setChecked(False)
        self._reset_tables()
        self._update_info_labels()
        self._set_status('Branches not loaded yet — press "Refresh branches".')

    def branch_repo_value(self) -> str:
        return self.branch_repo_edit.text().strip()

    def branch_repo_path(self) -> str:
        """Resolved local branch repository path from the last branch list."""
        return self._branch_repo_shown or self.branch_repo_value()

    def branch_source_url(self) -> str:
        """Source repository URL reported by the last branch-list refresh."""
        return str((self._last_payload or {}).get('repo_url') or '')

    def branch_catalog(self) -> tuple[list[dict], list[dict]]:
        """Local and remote branch entries from the last successful refresh."""
        return list(self._local), list(self._remote)

    def has_branch_catalog(self) -> bool:
        return self._last_payload is not None

    def is_running(self) -> bool:
        return bool(self._busy)

    def on_activated(self) -> None:
        # Refresh the read-only info labels from the Build tab; no process.
        self._update_info_labels()

    def _branch_repo_changed(self, *_args) -> None:
        if self._syncing:
            return
        self.win.mark_dirty()
        self._update_info_labels()

    def _update_info_labels(self) -> None:
        source = self.win.build_tab.repo_value() or paths.repo_url(self.win.cfg.values)
        self.source_repo_label.setText('Source repository: %s' % source)
        self.source_repo_label.setToolTip(
            'From the Build tab (M2TW_REPO_URL): %s' % source)
        repo = self.branch_repo_value()
        if repo:
            self.branch_repo_label.setText('Branch repository: %s' % repo)
        elif self._branch_repo_shown:
            self.branch_repo_label.setText(
                'Branch repository: %s (launcher default)' % self._branch_repo_shown)
        else:
            self.branch_repo_label.setText(
                'Branch repository: launcher default (press "Refresh branches" '
                'to resolve it)')
        self.branch_repo_label.setToolTip(self.branch_repo_label.text())

    def _set_status(self, text: str, error: bool = False) -> None:
        self.status_label.setText(text)
        self.status_label.setStyleSheet(
            'color: #a04000;' if error else 'color: #666666;')

    def _report_error(self, message: str) -> None:
        self.log_line('[gui] ' + message)
        self._set_status(message, error=True)

    def _report_missing_launcher(self, launcher) -> None:
        message = ('Build launcher not available yet: %s' % launcher)
        self.log_line('[gui] ' + message)
        self._set_status(message, error=True)

    def _update_action_buttons(self) -> None:
        busy = bool(self._busy)
        self.refresh_button.setEnabled(not busy)
        self.create_button.setEnabled(not busy)
        has_target = self.target_combo.count() > 0
        self.merge_button.setEnabled(not busy and has_target)
        if has_target:
            self.merge_button.setToolTip(
                'launcher/m2tw-latest-build --merge-into TARGET --merge '
                'SOURCE [--merge SOURCE ...]')
        else:
            self.merge_button.setToolTip(
                'Create a local branch first: merging only targets an existing '
                'local branch.')
        selected_local = self.selected_local_branch()
        self.push_button.setEnabled(not busy and bool(selected_local))
        if selected_local:
            self.push_button.setToolTip(
                'launcher/m2tw-latest-build --push-branch %s (fast-forward '
                'only; creates the remote branch if missing; no force)'
                % selected_local)
        else:
            self.push_button.setToolTip(
                'Select a local branch in the table first; pushing uploads it '
                'to the remote branch of the same name (fast-forward only, no '
                'force).')
        has_remote_target = self.remote_target_combo.count() > 0
        self.remote_merge_button.setEnabled(not busy and has_remote_target)
        if has_remote_target:
            self.remote_merge_button.setToolTip(
                'launcher/m2tw-latest-build --merge-remote TARGET --merge '
                'SOURCE [...] (fast-forward only; remote updated only on '
                'success; no force)')
        else:
            self.remote_merge_button.setToolTip(
                'Refresh branches first: remote branches are required for a '
                'remote merge.')
        selected_remote = self.selected_remote_branch()
        self.edit_local_button.setEnabled(not busy and bool(selected_local))
        self.edit_remote_button.setEnabled(not busy and bool(selected_remote))
        if selected_local:
            self.edit_local_button.setToolTip(
                'Edit/clear the local note for local branch %s (launcher '
                '--set-branch-description %s TEXT; empty clears; local-only '
                'write, nothing is pushed)' % (selected_local, selected_local))
        else:
            self.edit_local_button.setToolTip(
                'Select a local branch in the table first to edit its note.')
        if selected_remote:
            self.edit_remote_button.setToolTip(
                'Edit/clear the local-only note for remote branch %s '
                '(launcher --set-remote-branch-description %s TEXT; empty '
                'clears; never writes to the remote)'
                % (selected_remote, selected_remote))
        else:
            self.edit_remote_button.setToolTip(
                'Select a remote branch in the remote list first to edit its '
                'note.')

    def _local_selection_changed(self, *_args) -> None:
        self._update_action_buttons()
        if self._syncing:
            return
        self._details_kind = 'local'
        self._update_details()

    def _remote_selection_changed(self, *_args) -> None:
        self._update_action_buttons()
        if self._syncing:
            return
        if self.selected_remote_branch():
            self._details_kind = 'remote'
            self._update_details()

    def _local_item_clicked(self, *_args) -> None:
        """Clicking the already-selected local row still shows its details."""
        self._update_action_buttons()
        if self._syncing:
            return
        self._details_kind = 'local'
        self._update_details()

    def _remote_item_clicked(self, *_args) -> None:
        """Clicking the already-selected remote row still shows its details."""
        self._update_action_buttons()
        if self._syncing:
            return
        if self.selected_remote_branch():
            self._details_kind = 'remote'
            self._update_details()

    def _set_busy(self, busy: bool, kind: str = '', message: str = '') -> None:
        self._busy = bool(busy)
        self._busy_kind = kind if busy else ''
        self._update_action_buttons()
        if message:
            self._set_status(message)

    # -- log --------------------------------------------------------------
    def append_log(self, text: str) -> None:
        if text:
            # Keep the tail of the current operation's output: the create+push
            # failure path distinguishes "local branch not created" from
            # "local branch created, push failed" from the launcher's output.
            self._run_output = (self._run_output + text)[-65536:]
        self.log.append(text)

    def _create_push_failed(self) -> bool:
        """True when the streamed launcher output reports a push failure
        after the new local branch was created (v0.0029 contract wording)."""
        output = self._run_output or ''
        return ('was created locally, but the push failed' in output
                or ('push failed' in output
                    and 'remote branch was not changed' in output))

    def log_line(self, text: str = '') -> None:
        self.log.line(text)

    def _on_stream_failed(self, message: str) -> None:
        self.log_line('[gui] warning: %s' % message)

    # -- tables / combos --------------------------------------------------
    def _reset_tables(self) -> None:
        self._syncing = True
        try:
            _fill_table(self.local_table, [])
            self.remote_list.clear()
            self.base_combo.clear()
            self.create_source_list.clear()
            self.target_combo.clear()
            self.source_list.clear()
            self.remote_target_combo.clear()
            self.remote_source_list.clear()
        finally:
            self._syncing = False
        self.local_empty_label.setVisible(True)
        self.remote_status.setText('')
        self.remote_status.setToolTip('')
        self._details_kind = 'local'
        self._update_details()
        self._update_action_buttons()

    def _fill_local_table(self) -> None:
        selected = self.selected_local_branch()
        self.local_table.setRowCount(0)
        for entry in self._local:
            row = self.local_table.rowCount()
            self.local_table.insertRow(row)
            short = entry.get('short') or (entry.get('commit') or '')[:8]
            detail_tip = '\n'.join(self._entry_detail_lines(entry, 'local'))
            self.local_table.setItem(
                row, 0, _make_item(entry['name'], tooltip=detail_tip))
            self.local_table.setItem(
                row, 1, _make_item(short, tooltip=detail_tip))
            self.local_table.setItem(
                row, 2,
                _make_item(entry.get('description') or entry.get('subject')
                           or '', tooltip=detail_tip))
        # Keep the selected branch across refreshes; default to the first row
        # so "Push selected local branch to remote" is usable with one click.
        target_row = -1
        for row in range(self.local_table.rowCount()):
            item = self.local_table.item(row, 0)
            if item is not None and item.text() == selected:
                target_row = row
                break
        if target_row < 0 and self.local_table.rowCount():
            target_row = 0
        if target_row >= 0:
            self.local_table.selectRow(target_row)
        else:
            self.local_table.clearSelection()
            self._update_action_buttons()

    def _fill_remote_list(self) -> None:
        selected_remote = self.selected_remote_branch()
        self.remote_list.clear()
        for entry in self._remote:
            short = entry.get('short') or (entry.get('commit') or '')[:8]
            description = entry.get('description') or '(no description)'
            if short:
                label = ('%s  (%s)  %s'
                         % (entry['name'], short, description))
            else:
                label = '%s  %s' % (entry['name'], description)
            item = QListWidgetItem(label)
            item.setData(Qt.UserRole, entry['name'])
            item.setToolTip('\n'.join(self._entry_detail_lines(entry, 'remote')))
            self.remote_list.addItem(item)
        if selected_remote:
            for row in range(self.remote_list.count()):
                item = self.remote_list.item(row)
                if item.data(Qt.UserRole) == selected_remote:
                    self.remote_list.setCurrentItem(item)
                    break

    def selected_remote_branch(self) -> str:
        """Name of the remote branch row selected in the remote list, or ''."""
        items = self.remote_list.selectedItems()
        if not items:
            return ''
        item = items[0]
        ref = item.data(Qt.UserRole)
        if ref:
            return str(ref).strip()
        return item.text().split('  ')[0].strip()

    def _local_entry(self, name: str) -> dict | None:
        for entry in self._local:
            if entry['name'] == name:
                return entry
        return None

    def _remote_entry(self, name: str) -> dict | None:
        for entry in self._remote:
            if entry['name'] == name:
                return entry
        return None

    def _entry_detail_lines(self, entry: dict, kind: str) -> list[str]:
        """Full detail text for a branch (details label + tooltips)."""
        lines: list[str] = []
        label = 'Local branch' if kind == 'local' else 'Remote branch'
        lines.append('%s: %s' % (label, entry.get('name') or ''))
        description = entry.get('description') or ''
        source = entry.get('description_source') or ''
        source_label = DESCRIPTION_SOURCE_LABELS.get(source, source)
        line = 'Description: %s' % (description or '(no description)')
        if source:
            line += '  [source: %s]' % source_label
        lines.append(line)
        if entry.get('description_file'):
            lines.append('Description file: %s' % entry['description_file'])
        pr = entry.get('pr')
        if kind == 'remote' and isinstance(pr, dict):
            number = pr.get('number')
            number_text = ('#%s' % number) if number not in (None, '') else '#?'
            state = str(pr.get('state') or '?').upper()
            if pr.get('is_draft'):
                state += ', draft'
            pr_line = 'PR: %s (%s) %s' % (number_text, state,
                                          pr.get('title') or '(no title)')
            if pr.get('url'):
                pr_line += ' — %s' % pr['url']
            lines.append(pr_line)
            if pr.get('branch_description'):
                lines.append('PR branch description: %s'
                             % pr['branch_description'])
        short = entry.get('short') or (entry.get('commit') or '')[:8]
        subject = entry.get('subject') or ''
        lines.append('Commit: %s — %s'
                     % (short or '?', subject or '(no commit summary)'))
        if entry.get('commit'):
            lines.append('Commit SHA: %s' % entry['commit'])
        if entry.get('author'):
            lines.append('Author: %s' % entry['author'])
        if entry.get('date'):
            lines.append('Date: %s' % entry['date'])
        if entry.get('note'):
            lines.append('Note: %s' % entry['note'])
        return lines

    def _update_details(self) -> None:
        kind = self._details_kind
        entry = None
        if kind == 'remote':
            name = self.selected_remote_branch()
            entry = self._remote_entry(name) if name else None
            if entry is None:
                kind = 'local'
        if kind == 'local':
            name = self.selected_local_branch()
            entry = self._local_entry(name) if name else None
        if entry is None:
            self.details_label.setText(
                'Select a local or remote branch to see its details.')
            self.details_label.setToolTip('')
            return
        text = '\n'.join(self._entry_detail_lines(entry, kind))
        self.details_label.setText(text)
        self.details_label.setToolTip(text)

    def selected_local_branch(self) -> str:
        """Name of the local branch row selected in the local table, or ''."""
        selection = self.local_table.selectionModel()
        if selection is None:
            return ''
        rows = selection.selectedRows()
        if not rows:
            return ''
        item = self.local_table.item(rows[0].row(), 0)
        return item.text().strip() if item is not None else ''

    def _remote_url(self) -> str:
        """The remote URL a remote write goes to (Build tab / M2TW_REPO_URL)."""
        return (self.win.build_tab.repo_value()
                or paths.repo_url(self.win.cfg.values))

    def _current_base(self) -> str:
        data = self.base_combo.currentData()
        return str(data) if data else ''

    def _default_base(self, local_names, remote_names) -> str:
        """Default base: 2022, else the first checked build branch, else first."""
        preferred: list[str] = []
        if '2022' in local_names or '2022' in remote_names:
            preferred.append('2022')
        for name in self.win.build_tab.selected_branches():
            if name in local_names or name in remote_names:
                if name not in preferred:
                    preferred.append(name)
        if preferred:
            name = preferred[0]
            if name in local_names:
                return name
            return 'origin/%s' % name
        if local_names:
            return local_names[0]
        if remote_names:
            return 'origin/%s' % remote_names[0]
        return ''

    def _rebuild_base_combo(self) -> None:
        previous = self._current_base()
        local_names = [entry['name'] for entry in self._local]
        remote_names = [entry['name'] for entry in self._remote]
        self._syncing = True
        try:
            self.base_combo.clear()
            for name in local_names:
                self.base_combo.addItem('%s  (local)' % name, name)
            for name in remote_names:
                self.base_combo.addItem('origin/%s  (remote)' % name,
                                        'origin/%s' % name)
        finally:
            self._syncing = False
        if previous:
            index = self.base_combo.findData(previous)
            if index >= 0:
                self.base_combo.setCurrentIndex(index)
                return
        default = self._default_base(local_names, remote_names)
        if default:
            index = self.base_combo.findData(default)
            if index >= 0:
                self.base_combo.setCurrentIndex(index)

    def _rebuild_create_sources(self) -> None:
        """Rebuild the optional create+merge source checklist (v0.0028).

        Offers every local + remote entry (the same ``name`` /
        ``origin/name`` style as the merge form); nothing is hidden for the
        create form.  Checked entries are preserved across refreshes by ref.
        """
        keep = set(self._selected_create_sources())
        entries: list[tuple[str, str, bool]] = []
        for entry in self._local:
            name = entry['name']
            entries.append((name, '%s  (local)' % name, name in keep))
        for entry in self._remote:
            name = entry['name']
            ref = 'origin/%s' % name
            entries.append((ref, '%s  (remote)' % ref, ref in keep))
        self._syncing = True
        try:
            self.create_source_list.clear()
            for ref, label, checked in entries:
                item = QListWidgetItem(label)
                item.setFlags(item.flags() | Qt.ItemIsUserCheckable)
                item.setCheckState(Qt.Checked if checked else Qt.Unchecked)
                item.setData(Qt.UserRole, ref)
                self.create_source_list.addItem(item)
        finally:
            self._syncing = False

    def _selected_create_sources(self) -> list[str]:
        sources: list[str] = []
        for row in range(self.create_source_list.count()):
            item = self.create_source_list.item(row)
            if item.checkState() != Qt.Checked:
                continue
            ref = item.data(Qt.UserRole) or item.text()
            if ref and ref not in sources:
                sources.append(ref)
        return sources

    def create_source_refs(self) -> list[str]:
        """Create+merge source references currently offered (tests/diagnostics)."""
        refs: list[str] = []
        for row in range(self.create_source_list.count()):
            item = self.create_source_list.item(row)
            refs.append(item.data(Qt.UserRole) or item.text())
        return refs

    def _clear_create_sources(self) -> None:
        self._syncing = True
        try:
            for row in range(self.create_source_list.count()):
                item = self.create_source_list.item(row)
                if item.checkState() != Qt.Unchecked:
                    item.setCheckState(Qt.Unchecked)
        finally:
            self._syncing = False

    def _rebuild_merge_forms(self) -> None:
        previous_target = self.target_combo.currentData() if self.target_combo.count() else None
        previous_sources = set(self._selected_sources())
        local_names = [entry['name'] for entry in self._local]
        self._syncing = True
        try:
            self.target_combo.clear()
            for name in local_names:
                self.target_combo.addItem(name, name)
            if previous_target:
                index = self.target_combo.findData(str(previous_target))
                if index >= 0:
                    self.target_combo.setCurrentIndex(index)
        finally:
            self._syncing = False
        self._rebuild_sources(keep_checked=previous_sources)
        self._update_action_buttons()

    def _rebuild_sources(self, keep_checked=None) -> None:
        target = (str(self.target_combo.currentData() or '')
                  if self.target_combo.count() else '')
        keep = (set(keep_checked) if keep_checked is not None
                else set(self._selected_sources()))
        entries: list[tuple[str, str, bool]] = []
        # No local target (no local branches yet): nothing can be merged, so
        # the source list stays empty and the Merge button is disabled.
        if target:
            for entry in self._local:
                name = entry['name']
                if name == target:
                    continue
                entries.append((name, '%s  (local)' % name, name in keep))
            for entry in self._remote:
                name = entry['name']
                if name == target:
                    continue
                ref = 'origin/%s' % name
                entries.append((ref, '%s  (remote)' % ref, ref in keep))
        self._syncing = True
        try:
            self.source_list.clear()
            for ref, label, checked in entries:
                item = QListWidgetItem(label)
                item.setFlags(item.flags() | Qt.ItemIsUserCheckable)
                item.setCheckState(Qt.Checked if checked else Qt.Unchecked)
                item.setData(Qt.UserRole, ref)
                self.source_list.addItem(item)
        finally:
            self._syncing = False

    def _selected_sources(self) -> list[str]:
        sources: list[str] = []
        for row in range(self.source_list.count()):
            item = self.source_list.item(row)
            if item.checkState() != Qt.Checked:
                continue
            ref = item.data(Qt.UserRole) or item.text()
            if ref and ref not in sources:
                sources.append(ref)
        return sources

    def _target_changed(self, *_args) -> None:
        if self._syncing:
            return
        self._rebuild_sources()
        self._update_action_buttons()

    def source_refs(self) -> list[str]:
        """Source reference names currently offered (for tests/diagnostics)."""
        refs: list[str] = []
        for row in range(self.source_list.count()):
            item = self.source_list.item(row)
            refs.append(item.data(Qt.UserRole) or item.text())
        return refs

    def base_refs(self) -> list[str]:
        """Base reference names currently offered (for tests/diagnostics)."""
        return [str(self.base_combo.itemData(index))
                for index in range(self.base_combo.count())]

    # -- remote-merge (v0.0029) ------------------------------------------
    def _rebuild_remote_merge_forms(self) -> None:
        """Populate the remote-merge target/source lists from the catalog.

        Remote names are plain (the launcher treats plain names as remote for
        ``--merge-remote``); the target is excluded from the sources and both
        the target and the ticked sources are preserved across refreshes.
        """
        previous_target = (str(self.remote_target_combo.currentData() or '')
                           if self.remote_target_combo.count() else '')
        previous_sources = set(self._selected_remote_sources())
        remote_names = [entry['name'] for entry in self._remote]
        self._syncing = True
        try:
            self.remote_target_combo.clear()
            for name in remote_names:
                self.remote_target_combo.addItem('%s  (remote)' % name, name)
            if previous_target:
                index = self.remote_target_combo.findData(previous_target)
                if index >= 0:
                    self.remote_target_combo.setCurrentIndex(index)
        finally:
            self._syncing = False
        self._rebuild_remote_sources(keep_checked=previous_sources)
        self._update_action_buttons()

    def _rebuild_remote_sources(self, keep_checked=None) -> None:
        target = (str(self.remote_target_combo.currentData() or '')
                  if self.remote_target_combo.count() else '')
        keep = (set(keep_checked) if keep_checked is not None
                else set(self._selected_remote_sources()))
        entries: list[tuple[str, str, bool]] = []
        if target:
            for entry in self._remote:
                name = entry['name']
                if name == target:
                    continue
                entries.append((name, '%s  (remote)' % name, name in keep))
        self._syncing = True
        try:
            self.remote_source_list.clear()
            for ref, label, checked in entries:
                item = QListWidgetItem(label)
                item.setFlags(item.flags() | Qt.ItemIsUserCheckable)
                item.setCheckState(Qt.Checked if checked else Qt.Unchecked)
                item.setData(Qt.UserRole, ref)
                self.remote_source_list.addItem(item)
        finally:
            self._syncing = False

    def _selected_remote_sources(self) -> list[str]:
        sources: list[str] = []
        for row in range(self.remote_source_list.count()):
            item = self.remote_source_list.item(row)
            if item.checkState() != Qt.Checked:
                continue
            ref = item.data(Qt.UserRole) or item.text()
            if ref and ref not in sources:
                sources.append(ref)
        return sources

    def remote_target_refs(self) -> list[str]:
        """Remote-merge target names currently offered (tests/diagnostics)."""
        return [str(self.remote_target_combo.itemData(index))
                for index in range(self.remote_target_combo.count())]

    def remote_source_refs(self) -> list[str]:
        """Remote-merge source names currently offered (tests/diagnostics)."""
        refs: list[str] = []
        for row in range(self.remote_source_list.count()):
            item = self.remote_source_list.item(row)
            refs.append(item.data(Qt.UserRole) or item.text())
        return refs

    def _remote_target_changed(self, *_args) -> None:
        if self._syncing:
            return
        self._rebuild_remote_sources()
        self._update_action_buttons()

    # -- refresh ----------------------------------------------------------
    def refresh_branches(self) -> None:
        if self._busy:
            return
        launcher = self.win.tools['launcher']
        argv = paths.script_argv(launcher)
        if argv is None:
            self._pending_refresh_note = ''
            self._pending_refresh_error = ''
            self._report_missing_launcher(launcher)
            return
        # Save the managed block first: the launcher sources M2TW_CONFIG_FILE
        # after its own environment, so the edited M2TW_BRANCH_REPO must be in
        # the settings file for --branch-list to see it.
        if not self.win.save_settings(quiet=True):
            self._pending_refresh_note = ''
            self._pending_refresh_error = ''
            self._set_status('Branch refresh cancelled: could not save the '
                             'settings file.', error=True)
            return
        args = list(argv) + ['--branch-list', '--json']
        self._update_info_labels()
        self.log_line('')
        self.log_line('[gui] %s' % runner.describe_argv(args))
        self._set_busy(True, 'refresh', 'Listing local and remote branches...')
        self._refresh_call = self.win.start_capture(
            args, self.win.launch_env(), self._on_refresh_done, timeout=120.0)

    def _on_refresh_done(self, result: runner.CommandResult) -> None:
        self._refresh_call = None
        note = self._pending_refresh_note
        error_note = self._pending_refresh_error
        self._pending_refresh_note = ''
        self._pending_refresh_error = ''
        self._set_busy(False)
        if not result.ok:
            self.log_line('[gui] branch list failed: %s' % result.describe())
            tail = result.tail(lines=8)
            if tail:
                self.log_line(tail)
            self._set_status('Branch refresh failed (%s) — see the log.'
                             % result.describe(), error=True)
            return
        if result.stderr.strip():
            self.log_line('[gui] launcher warnings:')
            for line in result.stderr.strip().splitlines():
                self.log_line('  ' + line)
        payload, error = _parse_json(result.stdout)
        if not isinstance(payload, dict):
            self.log_line('[gui] could not parse the --branch-list --json '
                          'output (%s).' % (error or 'not a JSON object'))
            tail = result.tail(lines=8)
            if tail:
                self.log_line(tail)
            self._set_status('Branch refresh failed: the launcher returned no '
                             'usable JSON — see the log.', error=True)
            return
        self._apply_branch_list(payload)
        if error_note:
            # A follow-up refresh after a partial success (create+push: the
            # local branch exists but the push failed) must keep the error
            # status visible instead of replacing it with the normal summary.
            self._set_status(error_note, error=True)
        elif note:
            self._set_status(note + ' ' + self._status_summary)

    def _apply_branch_list(self, payload: dict) -> None:
        self._last_payload = payload
        self._local = _branch_entries(payload.get('local'))
        self._remote = _branch_entries(payload.get('remote'))
        self._remote_error = str(payload.get('remote_error') or '').strip()
        self._pr_error = str(payload.get('pr_error') or '').strip()
        self._branch_repo_shown = str(payload.get('branch_repo') or '').strip()
        self._syncing = True
        try:
            self._fill_local_table()
            self._fill_remote_list()
            self._rebuild_base_combo()
            self._rebuild_create_sources()
            self._rebuild_merge_forms()
            self._rebuild_remote_merge_forms()
        finally:
            self._syncing = False
        self._update_info_labels()
        self.local_empty_label.setVisible(not self._local)

        remote_error = self._remote_error
        pr_error = self._pr_error
        if remote_error:
            text = 'Remote unavailable: %s' % remote_error
            if pr_error:
                text += ' PR info unavailable: %s' % pr_error
            self.remote_status.setText(text)
            self.remote_status.setToolTip(
                remote_error + (('\n' + pr_error) if pr_error else ''))
        elif self._remote:
            text = '%d remote branch(es).' % len(self._remote)
            if pr_error:
                text += ' PR info unavailable: %s' % pr_error
            self.remote_status.setText(text)
            self.remote_status.setToolTip(pr_error or '')
        else:
            text = 'No remote branches listed.'
            if pr_error:
                text += ' PR info unavailable: %s' % pr_error
            self.remote_status.setText(text)
            self.remote_status.setToolTip(pr_error or '')

        if self._local:
            summary = ('%d local, %d remote branch(es).' % (len(self._local),
                                                            len(self._remote)))
        elif payload.get('branch_repo_exists') is False:
            summary = ('No local branch repository yet — create a local branch '
                       'to initialise it.')
            if self._remote:
                summary += ' %d remote branch(es) available.' % len(self._remote)
        else:
            summary = ('No local branches yet — create one below.'
                       + (' %d remote branch(es) available.' % len(self._remote)
                          if self._remote else ''))
        if remote_error:
            summary = 'Remote branches unavailable. ' + summary
        self._status_summary = summary
        self._set_status(summary)
        self.log_line('[gui] branches: local [%s]; remote [%s]'
                      % (', '.join(entry['name'] for entry in self._local) or 'none',
                         ', '.join(entry['name'] for entry in self._remote) or 'none'))
        if remote_error:
            self.log_line('[gui] remote branches unavailable: %s' % remote_error)
        if pr_error:
            self.log_line('[gui] PR info unavailable: %s' % pr_error)
        # Details: keep showing the selected remote branch when it still
        # exists; otherwise fall back to the selected local branch.
        if (self._details_kind == 'remote'
                and not self.selected_remote_branch()):
            self._details_kind = 'local'
        self._update_action_buttons()
        self._update_details()
        self.branchesChanged.emit()

    # -- create local branch ----------------------------------------------
    def create_branch(self) -> None:
        if self._busy:
            return
        name = self.name_edit.text().strip()
        if not name:
            self._report_error('Enter a name for the new local branch '
                               '(create cancelled).')
            return
        sources = self._selected_create_sources()
        # Pre-validate the one plain self-merge the launcher would refuse
        # anyway (a plain source equal to the new branch name); origin/NAME is
        # a different ref and is not a self-merge.  Nothing is started.
        if name in sources:
            self._report_error(
                "The new branch name '%s' cannot also be a merge source — "
                'untick %s or choose another name (nothing was created).'
                % (name, name))
            return
        base = self._current_base()
        if not base:
            self._report_error('No base branch is available — press '
                               '"Refresh branches" first.')
            return
        launcher = self.win.tools['launcher']
        argv = paths.script_argv(launcher)
        if argv is None:
            self._report_missing_launcher(launcher)
            return
        push = self.push_new_check.isChecked()
        if push:
            url = self._remote_url()
            merge_text = ((' (merging %s)' % ', '.join(sources))
                          if sources else '')
            if not self.win.confirm(
                    'Create remote branch?',
                    "Create local branch '%s' from %s%s and push it to the "
                    'remote to create remote branch %s?\n\n'
                    'Remote repository: %s\nNew remote branch: %s'
                    % (name, base, merge_text, name, url, name),
                    detail=(
                        'This pushes the new local branch to %s to create the '
                        'new remote branch %s.\n'
                        'Fast-forward only: no force push; only the new remote '
                        'branch %s is written and nothing else on the remote is '
                        'modified.\n'
                        'If the push fails, the new local branch is kept and '
                        'the remote branch is NOT created.\n\n'
                        'Launcher command:\n  launcher/m2tw-latest-build '
                        '--create-branch %s --from %s%s --push'
                        % (url, name, name, name, base,
                           ''.join(' --merge %s' % source
                                   for source in sources)))):
                self.log_line('[gui] create remote branch cancelled by the '
                              'user — nothing was created and nothing was '
                              'pushed.')
                self._set_status('Create cancelled — nothing was created and '
                                 'nothing was pushed.')
                return
        if not self.win.save_settings(quiet=True):
            return
        args = list(argv) + ['--create-branch', name, '--from', base]
        for source in sources:
            args.extend(['--merge', source])
        if push:
            args.append('--push')
        env = self.win.launch_env()
        self._run_output = ''
        self.log_line('')
        self.log_line('=' * 78)
        self.log_line('[gui] create local branch: %s'
                      % runner.describe_argv(args))
        if sources:
            self.log_line('[gui] merge sources: %s (auto-merge only; a conflict '
                          'removes the new branch again and nothing is changed)'
                          % ', '.join(sources))
        if push:
            self.log_line('[gui] push requested: the new branch will be pushed '
                          'to %s to create remote branch %s (fast-forward only, '
                          'no force).' % (self._remote_url(), name))
        self.log_line('=' * 78)
        self._pending_create = name
        self._pending_create_base = base
        self._pending_create_sources = list(sources)
        self._pending_create_push = bool(push)
        merge_note = (' and merging %d source(s)' % len(sources)) if sources else ''
        push_note = ' and pushing it to the remote' if push else ''
        self._set_busy(True, 'create',
                       'Creating local branch %s from %s%s%s ...'
                       % (name, base, merge_note, push_note))
        self._runner = self.win.start_stream(
            args, env, self.append_log, self._on_create_finished,
            self._on_stream_failed)

    def _on_create_finished(self, exit_code: int) -> None:
        self._runner = None
        name = self._pending_create
        base = self._pending_create_base
        sources = list(self._pending_create_sources)
        push = bool(self._pending_create_push)
        self._pending_create = ''
        self._pending_create_base = ''
        self._pending_create_sources = []
        self._pending_create_push = False
        push_failed = bool(push and exit_code != 0 and self._create_push_failed())
        self._set_busy(False)
        if push:
            # The push is a one-shot action: do not leave it ticked for the
            # next create (a retry must be deliberate).
            self.push_new_check.setChecked(False)
        self.log_line('')
        if exit_code == 0:
            if push:
                self.log_line('[gui] local branch %s created%s and pushed to '
                              'the remote (remote branch %s created); adding it '
                              'to the Build tab branch list and refreshing.'
                              % (name, (' with %d merge source(s)'
                                        % len(sources)) if sources else '',
                                 name))
            elif sources:
                self.log_line('[gui] local branch %s created with %d merge '
                              'source(s); adding it to the Build tab branch '
                              'list and refreshing.' % (name, len(sources)))
            else:
                self.log_line('[gui] local branch %s created; adding it to the '
                              'Build tab branch list and refreshing.' % name)
            added = self.win.build_tab.add_branch_selection(name, checked=True)
            self.name_edit.clear()
            self._clear_create_sources()
            note = 'Created local branch %s from %s' % (name, base)
            if sources:
                note += ' (merge sources: %s)' % ', '.join(sources)
            if not added:
                note += ' (it was already in the Build branch list)'
            if push:
                note += ('; pushed to the remote (remote branch %s created).'
                         % name)
            else:
                note += '.'
            self._pending_refresh_note = note
            self.refresh_branches()
            return
        if push_failed:
            # Local create(+merge) succeeded, then the push failed: the local
            # branch exists and is kept, the remote branch was NOT created.
            self.log_line('[gui] local branch %s was created locally, but the '
                          'push failed — remote branch %s was not created; '
                          'refreshing the branch lists.' % (name, name))
            added = self.win.build_tab.add_branch_selection(name, checked=True)
            self.name_edit.clear()
            self._clear_create_sources()
            self._pending_refresh_note = ''
            self._pending_refresh_error = (
                'Create push failed (exit %d) — local branch %s was created '
                'locally, but the push failed; remote branch %s was not created '
                '(the remote branch was not changed). The new local branch is '
                'in the Build tab branch list.%s See the log.'
                % (exit_code, name, name,
                   '' if added else ' It was already in that list.'))
            self.refresh_branches()
            return
        if push:
            self.log_line('[gui] create failed with exit code %d — no local '
                          'branch was created and nothing was pushed.'
                          % exit_code)
            if sources:
                message = ('Create failed (exit %d) — no local branch was '
                           'created and nothing was pushed (a failed '
                           'create+merge removes the new branch again); nothing '
                           'was changed. See the log.' % exit_code)
            else:
                message = ('Create failed (exit %d) — no local branch was '
                           'created and nothing was pushed; nothing was '
                           'changed. See the log.' % exit_code)
        elif sources:
            self.log_line('[gui] create+merge failed with exit code %d — no new '
                          'local branch was kept; nothing was changed.'
                          % exit_code)
            message = ('Create failed (exit %d) — no local branch was created '
                       '(a failed create+merge removes the new branch again); '
                       'nothing was changed. See the log.' % exit_code)
        else:
            self.log_line('[gui] create failed with exit code %d — no branch '
                          'was created.' % exit_code)
            message = ('Create failed (exit %d) — no local branch was created; '
                       'nothing was changed. See the log.' % exit_code)
        self._set_status(message, error=True)

    # -- auto-merge -------------------------------------------------------
    def merge_branches(self) -> None:
        if self._busy:
            return
        target = (str(self.target_combo.currentData() or '')
                  if self.target_combo.count() else '')
        if not target:
            self._report_error('No local branch to merge into — create a local '
                               'branch first.')
            return
        sources = self._selected_sources()
        if not sources:
            self._report_error('Tick at least one source branch to merge into '
                               '%s (merge cancelled).' % target)
            return
        launcher = self.win.tools['launcher']
        argv = paths.script_argv(launcher)
        if argv is None:
            self._report_missing_launcher(launcher)
            return
        if not self.win.save_settings(quiet=True):
            return
        args = list(argv) + ['--merge-into', target]
        for source in sources:
            args.extend(['--merge', source])
        env = self.win.launch_env()
        self.log_line('')
        self.log_line('=' * 78)
        self.log_line('[gui] auto-merge: %s' % runner.describe_argv(args))
        self.log_line('=' * 78)
        self._pending_merge = {'target': target, 'sources': list(sources)}
        self._set_busy(True, 'merge',
                       'Merging %s into %s (auto-merge only) ...'
                       % (', '.join(sources), target))
        self._runner = self.win.start_stream(
            args, env, self.append_log, self._on_merge_finished,
            self._on_stream_failed)

    def _on_merge_finished(self, exit_code: int) -> None:
        self._runner = None
        pending = self._pending_merge or {}
        self._pending_merge = None
        target = str(pending.get('target') or '')
        sources = list(pending.get('sources') or ())
        self._set_busy(False)
        self.log_line('')
        if exit_code == 0:
            self.log_line('[gui] merged %s into %s.'
                          % (', '.join(sources), target))
            self._pending_refresh_note = ('Merged %s into %s.'
                                          % (', '.join(sources), target))
            self.refresh_branches()
            return
        self.log_line('[gui] merge failed with exit code %d — the whole merge '
                      'was cancelled; local branch %s is unchanged.'
                      % (exit_code, target))
        if exit_code == 75:
            reason = ('the branch repository is busy (another branch operation '
                      'holds the lock)')
        else:
            reason = ('auto-merge only: a conflict or merge error cancels the '
                      'whole merge')
        self._set_status('Merge failed (exit %d): %s. Local branch %s is '
                         'unchanged. See the log.' % (exit_code, reason, target),
                         error=True)

    # -- push selected local branch (v0.0029) -----------------------------
    def push_selected_branch(self) -> None:
        if self._busy:
            return
        name = self.selected_local_branch()
        if not name:
            self._report_error('Select a local branch in the table first '
                               '(push cancelled; nothing was pushed).')
            return
        launcher = self.win.tools['launcher']
        argv = paths.script_argv(launcher)
        if argv is None:
            self._report_missing_launcher(launcher)
            return
        url = self._remote_url()
        if not self.win.confirm(
                'Push local branch to remote?',
                "Push local branch '%s' to the remote?\n\n"
                'Remote repository: %s\nRemote branch: %s (same name)\n\n'
                'Fast-forward only: the remote branch is created if it is '
                'missing; an existing remote branch is only updated when your '
                'local branch is ahead. No force push. If the remote branch '
                'has commits that are not in your local branch, the push is '
                'refused and nothing is pushed.' % (name, url, name),
                detail=(
                    'Launcher command:\n  launcher/m2tw-latest-build '
                    '--push-branch %s\n'
                    'Only remote branch %s on %s is written; local branch %s '
                    'is not changed.' % (name, name, url, name))):
            self.log_line('[gui] push of local branch %s cancelled by the user '
                          '— nothing was pushed.' % name)
            self._set_status('Push cancelled — nothing was pushed.')
            return
        if not self.win.save_settings(quiet=True):
            return
        args = list(argv) + ['--push-branch', name]
        env = self.win.launch_env()
        self._run_output = ''
        self.log_line('')
        self.log_line('=' * 78)
        self.log_line('[gui] push local branch: %s' % runner.describe_argv(args))
        self.log_line('=' * 78)
        self._pending_push = name
        self._set_busy(True, 'push',
                       'Pushing local branch %s to the remote (fast-forward '
                       'only) ...' % name)
        self._runner = self.win.start_stream(
            args, env, self.append_log, self._on_push_finished,
            self._on_stream_failed)

    def _on_push_finished(self, exit_code: int) -> None:
        self._runner = None
        name = self._pending_push
        self._pending_push = ''
        self._set_busy(False)
        self.log_line('')
        if exit_code == 0:
            self.log_line('[gui] push finished: local branch %s -> remote '
                          'branch %s.' % (name, name))
            self._pending_refresh_note = ('Pushed local branch %s to the '
                                          'remote.' % name)
            self.refresh_branches()
            return
        self.log_line('[gui] push failed with exit code %d — the remote branch '
                      '%s was not changed and local branch %s is unchanged.'
                      % (exit_code, name, name))
        if exit_code == 75:
            reason = ('the branch repository is busy (another branch operation '
                      'holds the lock)')
        elif exit_code == 2:
            reason = ('the launcher refused the request (e.g. the local branch '
                      'is missing or the name is invalid)')
        else:
            reason = ('fast-forward only: the remote branch was not changed '
                      '(the remote branch has commits not in the local branch, '
                      'or the push was rejected / network or auth failed)')
        self._set_status('Push failed (exit %d): %s. The remote branch %s was '
                         'not changed and local branch %s is unchanged. See the '
                         'log.' % (exit_code, reason, name, name), error=True)

    # -- merge remote branches into a remote branch (v0.0029) -------------
    def merge_remote_branches(self) -> None:
        if self._busy:
            return
        target = (str(self.remote_target_combo.currentData() or '')
                  if self.remote_target_combo.count() else '')
        if not target:
            self._report_error('No remote branch to merge into — press '
                               '"Refresh branches" first (nothing was pushed).')
            return
        sources = self._selected_remote_sources()
        if not sources:
            self._report_error('Tick at least one remote source branch to merge '
                               'into %s (merge cancelled; nothing was pushed).'
                               % target)
            return
        launcher = self.win.tools['launcher']
        argv = paths.script_argv(launcher)
        if argv is None:
            self._report_missing_launcher(launcher)
            return
        url = self._remote_url()
        if not self.win.confirm(
                'Merge remote branches?',
                "Merge remote branch(es) %s into remote branch '%s'?\n\n"
                'Remote repository: %s\nTarget remote branch: %s\n'
                'Source remote branches: %s\n\n'
                'Auto-merge only: a conflict or any other merge failure cancels '
                'the whole merge and the remote branch is not changed; the '
                'remote branch is updated only on success. No force push. A '
                'local branch named %s is created or fast-forwarded as part of '
                'the merge, or the merge is refused if it has unpushed commits.'
                % (', '.join(sources), target, url, target,
                   ', '.join(sources), target),
                detail=(
                    'Launcher command:\n  launcher/m2tw-latest-build '
                    '--merge-remote %s%s\n'
                    'Only remote branch %s on %s is pushed, and only on '
                    'success; nothing else on the remote is changed.'
                    % (target,
                       ''.join(' --merge %s' % source for source in sources),
                       target, url))):
            self.log_line('[gui] remote merge cancelled by the user — nothing '
                          'was pushed; remote branch %s is unchanged.' % target)
            self._set_status('Remote merge cancelled — nothing was pushed; '
                             'remote branch %s is unchanged.' % target)
            return
        if not self.win.save_settings(quiet=True):
            return
        args = list(argv) + ['--merge-remote', target]
        for source in sources:
            args.extend(['--merge', source])
        env = self.win.launch_env()
        self._run_output = ''
        self.log_line('')
        self.log_line('=' * 78)
        self.log_line('[gui] remote merge: %s' % runner.describe_argv(args))
        self.log_line('=' * 78)
        self._pending_remote_merge = {'target': target, 'sources': list(sources)}
        self._set_busy(True, 'merge-remote',
                       'Merging remote %s into remote branch %s (auto-merge '
                       'only; nothing is pushed until the merge succeeds) ...'
                       % (', '.join(sources), target))
        self._runner = self.win.start_stream(
            args, env, self.append_log, self._on_remote_merge_finished,
            self._on_stream_failed)

    def _on_remote_merge_finished(self, exit_code: int) -> None:
        self._runner = None
        pending = self._pending_remote_merge or {}
        self._pending_remote_merge = None
        target = str(pending.get('target') or '')
        sources = list(pending.get('sources') or ())
        self._set_busy(False)
        self.log_line('')
        if exit_code == 0:
            self.log_line('[gui] remote merge finished: %s -> remote branch %s; '
                          'only remote branch %s was pushed.'
                          % (', '.join(sources), target, target))
            self._pending_refresh_note = (
                'Merged remote %s into remote branch %s.'
                % (', '.join(sources), target))
            self.refresh_branches()
            return
        self.log_line('[gui] remote merge failed with exit code %d — remote '
                      'branch %s was not changed (nothing was pushed); local '
                      'branch %s was restored to its previous tip (or left '
                      'absent).' % (exit_code, target, target))
        if exit_code == 75:
            reason = ('the branch repository is busy (another branch operation '
                      'holds the lock)')
        elif exit_code == 2:
            reason = ('the launcher refused the request (e.g. local target '
                      'has unpushed commits or is checked out, or an invalid '
                      'request)')
        else:
            reason = ('auto-merge only: a conflict, fetch error or push failure '
                      'cancels the whole merge')
        self._set_status('Remote merge failed (exit %d): %s. The remote branch '
                         '%s is unchanged (nothing was pushed); local branch %s '
                         'was restored to its previous tip (or left absent). '
                         'See the log.' % (exit_code, reason, target, target),
                         error=True)

    # -- branch descriptions / notes (v0.0030) ----------------------------
    def edit_local_description(self) -> None:
        """Open the note editor for the selected local branch."""
        if self._busy:
            return
        name = self.selected_local_branch()
        if not name:
            self._report_error('Select a local branch in the table first '
                               '(nothing was changed).')
            return
        entry = self._local_entry(name)
        self._open_description_dialog('local', name,
                                      (entry or {}).get('note') or '')

    def edit_remote_description(self) -> None:
        """Open the note editor for the selected remote branch."""
        if self._busy:
            return
        name = self.selected_remote_branch()
        if not name:
            self._report_error('Select a remote branch in the remote list '
                               'first (nothing was changed).')
            return
        entry = self._remote_entry(name)
        self._open_description_dialog('remote', name,
                                      (entry or {}).get('note') or '')

    def _open_description_dialog(self, kind: str, name: str,
                                 initial_text: str):
        """Show the note dialog prefilled with the raw ``note``.

        Testing/self-test mode returns the dialog without ``exec_()`` (stored
        as ``last_description_dialog``) so tests can inspect the prefill and
        drive accept()/reject(); nothing is submitted until accepted.
        """
        dialog = BranchDescriptionDialog(self, kind=kind, name=name,
                                         initial_text=initial_text)
        self.last_description_dialog = dialog

        def _accepted():
            self._submit_branch_description(kind, name, dialog.text())

        dialog.accepted.connect(_accepted)
        dialog.rejected.connect(
            lambda: self.log_line('[gui] description edit for %s branch %s '
                                  'cancelled — nothing was changed.'
                                  % (kind, name)))
        if self.win.testing:
            return dialog
        dialog.exec_()
        return dialog

    def _submit_branch_description(self, kind: str, name: str,
                                   text: str) -> None:
        """Save/clear a branch note through the launcher (local-only write).

        ``--set-branch-description NAME TEXT`` for local branches and
        ``--set-remote-branch-description NAME TEXT`` for remote branches;
        an empty TEXT clears the note.  No remote write happens here, so no
        remote confirmation dialog is shown.
        """
        if self._busy:
            return
        kind = 'remote' if kind == 'remote' else 'local'
        text = str(text or '').strip()
        launcher = self.win.tools['launcher']
        argv = paths.script_argv(launcher)
        if argv is None:
            self._report_missing_launcher(launcher)
            return
        if not self.win.save_settings(quiet=True):
            return
        flag = ('--set-remote-branch-description' if kind == 'remote'
                else '--set-branch-description')
        args = list(argv) + [flag, name, text]
        env = self.win.launch_env()
        self._run_output = ''
        self.log_line('')
        self.log_line('=' * 78)
        self.log_line('[gui] %s branch description: %s'
                      % ('remote' if kind == 'remote' else 'local',
                         runner.describe_argv(args)))
        self.log_line('=' * 78)
        self._pending_description = {'kind': kind, 'name': name, 'text': text}
        action = 'Clearing' if not text else 'Saving'
        self._set_busy(True, 'description',
                       '%s the %s description for %s ...'
                       % (action, kind, name))
        self._runner = self.win.start_stream(
            args, env, self.append_log, self._on_description_finished,
            self._on_stream_failed)

    def _on_description_finished(self, exit_code: int) -> None:
        self._runner = None
        pending = self._pending_description or {}
        self._pending_description = None
        kind = str(pending.get('kind') or 'local')
        name = str(pending.get('name') or '')
        text = str(pending.get('text') or '')
        what = 'local' if kind == 'local' else 'remote'
        self._set_busy(False)
        self.log_line('')
        if exit_code == 0:
            action = 'cleared' if not text else 'set'
            self.log_line('[gui] description %s for %s branch %s.'
                          % (action, what, name))
            # Keep the details area on the branch whose description was just
            # edited (the refresh preserves its selection).
            self._details_kind = 'remote' if kind == 'remote' else 'local'
            self._pending_refresh_note = (
                'Description %s for %s branch %s.' % (action, what, name))
            self.refresh_branches()
            return
        self.log_line('[gui] description update failed with exit code %d — '
                      'nothing was changed.' % exit_code)
        self._set_status('Description update failed (exit %d) — the '
                         'description was not changed. See the log.'
                         % exit_code, error=True)


# ---------------------------------------------------------------------------
# Tab 3: Storage
# ---------------------------------------------------------------------------
class StorageTab(QWidget):
    def __init__(self, win: MainWindow):
        super().__init__()
        self.win = win
        self.root = Path('/')
        self._busy = False

        layout = QVBoxLayout(self)
        retention_box = QGroupBox('Retention (passed to the launcher and cleanup)')
        retention_form = QFormLayout(retention_box)
        self.per_branch_spin = _spin(1, MAX_RETENTION, 1,
                                     'M2TW_RETENTION_PER_BRANCH — newest runs kept '
                                     'for every branch')
        self.runs_spin = _spin(1, MAX_RETENTION, 1,
                               'M2TW_RETENTION_RUNS — newest runs kept overall')
        self.per_branch_spin.valueChanged.connect(self._changed)
        self.runs_spin.valueChanged.connect(self._changed)
        retention_form.addRow('Copies to keep per branch', self.per_branch_spin)
        retention_form.addRow('Newest runs to keep overall', self.runs_spin)
        retention_form.addRow('', _muted(
            'The newest run of every branch is always kept on top of the '
            'overall count; runs pinned in keep.txt are never removed.'))
        layout.addWidget(retention_box)

        builds_box = QGroupBox('Published builds')
        builds_layout = QVBoxLayout(builds_box)
        self.root_label = _muted('')
        builds_layout.addWidget(self.root_label)
        self.builds_table = _table(
            ('Branch', 'Config', 'Target', 'Commit', 'Published', 'Size',
             'Status', 'Run ID'),
            stretch_columns=(0, 7), right_columns=(3, 4, 5, 6))
        self.builds_table.setMinimumHeight(180)
        builds_layout.addWidget(self.builds_table, 1)
        self.empty_label = _muted('No published builds found yet.')
        builds_layout.addWidget(self.empty_label)

        buttons = QHBoxLayout()
        self.refresh_button = _button('Refresh', self.refresh,
                                      'Re-read index.tsv and run manifests (read-only)')
        self.cleanup_button = _button(
            'Cleanup old builds...', self.cleanup,
            'pipeline/rex-cleanup.sh --dry-run --json, then confirm before removing')
        buttons.addWidget(self.refresh_button)
        buttons.addWidget(self.cleanup_button)
        buttons.addStretch(1)
        self.status_label = _muted('')
        buttons.addWidget(self.status_label, 1)
        builds_layout.addLayout(buttons)
        layout.addWidget(builds_box, 1)

        self.progress = QProgressBar()
        self.progress.setRange(0, 0)
        self.progress.setMaximumWidth(180)
        self.progress.setVisible(False)
        layout.addWidget(self.progress)

    # -- state ------------------------------------------------------------
    def load(self, cfg: config.EnvConfig) -> None:
        self.per_branch_spin.setValue(cfg.get_int('M2TW_RETENTION_PER_BRANCH', 1,
                                                  minimum=1, maximum=MAX_RETENTION))
        self.runs_spin.setValue(cfg.get_int('M2TW_RETENTION_RUNS', 1,
                                            minimum=1, maximum=MAX_RETENTION))
        self.refresh()

    def set_artifacts_root(self, root: Path) -> None:
        self.root = Path(root)
        self.root_label.setText('Published builds live under: %s' % self.root)
        self.root_label.setToolTip(str(self.root))

    def keep_per_branch(self) -> int:
        return int(self.per_branch_spin.value())

    def keep_runs(self) -> int:
        return int(self.runs_spin.value())

    def _changed(self, *_args) -> None:
        self.win.mark_dirty()

    def _set_busy(self, busy: bool, message: str = '') -> None:
        self._busy = busy
        self.refresh_button.setEnabled(not busy)
        self.cleanup_button.setEnabled(not busy and self.root.is_dir()
                                       and paths.tool_available(self.win.tools['cleanup']))
        self.progress.setVisible(busy)
        if message:
            self.status_label.setText(message)

    # -- table ------------------------------------------------------------
    def refresh(self) -> None:
        if self._busy:
            return
        self.set_artifacts_root(self.win.artifacts_root)
        try:
            rows = storage.load_build_rows(self.root)
        except Exception as exc:  # pragma: no cover - defensive
            rows = []
            self.status_label.setText('cannot read builds: %s' % exc)
        table_rows = []
        for row in rows:
            if not row.exists:
                status = ('%s (run folder missing)' % row.status) if row.status \
                    else 'run folder missing'
            else:
                status = row.status or 'present'
            if row.pinned:
                status += ' (pinned)'
            table_rows.append([
                row.branch or '—',
                row.config or '—',
                row.target or '—',
                row.commit_short,
                paths.format_timestamp(row.published_utc),
                row.size_text,
                status,
                row.run_id,
            ])
        _fill_table(self.builds_table, table_rows)
        self.empty_label.setVisible(not table_rows)
        exists = self.root.is_dir()
        cleanup_ready = paths.tool_available(self.win.tools['cleanup'])
        self.cleanup_button.setEnabled(exists and cleanup_ready and not self._busy)
        if not exists:
            self.status_label.setText('artifacts root does not exist yet: %s' % self.root)
        elif not table_rows:
            self.status_label.setText('no published runs under %s' % self.root)
        else:
            self.status_label.setText('%d published run(s).' % len(table_rows))
        if not cleanup_ready:
            self.cleanup_button.setToolTip(
                'pipeline/rex-cleanup.sh not found: %s' % self.win.tools['cleanup'])

    # -- cleanup ----------------------------------------------------------
    def cleanup(self) -> None:
        if self._busy:
            return
        if not self.win.save_settings(quiet=True):
            return
        keep = self.keep_runs()
        per_branch = self.keep_per_branch()
        argv = storage.cleanup_argv(self.win.tools['cleanup'], keep, dry_run=True,
                                    keep_per_branch=per_branch)
        if not argv:
            self.win.info('Cleanup not available yet',
                          'pipeline/rex-cleanup.sh was not found:\n%s'
                          % self.win.tools['cleanup'])
            return
        self._set_busy(True, 'checking what cleanup would remove (dry run)...')
        env = storage.cleanup_env(keep, per_branch, self.root)
        self.win.start_capture(argv, env, self._on_plan,
                               timeout=180.0)

    def _on_plan(self, result: runner.CommandResult) -> None:
        if not result.ok:
            self._set_busy(False)
            self.win.warn('Cleanup dry run failed',
                          '%s\n\n%s' % (result.describe(), result.tail(lines=10)))
            return
        payload, error = _parse_json(result.stdout)
        if payload is None:
            self._set_busy(False)
            self.win.warn('Cleanup dry run returned no plan',
                          'Could not parse the JSON output (%s).\n\n%s'
                          % (error, result.tail(lines=10)))
            return
        keep = self.keep_runs()
        per_branch = self.keep_per_branch()
        plan = storage.cleanup_plan_text(payload, keep, per_branch)
        summary = ('Cleanup would remove %d run(s) and keep %d run(s).'
                   % (len(storage.host_cleanup_section(payload).get('removed') or []),
                      len(storage.host_cleanup_section(payload).get('kept') or [])))
        self._set_busy(False)
        self.status_label.setText(summary)
        if not self.win.confirm('Run cleanup?', summary + '\n\n'
                                'Runs listed as "would remove" will be deleted '
                                'from the artifacts folder (not from Steam or game '
                                'folders). Pinned runs are kept.', detail=plan):
            return
        real_argv = storage.cleanup_argv(self.win.tools['cleanup'], keep,
                                         dry_run=False, keep_per_branch=per_branch)
        self._set_busy(True, 'removing old builds...')
        self.win.start_capture(real_argv, storage.cleanup_env(keep, per_branch, self.root),
                               self._on_cleanup_done, timeout=600.0)

    def _on_cleanup_done(self, result: runner.CommandResult) -> None:
        self._set_busy(False)
        if not result.ok:
            self.win.warn('Cleanup failed',
                          '%s\n\n%s' % (result.describe(), result.tail(lines=10)))
            self.refresh()
            return
        payload, _error = _parse_json(result.stdout)
        if payload is None:
            self.win.info('Cleanup finished', result.tail(lines=10) or 'Cleanup finished.')
        else:
            self.win.info('Cleanup finished', storage.cleanup_result_text(payload))
        self.refresh()


# ---------------------------------------------------------------------------
# Tab 4: Games
# ---------------------------------------------------------------------------
class GamesTab(QWidget):
    def __init__(self, win: MainWindow):
        super().__init__()
        self.win = win
        self.detect_result = games.DetectResult()
        self._steam_libraries: list[str] = []
        self._saved_dirs = {'rex': '', 'm2ex': ''}
        self._saved_vanilla = {'rex': '', 'm2ex': ''}
        self._rows: dict[str, dict] = {}
        self._busy = False
        self._pending_game = ''
        self._pending_path = ''
        self._pending_copy_from = ''
        # v0.0017: per-branch install folders (M2TW_BRANCH_REX_DIRS /
        # M2TW_BRANCH_M2EX_DIRS).  ``_branch_rows`` mirrors the table rows.
        self._branch_rows: list[dict] = []
        self._syncing_branches = False

        layout = QVBoxLayout(self)
        top = QHBoxLayout()
        self.detect_button = _button(
            'Detect game folders', self.detect,
            'pipeline/rex-install-build.sh detect --json (read-only scan)')
        self.detect_status = _muted('Not checked yet — click "Detect game folders".')
        top.addWidget(self.detect_button)
        top.addWidget(self.detect_status, 1)
        self.progress = QProgressBar()
        self.progress.setRange(0, 0)
        self.progress.setMaximumWidth(160)
        self.progress.setVisible(False)
        top.addWidget(self.progress)
        layout.addLayout(top)

        settings_box = QGroupBox('Install settings')
        settings_form = QFormLayout(settings_box)
        self.install_after_check = QCheckBox(
            'Install the newest build into the selected folders after each build')
        self.install_after_check.setToolTip('M2TW_INSTALL_AFTER_BUILD')
        self.install_after_check.stateChanged.connect(self._changed)
        self.install_mode_combo = _combo(INSTALL_MODE_OPTIONS,
                                         tooltip='M2TW_INSTALL_MODE')
        self.install_mode_combo.currentIndexChanged.connect(self._mode_changed)
        install_root_row = QHBoxLayout()
        self.install_root_edit = QLineEdit()
        self.install_root_edit.setToolTip(
            'M2TW_INSTALL_ROOT — where copy-mode installs go when no game folder '
            'is chosen')
        self.install_root_edit.textChanged.connect(self._changed)
        browse_root = _button('Browse...', self._browse_install_root)
        install_root_row.addWidget(self.install_root_edit, 1)
        install_root_row.addWidget(browse_root)
        settings_form.addRow('', self.install_after_check)
        settings_form.addRow('Install mode', self.install_mode_combo)
        settings_form.addRow('Install root (copy mode)', install_root_row)
        layout.addWidget(settings_box)

        # v0.0017: per-branch install folders, between the install settings and
        # the two game boxes (contract Feature 1c).
        layout.addWidget(self._make_branch_box())

        games_row = QHBoxLayout()
        for game in games.GAMES:
            games_row.addWidget(self._make_game_box(game), 1)
        layout.addLayout(games_row, 1)

        self.note_label = _muted(
            'Steam libraries are detected read-only. Installing into a Steam '
            'library is refused (the installer enforces this too). Use a safe '
            'copy folder as the target.')
        layout.addWidget(self.note_label)
        self.status_label = _muted('')
        layout.addWidget(self.status_label)

    def _make_branch_box(self) -> QGroupBox:
        """Per-branch install folders table (v0.0017, contract Feature 1c)."""
        box = QGroupBox('Per-branch install folders (auto-install)')
        layout = QVBoxLayout(box)
        table = QTableWidget(0, len(BRANCH_TABLE_HEADERS))
        table.setHorizontalHeaderLabels(list(BRANCH_TABLE_HEADERS))
        table.setEditTriggers(QAbstractItemView.NoEditTriggers)
        table.setSelectionBehavior(QAbstractItemView.SelectRows)
        table.setAlternatingRowColors(True)
        table.verticalHeader().setVisible(False)
        table.setMinimumHeight(84)
        header = table.horizontalHeader()
        header.setSectionResizeMode(0, QHeaderView.ResizeToContents)
        for column in (1, 2):
            header.setSectionResizeMode(column, QHeaderView.Stretch)
        table.setToolTip(
            'M2TW_BRANCH_REX_DIRS / M2TW_BRANCH_M2EX_DIRS: one absolute game '
            'folder per branch.  A branch with a folder here installs that game '
            'automatically after each successful build of the branch.')
        self.branch_table = table
        layout.addWidget(table)
        self.branch_note = _muted(
            'A branch with a folder here is installed automatically after each '
            'successful build of that branch (even when the global auto-install '
            'box is off). Branches without entries follow the global install '
            'settings. Leave a folder empty to clear it. Steam libraries are '
            'detection-only/read-only: installing into one is refused.')
        layout.addWidget(self.branch_note)
        return box

    def _make_game_box(self, game: str) -> QGroupBox:
        box = QGroupBox(games.GAME_TITLES[game])
        form = QFormLayout(box)
        combo = QComboBox()
        combo.setToolTip('Detected folders for this game; Steam entries are '
                         'read-only and cannot be selected.')
        combo.currentIndexChanged.connect(lambda _idx, g=game: self._dir_changed(g))
        browse = _button('Browse...', lambda _checked=False, g=game: self._browse_dir(g))
        dir_row = QHBoxLayout()
        dir_row.addWidget(combo, 1)
        dir_row.addWidget(browse)
        vanilla_combo = QComboBox()
        vanilla_combo.setToolTip('M2TW_*_VANILLA_DIR — base copy source used in '
                                 'copy mode')
        vanilla_combo.currentIndexChanged.connect(
            lambda _idx, g=game: self._vanilla_changed(g))
        vanilla_browse = _button(
            'Browse...', lambda _checked=False, g=game: self._browse_vanilla(g))
        vanilla_row = QHBoxLayout()
        vanilla_row.addWidget(vanilla_combo, 1)
        vanilla_row.addWidget(vanilla_browse)
        install_button = _button(
            'Install latest now...',
            lambda _checked=False, g=game: self.install_now(g),
            'Show a dry-run preview, confirm, then install the latest published '
            'build into the selected folder')
        status = _muted('')
        form.addRow('Game folder', dir_row)
        form.addRow('Base copy source', vanilla_row)
        form.addRow('', install_button)
        form.addRow('', status)
        self._rows[game] = {
            'box': box,
            'combo': combo,
            'browse': browse,
            'vanilla_combo': vanilla_combo,
            'vanilla_browse': vanilla_browse,
            'install_button': install_button,
            'status': status,
        }
        return box

    # -- per-branch install folders (v0.0017) -----------------------------
    def _branch_row(self, branch: str) -> dict | None:
        wanted = str(branch or '').strip()
        for row in self._branch_rows:
            if row['branch'] == wanted:
                return row
        return None

    def branch_names(self) -> list[str]:
        return [row['branch'] for row in self._branch_rows]

    def branch_rows(self) -> list[dict]:
        """Current rows as ``{'branch', 'rex', 'm2ex'}`` (test/inspection)."""
        rows: list[dict] = []
        for row in self._branch_rows:
            rows.append({'branch': row['branch'],
                         'rex': row['rex_edit'].text().strip(),
                         'm2ex': row['m2ex_edit'].text().strip()})
        return rows

    def branch_dir(self, branch: str, game: str) -> str:
        row = self._branch_row(branch)
        if row is None or game not in games.GAMES:
            return ''
        widget = row['rex_edit'] if game == 'rex' else row['m2ex_edit']
        return widget.text().strip()

    def set_branch_dir(self, branch: str, game: str, directory: str) -> bool:
        """Set a row's folder (empty clears it); returns False for unknown rows."""
        row = self._branch_row(branch)
        if row is None or game not in games.GAMES:
            return False
        widget = row['rex_edit'] if game == 'rex' else row['m2ex_edit']
        widget.setText(str(directory or '').strip())
        return True

    def branch_dirs(self, game: str) -> dict[str, str]:
        """Current ``{branch: folder}`` mapping for one game (empty skip)."""
        mapping: dict[str, str] = {}
        if game not in games.GAMES:
            return mapping
        for row in self._branch_rows:
            branch = row['branch'].strip()
            widget = row['rex_edit'] if game == 'rex' else row['m2ex_edit']
            directory = widget.text().strip()
            if branch and directory:
                mapping[branch] = directory
        return mapping

    def branch_dirs_state(self) -> dict[str, str]:
        """Both env values for :meth:`MainWindow._gather_state`."""
        return {config.BRANCH_DIR_KEYS[game]: config.format_branch_dirs(
                    self.branch_dirs(game))
                for game in games.GAMES}

    def _rebuild_branch_table(self, entries) -> None:
        """Replace the table with ``(branch, rex_folder, m2ex_folder)`` rows."""
        table = getattr(self, 'branch_table', None)
        if table is None:  # pragma: no cover - very early/lazy construction
            return
        self._syncing_branches = True
        try:
            table.setRowCount(0)
            self._branch_rows = []
            for branch, rex_dir, m2ex_dir in entries or ():
                row_index = table.rowCount()
                table.insertRow(row_index)
                item = QTableWidgetItem(str(branch))
                item.setFlags(item.flags() & ~Qt.ItemIsEditable)
                item.setToolTip(
                    'Branch from M2TW_BRANCHES / the branch lists of '
                    'M2TW_BRANCH_REX_DIRS and M2TW_BRANCH_M2EX_DIRS')
                table.setItem(row_index, 0, item)
                edits: dict[str, QLineEdit] = {}
                for column, game, value in ((1, 'rex', rex_dir),
                                            (2, 'm2ex', m2ex_dir)):
                    container = QWidget()
                    row_layout = QHBoxLayout(container)
                    row_layout.setContentsMargins(0, 0, 0, 0)
                    row_layout.setSpacing(4)
                    edit = QLineEdit(str(value or ''))
                    edit.setPlaceholderText(
                        '(empty: use the global install settings)')
                    edit.setToolTip(
                        '%s for branch %s (absolute game folder)'
                        % (config.BRANCH_DIR_KEYS[game], branch))
                    browse = _button(
                        'Browse...',
                        lambda _checked=False, b=branch, g=game:
                            self._browse_branch_dir(b, g),
                        'Choose the %s install folder for branch %s'
                        % (game.upper(), branch))
                    row_layout.addWidget(edit, 1)
                    row_layout.addWidget(browse)
                    table.setCellWidget(row_index, column, container)
                    edits[game] = edit
                edits['rex'].textChanged.connect(self._branch_dir_changed)
                edits['m2ex'].textChanged.connect(self._branch_dir_changed)
                self._branch_rows.append({
                    'branch': str(branch).strip(),
                    'rex_edit': edits['rex'],
                    'm2ex_edit': edits['m2ex'],
                })
            self._resize_branch_table()
        finally:
            self._syncing_branches = False

    def _resize_branch_table(self) -> None:
        """Fit the table height to its rows (scrolls when there are many)."""
        table = getattr(self, 'branch_table', None)
        if table is None:  # pragma: no cover - lazy/early call
            return
        rows = max(1, table.rowCount())
        row_height = table.verticalHeader().defaultSectionSize() or 30
        header_height = table.horizontalHeader().height() or 30
        height = max(84, header_height + rows * row_height + 6)
        table.setFixedHeight(min(height, 250))

    def _load_branch_rows(self, cfg: config.EnvConfig) -> None:
        """Rows: build branches first, then branches only present in the keys."""
        saved = {game: config.parse_branch_dirs(cfg.value(key))
                 for game, key in config.BRANCH_DIR_KEYS.items()}
        branches = config.split_branches(cfg.value('M2TW_BRANCHES'))
        for game in games.GAMES:
            for branch in saved[game]:
                if branch not in branches:
                    branches.append(branch)
        entries = [(branch, saved['rex'].get(branch, ''),
                    saved['m2ex'].get(branch, '')) for branch in branches]
        self._rebuild_branch_table(entries)

    def sync_branches(self, branches) -> None:
        """Re-sync rows with *branches* (lazy, never loses configured folders).

        Rows keep their current folder text; branches in *branches* come first
        in the given order, then rows that are not selected but still have a
        configured folder (so unsaved/existing targets are never dropped).
        Empty rows for unselected branches are removed.  Called from the
        MainWindow after load/save and when the Build tab selection changes.
        """
        table = getattr(self, 'branch_table', None)
        if table is None:  # pragma: no cover - lazy/early call
            return
        wanted: list[str] = []
        for item in branches or ():
            name = str(item or '').strip()
            if name and name not in wanted:
                wanted.append(name)
        current = {row['branch']: (row['rex_edit'].text().strip(),
                                   row['m2ex_edit'].text().strip())
                   for row in self._branch_rows}
        entries = []
        for name in wanted:
            rex_dir, m2ex_dir = current.get(name, ('', ''))
            entries.append((name, rex_dir, m2ex_dir))
        for name, (rex_dir, m2ex_dir) in current.items():
            if name in wanted:
                continue
            if rex_dir or m2ex_dir:
                entries.append((name, rex_dir, m2ex_dir))
        self._rebuild_branch_table(entries)

    def _browse_branch_dir(self, branch: str, game: str) -> None:
        current = self.branch_dir(branch, game)
        start = current or str(paths.home() / 'Games')
        directory = QFileDialog.getExistingDirectory(
            self, 'Choose the %s folder for branch %s' % (game.upper(), branch),
            start)
        if not directory:
            return
        if self.set_branch_dir(branch, game, directory):
            self.win.mark_dirty()

    def _branch_dir_changed(self, *_args) -> None:
        if self._syncing_branches or self.win._loading:
            return
        self.win.mark_dirty()
        # v0.0022: the Headless Tests install-target note lists these folders.
        self.win.sync_game_tests_info()

    def validate_branch_dirs(self) -> list[str]:
        """Human-readable warnings for the current per-branch rows (v0.0017).

        Never raises and never blocks a save: branch names containing ``;``/
        ``=`` cannot be represented in the env format (that row is not written),
        relative folders and Steam-library folders are warned about (the
        launcher/installer remain the enforcing guard), and unsafe roots
        (``/``, ``$HOME``) are flagged too.  Empty rows are fine.
        """
        warnings: list[str] = []
        for row in self._branch_rows:
            branch = row['branch'].strip()
            for game in games.GAMES:
                widget = row['rex_edit'] if game == 'rex' else row['m2ex_edit']
                directory = widget.text().strip()
                if not directory:
                    continue
                label = 'branch %s (%s)' % (branch, game.upper())
                if ';' in branch or '=' in branch:
                    warnings.append(
                        '%s: branch names containing ";" or "=" are unsupported '
                        '(this folder is not saved)' % label)
                    continue
                if ';' in directory:
                    warnings.append(
                        '%s: folder contains ";" and cannot be saved: %s'
                        % (label, directory))
                if not os.path.isabs(directory):
                    warnings.append(
                        '%s: folder is not absolute: %s'
                        % (label, directory))
                if paths.is_steam_path(directory,
                                       steam_libraries=self._steam_libraries):
                    warnings.append(
                        '%s: folder is inside a Steam library (detection-only, '
                        'read-only): %s' % (label, directory))
                elif paths.is_unsafe_install_root(directory):
                    warnings.append(
                        '%s: folder is not a game folder: %s'
                        % (label, directory))
        return warnings

    # -- loading ----------------------------------------------------------
    def load(self, cfg: config.EnvConfig) -> None:
        self.install_after_check.setChecked(cfg.get_bool('M2TW_INSTALL_AFTER_BUILD'))
        index = self.install_mode_combo.findData(cfg.resolved('M2TW_INSTALL_MODE'))
        self.install_mode_combo.setCurrentIndex(index if index >= 0 else 0)
        self.install_root_edit.setText(cfg.resolved('M2TW_INSTALL_ROOT'))
        for game in games.GAMES:
            upper = game.upper()
            self._saved_dirs[game] = cfg.resolved('M2TW_%s_GAME_DIR' % upper).strip()
            self._saved_vanilla[game] = cfg.resolved(
                'M2TW_%s_VANILLA_DIR' % upper).strip()
        self.detect_result = games.DetectResult()
        for game in games.GAMES:
            self._populate_dir_combo(game, selected=self._saved_dirs[game])
            self._populate_vanilla_combo(game, selected=self._saved_vanilla[game])
        self._update_install_buttons()
        self._update_mode_ui()
        # v0.0017: rows come from M2TW_BRANCHES plus the two per-branch keys.
        self._load_branch_rows(cfg)
        self.status_label.setText('')

    def _mode_changed(self, *_args) -> None:
        self._update_mode_ui()
        self.win.mark_dirty()
        self.win.sync_game_tests_info()

    def _update_mode_ui(self) -> None:
        copy_mode = self.install_mode() == 'copy'
        for game in games.GAMES:
            row = self._rows[game]
            row['vanilla_combo'].setEnabled(copy_mode)
            row['vanilla_browse'].setEnabled(copy_mode)

    def _dir_changed(self, game: str) -> None:
        self.win.mark_dirty()
        self._update_install_buttons()
        self.win.sync_game_tests_info()

    def _vanilla_changed(self, game: str) -> None:
        self.win.mark_dirty()

    def _changed(self, *_args) -> None:
        self.win.mark_dirty()
        self.win.sync_game_tests_info()

    # -- combo population -------------------------------------------------
    def _current_dir(self, game: str) -> str:
        combo = self._rows[game]['combo']
        value = combo.currentData()
        return str(value) if value else ''

    def _current_vanilla(self, game: str) -> str:
        combo = self._rows[game]['vanilla_combo']
        value = combo.currentData()
        return str(value) if value else ''

    def _populate_dir_combo(self, game: str, selected: str | None = None) -> None:
        combo = self._rows[game]['combo']
        candidates = self.detect_result.candidates(game)
        if selected is None:
            selected = combo.currentData() or self._saved_dirs.get(game, '')
        saved = str(selected or '')
        combo.blockSignals(True)
        model = QStandardItemModel(combo)
        placeholder = QStandardItem('(not selected)')
        placeholder.setData(None, Qt.UserRole)
        model.appendRow(placeholder)
        known = set()
        for candidate in candidates:
            item = QStandardItem(candidate.display)
            item.setData(candidate.path, Qt.UserRole)
            item.setToolTip(candidate.path)
            if not candidate.writable:
                item.setFlags(Qt.NoItemFlags)
            model.appendRow(item)
            known.add(candidate.path)
        if saved and saved not in known:
            item = QStandardItem('%s  [configured]' % saved)
            item.setData(saved, Qt.UserRole)
            item.setToolTip(saved)
            model.appendRow(item)
        combo.setModel(model)
        index = combo.findData(saved) if saved else 0
        combo.setCurrentIndex(index if index >= 0 else 0)
        combo.blockSignals(False)

    def _populate_vanilla_combo(self, game: str, selected: str | None = None) -> None:
        combo = self._rows[game]['vanilla_combo']
        candidates = self.detect_result.vanilla_candidates(game)
        if selected is None:
            selected = combo.currentData() or self._saved_vanilla.get(game, '')
        saved = str(selected or '')
        combo.blockSignals(True)
        model = QStandardItemModel(combo)
        placeholder = QStandardItem('(auto-detect / not set)')
        placeholder.setData(None, Qt.UserRole)
        model.appendRow(placeholder)
        known = set()
        for candidate in candidates:
            item = QStandardItem('%s  [%s]' % (candidate.path, candidate.kind))
            item.setData(candidate.path, Qt.UserRole)
            item.setToolTip(candidate.path)
            model.appendRow(item)
            known.add(candidate.path)
        if saved and saved not in known:
            item = QStandardItem('%s  [configured]' % saved)
            item.setData(saved, Qt.UserRole)
            item.setToolTip(saved)
            model.appendRow(item)
        combo.setModel(model)
        index = combo.findData(saved) if saved else 0
        combo.setCurrentIndex(index if index >= 0 else 0)
        combo.blockSignals(False)

    def _rebuild_combos(self) -> None:
        for game in games.GAMES:
            self._populate_dir_combo(game)
            self._populate_vanilla_combo(game)
        self._update_install_buttons()

    def _update_install_buttons(self) -> None:
        available = self.win.games_bridge.available
        for game in games.GAMES:
            row = self._rows[game]
            path = self._current_dir(game)
            row['install_button'].setEnabled(bool(path) and available
                                             and not self._busy)
        if not available:
            self.detect_status.setText(
                'game-dir tool not available yet: %s'
                % self.win.games_bridge.script)
            self.detect_button.setEnabled(False)

    # -- public getters ---------------------------------------------------
    def install_after(self) -> bool:
        return self.install_after_check.isChecked()

    def install_mode(self) -> str:
        return str(self.install_mode_combo.currentData() or 'copy')

    def install_root(self) -> str:
        return self.install_root_edit.text().strip()

    def selected_dir(self, game: str) -> str:
        return self._current_dir(game)

    def selected_vanilla(self, game: str) -> str:
        return self._current_vanilla(game)

    # -- detect -----------------------------------------------------------
    def detect(self) -> None:
        bridge = self.win.games_bridge
        if not bridge.available:
            self.win.info('Not available yet', bridge.missing_reason)
            return
        self._busy = True
        self.detect_button.setEnabled(False)
        self.progress.setVisible(True)
        self.detect_status.setText('scanning game folders (read-only)...')
        self.win.start_capture(bridge.detect_argv(), {}, self._on_detect,
                               timeout=180.0)

    def _on_detect(self, result: runner.CommandResult) -> None:
        self._busy = False
        self.detect_button.setEnabled(True)
        self.progress.setVisible(False)
        payload, error = _parse_json(result.stdout)
        if payload is None:
            self.detect_status.setText('detection failed: %s' % result.describe())
            self.win.warn('Game folder detection failed',
                          '%s\n\n%s' % (result.describe(), result.tail(lines=10)))
            return
        self.detect_result = games.parse_detect(payload)
        self._steam_libraries = list(self.detect_result.steam_libraries)
        self._rebuild_combos()
        self.detect_status.setText(self.detect_result.summary)
        self.status_label.setText(
            'Detected folders: steam entries are read-only and shown disabled.')

    # -- browse -----------------------------------------------------------
    def _browse_install_root(self) -> None:
        start = self.install_root_edit.text().strip() or str(paths.home())
        path = QFileDialog.getExistingDirectory(self, 'Choose install root', start)
        if path:
            self.install_root_edit.setText(path)
            self.win.mark_dirty()

    def _browse_dir(self, game: str) -> None:
        start = self._current_dir(game) or str(paths.home() / 'Games')
        path = QFileDialog.getExistingDirectory(
            self, 'Choose the %s game folder' % game.upper(), start)
        if not path:
            return
        self._saved_dirs[game] = path
        self._populate_dir_combo(game, selected=path)
        self._update_install_buttons()
        self.win.mark_dirty()
        if paths.is_steam_path(path, steam_libraries=self._steam_libraries):
            self.status_label.setText(
                'That folder is inside a Steam library; it can only be used as a '
                'base copy source, never as an install target.')

    def _browse_vanilla(self, game: str) -> None:
        start = self._current_vanilla(game) or str(paths.home() / 'Games')
        path = QFileDialog.getExistingDirectory(
            self, 'Choose the vanilla base copy for %s' % game.upper(), start)
        if not path:
            return
        self._saved_vanilla[game] = path
        self._populate_vanilla_combo(game, selected=path)
        self.win.mark_dirty()

    # -- install ----------------------------------------------------------
    def install_now(self, game: str) -> None:
        bridge = self.win.games_bridge
        if not bridge.available:
            self.win.info('Not available yet', bridge.missing_reason)
            return
        if not self.win.save_settings(quiet=True):
            return
        path = self._current_dir(game)
        candidate = self.detect_result.candidate_for(game, path) if path else None
        if candidate is not None and not candidate.writable:
            self.win.warn('Read-only target',
                          'This folder is a Steam library (or otherwise '
                          'read-only) and can never be an install target:\n%s'
                          % path)
            return
        error = games.safe_install_target(
            path, extra_roots=(), steam_libraries=self._steam_libraries,
            require_exists=True)
        if error:
            self.win.warn('Cannot install there', error)
            return
        copy_from = ''
        if self.install_mode() == 'copy':
            copy_from = self._current_vanilla(game)
        try:
            preview_argv = bridge.install_argv(game, path, run='latest',
                                              copy_from=copy_from, dry_run=True)
        except ValueError as exc:
            self.win.warn('Cannot install there', str(exc))
            return
        self._pending_from_widgets(game)
        self._set_game_busy(game, True, 'preparing install preview...')
        self.win.start_capture(preview_argv, {}, self._on_preview,
                               timeout=300.0)

    def _on_preview(self, result: runner.CommandResult) -> None:
        self._clear_busy()
        if not result.ok:
            self.win.warn('Install preview failed',
                          '%s\n\n%s' % (result.describe(), result.tail(lines=10)))
            return
        payload, error = _parse_json(result.stdout)
        game = getattr(self, '_pending_game', None)
        path = getattr(self, '_pending_path', None)
        copy_from = getattr(self, '_pending_copy_from', '')
        install_env: dict[str, str] = {}
        if payload is None:
            preview = result.stdout.strip() or result.stderr.strip()
            if not preview:
                self.win.warn('Install preview returned nothing', error)
                return
            summary = preview
            detail = preview
            check = None
            if not self.win.confirm(
                    'Install the latest build?',
                    'Dry-run preview (nothing has been installed yet):\n\n'
                    + summary, detail=detail):
                return
        else:
            summary = self._preview_summary(payload)
            detail = _pretty_json(payload)
            copy_from_size = 0
            if not payload.get('required_bytes') and copy_from:
                try:
                    copy_from_size = space.directory_size_bytes(copy_from) or 0
                except Exception:  # pragma: no cover - defensive
                    copy_from_size = 0
            check = space.install_space_check(payload, path or '',
                                              copy_from_size=copy_from_size)
            summary = summary + '\n\n' + check.text
            detail = detail + '\n\nTarget-space check:\n' + check.text
            self.status_label.setText(check.summary())
            if check.known and not check.ok:
                self.win.statusBar().showMessage(
                    'WARNING: not enough target free space for this install.', 8000)
                if not self.win.confirm_guard(
                        'Not enough target space?',
                        'The target filesystem may not have enough free space '
                        'for this install.\n\n' + check.text,
                        detail=detail,
                        yes_label='Install anyway'):
                    self.status_label.setText(
                        'Install cancelled: not enough target free space.')
                    self.win.statusBar().showMessage(
                        'Install cancelled: not enough free space in the target '
                        'folder.', 8000)
                    return
                install_env['M2TW_INSTALL_ALLOW_LOW_SPACE'] = '1'
                self.status_label.setText(
                    'Installing anyway: the installer space guard is overridden '
                    '(M2TW_INSTALL_ALLOW_LOW_SPACE=1).')
            else:
                if not self.win.confirm(
                        'Install the latest build?',
                        'Dry-run preview (nothing has been installed yet):\n\n'
                        + summary, detail=detail):
                    return
        if not game or not path:
            return
        bridge = self.win.games_bridge
        try:
            argv = bridge.install_argv(game, path, run='latest',
                                       copy_from=copy_from, dry_run=False)
        except ValueError as exc:
            self.win.warn('Cannot install', str(exc))
            return
        self._set_game_busy(game, True, 'installing... (this can take a while)')
        self.win.start_capture(argv, install_env, self._on_install_done,
                               timeout=1800.0)

    def _pending_from_widgets(self, game: str) -> None:
        self._pending_game = game
        self._pending_path = self._current_dir(game)
        self._pending_copy_from = (self._current_vanilla(game)
                                   if self.install_mode() == 'copy' else '')

    def _preview_summary(self, payload: dict) -> str:
        lines: list[str] = []
        if isinstance(payload, dict):
            for label, key in (('game', 'game'), ('target folder', 'dir'),
                               ('run', 'run_id'), ('branch', 'branch'),
                               ('commit', 'commit'), ('package', 'package')):
                if payload.get(key) not in (None, ''):
                    lines.append('%s: %s' % (label, payload.get(key)))
            package_size = payload.get('package_size', payload.get('package_bytes'))
            if package_size is not None:
                try:
                    lines.append('package size: %s'
                                 % paths.format_bytes(package_size))
                except (TypeError, ValueError):
                    lines.append('package size: %s' % package_size)
            extracted = payload.get('extracted_bytes')
            if extracted is not None:
                try:
                    lines.append('uncompressed: %s' % paths.format_bytes(extracted))
                except (TypeError, ValueError):
                    lines.append('uncompressed: %s' % extracted)
            if payload.get('copy_from'):
                lines.append('base copy source: %s' % payload.get('copy_from'))
            files = payload.get('files')
            if files is not None:
                lines.append('files: %s' % files)
            normalized = payload.get('normalized')
            if normalized:
                lines.append('case-normalized paths: %s' % ', '.join(
                    str(item) for item in normalized[:6]))
        if not lines:
            lines.append(_pretty_json(payload))
        lines.append('')
        lines.append('The real install runs the same command without --dry-run.')
        return '\n'.join(lines)

    def _set_game_busy(self, game: str, busy: bool, message: str = '') -> None:
        self._busy = busy
        self.progress.setVisible(busy)
        self.detect_button.setEnabled(not busy)
        row = self._rows[game]
        row['status'].setText(message)
        row['install_button'].setEnabled(not busy)
        self._update_install_buttons()

    def _clear_busy(self) -> None:
        self._busy = False
        self.progress.setVisible(False)
        self.detect_button.setEnabled(self.win.games_bridge.available)
        for game in games.GAMES:
            self._rows[game]['status'].setText('')
        self._update_install_buttons()

    def _on_install_done(self, result: runner.CommandResult) -> None:
        self._clear_busy()
        if not result.ok:
            self.win.warn('Install failed',
                          '%s\n\n%s' % (result.describe(), result.tail(lines=12)))
            return
        payload, _error = _parse_json(result.stdout)
        if payload:
            text = ('Installed %s build.\n\n%s'
                    % (str(payload.get('game') or '').upper(),
                       self._preview_summary(payload)))
        else:
            text = result.stdout.strip() or 'Install finished.'
        self.win.info('Install finished', text)


# ---------------------------------------------------------------------------
# Tab 5: Headless Tests (v0.0022)
# ---------------------------------------------------------------------------
class GameTestsTab(QWidget):
    """Opt-in headless REX/M2EX game-load tests after a successful build+install.

    The tab only edits the launcher settings (``M2TW_HEADLESS_TESTS`` plus the
    eight ``M2TW_HEADLESS_TEST_*`` values through :mod:`config`); the launcher
    runs the tests after a successful build that installed the build into a
    game folder and reports a failed test as a warning.  Nothing here starts a
    process: the tab is inert and only writes settings.
    """

    def __init__(self, win: MainWindow):
        super().__init__()
        self.win = win

        layout = QVBoxLayout(self)
        self.intro_label = _muted(
            'Headless REX/M2EX game-load tests can run after a successful build '
            'that installed the build into a game folder (the global "install '
            'after build" option or a per-branch install folder on the Games '
            'tab). They are off by default; a failing test is only a warning, '
            'so it never changes the build or publish result. Linux only: '
            'Steam must be running, and Proton plus Xvfb are required (the '
            'launcher uses a private Xvfb display, never the desktop).')
        layout.addWidget(self.intro_label)

        self.enabled_check = QCheckBox(
            'Run headless game-load tests after a successful build + install')
        self.enabled_check.setToolTip(
            'M2TW_HEADLESS_TESTS (master switch, default 0 = off). The other '
            'test values below are ignored while it is off.')
        self.enabled_check.stateChanged.connect(self._changed)
        layout.addWidget(self.enabled_check)

        games_box = QGroupBox('Games')
        games_row = QHBoxLayout(games_box)
        self.game_checks: dict[str, QCheckBox] = {}
        for game in config.TEST_GAMES:
            check = QCheckBox(game.upper())
            check.setToolTip('%s — %s (M2TW_HEADLESS_TEST_GAMES)'
                             % (game.upper(), games.GAME_TITLES[game]))
            check.stateChanged.connect(self._changed)
            games_row.addWidget(check)
            self.game_checks[game] = check
        games_row.addStretch(1)
        layout.addWidget(games_box)

        tests_box = QGroupBox('Tests')
        tests_row = QHBoxLayout(tests_box)
        self.case_checks: dict[str, QCheckBox] = {}
        for case, label in HEADLESS_TEST_CASE_LABELS:
            check = QCheckBox(label)
            check.setToolTip('%s (M2TW_HEADLESS_TEST_CASES)' % case)
            check.stateChanged.connect(self._changed)
            tests_row.addWidget(check)
            self.case_checks[case] = check
        tests_row.addStretch(1)
        layout.addWidget(tests_box)

        options_box = QGroupBox('Test options')
        options_form = QFormLayout(options_box)
        self.campaign_edit = QLineEdit()
        self.campaign_edit.setPlaceholderText('imperial_campaign')
        self.campaign_edit.setToolTip(
            'M2TW_HEADLESS_TEST_CAMPAIGN — campaign used by the campaign test')
        self.campaign_edit.textChanged.connect(self._changed)
        self.battle_edit = QLineEdit()
        self.battle_edit.setPlaceholderText('engine default')
        self.battle_edit.setToolTip(
            'M2TW_HEADLESS_TEST_BATTLE — battle name override (empty = engine '
            'default: REX "custom/Battle_of_Asculum", M2EX "custom/agincourt")')
        self.battle_edit.textChanged.connect(self._changed)
        self.mod_edit = QLineEdit()
        self.mod_edit.setPlaceholderText('data (game data folder)')
        self.mod_edit.setToolTip(
            'M2TW_HEADLESS_TEST_MOD — mod folder loaded by the tests; the default "data" loads the game\'s own data folder as a mod (set e.g. mods/R2 for a modded install)')
        self.mod_edit.textChanged.connect(self._changed)
        self.timeout_spin = _spin(
            0, 3600, 0,
            'M2TW_HEADLESS_TEST_TIMEOUT — per-test timeout in seconds '
            '(0 = built-in default of 90/150/150 s)')
        self.timeout_spin.setSuffix(' s')
        self.timeout_spin.valueChanged.connect(self._changed)
        self.out_root_edit = QLineEdit()
        self.out_root_edit.setPlaceholderText(
            'default state folder (game-tests/<UTC>)')
        self.out_root_edit.setToolTip(
            'M2TW_HEADLESS_TEST_OUT_ROOT — parent folder for the test logs '
            '(empty = launcher default)')
        self.out_root_edit.textChanged.connect(self._changed)
        out_root_row = QHBoxLayout()
        out_root_row.addWidget(self.out_root_edit, 1)
        out_root_row.addWidget(_button(
            'Browse...', self._browse_out_root,
            'Choose the parent folder for the headless-test logs'))
        self.display_edit = QLineEdit()
        self.display_edit.setPlaceholderText('private Xvfb')
        self.display_edit.setToolTip(
            'M2TW_HEADLESS_TEST_DISPLAY — existing X display to reuse '
            '(empty = private Xvfb display)')
        self.display_edit.textChanged.connect(self._changed)
        options_form.addRow('Campaign name', self.campaign_edit)
        options_form.addRow('Battle name', self.battle_edit)
        options_form.addRow('Mod path', self.mod_edit)
        options_form.addRow('Per-test timeout', self.timeout_spin)
        options_form.addRow('Output root', out_root_row)
        options_form.addRow('X display', self.display_edit)
        layout.addWidget(options_box)

        # Read-only info: the game folders the launcher would test (global
        # install targets and per-branch folders).  Refreshed by the window
        # after the Games tab loads/changes and after a save.
        self.install_dirs_label = _muted('')
        layout.addWidget(self.install_dirs_label)

        self.status_label = _muted('')
        layout.addWidget(self.status_label)
        layout.addStretch(1)

        self.sync_install_dirs()

    # -- loading / state --------------------------------------------------
    def load(self, cfg: config.EnvConfig) -> None:
        """Load the nine headless-test values from *cfg* (defaults applied)."""
        self.enabled_check.setChecked(cfg.get_bool('M2TW_HEADLESS_TESTS'))
        selected_games = config.parse_test_list(
            cfg.value('M2TW_HEADLESS_TEST_GAMES'), config.TEST_GAMES)
        for game, check in self.game_checks.items():
            check.setChecked(game in selected_games)
        selected_cases = config.parse_test_list(
            cfg.value('M2TW_HEADLESS_TEST_CASES'), config.TEST_CASES)
        for case, check in self.case_checks.items():
            check.setChecked(case in selected_cases)
        self.campaign_edit.setText(cfg.resolved('M2TW_HEADLESS_TEST_CAMPAIGN'))
        self.battle_edit.setText(cfg.resolved('M2TW_HEADLESS_TEST_BATTLE'))
        self.mod_edit.setText(cfg.resolved('M2TW_HEADLESS_TEST_MOD'))
        self.timeout_spin.setValue(
            cfg.get_int('M2TW_HEADLESS_TEST_TIMEOUT', 0, 0, 3600))
        self.out_root_edit.setText(cfg.resolved('M2TW_HEADLESS_TEST_OUT_ROOT'))
        self.display_edit.setText(cfg.resolved('M2TW_HEADLESS_TEST_DISPLAY'))
        self.sync_install_dirs()

    def state(self) -> dict[str, str]:
        """The nine managed env values for :meth:`MainWindow._gather_state`."""
        timeout = self.timeout_seconds()
        return {
            'M2TW_HEADLESS_TESTS': '1' if self.enabled() else '0',
            'M2TW_HEADLESS_TEST_GAMES': config.format_test_list(
                self.selected_games(), config.TEST_GAMES),
            'M2TW_HEADLESS_TEST_CASES': config.format_test_list(
                self.selected_cases(), config.TEST_CASES),
            'M2TW_HEADLESS_TEST_CAMPAIGN': self.campaign_name(),
            'M2TW_HEADLESS_TEST_BATTLE': self.battle_name(),
            'M2TW_HEADLESS_TEST_MOD': self.mod_path(),
            'M2TW_HEADLESS_TEST_TIMEOUT': str(timeout) if timeout > 0 else '',
            'M2TW_HEADLESS_TEST_OUT_ROOT': self.output_root(),
            'M2TW_HEADLESS_TEST_DISPLAY': self.display(),
        }

    def game_tests_state(self) -> dict[str, str]:
        """Alias for :meth:`state` (contract wording / test readability)."""
        return self.state()

    # -- inspection helpers (used by tests) -------------------------------
    def enabled(self) -> bool:
        return self.enabled_check.isChecked()

    def selected_games(self) -> list[str]:
        """Selected games in canonical order (``rex`` then ``m2ex``)."""
        return [game for game in config.TEST_GAMES
                if self.game_checks[game].isChecked()]

    def selected_cases(self) -> list[str]:
        """Selected tests in canonical order (menu, campaign, battle)."""
        return [case for case in config.TEST_CASES
                if self.case_checks[case].isChecked()]

    def campaign_name(self) -> str:
        return self.campaign_edit.text().strip()

    def battle_name(self) -> str:
        return self.battle_edit.text().strip()

    def mod_path(self) -> str:
        return self.mod_edit.text().strip()

    def timeout_seconds(self) -> int:
        """Per-test timeout in seconds; 0 means "use the built-in default"."""
        return int(self.timeout_spin.value())

    def output_root(self) -> str:
        return self.out_root_edit.text().strip()

    def display(self) -> str:
        return self.display_edit.text().strip()

    # -- install targets (read-only info) ---------------------------------
    def install_targets(self, game: str) -> list[str]:
        """Friendly descriptions of the folders the tests would run against.

        Mirrors the launcher: a per-branch install folder for the built branch
        always counts; the global target counts when "install after build" is
        on (in copy mode an empty global target falls back to
        ``M2TW_INSTALL_ROOT/<game>``).  Returns ``[]`` when nothing would be
        installed (the launcher then warns and skips the tests).
        """
        targets: list[str] = []
        games_tab = getattr(self.win, 'games_tab', None)
        if games_tab is None or game not in games.GAMES:
            return targets
        try:
            for branch, directory in sorted(games_tab.branch_dirs(game).items()):
                targets.append('branch %s: %s' % (branch, directory))
            if games_tab.install_after():
                directory = games_tab.selected_dir(game)
                if not directory and games_tab.install_mode() == 'copy':
                    root = games_tab.install_root()
                    if root:
                        directory = os.path.join(root, game)
                if directory:
                    targets.append('global auto-install: %s' % directory)
        except Exception:  # pragma: no cover - defensive read-only refresh
            return targets
        return targets

    def sync_install_dirs(self) -> None:
        """Refresh the read-only install-target note + validation label."""
        lines: list[str] = []
        try:
            for game in config.TEST_GAMES:
                title = game.upper()
                targets = self.install_targets(game)
                if not self.game_checks[game].isChecked():
                    lines.append('%s: not selected above.' % title)
                elif targets:
                    lines.append('%s: %s' % (title, '; '.join(targets)))
                else:
                    lines.append(
                        '%s: no install target — enable "Install after build" '
                        'on the Games tab or set a per-branch install folder.'
                        % title)
            text = ('Tests run against the build installed into:\n  '
                    + '\n  '.join(lines)
                    + '\nPer-branch install folders also count: each built '
                      'branch tests the games it installed.')
        except Exception:  # pragma: no cover - defensive UI refresh
            text = 'Tests run against the build installed into: (unavailable)'
        self.install_dirs_label.setText(text)
        self.refresh_validation()

    # -- validation (advisory only) ---------------------------------------
    def validation_warnings(self) -> list[str]:
        """Human-readable warnings; empty when the set-up is usable.

        The master switch off means the launcher ignores everything, so no
        warning is reported then.  These warnings are advisory: saving is
        never blocked (the launcher only warns and skips the tests).
        """
        warnings: list[str] = []
        if not self.enabled():
            return warnings
        if not self.selected_games():
            warnings.append('tests are enabled but no game is selected '
                            '(M2TW_HEADLESS_TEST_GAMES is empty)')
        if not self.selected_cases():
            warnings.append('tests are enabled but no test is selected '
                            '(M2TW_HEADLESS_TEST_CASES is empty)')
        missing_targets = [game.upper() for game in self.selected_games()
                           if not self.install_targets(game)]
        if missing_targets:
            warnings.append(
                'no install target for %s: enable "Install after build" on '
                'the Games tab or set a per-branch install folder (the '
                'launcher would warn and skip the tests)'
                % ', '.join(missing_targets))
        return warnings

    def refresh_validation(self) -> list[str]:
        """Refresh :attr:`status_label`; return the current warnings."""
        try:
            warnings = self.validation_warnings()
        except Exception:  # pragma: no cover - defensive UI refresh
            warnings = []
        if warnings:
            self.status_label.setText(
                'WARNING: %s (the settings are saved anyway; the launcher '
                'only warns and skips the tests).' % '; '.join(warnings))
        else:
            self.status_label.setText('')
        return warnings

    # -- slots ------------------------------------------------------------
    def _changed(self, *_args) -> None:
        self.win.mark_dirty()
        self.sync_install_dirs()

    def _browse_out_root(self) -> None:
        start = self.out_root_edit.text().strip() or str(paths.home())
        directory = QFileDialog.getExistingDirectory(
            self, 'Choose the headless-test output folder', start)
        if directory:
            self.out_root_edit.setText(directory)
            self.win.mark_dirty()


# ---------------------------------------------------------------------------
# Tab 6: Dependencies
# ---------------------------------------------------------------------------
class DependenciesTab(QWidget):
    def __init__(self, win: MainWindow):
        super().__init__()
        self.win = win
        self._check: deps.DepsCheck | None = None
        self._plan: deps.DepsPlan | None = None
        self._busy = False
        self._loaded = False
        self._space_plan: space.SpacePlan | None = None
        self._space_loading = False

        layout = QVBoxLayout(self)
        top = QHBoxLayout()
        top.addWidget(_label('Profile:'))
        self.profile_combo = _combo(PROFILE_OPTIONS, tooltip='m2tw-deps.sh --profile')
        self.profile_combo.currentIndexChanged.connect(self._profile_changed)
        self.refresh_button = _button('Check dependencies', self.refresh,
                                      'm2tw-deps.sh check/plan --json (read-only)')
        self.install_button = _button(
            'Install missing...', self.install_missing,
            'm2tw-deps.sh install --yes --gui (asks for your password via pkexec)')
        top.addWidget(self.profile_combo)
        top.addWidget(self.refresh_button)
        top.addWidget(self.install_button)
        top.addStretch(1)
        self.progress = QProgressBar()
        self.progress.setRange(0, 0)
        self.progress.setMaximumWidth(160)
        self.progress.setVisible(False)
        top.addWidget(self.progress)
        layout.addLayout(top)

        self.status_label = _muted('Not checked yet.')
        layout.addWidget(self.status_label)

        self.table = _table(('Status', 'Command', 'Packages', 'Download',
                             'Installed', 'Reason / note'),
                            stretch_columns=(2, 5), right_columns=(3, 4))
        self.table.setMinimumHeight(200)
        layout.addWidget(self.table, 1)

        self.summary_label = _muted('')
        layout.addWidget(self.summary_label)
        self.space_label = _muted('')
        layout.addWidget(self.space_label)
        self.note_label = _muted(
            'Download and installed sizes are approximate estimates reported by '
            'apt-get --print-uris (or a similar package-manager plan); the real '
            'size can change when packages are updated.')
        layout.addWidget(self.note_label)

        behaviour_row = QHBoxLayout()
        behaviour_row.addWidget(_label('If the launcher finds required tools missing:'))
        self.missing_combo = _combo(INSTALL_MISSING_OPTIONS,
                                    tooltip='M2TW_INSTALL_MISSING (prompt|yes|no)')
        self.missing_combo.currentIndexChanged.connect(self._changed)
        behaviour_row.addWidget(self.missing_combo)
        behaviour_row.addStretch(1)
        layout.addLayout(behaviour_row)

        log_box = QGroupBox('Installation output')
        log_layout = QVBoxLayout(log_box)
        self.log = LogPane(max_blocks=4000)
        self.log.setMinimumHeight(90)
        log_layout.addWidget(self.log)
        layout.addWidget(log_box)

    # -- state ------------------------------------------------------------
    def load(self, cfg: config.EnvConfig) -> None:
        index = self.missing_combo.findData(cfg.resolved('M2TW_INSTALL_MISSING'))
        self.missing_combo.setCurrentIndex(index if index >= 0 else 0)
        self._loaded = False
        self._check = None
        self._plan = None
        self._space_plan = None
        self.space_label.setText('')
        self._clear_table()
        if not self.win.deps_bridge.available:
            self.status_label.setText(
                'Dependency manager not available yet: %s'
                % self.win.deps_bridge.script)
            self.refresh_button.setEnabled(False)
            self.install_button.setEnabled(False)
            self._fill_unavailable()
        else:
            self.status_label.setText('Click "Check dependencies" to detect tools.')
            self.refresh_button.setEnabled(True)
            self.install_button.setEnabled(False)

    def install_missing_mode(self) -> str:
        return str(self.missing_combo.currentData() or 'prompt')

    def profile(self) -> str:
        return str(self.profile_combo.currentData() or 'host')

    def _changed(self, *_args) -> None:
        self.win.mark_dirty()

    def _profile_changed(self, *_args) -> None:
        self._loaded = False
        if self.win.deps_bridge.available:
            self.refresh()

    def on_activated(self) -> None:
        if self._loaded or self._busy:
            return
        if self.win.deps_bridge.available:
            self.refresh()

    def _fill_unavailable(self) -> None:
        _fill_table(self.table, [[
            'not available', 'm2tw-deps.sh', '—', '—', '—',
            'workstream tool-core owns launcher/m2tw-deps.sh',
        ]])
        self.summary_label.setText('')
        self.install_button.setEnabled(False)

    def _clear_table(self) -> None:
        self.table.setRowCount(0)

    def _set_busy(self, busy: bool, message: str = '') -> None:
        self._busy = busy
        self.refresh_button.setEnabled(not busy)
        self.install_button.setEnabled(not busy and bool(
            self._check and self._check.required_missing))
        self.progress.setVisible(busy)
        if message:
            self.status_label.setText(message)

    # -- check/plan chain -------------------------------------------------
    def refresh(self) -> None:
        self.refresh_space_plan()
        bridge = self.win.deps_bridge
        if self._busy:
            return
        if not bridge.available:
            self._fill_unavailable()
            self.status_label.setText(
                'Dependency manager not available yet: %s' % bridge.script)
            return
        profile = self.profile()
        self._set_busy(True, 'checking dependencies...')
        self._check = None
        self._plan = None
        self.win.start_capture(bridge.check_argv(profile), {}, self._on_check,
                               timeout=120.0)

    def _on_check(self, result: runner.CommandResult) -> None:
        # The CLI exits 1 when dependencies are missing but still prints JSON;
        # parse first and only treat unparsable output as a hard failure.
        payload, error = _parse_json(result.stdout)
        if payload is None:
            self._set_busy(False)
            self._clear_table()
            self.status_label.setText('dependency check failed: %s' % result.describe())
            self.win.warn('Dependency check failed',
                          '%s\n\n%s' % (result.describe(), result.tail(lines=10)))
            return
        if not result.ok:
            self.log.line('[gui] m2tw-deps.sh reported missing dependencies '
                          '(exit %s); showing the planned install.' % result.returncode)
        profile = self.profile()
        self._check = deps.parse_check(payload, profile)
        self._set_busy(True, 'estimating download/installed sizes...')
        self.win.start_capture(self.win.deps_bridge.plan_argv(profile), {},
                               self._on_plan, timeout=180.0)

    def _on_plan(self, result: runner.CommandResult) -> None:
        self._set_busy(False)
        payload, error = _parse_json(result.stdout)
        if payload is not None:
            self._plan = deps.parse_plan(payload, self.profile())
            if self._plan.check.present or self._plan.check.missing:
                self._check = self._plan.check
        else:
            self.log.line('[gui] size estimate unavailable: the plan output could '
                          'not be parsed (%s); package list shown without sizes.'
                          % error)
        self._populate()
        self._loaded = True

    def _populate(self) -> None:
        check = self._check
        plan = self._plan
        if check is None:
            self._clear_table()
            return
        rows = []
        for name in check.present:
            rows.append(['present', name, '—', '—', '—', 'installed'])
        for entry in check.missing:
            rows.append([
                'missing', entry.command, entry.package_text,
                self._entry_download(entry), self._entry_install(entry),
                entry.reason or ('required' if entry.required else 'optional'),
            ])
        for entry in check.missing_optional:
            rows.append([
                'optional', entry.command, entry.package_text,
                self._entry_download(entry), self._entry_install(entry),
                entry.reason or 'optional (nice to have)',
            ])
        _fill_table(self.table, rows)
        self.install_button.setEnabled(bool(check.required_missing) and not self._busy)

        has_missing = bool(check.required_missing or check.missing_optional)
        if not has_missing:
            parts = ['Nothing to install',
                     'present: %d' % len(check.present)]
            if plan is not None and plan.source:
                parts.append('plan source: %s' % plan.source)
            self.summary_label.setText('; '.join(parts) + '.')
            self.status_label.setText('All required and optional tools are present.')
            self._update_space_summary()
            return

        parts = ['Required missing: %d' % len(check.required_missing),
                 'optional missing: %d' % len(check.missing_optional),
                 'present: %d' % len(check.present)]
        if plan is not None:
            if plan.packages:
                parts.append('packages to install: %s' % ', '.join(plan.packages))
            if plan.estimate_available:
                parts.append('estimated total download ~%s, installed ~%s'
                             % (paths.format_bytes(plan.download_bytes),
                                paths.format_bytes(plan.install_bytes)))
                if plan.source:
                    parts.append('source: %s' % plan.source)
            else:
                parts.append('size estimate unavailable on this system')
            if plan.notes:
                parts.append('notes: %s' % '; '.join(plan.notes[:3]))
        self.summary_label.setText('; '.join(parts) + '.')
        if check.ok and not check.required_missing:
            self.status_label.setText('All required tools are present '
                                      '(some optional tools are missing).')
        elif check.ok:
            self.status_label.setText('Some optional tools are missing.')
        else:
            self.status_label.setText('Required tools are missing — see the table.')
        self._update_space_summary()

    # -- combined dependency + build space -------------------------------
    def refresh_space_plan(self) -> None:
        if self._space_loading:
            return
        self._space_loading = True
        self.win.fetch_space_plan(self._on_space_plan, timeout=300.0)

    def _on_space_plan(self, plan, error: str) -> None:
        self._space_loading = False
        self._space_plan = plan
        if plan is None:
            self.space_label.setToolTip(error or '')
        self._update_space_summary()

    def _update_space_summary(self) -> None:
        check = self._check
        dep_plan = self._plan
        parts: list[str] = []
        dep_download = None
        dep_install = None
        if check is not None:
            if check.required_missing or check.missing_optional:
                if dep_plan is not None and dep_plan.estimate_available:
                    dep_download = dep_plan.download_bytes
                    dep_install = dep_plan.install_bytes
                    parts.append('dependency install: download ~%s, installed ~%s'
                                 % (paths.format_bytes(dep_download),
                                    paths.format_bytes(dep_install)))
                else:
                    parts.append('dependency install: size estimate unavailable')
            else:
                parts.append('dependencies: nothing to install')
        plan = self._space_plan
        warning = False
        if plan is not None and plan.has_host_numbers:
            build_need = plan.required_host_bytes
            parts.append('estimated build space (host): ~%s'
                         % paths.format_bytes(build_need))
            available = plan.host_available_bytes
            if available is not None:
                parts.append('host free ~%s' % paths.format_bytes(available))
                dep_need = ((dep_download or 0) + (dep_install or 0))
                if dep_need:
                    total = dep_need + build_need
                    parts.append('total estimated need ~%s vs free ~%s'
                                 % (paths.format_bytes(total),
                                    paths.format_bytes(available)))
                    if total > available:
                        warning = True
                        parts.append('WARNING: theoretically not enough free '
                                     'space (shortfall ~%s)'
                                     % paths.format_bytes(total - available))
                projected = available - build_need - (dep_download or 0) - (dep_install or 0)
                parts.append('projected free after a build ~%s'
                             % paths.format_bytes(max(0, projected)))
            if plan.guest is not None:
                parts.append('guest build ~%s'
                             % paths.format_bytes(
                                 plan.guest.estimated_required_bytes))
            if not plan.ok:
                warning = True
            self.space_label.setToolTip(plan.detail_text())
        elif plan is None:
            parts.append('estimated build space unavailable until the launcher '
                         'supports --space-plan')
            self.space_label.setToolTip('')
        if not parts:
            self.space_label.setText('')
        else:
            text = '; '.join(parts) + '.'
            if warning:
                text = 'WARNING: ' + text
            self.space_label.setText(text)
        self.space_label.setStyleSheet('color: #a03000;' if warning else 'color: #666666;')

    def _entry_download(self, entry: deps.DepEntry) -> str:
        plan = self._plan
        if plan is None:
            return '—'
        detail = plan.detail_for(entry.command)
        if detail is not None:
            value = detail.get('download_bytes', 0)
            return paths.format_bytes(value) if value else '—'
        if entry.download_bytes:
            return paths.format_bytes(entry.download_bytes)
        return '—'

    def _entry_install(self, entry: deps.DepEntry) -> str:
        plan = self._plan
        if plan is None:
            return '—'
        detail = plan.detail_for(entry.command)
        if detail is not None:
            value = detail.get('install_bytes', 0)
            return paths.format_bytes(value) if value else '—'
        if entry.install_bytes:
            return paths.format_bytes(entry.install_bytes)
        return '—'

    # -- install ----------------------------------------------------------
    def install_missing(self) -> None:
        bridge = self.win.deps_bridge
        if not bridge.available:
            self.win.info('Not available yet', bridge.missing_reason)
            return
        if not self.win.save_settings(quiet=True):
            return
        argv = bridge.install_argv(self.profile(), gui=True)
        self.log.clear()
        self.log.line('[gui] %s' % runner.describe_argv(argv))
        self.log.line('[gui] a pkexec / sudo password prompt may appear.')
        self._set_busy(True, 'installing missing dependencies...')
        self.win.start_stream(argv, {}, self.log.append,
                              self._on_install_finished, self._on_install_failed)

    def _on_install_failed(self, message: str) -> None:
        self.log.line('[gui] warning: %s' % message)

    def _on_install_finished(self, exit_code: int) -> None:
        self._set_busy(False)
        self.log.line('[gui] install command finished with exit code %d.' % exit_code)
        payload, _error = deps.extract_last_json(self.log.toPlainText())
        installed = []
        if isinstance(payload, dict):
            installed = [str(item) for item in payload.get('installed') or []]
        if exit_code == 0:
            message = 'Dependency installation finished; re-checking...'
            if installed:
                message = ('Installed: %s. Re-checking...'
                           % ', '.join(installed))
            self.status_label.setText(message)
            self.refresh()
        else:
            detail = self.log.toPlainText()[-2000:]
            self.win.warn('Dependency installation failed',
                          'Exit code %d.\n\n%s\n\nIf elevation was cancelled, run '
                          'the install from a terminal: \n'
                          '  launcher/m2tw-deps.sh install'
                          % (exit_code, detail))


# ---------------------------------------------------------------------------
# Tab 7: About
# ---------------------------------------------------------------------------
class AboutTab(QWidget):
    update_result = pyqtSignal(object)

    def __init__(self, win: MainWindow):
        super().__init__()
        self.win = win
        self._loaded = False
        self._update_check_started = False
        self.update_result.connect(self._on_update_result)

        layout = QVBoxLayout(self)
        version, version_source = paths.tool_version_details(
            self.win.repo, git_fallback=False)
        self.title_label = _label('%s %s' % (__app_name__, version), bold=True)
        font = self.title_label.font()
        font.setPointSize(font.pointSize() + 3)
        self.title_label.setFont(font)
        layout.addWidget(self.title_label)
        layout.addWidget(_muted(
            'REX/M2EX build tool (GUI front-end version %s).  The GUI '
            'edits the launcher settings file and drives the launcher, the '
            'dependency manager, the game-dir installer and the cleanup tool; '
            'it does not build or install anything itself.' % __version__))
        layout.addWidget(_muted(
            'License: CC BY-NC-SA 4.0 + source availability — share-alike, open '
            'source, no charge (do not sell it or charge for access); see '
            'LICENSE.md in the tool folder.  The tool ships no game data and no '
            'personal data.'))

        # v0.0015: first-class tool version line, resolved VERSION-first; the
        # git-describe refresh below remains as a labelled fallback source.
        self.tool_version_label = _label(
            'Tool version: %s (from %s)' % (version, version_source))
        self.tool_version_label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        layout.addWidget(self.tool_version_label)

        self.paths_box = QGroupBox('Paths')
        self.paths_layout = QVBoxLayout(self.paths_box)
        self.path_labels: dict[str, QLabel] = {}
        for key in ('Repository', 'GUI package', 'Settings file', 'Artifacts',
                    'State directory', 'Source mirror', 'Pipeline directory'):
            label = _label('')
            label.setTextInteractionFlags(Qt.TextSelectableByMouse)
            self.path_labels[key] = label
            self.paths_layout.addWidget(label)
        layout.addWidget(self.paths_box)

        self.tools_box = QGroupBox('Command line tools')
        self.tools_layout = QVBoxLayout(self.tools_box)
        self.tool_labels: dict[str, QLabel] = {}
        for key in ('deps', 'install', 'launcher', 'cleanup'):
            label = _label('')
            label.setTextInteractionFlags(Qt.TextSelectableByMouse)
            self.tool_labels[key] = label
            self.tools_layout.addWidget(label)
        layout.addWidget(self.tools_box)

        self.runtime_label = _muted('')
        layout.addWidget(self.runtime_label)
        self.overrides_label = _muted('')
        layout.addWidget(self.overrides_label)
        self.config_warnings_label = _muted('')
        layout.addWidget(self.config_warnings_label)

        self.update_label = _muted('')
        self.update_label.setOpenExternalLinks(True)
        layout.addWidget(self.update_label)

        buttons = QHBoxLayout()
        self.refresh_button = _button('Refresh version info', self.refresh)
        self.update_button = _button('Check for updates', self.check_for_updates)
        open_config = _button('Open settings folder', self.open_config_folder)
        open_artifacts = _button('Open artifacts folder', self.open_artifacts_folder)
        buttons.addWidget(self.refresh_button)
        buttons.addWidget(self.update_button)
        buttons.addWidget(open_config)
        buttons.addWidget(open_artifacts)
        buttons.addStretch(1)
        layout.addLayout(buttons)
        layout.addStretch(1)

        self.refresh_static()

    # -- display helpers --------------------------------------------------
    def refresh_static(self) -> None:
        repo = self.win.repo
        cfg_values = self.win.cfg.values
        version, version_source = paths.tool_version_details(
            repo, git_fallback=False)
        if hasattr(self, 'title_label'):
            self.title_label.setText('%s %s' % (__app_name__, version))
        if hasattr(self, 'tool_version_label'):
            self.tool_version_label.setText(
                'Tool version: %s (from %s)' % (version, version_source))
        locations = {
            'Repository': repo,
            'GUI package': paths.package_dir(),
            'Settings file': self.win.config_path,
            'Artifacts': self.win.artifacts_root,
            'State directory': paths.state_dir(repo, cfg_values),
            'Source mirror': paths.clone_dir(repo, cfg_values),
            'Pipeline directory': paths.pipeline_dir(repo, cfg_values),
        }
        for key, value in locations.items():
            label = self.path_labels.get(key)
            if label is not None:
                text = '%s: %s' % (key, value)
                label.setText(text)
                label.setToolTip(text)
        tool_names = {
            'deps': ('Dependency manager', self.win.tools['deps']),
            'install': ('Game-dir installer', self.win.tools['install']),
            'launcher': ('Build launcher', self.win.tools['launcher']),
            'cleanup': ('Retention cleanup', self.win.tools['cleanup']),
        }
        for key, (title, path) in tool_names.items():
            label = self.tool_labels.get(key)
            if label is not None:
                status = paths.tool_status(path)
                text = '%s: %s — %s' % (title, path, status)
                label.setText(text)
                label.setToolTip(text)
        try:
            from PyQt5.QtCore import QT_VERSION_STR, PYQT_VERSION_STR
            runtime = ('Runtime: Python %s, PyQt %s, Qt %s'
                       % (sys.version.split()[0], PYQT_VERSION_STR, QT_VERSION_STR))
        except Exception:  # pragma: no cover
            runtime = 'Runtime: Python %s' % sys.version.split()[0]
        self.runtime_label.setText(runtime)
        overrides = []
        for variable in ('M2TW_REPO_DIR', 'M2TW_DEPS_SH', 'M2TW_INSTALL_SH',
                         'M2TW_LAUNCHER_SH', 'M2TW_CLEANUP_SH',
                         'M2TW_CONFIG_FILE', 'M2TW_STEAM_ROOTS'):
            value = os.environ.get(variable)
            if value:
                overrides.append('%s=%s' % (variable, value))
        if overrides:
            self.overrides_label.setText('Environment overrides in effect: '
                                         + '; '.join(overrides))
        else:
            self.overrides_label.setText('No path environment overrides in effect.')
        warnings = self.win.cfg.warnings
        if warnings:
            self.config_warnings_label.setText(
                'Settings file warnings: ' + '; '.join(warnings[:4]))
        else:
            self.config_warnings_label.setText('')

    def showEvent(self, event):  # noqa: N802 - Qt API name
        super().showEvent(event)
        if not self._update_check_started:
            self._update_check_started = True
            QTimer.singleShot(250, self.check_for_updates)

    def check_for_updates(self) -> None:
        if getattr(self, '_update_busy', False):
            return
        self._update_busy = True
        version, _source = paths.tool_version_details(
            self.win.repo, git_fallback=False)
        self.update_button.setEnabled(False)
        self.update_label.setText('Checking GitHub for a newer release ...')

        def worker():
            result = updates.check_for_updates(version)
            self.update_result.emit(result)

        threading.Thread(target=worker, name='update-check', daemon=True).start()

    def _on_update_result(self, result) -> None:
        self._update_busy = False
        self.update_button.setEnabled(True)
        if not result.ok:
            self._set_update_tab_highlight(False)
            self.update_label.setText('Update check: %s' % result.message())
            return
        if result.newer:
            self._set_update_tab_highlight(True)
            self.update_label.setText(
                'Update available: <b>%s</b> (you have %s) — '
                '<a href="%s">open the release page</a>'
                % (result.latest, result.current, result.url))
        else:
            self._set_update_tab_highlight(False)
            self.update_label.setText(
                'Up to date: %s (latest %s)' % (result.current, result.latest))

    def _set_update_tab_highlight(self, available: bool) -> None:
        tabs = getattr(self.win, 'tabs', None)
        if tabs is None:
            return
        index = tabs.indexOf(self)
        if index < 0:
            return
        tab_bar = tabs.tabBar()
        if hasattr(tab_bar, 'setAlertIndex'):
            tab_bar.setAlertIndex(index if available else -1)
        else:  # pragma: no cover - compatibility with a plain QTabBar
            tab_bar.setTabTextColor(
                index,
                QColor(_UPDATE_AVAILABLE_TAB_TEXT_COLOR) if available else QColor())

    def refresh(self) -> None:
        self.refresh_static()
        self.refresh_button.setEnabled(False)
        version, version_source = paths.tool_version_details(
            self.win.repo, git_fallback=False)
        self.tool_version_label.setText(
            'Tool version: %s (from %s; checking git describe ...)'
            % (version, version_source))
        self.win.start_capture(['git', '-C', str(self.win.repo), 'describe',
                                '--tags', '--always', '--dirty'],
                               {}, self._on_version, timeout=20.0)

    def _on_version(self, result: runner.CommandResult) -> None:
        self.refresh_button.setEnabled(True)
        version, version_source = paths.tool_version_details(
            self.win.repo, git_fallback=False)
        branch = self._git_branch()
        branch_text = ', branch %s' % branch if branch else ''
        if result.ok and result.stdout.strip():
            description = result.stdout.strip().splitlines()[0]
            if version_source in ('VERSION file', 'MANIFEST.json'):
                # VERSION/MANIFEST stay authoritative; git describe is shown too.
                self.tool_version_label.setText(
                    'Tool version: %s (from %s; git describe --tags: %s%s)'
                    % (version, version_source, description, branch_text))
            else:
                self.tool_version_label.setText(
                    'Tool version: %s (git describe --tags)%s'
                    % (description, branch_text))
        else:
            if version_source == 'unknown':
                self.tool_version_label.setText(
                    'Tool version: unknown (git describe failed%s)'
                    % branch_text)
            else:
                self.tool_version_label.setText(
                    'Tool version: %s (from %s; git describe failed%s)'
                    % (version, version_source, branch_text))

    def _git_branch(self) -> str:
        git_path = self.win.repo / '.git'
        try:
            if git_path.is_file():
                text = git_path.read_text(encoding='utf-8', errors='replace').strip()
                if text.startswith('gitdir:'):
                    git_path = Path(text[len('gitdir:'):].strip())
                    if not git_path.is_absolute():
                        git_path = self.win.repo / git_path
            head = (git_path / 'HEAD').read_text(encoding='utf-8',
                                                 errors='replace').strip()
        except OSError:
            return ''
        if head.startswith('ref: refs/heads/'):
            return head[len('ref: refs/heads/'):]
        return 'detached HEAD' if head else ''

    def open_config_folder(self) -> None:
        self._open_folder(self.win.config_path.parent)

    def open_artifacts_folder(self) -> None:
        self._open_folder(self.win.artifacts_root)

    def _open_folder(self, folder: Path) -> None:
        folder = Path(folder).expanduser()
        if not folder.is_dir():
            self.win.info('Folder does not exist', str(folder))
            return
        QDesktopServices.openUrl(QUrl.fromLocalFile(str(folder)))

    def on_activated(self) -> None:
        if self._loaded:
            return
        self._loaded = True
        # Tests/self-test may select the tab (e.g. --github) without probes:
        # no real gh/git command may run in an offscreen test process.
        if self.win.testing:
            return
        self.refresh()


# ---------------------------------------------------------------------------
# Tab 8: GitHub — sign-in dialog
# ---------------------------------------------------------------------------
class GitHubSignInDialog(QDialog):
    """Purely in-window GitHub sign-in (v0.0016) — no terminal is ever launched.

    Two methods are offered:

    * **Personal access token** (always available): pasted into a password
      field, validated with :class:`github_auth.GitHubApi`, then handed to
      ``gh`` on stdin by :func:`github_auth.store_token_with_gh`.
    * **Browser device flow** (when ``M2TW_GITHUB_CLIENT_ID`` is configured):
      the dialog shows the user code, opens github.com/login/device in the
      default browser and polls GitHub in the background.

    Security: the token lives only in memory; the input field and every local
    reference are cleared once it has been handed to ``gh``.  The token is never
    put into argv, the environment, status text, the clipboard, files or logs.
    """

    signed_in = pyqtSignal(str)
    open_dependencies_requested = pyqtSignal()

    def __init__(self, parent=None, *, window=None, tab=None, api=None,
                 token_store=None, gh_command=None, config_values=None,
                 testing=None):
        super().__init__(parent)
        self.win = window or getattr(tab, 'win', None)
        self.tab = tab
        self.testing = bool(getattr(self.win, 'testing', False)
                            if testing is None else testing)
        config = config_values
        if config is None:
            config = getattr(getattr(self.win, 'cfg', None), 'values', {}) or {}
        self.config_values = dict(config or {})
        self.api = api if api is not None else github_auth.GitHubApi()
        self._token_store = token_store or github_auth.store_token_with_gh
        self.client_id = github_auth.client_id_from_config(self.config_values)
        if gh_command is not None:
            self._gh_command = str(gh_command)
        else:
            configured_gh = github_auth.gh_command_from_config(
                self.config_values)
            self._gh_command = github_auth.resolve_gh_command(
                configured_gh or None)
        self._tasks: list[runner.AsyncTask] = []
        self._pending_token = ''
        self._device = None
        self._device_interval = 5.0
        self._device_deadline = 0.0
        self._poll_timer: QTimer | None = None
        self._busy = False
        self._closing = False
        self.opened_urls: list[str] = []
        self.copied_text = ''
        self.last_error = ''
        self.last_validation = None
        self.last_store = None
        self.last_login = ''
        self.setWindowTitle('Sign in to GitHub — %s' % __app_name__)
        self.setModal(True)
        self.setMinimumWidth(700)
        self._build_ui()
        self._update_availability()

    # -- UI construction --------------------------------------------------
    def _build_ui(self) -> None:
        layout = QVBoxLayout(self)
        title = _label('Sign in to GitHub', bold=True)
        font = title.font()
        font.setPointSize(font.pointSize() + 3)
        title.setFont(font)
        layout.addWidget(title)
        layout.addWidget(_muted(
            'Signing in lets the build tool read the private <owner>/<game-repo> '
            'repository.  The window validates your GitHub credentials and '
            'hands them to the GitHub CLI (gh), which keeps them in your '
            'system credential store.  The Build Manager never stores, '
            'displays or logs the token, and never opens a terminal.'))

        self.gh_missing_box = QWidget()
        missing_row = QHBoxLayout(self.gh_missing_box)
        missing_row.setContentsMargins(0, 0, 0, 0)
        self.gh_missing_label = _muted(github_auth.gh_missing_message())
        self.dependencies_button = _button(
            'Go to Dependencies tab', self.go_to_dependencies,
            'The GitHub CLI (gh) is installed from the Dependencies tab')
        missing_row.addWidget(self.gh_missing_label, 1)
        missing_row.addWidget(self.dependencies_button)
        layout.addWidget(self.gh_missing_box)

        token_box = QGroupBox('Sign in with a personal access token')
        token_layout = QVBoxLayout(token_box)
        token_layout.addWidget(_muted(
            'Create a token with the "repo" scope, then paste it below.  The '
            'window checks it against GitHub before storing it via gh.'))
        create_row = QHBoxLayout()
        self.create_token_button = _button(
            'Create token on GitHub', self.create_token,
            'Opens https://github.com/settings/tokens/new in your browser')
        create_row.addWidget(self.create_token_button)
        create_row.addStretch(1)
        token_layout.addLayout(create_row)
        form = QFormLayout()
        self.token_edit = QLineEdit()
        self.token_edit.setEchoMode(QLineEdit.Password)
        self.token_edit.setPlaceholderText(
            'Paste the token here (it is never shown again)')
        self.token_edit.returnPressed.connect(self.submit_token)
        form.addRow('Personal access token', self.token_edit)
        token_layout.addLayout(form)
        signin_row = QHBoxLayout()
        self.signin_button = _button(
            'Sign in', self.submit_token,
            'Validate the token and store it via the GitHub CLI credential store')
        signin_row.addWidget(self.signin_button)
        signin_row.addStretch(1)
        token_layout.addLayout(signin_row)
        layout.addWidget(token_box)

        browser_box = QGroupBox('Sign in with a browser (device code)')
        browser_layout = QVBoxLayout(browser_box)
        if self.client_id:
            self.browser_hint = _muted(
                'A one-time code is shown here.  Approve it at '
                'github.com/login/device in any browser; no password or token '
                'is typed into this window.')
            self.browser_button = _button(
                'Sign in with browser', self.start_device_flow,
                'Start the GitHub device flow and open github.com/login/device')
        else:
            self.browser_hint = _muted(
                'Browser sign-in is not configured.  The tool owner can enable '
                'it by setting M2TW_GITHUB_CLIENT_ID in the launcher settings '
                'file to a public GitHub OAuth App client id (device flow '
                'enabled).  The personal access token method above works now.')
            self.browser_button = _button('Sign in with browser',
                                          self.start_device_flow,
                                          'Set M2TW_GITHUB_CLIENT_ID to enable')
            self.browser_button.setEnabled(False)
        browser_layout.addWidget(self.browser_hint)
        browser_layout.addWidget(self.browser_button)
        self.device_box = QWidget()
        device_layout = QVBoxLayout(self.device_box)
        device_layout.setContentsMargins(0, 0, 0, 0)
        self.device_code_label = _label('', bold=True)
        self.device_code_label.setAlignment(Qt.AlignCenter)
        self.device_code_label.setTextInteractionFlags(
            Qt.TextSelectableByMouse | Qt.TextSelectableByKeyboard)
        self.device_code_label.setStyleSheet(
            'font-size: 28px; letter-spacing: 6px; color: #1a3a6a;')
        device_layout.addWidget(self.device_code_label)
        device_row = QHBoxLayout()
        self.copy_code_button = _button('Copy code', self.copy_device_code,
                                        'Copy the one-time code')
        self.open_browser_button = _button(
            'Open github.com/login/device', self.open_device_page,
            'Open the GitHub device sign-in page in the browser')
        device_row.addWidget(self.copy_code_button)
        device_row.addWidget(self.open_browser_button)
        device_row.addStretch(1)
        device_layout.addLayout(device_row)
        self.device_box.setVisible(False)
        browser_layout.addWidget(self.device_box)
        layout.addWidget(browser_box)

        self.status_label = _label('')
        self.status_label.setWordWrap(True)
        self.status_label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        layout.addWidget(self.status_label)
        buttons = QHBoxLayout()
        buttons.addStretch(1)
        self.close_button = _button('Close', self.reject)
        buttons.addWidget(self.close_button)
        layout.addLayout(buttons)

    def _update_availability(self) -> None:
        has_gh = bool(self._gh_command)
        self.gh_missing_box.setVisible(not has_gh)
        self.signin_button.setEnabled(has_gh and not self._busy)
        self.token_edit.setEnabled(has_gh and not self._busy)
        self.create_token_button.setEnabled(not self._busy)
        browser_allowed = bool(self.client_id) and has_gh and not self._busy
        self.browser_button.setEnabled(browser_allowed)
        if not self.client_id:
            self.browser_button.setToolTip(
                'Browser sign-in is disabled: set M2TW_GITHUB_CLIENT_ID to a '
                'public GitHub OAuth App client id')
        self.copy_code_button.setEnabled(self._device is not None)
        self.open_browser_button.setEnabled(self._device is not None)

    # -- helpers / test hooks --------------------------------------------
    def _set_status(self, text: str, error: bool = False) -> None:
        self.status_label.setText(str(text or ''))
        self.status_label.setStyleSheet(
            'color: #a04000;' if error else 'color: #2d5a2d;')

    def _set_busy(self, busy: bool, status: str = '') -> None:
        self._busy = bool(busy)
        self._update_availability()
        if status:
            self._set_status(status)

    def _clear_secrets(self) -> None:
        self.token_edit.clear()
        self._pending_token = ''

    def _run_task(self, func, on_done) -> None:
        """Run *func* off the GUI thread (tests replace this with a sync one)."""
        if self._closing:
            return
        task = runner.AsyncTask(func)
        self._tasks.append(task)

        def _done(value) -> None:
            try:
                if not self._closing:
                    on_done(value)
            except RuntimeError:  # dialog closed while the task was running
                pass
            finally:
                try:
                    if task in self._tasks:
                        self._tasks.remove(task)
                    task.deleteLater()
                except RuntimeError:  # pragma: no cover - already deleted
                    pass

        task.completed.connect(_done)
        task.start()

    def _open_url(self, url: str) -> None:
        url = str(url or '')
        if not url:
            return
        if self.testing:
            self.opened_urls.append(url)
            return
        QDesktopServices.openUrl(QUrl(url))

    def _copy_text(self, text: str) -> None:
        text = str(text or '')
        if self.testing:
            self.copied_text = text
            return
        try:
            QApplication.clipboard().setText(text)
        except (RuntimeError, AttributeError):  # pragma: no cover - no clipboard
            return
        self._set_status('Copied the one-time code to the clipboard.')

    def _describe_task_failure(self, result) -> str:
        message = getattr(result, 'message', 'the operation failed')
        return github_auth.redact_secret(message, self._pending_token)

    # -- actions ----------------------------------------------------------
    def create_token(self) -> None:
        self._open_url(self.api.token_creation_url())

    def go_to_dependencies(self) -> None:
        self.open_dependencies_requested.emit()
        self.reject()

    def copy_device_code(self) -> None:
        self._copy_text(self.device_code_label.text())

    def open_device_page(self) -> None:
        uri = ''
        if self._device is not None:
            uri = getattr(self._device, 'verification_uri', '')
        self._open_url(uri or self.api.device_login_url())

    # -- personal access token flow --------------------------------------
    def submit_token(self) -> None:
        if self._busy:
            return
        if not self._gh_command:
            self._set_status(github_auth.gh_missing_message(), error=True)
            self._update_availability()
            return
        token = self.token_edit.text().strip()
        self.token_edit.clear()
        if not token:
            self._set_status(
                'Paste a personal access token with the "repo" scope first.',
                error=True)
            return
        self._pending_token = token
        self._set_busy(True, 'Validating the token with GitHub…')
        self._run_task(lambda: self.api.validate_token(self._pending_token),
                       self._on_token_validated)

    def _on_token_validated(self, result) -> None:
        if isinstance(result, runner.TaskError):
            self._finish_error('Token validation failed: %s'
                               % self._describe_task_failure(result))
            return
        self.last_validation = result
        if not getattr(result, 'ok', False):
            self._finish_error(getattr(result, 'message',
                                       'The token could not be validated.'))
            return
        if not getattr(result, 'repo_access', False):
            self._finish_error(getattr(result, 'message', (
                'The token is valid but the account has no read access to the '
                'private repository. Sign in with an account/token that has '
                'access.')))
            return
        self.last_login = getattr(result, 'login', '')
        self._set_status(
            'Token valid for %s. Storing it in the GitHub CLI credential '
            'store…' % (self.last_login or 'GitHub'))
        self._store_pending_token()

    def _store_pending_token(self) -> None:
        token = self._pending_token
        self._run_task(
            lambda: self._token_store(token, runner, gh=self._gh_command),
            self._on_token_stored)

    def _on_token_stored(self, result) -> None:
        if isinstance(result, runner.TaskError):
            self._finish_error('Could not store the token: %s'
                               % self._describe_task_failure(result))
            return
        self.last_store = result
        if not getattr(result, 'ok', False):
            self._finish_error(github_auth.redact_secret(
                getattr(result, 'message', 'Could not store the token.'),
                self._pending_token))
            return
        account = getattr(result, 'account', '') or self.last_login
        self._finish_success(account)

    # -- browser device flow ---------------------------------------------
    def start_device_flow(self) -> None:
        if self._busy:
            return
        if not self._gh_command:
            self._set_status(github_auth.gh_missing_message(), error=True)
            self._update_availability()
            return
        if not self.client_id:
            self._set_status(
                'Browser sign-in is not configured (M2TW_GITHUB_CLIENT_ID is '
                'unset). Use a personal access token instead.', error=True)
            return
        self._stop_poll_timer()
        self._device = None
        self.device_box.setVisible(False)
        self._set_busy(True, 'Contacting GitHub for a sign-in code…')
        self._run_task(lambda: self.api.start_device_flow(self.client_id),
                       self._on_device_started)

    def _on_device_started(self, result) -> None:
        if isinstance(result, runner.TaskError):
            self._finish_error('Could not start browser sign-in: %s'
                               % self._describe_task_failure(result))
            return
        if not getattr(result, 'ok', False):
            self._finish_error(getattr(result, 'message',
                                       'Could not start browser sign-in.'))
            return
        self._device = result
        try:
            self._device_interval = max(5.0, float(
                getattr(result, 'interval', 5) or 5))
            expires_in = max(60.0, float(
                getattr(result, 'expires_in', 900) or 900))
        except (TypeError, ValueError):  # pragma: no cover - defensive
            self._device_interval = 5.0
            expires_in = 900.0
        self._device_deadline = time.time() + expires_in
        self.device_code_label.setText(getattr(result, 'user_code', ''))
        self.device_box.setVisible(True)
        self._set_busy(False)
        self._set_status(
            'Enter the code in the browser window, then approve access. '
            'Waiting for authorization…')
        self._open_url(getattr(result, 'verification_uri', '')
                       or self.api.device_login_url())
        self._schedule_poll(self._device_interval)

    def _schedule_poll(self, seconds: float) -> None:
        self._stop_poll_timer()
        timer = QTimer(self)
        timer.setSingleShot(True)
        timer.setInterval(int(max(1.0, float(seconds)) * 1000))
        timer.timeout.connect(self._poll_device)
        timer.start()
        self._poll_timer = timer

    def _stop_poll_timer(self) -> None:
        if self._poll_timer is not None:
            try:
                self._poll_timer.stop()
                self._poll_timer.deleteLater()
            except RuntimeError:  # pragma: no cover - already deleted
                pass
            self._poll_timer = None

    def _poll_device(self) -> None:
        if self._device is None:
            return
        if time.time() > self._device_deadline:
            self._device_expired()
            return
        self._set_status('Waiting for authorization at github.com/login/device…')
        self._run_task(
            lambda: self.api.poll_device_flow(
                self.client_id, self._device.device_code),
            self._on_device_poll)

    def _on_device_poll(self, result) -> None:
        if isinstance(result, runner.TaskError):
            self._finish_error('Polling GitHub failed: %s'
                               % self._describe_task_failure(result))
            return
        status = getattr(result, 'status', 'error')
        if status == 'success':
            self._pending_token = getattr(result, 'token', '') or ''
            self.device_box.setVisible(False)
            self._device = None
            self._set_busy(True, 'Browser sign-in approved. Validating the '
                                 'account…')
            self._run_task(
                lambda: self.api.validate_token(self._pending_token),
                self._on_token_validated)
            return
        if status == 'pending':
            self._schedule_poll(self._device_interval)
            return
        if status == 'slow_down':
            self._device_interval += 5.0
            self._set_status('GitHub asked to slow the polling down; waiting '
                             '%d s…' % int(self._device_interval))
            self._schedule_poll(self._device_interval)
            return
        if status == 'expired':
            self._device_expired()
            return
        if status == 'denied':
            self._finish_error(getattr(
                result, 'message',
                'The browser sign-in was denied. Press "Sign in with browser" '
                'to try again.'))
            return
        self._finish_error(getattr(result, 'message',
                                   'Browser sign-in failed. Try again.'))

    def _device_expired(self) -> None:
        self._stop_poll_timer()
        self._device = None
        self._pending_token = ''
        self.device_box.setVisible(False)
        self._set_busy(False)
        message = ('The sign-in code expired. Press "Sign in with browser" to '
                   'get a new code.')
        self.last_error = message
        self._set_status(message, error=True)
        self._update_availability()

    # -- finish ----------------------------------------------------------
    def _finish_error(self, message: str) -> None:
        message = github_auth.redact_secret(message, self._pending_token)
        self._clear_secrets()
        self._set_busy(False)
        self.last_error = message
        self._set_status(message, error=True)

    def _finish_success(self, login: str) -> None:
        self._clear_secrets()
        self._stop_poll_timer()
        self._device = None
        self._set_busy(False)
        self._set_status('Signed in as %s.'
                         % (login or 'your GitHub account'))
        self.signed_in.emit(login or '')
        self.accept()

    def done(self, result: int) -> None:  # noqa: N802 - Qt override
        self._closing = True
        self._stop_poll_timer()
        for task in list(self._tasks):
            try:
                task.completed.disconnect()
            except (TypeError, RuntimeError):  # pragma: no cover - defensive
                pass
        self._clear_secrets()
        self._device = None
        super().done(result)


# ---------------------------------------------------------------------------
# Tab 8: GitHub
# ---------------------------------------------------------------------------
class GitHubTab(QWidget):
    """GitHub sign-in and repository-access helper (v0.0016 — GUI-only).

    The constructor only reads local data (settings values, the tool version
    and a cheap ``PATH`` lookup for ``gh``); all probes run through the existing
    :class:`runner.AsyncCall` pattern on the first tab activation or a button
    press, and every sign-in step happens in :class:`GitHubSignInDialog`.
    """

    def __init__(self, win: MainWindow):
        super().__init__()
        self.win = win
        self._loaded = False
        self._pending = 0
        # Config-aware gh resolution (M2TW_GH_CMD from the settings file or the
        # environment; tests use it to inject a fake gh).
        self._gh_path = self._resolve_gh()
        self.commands = github.GitHubCommands()
        self.client_id = ''
        self.last_signin_request = False
        self.last_signin_dialog: GitHubSignInDialog | None = None

        outer = QVBoxLayout(self)
        self.header_label = _label('', bold=True)
        font = self.header_label.font()
        font.setPointSize(font.pointSize() + 3)
        self.header_label.setFont(font)
        outer.addWidget(self.header_label)
        outer.addWidget(_muted(
            'Sign in to GitHub entirely in this window — no terminal and no gh '
            'commands to type.  The tab also checks the sign-in state, wires '
            'git to gh\'s credential helper and tests read access to the source '
            'repository.  It never shows or stores GitHub tokens.'))

        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        content = QWidget()
        layout = QVBoxLayout(content)
        layout.setContentsMargins(0, 0, 0, 0)
        scroll.setWidget(content)
        outer.addWidget(scroll, 1)

        layout.addWidget(self._build_repository_box())
        layout.addWidget(self._build_signin_box())
        layout.addWidget(self._build_credential_box())
        layout.addWidget(self._build_access_box())
        layout.addWidget(self._build_manual_box())
        layout.addStretch(1)

        self.load(win.cfg)

    # -- UI construction --------------------------------------------------
    def _build_repository_box(self) -> QGroupBox:
        box = QGroupBox('Repository')
        form = QFormLayout(box)
        self.repo_url_label = _label('')
        self.branch_label = _label('')
        self.tool_version_label = _label('')
        self.client_id_label = _label('')
        for widget in (self.repo_url_label, self.branch_label,
                       self.tool_version_label, self.client_id_label):
            widget.setTextInteractionFlags(Qt.TextSelectableByMouse)
        form.addRow('Source repository', self.repo_url_label)
        form.addRow('Branch', self.branch_label)
        form.addRow('Tool version', self.tool_version_label)
        form.addRow('Browser sign-in', self.client_id_label)
        return box

    def _build_signin_box(self) -> QGroupBox:
        box = QGroupBox('GitHub sign-in (GUI-only)')
        layout = QVBoxLayout(box)
        self.gh_label = _label('')
        self.gh_label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        layout.addWidget(self.gh_label)
        self.install_hint_label = _muted(github.gh_install_hint())
        layout.addWidget(self.install_hint_label)
        self.auth_status_label = _label(
            'Sign-in status: not checked yet — press "Refresh status".')
        self.auth_status_label.setWordWrap(True)
        self.auth_status_label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        layout.addWidget(self.auth_status_label)
        row = QHBoxLayout()
        self.signin_button = _button(
            'Sign in to GitHub…', self.open_signin_dialog,
            'Open the in-window GitHub sign-in dialog (personal access token '
            'or browser sign-in)')
        self.refresh_button = _button(
            'Refresh status', self.refresh,
            'Re-check the gh version, sign-in state and git credential helper')
        row.addWidget(self.signin_button)
        row.addWidget(self.refresh_button)
        row.addStretch(1)
        layout.addLayout(row)
        return box

    def _build_credential_box(self) -> QGroupBox:
        box = QGroupBox('Git credential helper (HTTPS)')
        layout = QVBoxLayout(box)
        self.credential_label = _label(
            'Git credential helper: not checked yet — press "Refresh status".')
        self.credential_label.setWordWrap(True)
        self.credential_label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        layout.addWidget(self.credential_label)
        row = QHBoxLayout()
        self.setup_git_button = _button(
            'Set up git credential helper', self.setup_git,
            'Runs gh auth setup-git so plain git can use the signed-in account')
        self.setup_git_button.setEnabled(bool(self._gh_path))
        self.credential_refresh_button = _button(
            'Re-check helper', self.refresh_credentials)
        row.addWidget(self.setup_git_button)
        row.addWidget(self.credential_refresh_button)
        row.addStretch(1)
        layout.addLayout(row)
        return box

    def _build_access_box(self) -> QGroupBox:
        box = QGroupBox('Repository access')
        layout = QVBoxLayout(box)
        self.access_label = _label(
            'Repository access: not checked yet — press '
            '"Check repository access".')
        self.access_label.setWordWrap(True)
        self.access_label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        layout.addWidget(self.access_label)
        self.access_detail = QPlainTextEdit()
        self.access_detail.setReadOnly(True)
        self.access_detail.setFont(monospace_font())
        self.access_detail.setMaximumHeight(150)
        self.access_detail.setPlaceholderText(
            'The exact commands to run in a terminal appear here after a check.')
        layout.addWidget(self.access_detail)
        row = QHBoxLayout()
        self.check_access_button = _button(
            'Check repository access', self.check_repository_access,
            'Runs git ls-remote --heads (read-only, never prompts) against the '
            'configured repository')
        row.addWidget(self.check_access_button)
        row.addStretch(1)
        layout.addLayout(row)
        return box

    def _build_manual_box(self) -> QGroupBox:
        box = QGroupBox('Manual steps (fallback)')
        layout = QVBoxLayout(box)
        self.manual_steps = QPlainTextEdit()
        self.manual_steps.setReadOnly(True)
        self.manual_steps.setFont(monospace_font())
        self.manual_steps.setMaximumHeight(220)
        layout.addWidget(self.manual_steps)
        row = QHBoxLayout()
        self.copy_button = _button('Copy manual steps', self.copy_manual_steps,
                                   'Copy the GUI-first instructions to the clipboard')
        row.addWidget(self.copy_button)
        row.addStretch(1)
        layout.addLayout(row)
        return box

    # -- state ------------------------------------------------------------
    def load(self, cfg) -> None:
        """Read-only refresh of the repository/branch/tool-version displays."""
        values = getattr(cfg, 'values', None) or {}
        self.commands = github.GitHubCommands.from_config(values)
        self.client_id = github_auth.client_id_from_config(values)
        version, source = paths.tool_version_details(
            self.win.repo, git_fallback=False)
        self.header_label.setText(
            'GitHub — %s %s (REX/M2EX build tool)'
            % (__app_name__, version))
        self.repo_url_label.setText(self.commands.repo_url)
        self.branch_label.setText(self.commands.branch)
        self.tool_version_label.setText('%s (from %s)' % (version, source))
        if self.client_id:
            self.client_id_label.setText(
                'configured (M2TW_GITHUB_CLIENT_ID) — one-click browser '
                'sign-in is available')
        else:
            self.client_id_label.setText(
                'not configured — the tool owner can set '
                'M2TW_GITHUB_CLIENT_ID to enable browser sign-in '
                '(personal access token works now)')
        self.manual_steps.setPlainText(
            github.manual_steps_text(self.commands.repo_url,
                                     self.commands.branch))
        self._update_gh_state()

    def _update_gh_state(self) -> None:
        if self._gh_path:
            self.gh_label.setText('gh CLI: found at %s' % self._gh_path)
            self.install_hint_label.setVisible(False)
        else:
            self.gh_label.setText('gh CLI: not installed')
            self.install_hint_label.setVisible(True)
        # The sign-in dialog explains the gh-missing state itself (and offers
        # "Go to Dependencies tab"), so the tab button stays enabled.
        self.signin_button.setEnabled(True)
        self.setup_git_button.setEnabled(bool(self._gh_path))

    def _resolve_gh(self) -> str:
        """Resolve gh from the settings file's M2TW_GH_CMD or PATH."""
        values = getattr(getattr(self.win, 'cfg', None), 'values', {}) or {}
        configured = github_auth.gh_command_from_config(values)
        return github_auth.resolve_gh_command(configured or None)

    def _refresh_gh_presence(self) -> None:
        """Re-probe gh (it may have been installed / reconfigured while open)."""
        self._gh_path = self._resolve_gh()
        self._update_gh_state()

    # -- probes (all async, local commands only) --------------------------
    def refresh(self) -> None:
        """Re-check gh, the sign-in state and the git credential helper."""
        self._refresh_gh_presence()
        self.load(self.win.cfg)
        self.access_label.setText(
            'Repository access: not checked yet — press '
            '"Check repository access".')
        self.access_detail.setPlainText('')
        if self._gh_path:
            self.gh_label.setText('gh CLI: checking ...')
            self.auth_status_label.setText('Sign-in status: checking ...')
            self._capture(self.commands.gh_version_argv(),
                          self._on_gh_version, timeout=10.0)
            self._capture(self.commands.auth_status_argv(),
                          self._on_auth_status, timeout=20.0)
        else:
            self.gh_label.setText('gh CLI: not installed')
            self.install_hint_label.setVisible(True)
            self.auth_status_label.setText(
                'Not signed in: the GitHub CLI (gh) is not installed.\n\n'
                + github.gh_install_hint())
        self.refresh_credentials()

    def refresh_credentials(self) -> None:
        self.credential_label.setText('Git credential helper: checking ...')
        self._capture(self.commands.credential_helper_argv(),
                      self._on_credential_helper, timeout=10.0)

    def _capture(self, argv, on_done, timeout: float = 15.0,
                 env: dict | None = None) -> None:
        if not argv:
            return
        self._pending += 1
        self.refresh_button.setEnabled(False)
        self.win.start_capture(argv, env or {}, self._wrap_call(on_done),
                               timeout=timeout)

    def _wrap_call(self, on_done):
        def handler(result) -> None:
            try:
                on_done(result)
            finally:
                self._pending = max(0, self._pending - 1)
                if self._pending == 0:
                    self.refresh_button.setEnabled(True)
        return handler

    # -- probe handlers ---------------------------------------------------
    def _on_gh_version(self, result: runner.CommandResult) -> None:
        version = (github.parse_gh_version(result.stdout)
                   or github.parse_gh_version(result.stderr))
        if version:
            self.gh_label.setText('gh CLI: version %s (%s)'
                                  % (version, self._gh_path or 'gh'))
        elif result.ok:
            self.gh_label.setText('gh CLI: found at %s (version not reported)'
                                  % self._gh_path)
        else:
            self.gh_label.setText(
                'gh CLI: found at %s, but "gh --version" failed: %s'
                % (self._gh_path, result.describe()))

    def _on_auth_status(self, result: runner.CommandResult) -> None:
        text = '\n'.join([result.stdout or '', result.stderr or ''])
        status = github.parse_gh_auth_status(text)
        if status.ok:
            self.auth_status_label.setText(status.summary())
            return
        lines = ['Not signed in.']
        if status.not_logged_in:
            lines.append('gh reports no signed-in accounts for github.com.')
        if result.error:
            lines.append('(%s)' % result.error)
        lines.append('')
        lines.append('Sign in with the "Sign in to GitHub…" button above; the '
                     'sign-in dialog keeps everything inside this window.')
        self.auth_status_label.setText('\n'.join(lines))

    def _on_credential_helper(self, result: runner.CommandResult) -> None:
        helper = github.parse_credential_helper(result.stdout)
        if helper.is_set:
            self.credential_label.setText(
                'Git credential helper (github.com): %s' % helper.display())
            return
        if not (result.stderr or '').strip():
            # The host-specific helper is unset: fall back to the generic one.
            self.credential_label.setText(
                'Git credential helper: not configured; checking the generic '
                '"credential.helper" ...')
            self._capture(self.commands.generic_credential_helper_argv(),
                          self._on_generic_credential_helper, timeout=10.0)
            return
        self.credential_label.setText(
            'Git credential helper: could not check (%s)\nRun in a terminal:\n  %s'
            % (result.describe(), github.setup_git_command_text()))

    def _on_generic_credential_helper(self, result: runner.CommandResult) -> None:
        helper = github.parse_credential_helper(result.stdout)
        if helper.is_set:
            self.credential_label.setText(
                'Git credential helper: %s (github.com-specific helper is not '
                'set; the gh helper is recommended — press "Set up git '
                'credential helper")' % helper.display())
            return
        self.credential_label.setText(
            'Git credential helper: not configured.\nRun "gh auth setup-git" '
            'or press the button above so plain git can use the signed-in '
            'account.')

    def _on_setup_git(self, result: runner.CommandResult) -> None:
        if result.ok:
            self.credential_label.setText(
                'Git credential helper: configured via gh auth setup-git; '
                're-checking ...')
            self.refresh_credentials()
            self.win.statusBar().showMessage(
                'Git credential helper configured (gh auth setup-git).', 6000)
            return
        detail = ('Could not configure the git credential helper automatically '
                  '(%s).\nRun in a terminal:\n  %s'
                  % (result.describe(), github.setup_git_command_text()))
        self.credential_label.setText(detail)
        self.win.statusBar().showMessage(
            'Could not configure the git credential helper; see the GitHub tab.',
            8000)

    def _on_repository_access(self, result: runner.CommandResult) -> None:
        command_text = self.commands.check_command_text()
        if result.ok:
            heads = github.parse_ls_remote_heads(result.stdout)
            head = github.find_branch_head(heads, self.commands.branch)
            if head is not None:
                commit, ref = head
                self.access_label.setText(
                    'Repository access: OK — %s is at %s (%s)'
                    % (ref, commit[:12], self.commands.repo_url))
                self.access_detail.setPlainText('\n'.join([
                    'Access: OK',
                    'Repository: %s' % self.commands.repo_url,
                    'Branch: %s' % self.commands.branch,
                    'Commit: %s' % commit,
                    '',
                    'Command:',
                    '  %s' % command_text,
                ]))
            else:
                names = ', '.join(ref for _commit, ref in heads[:8]) or 'none'
                self.access_label.setText(
                    'Repository access: OK, but branch %r was not found among '
                    'the remote heads (%s).' % (self.commands.branch, names))
                self.access_detail.setPlainText('\n'.join([
                    'Access: OK (branch missing)',
                    'Remote heads: %s' % names,
                    '',
                    'Command:',
                    '  %s' % command_text,
                ]))
            self.win.statusBar().showMessage(
                'Repository access: OK (%s).' % self.commands.repo_url, 6000)
            return

        stderr = (result.stderr or result.stdout or result.error or '').strip()
        category, message, hints = github.classify_ls_remote_error(
            stderr, self.commands.repo_url, self.commands.branch)
        if category == 'ok':
            category = 'unknown'
            message = 'git ls-remote exited with %s' % result.describe()
            hints = [command_text]
        self.access_label.setText('Repository access: FAILED — %s' % message)
        lines = ['Access: FAILED (%s)' % category, '', message, '',
                 'Run in a terminal:']
        lines.extend('  %s' % hint for hint in hints)
        lines.extend(['', 'The GUI runs:', '  %s' % command_text])
        if stderr:
            lines.extend(['', 'git output:', stderr[-1500:]])
        self.access_detail.setPlainText('\n'.join(lines))
        self.win.statusBar().showMessage(
            'Repository access failed (%s); see the GitHub tab.' % category,
            8000)

    # -- actions ----------------------------------------------------------
    def open_signin_dialog(self):
        """Open the in-window GitHub sign-in dialog (no terminal, v0.0016)."""
        # A user may have just installed gh from the Dependencies tab: re-probe
        # PATH (cheap, no subprocess) so the dialog reflects the current state.
        self._refresh_gh_presence()
        dialog = GitHubSignInDialog(self, window=self.win, tab=self,
                                    gh_command=self._gh_path)
        dialog.signed_in.connect(self._on_signed_in)
        dialog.open_dependencies_requested.connect(self._focus_dependencies)
        self.last_signin_dialog = dialog
        self.last_signin_request = True
        if self.win.testing:
            # Never pop a modal in tests/self-test: the dialog is inspectable.
            return dialog
        dialog.exec_()
        return dialog

    def _on_signed_in(self, login: str) -> None:
        self.win.statusBar().showMessage(
            'Signed in to GitHub%s; refreshing status…'
            % ((' as %s' % login) if login else ''), 8000)
        self.refresh()
        self.check_repository_access()

    def _focus_dependencies(self) -> None:
        self.win.tabs.setCurrentWidget(self.win.deps_tab)

    def setup_git(self) -> None:
        """Run ``gh auth setup-git`` asynchronously, then re-check."""
        if not self._gh_path:
            self._refresh_gh_presence()
        if not self._gh_path:
            self.win.statusBar().showMessage(
                'The GitHub CLI (gh) is not installed; install it from the '
                'Dependencies tab.', 8000)
            return
        self.credential_label.setText(
            'Git credential helper: configuring via gh auth setup-git ...')
        self._capture(self.commands.setup_git_argv(), self._on_setup_git,
                      timeout=20.0)

    def check_repository_access(self) -> None:
        """Run ``git ls-remote`` read-only, without interactive prompts."""
        argv = self.commands.ls_remote_argv()
        self.access_label.setText(
            'Repository access: checking %s (branch %s) ...'
            % (self.commands.repo_url, self.commands.branch))
        self.access_detail.setPlainText('Running:\n  %s\n'
                                        % shlex.join(argv))
        self.win.statusBar().showMessage(
            'Checking repository access: %s' % shlex.join(argv), 6000)
        self._capture(argv, self._on_repository_access, timeout=30.0,
                      env=github.GitHubCommands.ls_remote_env())

    def copy_manual_steps(self) -> None:
        self._copy_text(self.manual_steps.toPlainText())

    # -- helpers ----------------------------------------------------------
    def _copy_text(self, text: str) -> None:
        try:
            QApplication.clipboard().setText(str(text))
        except (RuntimeError, AttributeError):  # pragma: no cover - no clipboard
            return
        self.win.statusBar().showMessage(
            'Copied to the clipboard (%d characters).' % len(str(text)), 5000)

    def on_activated(self) -> None:
        if self._loaded:
            return
        self._loaded = True
        # Tests/self-test may select the tab (e.g. --github) without probes:
        # no real gh/git command may run in an offscreen test process.
        if self.win.testing:
            return
        self.refresh()


# ---------------------------------------------------------------------------
# entry point
# ---------------------------------------------------------------------------
def _ensure_app() -> QApplication:
    app = QApplication.instance()
    if app is not None:
        return app
    try:
        QApplication.setAttribute(Qt.AA_EnableHighDpiScaling, True)
        QApplication.setAttribute(Qt.AA_UseHighDpiPixmaps, True)
    except Exception:  # pragma: no cover - older Qt
        pass
    app = QApplication(sys.argv[:1])
    app.setApplicationName(__app_name__)
    app.setApplicationDisplayName(__app_name__)
    return app


def run_cli(argv=None) -> int:
    """CLI entry point: launch the window or run the ``--self-test`` check."""
    parser = argparse.ArgumentParser(
        prog='m2tw-build-manager',
        description='M2TW Build Manager — PyQt5 configuration GUI for the '
                    'REX/M2EX build tool.')
    parser.add_argument('--config', metavar='PATH',
                        help='launcher settings file (default: '
                             '~/.config/m2tw-latest-build.env)')
    parser.add_argument('--repo-dir', metavar='PATH',
                        help='build tool repository root (default: the parent '
                             'of gui/)')
    parser.add_argument('--self-test', action='store_true',
                        help='build the window offscreen, run light checks and exit')
    parser.add_argument('--version', action='store_true',
                        help='print the GUI and build-tool versions and exit')
    parser.add_argument('--check-updates', action='store_true',
                        help='check GitHub for a newer tool release and exit')
    parser.add_argument('--github', action='store_true',
                        help='open the window on the GitHub tab')
    parser.add_argument('--github-signin', action='store_true',
                        help='open the window on the GitHub tab with the '
                             'in-window sign-in dialog shown')
    args = parser.parse_args(argv)

    repo = paths.repo_dir(args.repo_dir)

    if args.version:
        # Both versions are printed distinctly: __version__ is the GUI program
        # version, the tool version comes from <repo>/VERSION (v0.0015).
        tool_version, tool_source = paths.tool_version_details(repo)
        print('%s GUI %s' % (__app_name__, __version__))
        print('Tool version: %s (from %s)' % (tool_version, tool_source))
        return 0

    if args.check_updates:
        tool_version, _source = paths.tool_version_details(repo)
        result = updates.check_for_updates(tool_version)
        print(result.message())
        return 0 if result.ok else 1

    if args.self_test:
        os.environ.setdefault('QT_QPA_PLATFORM', 'offscreen')
    elif not (os.environ.get('DISPLAY') or os.environ.get('WAYLAND_DISPLAY')
              or os.environ.get('QT_QPA_PLATFORM')):
        paths.eprint('m2tw-build-manager: no graphical session found '
                     '(DISPLAY/WAYLAND_DISPLAY unset).')
        paths.eprint('For a headless check run: '
                     'QT_QPA_PLATFORM=offscreen python3 -m '
                     'gui.m2tw_build_manager --self-test')
        return 3

    config_path = paths.config_path(args.config)
    app = _ensure_app()
    try:
        window = MainWindow(config_path, repo, testing=args.self_test)
    except Exception:
        traceback.print_exc()
        paths.eprint('m2tw-build-manager: could not start the GUI.')
        return 1

    if args.github or args.github_signin:
        # --github / --github-signin: select the GitHub tab (testing/self-test
        # only records the sign-in request; no modal is opened there).
        window.open_github(signin=args.github_signin)

    if args.self_test:
        print('self-test: constructing the window offscreen ...')
        window.show()
        app.processEvents()
        problems = window.self_check()
        window.close()
        app.processEvents()
        if problems:
            for problem in problems:
                paths.eprint('self-test: FAIL: %s' % problem)
            return 1
        print('self-test: tabs = %s' % ', '.join(
            window.tabs.tabText(index) for index in range(window.tabs.count())))
        print('self-test: tab = %s'
              % window.tabs.tabText(window.tabs.currentIndex()))
        print('self-test: sign-in requested = %s'
              % ('yes' if window.signin_requested else 'no'))
        print('self-test: tool version = %s (from %s)'
              % (window.tool_version, window.tool_version_source))
        print('self-test: settings file = %s' % config_path)
        print('self-test: repository = %s' % repo)
        print('self-test: branches = %s'
              % ', '.join(window.build_tab.selected_branches()))
        print('self-test: OK')
        return 0

    window.show()
    window.start_initial_background_checks()
    if args.github or args.github_signin:
        window.open_github(signin=args.github_signin)
    return app.exec_()
