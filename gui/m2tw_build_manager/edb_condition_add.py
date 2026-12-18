"""Generate a new EDB ``SETTLEMENT_CONDITION`` class and parser dispatch."""

from __future__ import annotations

import re
import subprocess
import textwrap
from pathlib import Path
from typing import Any

from .branch_tools import apply_source_patch
from .source_utils import (
    SourceAdditionError,
    adapt_newlines,
    append_block,
    ensure_includes,
    line_ending,
    port_path,
    read_source,
    upper_snake,
    write_source,
)


class EdbConditionAdditionError(SourceAdditionError):
    """A new EDB condition draft is malformed or conflicts with the branch."""


_TOKEN_RE = re.compile(r"^[a-z][a-z0-9_]*$")
_CLASS_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


def normalise_edb_condition_draft(draft: dict[str, Any]) -> dict[str, Any]:
    if not isinstance(draft, dict):
        raise EdbConditionAdditionError("EDB condition draft must be an object")
    token = str(draft.get("name", draft.get("token", ""))).strip()
    if not token or not _TOKEN_RE.match(token):
        raise EdbConditionAdditionError(
            "the EDB condition token must be lowercase letters, digits, and underscores"
        )
    class_name = str(
        draft.get("class_name")
        or ("SETTLEMENT_CONDITION_" + upper_snake(token))
    ).strip()
    if not _CLASS_RE.match(class_name):
        raise EdbConditionAdditionError("class_name must be a valid C++ identifier")
    expression = str(draft.get("expression", "")).strip().rstrip(";")
    body = str(draft.get("body", ""))
    if expression and body:
        raise EdbConditionAdditionError("use either expression or body, not both")
    if not expression and not body.strip():
        raise EdbConditionAdditionError("the EDB condition needs expression or body")
    includes = draft.get("includes") or []
    if isinstance(includes, str):
        includes = [includes]
    return {
        "name": token,
        "class_name": class_name,
        "expression": expression,
        "body": body,
        "includes": [str(item).strip() for item in includes if str(item).strip()],
        "description": str(draft.get("description", "")),
        "members": str(draft.get("members", "")),
        "constructor": str(draft.get("constructor", "")),
        "localised_string": str(draft.get("localised_string", "")),
        "dump_describe": str(draft.get("dump_describe", "")),
        "parser_case": str(draft.get("parser_case", "")),
    }


def _header_class(spec: dict[str, Any]) -> str:
    lines = [
        "// Generated EDB condition: %s" % spec["name"],
        "class %s : public SETTLEMENT_CONDITION {" % spec["class_name"],
        "public:",
        "    SETTLEMENT_CONDITION_CLONE(%s)" % spec["class_name"],
    ]
    if spec["constructor"].strip():
        lines.extend(("    " + line if line.strip() else "") for line in textwrap.dedent(spec["constructor"]).strip("\n").splitlines())
    lines.append("    bool evaluate(const SETTLEMENT_CONDITION_CONTEXT& context) const override;")
    if spec["localised_string"].strip():
        lines.append("    virtual SETTLEMENT_CONDITION_LOCALISED_STATUS localised_string(const SETTLEMENT& settlement, UNI_STRING& out) const override;")
    if spec["dump_describe"].strip():
        lines.append("    void dumpDescribe(std::string& out) const override;")
    if spec["members"].strip():
        lines.append("private:")
        lines.extend(("    " + line if line.strip() else "") for line in textwrap.dedent(spec["members"]).strip("\n").splitlines())
    lines += ["};", ""]
    return "\n".join(lines)


def _cpp_definition(spec: dict[str, Any]) -> str:
    lines = [
        "// Generated EDB condition: %s" % spec["name"],
        "bool %s::evaluate(const SETTLEMENT_CONDITION_CONTEXT& context) const {" % spec["class_name"],
    ]
    if spec["body"].strip():
        body = textwrap.dedent(spec["body"]).strip("\n")
        lines += [("    " + line if line.strip() else "") for line in body.splitlines()]
    else:
        lines.append("    return static_cast<bool>(%s);" % spec["expression"])
    lines += ["}", ""]
    if spec["localised_string"].strip():
        lines += [
            "SETTLEMENT_CONDITION_LOCALISED_STATUS %s::localised_string(const SETTLEMENT& settlement, UNI_STRING& out) const {" % spec["class_name"],
        ]
        body = textwrap.dedent(spec["localised_string"]).strip("\n")
        lines += [("    " + line if line.strip() else "") for line in body.splitlines()]
        lines += ["}", ""]
    if spec["dump_describe"].strip():
        lines += ["void %s::dumpDescribe(std::string& out) const {" % spec["class_name"]]
        body = textwrap.dedent(spec["dump_describe"]).strip("\n")
        lines += [("    " + line if line.strip() else "") for line in body.splitlines()]
        lines += ["}", ""]
    return "\n".join(lines)


def render_edb_condition_snippets(draft: dict[str, Any]) -> dict[str, str]:
    spec = normalise_edb_condition_draft(draft)
    return {
        "header": _header_class(spec),
        "cpp": _cpp_definition(spec),
    }


