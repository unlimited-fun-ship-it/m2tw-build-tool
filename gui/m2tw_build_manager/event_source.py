"""Insert a designed native event into an existing M2TW branch worktree.

The designer deliberately targets a small set of reviewed hook templates.  The
patched code goes into the existing trigger header / implementation and the
existing hook site rather than into a standalone generated source file.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any


class EventSourceError(ValueError):
    """Raised when a designed event cannot be inserted safely."""


_NAME_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
_COUNTER_NAME_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")

_HOOK_TARGETS: dict[str, dict[str, str]] = {
    "faction_turn_start": {
        "header": "campaign_triggers.h",
        "cpp": "campaign_triggers.cpp",
        "hook": "faction.cpp",
        "anchor": "EVENT_TRIGGER::process_triggers(ET_FACTION_TURN_START(*this));",
        "event_arg": "*this",
        "base": "FACTION_EVENT_TRIGGER",
        "ctor_arg": "FACTION& faction",
        "ctor_decl": "FACTION&",
        "ctor_init": "FACTION_EVENT_TRIGGER(faction)",
        "exports": "faction",
    },
    "character_turn_start": {
        "header": "character_triggers.h",
        "cpp": "character_triggers.cpp",
        "hook": "character.cpp",
        "anchor": (
            "EVENT_TRIGGER::process_triggers("
            "ET_CHARACTER_TURN_START(m_char_record, is_in_settlement()));"
        ),
        "event_arg": "m_char_record",
        "base": "NC_CHARACTER_RECORD_EVENT_TRIGGER",
        "ctor_arg": "CHARACTER_RECORD& character_record",
        "ctor_decl": "CHARACTER_RECORD&",
        "ctor_init": "NC_CHARACTER_RECORD_EVENT_TRIGGER(character_record)",
        "exports": "character_record, faction, region_id",
    },
    "settlement_turn_start": {
        "header": "settlement_triggers.h",
        "cpp": "settlement_triggers.cpp",
        "hook": "settlement.cpp",
        "anchor": "EVENT_TRIGGER::process_triggers(ET_SETTLEMENT_TURN_START(*this));",
        "event_arg": "*this",
        "base": "SETTLEMENT_EVENT_TRIGGER",
        "ctor_arg": "const SETTLEMENT& settlement",
        "ctor_decl": "const SETTLEMENT&",
        "ctor_init": "SETTLEMENT_EVENT_TRIGGER(settlement)",
        "exports": "settlement, faction",
    },
    "building_completed": {
        "header": "settlement_triggers.h",
        "cpp": "settlement_triggers.cpp",
        "hook": "settlement_construction.cpp",
        "anchor": (
            "EVENT_TRIGGER::process_triggers("
            "ET_BUILDING_COMPLETED(settlement, *m_faction, construction_item));"
        ),
        "event_arg": "settlement",
        "base": "SETTLEMENT_EVENT_TRIGGER",
        "ctor_arg": "const SETTLEMENT& settlement",
        "ctor_decl": "const SETTLEMENT&",
        "ctor_init": "SETTLEMENT_EVENT_TRIGGER(settlement)",
        "exports": "settlement, faction",
    },
}

_PORT_SOURCE_DIR = {
    "m2ex": "src/game",
    "rex": "src/game_rtw",
}

_PORT_EXPORT_FILE = {
    "m2ex": "src/game/scripting/generated/event_exports_m2.h",
    "rex": "src/game/scripting/generated/event_exports_rtw.h",
}


@dataclass(frozen=True)
class SourcePatchResult:
    class_name: str
    files: tuple[Path, ...]
    export_file: Path


@dataclass(frozen=True)
class BranchPatchResult:
    branch: str
    commit: str
    files: tuple[Path, ...]
    export_file: Path
    ports: tuple[str, ...]
    created_local: bool
    used_existing_worktree: bool


def event_class_name(name: str) -> str:
    """Return the engine class name for an event token."""
    stem = re.sub(r"(?<=[a-z0-9])(?=[A-Z])", "_", name)
    stem = re.sub(r"(?<=[A-Z])(?=[A-Z][a-z])", "_", stem)
    return "ET_" + stem.upper()


def _line_ending(text: str) -> str:
    return "\r\n" if "\r\n" in text else "\n"


def _read_source(path: Path) -> str:
    with path.open(
        "r", encoding="utf-8", errors="surrogateescape", newline=""
    ) as handle:
        return handle.read()


def _write_source(path: Path, text: str) -> None:
    with path.open(
        "w", encoding="utf-8", errors="surrogateescape", newline=""
    ) as handle:
        handle.write(text)


def _cxx_string(text: str) -> str:
    return json.dumps(text, ensure_ascii=True)


def _class_declaration(
    token: str, class_name: str, target: dict[str, str]
) -> list[str]:
    return [
        "// Generated event: %s" % token,
        "class %s : public %s {" % (class_name, target["base"]),
        "public:",
        "    explicit %s(%s);" % (class_name, target["ctor_decl"]),
        "private:",
        "    DECLARE_TRIGGER_DATA",
        "};",
    ]


def _class_definitions(
    token: str, class_name: str, target: dict[str, str]
) -> list[str]:
    return [
        "// Generated event: %s" % token,
        "DEFINE_EVENT_DOCUMENTATION_DEMON(%s," % class_name,
        '                                 /*Identifier*/ "%s",' % token,
        '                                 /*Event*/ "Generated native event",',
        '                                 /*Exports*/ "%s",' % target["exports"],
        '                                 /*Author*/ "Generated")',
        "",
        'DEFINE_TRIGGER_DATA(%s, "%s")' % (class_name, token),
        "",
        "%s::%s(%s)" % (class_name, class_name, target["ctor_arg"]),
        "    : %s {}" % target["ctor_init"],
    ]


def _insert_before_last_endif(
    text: str, lines: list[str], newline: str, label: str
) -> str:
    content = newline.join(lines) + newline
    lines_with_offsets = text.splitlines(keepends=True)
    for index in range(len(lines_with_offsets) - 1, -1, -1):
        if lines_with_offsets[index].lstrip().startswith("#endif"):
            before = "".join(lines_with_offsets[:index])
            after = "".join(lines_with_offsets[index:])
            if before and not before.endswith(("\n", "\r")):
                before += newline
            if before and not before.endswith(newline * 2):
                before += newline
            return before + content + newline + after
    if text and not text.endswith(("\n", "\r")):
        text += newline
    if text:
        text += newline
    return text + content


def _append_block(text: str, lines: list[str], newline: str) -> str:
    if text and not text.endswith(("\n", "\r")):
        text += newline
    if text:
        text += newline
    return text + newline.join(lines) + newline


def _ensure_includes(text: str, includes: list[str]) -> str:
    """Add missing include directives after the file's first include line."""
    newline = _line_ending(text)
    missing: list[str] = []
    for include in includes:
        directive = include
        if not (directive.startswith('"') or directive.startswith("<")):
            directive = '"%s"' % directive
        if not re.search(
            r"^\s*#include\s+%s\s*$" % re.escape(directive), text, re.MULTILINE
        ):
            missing.append(directive)
    if not missing:
        return text
    lines = text.splitlines(keepends=True)
    inserted: list[str] = []
    for index, line in enumerate(lines):
        if line.lstrip().startswith("#include"):
            if not line.endswith(("\n", "\r")):
                line += newline
                lines[index] = line
            inserted = ["#include %s%s" % (d, newline) for d in missing]
            lines[index + 1:index + 1] = inserted
            return "".join(lines)
    return "".join("#include %s%s" % (directive, newline) for directive in missing) + text


