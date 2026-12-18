"""Campaign-script and Squirrel/EOP-Lua output for Modding-tab events.

Non-hook events use the engine's existing campaign-script event system:
script-fired events use the EventCounter carrier, state events run on the
context's turn-start driver event, and derived events run on their base event.
Plugins are generated as Squirrel or EOP-Lua modules and only evaluate
context-free conditions; event-dependent conditions belong in campaign
monitors where the engine's live trigger is available.
"""

from __future__ import annotations

import json
import re
from typing import Any

from .action_library import (
    campaign_script_action,
    lua_action,
    squirrel_action,
)
from .condition_rules import missing_requirement, requirement_groups


class ScriptOutputError(ValueError):
    """Raised when an event draft cannot be represented at this output target."""


_DRIVER_EVENTS = {
    "global": "NewTurnStart",
    "faction": "FactionTurnStart",
    "settlement": "SettlementTurnStart",
    "character": "CharacterTurnStart",
}

_CONTEXT_EXPORTS = {
    "global": set(),
    "faction": {"faction"},
    "settlement": {"settlement", "faction", "region_id"},
    "character": {"character_record", "faction", "region_id"},
}


def snake_case(name: str) -> str:
    stem = re.sub(r"(?<=[a-z0-9])(?=[A-Z])", "_", str(name or ""))
    stem = re.sub(r"(?<=[A-Z])(?=[A-Z][a-z])", "_", stem)
    return re.sub(r"[^A-Za-z0-9_]", "_", stem).strip("_").lower() or "event"


def _name(draft: dict[str, Any]) -> str:
    name = str(draft.get("name", "")).strip()
    if not name or not re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", name):
        raise ScriptOutputError("the event needs a valid C++-friendly name")
    return name


def _conditions(draft: dict[str, Any]) -> list[str]:
    lines: list[str] = []
    for condition in draft.get("conditions") or []:
        name = str(condition.get("condition", "")).strip()
        if not name:
            continue
        args = str(condition.get("arguments", "")).strip()
        lines.append((name + (" " + args if args else "")).strip())
    return lines


def _check_script_conditions(
    draft: dict[str, Any],
    condition_requirements: dict[str, str] | None,
    available_tokens: set[str] | None,
) -> None:
    conditions = list(draft.get("conditions") or [])
    if conditions and str(draft.get("condition_mode", "all")) == "any":
        raise ScriptOutputError(
            "campaign-script monitors only join condition rows with AND; "
            "set Match to All must be true for this output, or use a plugin"
        )
    if not condition_requirements or available_tokens is None:
        return
    for index, condition in enumerate(conditions, 1):
        name = str(condition.get("condition", "")).strip()
        requirements = condition_requirements.get(name, "")
        missing = missing_requirement(requirements, available_tokens)
        if missing:
            raise ScriptOutputError(
                "condition %d (%s) needs %s, which this event's driver does "
                "not provide" % (index, name, missing)
            )


def _campaign_actions(actions: list[dict[str, Any]]) -> tuple[list[str], list[str]]:
    lines: list[str] = []
    declarations: list[str] = []
    for index, action in enumerate(actions, 1):
        emitted = campaign_script_action(action)
        if emitted is None:
            raise ScriptOutputError(
                "action %d (%s) has no campaign-script emitter; use C++ branch "
                "insertion or a supported action"
                % (index, action.get("action", ""))
            )
        kind = str(action.get("action", ""))
        if kind in {"set_script_counter", "increment_script_counter"}:
            counter = str(action.get("counter", "")).strip()
            line = "declare_counter %s" % counter
            if counter and line not in declarations:
                declarations.append(line)
        lines.extend(emitted)
    return declarations, lines


def _conditions_for_monitor(
    conditions: list[str], once_guard: str | None
) -> list[str]:
    result = list(conditions)
    if once_guard:
        result.append("I_EventCounter %s == 0" % once_guard)
    return result


def _monitor_block(
    event: str,
    conditions: list[str],
    actions: list[str],
    once_guard: str | None = None,
    comment: str = "",
) -> list[str]:
    lines: list[str] = []
    if comment:
        lines.append("    ; " + comment)
    if conditions:
        lines.append("monitor_event %s %s" % (event, conditions[0]))
        for condition in conditions[1:]:
            lines.append("    and %s" % condition)
    else:
        lines.append("monitor_event %s" % event)
    if once_guard:
        lines.append("    set_event_counter %s 1" % once_guard)
    if actions:
        lines.extend("    " + action for action in actions)
    else:
        lines.append("    ; no actions")
    lines.append("end_monitor")
    return lines