def _insert_enum(text: str, spec: dict[str, Any]) -> str:
    enum = re.search(r"enum class CondKw\b.*?\{", text, re.DOTALL)
    if not enum:
        raise EdbConditionAdditionError("could not locate CondKw enum in building_db.cpp")
    close = text.find("};", enum.end())
    if close < 0:
        raise EdbConditionAdditionError("could not locate the end of CondKw enum")
    entry = "        %s," % spec["class_name"].removeprefix("SETTLEMENT_CONDITION_")
    entry = adapt_newlines(entry, line_ending(text))
    line_start = text.rfind("\n", 0, close) + 1
    return text[:line_start] + entry + line_ending(text) + text[line_start:]


def _insert_kw_map(text: str, spec: dict[str, Any]) -> str:
    start = text.find("static const auto kw_map")
    if start < 0:
        raise EdbConditionAdditionError("could not locate kw_map in building_db.cpp")
    return_m = text.find("return m;", start)
    if return_m < 0:
        raise EdbConditionAdditionError("could not locate kw_map end")
    close = text.rfind("};", start, return_m)
    if close < 0:
        raise EdbConditionAdditionError("could not locate kw_map closing brace")
    line_start = text.rfind("\n", 0, close) + 1
    entry = '            {"%s", CondKw::%s},' % (
        spec["name"], spec["class_name"].removeprefix("SETTLEMENT_CONDITION_")
    )
    entry = adapt_newlines(entry, line_ending(text))
    return text[:line_start] + entry + line_ending(text) + text[line_start:]


def _insert_switch_case(text: str, spec: dict[str, Any]) -> str:
    unknown = text.find("case CondKw::Unknown:")
    if unknown < 0:
        raise EdbConditionAdditionError("could not locate the Unknown switch case")
    line_start = text.rfind("\n", 0, unknown) + 1
    enum_name = spec["class_name"].removeprefix("SETTLEMENT_CONDITION_")
    if spec["parser_case"].strip():
        body = textwrap.dedent(spec["parser_case"]).strip("\n")
        body_lines = [("        " + line if line.strip() else "") for line in body.splitlines()]
        block = (
            "    case CondKw::%s: {\n" % enum_name
            + "\n".join(body_lines) + "\n"
            + "        break;\n    }\n"
        )
    else:
        block = (
            "    case CondKw::%s: {\n"
            "        scr.next_word();\n"
            "        first_condition = ca_new(%s);\n"
            "        break;\n"
            "    }\n"
        ) % (enum_name, spec["class_name"])
    block = adapt_newlines(block, line_ending(text))
    return text[:line_start] + block + text[line_start:]


def _exists(worktree: Path, spec: dict[str, Any]) -> bool:
    pattern = r'"%s", CondKw::|%s' % (
        re.escape(spec["name"]), re.escape(spec["class_name"])
    )
    result = subprocess.run(
        ["git", "-C", str(worktree), "grep", "-n", "-E", pattern,
         "--", "src/game", "src/game_rtw"],
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
    )
    return result.returncode == 0


def add_edb_condition_to_branch(
    draft: dict[str, Any],
    branch_repo: Path,
    branch: str,
    *,
    ports: list[str] | tuple[str, ...],
    remote_only: bool = False,
    source_url: str = "",
):
    spec = normalise_edb_condition_draft(draft)
    snippets = render_edb_condition_snippets(spec)

    def mutate(worktree: Path) -> list[Path]:
        if _exists(worktree, spec):
            raise EdbConditionAdditionError(
                "EDB condition %s or class %s already exists in the branch"
                % (spec["name"], spec["class_name"])
            )
        changed: list[Path] = []
        for port in ports:
            header = port_path(worktree, port, "settlement_condition.h")
            cpp = port_path(worktree, port, "settlement_condition.cpp")
            parser = port_path(worktree, port, "building_db.cpp")
            for path in (header, cpp, parser):
                if not path.is_file():
                    raise EdbConditionAdditionError(
                        "EDB condition source file missing in %s: %s" % (port, path)
                    )
            header_text = read_source(header)
            if spec["includes"]:
                header_text = ensure_includes(header_text, spec["includes"])
            marker = "template <class CONDITIONAL_ITEM>"
            if marker not in header_text:
                raise EdbConditionAdditionError(
                    "could not find the EDB condition header insertion marker in %s" % port
                )
            marker = adapt_newlines(marker, line_ending(header_text))
            header_snippet = adapt_newlines(snippets["header"], line_ending(header_text))
            header_text = header_text.replace(
                marker, header_snippet + line_ending(header_text) + marker, 1
            )
            write_source(header, header_text)

            cpp_text = read_source(cpp)
            if spec["includes"]:
                cpp_text = ensure_includes(cpp_text, spec["includes"])
            cpp_text = append_block(cpp_text, snippets["cpp"])
            write_source(cpp, cpp_text)

            parser_text = read_source(parser)
            parser_text = _insert_enum(parser_text, spec)
            parser_text = _insert_kw_map(parser_text, spec)
            parser_text = _insert_switch_case(parser_text, spec)
            write_source(parser, parser_text)
            changed.extend((header, cpp, parser))
        return changed

    return apply_source_patch(
        Path(branch_repo),
        branch,
        mutate,
        "Add EDB condition %s" % spec["name"],
        remote_only=remote_only,
        source_url=source_url,
    )