def _hook_block(
    token: str,
    class_name: str,
    target: dict[str, str],
    conditions: list[dict[str, str]],
    condition_mode: str,
    actions: list[dict[str, Any]],
    once: bool,
) -> list[str]:
    lines: list[str] = []
    lines.append("{")
    lines.append("    %s _generated_event(%s);" % (class_name, target["event_arg"]))
    if conditions:
        lines += [
            "    auto _generated_condition_check = [&_generated_event](const char* _condition_text) {",
            "        std::string _condition_buffer(_condition_text);",
            '        _condition_buffer += "\\r\\n";',
            "        _condition_buffer.append(4, '\\0');",
            '        DESCR_PARSER _condition_parser(UNI_STRING("<generated event condition>"), _condition_buffer.data(), int32(_condition_buffer.size()));',
            "        const CONDITION_SET _conditions(_condition_parser);",
            "        return _conditions.eval(_generated_event);",
            "    };",
        ]
    if once:
        lines.append("    static bool _generated_event_fired = false;")

    condition_texts: list[str] = []
    for condition in conditions:
        text = str(condition.get("condition", "")).strip()
        arguments = str(condition.get("arguments", "")).strip()
        if arguments:
            text += " " + arguments
        # CONDITION_SET expects its parser to be sitting on the previous word
        # (as in a script command); a synthetic condition buffer needs a
        # leading logic word so the condition type is not skipped.
        text = "and " + text
        condition_texts.append(text)
    if condition_texts:
        joiner = " || " if condition_mode == "any" else " && "
        expression = joiner.join(
            '_generated_condition_check(%s)' % _cxx_string(text)
            for text in condition_texts
        )
        if condition_mode == "any":
            lines.append("    const bool _generated_conditions_ok = %s;" % expression)
        else:
            lines.append("    const bool _generated_conditions_ok = %s;" % expression)
    else:
        lines.append("    const bool _generated_conditions_ok = true;")

    if once:
        lines.append(
            "    const bool _generated_event_allowed = "
            "!_generated_event_fired && _generated_conditions_ok;"
        )
    else:
        lines.append(
            "    const bool _generated_event_allowed = _generated_conditions_ok;"
        )
    lines.append("    if (_generated_event_allowed) {")
    lines.append("        EVENT_TRIGGER::process_triggers(_generated_event);")
    lines.append("        // Generated actions when the event fires.")
    for action in actions:
        lines.extend("        " + line for line in _action_lines(action))
    if once:
        lines.append("        _generated_event_fired = true;")
    lines.append("    }")
    lines.append("}")
    return lines


