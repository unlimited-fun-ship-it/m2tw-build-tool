"""Modding tab: friendly event vocabulary and a draft derived-event designer.

This is a prototype UI over generated engine metadata. It deliberately does not
pretend that derived events already run: the engine still needs a generic
derived-event layer before a saved draft can be loaded. The tab lets a modder
explore the real engine event/condition vocabulary without reading C++ and
draft a new named event from those building blocks.
"""

from __future__ import annotations

import json
import re
from pathlib import Path
from typing import Any

from PyQt5.QtCore import Qt, QThread, pyqtSignal
from PyQt5.QtWidgets import (
    QComboBox,
    QCompleter,
    QCheckBox,
    QFileDialog,
    QFrame,
    QGroupBox,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QListWidget,
    QListWidgetItem,
    QMessageBox,
    QPlainTextEdit,
    QPushButton,
    QScrollArea,
    QSizePolicy,
    QSpinBox,
    QSplitter,
    QTabWidget,
    QVBoxLayout,
    QWidget,
)

from .action_library import (
    ACTION_SPECS,
    action_cpp,
    action_includes,
    action_requirements,
    action_summary,
    validate_action,
)
from .condition_rules import (
    available_tokens_for_context,
    available_tokens_for_exports,
    missing_requirement,
)
from .event_source import apply_event_to_branch
from .hook_templates import HOOK_TEMPLATES
from .mod_deploy import deploy_event

_NAME_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
_COUNTER_NAME_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
_VOCAB_PATH = Path(__file__).with_name("modding_vocab.json")

_EVENT_KINDS = (
    ("native", "Brand-new native event"),
    ("derived", "Derived from an existing engine event"),
)

_TRIGGER_SOURCES = (
    ("script", "Script-fired"),
    ("state", "State-evaluated"),
    ("both", "Both (script + state)"),
    ("native_hook", "Generated native hook (advanced)"),
)
_TRIGGER_SOURCE_LABELS = dict(_TRIGGER_SOURCES)

_CONTEXT_SCOPES = (
    ("global", "Global"),
    ("faction", "Faction"),
    ("settlement", "Settlement"),
    ("character", "Character"),
)

_HOOK_TEMPLATES = tuple(
    (key, entry["label"], entry["context"], entry["description"])
    for key, entry in HOOK_TEMPLATES.items()
)

_CONTEXT_BASES = {
    "global": ("EVENT_TRIGGER", "", "", ""),
    "faction": (
        "FACTION_EVENT_TRIGGER",
        "FACTION& faction",
        "FACTION_EVENT_TRIGGER(faction)",
        "faction",
    ),
    "settlement": (
        "SETTLEMENT_EVENT_TRIGGER",
        "const SETTLEMENT& settlement",
        "SETTLEMENT_EVENT_TRIGGER(settlement)",
        "settlement, faction",
    ),
    "character": (
        "NC_CHARACTER_RECORD_EVENT_TRIGGER",
        "CHARACTER_RECORD& character_record",
        "NC_CHARACTER_RECORD_EVENT_TRIGGER(character_record)",
        "character_record, faction, region_id",
    ),
}

_HOOK_FIRE_EXPRESSIONS = {
    key: entry["fire_expression"] for key, entry in HOOK_TEMPLATES.items()
}


class _WheelGuardCombo(QComboBox):
    """Only change selection with the wheel after the user has clicked/focused it."""

    def wheelEvent(self, event) -> None:
        if self.hasFocus():
            super().wheelEvent(event)
        else:
            event.ignore()


class _WheelGuardPlainTextEdit(QPlainTextEdit):
    """Only scroll the text with the wheel after the user has clicked/focused it."""

    def wheelEvent(self, event) -> None:
        if self.hasFocus():
            super().wheelEvent(event)
        else:
            event.ignore()


class _WheelGuardListWidget(QListWidget):
    """Only scroll the list with the wheel after the user has clicked/focused it."""

    def wheelEvent(self, event) -> None:
        if self.hasFocus():
            super().wheelEvent(event)
        else:
            event.ignore()


class _WheelGuardSpinBox(QSpinBox):
    """Only change the number with the wheel after the user has clicked/focused it."""

    def wheelEvent(self, event) -> None:
        if self.hasFocus():
            super().wheelEvent(event)
        else:
            event.ignore()


class _BranchInsertThread(QThread):
    """Apply and commit an event without blocking the GUI's event loop."""

    succeeded = pyqtSignal(object)
    failed = pyqtSignal(str)

    def __init__(
        self,
        payload: dict[str, Any],
        repo_path: Path,
        branch: str,
        remote_only: bool,
        source_url: str,
        ports: list[str] | tuple[str, ...],
        parent=None,
    ):
        super().__init__(parent)
        self._payload = payload
        self._repo_path = repo_path
        self._branch = branch
        self._remote_only = remote_only
        self._source_url = source_url
        self._ports = list(ports)

    def run(self) -> None:
        try:
            result = apply_event_to_branch(
                self._payload,
                self._repo_path,
                self._branch,
                remote_only=self._remote_only,
                source_url=self._source_url,
                ports=self._ports,
            )
        except Exception as exc:  # surface git/source errors in the GUI thread
            self.failed.emit(str(exc))
            return
        self.succeeded.emit(result)


