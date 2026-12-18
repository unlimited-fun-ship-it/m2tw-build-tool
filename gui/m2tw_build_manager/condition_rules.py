"""Condition context validation helpers.

The engine event vocabulary stores each condition's trigger requirements as
prose from the engine's documentation macro.  This module turns that prose into
small AND/OR groups and checks whether a generated event carries the tokens a
condition needs.
"""

from __future__ import annotations

import re

# Tokens supplied by the context bases used by generated event classes.
CONTEXT_CONDITION_TOKENS: dict[str, frozenset[str]] = {
    "global": frozenset(),
    "faction": frozenset({"faction"}),
    "settlement": frozenset({"settlement", "faction", "region_id"}),
    "character": frozenset({"character_record", "faction", "region_id"}),
}

_ALIASES = {
    "target faction": "target_faction",
    "character record": "character_record",
    "character type": "character_type",
    "region": "region_id",
    "nc_character_records": "nc_character_record",
}


def normalize_token(token: str) -> str:
    text = re.sub(r"\([^)]*\)", "", token or "")
    text = text.strip().lower().replace(" ", "_").strip(" ,;.")
    return _ALIASES.get(text, text)


def requirement_groups(requirements: str) -> list[set[str]]:
    """Return AND-groups joined by OR from a condition requirements string."""
    text = re.sub(r"\([^)]*\)", "", requirements or "").strip().lower()
    if not text or text == "none":
        return []
    groups: list[set[str]] = []
    for alternative in re.split(r"\s+or\s+", text):
        tokens = {
            normalize_token(part)
            for part in alternative.split(",")
            if part.strip()
        }
        tokens.discard("none")
        tokens.discard("")
        if tokens:
            groups.append(tokens)
    return groups


def available_tokens_for_context(context: str) -> set[str]:
    return set(CONTEXT_CONDITION_TOKENS.get(str(context).lower(), ()))


def available_tokens_for_exports(exports) -> set[str]:
    return {normalize_token(str(export)) for export in (exports or []) if export}


def missing_requirement(requirements: str, available: set[str]) -> str | None:
    """Return the most relevant missing token description, or None if valid."""
    groups = requirement_groups(requirements)
    if not groups:
        return None
    if any(group <= available for group in groups):
        return None
    best = min(groups, key=lambda group: len(group - available))
    return ", ".join(sorted(best - available))


def requirement_notes(requirements: str, available: set[str]) -> list[str]:
    """Return human-readable notes for tags that are not context fields.

    Unknown event-specific tags (for example ``prior_build`` or an event name
    in parentheses) are still useful information even when they are not
    available from the generated trigger base.
    """
    missing = missing_requirement(requirements, available)
    return [missing] if missing else []