def _action_lines(action: dict[str, Any]) -> list[str]:
    kind = str(action.get("action", "set_event_counter"))
    counter = str(action.get("counter", "")).strip()
    value = int(action.get("value", 1))
    quoted = _cxx_string(counter)
    if kind == "increment_event_counter":
        return ["event_manager.event_counter_inc(RESOURCE_ID(%s), %d);" % (quoted, value)]
    if kind == "set_script_counter":
        return ["SCRIPT::counter_set(%s, %d);" % (quoted, value)]
    if kind == "increment_script_counter":
        return [
            "{ const int32* current = SCRIPT::counter_get(%s); "
            "SCRIPT::counter_set(%s, current != nullptr ? *current + %d : %d); }"
            % (quoted, quoted, value, value)
        ]
    return ["event_manager.event_counter_set(RESOURCE_ID(%s), %d);" % (quoted, value)]


def _condition_requires_script(conditions: list[dict[str, str]]) -> bool:
    for condition in conditions:
        if str(condition.get("condition", "")) in {
            "I_CompareCounter",
            "EventCounter",
            "I_EventCounter",
        }:
            return True
    return False


def _add_event_export(
    text: str, token: str, source_cpp: str, accessor_mask: str
) -> str:
    newline = _line_ending(text)
    if ('{ "%s",' % token) in text:
        raise EventSourceError("event token %s is already in the export table" % token)
    array_match = re.search(r"inline constexpr Entry kTokens\[(\d+)\] = \{", text)
    count_match = re.search(r"inline constexpr std::size_t kTokenCount = (\d+);", text)
    if not array_match or not count_match:
        raise EventSourceError(
            "the selected source tree has an unrecognised event export table format"
        )
    if int(array_match.group(1)) != int(count_match.group(1)):
        raise EventSourceError("the event export table counts are inconsistent")

    entry_lines = text.splitlines(keepends=True)
    table_start = None
    table_end = None
    for index, line in enumerate(entry_lines):
        if "inline constexpr Entry kTokens[" in line:
            table_start = index
        elif table_start is not None and line.lstrip().startswith("};"):
            table_end = index
            break
    if table_start is None or table_end is None:
        raise EventSourceError("cannot find the event export table body")
    insert_at = table_end
    for index in range(table_start + 1, table_end):
        match = re.match(r'\s*\{ "([^"]+)"', entry_lines[index])
        if match and match.group(1) > token:
            insert_at = index
            break
    entry_lines.insert(
        insert_at, '        { "%s", %s },%s' % (token, accessor_mask, newline)
    )
    patched = "".join(entry_lines)
    old_count = int(array_match.group(1))
    patched = patched.replace(
        "inline constexpr Entry kTokens[%d] = {" % old_count,
        "inline constexpr Entry kTokens[%d] = {" % (old_count + 1),
        1,
    )
    patched = patched.replace(
        "inline constexpr std::size_t kTokenCount = %d;" % old_count,
        "inline constexpr std::size_t kTokenCount = %d;" % (old_count + 1),
        1,
    )
    # Keep the human-readable per-source breakdown next to the generated table in
    # step with the machine counts.
    breakdown = re.search(
        r"(//\s+%s\s+)(\d+)" % re.escape(source_cpp), patched
    )
    if breakdown:
        patched = (
            patched[: breakdown.start(2)]
            + str(int(breakdown.group(2)) + 1)
            + patched[breakdown.end(2) :]
        )
    total = re.search(r"(//\s+total\s+)(\d+)", patched)
    if total:
        patched = (
            patched[: total.start(2)]
            + str(int(total.group(2)) + 1)
            + patched[total.end(2) :]
        )
    return patched


