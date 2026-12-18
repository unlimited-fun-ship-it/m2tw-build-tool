"""Generate a new text-trigger ``CONDITION`` class and register its token.

The generated class is a parameterless boolean condition.  It is inserted into
one of the compiled ``*_state_inspection.cpp`` files in each selected port.
Trait/ancillary triggers use the same condition registry as campaign triggers,
so this is the condition-class addition path for those triggers too.
"""

from __future__ import annotations

import json
import re
import textwrap
from pathlib import Path
from typing import Any

from .branch_tools import apply_source_patch
from .source_utils import (
    SourceAdditionError,
    append_block,
    ensure_includes,
    port_path,
    read_source,
    upper_snake,
    write_source,
)


class ConditionAdditionError(SourceAdditionError):
    """A new condition draft is malformed or conflicts with the branch."""


_NAME_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
_CONTEXT_FILES = {
    "global": "game_state_inspection.cpp",
    "faction": "faction_state_inspection.cpp",
    "settlement": "settlement_state_inspection.cpp",
    "character": "character_state_inspection.cpp",
    "trait": "character_state_inspection.cpp",
    "ancillary": "character_state_inspection.cpp",
    "battle": "battle_state_inspection.cpp",
    "ui": "ui_state_inspection.cpp",
}


def normalise_condition_draft(draft: dict[str, Any]) -> dict[str, Any]:
    if not isinstance(draft, dict):
        raise ConditionAdditionError("condition draft must be an object")
    name = str(draft.get("name", "")).strip()
    if not name or not _NAME_RE.match(name):
        raise ConditionAdditionError("the condition needs a name made of letters, digits, and underscores")
    context = str(draft.get("context", "global")).strip().lower()
    if context not in _CONTEXT_FILES:
        raise ConditionAdditionError(
            "context must be global, faction, settlement, character, trait, ancillary, battle, or ui"
        )
    expression = str(draft.get("expression", "")).strip().rstrip(";")
    body = str(draft.get("body", ""))
    if expression and body:
        raise ConditionAdditionError("use either expression or body, not both")
    if not expression and not body.strip():
        raise ConditionAdditionError("the condition needs expression or body")
    guard = str(draft.get("guard", "")).strip()
    includes = draft.get("includes") or []
    if isinstance(includes, str):
        includes = [includes]
    includes = [str(item).strip() for item in includes if str(item).strip()]
    requirements = str(
        draft.get("requirements", draft.get("trigger_requirements", ""))
    ).strip()
    return {
        "name": name,
        "class_name": str(draft.get("class_name") or upper_snake(name)).strip(),
        "context": context,
        "file": _CONTEXT_FILES[context],
        "requirements": requirements,
        "expression": expression,
        "body": body,
        "guard": guard,
        "members": str(draft.get("members", "")),
        "constructor": str(draft.get("constructor", "")),
        "create_body": str(draft.get("create_body", "")),
        "includes": includes,
        "parameters": str(draft.get("parameters", "")),
        "sample": str(draft.get("sample", name)),
        "description": str(draft.get("description", "")),
        "timing": str(draft.get("timing", "Strat")),
        "implemented": str(draft.get("implemented", "Yes")),
        "author": str(draft.get("author", "M2TW Build Manager")),
    }


def _indent(text: str, spaces: int) -> list[str]:
    text = textwrap.dedent(text).strip("\n")
    if not text.strip():
        return []
    return [(" " * spaces) + line if line.strip() else "" for line in text.splitlines()]