def campaign_script_block(
    draft: dict[str, Any],
    condition_requirements: dict[str, str] | None = None,
    available_tokens: set[str] | None = None,
) -> str:
    """Return a campaign-script include block for the draft."""
    name = _name(draft)
    slug = snake_case(name)
    conditions = _conditions(draft)
    actions = list(draft.get("actions") or [])
    declarations, action_lines = _campaign_actions(actions)
    mode = str(draft.get("kind", "native"))
    source = str(draft.get("trigger_source", ""))
    once = bool(draft.get("once"))
    once_guard = ("%s_fired" % slug) if once else None

    blocks: list[str] = []
    carrier_consumer = _monitor_block(
        "EventCounter",
        ["EventCounterType %s" % name],
        action_lines,
        None,
        "event-carrier consumer for %s" % name,
    )
    if mode == "derived":
        _check_script_conditions(draft, condition_requirements, available_tokens)
        base = str(draft.get("base_event", "")).strip()
        if not base:
            raise ScriptOutputError("the derived event needs a base event")
        blocks.append(
            _monitor_block(
                base,
                _conditions_for_monitor(conditions, once_guard),
                ["inc_event_counter %s 1" % name],
                once_guard,
                "derived event producer %s" % name,
            )
        )
        blocks.append(carrier_consumer)
    elif mode == "native":
        if source in {"state", "both"}:
            _check_script_conditions(draft, condition_requirements, available_tokens)
            context = str(draft.get("context", "global"))
            driver = _DRIVER_EVENTS.get(context, "NewTurnStart")
            blocks.append(
                _monitor_block(
                    driver,
                    _conditions_for_monitor(conditions, once_guard),
                    ["inc_event_counter %s 1" % name],
                    once_guard,
                    "state-evaluated event producer %s" % name,
                )
            )
        if source in {"script", "state", "both"}:
            blocks.append(carrier_consumer)
        if source == "native_hook":
            blocks.append(
                _monitor_block(
                    name,
                    [],
                    action_lines,
                    None,
                    "native-hook event %s (requires the compiled branch)" % name,
                )
            )
        if source not in {"script", "state", "both", "native_hook"}:
            raise ScriptOutputError("unknown trigger source %r" % source)
    else:
        raise ScriptOutputError("unknown event kind %r" % mode)

    header = [
        "; M2TW Build Manager generated event output: %s" % name,
        "; Port: %s" % draft.get("port", "?"),
        "; Mode: %s / %s" % (mode, source or "derived"),
    ]
    if mode == "derived" or (
        mode == "native" and source in {"script", "state", "both"}
    ):
        header.append(
            "; The event is carried by event counter %s; scripts can raise it with "
            "inc_event_counter %s 1." % (name, name)
        )
    if mode == "native" and source == "native_hook":
        header.append(
            "; Native-hook actions also run in the compiled hook; this monitor may "
            "duplicate them if both paths are enabled."
        )
    if once:
        header.append("; Once guard: saved event counter %s" % once_guard)
    body: list[str] = header + [""]
    if declarations:
        body += declarations + [""]
    for index, block in enumerate(blocks):
        if index:
            body.append("")
        body += block
    body.append("")
    return "\n".join(body)


def _plugin_condition_expression(
    conditions: list[str], mode: str, language: str
) -> str:
    fn = "game.evaluateCondition" if language == "squirrel" else "M2TWEOP.condition"
    if not conditions:
        return "true"
    calls = ["%s(%s)" % (fn, json.dumps(text)) for text in conditions]
    if mode == "any":
        return "(" + " || ".join(calls) + ")" if language == "squirrel" else (
            "(" + " or ".join(calls) + ")"
        )
    return " && ".join(calls) if language == "squirrel" else " and ".join(calls)


def _check_plugin_conditions(
    draft: dict[str, Any], condition_requirements: dict[str, str] | None
) -> None:
    if not condition_requirements:
        return
    for condition in draft.get("conditions") or []:
        name = str(condition.get("condition", "")).strip()
        requirements = condition_requirements.get(name, "")
        if requirement_groups(requirements):
            raise ScriptOutputError(
                "plugin conditions must be context-free: %s requires %s. "
                "Use campaign-script output for event-dependent conditions."
                % (name, requirements.strip())
            )