def _base_accessor_mask(
    source_root: Path, port: str, target: dict[str, str], export_text: str
) -> str:
    """Accessors the generated class inherits from its trigger base class."""
    triggers_path = source_root / _PORT_SOURCE_DIR[port] / "triggers.h"
    if not triggers_path.is_file():
        return "0"
    triggers = _read_source(triggers_path)
    base = re.escape(target["base"])
    block = re.search(
        r"class\s+%s\b[^{]*\{(.*?)\n\s*\};" % base, triggers, re.DOTALL
    )
    if not block:
        return "0"
    accessor_block = re.search(
        r"enum class Accessor[^{]*\{(.*?)\};", export_text, re.DOTALL
    )
    if not accessor_block:
        return "0"
    accessors = set(
        re.findall(r"\b([A-Za-z_]\w*)\s*=\s*\d+", accessor_block.group(1))
    )
    bits: list[str] = []
    for method in re.findall(
        r"virtual\s+[^;()]+\s+([A-Za-z_]\w*)\s*\(\s*\)\s*const\s*;",
        block.group(1),
    ):
        enum_name = "".join(
            part[:1].upper() + part[1:] for part in method.split("_") if part
        )
        if enum_name in accessors and enum_name not in bits:
            bits.append(enum_name)
    return " | ".join("bit(Accessor::%s)" % bit for bit in bits) if bits else "0"


