"""Safe mod-side deployment of generated events.

Campaign-script output is written to a per-event include file and activated by
a managed ``include_script`` marker block in the campaign script.  Plugin
output is written as a generated module and activated by a managed ``require``
block in the Squirrel entry or EOP-Lua entry.  Existing files are backed up
under ``<mod>/.m2tw-build-manager/backups`` before modification.
"""

from __future__ import annotations

import os
import re
import shutil
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from .script_output import (
    campaign_script_block,
    plugin_module,
    snake_case,
)


class ModDeployError(ValueError):
    """Raised when a deployment target is unsafe or unusable."""


@dataclass
class DeployResult:
    files: list[Path] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)


def _event_name(draft: dict[str, Any]) -> str:
    name = str(draft.get("name", "")).strip()
    if not name or not re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", name):
        raise ModDeployError("the event needs a valid C++-friendly name")
    return name


def _newline(text: str) -> str:
    return "\r\n" if "\r\n" in text else "\n"


def _read(path: Path) -> str:
    with path.open("r", encoding="utf-8", errors="surrogateescape", newline="") as f:
        return f.read()


def _atomic_write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temp = path.with_name(path.name + ".m2tw-tmp-%d" % os.getpid())
    with temp.open("w", encoding="utf-8", errors="surrogateescape", newline="") as f:
        f.write(text)
    os.replace(temp, path)


def _backup(mod_root: Path, path: Path) -> None:
    if not path.is_file():
        return
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    rel = path.resolve().relative_to(mod_root.resolve())
    target = mod_root / ".m2tw-build-manager" / "backups" / stamp / rel
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(path, target)


def _write(mod_root: Path, path: Path, text: str) -> None:
    resolved_root = mod_root.resolve()
    resolved = path.resolve()
    try:
        resolved.relative_to(resolved_root)
    except ValueError:
        raise ModDeployError("refusing to write outside the selected mod folder")
    _backup(mod_root, path)
    _atomic_write(path, text)


def _marker_block(comment: str, name: str, line: str) -> list[str]:
    return [
        "%s >>> m2tw-build-manager: event %s >>>" % (comment, name),
        line,
        "%s <<< m2tw-build-manager: event %s <<<" % (comment, name),
    ]


def _insert_before_line(text: str, marker: str, block_lines: list[str]) -> str:
    newline = _newline(text)
    block = newline.join(block_lines) + newline
    lines = text.splitlines(keepends=True)
    # Put campaign includes before the final wait_monitors if present, then
    # before a closing script terminator; otherwise append.
    for wanted in ("wait_monitors", "end_campaign_script", "end_script"):
        for index in range(len(lines) - 1, -1, -1):
            if lines[index].strip() == wanted:
                return "".join(lines[:index]) + block + "".join(lines[index:])
    if text and not text.endswith(("\n", "\r")):
        text += newline
    if text and not text.endswith(newline):
        text += newline
    return text + block


def _replace_marker_block(text: str, begin: str, end: str, block: str) -> str | None:
    pattern = re.compile(
        re.escape(begin) + r".*?" + re.escape(end) + r"\r?\n?",
        re.DOTALL,
    )
    match = pattern.search(text)
    if not match:
        return None
    return text[: match.start()] + block + text[match.end() :]


def _append_require(text: str, name: str, line: str, comment: str) -> str:
    begin = "%s >>> m2tw-build-manager: event %s >>>" % (comment, name)
    end = "%s <<< m2tw-build-manager: event %s <<<" % (comment, name)
    block = _newline(text).join([begin, line, end]) + _newline(text)
    replaced = _replace_marker_block(text, begin, end, block)
    if replaced is not None:
        return replaced
    if text and not text.endswith(("\n", "\r")):
        text += _newline(text)
    if text and not text.endswith(_newline(text)):
        text += _newline(text)
    return text + block


def _campaign_script_path(mod_root: Path, campaign: str) -> Path:
    return (
        mod_root
        / "data"
        / "world"
        / "maps"
        / "campaign"
        / campaign
        / "campaign_script.txt"
    )


def deploy_campaign_script(
    draft: dict[str, Any],
    mod_root: Path,
    campaign_name: str,
    *,
    condition_requirements: dict[str, str] | None = None,
    available_tokens: set[str] | None = None,
) -> DeployResult:
    name = _event_name(draft)
    slug = snake_case(name)
    root = Path(mod_root)
    campaign = (campaign_name or "imperial_campaign").strip()
    script_path = _campaign_script_path(root, campaign)
    if not script_path.is_file():
        raise ModDeployError(
            "campaign script not found: %s. Choose the mod folder and campaign "
            "that already has a campaign_script.txt." % script_path
        )
    block = campaign_script_block(
        draft,
        condition_requirements=condition_requirements,
        available_tokens=available_tokens,
    )
    include_rel = "m2tw_build_manager/%s.txt" % slug
    include_path = script_path.parent / include_rel
    _write(root, include_path, block)

    original = _read(script_path)
    begin = "; >>> m2tw-build-manager: event %s >>>" % name
    end = "; <<< m2tw-build-manager: event %s <<<" % name
    include_line = "include_script %s" % include_rel
    block_text = _newline(original).join([begin, include_line, end]) + _newline(original)
    replaced = _replace_marker_block(original, begin, end, block_text)
    if replaced is not None:
        patched = replaced
    else:
        patched = _insert_before_line(
            original, begin, [begin, include_line, end]
        )
    if patched != original:
        _write(root, script_path, patched)
    return DeployResult(files=[include_path, script_path])


