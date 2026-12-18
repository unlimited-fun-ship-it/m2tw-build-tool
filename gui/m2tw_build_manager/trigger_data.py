"""Generation of trait/ancillary trigger data blocks.

Both files are parsed by the same ``TRIGGER::open`` grammar.  This module emits
one managed trigger block and appends it to an existing mod data file after
checking the trigger name is not already present.
"""

from __future__ import annotations

import re
from pathlib import Path
from typing import Any

from .data_edit import DataEditResult, apply_data_operations


class TriggerDataError(ValueError):
    """A trait/ancillary trigger draft is malformed."""


_TRIGGER_NAME_RE = re.compile(r"^[A-Za-z0-9_]+$")
_CONDITION_NAME_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
_TRIGGER_RE = re.compile(r"(?mi)^\s*Trigger\s+([A-Za-z0-9_]+)\s*$")
_TRAIT_DEF_RE = re.compile(r"(?mi)^\s*Trait\s+([A-Za-z0-9_]+)\s*$")
_ANCILLARY_DEF_RE = re.compile(r"(?mi)^\s*Ancillary\s+([A-Za-z0-9_]+)\s*$")


def _int(value: Any, label: str) -> int:
    try:
        return int(value)
    except (TypeError, ValueError) as exc:
        raise TriggerDataError("%s must be an integer" % label) from exc


def _conditions(draft: dict[str, Any]) -> list[dict[str, str | bool]]:
    result: list[dict[str, str | bool]] = []
    for index, item in enumerate(draft.get("conditions") or [], 1):
        if isinstance(item, str):
            result.append({"condition": item.strip(), "arguments": "", "negate": False})
        elif isinstance(item, dict):
            result.append({
                "condition": str(item.get("condition", "")).strip(),
                "arguments": str(item.get("arguments", "")).strip(),
                "negate": bool(item.get("negate", False)),
            })
        else:
            raise TriggerDataError("condition %d must be a string or object" % index)
    return result


def _effects(draft: dict[str, Any]) -> list[dict[str, Any]]:
    raw = draft.get("effects")
    if raw is None:
        raw = []
        for item in draft.get("trait_effects") or []:
            copy = dict(item)
            copy.setdefault("effect", "remove_trait" if copy.get("remove") else "affects")
            raw.append(copy)
        for item in draft.get("ancillary_effects") or []:
            copy = dict(item)
            copy.setdefault("effect", "acquire_ancillary")
            raw.append(copy)
        for line in draft.get("raw_effects") or []:
            raw.append({"effect": "raw", "line": str(line)})
    result: list[dict[str, Any]] = []
    for index, item in enumerate(raw or [], 1):
        if not isinstance(item, dict):
            raise TriggerDataError("effect %d must be an object" % index)
        effect = dict(item)
        kind = str(
            effect.get("effect")
            or effect.get("kind")
            or effect.get("type")
            or ""
        ).strip().lower()
        if not kind:
            if "line" in effect:
                kind = "raw"
            elif "ancillary" in effect:
                kind = "acquire_ancillary"
            else:
                kind = "affects"
        if kind in {"trait", "affects", "affect"}:
            name = str(effect.get("trait", "")).strip()
            if not name:
                raise TriggerDataError("effect %d needs a trait name" % index)
            points = _int(effect.get("points", 1), "trait points")
            chance = _int(effect.get("chance", 100), "trait chance")
            if points <= 0:
                raise TriggerDataError("trait points must be positive; use remove_trait to remove")
            if chance < 0 or chance > 100:
                raise TriggerDataError("chance must be between 0 and 100")
            result.append({"effect": "affects", "trait": name,
                           "points": points, "chance": chance})
        elif kind in {"remove_trait", "remove"}:
            name = str(effect.get("trait", "")).strip()
            if not name:
                raise TriggerDataError("effect %d needs a trait name" % index)
            chance = _int(effect.get("chance", 100), "chance")
            if chance < 0 or chance > 100:
                raise TriggerDataError("chance must be between 0 and 100")
            result.append({"effect": "remove_trait", "trait": name, "chance": chance})
        elif kind in {"ancillary", "acquire_ancillary", "acquire"}:
            name = str(effect.get("ancillary", "")).strip()
            if not name:
                raise TriggerDataError("effect %d needs an ancillary name" % index)
            chance = _int(effect.get("chance", 100), "chance")
            if chance < 0 or chance > 100:
                raise TriggerDataError("chance must be between 0 and 100")
            result.append({"effect": "acquire_ancillary", "ancillary": name,
                           "chance": chance})
        elif kind == "raw":
            line = str(effect.get("line", "")).strip()
            if not line:
                raise TriggerDataError("raw effect %d needs a line" % index)
            result.append({"effect": "raw", "line": line})
        else:
            raise TriggerDataError("unknown effect kind %r" % kind)
    if not result:
        raise TriggerDataError("the trigger needs at least one effect")
    if sum(1 for item in result if item["effect"] == "acquire_ancillary") > 1:
        raise TriggerDataError("a trigger may contain only one AcquireAncillary effect")
    # TRIGGER::open parses these families in order and never loops back.
    order = {"affects": 0, "remove_trait": 0, "acquire_ancillary": 1, "raw": 2}
    result.sort(key=lambda item: order.get(item["effect"], 9))
    return result


