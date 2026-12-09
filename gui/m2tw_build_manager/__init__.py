"""M2TW Build Manager — PyQt5 configuration GUI for the REX/M2EX build tool.

The GUI is a thin front-end: it edits the launcher environment file
(``~/.config/m2tw-latest-build.env``) and drives the existing command line
tools.  It never builds, installs or deletes anything by itself.

Run it with ``python3 -m gui.m2tw_build_manager`` from the repository root, or
with the executable wrapper ``gui/m2tw-build-manager``.
"""

__version__ = '1.3'
__app_name__ = 'M2TW Build Manager'
