#!/usr/bin/env python3
"""winpath_guard.py - reject source paths that cannot be checked out on Windows.

The build repository is checked out by Git for Windows on a case-insensitive
filesystem (NTFS).  A source tree that is clean on Linux can still break that
checkout: case-only duplicate paths, DOS device names, invalid characters,
trailing dots/spaces, or over-long paths.  This guard refuses such a tree
*before* a bundle is created or shipped to the guest.

Checks performed on every repository-relative POSIX path:
  * absolute paths, drive letters, UNC prefixes and backslashes
  * empty, "." or ".." components
  * reserved DOS device names in any component (CON, PRN, AUX, NUL, COM1-9,
    LPT1-9), including names with an extension such as ``CON.txt``
  * characters that Windows forbids: ``< > : " | ? * \\`` and controls
  * trailing dot or space in any component
  * component length over --max-component (default 255 characters)
  * full relative path length over --max-path (default 240 characters)
  * case-insensitive collisions between files and/or directories (Windows
    filesystems are case-insensitive, so ``Foo.txt`` and ``foo.txt`` collide)
  * a path used as both a file and a directory
  * symbolic links (Git for Windows may not reproduce them)
  * duplicate file entries (an archive hygiene warning)

Input modes (exactly one):
  --zip PATH          read names from a .zip archive
  --tree DIR          walk a checked-out source tree (skips .git)
  --list-file PATH    newline-separated relative paths ("-" for stdin)
  --list0 PATH        NUL-separated relative paths ("-" for stdin)

Output: human-readable by default, or --json.  Exit status:
  0  clean
  1  at least one violation
  2  usage or I/O error

Lengths are measured in characters (Unicode code points); Windows limits are
really UTF-16 code units, which is slightly stricter for non-BMP characters.
"""

import argparse
import json
import os
import sys
import zipfile

RESERVED_NAMES = {
    "CON", "PRN", "AUX", "NUL",
    *(f"COM{i}" for i in range(1, 10)),
    *(f"LPT{i}" for i in range(1, 10)),
}
INVALID_CHARS = set('<>:"|?*')
SHOW_LIMIT_DEFAULT = 100


class GuardError(Exception):
    """Usage or input error (exit code 2)."""


def _norm_rel(path: str) -> str:
    """Return a repository-relative path without a trailing slash."""
    if path.endswith("/"):
        return path[:-1]
    return path


def _check_path(path: str, is_dir: bool, max_path: int, max_component: int):
    """Yield violation dicts for one path (case handled separately)."""
    raw = path
    if raw == "":
        yield _violation("empty_path", raw, "empty path")
        return

    # Absolute / non-POSIX forms.
    if raw.startswith("/"):
        yield _violation("absolute_path", raw, "absolute path is not repository-relative")
        return
    if len(raw) >= 2 and raw[1] == ":" and raw[0].isalpha():
        yield _violation("drive_path", raw, "path starts with a Windows drive letter")
        return
    if raw.startswith("\\\\"):
        yield _violation("unc_path", raw, "path starts with a UNC prefix")
        return
    if "\\" in raw:
        yield _violation(
            "backslash", raw,
            "backslash is a Windows path separator; git cannot store it safely",
        )

    components = raw.split("/")
    for component in components:
        if component == "":
            yield _violation("empty_component", raw, "empty path component (double slash)")
            continue
        if component in (".", ".."):
            yield _violation(
                "traversal", raw,
                f"path component {component!r} is not allowed",
            )
            continue
        for bad in sorted(INVALID_CHARS):
            if bad in component:
                yield _violation(
                    "invalid_char", raw,
                    f"character {bad!r} is not allowed in component {component!r}",
                )
                break
        else:
            for char in component:
                if ord(char) < 0x20:
                    yield _violation(
                        "control_char", raw,
                        f"control character U+{ord(char):04X} in component {component!r}",
                    )
                    break
        if component.endswith(" ") or component.endswith("."):
            yield _violation(
                "trailing_dot_space", raw,
                f"component {component!r} ends with a dot or space",
            )
        base = component.split(".", 1)[0].upper()
        if base in RESERVED_NAMES:
            yield _violation(
                "reserved_name", raw,
                f"component {component!r} is a reserved Windows device name",
            )
        if len(component) > max_component:
            yield _violation(
                "component_too_long", raw,
                f"component {component!r} is {len(component)} characters "
                f"(max {max_component})",
            )

    length = len(raw)
    if length > max_path:
        yield _violation(
            "path_too_long", raw,
            f"path is {length} characters (max {max_path})",
        )