def load_vocabulary(path: Path | None = None) -> dict[str, Any]:
    """Load the generated vocabulary, returning a usable empty structure on failure."""
    vocab_path = path or _VOCAB_PATH
    try:
        data = json.loads(vocab_path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {
            "format": 0,
            "generated_from": {},
            "ports": [],
            "_error": "Vocabulary file unavailable: %s" % vocab_path,
        }
    if not isinstance(data, dict) or not isinstance(data.get("ports"), list):
        return {
            "format": 0,
            "generated_from": {},
            "ports": [],
            "_error": "Vocabulary file has an unsupported shape.",
        }
    return data


class ModdingTab(QWidget):
    """Plain-language event browser plus a draft event-definition designer."""

    def __init__(self, parent=None):
        super().__init__(parent)
        self.win = parent
        self._branch_catalog_loaded = False
        self._branch_insert_thread: _BranchInsertThread | None = None
        self._branch_insert_event = ""
        self.vocab = load_vocabulary()
        self._ports: dict[str, dict[str, Any]] = {
            p.get("key"): p for p in self.vocab.get("ports", []) if p.get("key")
        }
        self._current_port: dict[str, Any] | None = None
        self._current_events: list[dict[str, Any]] = []
        self._current_conditions: list[dict[str, Any]] = []
        self._event_by_name: dict[str, dict[str, Any]] = {}
        self._condition_by_name: dict[str, dict[str, Any]] = {}
        self._condition_rows: list[dict[str, Any]] = []
        self._action_rows: list[dict[str, Any]] = []
        self._updating = False
        self._build_ui()
        self._populate_ports()
        self._on_port_changed()
        self._refresh_sections()
        branches_tab = self._branches_tab()
        if branches_tab is not None:
            branches_tab.branchesChanged.connect(self._on_branches_changed)
        self._reload_branch_choices()

    # -- UI construction -------------------------------------------------
    def _build_ui(self) -> None:
        outer = QVBoxLayout(self)
        outer.setContentsMargins(6, 6, 6, 6)
        outer.setSpacing(4)

        title = QLabel("Modding — design new events from the engine's vocabulary")
        title.setStyleSheet("font-size: 15pt; font-weight: 600;")
        outer.addWidget(title)

        intro = QLabel(
            "Design a brand-new native event, or derive one from an existing engine event, "
            "using plain-language dropdowns. For a native event you choose its trigger source: "
            "fired from a script, evaluated from game state, both, or an advanced generated "
            "native hook at a vetted engine point. Native-hook events can be committed to "
            "a branch, but compilation and branch builds are not wired in."
        )
        intro.setWordWrap(True)
        intro.setTextFormat(Qt.PlainText)
        outer.addWidget(intro)

        controls = QHBoxLayout()
        controls.addWidget(QLabel("Game:"))
        self.port_combo = _WheelGuardCombo()
        self.port_combo.setMinimumWidth(260)
        self.port_combo.currentIndexChanged.connect(self._on_port_changed)
        controls.addWidget(self.port_combo)
        self.source_label = QLabel()
        self.source_label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        controls.addWidget(self.source_label, 1)
        outer.addLayout(controls)

        branch_row = QHBoxLayout()
        branch_row.addWidget(QLabel("Branch to modify:"))
        self.branch_combo = _WheelGuardCombo()
        self.branch_combo.setMinimumWidth(280)
        self.branch_combo.currentIndexChanged.connect(self._on_branch_changed)
        branch_row.addWidget(self.branch_combo)
        self.branch_refresh_button = QPushButton("Refresh branches")
        self.branch_refresh_button.clicked.connect(self._refresh_branches)
        branch_row.addWidget(self.branch_refresh_button)
        self.both_games_checkbox = QCheckBox("Both games")
        self.both_games_checkbox.setToolTip(
            "Insert this event into both REX and M2EX source trees in the same branch."
        )
        self.both_games_checkbox.toggled.connect(self._on_branch_changed)
        branch_row.addWidget(self.both_games_checkbox)
        self.branch_note_label = QLabel()
        self.branch_note_label.setWordWrap(True)
        self.branch_note_label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        branch_row.addWidget(self.branch_note_label, 1)
        outer.addLayout(branch_row)

        self.error_label = QLabel()
        self.error_label.setWordWrap(True)
        self.error_label.setStyleSheet("color: #b00020;")
        self.error_label.hide()
        outer.addWidget(self.error_label)

        splitter = QSplitter(Qt.Horizontal)
        splitter.addWidget(self._build_browser())
        builder_scroll = QScrollArea()
        builder_scroll.setWidgetResizable(True)
        builder_scroll.setFrameShape(QFrame.NoFrame)
        builder_scroll.setWidget(self._build_builder())
        splitter.addWidget(builder_scroll)
        splitter.setStretchFactor(0, 1)
        splitter.setStretchFactor(1, 1)
        splitter.setSizes([430, 650])
        outer.addWidget(splitter, 1)

        note = QLabel(
            "The vocabulary is generated from the engine source (not from a hand-written "
            "list). Saving a draft writes JSON only. Insert into branch commits generated "
            "code to existing engine files in the chosen local branch; pushing and "
            "compilation remain separate steps."
        )
        note.setWordWrap(True)
        note.setTextFormat(Qt.PlainText)
        note.setStyleSheet("color: #666;")
        outer.addWidget(note)

    # -- branch picker ---------------------------------------------------
    def _branches_tab(self):
        return getattr(self.win, "branches_tab", None)

    def _on_branches_changed(self) -> None:
        self._branch_catalog_loaded = True
        self._reload_branch_choices()

    def _reload_branch_choices(self) -> None:
        tab = self._branches_tab()
        previous = self.branch_combo.currentData()
        local: list[dict[str, Any]] = []
        remote: list[dict[str, Any]] = []
        if tab is not None:
            local, remote = tab.branch_catalog()
        local_names = {str(entry.get("name", "")) for entry in local if entry.get("name")}
        branches: list[tuple[str, str]] = []
        for entry in local:
            name = str(entry.get("name", "")).strip()
            if name:
                branches.append(("local", name))
        for entry in remote:
            name = str(entry.get("name", "")).strip()
            if name and name not in local_names:
                branches.append(("remote", name))

        self.branch_combo.blockSignals(True)
        self.branch_combo.clear()
        for kind, name in branches:
            label = name if kind == "local" else "%s (remote — create local)" % name
            self.branch_combo.addItem(label, (kind, name))
            self.branch_combo.setItemData(
                self.branch_combo.count() - 1,
                "Remote-only branch: inserting creates a local branch and commits."
                if kind == "remote"
                else "Local branch: inserting commits the generated event here.",
                Qt.ToolTipRole,
            )
        if not branches:
            self.branch_combo.addItem("No branches loaded — press Refresh branches", None)
        restored = False
        if previous is not None:
            for index in range(self.branch_combo.count()):
                if self.branch_combo.itemData(index) == previous:
                    self.branch_combo.setCurrentIndex(index)
                    restored = True
                    break
        if not restored and branches:
            self.branch_combo.setCurrentIndex(0)
        self.branch_combo.blockSignals(False)
        self._branch_catalog_loaded = bool(
            tab is not None and tab.has_branch_catalog()
        )
        self._on_branch_changed()

    def _on_branch_changed(self, *_args) -> None:
        data = self.branch_combo.currentData()
        if not isinstance(data, tuple) or len(data) != 2:
            self.branch_note_label.setText(
                "Load branches with Refresh branches, or create one in the Branches tab."
            )
            return
        kind, name = data
        if kind == "remote":
            self.branch_note_label.setText(
                "Remote-only branch %s: inserting creates a local copy and commits." % name
            )
        else:
            self.branch_note_label.setText(
                "Local branch %s: inserting commits the generated event here." % name
            )
        if self.both_games_checkbox.isChecked():
            self.branch_note_label.setText(
                self.branch_note_label.text()
                + " Both games (REX and M2EX) will be modified."
            )

    def _insertion_ports(self) -> list[str]:
        primary = self.current_port_key()
        if not primary:
            return []
        ports = [primary]
        if self.both_games_checkbox.isChecked():
            for key in ("rex", "m2ex"):
                if key not in ports:
                    ports.append(key)
        return ports

    def _conditions_missing_from_ports(self, ports: list[str]) -> list[str]:
        conditions = (
            self._collect_conditions() if self._conditions_apply() else []
        )
        selected = {
            str(condition.get("condition", ""))
            for condition in conditions
            if condition.get("condition")
        }
        missing: list[str] = []
        for port in ports:
            entry = self._ports.get(port, {})
            available = {
                str(condition.get("name", ""))
                for condition in entry.get("conditions", [])
            }
            for name in sorted(selected - available):
                missing.append("%s (not in %s)" % (name, entry.get("label", port)))
        return missing

    def _refresh_branches(self) -> None:
        tab = self._branches_tab()
        if tab is None:
            self.branch_note_label.setText("No branch repository is available.")
            return
        if tab.is_running():
            self.branch_note_label.setText("Branch refresh is already running…")
            return
        self.branch_note_label.setText("Refreshing branches…")
        tab.refresh_branches()

    def on_activated(self) -> None:
        self._reload_branch_choices()
        tab = self._branches_tab()
        if tab is None or getattr(self.win, "testing", False):
            return
        if not self._branch_catalog_loaded and not tab.is_running():
            self.branch_note_label.setText("Refreshing branches…")
            tab.refresh_branches()

    def _build_browser(self) -> QWidget:
        box = QGroupBox("Engine vocabulary")
        layout = QVBoxLayout(box)
        layout.setContentsMargins(4, 4, 4, 4)

        self.vocab_tabs = QTabWidget()

        events_page = QWidget()
        events_layout = QVBoxLayout(events_page)
        self.event_filter = QLineEdit()
        self.event_filter.setPlaceholderText("Filter events by plain label, token, or description…")
        self.event_filter.textChanged.connect(
            lambda text: self._filter_list(self.event_list, text)
        )
        events_layout.addWidget(self.event_filter)
        self.event_list = _WheelGuardListWidget()
        self.event_list.setAlternatingRowColors(True)
        self.event_list.currentItemChanged.connect(self._on_event_item_changed)
        events_layout.addWidget(self.event_list, 1)
        self.event_detail = self._detail_view()
        events_layout.addWidget(self.event_detail)
        self.vocab_tabs.addTab(events_page, "Events")

        conditions_page = QWidget()
        conditions_layout = QVBoxLayout(conditions_page)
        self.condition_filter = QLineEdit()
        self.condition_filter.setPlaceholderText(
            "Filter conditions by plain label, token, or description…"
        )
        self.condition_filter.textChanged.connect(
            lambda text: self._filter_list(self.condition_list, text)
        )
        conditions_layout.addWidget(self.condition_filter)
        self.condition_list = _WheelGuardListWidget()
        self.condition_list.setAlternatingRowColors(True)
        self.condition_list.currentItemChanged.connect(self._on_condition_item_changed)
        conditions_layout.addWidget(self.condition_list, 1)
        self.condition_detail = self._detail_view()
        conditions_layout.addWidget(self.condition_detail)
        self.vocab_tabs.addTab(conditions_page, "Conditions")

        layout.addWidget(self.vocab_tabs)
        return box

    def _detail_view(self) -> QPlainTextEdit:
        view = _WheelGuardPlainTextEdit()
        view.setReadOnly(True)
        view.setMinimumHeight(130)
        view.setPlaceholderText("Select an item to see its description and details.")
        return view

    def _build_builder(self) -> QWidget:
        box = QGroupBox("Design a new event")
        layout = QVBoxLayout(box)
        layout.setContentsMargins(4, 4, 4, 4)

        label = QLabel("Name the new event")
        label.setStyleSheet("font-weight: 600;")
        layout.addWidget(label)
        self.name_edit = QLineEdit()
        self.name_edit.setPlaceholderText("e.g. AlienInvasionStarts")
        self.name_edit.textChanged.connect(self._on_name_changed)
        layout.addWidget(self.name_edit)

        label = QLabel("Event type")
        label.setStyleSheet("font-weight: 600;")
        layout.addWidget(label)
        self.kind_combo = _WheelGuardCombo()
        for key, text in _EVENT_KINDS:
            self.kind_combo.addItem(text, key)
        layout.addWidget(self.kind_combo)

        self.base_event_section = QWidget()
        base_layout = QVBoxLayout(self.base_event_section)
        base_layout.setContentsMargins(0, 0, 0, 0)
        label = QLabel("Base engine event")
        label.setStyleSheet("font-weight: 600;")
        base_layout.addWidget(label)
        self.base_event_combo = self._searchable_combo()
        self.base_event_combo.currentTextChanged.connect(self._on_base_event_changed)
        base_layout.addWidget(self.base_event_combo)
        self.base_event_detail = QLabel()
        self.base_event_detail.setWordWrap(True)
        self.base_event_detail.setTextFormat(Qt.PlainText)
        base_layout.addWidget(self.base_event_detail)
        layout.addWidget(self.base_event_section)

        self.native_section = QWidget()
        native_layout = QVBoxLayout(self.native_section)
        native_layout.setContentsMargins(0, 0, 0, 0)

        label = QLabel("Trigger source")
        label.setStyleSheet("font-weight: 600;")
        native_layout.addWidget(label)
        self.trigger_source_combo = _WheelGuardCombo()
        for key, text in _TRIGGER_SOURCES:
            self.trigger_source_combo.addItem(text, key)
        native_layout.addWidget(self.trigger_source_combo)

        self.context_label = QLabel("Evaluation scope")
        self.context_label.setStyleSheet("font-weight: 600;")
        native_layout.addWidget(self.context_label)
        self.context_combo = _WheelGuardCombo()
        for key, text in _CONTEXT_SCOPES:
            self.context_combo.addItem(text, key)
        native_layout.addWidget(self.context_combo)

        self.hook_warning_label = QLabel(
            "Advanced mode: injects generated C++ at a real engine hook site and "
            "needs a rebuild per change. Compile/runtime failures are possible; "
            "only vetted templates are offered."
        )
        self.hook_warning_label.setWordWrap(True)
        self.hook_warning_label.setTextFormat(Qt.PlainText)
        self.hook_warning_label.setStyleSheet("color: #9a5b00;")
        self.hook_warning_label.setMinimumHeight(48)
        native_layout.addWidget(self.hook_warning_label)

        self.hook_template_label = QLabel("Known-safe hook template")
        self.hook_template_label.setStyleSheet("font-weight: 600;")
        native_layout.addWidget(self.hook_template_label)
        self.hook_template_combo = _WheelGuardCombo()
        for key, text, _context, description in _HOOK_TEMPLATES:
            self.hook_template_combo.addItem(text, key)
            self.hook_template_combo.setItemData(
                self.hook_template_combo.count() - 1,
                description,
                Qt.ToolTipRole,
            )
        native_layout.addWidget(self.hook_template_combo)
        self.hook_template_detail = QLabel()
        self.hook_template_detail.setWordWrap(True)
        self.hook_template_detail.setTextFormat(Qt.PlainText)
        self.hook_template_detail.setMinimumHeight(38)
        native_layout.addWidget(self.hook_template_detail)
        layout.addWidget(self.native_section)

        conditions_box = QGroupBox("Conditions")
        conditions_layout = QVBoxLayout(conditions_box)
        mode_row = QHBoxLayout()
        mode_row.addWidget(QLabel("Match:"))
        self.condition_mode_combo = _WheelGuardCombo()
        self.condition_mode_combo.addItem("All must be true (AND)", "all")
        self.condition_mode_combo.addItem("At least one must be true (OR)", "any")
        self.condition_mode_combo.currentIndexChanged.connect(self._update_preview)
        mode_row.addWidget(self.condition_mode_combo, 1)
        conditions_layout.addLayout(mode_row)
        self.context_warning_label = QLabel()
        self.context_warning_label.setWordWrap(True)
        self.context_warning_label.setTextFormat(Qt.PlainText)
        self.context_warning_label.setStyleSheet("color: #b00020;")
        self.context_warning_label.hide()
        conditions_layout.addWidget(self.context_warning_label)
        self.conditions_container = QWidget()
        self.conditions_rows_layout = QVBoxLayout(self.conditions_container)
        self.conditions_rows_layout.setContentsMargins(0, 0, 0, 0)
        self.conditions_rows_layout.setSpacing(8)
        conditions_layout.addWidget(self.conditions_container)
        self.add_condition_button = QPushButton("+ Add condition")
        self.add_condition_button.clicked.connect(self._add_condition_row)
        conditions_layout.addWidget(self.add_condition_button)
        layout.addWidget(conditions_box)
        self.conditions_box = conditions_box

        self.fire_section = QWidget()
        fire_layout = QVBoxLayout(self.fire_section)
        fire_layout.setContentsMargins(0, 0, 0, 0)
        label = QLabel("Fire policy")
        label.setStyleSheet("font-weight: 600;")
        fire_layout.addWidget(label)
        self.fire_combo = _WheelGuardCombo()
        self.fire_combo.addItem("Every time the conditions match", False)
        self.fire_combo.addItem("Only the first time the conditions match", True)
        self.fire_combo.currentIndexChanged.connect(self._update_preview)
        fire_layout.addWidget(self.fire_combo)
        layout.addWidget(self.fire_section)

        self.actions_box = QGroupBox("DO — when this event fires")
        actions_layout = QVBoxLayout(self.actions_box)
        self.actions_container = QWidget()
        self.actions_rows_layout = QVBoxLayout(self.actions_container)
        self.actions_rows_layout.setContentsMargins(0, 0, 0, 0)
        self.actions_rows_layout.setSpacing(8)
        actions_layout.addWidget(self.actions_container)
        self.add_action_button = QPushButton("+ Add action")
        self.add_action_button.clicked.connect(self._add_action_row)
        actions_layout.addWidget(self.add_action_button)
        action_hint = QLabel(
            "Actions run when the event fires. Event counters are global and start "
            "at 0 (a missing counter reads as 0); read them with EventCounter / "
            "I_EventCounter. I_CompareCounter reads a different (script) counter."
        )
        action_hint.setWordWrap(True)
        action_hint.setTextFormat(Qt.PlainText)
        action_hint.setStyleSheet("color: #666;")
        actions_layout.addWidget(action_hint)
        layout.addWidget(self.actions_box)

        preview_header = QHBoxLayout()
        self.preview_label = QLabel("Draft preview (plain language)")
        self.preview_label.setStyleSheet("font-weight: 600;")
        preview_header.addWidget(self.preview_label)
        preview_header.addStretch(1)
        self.cpp_checkbox = QCheckBox("Show generated C++")
        self.cpp_checkbox.toggled.connect(self._update_preview)
        preview_header.addWidget(self.cpp_checkbox)
        layout.addLayout(preview_header)
        self.preview = _WheelGuardPlainTextEdit()
        self.preview.setReadOnly(True)
        self.preview.setMinimumHeight(170)
        self.preview.setPlaceholderText(
            "Name an event and choose its trigger source to see a draft definition."
        )
        layout.addWidget(self.preview, 1)

        buttons = QHBoxLayout()
        self.copy_button = QPushButton("Copy preview")
        self.copy_button.clicked.connect(self._copy_preview)
        buttons.addWidget(self.copy_button)
        self.generate_button = QPushButton("Generate C++ file…")
        self.generate_button.clicked.connect(self._generate_cpp_file)
        buttons.addWidget(self.generate_button)
        self.apply_source_button = QPushButton("Insert into branch…")
        self.apply_source_button.clicked.connect(self._insert_into_branch)
        buttons.addWidget(self.apply_source_button)
        self.save_button = QPushButton("Save draft JSON…")
        self.save_button.clicked.connect(self._save_draft)
        buttons.addWidget(self.save_button)
        layout.addLayout(buttons)

        output_box = QGroupBox("Mod output")
        output_layout = QVBoxLayout(output_box)
        output_layout.setContentsMargins(4, 4, 4, 4)
        output_row = QHBoxLayout()
        output_row.addWidget(QLabel("Output format:"))
        self.output_format_combo = _WheelGuardCombo()
        self.output_format_combo.addItem("Campaign script monitor", "campaign")
        self.output_format_combo.addItem("Squirrel plugin", "squirrel")
        self.output_format_combo.addItem("Lua plugin (EOP)", "lua")
        output_row.addWidget(self.output_format_combo, 1)
        output_row.addWidget(QLabel("Campaign folder:"))
        self.campaign_name_edit = QLineEdit("imperial_campaign")
        self.campaign_name_edit.setMaximumWidth(180)
        output_row.addWidget(self.campaign_name_edit)
        self.output_button = QPushButton("Write mod files…")
        self.output_button.setToolTip(
            "Write the selected output into a mod folder. Existing files are "
            "backed up under .m2tw-build-manager/backups before modification."
        )
        self.output_button.clicked.connect(self._deploy_mod_files)
        output_row.addWidget(self.output_button)
        output_layout.addLayout(output_row)
        output_hint = QLabel(
            "Campaign output adds a managed include_script file to the selected "
            "campaign; plugin output adds a generated module and a managed require "
            "line to an existing mod plugin entry."
        )
        output_hint.setWordWrap(True)
        output_hint.setTextFormat(Qt.PlainText)
        output_hint.setStyleSheet("color: #666;")
        output_layout.addWidget(output_hint)
        layout.addWidget(output_box)

        self.status_label = QLabel()
        self.status_label.setWordWrap(True)
        self.status_label.setTextFormat(Qt.PlainText)
        self.status_label.setStyleSheet("color: #666;")
        layout.addWidget(self.status_label)

        self.kind_combo.currentIndexChanged.connect(self._on_kind_changed)
        self.trigger_source_combo.currentIndexChanged.connect(
            self._on_trigger_source_changed
        )
        self.context_combo.currentIndexChanged.connect(self._update_preview)
        self.hook_template_combo.currentIndexChanged.connect(
            self._on_hook_template_changed
        )
        return box

    def _searchable_combo(self) -> QComboBox:
        combo = _WheelGuardCombo()
        combo.setEditable(True)
        combo.setInsertPolicy(QComboBox.NoInsert)
        combo.setSizeAdjustPolicy(QComboBox.AdjustToMinimumContentsLengthWithIcon)
        combo.setMinimumContentsLength(12)
        combo.setSizePolicy(QSizePolicy.Expanding, QSizePolicy.Fixed)
        complement = combo.completer()
        if complement is not None:
            complement.setCompletionMode(QCompleter.PopupCompletion)
            complement.setFilterMode(Qt.MatchContains)
        return combo

    # -- vocabulary population ------------------------------------------
    def _populate_ports(self) -> None:
        self._updating = True
        try:
            self.port_combo.clear()
            for key, port in self._ports.items():
                self.port_combo.addItem(port.get("label", key), key)
            if self.port_combo.count() == 0:
                self._show_error(
                    self.vocab.get("_error")
                    or "No generated event vocabulary is available. Run tools/gen_modding_vocab.py."
                )
        finally:
            self._updating = False

    def _on_port_changed(self, *_args) -> None:
        if self._updating:
            return
        key = self.port_combo.currentData()
        self._current_port = self._ports.get(key)
        if not self._current_port:
            return
        self._current_events = list(self._current_port.get("events", []))
        self._current_conditions = list(self._current_port.get("conditions", []))
        self._event_by_name = {e["name"]: e for e in self._current_events}
        self._condition_by_name = {c["name"]: c for c in self._current_conditions}
        self._clear_error()
        self._populate_browser()
        self._populate_base_events()
        self._clear_condition_rows()
        self._update_source_label()
        self._update_preview()

    def _populate_browser(self) -> None:
        self._updating = True
        try:
            for widget in (self.event_list, self.condition_list):
                widget.clear()
            self._add_list_items(self.event_list, self._current_events)
            self._add_list_items(self.condition_list, self._current_conditions)
        finally:
            self._updating = False
        self.event_detail.clear()
        self.condition_detail.clear()
        self.vocab_tabs.setTabText(0, "Events (%d)" % len(self._current_events))
        self.vocab_tabs.setTabText(1, "Conditions (%d)" % len(self._current_conditions))

    def _add_list_items(self, widget: QListWidget, entries: list[dict[str, Any]]) -> None:
        for entry in entries:
            item = QListWidgetItem(
                "%s  —  %s" % (entry.get("label", entry["name"]), entry["name"])
            )
            item.setData(Qt.UserRole, entry["name"])
            item.setToolTip(entry.get("description", ""))
            widget.addItem(item)

    def _populate_base_events(self) -> None:
        self._updating = True
        try:
            self.base_event_combo.clear()
            for entry in self._current_events:
                self._add_combo_entry(self.base_event_combo, entry)
            # Pick a familiar starting event when it is available.
            preferred = ("FactionTurnStart", "CharacterTurnStart")
            chosen = 0
            for name in preferred:
                idx = self.base_event_combo.findData(name)
                if idx >= 0:
                    chosen = idx
                    break
            if self.base_event_combo.count():
                self.base_event_combo.setCurrentIndex(chosen)
        finally:
            self._updating = False
        self._on_base_event_changed()

    def _add_combo_entry(self, combo: QComboBox, entry: dict[str, Any]) -> None:
        combo.addItem(
            "%s  —  %s" % (entry.get("label", entry["name"]), entry["name"]),
            entry["name"],
        )
        idx = combo.count() - 1
        combo.setItemData(idx, entry.get("description", ""), Qt.ToolTipRole)

    def _clear_condition_rows(self) -> None:
        for record in list(self._condition_rows):
            self._remove_condition(record, update=False)
        self._condition_rows = []

    def _update_source_label(self) -> None:
        source = self.vocab.get("generated_from", {})
        commit = str(source.get("commit", ""))
        short = commit[:12]
        ref = source.get("ref", "")
        bits = []
        if ref:
            bits.append("source %s" % ref)
        if short:
            bits.append("at %s" % short)
        if self._current_port:
            bits.append(
                "%d events / %d conditions"
                % (len(self._current_events), len(self._current_conditions))
            )
        self.source_label.setText(" · ".join(bits) if bits else "Vocabulary unavailable")

    # -- browser handlers ------------------------------------------------
    def _on_event_item_changed(self, current, _previous) -> None:
        if self._updating or current is None:
            return
        name = current.data(Qt.UserRole)
        entry = self._event_by_name.get(name)
        self.event_detail.setPlainText(self._describe_event(entry) if entry else "")

    def _on_condition_item_changed(self, current, _previous) -> None:
        if self._updating or current is None:
            return
        name = current.data(Qt.UserRole)
        entry = self._condition_by_name.get(name)
        self.condition_detail.setPlainText(
            self._describe_condition(entry) if entry else ""
        )

    def _filter_list(self, widget: QListWidget, text: str) -> None:
        needle = text.strip().casefold()
        for row in range(widget.count()):
            item = widget.item(row)
            searchable = "%s\n%s" % (item.text(), item.toolTip())
            item.setHidden(bool(needle) and needle not in searchable.casefold())

    def _describe_event(self, entry: dict[str, Any]) -> str:
        lines = [
            "%s  [%s]" % (entry.get("label", entry["name"]), entry["name"]),
            "Group: %s" % entry.get("category", "General"),
            "",
            entry.get("description", "") or "No description available.",
        ]
        exports = entry.get("exports") or []
        if exports:
            lines += ["", "Available context: %s" % ", ".join(exports)]
        else:
            lines += ["", "Available context: none (or not recorded)."]
        return "\n".join(lines)

    def _describe_condition(self, entry: dict[str, Any]) -> str:
        lines = [
            "%s  [%s]" % (entry.get("label", entry["name"]), entry["name"]),
            "Group: %s" % entry.get("category", "General"),
            "",
            entry.get("description", "") or "No description available.",
        ]
        requirements = entry.get("requirements", "").strip()
        parameters = entry.get("parameters", "").strip()
        if requirements and requirements.lower() != "none":
            lines += ["", "Used when: %s" % requirements]
        if parameters and parameters.lower() != "none":
            lines += ["Parameters: %s" % parameters]
        if entry.get("sample"):
            lines += ["", "Example: %s" % entry["sample"]]
        return "\n".join(lines)

    # -- base-event and condition builders -------------------------------
    def _entry_for_combo(self, combo: QComboBox, table: dict[str, dict[str, Any]]):
        # An editable combo can show typed text while still carrying the old
        # index. Resolve the visible text first so a partial filter is not
        # mistaken for a selection.
        idx = combo.findText(combo.currentText())
        name = combo.itemData(idx) if idx >= 0 else None
        if not name:
            name = combo.currentData()
        return table.get(name), name

    def _on_base_event_changed(self, *_args) -> None:
        if self._updating:
            return
        entry, _name = self._entry_for_combo(self.base_event_combo, self._event_by_name)
        if entry:
            self.base_event_detail.setText(
                "%s\nAvailable context: %s"
                % (
                    entry.get("description", "") or "No description available.",
                    ", ".join(entry.get("exports") or []) or "none recorded",
                )
            )
        else:
            self.base_event_detail.setText("")
        self._update_preview()

    # -- native-event source controls ------------------------------------
    def _kind(self) -> str:
        return str(self.kind_combo.currentData() or "native")

    def _trigger_source(self) -> str:
        return str(self.trigger_source_combo.currentData() or "script")

    def _is_native(self) -> bool:
        return self._kind() == "native"

    def _conditions_apply(self) -> bool:
        return (not self._is_native()) or self._trigger_source() in (
            "state",
            "both",
            "native_hook",
        )

    def _context_key(self) -> str:
        return str(self.context_combo.currentData() or "global")

    def _hook_entry(self) -> tuple[str, str, str, str] | None:
        key = self.hook_template_combo.currentData()
        for entry in _HOOK_TEMPLATES:
            if entry[0] == key:
                return entry
        return _HOOK_TEMPLATES[0] if _HOOK_TEMPLATES else None

    def _update_hook_detail(self) -> None:
        entry = self._hook_entry()
        if entry:
            self.hook_template_detail.setText(
                "%s\nEvent context: %s" % (entry[3], entry[2])
            )
        else:
            self.hook_template_detail.setText("")

    def _refresh_sections(self) -> None:
        native = self._is_native()
        source = self._trigger_source()
        conditions_visible = self._conditions_apply()
        self.base_event_section.setVisible(not native)
        self.native_section.setVisible(native)
        self.conditions_box.setVisible(conditions_visible)
        self.fire_section.setVisible(conditions_visible)
        context_visible = native and source in ("script", "state", "both")
        self.context_label.setVisible(context_visible)
        self.context_combo.setVisible(context_visible)
        if source in ("state", "both"):
            self.context_label.setText(
                "Evaluation scope (what the automatic check runs against)"
            )
        else:
            self.context_label.setText("Context (what the event carries)")
        hook_visible = native and source == "native_hook"
        for widget in (
            self.hook_warning_label,
            self.hook_template_label,
            self.hook_template_combo,
            self.hook_template_detail,
        ):
            widget.setVisible(hook_visible)
        self._update_hook_detail()

    def _on_kind_changed(self, *_args) -> None:
        if self._updating:
            return
        self._refresh_sections()
        self._update_preview()

    def _on_trigger_source_changed(self, *_args) -> None:
        if self._updating:
            return
        self._refresh_sections()
        self._update_preview()

    def _on_hook_template_changed(self, *_args) -> None:
        if self._updating:
            return
        self._update_hook_detail()
        self._update_preview()

    def _suggest_counter_name(self) -> str:
        name = self.name_edit.text().strip()
        if not name or not _NAME_RE.match(name):
            return ""
        stem = re.sub(r"(?<=[a-z0-9])(?=[A-Z])", "_", name)
        stem = re.sub(r"(?<=[A-Z])(?=[A-Z][a-z])", "_", stem)
        return stem.lower()

    def _on_name_changed(self, *_args) -> None:
        if self._updating:
            return
        self._update_preview()

    def _add_action_row(self) -> None:
        row = QWidget()
        row.setMinimumHeight(34)
        row.setSizePolicy(QSizePolicy.Preferred, QSizePolicy.Fixed)
        layout = QHBoxLayout(row)
        layout.setContentsMargins(0, 0, 0, 0)
        combo = _WheelGuardCombo()
        for key, spec in ACTION_SPECS.items():
            combo.addItem(spec.label, key)
            combo.setItemData(combo.count() - 1, spec.description, Qt.ToolTipRole)
        counter = QLineEdit()
        counter.setText(self._suggest_counter_name())
        extra = QLineEdit()
        extra.setMinimumWidth(100)
        value = _WheelGuardSpinBox()
        value.setRange(-2147483647, 2147483647)
        value.setValue(1)
        value.setMinimumWidth(90)
        remove = QPushButton("Remove")
        remove.setSizePolicy(QSizePolicy.Fixed, QSizePolicy.Fixed)
        layout.addWidget(combo, 2)
        layout.addWidget(counter, 2)
        layout.addWidget(extra, 2)
        layout.addWidget(value, 1)
        layout.addWidget(remove)
        record = {
            "widget": row,
            "combo": combo,
            "counter": counter,
            "extra": extra,
            "value": value,
        }
        self._action_rows.append(record)
        self.actions_rows_layout.addWidget(row)
        combo.currentIndexChanged.connect(
            lambda _index=0, current=record: self._on_action_changed(current)
        )
        counter.textChanged.connect(self._update_preview)
        extra.textChanged.connect(self._update_preview)
        value.valueChanged.connect(self._update_preview)
        remove.clicked.connect(
            lambda _checked=False, current=record: self._remove_action_row(current)
        )
        self._on_action_changed(record)
        self._update_preview()

    def _on_action_changed(self, record: dict[str, Any]) -> None:
        spec = ACTION_SPECS.get(str(record["combo"].currentData() or ""))
        if spec is None:
            return
        record["combo"].setToolTip(spec.description)
        record["counter"].setVisible(bool(spec.text1_label))
        record["counter"].setPlaceholderText(
            spec.text1_label or "not used by this action"
        )
        record["extra"].setVisible(bool(spec.text2_label))
        record["extra"].setPlaceholderText(
            spec.text2_label or "not used by this action"
        )
        record["value"].setVisible(bool(spec.value_label))
        record["value"].setToolTip(spec.value_label or "not used by this action")
        self._update_preview()

    def _remove_action_row(self, record: dict[str, Any], update: bool = True) -> None:
        if record not in self._action_rows:
            return
        self._action_rows.remove(record)
        self.actions_rows_layout.removeWidget(record["widget"])
        record["widget"].setParent(None)
        record["widget"].deleteLater()
        if update:
            self._update_preview()

    def _add_condition_row(self) -> None:
        row = QWidget()
        row.setMinimumHeight(34)
        row.setSizePolicy(QSizePolicy.Preferred, QSizePolicy.Fixed)
        layout = QHBoxLayout(row)
        layout.setContentsMargins(0, 0, 0, 0)
        combo = self._searchable_combo()
        for entry in self._current_conditions:
            self._add_combo_entry(combo, entry)
        args = QLineEdit()
        args.setMinimumWidth(60)
        args.setSizePolicy(QSizePolicy.Expanding, QSizePolicy.Fixed)
        remove = QPushButton("Remove")
        remove.setSizePolicy(QSizePolicy.Fixed, QSizePolicy.Fixed)
        layout.addWidget(combo, 2)
        layout.addWidget(args, 1)
        layout.addWidget(remove)
        record = {"widget": row, "combo": combo, "args": args}
        self._condition_rows.append(record)
        self.conditions_rows_layout.addWidget(row)
        combo.currentTextChanged.connect(self._on_condition_changed)
        combo.currentTextChanged.connect(self._update_preview)
        args.textChanged.connect(self._update_preview)
        remove.clicked.connect(
            lambda _checked=False, current=record: self._remove_condition(current)
        )
        self._on_condition_changed(combo)
        self._update_preview()

    def _on_condition_changed(self, *_args) -> None:
        for record in self._condition_rows:
            entry, _name = self._entry_for_combo(record["combo"], self._condition_by_name)
            if entry:
                record["combo"].setToolTip(entry.get("description", ""))
                parameters = entry.get("parameters", "").strip()
                sample = entry.get("sample", "").strip()
                hints = []
                if parameters and parameters.lower() != "none":
                    hints.append("parameters: %s" % parameters)
                if sample:
                    hints.append("example: %s" % sample)
                record["args"].setPlaceholderText(" — ".join(hints) or "no arguments")
            else:
                record["args"].setPlaceholderText("choose a condition first")

    def _remove_condition(self, record: dict[str, Any], update: bool = True) -> None:
        if record not in self._condition_rows:
            return
        self._condition_rows.remove(record)
        self.conditions_rows_layout.removeWidget(record["widget"])
        record["widget"].setParent(None)
        record["widget"].deleteLater()
        if update:
            self._update_preview()

    # -- preview / validation -------------------------------------------
    def _condition_summaries(self) -> tuple[list[str], list[str]]:
        lines = []
        problems = []
        for index, record in enumerate(self._condition_rows, 1):
            entry, name = self._entry_for_combo(
                record["combo"], self._condition_by_name
            )
            if not entry:
                problems.append("condition %d has no selected entry" % index)
                lines.append("%d. (unselected condition)" % index)
                continue
            args = record["args"].text().strip()
            text = "%d. %s [%s]" % (index, entry.get("label", name), name)
            if args:
                text += " — %s" % args
            lines.append(text)
        return lines, problems

    def _selected_base_event(self) -> tuple[dict[str, Any] | None, str | None]:
        return self._entry_for_combo(self.base_event_combo, self._event_by_name)

    def _collect_conditions(self) -> list[dict[str, str]]:
        conditions: list[dict[str, str]] = []
        for record in self._condition_rows:
            entry, condition_name = self._entry_for_combo(
                record["combo"], self._condition_by_name
            )
            if entry:
                conditions.append(
                    {
                        "condition": condition_name,
                        "arguments": record["args"].text().strip(),
                    }
                )
        return conditions

    def _selected_condition_names(self) -> list[str]:
        names: list[str] = []
        for record in self._condition_rows:
            entry, name = self._entry_for_combo(
                record["combo"], self._condition_by_name
            )
            if entry:
                names.append(name)
        return names

    def _available_condition_tokens(self) -> set[str]:
        if self._is_native() and self._trigger_source() == "native_hook":
            entry = self._hook_entry()
            context = entry[2].lower() if entry else "global"
            return available_tokens_for_context(context)
        if self._is_native():
            return available_tokens_for_context(self._context_key())
        base, _name = self._selected_base_event()
        return available_tokens_for_exports((base or {}).get("exports", []))

    def _condition_context_problems(self) -> list[str]:
        problems: list[str] = []
        available = self._available_condition_tokens()
        for index, record in enumerate(self._condition_rows, 1):
            entry, name = self._entry_for_combo(
                record["combo"], self._condition_by_name
            )
            if not entry:
                continue
            missing = missing_requirement(
                str(entry.get("requirements", "")), available
            )
            if missing is None:
                continue
            problems.append(
                "condition %d (%s) needs %s, which this event context "
                "does not provide" % (index, name, missing)
            )
        return problems

    def _condition_mode(self) -> str:
        return str(self.condition_mode_combo.currentData() or "all")

    def _condition_mode_label(self) -> str:
        return (
            "at least one must be true"
            if self._condition_mode() == "any"
            else "all must be true"
        )

    def _action_from_record(self, record: dict[str, Any]) -> dict[str, Any]:
        return {
            "action": str(record["combo"].currentData() or "set_event_counter"),
            "counter": record["counter"].text().strip(),
            "extra": record["extra"].text().strip(),
            "value": int(record["value"].value()),
        }

    def _collect_actions(self) -> list[dict[str, Any]]:
        actions: list[dict[str, Any]] = []
        for record in self._action_rows:
            action = self._action_from_record(record)
            if not validate_action(action):
                actions.append(action)
        return actions

    def _action_summaries(self) -> tuple[list[str], list[str]]:
        lines: list[str] = []
        problems: list[str] = []
        for index, record in enumerate(self._action_rows, 1):
            action = self._action_from_record(record)
            problem = validate_action(action)
            if problem:
                problems.append("action %d %s" % (index, problem))
                lines.append("%d. (incomplete action)" % index)
                continue
            lines.append("%d. %s" % (index, action_summary(action)))
        return lines, problems

    def _action_cpp(self, record: dict[str, Any]) -> str:
        return "\n".join(action_cpp(self._action_from_record(record)))

    def _action_kinds(self) -> set[str]:
        return {
            str(record["combo"].currentData() or "set_event_counter")
            for record in self._action_rows
        }

    def _action_includes(self) -> list[str]:
        includes: list[str] = []
        for record in self._action_rows:
            action = self._action_from_record(record)
            if validate_action(action):
                continue
            for include in action_includes(action):
                line = '#include "%s"' % include
                if line not in includes:
                    includes.append(line)
        return includes

    def _action_context_problems(self) -> list[str]:
        available = self._available_condition_tokens()
        problems: list[str] = []
        for index, record in enumerate(self._action_rows, 1):
            action = self._action_from_record(record)
            if validate_action(action):
                continue
            missing = sorted(action_requirements(action) - available)
            if missing:
                problems.append(
                    "action %d (%s) needs %s, which this event context "
                    "does not provide"
                    % (index, action.get("action", ""), ", ".join(missing))
                )
        return problems

    def _counter_condition_warnings(self) -> list[str]:
        selected = set(self._selected_condition_names())
        kinds = self._action_kinds()
        warnings: list[str] = []
        if (
            kinds & {"set_event_counter", "increment_event_counter"}
            and "I_CompareCounter" in selected
        ):
            warnings.append(
                "Note: I_CompareCounter reads a script counter, not the event "
                "counters written by the actions; use I_EventCounter / EventCounter."
            )
        if (
            kinds & {"set_script_counter", "increment_script_counter"}
            and selected & {"EventCounter", "I_EventCounter"}
        ):
            warnings.append(
                "Note: EventCounter / I_EventCounter read event counters, not the "
                "script counters written by the actions; use I_CompareCounter."
            )
        return warnings

    def _actions_code_lines(self, indent: str = "") -> list[str]:
        lines: list[str] = []
        for record in self._action_rows:
            action = self._action_from_record(record)
            if validate_action(action):
                continue
            lines += [indent + line for line in action_cpp(action)]
        return lines

    def _event_class_name(self, name: str) -> str:
        if not name or not _NAME_RE.match(name):
            return "ET_UNNAMED_EVENT"
        stem = re.sub(r"(?<=[a-z0-9])(?=[A-Z])", "_", name)
        stem = re.sub(r"(?<=[A-Z])(?=[A-Z][a-z])", "_", stem)
        return "ET_" + stem.upper()

    def _event_function_stem(self, name: str) -> str:
        return name if name and _NAME_RE.match(name) else "UnnamedEvent"

    def _preview_context(self) -> str:
        if self._is_native() and self._trigger_source() == "native_hook":
            entry = self._hook_entry()
            return entry[2].lower() if entry else "global"
        return self._context_key()

    def _scope_parameter(self, context: str) -> str:
        return _CONTEXT_BASES.get(context, _CONTEXT_BASES["global"])[1]

    def _scope_argument(self, context: str) -> str:
        parameter = self._scope_parameter(context)
        return parameter.split()[-1] if parameter else ""

    def _condition_code_comments(self) -> list[str]:
        lines: list[str] = []
        for record in self._condition_rows:
            entry, name = self._entry_for_combo(
                record["combo"], self._condition_by_name
            )
            if not entry:
                continue
            args = record["args"].text().strip()
            lines.append("//   %s%s" % (name, (": " + args) if args else ""))
        return lines or ["//   (none)"]

    def _generated_cpp_preview(self) -> str:
        """A draft C++ skeleton matching the engine's event-definition pattern."""
        name = self.name_edit.text().strip()
        class_name = self._event_class_name(name)
        function_stem = self._event_function_stem(name)
        identifier = name if name and _NAME_RE.match(name) else "(unnamed event)"
        native = self._is_native()
        source = self._trigger_source()
        context = self._preview_context()
        base_class, ctor_arg, ctor_init, exports = _CONTEXT_BASES.get(
            context, _CONTEXT_BASES["global"]
        )
        base_entry, base_name = self._selected_base_event()
        conditions_apply = self._conditions_apply()
        once = bool(self.fire_combo.currentData())
        action_lines, _action_problems = self._action_summaries()
        has_actions = bool(self._action_rows)

        lines = [
            "// DRAFT generated C++ preview — not compiled by the engine yet.",
            "// Event: %s" % identifier,
        ]
        if has_actions:
            lines.append("// Actions when this event fires:")
            lines += ["//   " + line for line in action_lines]
            lines += ["// Requires: " + include for include in self._action_includes()]
            lines += [
                "// WARNING: " + warning
                for warning in self._counter_condition_warnings()
            ]
        if native:
            lines.append("// Event type: brand-new native event")
            lines.append(
                "// Trigger source: %s"
                % _TRIGGER_SOURCE_LABELS.get(source, source)
            )
            if source == "native_hook" and self._hook_entry():
                hook = self._hook_entry()
                lines.append("// Hook template: %s" % hook[1])
        else:
            lines.append("// Event type: derived from an existing engine event")
            lines.append("// Base event: %s" % (base_name or "(not selected)"))
        if native and source in ("state", "both", "native_hook"):
            lines.append("// Evaluation scope: %s" % context.capitalize())
        elif native:
            lines.append("// Event context: %s" % context.capitalize())
        if conditions_apply:
            lines.append("// Conditions (%s):" % self._condition_mode_label())
            lines += self._condition_code_comments()
            lines.append(
                "// Automatic firing: %s"
                % ("first match only" if once else "every match")
            )
        else:
            lines.append("// Conditions: none (scripts emit this event explicitly)")
        if native and source == "both":
            lines.append(
                "// The once policy applies only to the automatic state path."
            )
        lines.append("")

        if not native:
            lines += [
                "// Derived event preview: no native event class is generated here.",
                "// Use Mod output to write a campaign monitor/plugin that reacts to",
                "// base event '%s' and evaluates the conditions above." % (base_name or "?"),
            ]
            action_code = self._actions_code_lines()
            if action_code:
                lines.append("// When it fires, run:")
                lines += ["//   " + code for code in action_code]
            return "\n".join(lines)

        lines += [
            "class %s : public %s {" % (class_name, base_class),
            "public:",
        ]
        if ctor_arg:
            lines += [
                "    explicit %s(%s)" % (class_name, ctor_arg),
                "        : %s {}" % ctor_init,
                "private:",
            ]
        else:
            lines += ["    %s() = default;" % class_name, "private:"]
        lines += [
            "    DECLARE_TRIGGER_DATA",
            "};",
            "",
            "DEFINE_EVENT_DOCUMENTATION_DEMON(%s," % class_name,
            '                                 /*Identifier*/ "%s",' % identifier,
            '                                 /*Event*/ "Generated native event",',
            '                                 /*Exports*/ "%s",' % exports,
            '                                 /*Author*/ "Generated")',
            "",
            'DEFINE_TRIGGER_DATA(%s, "%s")' % (class_name, identifier),
            "",
        ]

        if source in ("script", "both"):
            lines.append(
                "// Script-fired path (C++ preview only; use Mod output for a "
                "campaign-script/plugin file):"
            )
            if ctor_arg:
                lines += [
                    "void fire_%s(%s) {" % (function_stem, ctor_arg),
                    "    EVENT_TRIGGER::process_triggers(%s(%s));"
                    % (class_name, self._scope_argument(context)),
                ]
                lines += self._actions_code_lines("    ")
                lines += [
                    "}",
                ]
            else:
                lines += [
                    "void fire_%s() {" % function_stem,
                    "    EVENT_TRIGGER::process_triggers(%s());" % class_name,
                ]
                lines += self._actions_code_lines("    ")
                lines += [
                    "}",
                ]
            lines.append("")

        if source in ("state", "both"):
            parameter = self._scope_parameter(context)
            argument = self._scope_argument(context)
            lines += [
                "// State-evaluated path (C++ preview only; use Mod output for a "
                "campaign-script/plugin file):",
                "void evaluate_%s(%s) {" % (function_stem, parameter),
                "    if (/* generated condition checks above */) {",
                "        EVENT_TRIGGER::process_triggers(%s(%s));"
                % (class_name, argument),
            ]
            lines += self._actions_code_lines("        ")
            lines += [
                "    }",
                "}",
                "",
            ]

        if source == "native_hook" and self._hook_entry():
            hook = self._hook_entry()
            expression = _HOOK_FIRE_EXPRESSIONS.get(hook[0], "/* context */")
            lines += [
                "// Native hook template: %s" % hook[1],
                "// Insert at: %s" % hook[3],
            ]
            action_code = self._actions_code_lines()
            if action_code:
                lines += [
                    "{",
                    "    EVENT_TRIGGER::process_triggers(%s(%s));" % (class_name, expression),
                ]
                lines += self._actions_code_lines("    ")
                lines.append("}")
            else:
                lines.append(
                    "EVENT_TRIGGER::process_triggers(%s(%s));"
                    % (class_name, expression)
                )

        return "\n".join(lines)

    def _generated_cpp_file(self) -> str:
        """Complete C++ file text, including the headers needed by the skeleton."""
        headers = ["triggers.h"]
        context_headers = {
            "faction": "faction.h",
            "settlement": "settlement.h",
            "character": "character_record.h",
        }
        context_header = context_headers.get(self._preview_context())
        if context_header:
            headers.append(context_header)
        for include in self._action_includes():
            header = include.split('"')[1]
            if header not in headers:
                headers.append(header)
        lines = [
            "// Generated by M2TW Build Manager — Modding (beta).",
            "// Event: %s" % (self.name_edit.text().strip() or "(unnamed event)"),
            "// Port: %s" % self.current_port_key(),
            "// Generated C++ still needs project/hook integration before it affects the game.",
            "",
        ]
        lines += ['#include "%s"' % header for header in headers]
        lines += ["", self._generated_cpp_preview(), ""]
        return "\n".join(lines)

    def _generate_cpp_file(self) -> None:
        if not self._is_native():
            QMessageBox.information(
                self,
                "Native events only",
                "Derived events are data-defined drafts; C++ file export is available for brand-new native events.",
            )
            return
        if not self.save_button.isEnabled():
            QMessageBox.warning(
                self,
                "Draft is incomplete",
                "Complete the event name, hook/source selection, conditions and actions before generating a C++ file.",
            )
            return
        name = self.name_edit.text().strip()
        path, _filter = QFileDialog.getSaveFileName(
            self,
            "Generate C++ file",
            name + ".generated.cpp",
            "C++ files (*.cpp);;All files (*)",
        )
        if not path:
            return
        try:
            Path(path).write_text(self._generated_cpp_file(), encoding="utf-8")
        except OSError as exc:
            QMessageBox.warning(self, "Could not write C++ file", str(exc))
            return
        self.status_label.setText(
            "Wrote generated C++ to %s (still needs project/hook integration)." % path
        )

    def _source_patch_payload(self) -> dict[str, Any] | None:
        if not self._is_native():
            QMessageBox.information(
                self,
                "Native events only",
                "Only brand-new native events can be inserted into an engine branch.",
            )
            return None
        if self._trigger_source() != "native_hook":
            QMessageBox.information(
                self,
                "Native hook events only",
                "Inserting code into engine files currently supports events that use "
                "a generated native hook. Choose that trigger source first.",
            )
            return None
        name = self.name_edit.text().strip()
        hook_entry = self._hook_entry()
        _condition_lines, condition_problems = (
            self._condition_summaries() if self._conditions_apply() else ([], [])
        )
        _action_lines, action_problems = self._action_summaries()
        action_context_problems = self._action_context_problems()
        if (
            not name
            or not _NAME_RE.match(name)
            or not hook_entry
            or condition_problems
            or action_problems
        ):
            QMessageBox.warning(
                self,
                "Draft is incomplete",
                "Complete the event name, hook, conditions and actions before inserting "
                "the event into a branch.",
            )
            return None
        if action_context_problems:
            QMessageBox.warning(
                self,
                "Action needs a different event context",
                "These actions cannot run with this event's context:\n\n%s\n\n"
                "Choose actions that match the event context, or use a hook "
                "that provides the needed context."
                % "\n".join(action_context_problems),
            )
            return None
        if name in self._event_by_name:
            QMessageBox.warning(
                self,
                "Name already used",
                "That name is already an engine event. Choose a new name for the new event.",
            )
            return None
        return {
            "kind": "native",
            "name": name,
            "port": self.current_port_key(),
            "trigger_source": "native_hook",
            "hook_template": hook_entry[0],
            "context": hook_entry[2].lower(),
            "conditions": self._collect_conditions()
            if self._conditions_apply()
            else [],
            "condition_mode": self._condition_mode(),
            "once": bool(self.fire_combo.currentData()),
            "actions": self._collect_actions(),
        }

    def _insert_into_branch(self) -> None:
        if self._branch_insert_thread is not None:
            return
        payload = self._source_patch_payload()
        if payload is None:
            return
        selection = self.branch_combo.currentData()
        if not isinstance(selection, tuple) or len(selection) != 2:
            QMessageBox.warning(
                self,
                "Choose a branch",
                "Choose the branch to modify first. If the list is empty, press "
                "Refresh branches (or create a local branch in the Branches tab).",
            )
            return
        kind, branch = selection
        tab = self._branches_tab()
        branch_repo = tab.branch_repo_path() if tab is not None else ""
        if not branch_repo:
            QMessageBox.warning(
                self,
                "Branch repository unavailable",
                "No local branch repository path is known. Refresh branches in the "
                "Branches tab first.",
            )
            return
        remote_only = kind == "remote"
        source_url = tab.branch_source_url() if tab is not None else ""
        if not source_url:
            build_tab = getattr(self.win, "build_tab", None)
            source_url = build_tab.repo_value() if build_tab is not None else ""
        repo_path = Path(branch_repo)
        repo_missing = not repo_path.is_dir()
        ports = self._insertion_ports()
        if len(ports) > 1:
            missing_conditions = self._conditions_missing_from_ports(ports)
            if missing_conditions:
                QMessageBox.warning(
                    self,
                    "Condition unavailable in both games",
                    "The following selected conditions are not available in every "
                    "chosen game:\n\n%s\n\nChoose conditions common to REX and M2EX, "
                    "or insert into one game only."
                    % "\n".join(missing_conditions),
                )
                return
        target_games = (
            "both games (REX and M2EX)"
            if len(ports) > 1
            else "the selected game"
        )
        if remote_only:
            outcome = (
                "create a local copy of remote branch %s and commit the generated "
                "event to it" % branch
            )
        else:
            outcome = "modify and commit the generated event to local branch %s" % branch
        if repo_missing:
            outcome += (
                " (the local branch repository %s will be created first)" % branch_repo
            )
        answer = QMessageBox.question(
            self,
            "Insert generated event into branch",
            "This will %s for %s in:\n\n%s\n\n"
            "The event class, trigger registration, hook call, conditions, actions "
            "and event-export table entry will be inserted and committed. Nothing "
            "will be pushed or compiled.\n\nContinue?"
            % (outcome, target_games, branch_repo),
            QMessageBox.Yes | QMessageBox.No,
            QMessageBox.No,
        )
        if answer != QMessageBox.Yes:
            return
        self._branch_insert_event = str(payload.get("name", "event"))
        thread = _BranchInsertThread(
            payload,
            repo_path,
            branch,
            remote_only,
            source_url,
            ports,
            self,
        )
        thread.succeeded.connect(self._on_branch_insert_succeeded)
        thread.failed.connect(self._on_branch_insert_failed)
        thread.finished.connect(self._on_branch_insert_finished)
        self._branch_insert_thread = thread
        self._set_branch_insert_busy(True)
        self.branch_note_label.setText(
            "Inserting %s into %s%s…"
            % (
                self._branch_insert_event,
                branch,
                " (both games)" if len(ports) > 1 else "",
            )
        )
        self.status_label.setText(
            "Inserting %s into branch %s%s…"
            % (
                self._branch_insert_event,
                branch,
                " (fetching remote branch; this may take a moment)"
                if remote_only
                else "",
            )
        )
        thread.start()

    def _set_branch_insert_busy(self, busy: bool) -> None:
        self.apply_source_button.setEnabled(not busy)
        self.branch_combo.setEnabled(not busy)
        self.branch_refresh_button.setEnabled(not busy)
        self.both_games_checkbox.setEnabled(not busy)

    def _on_branch_insert_succeeded(self, result) -> None:
        self._set_branch_insert_busy(False)
        self._on_branch_changed()
        files = "\n".join(str(path) for path in result.files)
        port_note = (
            " in both games (REX + M2EX)"
            if len(result.ports) > 1
            else ""
        )
        self.status_label.setText(
            "Committed %s to branch %s (%s)."
            % (self._branch_insert_event, result.branch, result.commit[:10])
        )
        QMessageBox.information(
            self,
            "Generated event committed",
            "Committed %s to branch %s as %s%s%s.\n\n%s\n\n"
            "Build this branch from the Build tab to compile it. Use the Branches "
            "tab to push it when ready."
            % (
                self._branch_insert_event,
                result.branch,
                result.commit[:10],
                " (created from the remote branch)" if result.created_local else "",
                port_note,
                files,
            ),
        )
        if result.created_local and not getattr(self.win, "testing", False):
            tab = self._branches_tab()
            if tab is not None:
                tab.refresh_branches()

    def _on_branch_insert_failed(self, message: str) -> None:
        self._set_branch_insert_busy(False)
        self._on_branch_changed()
        self.status_label.setText("Could not insert event into branch.")
        QMessageBox.warning(self, "Could not insert event into branch", message)

    def _on_branch_insert_finished(self) -> None:
        thread = self._branch_insert_thread
        if thread is not None:
            self._branch_insert_thread = None
            thread.deleteLater()
        self._set_branch_insert_busy(False)

    def _update_preview(self, *_args) -> None:
        if self._updating:
            return
        name = self.name_edit.text().strip()
        native = self._is_native()
        source = self._trigger_source()
        base_entry, base_name = self._selected_base_event()
        conditions_apply = self._conditions_apply()
        condition_lines, condition_problems = (
            self._condition_summaries() if conditions_apply else ([], [])
        )
        once = bool(self.fire_combo.currentData())
        action_lines, action_problems = self._action_summaries()
        counter_warnings = self._counter_condition_warnings()
        context_warnings = (
            self._condition_context_problems()
            + self._action_context_problems()
        )
        hook_entry = self._hook_entry() if native and source == "native_hook" else None

        problems = list(condition_problems) if conditions_apply else []
        if not name:
            problems.append("the event needs a name")
        elif not _NAME_RE.match(name):
            problems.append("the name must be letters, digits, and underscores, and not start with a digit")
        elif name in self._event_by_name:
            problems.append("that name is already an existing engine event")
        if native:
            if source == "native_hook" and not hook_entry:
                problems.append("choose a known-safe hook template")
        else:
            if not base_entry:
                problems.append("choose a base event")
        problems += action_problems

        if conditions_apply:
            if len(self._condition_rows) == 0:
                conditions_text = "No conditions (it fires whenever the trigger runs)."
            else:
                conditions_text = "\n".join(condition_lines)
        else:
            conditions_text = ""

        if native:
            lines = [
                "Draft native event: %s" % (name or "(not named yet)"),
                "Event type: Brand-new native event",
                "Trigger source: %s" % _TRIGGER_SOURCE_LABELS.get(source, source),
            ]
            if source in ("script", "both"):
                lines.append(
                    "Script path: script-fired carrier %s "
                    "(scripts call inc_event_counter %s 1)"
                    % (name or "<EventName>", name or "<EventName>")
                )
            if source in ("state", "both"):
                lines += [
                    "State path: generated turn-start monitor",
                    "Evaluation scope: %s" % self.context_combo.currentText(),
                ]
            if source == "native_hook" and hook_entry:
                lines += [
                    "Hook template: %s" % hook_entry[1],
                    hook_entry[3],
                    "Event context: %s" % hook_entry[2],
                ]
            if conditions_apply:
                lines += [
                    "Conditions (%s):" % self._condition_mode_label(),
                    conditions_text,
                    "Automatic firing: %s"
                    % (
                        "only the first time the conditions match"
                        if once
                        else "every time the conditions match"
                    ),
                ]
            else:
                lines.append(
                    "Automatic conditions: none; scripts emit this event explicitly."
                )
            if source == "both":
                lines.append(
                    "The once policy applies only to the automatic (state) path."
                )
            if self._action_rows:
                lines.append("Actions when this event fires:")
                lines += ["  " + line for line in action_lines]
            else:
                lines.append("Actions when this event fires: none")
            lines += counter_warnings
            lines += ["Context warning: " + warning for warning in context_warnings]
            lines += [
                "",
                "Native-hook events can be committed to a local branch with "
                "Insert into branch; pushing and compilation remain separate.",
                "Use Mod output for campaign-script or plugin files; no C++ "
                "files, branch, or build are created by this save.",
            ]
        else:
            if len(self._condition_rows) == 0:
                derived_conditions_text = "No conditions (it fires on every base event)."
            else:
                derived_conditions_text = "\n".join(condition_lines)
            lines = [
                "Draft event: %s" % (name or "(not named yet)"),
                "Event type: Derived from an existing engine event",
                "Starts from: %s [%s]"
                % (
                    (base_entry or {}).get("label", "(not selected)"),
                    base_name or "?",
                ),
                "Conditions (%s):" % self._condition_mode_label(),
                derived_conditions_text,
                "Fires: %s"
                % (
                    "only the first time the conditions match"
                    if once
                    else "every time the conditions match"
                ),
            ]
            if base_entry and base_entry.get("exports"):
                lines.append("Base event context: %s" % ", ".join(base_entry["exports"]))
            if self._action_rows:
                lines.append("Actions when this event fires:")
                lines += ["  " + line for line in action_lines]
            else:
                lines.append("Actions when this event fires: none")
            lines += counter_warnings
            lines += ["Context warning: " + warning for warning in context_warnings]
            lines += [
                "",
                "Engine C++ integration is not generated for derived events.",
                "Use Mod output to write a campaign-script monitor or plugin that "
                "reacts to the base event.",
            ]
        if problems:
            lines += ["", "To fix: " + "; ".join(problems)]
        if context_warnings:
            self.context_warning_label.setText(
                "Context warnings:\n" + "\n".join(context_warnings)
            )
            self.context_warning_label.show()
        else:
            self.context_warning_label.setText("")
            self.context_warning_label.hide()
        if self.cpp_checkbox.isChecked():
            self.preview_label.setText("Generated C++ preview (draft)")
            self.preview.setPlainText(self._generated_cpp_preview())
        else:
            self.preview_label.setText("Draft preview (plain language)")
            self.preview.setPlainText("\n".join(lines))
        self.save_button.setEnabled(not problems)
        self.copy_button.setEnabled(bool(name or base_entry or native))
        if name and name in self._event_by_name:
            self.status_label.setText(
                "That name already exists; pick a new name for the new event."
            )
        elif problems:
            self.status_label.setText("Complete the highlighted requirements before saving.")
        else:
            self.status_label.setText("Draft is complete. Saving writes a JSON draft, not a game file.")

    def _copy_preview(self) -> None:
        from PyQt5.QtWidgets import QApplication

        QApplication.clipboard().setText(self.preview.toPlainText())
        self.status_label.setText("Preview copied to the clipboard.")

    def _output_draft(self) -> dict[str, Any] | None:
        name = self.name_edit.text().strip()
        native = self._is_native()
        source = self._trigger_source()
        base_entry, base_name = self._selected_base_event()
        conditions_apply = self._conditions_apply()
        _condition_lines, condition_problems = (
            self._condition_summaries() if conditions_apply else ([], [])
        )
        _action_lines, action_problems = self._action_summaries()
        hook_entry = self._hook_entry() if native and source == "native_hook" else None
        incomplete = (
            not name
            or not _NAME_RE.match(name)
            or (not native and not base_entry)
            or (native and source == "native_hook" and not hook_entry)
            or (conditions_apply and condition_problems)
            or action_problems
        )
        if incomplete:
            QMessageBox.warning(
                self,
                "Draft is incomplete",
                "Name the event, choose the required event/trigger source, and "
                "select valid conditions and actions before writing mod files.",
            )
            return None
        if name in self._event_by_name:
            QMessageBox.warning(
                self,
                "Name already used",
                "That name is already an engine event. Choose a new name for the new event.",
            )
            return None
        conditions = self._collect_conditions() if conditions_apply else []
        payload: dict[str, Any] = {
            "port": self.current_port_key(),
            "kind": "native" if native else "derived",
            "name": name,
            "conditions": conditions,
            "condition_mode": self._condition_mode(),
            "once": bool(self.fire_combo.currentData()) if conditions_apply else False,
            "actions": self._collect_actions(),
        }
        if native:
            payload["trigger_source"] = source
            payload["trigger_sources"] = {
                "script": ["script"],
                "state": ["state"],
                "both": ["script", "state"],
                "native_hook": ["native_hook"],
            }.get(source, ["script"])
            payload["context"] = (
                hook_entry[2].lower()
                if source == "native_hook" and hook_entry
                else self._context_key()
            )
            if source == "native_hook" and hook_entry:
                payload["hook_template"] = hook_entry[0]
                payload["hook_label"] = hook_entry[1]
        else:
            payload["base_event"] = base_name
        return payload

    def _deploy_mod_files(self) -> None:
        payload = self._output_draft()
        if payload is None:
            return
        output_format = str(self.output_format_combo.currentData() or "campaign")
        campaign = self.campaign_name_edit.text().strip() or "imperial_campaign"
        if output_format == "campaign" and not _NAME_RE.match(campaign):
            QMessageBox.warning(
                self,
                "Invalid campaign folder",
                "The campaign folder name needs letters, digits and underscores.",
            )
            return
        mod_root = QFileDialog.getExistingDirectory(
            self,
            "Choose the mod folder to write into",
            getattr(self, "_last_mod_dir", ""),
        )
        if not mod_root:
            return
        self._last_mod_dir = mod_root
        answer = QMessageBox.question(
            self,
            "Write generated mod files",
            "Write the generated %s output for %s into:\n\n%s\n\n"
            "Existing files are backed up under .m2tw-build-manager/backups "
            "before they are changed.\n\nContinue?"
            % (output_format, payload.get("name", "event"), mod_root),
            QMessageBox.Yes | QMessageBox.No,
            QMessageBox.No,
        )
        if answer != QMessageBox.Yes:
            return
        requirements = {
            name: str(entry.get("requirements", ""))
            for name, entry in self._condition_by_name.items()
        }
        try:
            result = deploy_event(
                payload,
                Path(mod_root),
                output_format,
                campaign_name=campaign,
                condition_requirements=requirements,
                available_tokens=self._available_condition_tokens(),
            )
        except Exception as exc:
            QMessageBox.warning(self, "Could not write mod files", str(exc))
            return
        files = "\n".join(str(path) for path in result.files)
        warning_text = (
            "\n\nWarnings:\n" + "\n".join(result.warnings)
            if result.warnings
            else ""
        )
        self.status_label.setText(
            "Wrote generated %s files for %s (%d files)."
            % (output_format, payload.get("name", "event"), len(result.files))
        )
        QMessageBox.information(
            self,
            "Generated mod files written",
            "Wrote:\n\n%s%s" % (files, warning_text),
        )

    def _save_draft(self) -> None:
        name = self.name_edit.text().strip()
        native = self._is_native()
        source = self._trigger_source()
        base_entry, base_name = self._selected_base_event()
        conditions_apply = self._conditions_apply()
        _condition_lines, condition_problems = (
            self._condition_summaries() if conditions_apply else ([], [])
        )
        _action_lines, action_problems = self._action_summaries()
        hook_entry = self._hook_entry() if native and source == "native_hook" else None
        incomplete = (
            not name
            or not _NAME_RE.match(name)
            or (not native and not base_entry)
            or (native and source == "native_hook" and not hook_entry)
            or (conditions_apply and condition_problems)
            or action_problems
        )
        if incomplete:
            QMessageBox.warning(
                self,
                "Draft is incomplete",
                "Name the event, choose the required event/trigger source, and select a valid condition for each condition row.",
            )
            return
        if name in self._event_by_name:
            QMessageBox.warning(
                self,
                "Name already used",
                "That name is already an engine event. Choose a new name for the new event.",
            )
            return
        conditions = self._collect_conditions() if conditions_apply else []
        actions = self._collect_actions()
        if native:
            trigger_sources = {
                "script": ["script"],
                "state": ["state"],
                "both": ["script", "state"],
                "native_hook": ["native_hook"],
            }.get(source, ["script"])
            context = (
                hook_entry[2].lower()
                if source == "native_hook" and hook_entry
                else self._context_key()
            )
            payload = {
                "format": "m2tw-native-event-draft/1",
                "port": self.current_port_key(),
                "kind": "native",
                "name": name,
                "trigger_source": source,
                "trigger_sources": trigger_sources,
                "context": context,
                "conditions": conditions,
                "condition_mode": self._condition_mode(),
                "once": bool(self.fire_combo.currentData())
                if conditions_apply
                else False,
                "actions": actions,
                "note": "Draft for the Modding tab; use Insert into branch or Mod output to deploy.",
            }
            if source == "native_hook" and hook_entry:
                payload["hook_template"] = hook_entry[0]
                payload["hook_label"] = hook_entry[1]
            dialog_title = "Save native-event draft"
        else:
            payload = {
                "format": "m2tw-derived-event-draft/1",
                "port": self.current_port_key(),
                "kind": "derived",
                "name": name,
                "base_event": base_name,
                "conditions": conditions,
                "condition_mode": self._condition_mode(),
                "once": bool(self.fire_combo.currentData()),
                "actions": actions,
                "note": "Draft for the Modding tab; use Mod output to deploy.",
            }
            dialog_title = "Save derived-event draft"
        path, _filter = QFileDialog.getSaveFileName(
            self,
            dialog_title,
            name + ".json",
            "JSON files (*.json);;All files (*)",
        )
        if not path:
            return
        try:
            Path(path).write_text(
                json.dumps(payload, indent=2, ensure_ascii=False) + "\n",
                encoding="utf-8",
            )
        except OSError as exc:
            QMessageBox.warning(self, "Could not save", str(exc))
            return
        self.status_label.setText("Saved draft to %s (not loaded by the engine yet)." % path)

    # -- helpers ---------------------------------------------------------
    def current_port_key(self) -> str:
        return str(self.port_combo.currentData() or "")

    def _show_error(self, text: str) -> None:
        self.error_label.setText(text)
        self.error_label.show()

    def _clear_error(self) -> None:
        self.error_label.clear()
        self.error_label.hide()