def apply_event_to_source(draft: dict[str, Any], source_root: Path) -> SourcePatchResult:
    """Apply a native-hook event draft to a checked-out engine source tree."""
    if str(draft.get("kind", "")) != "native":
        raise EventSourceError("only brand-new native events can be inserted")
    if str(draft.get("trigger_source", "")) != "native_hook":
        raise EventSourceError(
            "source insertion currently supports Generated native hook events only"
        )
    token = str(draft.get("name", "")).strip()
    if not token or not _NAME_RE.match(token):
        raise EventSourceError("the event needs a valid C++-friendly name")
    hook_key = str(draft.get("hook_template", ""))
    target = _HOOK_TARGETS.get(hook_key)
    if target is None:
        raise EventSourceError("choose a reviewed native hook template")
    port = str(draft.get("port", ""))
    port_dir_name = _PORT_SOURCE_DIR.get(port)
    if port_dir_name is None:
        raise EventSourceError("unsupported game port")

    root = Path(source_root)
    port_dir = root / port_dir_name
    header_path = port_dir / target["header"]
    cpp_path = port_dir / target["cpp"]
    hook_path = port_dir / target["hook"]
    export_path = root / _PORT_EXPORT_FILE[port]
    for path in (header_path, cpp_path, hook_path, export_path):
        if not path.is_file():
            raise EventSourceError("source file not found: %s" % path)

    class_name = event_class_name(token)
    header_text = _read_source(header_path)
    cpp_text = _read_source(cpp_path)
    hook_text = _read_source(hook_path)
    export_text = _read_source(export_path)
    if re.search(r"\bclass\s+%s\b" % re.escape(class_name), header_text):
        raise EventSourceError("class %s already exists in %s" % (class_name, target["header"]))
    if re.search(
        r'DEFINE_TRIGGER_DATA\(\s*[A-Za-z_]\w*\s*,\s*"%s"' % re.escape(token),
        cpp_text,
    ):
        raise EventSourceError("an event using %s already exists in %s" % (token, target["cpp"]))

    header_newline = _line_ending(header_text)
    header_block = _class_declaration(token, class_name, target)
    new_header_text = _insert_before_last_endif(
        header_text, header_block, header_newline, label="header"
    )
    cpp_newline = _line_ending(cpp_text)
    new_cpp_text = _append_block(
        cpp_text, _class_definitions(token, class_name, target), cpp_newline
    )

    conditions = list(draft.get("conditions") or [])
    for index, condition in enumerate(conditions, 1):
        if not str(condition.get("condition", "")).strip():
            raise EventSourceError("condition %d has no condition name" % index)
    actions = list(draft.get("actions") or [])
    for index, action in enumerate(actions, 1):
        counter = str(action.get("counter", "")).strip()
        if not counter or not _COUNTER_NAME_RE.match(counter):
            raise EventSourceError(
                "action %d needs a counter name made of letters, digits and underscores"
                % index
            )
        if str(action.get("action", "")) not in {
            "set_event_counter",
            "increment_event_counter",
            "set_script_counter",
            "increment_script_counter",
        }:
            raise EventSourceError("action %d uses an unknown action type" % index)
    condition_mode = str(draft.get("condition_mode", "all"))
    if condition_mode not in ("all", "any"):
        raise EventSourceError("unknown condition match mode")
    once = bool(draft.get("once"))
    hook_block = _hook_block(
        token,
        class_name,
        target,
        conditions,
        condition_mode,
        actions,
        once,
    )
    hook_newline = _line_ending(hook_text)
    hook_lines = hook_text.splitlines(keepends=True)
    anchor = target["anchor"]
    matches = [index for index, line in enumerate(hook_lines) if anchor in line]
    if len(matches) != 1:
        raise EventSourceError(
            "expected exactly one %s anchor in %s, found %d"
            % (hook_key, hook_path, len(matches))
        )
    anchor_index = matches[0]
    anchor_line = hook_lines[anchor_index]
    indent = re.match(r"[ \t]*", anchor_line).group(0)
    if not anchor_line.endswith(("\n", "\r")):
        anchor_line += hook_newline
        hook_lines[anchor_index] = anchor_line
    block_lines = [indent + line if line else line for line in hook_block]
    hook_lines[anchor_index + 1:anchor_index + 1] = [
        line + hook_newline for line in block_lines
    ]
    new_hook_text = "".join(hook_lines)

    required_includes: list[str] = []
    if conditions:
        required_includes += ["script.h", "game_state_inspection.h", "<string>"]
    if _condition_requires_script(conditions):
        required_includes.append("script.h")
    action_kinds = {str(action.get("action", "")) for action in actions}
    if action_kinds & {"set_script_counter", "increment_script_counter"}:
        required_includes.append("script.h")
    if action_kinds & {"set_event_counter", "increment_event_counter"}:
        required_includes.append("event_manager.h")
    new_hook_text = _ensure_includes(
        new_hook_text, [item for item in dict.fromkeys(required_includes)]
    )

    accessor_mask = _base_accessor_mask(root, port, target, export_text)
    new_export_text = _add_event_export(
        export_text, token, target["cpp"], accessor_mask
    )
    changed = (
        (header_path, header_text, new_header_text),
        (cpp_path, cpp_text, new_cpp_text),
        (hook_path, hook_text, new_hook_text),
        (export_path, export_text, new_export_text),
    )
    for path, _old, _new in changed:
        if _old == _new:
            raise EventSourceError("the generated patch made no change to %s" % path)
    try:
        for path, old, new in changed:
            _write_source(path, new)
    except OSError:
        # Best-effort rollback if the destination turns unwritable mid-apply.
        for path, old, _new in changed:
            try:
                _write_source(path, old)
            except OSError:
                pass
        raise
    return SourcePatchResult(
        class_name=class_name,
        files=tuple(item[0] for item in changed),
        export_file=export_path,
    )