def _violation(kind: str, path: str, detail: str) -> dict:
    return {"kind": kind, "path": path, "detail": detail}


def _display(path: str) -> str:
    """Quote a path for human-readable output (safe for control characters)."""
    return json.dumps(path, ensure_ascii=False)


def evaluate(entries, symlinks, max_path: int, max_component: int):
    """Evaluate (path, is_dir) entries plus symlink paths; return a report dict."""
    violations = []
    seen = {}  # lower-case path -> list[(original_path, kind)]
    reported_cases = set()

    checked_files = 0
    checked_dirs = 0
    max_len = 0
    max_len_path = ""

    def register(path: str, kind: str) -> None:
        key = path.lower()
        bucket = seen.setdefault(key, [])
        for original, original_kind in bucket:
            if original != path:
                pair = tuple(sorted((original, path), key=lambda item: item.lower()))
                if pair not in reported_cases:
                    reported_cases.add(pair)
                    violations.append(
                        _violation(
                            "case_collision", path,
                            f"collides with {_display(original)} on a "
                            "case-insensitive Windows filesystem",
                        )
                    )
            elif original_kind != kind:
                violations.append(
                    _violation(
                        "path_type_conflict", path,
                        f"path is both a {'directory' if original_kind == 'dir' else 'file'} "
                        f"and a {'directory' if kind == 'dir' else 'file'}",
                    )
                )
            elif kind == "file":
                violations.append(
                    _violation("duplicate_path", path, "duplicate file entry")
                )
        bucket.append((path, kind))

    for path, is_dir in entries:
        kind = "dir" if is_dir else "file"
        if kind == "file":
            checked_files += 1
        else:
            checked_dirs += 1

        for violation in _check_path(path, is_dir, max_path, max_component):
            violations.append(violation)

        if len(path) > max_len:
            max_len = len(path)
            max_len_path = path

        # Register the path and every ancestor directory so that case-only
        # directory collisions are caught even when no explicit dir entry exists.
        parts = path.split("/")
        for index in range(1, len(parts)):
            ancestor = "/".join(parts[:index])
            register(ancestor, "dir")
        register(path, kind)

    for path in symlinks:
        violations.append(
            _violation(
                "symlink", path,
                "symbolic links may not be reproducible by Git for Windows",
            )
        )

    # Stable, useful ordering: kind then path.
    violations.sort(key=lambda item: (item["kind"], item["path"].lower(), item["path"]))
    total = len(violations)
    return {
        "checked": {
            "files": checked_files,
            "dirs": checked_dirs,
            "total": checked_files + checked_dirs,
        },
        "max_path_length": max_len,
        "max_path_path": max_len_path,
        "max_path_allowed": max_path,
        "max_component_allowed": max_component,
        "violations_total": total,
        "violations": violations,
        "clean": total == 0,
    }


def iter_zip_entries(path: str):
    try:
        archive = zipfile.ZipFile(path, "r")
    except (OSError, zipfile.BadZipFile) as exc:
        raise GuardError(f"cannot read zip archive {path!r}: {exc}") from exc
    entries = []
    with archive:
        for info in archive.infolist():
            name = info.filename
            if name == "":
                continue
            is_dir = name.endswith("/")
            raw = _norm_rel(name)
            if raw == "":
                continue
            entries.append((raw, is_dir))
    return entries, []


def iter_tree_entries(root: str):
    if not os.path.isdir(root):
        raise GuardError(f"not a directory: {root!r}")
    root = os.path.abspath(root)
    entries = []
    symlinks = []
    for dirpath, dirnames, filenames in os.walk(root, topdown=True, followlinks=False):
        # Prune .git and symlinked directories; never include them in checks.
        for name in list(dirnames):
            full = os.path.join(dirpath, name)
            rel = os.path.relpath(full, root).replace(os.sep, "/")
            if name == ".git":
                dirnames.remove(name)
                continue
            if os.path.islink(full):
                dirnames.remove(name)
                symlinks.append(rel)
        for name in filenames:
            full = os.path.join(dirpath, name)
            rel = os.path.relpath(full, root).replace(os.sep, "/")
            if os.path.islink(full):
                symlinks.append(rel)
                continue
            entries.append((rel, False))
        if dirpath != root:
            rel_dir = os.path.relpath(dirpath, root).replace(os.sep, "/")
            entries.append((rel_dir, True))
    entries.sort(key=lambda item: (item[0].lower(), item[0], item[1]))
    symlinks.sort()
    return entries, symlinks


