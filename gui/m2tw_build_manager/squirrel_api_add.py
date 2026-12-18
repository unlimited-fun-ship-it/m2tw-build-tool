"""Generate a new Squirrel API binding through the shared accessor layer.

Squirrel is built from the shared ``src/game/scripting`` tree in both ports.
The generator adds an accessor declaration/implementation, a name constant,
and one seed registration row.  It deliberately binds only the simple marshal
types used by the existing Squirrel API.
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
    ensure_includes,
    insert_before_matching_brace,
    read_source,
    write_source,
)


class SquirrelApiAdditionError(SourceAdditionError):
    """A new Squirrel API draft is malformed or conflicts with the branch."""


_NAME_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
_SQ_NAME_RE = re.compile(r"^[a-z][A-Za-z0-9_]*$")
_TYPE_MAP = {
    "void": ("void", None),
    "bool": ("bool", "bool"),
    "int": ("int32", "int"),
    "int32": ("int32", "int"),
    "float": ("float32", "float"),
    "float32": ("float32", "float"),
    "string": ("std::string", "string"),
    "std::string": ("std::string", "string"),
    "cstring": ("const char*", "string"),
    "const char*": ("const char*", "string"),
    "int?": ("std::optional<int32>", "int?"),
    "optional_int": ("std::optional<int32>", "int?"),
    "float?": ("std::optional<float32>", "float?"),
    "optional_float": ("std::optional<float32>", "float?"),
}
_TARGETS = {
    "game": {
        "header": "scripting/accessors/Game.h",
        "cpp": "scripting/accessors/Game.cpp",
        "sq": "scripting/sq/SqGame.cpp",
        "accessors_namespace": "Script::Accessors::Game",
        "seed": "seedGameSquirrel",
        "table": "game",
        "campaign": False,
    },
    "campaign": {
        "header": "scripting/accessors/Campaign.h",
        "cpp": "scripting/accessors/Campaign.cpp",
        "sq": "scripting/sq/SqCampaign.cpp",
        "accessors_namespace": "Script::Accessors::Campaign",
        "seed": "seedCampaignSquirrel",
        "table": "cls",
        "campaign": True,
    },
}


def _resolve_type(value: Any, label: str, *, allow_void: bool) -> tuple[str, str | None]:
    key = str(value).strip()
    if key not in _TYPE_MAP:
        raise SquirrelApiAdditionError(
            "%s type %r is not supported; use one of: %s"
            % (label, key, ", ".join(sorted(_TYPE_MAP)))
        )
    cpp, sq = _TYPE_MAP[key]
    if cpp == "void" and not allow_void:
        raise SquirrelApiAdditionError("%s cannot be void" % label)
    return cpp, sq


def normalise_squirrel_api_draft(draft: dict[str, Any]) -> dict[str, Any]:
    if not isinstance(draft, dict):
        raise SquirrelApiAdditionError("Squirrel API draft must be an object")
    name = str(draft.get("name", "")).strip()
    if not name or not _SQ_NAME_RE.match(name):
        raise SquirrelApiAdditionError(
            "the Squirrel API name must start lowercase and contain only letters, digits, and underscores"
        )
    target_name = str(draft.get("target", "game")).strip().lower()
    if target_name not in _TARGETS:
        raise SquirrelApiAdditionError("target must be game or campaign")
    target = _TARGETS[target_name]
    method = str(draft.get("method", name)).strip()
    if not _NAME_RE.match(method):
        raise SquirrelApiAdditionError("method must be a valid C++ identifier")
    cpp_return, sq_return = _resolve_type(
        draft.get("returns", "bool"), "return", allow_void=True
    )
    body = str(draft.get("body", ""))
    if not body.strip() and cpp_return != "void":
        raise SquirrelApiAdditionError("a non-void API binding needs a body")
    raw_params = draft.get("params") or []
    params: list[dict[str, str]] = []
    for index, item in enumerate(raw_params, 1):
        if not isinstance(item, dict):
            raise SquirrelApiAdditionError("param %d must be an object" % index)
        pname = str(item.get("name", "")).strip()
        if not _NAME_RE.match(pname):
            raise SquirrelApiAdditionError("param %d needs a valid C++ name" % index)
        cpp_type, sq_type = _resolve_type(item.get("type", "int"), "param", allow_void=False)
        params.append({
            "name": pname,
            "cpp_type": cpp_type,
            "sq_type": sq_type or "int",
            "description": str(item.get("description", "")),
        })
    includes = draft.get("includes") or []
    if isinstance(includes, str):
        includes = [includes]
    return {
        "name": name,
        "method": method,
        "target": target_name,
        "config": target,
        "cpp_return": cpp_return,
        "sq_return": sq_return,
        "params": params,
        "body": body,
        "description": str(draft.get("description", "")),
        "returns_description": str(draft.get("returns_description", "")),
        "includes": [str(item).strip() for item in includes if str(item).strip()],
        "constant": "k" + name[0].upper() + name[1:],
    }


def _cpp_params(spec: dict[str, Any], *, with_context: bool) -> str:
    params = []
    if with_context:
        params.append("WORLD& campaign")
    params += ["%s %s" % (item["cpp_type"], item["name"]) for item in spec["params"]]
    return ", ".join(params)


def _signature(spec: dict[str, Any]) -> str:
    params = _cpp_params(spec, with_context=spec["config"]["campaign"])
    return "%s %s(%s)" % (spec["cpp_return"], spec["method"], params)


def _body_lines(spec: dict[str, Any], indent: int) -> list[str]:
    body = textwrap.dedent(spec["body"]).strip("\n")
    if not body:
        return []
    return [(" " * indent) + line if line.strip() else "" for line in body.splitlines()]


def _signature_block(spec: dict[str, Any]) -> str:
    return "\n".join([
        "    // Generated Squirrel API: %s" % spec["name"],
        "    %s;" % _signature(spec),
        "",
    ])


def _definition_block(spec: dict[str, Any]) -> str:
    lines = [
        "    // Generated Squirrel API: %s" % spec["name"],
        "    %s {" % _signature(spec),
    ]
    lines += _body_lines(spec, 8)
    lines += ["    }", ""]
    return "\n".join(lines)


def _doc_expression(spec: dict[str, Any]) -> list[str]:
    lines = ["doc(%s)" % json.dumps(spec["description"])]
    for item in spec["params"]:
        lines.append("    .param(%s, %s, %s)" % (
            json.dumps(item["name"]), json.dumps(item["sq_type"]),
            json.dumps(item["description"]),
        ))
    if spec["sq_return"] is not None:
        lines.append("    .returns(%s, %s)" % (
            json.dumps(spec["sq_return"]),
            json.dumps(spec["returns_description"]),
        ))
    return lines


def _registration_block(spec: dict[str, Any]) -> str:
    call = "%s.fn(&A::%s, N::%s," % (
        spec["config"]["table"], spec["method"], spec["constant"]
    )
    lines = [
        "        // Generated Squirrel API: %s" % spec["name"],
        "        " + call,
    ]
    lines += ["            " + item for item in _doc_expression(spec)]
    lines[-1] += ");"
    lines.append("")
    return "\n".join(lines)


def _find_namespace_open(text: str, name: str) -> int:
    match = re.search(r"namespace\s+%s\s*\{" % re.escape(name), text)
    if not match:
        raise SquirrelApiAdditionError("could not locate namespace %s" % name)
    return match.end() - 1


def _find_function_open(text: str, name: str) -> int:
    match = re.search(
        r"void\s+%s\s*\(\s*SQVM\s*\*\s*vm\s*\)\s*\{" % re.escape(name), text
    )
    if not match:
        raise SquirrelApiAdditionError("could not locate seed function %s" % name)
    return match.end() - 1


def _file_has(text: str, needle: str) -> bool:
    return needle in text


def _namespace_n_open(text: str) -> int:
    match = re.search(r"\bnamespace\s+N\s*\{", text)
    if not match:
        raise SquirrelApiAdditionError("could not locate the Squirrel name table namespace N")
    return match.end() - 1


def render_squirrel_api_snippets(draft: dict[str, Any]) -> dict[str, str]:
    spec = normalise_squirrel_api_draft(draft)
    return {
        "declaration": _signature_block(spec),
        "definition": _definition_block(spec),
        "constant": "        constexpr const char* %s = %s;\n" % (
            spec["constant"], json.dumps(spec["name"])
        ),
        "registration": _registration_block(spec),
    }


def _mutate(worktree: Path, spec: dict[str, Any], snippets: dict[str, str]) -> list[Path]:
    for relative in ("scripting/accessors/Game.h", "scripting/accessors/Game.cpp",
                     "scripting/sq/SqGame.cpp", "scripting/accessors/Campaign.h",
                     "scripting/accessors/Campaign.cpp", "scripting/sq/SqCampaign.cpp"):
        if _file_has(read_source(worktree / "src" / "game" / relative), spec["method"] + "("):
            if relative in {spec["config"]["header"], spec["config"]["cpp"]}:
                raise SquirrelApiAdditionError(
                    "accessor method %s already exists in %s" % (spec["method"], relative)
                )
    header = worktree / "src" / "game" / spec["config"]["header"]
    cpp = worktree / "src" / "game" / spec["config"]["cpp"]
    sq = worktree / "src" / "game" / spec["config"]["sq"]
    for path in (header, cpp, sq):
        if not path.is_file():
            raise SquirrelApiAdditionError("shared scripting file missing: %s" % path)
    header_text = read_source(header)
    cpp_text = read_source(cpp)
    if spec["includes"]:
        header_text = ensure_includes(header_text, spec["includes"])
        cpp_text = ensure_includes(cpp_text, spec["includes"])
    header_open = _find_namespace_open(header_text, spec["config"]["accessors_namespace"])
    header_text = insert_before_matching_brace(header_text, header_open, snippets["declaration"])
    cpp_open = _find_namespace_open(cpp_text, spec["config"]["accessors_namespace"])
    cpp_text = insert_before_matching_brace(cpp_text, cpp_open, snippets["definition"])
    write_source(header, header_text)
    write_source(cpp, cpp_text)

    sq_text = read_source(sq)
    if re.search(r'\b%s\b' % re.escape(spec["constant"]), sq_text):
        raise SquirrelApiAdditionError(
            "name constant %s already exists in %s" % (spec["constant"], spec["config"]["sq"])
        )
    if re.search(r'"%s"' % re.escape(spec["name"]), sq_text):
        raise SquirrelApiAdditionError(
            "Squirrel API name %s already exists in %s" % (spec["name"], spec["config"]["sq"])
        )
    n_open = _namespace_n_open(sq_text)
    sq_text = insert_before_matching_brace(sq_text, n_open, snippets["constant"].rstrip("\n"))
    seed_open = _find_function_open(sq_text, spec["config"]["seed"])
    sq_text = insert_before_matching_brace(sq_text, seed_open, snippets["registration"])
    write_source(sq, sq_text)
    return [header, cpp, sq]


def add_squirrel_api_to_branch(
    draft: dict[str, Any],
    branch_repo: Path,
    branch: str,
    *,
    ports: list[str] | tuple[str, ...],
    remote_only: bool = False,
    source_url: str = "",
):
    spec = normalise_squirrel_api_draft(draft)
    snippets = render_squirrel_api_snippets(draft)
    # Squirrel is compiled from the shared src/game/scripting tree, so one
    # edit is visible to both ports; ports is validated elsewhere and kept in
    # the signature for the other generators.
    if not ports:
        raise SquirrelApiAdditionError("choose at least one game port")

    def mutate(worktree: Path) -> list[Path]:
        return _mutate(worktree, spec, snippets)

    return apply_source_patch(
        Path(branch_repo),
        branch,
        mutate,
        "Add Squirrel API %s" % spec["name"],
        remote_only=remote_only,
        source_url=source_url,
    )