def plugin_module(
    draft: dict[str, Any],
    language: str,
    condition_requirements: dict[str, str] | None = None,
) -> str:
    """Return the generated Squirrel or EOP-Lua event module source."""
    lang = "squirrel" if language in {"squirrel", "sq"} else "lua"
    name = _name(draft)
    slug = snake_case(name)
    mode = str(draft.get("kind", "native"))
    source = str(draft.get("trigger_source", ""))
    once = bool(draft.get("once"))
    actions = list(draft.get("actions") or [])
    action_emitter = squirrel_action if lang == "squirrel" else lua_action
    emitted_actions: list[str] = []
    for index, action in enumerate(actions, 1):
        lines = action_emitter(action)
        if lines is None:
            raise ScriptOutputError(
                "action %d (%s) has no %s plugin emitter; use C++ branch "
                "insertion or a supported action"
                % (index, action.get("action", ""), lang)
            )
        emitted_actions.extend(lines)

    conditions = _conditions(draft)
    producer_mode = mode == "derived" or (
        mode == "native" and source in {"state", "both"}
    )
    carrier_mode = mode == "derived" or (
        mode == "native" and source in {"script", "state", "both"}
    )
    if producer_mode:
        _check_plugin_conditions(draft, condition_requirements)
    else:
        conditions = []
    guard = ("%s_fired" % slug) if once and producer_mode else None
    condition_mode = str(draft.get("condition_mode", "all"))
    comment = "//" if lang == "squirrel" else "--"
    condition_fn = (
        "game.evaluateCondition" if lang == "squirrel" else "M2TWEOP.condition"
    )

    lines: list[str] = [
        "%s M2TW Build Manager generated event module: %s" % (comment, name),
        "%s Event mode: %s / %s" % (comment, mode, source or "derived"),
    ]
    if carrier_mode:
        lines.append(
            "%s Events are carried by event counter %s; scripts can raise it with "
            "inc_event_counter %s 1." % (comment, name, name)
        )
    if mode == "native" and source == "native_hook":
        lines.append(
            "%s Native-hook actions also run in the compiled hook; this plugin may "
            "duplicate them if both paths are enabled." % comment
        )
    if producer_mode and conditions:
        lines.append("%s Conditions are evaluated by %s." % (comment, condition_fn))
    if guard:
        lines.append("%s Once guard: saved event counter %s" % (comment, guard))
    if lang == "squirrel":
        lines += [
            'let events = require("game.events")',
            "",
        ]

    def join_expr(left: str, right: str, operator_and: bool) -> str:
        if lang == "squirrel":
            return "%s %s %s" % (left, "&&" if operator_and else "||", right)
        return "%s %s %s" % (left, "and" if operator_and else "or", right)

    def producer_condition_expr() -> str:
        expr = _plugin_condition_expression(conditions, condition_mode, lang)
        if guard:
            guard_expr = "%s(\"I_EventCounter %s == 0\")" % (
                condition_fn, guard
            )
            if condition_mode == "any" and conditions:
                expr = "(" + expr + ")"
            return join_expr(expr, guard_expr, True)
        return expr

    def plugin_call(command: str, args: str) -> str:
        if lang == "squirrel":
            return "game.runScriptCommand(%s, %s);" % (
                json.dumps(command), json.dumps(args)
            )
        return "M2TWEOP.scriptCommand(%s, %s)" % (
            json.dumps(command), json.dumps(args)
        )

    def handler(
        event: str,
        *,
        check_conditions: bool,
        body: list[str],
        counter_filter: bool = False,
    ) -> list[str]:
        expr = producer_condition_expr() if check_conditions else "true"
        if lang == "squirrel":
            out = ['events.on(%s, function(eventData) {' % json.dumps(event)]
            if counter_filter:
                out.append(
                    "    if (eventData.eventCounter != %s) return;" % json.dumps(name)
                )
            if expr != "true":
                out.append("    if (!(%s)) return;" % expr)
            out.extend("    " + line for line in body)
            out.append("});")
            return out
        out = ["function on%s(eventData)" % event]
        if counter_filter:
            out.append(
                "    if eventData.eventCounter ~= %s then return end" % json.dumps(name)
            )
        if expr != "true":
            out.append("    if not (%s) then return end" % expr)
        out.extend("    " + line for line in body)
        out.append("end")
        return out

    consumer = handler(
        "EventCounter", check_conditions=False, body=emitted_actions, counter_filter=True
    )
    if mode == "derived":
        base = str(draft.get("base_event", "")).strip()
        if not base:
            raise ScriptOutputError("the derived event needs a base event")
        if base == "EventCounter":
            raise ScriptOutputError(
                "a derived plugin event cannot use EventCounter as its base event"
            )
        producer_body = [plugin_call("inc_event_counter", "%s 1" % name)]
        if guard:
            producer_body = [plugin_call("set_event_counter", "%s 1" % guard)] + producer_body
        lines += handler(
            base, check_conditions=True, body=producer_body
        )
        lines += consumer
    elif mode == "native":
        if source in {"script", "state", "both"}:
            lines += consumer
        if source in {"state", "both"}:
            context = str(draft.get("context", "global"))
            driver = _DRIVER_EVENTS.get(context, "NewTurnStart")
            producer_body = [plugin_call("inc_event_counter", "%s 1" % name)]
            if guard:
                producer_body = [
                    plugin_call("set_event_counter", "%s 1" % guard)
                ] + producer_body
            lines += handler(
                driver, check_conditions=True, body=producer_body
            )
        if source == "native_hook":
            lines += handler(
                name, check_conditions=False, body=emitted_actions
            )
        if source not in {"script", "state", "both", "native_hook"}:
            raise ScriptOutputError("unknown trigger source %r" % source)
    else:
        raise ScriptOutputError("unknown event kind %r" % mode)
    lines.append("")
    return "\n".join(lines)