def iter_list_entries(path: str, separator: str):
    try:
        if path == "-":
            data = sys.stdin.buffer.read()
        else:
            with open(path, "rb") as handle:
                data = handle.read()
    except OSError as exc:
        raise GuardError(f"cannot read path list {path!r}: {exc}") from exc
    if separator == "\0":
        raw_items = data.split(b"\0")
    else:
        raw_items = data.split(b"\n")
    entries = []
    for raw in raw_items:
        if separator == "\n":
            raw = raw.rstrip(b"\r")
        if raw == b"":
            continue
        try:
            name = raw.decode("utf-8")
        except UnicodeDecodeError as exc:
            raise GuardError(f"path list is not valid UTF-8: {exc}") from exc
        is_dir = name.endswith("/")
        name = _norm_rel(name)
        if name == "":
            continue
        entries.append((name, is_dir))
    return entries, []


def _read_args(argv):
    parser = argparse.ArgumentParser(
        description="Validate repository paths against Windows checkout constraints.",
        epilog="Exit status: 0 clean, 1 violations, 2 usage/IO error.",
    )
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--zip", metavar="PATH", help="read entry names from a .zip archive")
    group.add_argument("--tree", metavar="DIR", help="walk a checked-out source tree")
    group.add_argument("--list-file", metavar="PATH", help="newline-separated relative paths ('-' = stdin)")
    group.add_argument("--list0", metavar="PATH", help="NUL-separated relative paths ('-' = stdin)")
    parser.add_argument("--max-path", type=int, default=240
                        , help="maximum relative path length in characters (default: 240)")
    parser.add_argument("--max-component", type=int, default=255
                        , help="maximum component length in characters (default: 255)")
    parser.add_argument("--json", action="store_true", help="print a JSON report")
    parser.add_argument("--quiet", action="store_true", help="only print the summary (human mode)")
    parser.add_argument("--show-limit", type=int, default=SHOW_LIMIT_DEFAULT,
                        help=f"maximum violations to print (default: {SHOW_LIMIT_DEFAULT})")
    args = parser.parse_args(argv)
    if args.max_path < 1 or args.max_component < 1 or args.show_limit < 0:
        parser.error("length limits must be positive")
    return args


def main(argv=None) -> int:
    args = _read_args(sys.argv[1:] if argv is None else argv)

    try:
        if args.zip is not None:
            entries, symlinks = iter_zip_entries(args.zip)
        elif args.tree is not None:
            entries, symlinks = iter_tree_entries(args.tree)
        elif args.list_file is not None:
            entries, symlinks = iter_list_entries(args.list_file, "\n")
        else:
            entries, symlinks = iter_list_entries(args.list0, "\0")
    except GuardError as exc:
        print(f"winpath_guard: error: {exc}", file=sys.stderr)
        return 2

    report = evaluate(entries, symlinks, args.max_path, args.max_component)

    if args.json:
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        shown = report["violations"][: args.show_limit]
        for violation in shown:
            print(
                "VIOLATION kind={kind} path={path} detail={detail}".format(
                    kind=violation["kind"],
                    path=_display(violation["path"]),
                    detail=violation["detail"],
                )
            )
        hidden = report["violations_total"] - len(shown)
        if hidden > 0:
            print(f"... {hidden} more violation(s) not shown (use --json)")
        if not args.quiet or report["violations_total"] > 0:
            checked = report["checked"]
            print(
                "SUMMARY checked_files={files} checked_dirs={dirs} "
                "violations={total} max_path_length={max_len} max_path={path}".format(
                    files=checked["files"],
                    dirs=checked["dirs"],
                    total=report["violations_total"],
                    max_len=report["max_path_length"],
                    path=_display(report["max_path_path"]),
                )
            )

    return 0 if report["clean"] else 1


if __name__ == "__main__":
    sys.exit(main())