def _squirrel_entry(mod_root: Path) -> tuple[Path, list[str]]:
    """Return (entry path, warnings) for the mod's Squirrel manifest."""
    root = Path(mod_root)
    script_dir = root / "script"
    manifest = script_dir / "manifest.nut"
    warnings: list[str] = []
    if not manifest.is_file():
        _atomic_write(
            manifest,
            "// Created by M2TW Build Manager. It loads generated event modules.\n"
            "return {\n"
            '    name = "m2tw_build_manager"\n'
            '    entry = "main"\n'
            "    apiVersion = 1\n"
            "}\n",
        )
        entry = script_dir / "main.nut"
        if not entry.is_file():
            _atomic_write(
                entry,
                "// M2TW Build Manager generated Squirrel entry.\n",
            )
        return entry, warnings
    text = _read(manifest)
    match = re.search(r'\bentry\s*=\s*"([^"]+)"', text)
    if not match:
        raise ModDeployError(
            "existing Squirrel manifest does not declare an entry: %s" % manifest
        )
    entry_name = match.group(1).strip()
    if not entry_name or entry_name.startswith(("/", "\\")) or ".." in entry_name:
        raise ModDeployError("existing Squirrel manifest has an unsafe entry")
    entry = script_dir / (
        entry_name if entry_name.endswith(".nut") else entry_name + ".nut"
    )
    if not entry.is_file():
        raise ModDeployError(
            "Squirrel manifest points at a missing entry module: %s" % entry
        )
    return entry, warnings


def _lua_entry(mod_root: Path) -> Path:
    root = Path(mod_root)
    entry = root / "eopdata" / "eopscripts" / "luapluginscript.lua"
    if not entry.is_file():
        _atomic_write(
            entry,
            "-- Created by M2TW Build Manager. It loads generated event modules.\n",
        )
    return entry


def deploy_plugin(
    draft: dict[str, Any],
    mod_root: Path,
    language: str,
    *,
    condition_requirements: dict[str, str] | None = None,
) -> DeployResult:
    name = _event_name(draft)
    slug = snake_case(name)
    root = Path(mod_root)
    lang = "squirrel" if language in {"squirrel", "sq"} else "lua"
    module_source = plugin_module(
        draft, lang, condition_requirements=condition_requirements
    )
    warnings: list[str] = []
    if lang == "squirrel":
        module_rel = Path("script") / "m2tw_build_manager" / (
            "%s_events.nut" % slug
        )
        module_path = root / module_rel
        entry, entry_warnings = _squirrel_entry(root)
        warnings.extend(entry_warnings)
        require_path = "m2tw_build_manager/%s_events" % slug
        entry_text = _read(entry)
        entry_text = _append_require(
            entry_text,
            name,
            'require("%s")' % require_path,
            "//",
        )
        _write(root, module_path, module_source)
        _write(root, entry, entry_text)
        result = DeployResult(files=[module_path, entry], warnings=warnings)
        manifest = root / "script" / "manifest.nut"
        if manifest.is_file():
            result.files.append(manifest)
        return result
    module_rel = Path("eopdata") / "eopscripts" / "m2tw_build_manager" / (
        "%s_events.lua" % slug
    )
    module_path = root / module_rel
    entry = _lua_entry(root)
    require_path = "m2tw_build_manager/%s_events" % slug
    entry_text = _read(entry)
    entry_text = _append_require(
        entry_text,
        name,
        'require("%s")' % require_path,
        "--",
    )
    _write(root, module_path, module_source)
    _write(root, entry, entry_text)
    return DeployResult(files=[module_path, entry], warnings=warnings)


def deploy_event(
    draft: dict[str, Any],
    mod_root: Path,
    output_format: str,
    *,
    campaign_name: str = "imperial_campaign",
    condition_requirements: dict[str, str] | None = None,
    available_tokens: set[str] | None = None,
) -> DeployResult:
    if output_format == "campaign":
        return deploy_campaign_script(
            draft,
            mod_root,
            campaign_name,
            condition_requirements=condition_requirements,
            available_tokens=available_tokens,
        )
    if output_format in {"squirrel", "lua"}:
        return deploy_plugin(
            draft,
            mod_root,
            output_format,
            condition_requirements=condition_requirements,
        )
    raise ModDeployError("unknown output format %r" % output_format)