def _git(
    repo: Path,
    *args: str,
    check: bool = True,
    env: dict[str, str] | None = None,
    timeout: float = 60.0,
) -> subprocess.CompletedProcess[str]:
    try:
        run_env = dict(env if env is not None else os.environ)
        run_env.setdefault("GIT_TERMINAL_PROMPT", "0")
        proc = subprocess.run(
            ["git", "-C", str(repo), *args],
            capture_output=True,
            text=True,
            stdin=subprocess.DEVNULL,
            env=run_env,
            timeout=timeout,
        )
    except FileNotFoundError as exc:
        raise EventSourceError("git is not installed or not on PATH") from exc
    except subprocess.TimeoutExpired as exc:
        raise EventSourceError(
            "git %s timed out after %.0f seconds"
            % (" ".join(args[:2]), timeout)
        ) from exc
    if check and proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "").strip()
        if not detail:
            detail = "exit status %d" % proc.returncode
        raise EventSourceError("git %s failed: %s" % (" ".join(args[:2]), detail))
    return proc


def _local_branch_exists(repo: Path, branch: str) -> bool:
    return (
        _git(
            repo,
            "rev-parse",
            "--verify",
            "--quiet",
            "refs/heads/%s^{commit}" % branch,
            check=False,
        ).returncode
        == 0
    )


def _branch_worktree(repo: Path, branch: str) -> Path | None:
    result = _git(repo, "worktree", "list", "--porcelain")
    current: Path | None = None
    for line in result.stdout.splitlines():
        if line.startswith("worktree "):
            current = Path(line[len("worktree "):])
        elif line.startswith("branch "):
            if current is not None and line[len("branch "):] == "refs/heads/%s" % branch:
                return current
    return None


def _worktree_is_clean(path: Path) -> bool:
    result = _git(path, "status", "--porcelain")
    return not result.stdout.strip()


