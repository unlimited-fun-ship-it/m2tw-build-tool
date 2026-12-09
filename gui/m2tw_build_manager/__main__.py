#!/usr/bin/env python3
"""Entry point for the M2TW Build Manager GUI.

Works both ways so the bash wrapper can call this file directly while tests use
the package form:

  * ``python3 -m gui.m2tw_build_manager``           (repository root on sys.path)
  * ``python3 gui/m2tw_build_manager/__main__.py``  (wrapper; bootstraps sys.path)
"""

import os
import sys


def _bootstrap_path():
    if __package__ in (None, ''):
        # realpath: __main__.py may be reached through a symlink (installed paths)
        repo_root = os.path.dirname(
            os.path.dirname(os.path.dirname(os.path.realpath(__file__))))
        if repo_root not in sys.path:
            sys.path.insert(0, repo_root)


def _early_cli(argv):
    """Handle --version / --check-updates before importing PyQt5.

    These are useful on machines where the GUI dependencies are not installed
    yet (e.g. to discover a newer release before installing PyQt5).  Returns
    None when the request is not an early-CLI one.
    """
    args = list(argv or [])
    if not any(arg in ('--version', '--check-updates') for arg in args):
        return None
    import argparse
    _bootstrap_path()
    from gui.m2tw_build_manager import paths, updates

    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument('--repo-dir', metavar='PATH', default=None)
    parser.add_argument('--check-updates', action='store_true')
    parser.add_argument('--version', action='store_true')
    parser.add_argument('--config', metavar='PATH')
    parser.add_argument('--github', action='store_true')
    parser.add_argument('--github-signin', action='store_true')
    known, _rest = parser.parse_known_args(args)
    repo = paths.repo_dir(known.repo_dir)
    version, source = paths.tool_version_details(repo)
    if known.check_updates:
        result = updates.check_for_updates(version)
        print(result.message())
        return 0 if result.ok else 1
    from gui.m2tw_build_manager import __app_name__, __version__
    print('%s GUI %s' % (__app_name__, __version__))
    print('Tool version: %s (from %s)' % (version, source))
    return 0


def _import_window():
    if __package__ not in (None, ''):
        from . import window  # type: ignore[import-not-found]
        return window
    _bootstrap_path()
    from gui.m2tw_build_manager import window  # noqa: PLC0415
    return window


def main(argv=None):
    args = sys.argv[1:] if argv is None else argv
    early = _early_cli(args)
    if early is not None:
        return early
    window = _import_window()
    return window.run_cli(args)


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
