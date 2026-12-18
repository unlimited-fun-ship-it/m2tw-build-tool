"""Action definitions and emitters for generated Modding-tab events.

Actions are deliberately curated.  Each one must have a verified C++ emitter and
may also provide campaign-script and Squirrel/EOP-Lua emitters.  The four
counter actions keep their old payload shape; the extra UI field is ``extra``.
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass
from typing import Any

_COUNTER_NAME_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")

# Immediate, non-scope-opening commands shared by both ports.  The generator
# rejects other tokens in the generic execute-script-command action so a typo
# does not silently become a no-op.
SHARED_SCRIPT_COMMANDS = frozenset(
    {
        "set_event_counter",
        "inc_event_counter",
        "spawn_army",
        "spawn_character",
        "reposition_character",
        "give_settlement",
        "destroy_building",
        "historic_event",
    }
)


@dataclass(frozen=True)
class ActionSpec:
    key: str
    label: str
    description: str
    text1_label: str = ""
    text2_label: str = ""
    value_label: str = ""
    requires: frozenset[str] = frozenset()


ACTION_SPECS: dict[str, ActionSpec] = {
    "set_event_counter": ActionSpec(
        "set_event_counter",
        "Set event counter",
        "Set a named event counter to an integer value.",
        "Counter name",
        "",
        "Value",
    ),
    "increment_event_counter": ActionSpec(
        "increment_event_counter",
        "Increment event counter",
        "Add an integer to a named event counter.",
        "Counter name",
        "",
        "Amount",
    ),
    "set_script_counter": ActionSpec(
        "set_script_counter",
        "Set script counter",
        "Set a named campaign script counter to an integer value.",
        "Counter name",
        "",
        "Value",
    ),
    "increment_script_counter": ActionSpec(
        "increment_script_counter",
        "Increment script counter",
        "Add an integer to a named campaign script counter.",
        "Counter name",
        "",
        "Amount",
    ),
    "add_money": ActionSpec(
        "add_money",
        "Add money to event faction",
        "Add denarii to the faction carried by the event.",
        "",
        "",
        "Amount",
        frozenset({"faction"}),
    ),
    "remove_money": ActionSpec(
        "remove_money",
        "Remove money from event faction",
        "Remove denarii from the faction carried by the event.",
        "",
        "",
        "Amount",
        frozenset({"faction"}),
    ),
    "give_trait": ActionSpec(
        "give_trait",
        "Give trait to event character",
        "Give a named trait at a level to the event character.",
        "",
        "Trait name",
        "Level",
        frozenset({"character_record"}),
    ),
    "remove_trait": ActionSpec(
        "remove_trait",
        "Remove trait from event character",
        "Remove a named trait from the event character.",
        "",
        "Trait name",
        "",
        frozenset({"character_record"}),
    ),
    "give_ancillary": ActionSpec(
        "give_ancillary",
        "Give ancillary to event character",
        "Give a named ancillary to the event character.",
        "",
        "Ancillary name",
        "",
        frozenset({"character_record"}),
    ),
    "remove_ancillary": ActionSpec(
        "remove_ancillary",
        "Remove ancillary from event character",
        "Remove a named ancillary from the event character.",
        "",
        "Ancillary name",
        "",
        frozenset({"character_record"}),
    ),
    "execute_script_command": ActionSpec(
        "execute_script_command",
        "Run campaign-script command",
        "Run a whitelisted, immediate campaign-script command with arguments.",
        "Command",
        "Arguments",
        "",
    ),
    "give_settlement": ActionSpec(
        "give_settlement",
        "Give settlement to faction",
        "Run the engine give_settlement command.",
        "Settlement",
        "Faction",
        "",
    ),
    "destroy_building_chain": ActionSpec(
        "destroy_building_chain",
        "Destroy building chain",
        "Destroy every building in a chain in the event settlement.",
        "Building chain",
        "",
        "Refund (0/1)",
        frozenset({"settlement"}),
    ),
}

ACTION_FIELDS = {
    "counter": "text1",
    "extra": "text2",
    "value": "value",
}


def _value(action: dict[str, Any]) -> tuple[str, str, int]:
    return (
        str(action.get("counter", "") or "").strip(),
        str(action.get("extra", "") or "").strip(),
        int(action.get("value", 0) or 0),
    )


def _ident(value: str) -> bool:
    return bool(_COUNTER_NAME_RE.match(value))


def _quoted(value: str) -> str:
    return json.dumps(value, ensure_ascii=True)


def _spec(action: dict[str, Any]) -> ActionSpec | None:
    return ACTION_SPECS.get(str(action.get("action", "set_event_counter")))


def validate_action(action: dict[str, Any]) -> str:
    """Return an error string, or an empty string when the action is valid."""
    spec = _spec(action)
    if spec is None:
        return "unknown action type"
    kind = spec.key
    text1, text2, value = _value(action)
    if kind in {
        "set_event_counter",
        "increment_event_counter",
        "set_script_counter",
        "increment_script_counter",
    }:
        return (
            "" if _ident(text1) else "needs a counter name made of letters, "
            "digits, and underscores"
        )
    if kind in {"add_money", "remove_money"}:
        if kind == "remove_money" and value < 0:
            return "needs a non-negative amount"
        return ""
    if kind in {"give_trait", "remove_trait"}:
        return "" if _ident(text2) else "needs a trait name"
    if kind in {"give_ancillary", "remove_ancillary"}:
        return "" if _ident(text2) else "needs an ancillary name"
    if kind == "execute_script_command":
        if text1 not in SHARED_SCRIPT_COMMANDS:
            return (
                "needs a shared immediate script command (one of %s)"
                % ", ".join(sorted(SHARED_SCRIPT_COMMANDS))
            )
        return ""
    if kind == "give_settlement":
        if not _ident(text1) or not _ident(text2):
            return "needs a settlement name and a faction name"
        return ""
    if kind == "destroy_building_chain":
        if not _ident(text1):
            return "needs a building-chain name"
        return ""
    return ""


def action_requirements(action: dict[str, Any]) -> frozenset[str]:
    spec = _spec(action)
    return spec.requires if spec else frozenset()


def action_summary(action: dict[str, Any]) -> str:
    spec = _spec(action)
    kind = spec.key if spec else str(action.get("action", ""))
    text1, text2, value = _value(action)
    if kind == "increment_event_counter":
        return "Increment event counter %s by %d" % (text1, value)
    if kind == "set_script_counter":
        return "Set script counter %s to %d" % (text1, value)
    if kind == "increment_script_counter":
        return "Increment script counter %s by %d" % (text1, value)
    if kind == "set_event_counter":
        return "Set event counter %s to %d" % (text1, value)
    if kind == "add_money":
        return "Add %d money to the event faction" % value
    if kind == "remove_money":
        return "Remove %d money from the event faction" % value
    if kind == "give_trait":
        return "Give trait %s at level %d to the event character" % (
            text2, value
        )
    if kind == "remove_trait":
        return "Remove trait %s from the event character" % text2
    if kind == "give_ancillary":
        return "Give ancillary %s to the event character" % text2
    if kind == "remove_ancillary":
        return "Remove ancillary %s from the event character" % text2
    if kind == "execute_script_command":
        return "Run script command %s%s" % (
            text1, (" " + text2) if text2 else ""
        )
    if kind == "give_settlement":
        return "Give settlement %s to faction %s" % (text1, text2)
    if kind == "destroy_building_chain":
        return "Destroy building chain %s in the event settlement (refund %d)" % (
            text1, value
        )
    return str(action.get("action", ""))


def action_cpp(action: dict[str, Any]) -> list[str]:
    spec = _spec(action)
    if spec is None:
        return []
    kind = spec.key
    text1, text2, value = _value(action)
    if kind == "increment_event_counter":
        return [
            "event_manager.event_counter_inc(RESOURCE_ID(%s), %d);"
            % (_quoted(text1), value)
        ]
    if kind == "set_script_counter":
        return ["SCRIPT::counter_set(%s, %d);" % (_quoted(text1), value)]
    if kind == "increment_script_counter":
        return [
            "{ const int32* current = SCRIPT::counter_get(%s); "
            "SCRIPT::counter_set(%s, current != nullptr ? *current + %d : %d); }"
            % (_quoted(text1), _quoted(text1), value, value)
        ]
    if kind == "set_event_counter":
        return [
            "event_manager.event_counter_set(RESOURCE_ID(%s), %d);"
            % (_quoted(text1), value)
        ]
    if kind in {"add_money", "remove_money"}:
        operation = "denari_add" if kind == "add_money" else "denari_remove"
        category = "FIT_OTHER" if kind == "add_money" else "FET_OTHER"
        return [
            "if (const FACTION* _generated_faction = _generated_event.faction()) {",
            "    const_cast<FACTION*>(_generated_faction)->economics.%s(%d, %s);"
            % (operation, abs(value), category),
            "}",
        ]
    if kind in {"give_trait", "remove_trait"}:
        if kind == "give_trait":
            body = (
                "if (CHARACTER_TRAIT_DESCRIPTION* _generated_trait = "
                "CHARACTER_TRAIT_DB::get_character_trait_description("
                "RESOURCE_ID(%s))) {"
                % _quoted(text2)
            )
            return [
                "if (CHARACTER_RECORD* _generated_character = "
                "_generated_event.nc_character_record()) {",
                "    " + body,
                "        _generated_character->add_trait(_generated_trait, %d, false);"
                % value,
                "    }",
                "}",
            ]
        return [
            "if (CHARACTER_RECORD* _generated_character = "
            "_generated_event.nc_character_record()) {",
            "    if (CHARACTER_TRAIT_DESCRIPTION* _generated_trait = "
            "CHARACTER_TRAIT_DB::get_character_trait_description("
            "RESOURCE_ID(%s))) {" % _quoted(text2),
            "        _generated_character->remove_trait(_generated_trait);",
            "    }",
            "}",
        ]
    if kind in {"give_ancillary", "remove_ancillary"}:
        if kind == "give_ancillary":
            return [
                "if (CHARACTER_RECORD* _generated_character = "
                "_generated_event.nc_character_record()) {",
                "    if (ANCILLARY_DESCRIPTION* _generated_ancillary = "
                "CHARACTER_ANCILLARIES_DB::get_ancillary_description("
                "RESOURCE_ID(%s))) {" % _quoted(text2),
                "        _generated_character->add_new_ancillary("
                "_generated_ancillary);",
                "    }",
                "}",
            ]
        return [
            "if (CHARACTER_RECORD* _generated_character = "
            "_generated_event.nc_character_record()) {",
            "    if (ANCILLARY_DESCRIPTION* _generated_ancillary = "
            "CHARACTER_ANCILLARIES_DB::get_ancillary_description("
            "RESOURCE_ID(%s))) {" % _quoted(text2),
            "        _generated_character->remove_ancillary("
            "_generated_ancillary);",
            "    }",
            "}",
        ]
    if kind == "execute_script_command":
        return [
            "SCRIPT::execute_command(%s, %s);"
            % (_quoted(text1), _quoted(text2))
        ]
    if kind == "give_settlement":
        return [
            "SCRIPT::execute_command(\"give_settlement\", %s);"
            % _quoted("%s %s" % (text1, text2))
        ]
    if kind == "destroy_building_chain":
        return [
            "if (const SETTLEMENT* _generated_settlement = "
            "_generated_event.settlement()) {",
            "    const_cast<SETTLEMENT*>(_generated_settlement)->"
            "destroy_buildings_in_chain(RESOURCE_ID(%s), %d);"
            % (_quoted(text1), 1 if value else 0),
            "}",
        ]
    return []


def action_includes(action: dict[str, Any]) -> tuple[str, ...]:
    spec = _spec(action)
    if spec is None:
        return ()
    kind = spec.key
    if kind in {"set_event_counter", "increment_event_counter"}:
        return ("event_manager.h",)
    if kind in {"set_script_counter", "increment_script_counter"}:
        return ("script.h",)
    if kind in {"add_money", "remove_money"}:
        return ("faction.h", "faction_economics.h")
    if kind in {"give_trait", "remove_trait"}:
        return ("character_record.h", "character_traits_db.h")
    if kind in {"give_ancillary", "remove_ancillary"}:
        return ("character_record.h", "character_ancillaries_db.h")
    if kind in {"execute_script_command", "give_settlement"}:
        return ("script.h",)
    if kind == "destroy_building_chain":
        return ("settlement.h",)
    return ()


def _script_counter_lines(kind: str, text1: str, value: int) -> list[str]:
    if kind == "set_event_counter":
        return ["set_event_counter %s %d" % (text1, value)]
    if kind == "increment_event_counter":
        return ["inc_event_counter %s %d" % (text1, value)]
    if kind == "set_script_counter":
        return ["set_counter %s %d" % (text1, value)]
    if kind == "increment_script_counter":
        return ["inc_counter %s %d" % (text1, value)]
    return []


def campaign_script_action(action: dict[str, Any]) -> list[str] | None:
    """Return campaign-script lines for the action, or None if unsupported."""
    spec = _spec(action)
    if spec is None:
        return None
    kind = spec.key
    text1, text2, value = _value(action)
    lines = _script_counter_lines(kind, text1, value)
    if lines:
        return lines
    if kind == "execute_script_command":
        return [("%s %s" % (text1, text2)).strip()]
    if kind == "give_settlement":
        return ["give_settlement %s %s" % (text1, text2)]
    return None


def _plugin_command(kind: str, text1: str, text2: str, value: int) -> str | None:
    if kind == "set_event_counter":
        return "set_event_counter"
    if kind == "increment_event_counter":
        return "inc_event_counter"
    if kind == "set_script_counter":
        return "set_counter"
    if kind == "increment_script_counter":
        return "inc_counter"
    if kind == "execute_script_command":
        return text1
    if kind == "give_settlement":
        return "give_settlement"
    return None


def _plugin_command_args(kind: str, text1: str, text2: str, value: int) -> str:
    if kind in {
        "set_event_counter",
        "increment_event_counter",
        "set_script_counter",
        "increment_script_counter",
    }:
        return "%s %d" % (text1, value)
    if kind == "execute_script_command":
        return text2
    if kind == "give_settlement":
        return "%s %s" % (text1, text2)
    return ""


def squirrel_action(action: dict[str, Any]) -> list[str] | None:
    spec = _spec(action)
    if spec is None:
        return None
    kind = spec.key
    text1, text2, value = _value(action)
    command = _plugin_command(kind, text1, text2, value)
    if command is None:
        return None
    args = _plugin_command_args(kind, text1, text2, value)
    return [
        "game.runScriptCommand(%s, %s);" % (_quoted(command), _quoted(args))
    ]


def lua_action(action: dict[str, Any]) -> list[str] | None:
    spec = _spec(action)
    if spec is None:
        return None
    kind = spec.key
    text1, text2, value = _value(action)
    command = _plugin_command(kind, text1, text2, value)
    if command is None:
        return None
    args = _plugin_command_args(kind, text1, text2, value)
    return [
        "M2TWEOP.scriptCommand(%s, %s)" % (_quoted(command), _quoted(args))
    ]


def action_descriptions() -> list[tuple[str, str]]:
    return [(key, spec.label) for key, spec in ACTION_SPECS.items()]
