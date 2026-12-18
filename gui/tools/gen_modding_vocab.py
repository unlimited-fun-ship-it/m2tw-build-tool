#!/usr/bin/env python3
"""Generate the plain-language event/condition vocabulary for the Modding tab.

The Build Manager's Modding tab reads ``m2tw_build_manager/modding_vocab.json``.
That file is generated from the engine source's own documentation macros, so the
tab does not need a source checkout at runtime and does not duplicate the
engine's vocabulary by hand.

Usage (from the tool repository):
    python3 tools/gen_modding_vocab.py --repo /path/to/m2tw --ref origin/2022

Only names, descriptions, exported-field lists, and condition parameters are
recorded. Author fields are deliberately not copied.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from collections import OrderedDict
from pathlib import Path

EVENT_DOC_MACRO = "DEFINE_EVENT_DOCUMENTATION_DEMON"
CONDITION_DOC_MACRO = "DEFINE_CONDITION_DOCUMENTATION_DEMON"
TRIGGER_DATA_MACRO = "DEFINE_TRIGGER_DATA"
RR_STUB_EVENT_MACRO = "DEFINE_RR_STUB_EVENT"

# Common engine abbreviations, kept as abbreviations in the friendly label.
_ACRONYMS = {
    "ai": "AI",
    "csv": "CSV",
    "edb": "EDB",
    "hp": "HP",
    "id": "ID",
    "ids": "IDs",
    "mp": "MP",
    "rng": "RNG",
    "ui": "UI",
    "xp": "XP",
}

# Source-file stems that group the vocabulary in the browser.
_PORT_PREFIXES = OrderedDict(
    (
        ("m2ex", "src/game/"),
        ("rex", "src/game_rtw/"),
    )
)

_PORT_LABELS = {
    "m2ex": "M2EX (Medieval II)",
    "rex": "REX (Rome Remastered)",
}


def _git(repo: Path, *args: str, check: bool = True) -> subprocess.CompletedProcess:
    result = subprocess.run(
        ["git", "-C", str(repo), *args],
        capture_output=True,
        text=True,
        check=False,
    )
    if check and result.returncode != 0:
        raise RuntimeError(
            "git %s failed: %s" % (" ".join(args), result.stderr.strip())
        )
    return result


def _grep_files(repo: Path, ref: str, macro: str, prefix: str) -> list[str]:
    result = _git(repo, "grep", "-l", macro, ref, "--", prefix, check=False)
    if result.returncode not in (0, 1):
        raise RuntimeError("git grep failed: %s" % result.stderr.strip())
    paths = []
    for line in result.stdout.splitlines():
        # git grep prefixes each path with "<ref>:".
        if ":" not in line:
            continue
        path = line.split(":", 1)[1]
        if path.endswith(".cpp"):
            paths.append(path)
    return sorted(set(paths))


def _read(repo: Path, ref: str, path: str) -> str:
    result = _git(repo, "show", "%s:%s" % (ref, path))
    return result.stdout


def _string_literals(body: str) -> list[str]:
    """Return all C-style double-quoted string literals in a macro body."""
    out: list[str] = []
    i = 0
    while i < len(body):
        if body[i] != '"':
            i += 1
            continue
        i += 1
        buf: list[str] = []
        while i < len(body):
            ch = body[i]
            if ch == "\\" and i + 1 < len(body):
                esc = body[i + 1]
                buf.append(
                    {
                        "n": "\n",
                        "t": "\t",
                        "r": "\r",
                        '"': '"',
                        "\\": "\\",
                    }.get(esc, esc)
                )
                i += 2
                continue
            if ch == '"':
                i += 1
                break
            buf.append(ch)
            i += 1
        out.append("".join(buf))
    return out


def _invocations(text: str, macro: str) -> list[str]:
    """Return macro invocation bodies (string-aware balanced parentheses)."""
    result: list[str] = []
    search_from = 0
    while True:
        start = text.find(macro, search_from)
        if start < 0:
            break
        open_paren = text.find("(", start + len(macro))
        if open_paren < 0:
            break
        depth = 0
        in_string = False
        escaped = False
        i = open_paren
        while i < len(text):
            ch = text[i]
            if in_string:
                if escaped:
                    escaped = False
                elif ch == "\\":
                    escaped = True
                elif ch == '"':
                    in_string = False
            else:
                if ch == '"':
                    in_string = True
                elif ch == "(":
                    depth += 1
                elif ch == ")":
                    depth -= 1
                    if depth == 0:
                        result.append(text[open_paren + 1 : i])
                        search_from = i + 1
                        break
            i += 1
        else:
            break
    return result


def _friendly(name: str) -> str:
    """Turn an engine token such as CharacterTurnStart into a plain label."""
    text = name
    # Trigger-script condition tokens commonly carry an "I_" prefix.
    if text.startswith("I_") and len(text) > 2 and text[2].isupper():
        text = text[2:]
    text = text.replace("_", " ")
    text = re.sub(r"(?<=[a-z0-9])(?=[A-Z])", " ", text)
    text = re.sub(r"(?<=[A-Z])(?=[A-Z][a-z])", " ", text)
    words: list[str] = []
    for word in text.split():
        words.append(_ACRONYMS.get(word.lower(), word))
    label = " ".join(words).strip()
    if label and label.startswith(label.lower()):
        label = label[0].upper() + label[1:]
    return label or name


def _category(path: str, suffix: str) -> str:
    stem = Path(path).stem
    if stem.endswith(suffix):
        stem = stem[: -len(suffix)]
    words = [w for w in re.split(r"[_\s]+", stem) if w]
    return " ".join(w[:1].upper() + w[1:] for w in words) or "General"


def _split_exported(value: str) -> list[str]:
    return [part.strip() for part in value.split(",") if part.strip()]


def _event_names(repo: Path, ref: str, prefix: str) -> tuple[dict[str, str], dict[str, dict]]:
    """Return trigger-token names (with source category) and RR stub docs."""
    names: "OrderedDict[str, str]" = OrderedDict()
    stubs: dict[str, dict] = {}

    for path in _grep_files(repo, ref, TRIGGER_DATA_MACRO, prefix):
        text = _read(repo, ref, path)
        for match in re.finditer(
            r'DEFINE_TRIGGER_DATA\(\s*[A-Za-z_]\w*\s*,\s*"([^"]+)"', text
        ):
            names.setdefault(match.group(1), _category(path, "_triggers"))

    for path in _grep_files(repo, ref, RR_STUB_EVENT_MACRO, prefix):
        text = _read(repo, ref, path)
        # Skip the #define line itself; only actual invocations carry a name.
        for line in text.splitlines():
            stripped = line.strip()
            if not stripped.startswith(RR_STUB_EVENT_MACRO + "("):
                continue
            body = stripped[len(RR_STUB_EVENT_MACRO) :]
            if body.startswith("(") and body.endswith(")"):
                body = body[1:-1]
            literals = _string_literals(body)
            if len(literals) >= 3 and literals[0]:
                name = literals[0].strip()
                description = literals[1].strip()
                if description and "[RR stub" not in description:
                    description += " [RR stub: never fires]"
                names.setdefault(name, "Remastered stub")
                stubs[name] = {
                    "description": description,
                    "exports": _split_exported(literals[2]),
                }
    return names, stubs


def _event_docs(repo: Path, ref: str, prefix: str) -> dict[str, dict]:
    docs: dict[str, dict] = {}
    for path in _grep_files(repo, ref, EVENT_DOC_MACRO, prefix):
        text = _read(repo, ref, path)
        for body in _invocations(text, EVENT_DOC_MACRO):
            literals = _string_literals(body)
            # Macro definitions (e.g. the RR stub helper) have fewer literals.
            if len(literals) < 4:
                continue
            name = literals[0].strip()
            if not name:
                continue
            docs[name] = {
                "description": literals[1].strip(),
                "exports": _split_exported(literals[2]),
            }
    return docs


def _conditions(repo: Path, ref: str, prefix: str) -> list[dict]:
    entries: "OrderedDict[str, dict]" = OrderedDict()
    for path in _grep_files(repo, ref, CONDITION_DOC_MACRO, prefix):
        text = _read(repo, ref, path)
        for body in _invocations(text, CONDITION_DOC_MACRO):
            literals = _string_literals(body)
            if len(literals) < 5:
                continue
            name = literals[0].strip()
            if not name:
                continue
            if len(literals) == 8:
                requirements = literals[1]
                parameters = literals[2]
                sample = literals[3]
                description = literals[4]
            else:
                # A handful of conditions concatenate strings in their parameter
                # documentation. Keep the name/description and show the joined
                # parameter text rather than losing the entry.
                requirements = literals[1] if len(literals) > 1 else ""
                if len(literals) > 6:
                    parameters = "".join(literals[2:5]).strip()
                    sample = literals[5]
                    description = literals[6]
                else:
                    parameters = ""
                    sample = ""
                    description = literals[-1]
            if not description:
                description = "No description available."
            entry = {
                "name": name,
                "label": _friendly(name),
                "description": description.strip(),
                "requirements": requirements.strip(),
                "parameters": parameters.strip(),
                "sample": sample.strip(),
                "category": _category(path, "_state_inspection"),
            }
            old = entries.get(name)
            if old is None or (not old["description"].strip() and entry["description"]):
                entries[name] = entry
    return sorted(entries.values(), key=lambda e: (e["category"], e["name"].lower()))


def _events(repo: Path, ref: str, prefix: str) -> list[dict]:
    names, stubs = _event_names(repo, ref, prefix)
    docs = _event_docs(repo, ref, prefix)
    result = []
    for name, category in names.items():
        doc = docs.get(name, {})
        stub = stubs.get(name, {})
        description = (doc.get("description") or stub.get("description") or "").strip()
        if not description:
            description = "No description available."
        # Exports may list placeholder types; keep the engine's wording.
        exports = doc.get("exports") or stub.get("exports") or []
        result.append(
            {
                "name": name,
                "label": _friendly(name),
                "description": description,
                "exports": exports,
                "category": category,
            }
        )
    return sorted(result, key=lambda e: (e["category"], e["name"].lower()))


def build(repo: Path, ref: str, label: str) -> dict:
    commit = _git(repo, "rev-parse", ref).stdout.strip()
    ports = []
    for key, prefix in _PORT_PREFIXES.items():
        events = _events(repo, ref, prefix)
        conditions = _conditions(repo, ref, prefix)
        ports.append(
            {
                "key": key,
                "label": _PORT_LABELS[key],
                "events": events,
                "conditions": conditions,
            }
        )
    return {
        "format": 1,
        "generated_from": {
            "project": label,
            "ref": ref,
            "commit": commit,
        },
        "ports": ports,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", default=".", help="path to the m2tw git checkout")
    parser.add_argument("--ref", default="origin/2022", help="source ref to read")
    parser.add_argument("--label", default="Pannoniae/m2tw", help="source label to record")
    parser.add_argument(
        "--out",
        default=str(Path(__file__).resolve().parents[1] / "m2tw_build_manager" / "modding_vocab.json"),
        help="output JSON path",
    )
    args = parser.parse_args(argv)
    data = build(Path(args.repo), args.ref, args.label)
    output = Path(args.out)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    for port in data["ports"]:
        print(
            "%s: %d events, %d conditions"
            % (port["key"], len(port["events"]), len(port["conditions"]))
        )
    print("wrote %s" % output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