def _fetch_remote_branch(repo: Path, branch: str) -> None:
    if _git(repo, "remote", "get-url", "origin", check=False).returncode != 0:
        raise EventSourceError(
            "the local branch repository has no 'origin' remote, so remote-only "
            "branch %s cannot be fetched" % branch
        )
    env = os.environ.copy()
    env["GIT_TERMINAL_PROMPT"] = "0"
    result = _git(
        repo,
        "fetch",
        "--no-tags",
        "origin",
        "refs/heads/%s:refs/heads/%s" % (branch, branch),
        check=False,
        env=env,
        timeout=180.0,
    )
    if result.returncode != 0:
        detail = (result.stderr or result.stdout or "").strip()
        raise EventSourceError(
            "could not fetch remote branch %s into the local branch repository%s"
            % (branch, (": " + detail) if detail else "")
        )
    if not _local_branch_exists(repo, branch):
        raise EventSourceError(
            "the remote branch %s was fetched but no local branch was created"
            % branch
        )


def _commit_generated_event(worktree: Path, message: str) -> str:
    result = _git(worktree, "commit", "-m", message, check=False)
    if result.returncode != 0:
        detail = (result.stderr or result.stdout or "").strip()
        lowered = detail.lower()
        identity_missing = any(
            phrase in lowered
            for phrase in (
                "identity unknown",
                "please tell me who you are",
                "unable to auto-detect email",
                "empty ident name",
            )
        )
        if identity_missing:
            env = os.environ.copy()
            env.setdefault("GIT_AUTHOR_NAME", "M2TW Build Manager")
            env.setdefault("GIT_AUTHOR_EMAIL", "m2tw-build-manager@localhost")
            env.setdefault("GIT_COMMITTER_NAME", env["GIT_AUTHOR_NAME"])
            env.setdefault("GIT_COMMITTER_EMAIL", env["GIT_AUTHOR_EMAIL"])
            result = _git(worktree, "commit", "-m", message, check=False, env=env)
            if result.returncode != 0:
                detail = (result.stderr or result.stdout or "").strip()
        if result.returncode != 0:
            raise EventSourceError(
                "could not commit the generated event%s"
                % ((": " + detail) if detail else "")
            )
    return _git(worktree, "rev-parse", "HEAD").stdout.strip()


def _initialize_bare_repo(repo: Path) -> None:
    try:
        repo.parent.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        raise EventSourceError(
            "cannot create the parent directory of the local branch repository: %s"
            % repo.parent
        ) from exc
    try:
        env = os.environ.copy()
        env.setdefault("GIT_TERMINAL_PROMPT", "0")
        result = subprocess.run(
            ["git", "init", "--bare", "--quiet", str(repo)],
            capture_output=True,
            text=True,
            stdin=subprocess.DEVNULL,
            env=env,
            timeout=60.0,
        )
    except FileNotFoundError as exc:
        raise EventSourceError("git is not installed or not on PATH") from exc
    except subprocess.TimeoutExpired as exc:
        raise EventSourceError(
            "creating the local branch repository timed out"
        ) from exc
    if result.returncode != 0:
        detail = (result.stderr or result.stdout or "").strip()
        raise EventSourceError(
            "cannot create the local branch repository at %s%s"
            % (repo, (": " + detail) if detail else "")
        )


def _ensure_branch_repo(repo: Path, source_url: str) -> None:
    if repo.exists():
        if not repo.is_dir():
            raise EventSourceError(
                "the local branch repository path is not a directory: %s" % repo
            )
        if not any(repo.iterdir()):
            _initialize_bare_repo(repo)
    else:
        _initialize_bare_repo(repo)
    bare = _git(repo, "rev-parse", "--is-bare-repository", check=False)
    if bare.returncode != 0 or bare.stdout.strip() != "true":
        raise EventSourceError(
            "the local branch repository path exists but is not a bare git "
            "repository: %s" % repo
        )
    origin = _git(repo, "remote", "get-url", "origin", check=False)
    if source_url:
        if origin.returncode != 0:
            _git(repo, "remote", "add", "origin", source_url)
        elif origin.stdout.strip() != source_url:
            _git(repo, "remote", "set-url", "origin", source_url)


