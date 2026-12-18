"""Generate a new campaign-script COMMAND/TOKEN class in an existing command file."""

from __future__ import annotations

import json
import re
import textwrap
from pathlib import Path
from typing import Any

from .branch_tools import apply_source_patch
from .source_utils import (
    SourceAdditionError,
    adapt_newlines,
    ensure_includes,
    line_ending,
    port_path,
    read_source,
    upper_snake,
    write_source,
)


class CommandAdditionError(SourceAdditionError):
    """A new script-command draft is malformed or conflicts with the branch."""


_TOKEN_RE = re.compile(r"^[a-z][a-z0-9_]*$")
_CLASS_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
_FILES = {"script_campaign.cpp", "script_semantics.cpp", "script_battle.cpp", "script_ai.cpp"}


def _lines(text: str, indent: int) -> list[str]:
    text = textwrap.dedent(str(text)).strip("\n")
    if not text.strip():
        return []
    return [(" " * indent) + line if line.strip() else "" for line in text.splitlines()]


def _port_value(draft: dict[str, Any], key: str, port: str, default: str = "") -> str:
    per_port = draft.get("per_port") or {}
    if isinstance(per_port, dict):
        override = per_port.get(port)
        if isinstance(override, dict) and key in override:
            return str(override[key])
    return str(draft.get(key, default))


def normalise_command_draft(draft: dict[str, Any]) -> dict[str, Any]:
    if not isinstance(draft, dict):
        raise CommandAdditionError("command draft must be an object")
    token = str(draft.get("name", draft.get("token", ""))).strip()
    if not token or not _TOKEN_RE.match(token):
        raise CommandAdditionError(
            "the command token must be lowercase letters, digits, and underscores"
        )
    class_name = str(draft.get("class_name") or upper_snake(token)).strip()
    if not _CLASS_RE.match(class_name):
        raise CommandAdditionError("class_name must be a valid C++ identifier")
    file_name = str(draft.get("file", "script_campaign.cpp")).strip()
    if file_name not in _FILES:
        raise CommandAdditionError(
            "file must be script_campaign.cpp, script_semantics.cpp, script_battle.cpp, or script_ai.cpp"
        )
    aliases = draft.get("aliases") or []
    if isinstance(aliases, str):
        aliases = [aliases]
    aliases = [str(item).strip() for item in aliases if str(item).strip()]
    for alias in aliases:
        if not _TOKEN_RE.match(alias):
            raise CommandAdditionError("alias %r must be lowercase letters, digits, and underscores" % alias)
    includes = draft.get("includes") or []
    if isinstance(includes, str):
        includes = [includes]
    return {
        "name": token,
        "class_name": class_name,
        "file": file_name,
        "aliases": aliases,
        "includes": [str(item).strip() for item in includes if str(item).strip()],
        "parameters": str(draft.get("parameters", "")),
        "description": str(draft.get("description", "")),
        "sample": str(draft.get("sample", token)),
        "implemented": str(draft.get("implemented", "Yes")),
        "author": str(draft.get("author", "M2TW Build Manager")),
    }