def render_condition_block(draft: dict[str, Any]) -> str:
    spec = normalise_condition_draft(draft)
    class_name = spec["class_name"]
    if not _NAME_RE.match(class_name):
        raise ConditionAdditionError("class_name must be a valid C++ identifier")
    lines = [
        "// Generated condition: %s" % spec["name"],
        "class %s : public CONDITION {" % class_name,
        "public:",
        "    virtual const bool test_condition(const EVENT_TRIGGER& et) const {",
    ]
    if spec["guard"]:
        lines.append(
            '        CONDITION_EVAL_ASSERT_MSG(%s, "%s needs %s.\\n")'
            % (
                spec["guard"],
                class_name,
                json.dumps(spec["requirements"] or "the required event context")[1:-1],
            )
        )
    if spec["body"].strip():
        lines.extend(_indent(spec["body"], 8))
    else:
        lines += [
            "        const bool generated_value = static_cast<bool>(%s);" % spec["expression"],
            "        return logic_result(generated_value, true, m_logic_token);",
        ]
    lines += [
        "    }",
        "",
        "private:",
        "    DECLARE_CONDITION_DOCUMENTATION_DEMON",
    ]
    if spec["members"].strip():
        lines.extend(_indent(spec["members"], 4))
    if spec["constructor"].strip():
        lines.extend(_indent(spec["constructor"], 4))
    else:
        lines.append("    %s(LOGIC_TOKEN lt) : m_logic_token(lt) {}" % class_name)
    lines += [
        "    const LOGIC_TOKEN m_logic_token;",
        "    static CONDITION_TOKEN s_token;",
        "    static CONDITION* create(DESCR_PARSER&, LOGIC_TOKEN);",
        "};",
        "",
        'CONDITION_TOKEN %s::s_token("%s", %s::create);' % (
            class_name, spec["name"], class_name
        ),
        "",
        "CONDITION* %s::create(DESCR_PARSER&, LOGIC_TOKEN lt) {" % class_name,
    ]
    if spec["create_body"].strip():
        lines.extend(_indent(spec["create_body"], 4))
    else:
        lines.append("    return ca_new(%s(lt));" % class_name)
    lines += [
        "}",
        "",
        "DEFINE_CONDITION_DOCUMENTATION_DEMON(%s, %s, %s, %s, %s, %s, %s, %s, %s)" % (
            class_name,
            json.dumps(spec["name"]),
            json.dumps(spec["requirements"]),
            json.dumps(spec["parameters"]),
            json.dumps(spec["sample"]),
            json.dumps(spec["description"]),
            json.dumps(spec["timing"]),
            json.dumps(spec["implemented"]),
            json.dumps(spec["author"]),
        ),
    ]
    return "\n".join(lines) + "\n"


def _token_exists(worktree: Path, token: str) -> bool:
    import subprocess

    pattern = r'CONDITION_TOKEN[^;]*"%s"|s_token\("%s"' % (
        re.escape(token), re.escape(token)
    )
    result = subprocess.run(
        ["git", "-C", str(worktree), "grep", "-n", "-E", pattern,
         "--", "src/game", "src/game_rtw"],
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
    )
    return result.returncode == 0


def add_condition_to_branch(
    draft: dict[str, Any],
    branch_repo: Path,
    branch: str,
    *,
    ports: list[str] | tuple[str, ...],
    remote_only: bool = False,
    source_url: str = "",
):
    spec = normalise_condition_draft(draft)
    if not ports:
        raise ConditionAdditionError("choose at least one game port")
    block = render_condition_block(spec)

    def mutate(worktree: Path) -> list[Path]:
        if _token_exists(worktree, spec["name"]):
            raise ConditionAdditionError(
                "condition token %s is already registered in the branch" % spec["name"]
            )
        changed: list[Path] = []
        for port in ports:
            path = port_path(worktree, port, spec["file"])
            if not path.is_file():
                raise ConditionAdditionError("condition source file missing in %s: %s" % (port, path))
            text = read_source(path)
            if spec["includes"]:
                text = ensure_includes(text, spec["includes"])
            text = append_block(text, block)
            write_source(path, text)
            changed.append(path)
        return changed

    return apply_source_patch(
        Path(branch_repo),
        branch,
        mutate,
        "Add condition %s" % spec["name"],
        remote_only=remote_only,
        source_url=source_url,
    )