def apply_event_to_branch(
    draft: dict[str, Any],
    branch_repo: Path,
    branch: str,
    *,
    remote_only: bool = False,
    source_url: str = "",
    ports: list[str] | tuple[str, ...] | None = None,
) -> BranchPatchResult:
    """Patch a local branch (or create it from a remote-only branch) and commit.

    A missing branch repository is initialized as a bare repository and its
    origin is configured from ``source_url``.  A temporary git worktree is
    used when the branch is not already checked out.  If it is checked out in
    a clean worktree, that worktree is used and left in place.  The generated
    event is committed to the local branch; this function never pushes.
    """
    repo = Path(branch_repo)
    branch = str(branch).strip()
    selected_ports = tuple(
        dict.fromkeys(
            str(port)
            for port in (ports if ports is not None else [draft.get("port", "")])
            if port
        )
    )
    if not selected_ports:
        raise EventSourceError("choose at least one game port")
    _ensure_branch_repo(repo, source_url)
    if not branch or _git(
        repo, "check-ref-format", "--branch", branch, check=False
    ).returncode != 0:
        raise EventSourceError("choose a valid branch name")

    local_exists = _local_branch_exists(repo, branch)
    created_local = False
    worktree: Path | None = None
    temp_parent: Path | None = None
    worktree_created = False
    applied = False
    try:
        if not local_exists:
            if not remote_only:
                raise EventSourceError(
                    "local branch %s does not exist in the branch repository" % branch
                )
            _fetch_remote_branch(repo, branch)
            created_local = True
            local_exists = True

        existing = _branch_worktree(repo, branch)
        if existing is not None:
            if not existing.is_dir():
                raise EventSourceError(
                    "branch %s is checked out at a missing worktree: %s"
                    % (branch, existing)
                )
            if not _worktree_is_clean(existing):
                raise EventSourceError(
                    "branch %s is checked out at %s with uncommitted changes; "
                    "commit or stash them before inserting the generated event"
                    % (branch, existing)
                )
            worktree = existing
        else:
            temp_parent = Path(tempfile.mkdtemp(prefix="m2tw-event-branch-"))
            worktree = temp_parent / "worktree"
            _git(repo, "worktree", "add", "--quiet", str(worktree), branch)
            worktree_created = True

        source_results = [
            apply_event_to_source(dict(draft, port=port), worktree)
            for port in selected_ports
        ]
        relative_files_list: list[Path] = []
        for source_result in source_results:
            for path in source_result.files:
                relative = path.relative_to(worktree)
                if relative not in relative_files_list:
                    relative_files_list.append(relative)
        relative_files = tuple(relative_files_list)
        _git(
            worktree,
            "add",
            "--",
            *[path.as_posix() for path in relative_files],
        )
        commit = _commit_generated_event(
            worktree,
            "Generate native event %s" % str(draft.get("name", "")).strip(),
        )
        applied = True
        if worktree_created and worktree is not None:
            _git(
                repo,
                "worktree",
                "remove",
                "--force",
                str(worktree),
                check=False,
            )
        return BranchPatchResult(
            branch=branch,
            commit=commit,
            files=relative_files,
            export_file=source_results[0].export_file.relative_to(worktree),
            ports=selected_ports,
            created_local=created_local,
            used_existing_worktree=existing is not None,
        )
    except Exception:
        if worktree_created and worktree is not None:
            _git(
                repo,
                "worktree",
                "remove",
                "--force",
                str(worktree),
                check=False,
            )
        elif worktree is not None and not applied:
            # The existing worktree was clean before the attempt; undo only the
            # generated patch when a failure happens before the commit.
            _git(worktree, "reset", "--hard", "HEAD", check=False)
        if created_local and not applied:
            _git(repo, "branch", "-D", branch, check=False)
        raise
    finally:
        if (
            temp_parent is not None
            and worktree is not None
            and not worktree.exists()
        ):
            shutil.rmtree(temp_parent, ignore_errors=True)