def render_command_block(draft: dict[str, Any], port: str) -> str:
    spec = normalise_command_draft(draft)
    class_name = spec["class_name"]
    token = spec["name"]
    aliases = spec["aliases"]
    create_body = _port_value(draft, "create_body", port,
                               "return ca_new(%s(scr));" % class_name)
    exec_body = _port_value(draft, "exec_body", port, "return FINISHED;")
    members = _port_value(draft, "members", port, "")
    constructor = _port_value(draft, "constructor", port, "")
    if not constructor.strip():
        constructor = "%s(CMD_DESCR& scr) : COMMAND(scr) {}" % class_name

    lines = [
        "    // Generated campaign-script command: %s" % token,
        "    class %s : public COMMAND {" % class_name,
        "    public:",
        "        virtual EXEC_RESULT exec();",
        "        #if defined OUTPUT_COMMANDS",
        "        virtual OUTPUT_BUFFER& write(OUTPUT_BUFFER& ob) const {",
        "            ob << s_token.m_token << '\\n';",
        "            return ob;",
        "        }",
        "        #endif",
        "",
        "    private:",
    ]
    lines += _lines(members, 8)
    if members.strip():
        lines.append("")
    lines += _lines(constructor, 8)
    lines += [
        "",
        "        DECLARE_COMMAND_DOCUMENTATION_DEMON",
        "        static TOKEN s_token;",
    ]
    for index, _alias in enumerate(aliases, 1):
        lines.append("        static TOKEN s_token_alias_%d;" % index)
    lines += [
        "        static COMMAND* create(CMD_DESCR&);",
        "    };",
        "",
        "    DEFINE_COMMAND_DOCUMENTATION_DEMON(%s," % class_name,
        '                                       /*Identifier*/ %s,' % json.dumps(token),
        '                                       /*Parameters*/ %s,' % json.dumps(spec["parameters"]),
        '                                       /*Description*/ %s,' % json.dumps(spec["description"]),
        '                                       /*Sample use*/ %s,' % json.dumps(spec["sample"]),
        '                                       /*Implemented*/ %s,' % json.dumps(spec["implemented"]),
        '                                       /*Author*/ %s)' % json.dumps(spec["author"]),
        "",
        '    TOKEN %s::s_token("%s", %s::create);' % (class_name, token, class_name),
    ]
    for index, alias in enumerate(aliases, 1):
        lines.append('    TOKEN %s::s_token_alias_%d("%s", %s::create);' % (
            class_name, index, alias, class_name
        ))
    lines += [
        "",
        "    COMMAND* %s::create(CMD_DESCR& scr) {" % class_name,
    ]
    lines += _lines(create_body, 8)
    lines += [
        "    }",
        "",
        "    EXEC_RESULT %s::exec() {" % class_name,
    ]
    lines += _lines(exec_body, 8)
    lines += ["    }", ""]
    return "\n".join(lines) + "\n"


def _source_has(worktree: Path, pattern: str) -> bool:
    import subprocess

    result = subprocess.run(
        ["git", "-C", str(worktree), "grep", "-n", "-E", pattern,
         "--", "src/game", "src/game_rtw"],
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
    )
    return result.returncode == 0


def _insert_before_script_namespace(text: str, block: str) -> str:
    newline = line_ending(text)
    lines = text.splitlines(keepends=True)
    for index in range(len(lines) - 1, -1, -1):
        stripped = lines[index].strip()
        if stripped in {"} //namespace SCRIPT", "} // namespace SCRIPT"}:
            before = "".join(lines[:index])
            if before and not before.endswith(newline):
                before += newline
            if before and not before.endswith(newline * 2):
                before += newline
            block = adapt_newlines(block, newline)
            return before + block + newline + "".join(lines[index:])
    raise CommandAdditionError("could not find the closing SCRIPT namespace")


def add_command_to_branch(
    draft: dict[str, Any],
    branch_repo: Path,
    branch: str,
    *,
    ports: list[str] | tuple[str, ...],
    remote_only: bool = False,
    source_url: str = "",
):
    spec = normalise_command_draft(draft)
    blocks = {port: render_command_block(draft, port) for port in ports}

    def mutate(worktree: Path) -> list[Path]:
        patterns = [
            r'TOKEN[[:space:]]+[A-Za-z_][A-Za-z0-9_]*::s_token(?:[A-Za-z0-9_]*)?\("%s"' % re.escape(spec["name"]),
            r'class[[:space:]]+%s\b' % re.escape(spec["class_name"]),
        ]
        for alias in spec["aliases"]:
            patterns.append(
                r'TOKEN[[:space:]]+[A-Za-z_][A-Za-z0-9_]*::s_token(?:[A-Za-z0-9_]*)?\("%s"' % re.escape(alias)
            )
        for pattern in patterns:
            if _source_has(worktree, pattern):
                raise CommandAdditionError(
                    "script command token or class already exists in the branch"
                )
        changed: list[Path] = []
        for port in ports:
            path = port_path(worktree, port, spec["file"])
            if not path.is_file():
                raise CommandAdditionError(
                    "script command file missing in %s: %s" % (port, path)
                )
            text = read_source(path)
            if spec["includes"]:
                text = ensure_includes(text, spec["includes"])
            text = _insert_before_script_namespace(text, blocks[port])
            write_source(path, text)
            changed.append(path)
        return changed

    return apply_source_patch(
        Path(branch_repo),
        branch,
        mutate,
        "Add campaign-script command %s" % spec["name"],
        remote_only=remote_only,
        source_url=source_url,
    )
