"""Safe transactional editing of mod-side data files.

The operations are deliberately exact and reviewable rather than parser-aware:
an agent can replace/insert/append text, or replace raw bytes for binary map
assets.  Files are changed only after every operation in the batch validates;
each changed file is backed up under the selected mod's backup directory.
"""

from __future__ import annotations

import base64
import binascii
import os
import re
import secrets
import shutil
import xml.etree.ElementTree as ElementTree
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


class DataEditError(ValueError):
    """Raised when a data patch is unsafe, malformed, or cannot be applied."""


@dataclass
class DataEditResult:
    files: list[Path] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)
    dry_run: bool = False
    changes: list[str] = field(default_factory=list)


_REFUSED_NAMES = {
    "map.rwm",
}
_REFUSED_SUFFIXES = (
    ".pack",
    ".pak",
    ".sd",
    ".strings.bin",
    ".exe",
    ".dll",
    ".lib",
    ".exp",
    ".pdb",
)

_TARGET_PATHS = {
    "edb": "data/export_descr_buildings.txt",
    "edu": "data/export_descr_unit.txt",
}


def _resolve_target(
    mod_root: Path,
    operation: dict[str, Any],
    default_campaign: str,
) -> Path:
    target = str(operation.get("target", "")).strip().lower()
    relative = str(operation.get("path", "")).strip()
    campaign = str(operation.get("campaign", default_campaign) or default_campaign).strip()
    if target:
        if target in _TARGET_PATHS:
            relative = _TARGET_PATHS[target]
        elif target in {"text", "ui", "maps"}:
            prefix = {"text": "data/text", "ui": "data/ui", "maps": "data/world/maps"}[target]
            if not relative:
                raise DataEditError("target %r also needs a path below %s" % (target, prefix))
            relative = prefix + "/" + relative
        elif target in {"descr_strat", "campaign_script"}:
            filename = "descr_strat.txt" if target == "descr_strat" else "campaign_script.txt"
            if not re.match(r"^[A-Za-z0-9_]+$", campaign):
                raise DataEditError("campaign must be a folder name made of letters, digits, and underscores")
            relative = "data/world/maps/campaign/%s/%s" % (campaign, filename)
        else:
            raise DataEditError("unknown data target %r" % target)
    if not relative:
        raise DataEditError("each operation needs a path or a known target")
    path = Path(relative)
    if path.is_absolute() or any(part == ".." for part in path.parts):
        raise DataEditError("data path must be relative and stay inside the mod folder")
    if path.parts and path.parts[0] == ".m2tw-build-manager":
        raise DataEditError("refusing to edit the build-manager backup directory")
    resolved_root = mod_root.resolve()
    resolved = (resolved_root / path).resolve()
    try:
        resolved.relative_to(resolved_root)
    except ValueError as exc:
        raise DataEditError("refusing to edit outside the selected mod folder") from exc
    if resolved.name.lower() in _REFUSED_NAMES or resolved.name.lower().endswith(_REFUSED_SUFFIXES):
        raise DataEditError(
            "refusing to edit compiled cache/package/system file: %s" % resolved.name
        )
    return resolved


def _read_text(path: Path) -> str:
    data = path.read_bytes()
    if b"\x00" in data:
        raise DataEditError("binary file; use replace_bytes instead of text operations")
    return data.decode("utf-8", errors="surrogateescape")


def _file_newline(text: str) -> str:
    return "\r\n" if "\r\n" in text else "\n"


def _adapt_newlines(text: str, newline: str) -> str:
    return text.replace("\r\n", "\n").replace("\r", "\n").replace("\n", newline)