def _target(draft: dict[str, Any]) -> tuple[str, str]:
    target = str(draft.get("target", "trait")).strip().lower()
    literal = str(draft.get("file", "")).strip()
    if literal:
        if literal.startswith("/") or ".." in Path(literal).parts:
            raise TriggerDataError("file must be a relative path inside the mod")
        return literal, literal
    if target in {"trait", "traits"}:
        return "trait", "data/export_descr_character_traits.txt"
    if target in {"ancillary", "ancillaries"}:
        return "ancillary", "data/export_descr_ancillaries.txt"
    raise TriggerDataError("target must be trait or ancillary")


def normalise_trigger_draft(draft: dict[str, Any]) -> dict[str, Any]:
    if not isinstance(draft, dict):
        raise TriggerDataError("trigger draft must be an object")
    name = str(draft.get("name", "")).strip()
    if not name or not _TRIGGER_NAME_RE.match(name):
        raise TriggerDataError("the trigger name may contain only letters, digits, and underscores")
    when = str(draft.get("when_to_test", "")).strip()
    if not when:
        raise TriggerDataError("the trigger needs when_to_test")
    target, file_path = _target(draft)
    conditions = _conditions(draft)
    for index, item in enumerate(conditions, 1):
        if not item["condition"] or not _CONDITION_NAME_RE.match(str(item["condition"])):
            raise TriggerDataError("condition %d has no valid condition name" % index)
    effects = _effects(draft)
    return {
        "name": name,
        "when_to_test": when,
        "target": target,
        "file": file_path,
        "conditions": conditions,
        "effects": effects,
    }


def render_trigger_block(draft: dict[str, Any]) -> str:
    spec = normalise_trigger_draft(draft)
    lines = [
        "; >>> m2tw-build-manager trigger %s >>>" % spec["name"],
        ";------------------------------------------",
        "Trigger %s" % spec["name"],
        "    WhenToTest %s" % spec["when_to_test"],
    ]
    for index, condition in enumerate(spec["conditions"]):
        prefix = "    Condition " if index == 0 else "          and "
        negate = "not " if condition["negate"] else ""
        line = prefix + negate + str(condition["condition"])
        args = str(condition["arguments"]).strip()
        if args:
            line += " " + args
        lines.append(line)
    for effect in spec["effects"]:
        kind = effect["effect"]
        if kind == "affects":
            lines.append("    Affects %s %d Chance %d" % (
                effect["trait"], effect["points"], effect["chance"]
            ))
        elif kind == "remove_trait":
            lines.append("    RemoveTrait %s Chance %d" % (
                effect["trait"], effect["chance"]
            ))
        elif kind == "acquire_ancillary":
            lines.append("    AcquireAncillary %s chance %d" % (
                effect["ancillary"], effect["chance"]
            ))
        elif kind == "raw":
            lines.append("    " + effect["line"])
    lines.append("; <<< m2tw-build-manager trigger %s <<<" % spec["name"])
    return "\n".join(lines) + "\n"


def apply_trigger_to_mod(
    draft: dict[str, Any],
    mod_root: Path,
    *,
    dry_run: bool = False,
) -> tuple[DataEditResult, list[str]]:
    spec = normalise_trigger_draft(draft)
    root = Path(mod_root).expanduser()
    if not root.is_dir():
        raise TriggerDataError("mod folder does not exist: %s" % root)
    path = root / spec["file"]
    if not path.is_file():
        raise TriggerDataError("trigger file does not exist in the mod: %s" % spec["file"])
    text = path.read_text(encoding="utf-8", errors="replace")
    if any(name.lower() == spec["name"].lower()
           for name in _TRIGGER_RE.findall(text)):
        raise TriggerDataError("trigger %s already exists in %s" % (spec["name"], spec["file"]))
    warnings: list[str] = []
    trait_names = {name.lower() for name in _TRAIT_DEF_RE.findall(text)}
    ancillary_names = {name.lower() for name in _ANCILLARY_DEF_RE.findall(text)}
    for effect in spec["effects"]:
        if effect["effect"] in {"affects", "remove_trait"}:
            if effect["trait"].lower() not in trait_names:
                if spec["target"] == "trait":
                    warnings.append(
                        "trait %s is not defined in %s; the engine may skip this effect"
                        % (effect["trait"], spec["file"])
                    )
        elif effect["effect"] == "acquire_ancillary":
            if effect["ancillary"].lower() not in ancillary_names:
                if spec["target"] == "ancillary":
                    warnings.append(
                        "ancillary %s is not defined in %s; the engine may reject this effect"
                        % (effect["ancillary"], spec["file"])
                    )
    block = render_trigger_block(spec)
    result = apply_data_operations(
        root,
        [{"op": "append", "path": spec["file"], "text": block}],
        dry_run=dry_run,
    )
    result.warnings.extend(warnings)
    return result, warnings
