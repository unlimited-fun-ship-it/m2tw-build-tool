#!/usr/bin/env python3
"""Headless, agent-friendly interface to the Modding-tab engines.

No PyQt import is required.  The command can inspect the curated hook/action
catalog, validate a small JSON event draft, render campaign/plugin output,
commit a native-hook event into branch source, or deploy generated mod files.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import Any

if __package__ in (None, ""):
    repo_root = Path(__file__).resolve().parents[2]
    if str(repo_root) not in sys.path:
        sys.path.insert(0, str(repo_root))

from gui.m2tw_build_manager import paths  # noqa: E402
from gui.m2tw_build_manager.action_library import (  # noqa: E402
    ACTION_SPECS,
    action_requirements,
    validate_action,
)
from gui.m2tw_build_manager.condition_add import (  # noqa: E402
    add_condition_to_branch,
    normalise_condition_draft,
)
from gui.m2tw_build_manager.condition_rules import (  # noqa: E402
    available_tokens_for_context,
    available_tokens_for_exports,
    missing_requirement,
)
from gui.m2tw_build_manager.data_edit import (  # noqa: E402
    apply_data_operations,
)
from gui.m2tw_build_manager.edb_condition_add import (  # noqa: E402
    add_edb_condition_to_branch,
    normalise_edb_condition_draft,
)
from gui.m2tw_build_manager.event_source import (  # noqa: E402
    EventSourceError,
    apply_event_to_branch,
)
from gui.m2tw_build_manager.hook_templates import HOOK_TEMPLATES  # noqa: E402
from gui.m2tw_build_manager.mod_deploy import deploy_event  # noqa: E402
from gui.m2tw_build_manager.script_command_add import (  # noqa: E402
    add_command_to_branch,
    normalise_command_draft,
)
from gui.m2tw_build_manager.script_output import (  # noqa: E402
    ScriptOutputError,
    campaign_script_block,
    plugin_module,
)
from gui.m2tw_build_manager.squirrel_api_add import (  # noqa: E402
    add_squirrel_api_to_branch,
    normalise_squirrel_api_draft,
)
from gui.m2tw_build_manager.trigger_data import (  # noqa: E402
    apply_trigger_to_mod,
    normalise_trigger_draft,
    render_trigger_block,
)

_NAME_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
_VOCAB_PATH = Path(__file__).with_name("modding_vocab.json")
_VOCAB: dict[str, Any] | None = None
_PORT_ALIASES = {
    "rex": "rex",
    "rtw": "rex",
    "rome": "rex",
    "m2ex": "m2ex",
    "m2": "m2ex",
    "m2tw": "m2ex",
    "medieval2": "m2ex",
}


def _repo_root() -> Path:
    return paths.repo_dir()


def _vocab() -> dict[str, Any]:
    global _VOCAB
    if _VOCAB is None:
        _VOCAB = json.loads(_VOCAB_PATH.read_text(encoding="utf-8"))
    return _VOCAB


def _port_data(port: str) -> dict[str, Any]:
    for entry in _vocab().get("ports", []):
        if entry.get("key") == port:
            return entry
    raise ValueError("unknown port %r" % port)


def _events(port: str) -> dict[str, dict[str, Any]]:
    return {e["name"]: e for e in _port_data(port).get("events", [])}


def _conditions(port: str) -> dict[str, dict[str, Any]]:
    return {c["name"]: c for c in _port_data(port).get("conditions", [])}


def _condition_requirements(port: str) -> dict[str, str]:
    return {
        name: str(entry.get("requirements", ""))
        for name, entry in _conditions(port).items()
    }


def _parse_ports(text: str) -> list[str]:
    ports: list[str] = []
    for token in re.split(r"[\s,]+", str(text or "").strip().lower()):
        if not token:
            continue
        if token in {"both", "all"}:
            ports.extend(["m2ex", "rex"])
            continue
        port = _PORT_ALIASES.get(token)
        if port is None:
            raise ValueError("unknown port %r (use rex, m2ex, or both)" % token)
        ports.append(port)
    result = list(dict.fromkeys(ports))
    if not result:
        raise ValueError("choose at least one port: rex, m2ex, or both")
    return result


def _draft_ports(draft: dict[str, Any], override: str | None) -> list[str]:
    if override:
        return _parse_ports(override)
    raw = draft.get("ports")
    if isinstance(raw, (list, tuple)):
        return _parse_ports(",".join(str(item) for item in raw))
    if draft.get("port"):
        return _parse_ports(str(draft["port"]))
    raise ValueError("specify --port/--ports or set 'port' in the draft")


def _single_port(draft: dict[str, Any], override: str | None) -> str:
    ports = _draft_ports(draft, override)
    if len(ports) != 1:
        raise ValueError("this command needs one port; pass --port rex|m2ex")
    return ports[0]


def _normalise_draft(data: dict[str, Any]) -> dict[str, Any]:
    draft = dict(data)
    draft["kind"] = str(draft.get("kind", "native")).strip() or "native"
    draft["name"] = str(draft.get("name", "")).strip()
    if draft.get("hook") and not draft.get("hook_template"):
        draft["hook_template"] = str(draft["hook"])
    if draft.get("base") and not draft.get("base_event"):
        draft["base_event"] = str(draft["base"])
    draft["conditions"] = []
    for item in data.get("conditions") or []:
        if isinstance(item, str):
            draft["conditions"].append(
                {"condition": item.strip(), "arguments": ""}
            )
        elif isinstance(item, dict):
            draft["conditions"].append(
                {
                    "condition": str(item.get("condition", "")).strip(),
                    "arguments": str(item.get("arguments", "")).strip(),
                }
            )
    draft["condition_mode"] = str(
        draft.get("condition_mode", "all")
    ).strip() or "all"
    draft["once"] = bool(draft.get("once"))
    draft["actions"] = []
    for item in data.get("actions") or []:
        if not isinstance(item, dict):
            continue
        action = dict(item)
        action["action"] = str(
            action.get("action", "set_event_counter")
        )
        if "counter" not in action and "text1" in action:
            action["counter"] = action["text1"]
        if "extra" not in action and "text2" in action:
            action["extra"] = action["text2"]
        action.setdefault("counter", "")
        action.setdefault("extra", "")
        action.setdefault("value", 0)
        draft["actions"].append(action)
    if draft["kind"] == "native":
        if not draft.get("trigger_source") and draft.get("hook_template"):
            draft["trigger_source"] = "native_hook"
        source = str(draft.get("trigger_source", "native_hook"))
        draft["trigger_source"] = source
        if source == "native_hook":
            hook = HOOK_TEMPLATES.get(str(draft.get("hook_template", "")))
            if hook:
                draft["context"] = hook["context"].lower()
        else:
            draft["context"] = str(draft.get("context", "global")).lower()
    return draft


def _available_tokens(draft: dict[str, Any], port: str) -> set[str]:
    if draft.get("kind") == "derived":
        base = _events(port).get(str(draft.get("base_event", "")))
        return available_tokens_for_exports((base or {}).get("exports", []))
    if (
        draft.get("kind") == "native"
        and draft.get("trigger_source") == "native_hook"
    ):
        hook = HOOK_TEMPLATES.get(str(draft.get("hook_template", "")))
        context = hook["context"].lower() if hook else "global"
        return available_tokens_for_context(context)
    return available_tokens_for_context(str(draft.get("context", "global")))


def _format_content(draft: dict[str, Any], fmt: str, port: str) -> str:
    output_draft = dict(draft)
    output_draft["port"] = port
    requirements = _condition_requirements(port)
    available = _available_tokens(draft, port)
    if fmt == "campaign":
        return campaign_script_block(
            output_draft,
            condition_requirements=requirements,
            available_tokens=available,
        )
    return plugin_module(
        output_draft,
        fmt,
        condition_requirements=requirements,
    )


def _validate(
    data: dict[str, Any], ports: list[str], fmt: str | None = None
) -> tuple[list[str], list[str], dict[str, Any]]:
    draft = _normalise_draft(data)
    errors: list[str] = []
    warnings: list[str] = []
    name = draft.get("name", "")
    if not name or not _NAME_RE.match(name):
        errors.append(
            "the event needs a name made of letters, digits, and underscores"
        )
    if draft.get("kind") not in {"native", "derived"}:
        errors.append("kind must be 'native' or 'derived'")
    for port in ports:
        existing = _events(port)
        if name and name in existing:
            errors.append("%s already exists as an engine event in %s" % (name, port))

    kind = draft.get("kind")
    source = draft.get("trigger_source", "")
    if kind == "derived":
        base = str(draft.get("base_event", ""))
        if not base:
            errors.append("a derived event needs base_event")
        for port in ports:
            if base and base not in _events(port):
                errors.append("base event %s does not exist in %s" % (base, port))
    elif kind == "native":
        if source not in {"script", "state", "both", "native_hook"}:
            errors.append(
                "native trigger_source must be script, state, both, or native_hook"
            )
        if source == "native_hook":
            hook_key = str(draft.get("hook_template", ""))
            if hook_key not in HOOK_TEMPLATES:
                errors.append("unknown hook template %r" % hook_key)
            hook = HOOK_TEMPLATES.get(hook_key)
            if hook:
                draft["context"] = hook["context"].lower()
        else:
            if draft.get("context") not in {
                "global", "faction", "settlement", "character",
            }:
                errors.append(
                    "context must be global, faction, settlement, or character"
                )
    if draft.get("condition_mode") not in {"all", "any"}:
        errors.append("condition_mode must be all or any")

    conditions_apply = kind == "derived" or source != "script"
    if source == "script" and draft.get("conditions"):
        warnings.append("conditions are ignored for script-fired native events")
    if conditions_apply:
        for port in ports:
            conditions = _conditions(port)
            available = _available_tokens(draft, port)
            for index, condition in enumerate(draft.get("conditions", []), 1):
                cname = str(condition.get("condition", ""))
                if not cname:
                    errors.append("condition %d has no condition name" % index)
                    continue
                entry = conditions.get(cname)
                if not entry:
                    errors.append(
                        "condition %d (%s) does not exist in %s"
                        % (index, cname, port)
                    )
                    continue
                missing = missing_requirement(
                    str(entry.get("requirements", "")), available
                )
                if missing:
                    warnings.append(
                        "condition %d (%s) in %s needs %s; this event context "
                        "does not provide it"
                        % (index, cname, port, missing)
                    )

    available_actions = _available_tokens(draft, ports[0]) if ports else set()
    for index, action in enumerate(draft.get("actions", []), 1):
        problem = validate_action(action)
        if problem:
            errors.append("action %d %s" % (index, problem))
            continue
        if kind == "native" and source == "native_hook":
            missing = sorted(action_requirements(action) - available_actions)
            if missing:
                errors.append(
                    "action %d (%s) needs %s, which this event context does not provide"
                    % (index, action.get("action", ""), ", ".join(missing))
                )

    if fmt:
        for port in ports:
            try:
                _format_content(draft, fmt, port)
            except (ScriptOutputError, ValueError, KeyError) as exc:
                errors.append("%s output for %s: %s" % (fmt, port, exc))
    return errors, warnings, draft


def _emit(args, payload: dict[str, Any], text: str) -> int:
    if getattr(args, "json", False):
        print(json.dumps(payload, indent=2, ensure_ascii=False))
    else:
        print(text)
    return 0


def _emit_failure(args, message: str, code: int = 2) -> int:
    if getattr(args, "json", False):
        print(json.dumps({"ok": False, "errors": [message]}, indent=2, ensure_ascii=False))
    else:
        print("error: %s" % message, file=sys.stderr)
    return code


def _read_json(path: str) -> Any:
    if path == "-":
        text = sys.stdin.read()
    else:
        text = Path(path).read_text(encoding="utf-8")
    return json.loads(text)


def _read_draft(path: str) -> dict[str, Any]:
    data = _read_json(path)
    if not isinstance(data, dict):
        raise ValueError("draft JSON must be an object")
    return data


def _default_branch_repo() -> Path:
    value = os.environ.get("M2TW_BRANCH_REPO", "").strip()
    if not value:
        try:
            cfg = paths.config_path()
            if cfg.is_file():
                parsed = paths.parse_pipeline_config(cfg.read_text(encoding="utf-8"))
                value = parsed.get("M2TW_BRANCH_REPO", "").strip()
        except OSError:
            value = ""
    if value:
        return Path(value).expanduser()
    return _repo_root() / "clones" / "branch-repo"


def _default_source_url() -> str:
    value = os.environ.get("M2TW_REPO_URL", "").strip()
    if value:
        return value
    try:
        cfg = paths.config_path()
        if cfg.is_file():
            parsed = paths.parse_pipeline_config(cfg.read_text(encoding="utf-8"))
            return parsed.get("M2TW_REPO_URL", "").strip()
    except OSError:
        pass
    return ""


def _config_value(name: str, default: str = "") -> str:
    value = os.environ.get(name, "").strip()
    if value:
        return value
    try:
        cfg = paths.config_path()
        if cfg.is_file():
            parsed = paths.parse_pipeline_config(cfg.read_text(encoding="utf-8"))
            return str(parsed.get(name, default)).strip()
    except OSError:
        pass
    return default


def _expand_setting(value: str) -> str:
    return os.path.expandvars(os.path.expanduser(value.strip()))


def _is_true(value: str) -> bool:
    return value.strip().lower() in {"1", "yes", "true", "on"}


def _game_folder(game: str) -> Path | None:
    key = "M2TW_REX_GAME_DIR" if game == "rex" else "M2TW_M2EX_GAME_DIR"
    configured = _config_value(key)
    root = _config_value("M2TW_INSTALL_ROOT", "$HOME/.local/share/m2tw-builds/installs")
    candidates = []
    if configured:
        candidates.append(Path(_expand_setting(configured)))
    if root:
        candidates.append(Path(_expand_setting(root)) / game)
    exe = "REX.exe" if game == "rex" else "M2EX.exe"
    for candidate in candidates:
        if (candidate / exe).is_file():
            return candidate
    return None


def _helper_tail(text: str, limit: int = 1600) -> str:
    text = text.strip()
    if len(text) <= limit:
        return text
    return text[-limit:]


def _headless_check(
    port: str,
    mod_root: Path,
    mode: str,
    campaign: str,
) -> dict[str, Any]:
    """Run a short or explicit headless smoke check after a deploy.

    ``auto`` uses the existing headless-test configuration and runs the short
    ``menu`` case only when headless tests are enabled for this game.  Missing
    local test infrastructure is a skip, not a deployment failure.
    """
    if mode == "none":
        return {"status": "skipped", "mode": "none", "reason": "disabled by --no-check"}
    auto = mode == "auto"
    if auto:
        if not _is_true(_config_value("M2TW_HEADLESS_TESTS", "0")):
            return {
                "status": "skipped",
                "mode": "auto",
                "reason": "M2TW_HEADLESS_TESTS is not enabled in the launcher config",
            }
        configured_games = _config_value(
            "M2TW_HEADLESS_TEST_GAMES", "rex m2ex"
        ).replace(",", " ").lower().split()
        if port not in configured_games:
            return {
                "status": "skipped",
                "mode": "auto",
                "reason": "the headless test game list excludes %s" % port,
            }
        case = "menu"
    else:
        case = mode
    game_dir = _game_folder(port)
    if game_dir is None:
        result = {
            "status": "skipped" if auto else "error",
            "mode": "auto" if auto else case,
            "game": port,
            "reason": "no installed %s game folder was resolved" % port,
        }
        return result
    helper = Path(
        _expand_setting(
            _config_value(
                "M2TW_GAME_LOAD_TEST_SH",
                str(_repo_root() / "launcher" / "m2tw-game-load-test"),
            )
        )
    )
    if not helper.is_file() or not os.access(helper, os.X_OK):
        return {
            "status": "skipped" if auto else "error",
            "mode": "auto" if auto else case,
            "game": port,
            "reason": "headless test helper is missing or not executable: %s" % helper,
        }
    args = [str(helper), "--test-%s" % case, "--test-game", port,
            "--test-mod", str(mod_root), "--test-json"]
    if case in {"campaign", "all"} and campaign and campaign != "imperial_campaign":
        args += ["--test-campaign-name", campaign]
    completed = subprocess.run(
        args,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=os.environ.copy(),
    )
    parsed: dict[str, Any] = {}
    try:
        parsed = json.loads(completed.stdout)
    except json.JSONDecodeError:
        parsed = {}
    if completed.returncode == 0:
        status = "passed"
    elif completed.returncode == 1:
        status = "failed"
    elif auto:
        # A configured headless environment that cannot start is a skip for
        # the automatic post-deploy smoke check, not a generation error.
        status = "skipped"
        parsed = dict(parsed)
        parsed["setupError"] = True
    else:
        status = "error"
    result = {
        "status": status,
        "mode": "auto" if auto else case,
        "case": case,
        "game": port,
        "gameDir": str(game_dir),
        "reason": (
            _helper_tail(completed.stderr)
            if status in {"skipped", "error"}
            else ""
        ),
        "returncode": completed.returncode,
    }
    if parsed:
        result["summary"] = parsed.get("summary")
        result["results"] = parsed.get("results")
    return result


def _catalog_items(args, items: list[dict[str, Any]], label: str) -> int:
    search = str(getattr(args, "search", "") or "").strip().lower()
    if search:
        filtered = []
        for item in items:
            haystack = "\n".join(str(value) for value in item.values()).lower()
            if search in haystack:
                filtered.append(item)
        items = filtered
    total = len(items)
    limit = int(getattr(args, "limit", 0) or 0)
    if limit > 0:
        items = items[:limit]
    payload = {
        "ok": True,
        "command": "catalog %s" % label,
        "total": total,
        "count": len(items),
        "items": items,
    }
    if getattr(args, "json", False):
        print(json.dumps(payload, indent=2, ensure_ascii=False))
        return 0
    print("%s: %d%s" % (
        label, len(items), " of %d" % total if len(items) != total else ""
    ))
    for item in items:
        line = item.get("key") or item.get("name", "")
        title = item.get("label", "")
        print("  %s — %s" % (line, title))
    return 0


def _cmd_catalog_hooks(args) -> int:
    items = []
    for key, entry in HOOK_TEMPLATES.items():
        items.append({
            "key": key,
            "label": entry["label"],
            "context": entry["context"],
            "description": entry["description"],
        })
    return _catalog_items(args, items, "hooks")


def _cmd_catalog_actions(args) -> int:
    items = []
    for key, spec in ACTION_SPECS.items():
        items.append({
            "key": key,
            "label": spec.label,
            "description": spec.description,
            "text1": spec.text1_label,
            "text2": spec.text2_label,
            "value": spec.value_label,
            "text1_key": "counter",
            "text2_key": "extra",
            "requires": sorted(spec.requires),
        })
    return _catalog_items(args, items, "actions")


def _cmd_catalog_events(args) -> int:
    port = _single_port({}, args.port)
    items = []
    for name, entry in _events(port).items():
        items.append({
            "name": name,
            "label": entry.get("label", ""),
            "description": entry.get("description", ""),
            "exports": entry.get("exports", []),
            "category": entry.get("category", ""),
        })
    return _catalog_items(args, items, "events(%s)" % port)


def _cmd_catalog_conditions(args) -> int:
    port = _single_port({}, args.port)
    items = []
    context_filter = str(getattr(args, "context", "") or "").strip().lower()
    available = (
        available_tokens_for_context(context_filter)
        if context_filter else None
    )
    for name, entry in _conditions(port).items():
        if available is not None:
            if missing_requirement(str(entry.get("requirements", "")), available):
                continue
        items.append({
            "name": name,
            "label": entry.get("label", ""),
            "description": entry.get("description", ""),
            "requirements": entry.get("requirements", ""),
            "parameters": entry.get("parameters", ""),
            "sample": entry.get("sample", ""),
            "category": entry.get("category", ""),
        })
    return _catalog_items(args, items, "conditions(%s)" % port)


def _cmd_validate(args) -> int:
    data = _read_draft(args.draft)
    ports = _draft_ports(data, args.port)
    errors, warnings, draft = _validate(data, ports, args.format)
    payload = {
        "ok": not errors,
        "command": "validate",
        "ports": ports,
        "errors": errors,
        "warnings": warnings,
        "draft": draft,
    }
    if errors:
        if args.json:
            print(json.dumps(payload, indent=2, ensure_ascii=False))
        else:
            for error in errors:
                print("error: %s" % error, file=sys.stderr)
            for warning in warnings:
                print("warning: %s" % warning, file=sys.stderr)
        return 2
    if args.json:
        print(json.dumps(payload, indent=2, ensure_ascii=False))
    else:
        print("OK: %s is valid for %s" % (draft["name"], ", ".join(ports)))
        for warning in warnings:
            print("warning: %s" % warning)
    return 0


def _cmd_render(args) -> int:
    data = _read_draft(args.draft)
    port = _single_port(data, args.port)
    errors, warnings, draft = _validate(data, [port], args.format)
    if errors:
        if args.json:
            print(json.dumps({
                "ok": False, "command": "render", "errors": errors,
                "warnings": warnings,
            }, indent=2, ensure_ascii=False))
        else:
            for error in errors:
                print("error: %s" % error, file=sys.stderr)
        return 2
    content = _format_content(draft, args.format, port)
    if args.json:
        print(json.dumps({
            "ok": True, "command": "render", "port": port,
            "format": args.format, "warnings": warnings, "content": content,
        }, indent=2, ensure_ascii=False))
    else:
        print(content, end="" if content.endswith("\n") else "\n")
    return 0


def _cmd_insert(args) -> int:
    data = _read_draft(args.draft)
    ports = _draft_ports(data, args.ports)
    errors, warnings, draft = _validate(data, ports)
    if draft.get("kind") != "native" or draft.get("trigger_source") != "native_hook":
        errors.append(
            "branch insertion requires kind=native and trigger_source=native_hook"
        )
    if errors:
        if args.json:
            print(json.dumps({
                "ok": False, "command": "insert", "errors": errors,
                "warnings": warnings,
            }, indent=2, ensure_ascii=False))
        else:
            for error in errors:
                print("error: %s" % error, file=sys.stderr)
        return 2
    repo = Path(args.branch_repo).expanduser() if args.branch_repo else _default_branch_repo()
    source_url = args.source_url if args.source_url is not None else _default_source_url()
    try:
        result = apply_event_to_branch(
            draft,
            repo,
            args.branch,
            remote_only=args.remote_only,
            source_url=source_url,
            ports=ports,
        )
    except (EventSourceError, OSError) as exc:
        return _emit_failure(args, str(exc), 3)
    payload = {
        "ok": True,
        "command": "insert",
        "branch": result.branch,
        "commit": result.commit,
        "ports": list(result.ports),
        "files": [str(path) for path in result.files],
        "created_local": result.created_local,
        "used_existing_worktree": result.used_existing_worktree,
        "warnings": warnings,
    }
    if args.json:
        print(json.dumps(payload, indent=2, ensure_ascii=False))
    else:
        print("Committed %s to %s (%s)" % (
            draft["name"], result.branch, result.commit[:10]
        ))
        for path in result.files:
            print("  %s" % path)
    return 0


def _cmd_deploy(args) -> int:
    data = _read_draft(args.draft)
    port = _single_port(data, args.port)
    errors, warnings, draft = _validate(data, [port], args.format)
    if errors:
        if args.json:
            print(json.dumps({
                "ok": False, "command": "deploy", "errors": errors,
                "warnings": warnings,
            }, indent=2, ensure_ascii=False))
        else:
            for error in errors:
                print("error: %s" % error, file=sys.stderr)
        return 2
    try:
        result = deploy_event(
            draft,
            Path(args.mod_root).expanduser(),
            args.format,
            campaign_name=args.campaign,
            condition_requirements=_condition_requirements(port),
            available_tokens=_available_tokens(draft, port),
        )
    except Exception as exc:
        return _emit_failure(args, str(exc), 3)
    payload = {
        "ok": True,
        "command": "deploy",
        "port": port,
        "format": args.format,
        "files": [str(path) for path in result.files],
        "warnings": warnings + list(result.warnings),
    }
    if args.json:
        print(json.dumps(payload, indent=2, ensure_ascii=False))
    else:
        print("Wrote %d files:" % len(result.files))
        for path in result.files:
            print("  %s" % path)
        for warning in result.warnings:
            print("warning: %s" % warning)
    return 0


def _print_command_errors(args, command: str, errors: list[str],
                          warnings: list[str] | None = None, code: int = 2) -> int:
    warnings = warnings or []
    if args.json:
        print(json.dumps({
            "ok": False, "command": command,
            "errors": errors, "warnings": warnings,
        }, indent=2, ensure_ascii=False))
    else:
        for error in errors:
            print("error: %s" % error, file=sys.stderr)
        for warning in warnings:
            print("warning: %s" % warning, file=sys.stderr)
    return code


def _branch_arguments(args) -> tuple[Path, str]:
    repo = Path(args.branch_repo).expanduser() if args.branch_repo else _default_branch_repo()
    source_url = args.source_url if args.source_url is not None else _default_source_url()
    return repo, source_url


def _source_result(args, command: str, result, ports: list[str],
                   warnings: list[str] | None = None) -> int:
    payload = {
        "ok": True,
        "command": command,
        "branch": result.branch,
        "commit": result.commit,
        "files": [str(path) for path in result.files],
        "ports": ports,
        "created_local": result.created_local,
        "used_existing_worktree": result.used_existing_worktree,
        "warnings": warnings or [],
    }
    if args.json:
        print(json.dumps(payload, indent=2, ensure_ascii=False))
    else:
        print("Committed to %s (%s)" % (result.branch, result.commit[:10]))
        for path in result.files:
            print("  %s" % path)
    return 0


def _cmd_add_condition(args) -> int:
    data = _read_draft(args.draft)
    ports = _draft_ports(data, args.ports)
    errors: list[str] = []
    warnings: list[str] = []
    try:
        spec = normalise_condition_draft(data)
    except ValueError as exc:
        return _print_command_errors(args, "add condition", [str(exc)])
    for port in ports:
        if spec["name"] in _conditions(port):
            errors.append(
                "condition token %s already exists in %s" % (spec["name"], port)
            )
    if errors:
        return _print_command_errors(args, "add condition", errors, warnings)
    repo, source_url = _branch_arguments(args)
    try:
        result = add_condition_to_branch(
            data, repo, args.branch, ports=ports,
            remote_only=args.remote_only, source_url=source_url,
        )
    except Exception as exc:
        return _emit_failure(args, str(exc), 3)
    return _source_result(args, "add condition", result, ports, warnings)


def _cmd_add_edb_condition(args) -> int:
    data = _read_draft(args.draft)
    ports = _draft_ports(data, args.ports)
    try:
        normalise_edb_condition_draft(data)
    except ValueError as exc:
        return _print_command_errors(args, "add edb-condition", [str(exc)])
    repo, source_url = _branch_arguments(args)
    try:
        result = add_edb_condition_to_branch(
            data, repo, args.branch, ports=ports,
            remote_only=args.remote_only, source_url=source_url,
        )
    except Exception as exc:
        return _emit_failure(args, str(exc), 3)
    return _source_result(args, "add edb-condition", result, ports)


def _cmd_add_script_command(args) -> int:
    data = _read_draft(args.draft)
    ports = _draft_ports(data, args.ports)
    try:
        normalise_command_draft(data)
    except ValueError as exc:
        return _print_command_errors(args, "add script-command", [str(exc)])
    repo, source_url = _branch_arguments(args)
    try:
        result = add_command_to_branch(
            data, repo, args.branch, ports=ports,
            remote_only=args.remote_only, source_url=source_url,
        )
    except Exception as exc:
        return _emit_failure(args, str(exc), 3)
    return _source_result(args, "add script-command", result, ports)


def _cmd_add_squirrel_api(args) -> int:
    data = _read_draft(args.draft)
    ports = _draft_ports(data, args.ports)
    try:
        normalise_squirrel_api_draft(data)
    except ValueError as exc:
        return _print_command_errors(args, "add squirrel-api", [str(exc)])
    repo, source_url = _branch_arguments(args)
    try:
        result = add_squirrel_api_to_branch(
            data, repo, args.branch, ports=ports,
            remote_only=args.remote_only, source_url=source_url,
        )
    except Exception as exc:
        return _emit_failure(args, str(exc), 3)
    return _source_result(args, "add squirrel-api", result, ports)


def _cmd_add_trigger(args) -> int:
    data = _read_draft(args.draft)
    ports = _draft_ports(data, args.port)
    errors: list[str] = []
    warnings: list[str] = []
    try:
        spec = normalise_trigger_draft(data)
    except ValueError as exc:
        return _print_command_errors(args, "add trigger", [str(exc)])
    for port in ports:
        events = _events(port)
        event = events.get(spec["when_to_test"])
        if event is None:
            message = (
                "when_to_test %s does not exist as an engine event in %s"
                % (spec["when_to_test"], port)
            )
            if args.allow_unknown_events:
                warnings.append(message + " (allowed by --allow-unknown-events)")
                continue
            errors.append(message)
            continue
        available = available_tokens_for_exports(event.get("exports", []))
        conditions = _conditions(port)
        for condition in spec["conditions"]:
            cname = str(condition["condition"])
            entry = conditions.get(cname)
            if not entry:
                message = "condition %s does not exist in %s" % (cname, port)
                if args.allow_unknown_conditions:
                    warnings.append(message + " (allowed by --allow-unknown-conditions)")
                else:
                    errors.append(message)
                continue
            missing = missing_requirement(str(entry.get("requirements", "")), available)
            if missing:
                warnings.append(
                    "condition %s in %s needs %s; the %s event does not provide it"
                    % (cname, port, missing, spec["when_to_test"])
                )
    if errors:
        return _print_command_errors(args, "add trigger", errors, warnings)
    try:
        result, trigger_warnings = apply_trigger_to_mod(
            data, Path(args.mod_root).expanduser(), dry_run=args.dry_run
        )
    except Exception as exc:
        return _emit_failure(args, str(exc), 3)
    payload = {
        "ok": True,
        "command": "add trigger",
        "mode": "dry-run" if args.dry_run else "written",
        "files": [str(path) for path in result.files],
        "changes": result.changes,
        "warnings": warnings + trigger_warnings,
        "block": render_trigger_block(data),
    }
    if args.json:
        print(json.dumps(payload, indent=2, ensure_ascii=False))
    else:
        print("Trigger %s %s" % (spec["name"], "previewed" if args.dry_run else "appended"))
        for warning in payload["warnings"]:
            print("warning: %s" % warning)
    return 0


def _cmd_edit_data(args) -> int:
    data = _read_json(args.patch)
    if isinstance(data, dict):
        operations = data.get("operations")
        campaign = str(data.get("campaign", args.campaign))
    else:
        operations = data
        campaign = args.campaign
    try:
        result = apply_data_operations(
            Path(args.mod_root).expanduser(), operations,
            default_campaign=campaign, dry_run=args.dry_run,
        )
    except Exception as exc:
        return _emit_failure(args, str(exc), 3)
    payload = {
        "ok": True,
        "command": "edit-data",
        "mode": "dry-run" if args.dry_run else "written",
        "files": [str(path) for path in result.files],
        "changes": result.changes,
        "warnings": result.warnings,
    }
    if args.json:
        print(json.dumps(payload, indent=2, ensure_ascii=False))
    else:
        print("Data edit %s (%d files):" % (
            "previewed" if args.dry_run else "written", len(result.files)
        ))
        for path in result.files:
            print("  %s" % path)
    return 0


def _cmd_apply(args) -> int:
    data = _read_draft(args.draft)
    port = _single_port(data, args.port)
    errors, warnings, draft = _validate(data, [port], args.format)
    if errors:
        if args.json:
            print(json.dumps({
                "ok": False, "command": "apply", "errors": errors,
                "warnings": warnings,
            }, indent=2, ensure_ascii=False))
        else:
            for error in errors:
                print("error: %s" % error, file=sys.stderr)
        return 2
    if not args.mod_root:
        content = _format_content(draft, args.format, port)
        payload = {
            "ok": True,
            "command": "apply",
            "mode": "preview",
            "port": port,
            "format": args.format,
            "warnings": warnings,
            "files": [],
            "content": content,
            "check": {
                "status": "skipped",
                "mode": "none",
                "reason": "no --mod-root given; preview only",
            },
        }
        if args.json:
            print(json.dumps(payload, indent=2, ensure_ascii=False))
        else:
            print(content, end="" if content.endswith("\n") else "\n")
        return 0
    mod_root = Path(args.mod_root).expanduser()
    try:
        result = deploy_event(
            draft,
            mod_root,
            args.format,
            campaign_name=args.campaign,
            condition_requirements=_condition_requirements(port),
            available_tokens=_available_tokens(draft, port),
        )
    except Exception as exc:
        return _emit_failure(args, str(exc), 3)
    check = _headless_check(port, mod_root, args.check, args.campaign)
    ok = check.get("status") in {"passed", "skipped"}
    payload = {
        "ok": ok,
        "command": "apply",
        "mode": "deploy",
        "port": port,
        "format": args.format,
        "warnings": warnings + list(result.warnings),
        "files": [str(path) for path in result.files],
        "check": check,
    }
    if args.json:
        print(json.dumps(payload, indent=2, ensure_ascii=False))
    else:
        print("Wrote %d files:" % len(result.files))
        for path in result.files:
            print("  %s" % path)
        print("headless check: %s" % check.get("status"))
        if check.get("reason"):
            print("  %s" % check["reason"])
        for warning in payload["warnings"]:
            print("warning: %s" % warning)
    return 0 if ok else 1


def build_parser() -> argparse.ArgumentParser:
    version, _source = paths.tool_version_details()
    parser = argparse.ArgumentParser(
        prog="m2tw-modding",
        description=(
            "Headless Modding-tab interface for REX/M2EX: inspect the curated "
            "event vocabulary, validate a small JSON draft, render campaign/"
            "plugin output, insert native events into branches, generate advanced "
            "engine definitions and data edits, deploy mod files, and optionally "
            "run a headless smoke check."
        ),
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=(
            "Example workflow:\n"
            "  m2tw-modding catalog hooks --json\n"
            "  m2tw-modding catalog actions --json\n"
            "  m2tw-modding validate event.json --port both --json\n"
            "  m2tw-modding render event.json --format campaign --port rex\n"
            "  m2tw-modding insert event.json --branch my-branch --ports both --json\n"
            "  m2tw-modding apply event.json --mod-root /path/to/mod --no-check\n"
            "  m2tw-modding apply event.json --mod-root /path/to/mod --check menu\n"
            "  m2tw-modding add trigger trigger.json --mod-root /path/to/mod\n"
            "  m2tw-modding edit-data patch.json --mod-root /path/to/mod --dry-run\n"
            "Advanced: m2tw-modding add --help (condition, edb-condition, script-command, squirrel-api, trigger).\n"
            "JSON output is the default; pass --text for human-readable output.\n"
            "Draft JSON example:\n"
            "  {\"name\":\"MyEvent\",\"kind\":\"native\",\"port\":\"rex\","
            "\"trigger_source\":\"native_hook\",\"hook\":\"faction_turn_start\","
            "\"conditions\":[\"FactionIsLocal\"],"
            "\"actions\":[{\"action\":\"set_event_counter\",\"counter\":\"my_event\",\"value\":1}]}\n"
        ),
    )
    parser.add_argument(
        "--version", action="version",
        version="%(prog)s (M2TW Build Tool " + version + ")",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    catalog = sub.add_parser("catalog", help="list curated hooks/actions or engine vocabulary")
    catsub = catalog.add_subparsers(dest="catalog_command", required=True)

    def add_common(p):
        group = p.add_mutually_exclusive_group()
        group.add_argument(
            "--json", dest="json", action="store_true", default=True,
            help="JSON output (default)",
        )
        group.add_argument(
            "--text", dest="json", action="store_false",
            help="human-readable output instead of JSON",
        )

    p = catsub.add_parser("hooks", help="reviewed native-hook templates")
    add_common(p)
    p.add_argument("--search", default="")
    p.add_argument("--limit", type=int, default=0)
    p.set_defaults(func=_cmd_catalog_hooks)

    p = catsub.add_parser("actions", help="curated action library")
    add_common(p)
    p.add_argument("--search", default="")
    p.add_argument("--limit", type=int, default=0)
    p.set_defaults(func=_cmd_catalog_actions)

    p = catsub.add_parser("events", help="engine events (use --search to keep output small)")
    add_common(p)
    p.add_argument("--port", required=True, help="rex or m2ex")
    p.add_argument("--search", default="")
    p.add_argument("--limit", type=int, default=30)
    p.set_defaults(func=_cmd_catalog_events)

    p = catsub.add_parser("conditions", help="engine conditions (use --search to keep output small)")
    add_common(p)
    p.add_argument("--port", required=True, help="rex or m2ex")
    p.add_argument("--search", default="")
    p.add_argument("--context", default="",
                   help="filter to conditions usable in global/faction/settlement/character")
    p.add_argument("--limit", type=int, default=30)
    p.set_defaults(func=_cmd_catalog_conditions)

    p = sub.add_parser("validate", help="validate a draft and optional output format")
    p.add_argument("draft", help="JSON draft path, or - for stdin")
    p.add_argument("--port", default=None, help="rex, m2ex, or both")
    p.add_argument("--format", choices=("campaign", "squirrel", "lua"), default=None)
    add_common(p)
    p.set_defaults(func=_cmd_validate)

    p = sub.add_parser("render", help="render campaign or plugin output to stdout")
    p.add_argument("draft", help="JSON draft path, or - for stdin")
    p.add_argument("--format", choices=("campaign", "squirrel", "lua"), required=True)
    p.add_argument("--port", default=None, help="rex or m2ex")
    add_common(p)
    p.set_defaults(func=_cmd_render)

    p = sub.add_parser("insert", help="insert a native-hook event into a branch")
    p.add_argument("draft", help="JSON draft path, or - for stdin")
    p.add_argument("--branch", required=True)
    p.add_argument("--ports", default=None,
                   help="rex, m2ex, or both (defaults to the draft port)")
    p.add_argument("--branch-repo", default=None)
    p.add_argument("--source-url", default=None)
    p.add_argument("--remote-only", action="store_true")
    add_common(p)
    p.set_defaults(func=_cmd_insert)

    def add_branch_options(p):
        p.add_argument("draft", help="JSON draft path, or - for stdin")
        p.add_argument("--branch", required=True)
        p.add_argument("--ports", default=None,
                       help="rex, m2ex, or both (defaults to the draft port)")
        p.add_argument("--branch-repo", default=None)
        p.add_argument("--source-url", default=None)
        p.add_argument("--remote-only", action="store_true")
        add_common(p)

    add = sub.add_parser("add", help="add engine definitions or trait/ancillary trigger data")
    addsub = add.add_subparsers(dest="add_command", required=True)

    p = addsub.add_parser("condition", help="add a new CONDITION class (also usable by trait/ancillary triggers)")
    add_branch_options(p)
    p.set_defaults(func=_cmd_add_condition)

    p = addsub.add_parser("edb-condition", help="add a new EDB SETTLEMENT_CONDITION class")
    add_branch_options(p)
    p.set_defaults(func=_cmd_add_edb_condition)

    p = addsub.add_parser("script-command", help="add a new campaign-script COMMAND/TOKEN")
    add_branch_options(p)
    p.set_defaults(func=_cmd_add_script_command)

    p = addsub.add_parser("squirrel-api", help="add a new Squirrel accessor API binding")
    add_branch_options(p)
    p.set_defaults(func=_cmd_add_squirrel_api)

    p = addsub.add_parser("trigger", help="append a trait/ancillary trigger block to mod data")
    p.add_argument("draft", help="JSON draft path, or - for stdin")
    p.add_argument("--mod-root", required=True)
    p.add_argument("--port", default=None, help="rex, m2ex, or both")
    p.add_argument("--dry-run", action="store_true")
    p.add_argument("--allow-unknown-events", action="store_true",
                   help="warn instead of rejecting engine events absent from the generated catalog")
    p.add_argument("--allow-unknown-conditions", action="store_true",
                   help="warn instead of rejecting engine conditions absent from the generated catalog")
    add_common(p)
    p.set_defaults(func=_cmd_add_trigger)

    p = sub.add_parser("edit-data", help="apply explicit text/binary edits to a mod's data files")
    p.add_argument("patch", help="JSON patch object/list path, or - for stdin")
    p.add_argument("--mod-root", required=True)
    p.add_argument("--campaign", default="imperial_campaign")
    p.add_argument("--dry-run", action="store_true")
    add_common(p)
    p.set_defaults(func=_cmd_edit_data)

    p = sub.add_parser("deploy", help="write campaign/plugin files into a mod folder")
    p.add_argument("draft", help="JSON draft path, or - for stdin")
    p.add_argument("--format", choices=("campaign", "squirrel", "lua"), required=True)
    p.add_argument("--mod-root", required=True)
    p.add_argument("--campaign", default="imperial_campaign")
    p.add_argument("--port", default=None, help="rex or m2ex")
    add_common(p)
    p.set_defaults(func=_cmd_deploy)

    p = sub.add_parser(
        "apply",
        help="validate, generate, deploy, and headless-check in one command",
    )
    p.add_argument("draft", help="JSON draft path, or - for stdin")
    p.add_argument("--format", choices=("campaign", "squirrel", "lua"),
                   default="campaign")
    p.add_argument("--mod-root", default=None,
                   help="mod folder to write into; omit to preview only")
    p.add_argument("--campaign", default="imperial_campaign")
    p.add_argument("--port", default=None, help="rex or m2ex")
    check_group = p.add_mutually_exclusive_group()
    check_group.add_argument(
        "--check", choices=("auto", "menu", "campaign", "battle", "all", "none"),
        default="auto",
        help="headless check after deploy (default auto: short menu smoke if configured)",
    )
    check_group.add_argument(
        "--no-check", dest="check", action="store_const", const="none",
        help="do not run a headless check",
    )
    add_common(p)
    p.set_defaults(func=_cmd_apply)
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return int(args.func(args))
    except (ValueError, OSError, json.JSONDecodeError) as exc:
        return _emit_failure(args, str(exc), 2 if isinstance(exc, ValueError) else 3)


if __name__ == "__main__":
    raise SystemExit(main())