def _atomic_write_bytes(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    mode = path.stat().st_mode if path.exists() else None
    temp = path.with_name(path.name + ".m2tw-tmp-%d" % os.getpid())
    with temp.open("wb") as handle:
        handle.write(data)
        handle.flush()
        try:
            os.fsync(handle.fileno())
        except OSError:
            pass
    if mode is not None:
        try:
            os.chmod(temp, mode)
        except OSError:
            pass
    os.replace(temp, path)


def _backup(mod_root: Path, path: Path, stamp: str) -> None:
    if not path.is_file():
        return
    rel = path.resolve().relative_to(mod_root.resolve())
    target = mod_root / ".m2tw-build-manager" / "backups" / stamp / rel
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(path, target)


def _base64_value(operation: dict[str, Any], key: str) -> bytes:
    value = operation.get(key)
    if not isinstance(value, str):
        raise DataEditError("replace_bytes needs %s as base64 text" % key)
    try:
        return base64.b64decode(value, validate=True)
    except (binascii.Error, ValueError) as exc:
        raise DataEditError("%s is not valid base64" % key) from exc


def _text_operation(
    operation: dict[str, Any],
    current: str | None,
) -> tuple[str | None, str, str]:
    op = str(operation.get("op", "")).strip().lower()
    newline = _file_newline(current or "")
    if op in {"replace", "insert_before", "insert_after", "append", "create", "ensure_line"}:
        pass
    else:
        raise DataEditError("unknown text operation %r" % op)
    existed = current is not None
    if current is None:
        if op != "create":
            raise DataEditError("file does not exist (only 'create' may create a new file)")
        current = ""
    if op == "replace":
        new_value = str(operation.get("new", operation.get("text", "")))
    else:
        new_value = str(operation.get("text", ""))
    if op == "create":
        if existed:
            raise DataEditError("file already exists")
        if operation.get("if_exists", "error") != "error":
            raise DataEditError("create if_exists currently supports only 'error'")
        new_value = _adapt_newlines(new_value, "\r\n" if "\r\n" in new_value else "\n")
        return new_value, "created", "create"
    new_value = _adapt_newlines(new_value, newline)
    if op == "replace":
        old = _adapt_newlines(str(operation.get("old", "")), newline)
        if not old:
            raise DataEditError("replace needs a non-empty 'old' string")
        count = int(operation.get("count", 1))
        if count < 1:
            raise DataEditError("replace count must be at least 1")
        found = current.count(old)
        if found < count:
            if operation.get("required", True):
                raise DataEditError("replace expected %d occurrence(s), found %d" % (count, found))
            return current, "unchanged", op
        return current.replace(old, new_value, count), "replaced", op
    if op in {"insert_before", "insert_after"}:
        anchor = _adapt_newlines(str(operation.get("anchor", "")), newline)
        if not anchor:
            raise DataEditError("%s needs a non-empty anchor" % op)
        found = current.count(anchor)
        if found != 1:
            if operation.get("required", True):
                raise DataEditError(
                    "%s needs exactly one anchor occurrence, found %d" % (op, found)
                )
            return current, "unchanged", op
        index = current.find(anchor)
        if op == "insert_before":
            result = current[:index] + new_value + current[index:]
        else:
            result = current[:index + len(anchor)] + new_value + current[index + len(anchor):]
        return result, "inserted", op
    if op == "append":
        result = current
        if result and not result.endswith(("\n", "\r")):
            result += newline
        result += new_value
        return result, "appended", op
    # ensure_line
    line = _adapt_newlines(str(operation.get("text", "")).strip("\r\n"), newline)
    lines = current.splitlines()
    if any(existing.strip() == line.strip() for existing in lines):
        return current, "unchanged", op
    result = current
    if result and not result.endswith(("\n", "\r")):
        result += newline
    result += line + newline
    return result, "appended", op


def apply_data_operations(
    mod_root: Path,
    operations: list[dict[str, Any]],
    *,
    default_campaign: str = "imperial_campaign",
    dry_run: bool = False,
) -> DataEditResult:
    if not isinstance(operations, list) or not operations:
        raise DataEditError("operations must be a non-empty list")
    root = Path(mod_root).expanduser()
    if not root.is_dir():
        raise DataEditError("mod folder does not exist: %s" % root)
    resolved_root = root.resolve()
    grouped: dict[Path, list[dict[str, Any]]] = {}
    for index, operation in enumerate(operations, 1):
        if not isinstance(operation, dict):
            raise DataEditError("operation %d must be an object" % index)
        op = str(operation.get("op", "")).strip().lower()
        if not op:
            raise DataEditError("operation %d has no op" % index)
        path = _resolve_target(resolved_root, operation, default_campaign)
        grouped.setdefault(path, []).append(operation)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ") + "-" + secrets.token_hex(3)
    result = DataEditResult(dry_run=dry_run)
    # Validate and compute every file before writing any of them.
    final_texts: dict[Path, tuple[bytes, list[str]]] = {}
    for path, items in grouped.items():
        if not path.is_file() and not any(
            str(item.get("op", "")).lower() == "create" for item in items
        ):
            raise DataEditError("file does not exist: %s" % path)
        original = path.read_bytes() if path.is_file() else None
        if any(str(item.get("op", "")).lower() == "replace_bytes" for item in items):
            if any(str(item.get("op", "")).lower() in {
                "replace", "insert_before", "insert_after", "append", "create", "ensure_line"
            } for item in items):
                raise DataEditError("cannot mix text and replace_bytes on one file")
            data = original or b""
            changes: list[str] = []
            for item in items:
                if str(item.get("op", "")).lower() != "replace_bytes":
                    raise DataEditError("replace_bytes cannot be mixed with text operations")
                old = _base64_value(item, "old_base64")
                new = _base64_value(item, "new_base64")
                if not old:
                    raise DataEditError("replace_bytes needs non-empty old_base64")
                count = int(item.get("count", 1))
                found = data.count(old)
                if found < count:
                    if item.get("required", True):
                        raise DataEditError(
                            "replace_bytes expected %d occurrence(s), found %d" % (count, found)
                        )
                    changes.append("unchanged")
                    continue
                data = data.replace(old, new, count)
                changes.append("replaced")
            final = data
        else:
            text_state = _read_text(path) if path.is_file() else None
            changes = []
            for item in items:
                text_state, change, _kind = _text_operation(item, text_state)
                changes.append(change)
            final = (text_state or "").encode("utf-8", errors="surrogateescape")
            if path.suffix.lower() == ".xml":
                try:
                    ElementTree.fromstring(final.decode("utf-8", errors="surrogateescape"))
                except ElementTree.ParseError as exc:
                    raise DataEditError("edited XML is not well-formed: %s (%s)" % (path.name, exc)) from exc
        final_texts[path] = (final, changes)
    for path, (final, changes) in final_texts.items():
        if not dry_run and final != (path.read_bytes() if path.is_file() else None):
            _backup(resolved_root, path, stamp)
            _atomic_write_bytes(path, final)
        result.files.append(path)
        result.changes.extend(changes)
    return result
