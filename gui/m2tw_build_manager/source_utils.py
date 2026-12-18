"""Shared helpers for generated C++ source additions."""

from __future__ import annotations

import re
from pathlib import Path


class SourceAdditionError(ValueError):
    """A source-level addition is malformed or conflicts with the branch."""


PORT_DIRS = {
    "m2ex": "src/game",
    "rex": "src/game_rtw",
}


def read_source(path: Path) -> str:
    with path.open("r", encoding="utf-8", errors="surrogateescape", newline="") as handle:
        return handle.read()


def write_source(path: Path, text: str) -> None:
    with path.open("w", encoding="utf-8", errors="surrogateescape", newline="") as handle:
        handle.write(text)


def line_ending(text: str) -> str:
    return "\r\n" if "\r\n" in text else "\n"


def adapt_newlines(text: str, newline: str) -> str:
    return text.replace("\r\n", "\n").replace("\r", "\n").replace("\n", newline)


def append_block(text: str, block: str) -> str:
    newline = line_ending(text)
    block = adapt_newlines(block, newline)
    if text and not text.endswith(("\n", "\r")):
        text += newline
    if text and not text.endswith(newline * 2):
        text += newline
    return text + block


def ensure_includes(text: str, includes: list[str]) -> str:
    newline = line_ending(text)
    missing: list[str] = []
    for include in includes:
        include = str(include).strip()
        if not include:
            continue
        directive = include if include.startswith(('"', "<")) else '"%s"' % include
        if not re.search(r"^\s*#include\s+%s\s*$" % re.escape(directive), text, re.MULTILINE):
            missing.append(directive)
    if not missing:
        return text
    lines = text.splitlines(keepends=True)
    for index, line in enumerate(lines):
        if line.lstrip().startswith("#include"):
            if not line.endswith(("\n", "\r")):
                lines[index] = line + newline
            lines[index + 1:index + 1] = [
                "#include %s%s" % (directive, newline) for directive in missing
            ]
            return "".join(lines)
    return "".join("#include %s%s" % (d, newline) for d in missing) + text


def upper_snake(token: str) -> str:
    stem = re.sub(r"(?<=[a-z0-9])(?=[A-Z])", "_", token)
    stem = re.sub(r"(?<=[A-Z])(?=[A-Z][a-z])", "_", stem)
    return stem.upper()


def port_path(worktree: Path, port: str, relative: str) -> Path:
    if port not in PORT_DIRS:
        raise SourceAdditionError("unknown port %r" % port)
    return worktree / PORT_DIRS[port] / relative


def find_matching_brace(text: str, open_index: int) -> int:
    """Return the index of the brace matching ``text[open_index]``.

    String/character literals and // or /* */ comments are skipped so namespace
    and function bodies can be found without false matches.
    """
    if open_index < 0 or open_index >= len(text) or text[open_index] != "{":
        raise SourceAdditionError("brace scanner did not start at '{'")
    depth = 0
    index = open_index
    state = "code"
    while index < len(text):
        char = text[index]
        nxt = text[index + 1] if index + 1 < len(text) else ""
        if state == "code":
            if char == "/" and nxt == "/":
                state = "line"
                index += 2
                continue
            if char == "/" and nxt == "*":
                state = "block"
                index += 2
                continue
            if char == '"':
                state = "string"
                index += 1
                continue
            if char == "'":
                state = "char"
                index += 1
                continue
            if char == "{":
                depth += 1
            elif char == "}":
                depth -= 1
                if depth == 0:
                    return index
        elif state == "line":
            if char == "\n":
                state = "code"
        elif state == "block":
            if char == "*" and nxt == "/":
                state = "code"
                index += 2
                continue
        elif state == "string":
            if char == "\\":
                index += 2
                continue
            if char == '"':
                state = "code"
        elif state == "char":
            if char == "\\":
                index += 2
                continue
            if char == "'":
                state = "code"
        index += 1
    raise SourceAdditionError("unmatched C++ brace")


def insert_before_matching_brace(text: str, open_index: int, block: str) -> str:
    close_index = find_matching_brace(text, open_index)
    newline = line_ending(text)
    block = adapt_newlines(block, newline).rstrip("\n")
    before = text[:close_index]
    if before and not before.endswith(newline):
        before += newline
    if before and not before.endswith(newline * 2):
        before += newline
    return before + block + newline + text[close_index:]
