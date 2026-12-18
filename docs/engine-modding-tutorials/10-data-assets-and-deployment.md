# 10. Data, assets, and mod-side deployment

Not every change needs a new binary. A large part of modding—campaign scripts,
text, `descr_*` files, unit/building data, UI assets, and plugin scripts—lives
in data and can be tested without touching the engine. This tutorial explains
which layer owns a change and how that layer reaches a test installation.

## 10.1 Which kind of change is it?

| Change | Where it belongs | Engine rebuild? | How to test |
|---|---|---|---|
| Campaign logic and event actions | `<mod>/data/world/maps/campaign/<campaign>/campaign_script.txt` or a trigger/advice data file | No | Load the campaign, inspect the log / behavior |
| Text/localization, UI data, `descr_*` data | `<mod>/data/...` (or a pack) | No | Start the relevant screen/campaign/battle |
| Squirrel/Lua plugin | `<mod>/script/...` or an EOP Lua entry under the mod | No | `--script.extra_dir`, `script_reload`, or a mod launch |
| A new trigger token / condition / hook | Engine C++ | Yes, affected ports | Build + install + run a test campaign |
| A new scripting binding | Engine C++ and generated API reference | Yes, affected ports | Build, regenerate/check docs, run script tests |
| A change to base data compiled into a release package | `data_m2tw/`, `data_rtw/`, or `data_shared/` | No | Package/install, then load |
| A change to engine behavior used by a mod | Engine binary + runtime | Yes | Install the build; a mod folder alone cannot supply it |

If a change can be done as an event monitor action, it is almost always better
to keep it in data. A C++ change creates a new binary that players must install,
whereas a campaign script can be shipped and updated inside a mod.

## 10.2 Source data roots and packaging

The source tree has three data roots:

```text
data_rtw/       REX package data (including data/, bi/, alexander/, script/)
data_m2tw/      M2EX package data (including data/, mods/, packs/, script/)
data_shared/    files staged into both packages
```

`build.py`:

1. builds the solution if requested;
2. copies the game executable (and the `.xdb` for Retail);
3. copies the runtime DLLs;
4. copies the port's data root;
5. stages `data_shared/` on top of the release directory;
6. verifies that shared files are present and byte-identical;
7. optionally archives the result as `REX.7z` / `M2EX.7z`.

The shared-data helper refuses collisions. If a file exists as a file in
`data_shared/` and as a file or directory in the port data tree, the staging
step fails rather than silently choosing one. Check before packaging:

```bash
python3 util/shared_data.py check --port all
```

`data_shared/` is the right place for assets that must be identical in both
games, including the base `script/` plugin and shared UI shaders. It is the
wrong place for a file that needs different contents per port; put those files
in each port's data tree.

The source tree's data roots are not necessarily a complete unpacked copy of an
installed game. Large vanilla content can live in packs or be supplied by the
installation. Do not "clean up" missing base files in the source tree based on
what you see in an unpacked installation; scope your edits to files your build
and mod actually need.

## 10.3 A mod is an overlay

A typical mod root looks like:

```text
<mod>/
  data/
    ...
  script/
    manifest.nut          # Squirrel plugin, optional
    main.nut
    modules/              # optional modules loaded by the base script
  packs/                  # optional; mod-authored packs
```

At runtime, the active game's data lookup walks overlay scopes from highest to
lowest priority. The details are documented in `docs/io_rewrite_scope.md` and
`docs/pack_formats.md`. The practical behavior:

- a loose file in the active mod overrides the same relative path in the base
  game (subject to the engine's mount order);
- packs are mounted into scopes; a pack is not a magic exception to the overlay
  model;
- the base game's data is the lowest-priority fallback.

For a normal test:

```text
; REX
REX.exe -mod:<mod> -strat:imperial_campaign

; M2EX
M2EX.exe --features.mod=<mod> --misc.bypass_to_strategy=imperial_campaign
```

The installed tree also has a campaign folder such as `imperial_campaign` under
the relevant expansion/mod data. Use the actual campaign name of the screen you
want to reproduce. REX expansions use the same idea under their own roots (for
example BI and Alexander setups).

Using a mod folder:

- keeps the base game install untouched;
- makes it obvious which files your change depends on;
- lets you test multiple branches/builds against the same base;
- avoids shipping a "mod" that only works because the tester overwrote base
  files.

For scripts specifically, the active mod's `script/` tree overrides base script
files, and Squirrel plugins are loaded base-first with each manifest's entry
pinned to its own scope. See
[tutorial 6](06-scripting-plugins-lua-squirrel-eop.md).

## 10.4 Line endings: preserve the data format

This repository pins line endings deliberately:

- data `.txt` files under `data_m2tw` and `data_rtw` are CRLF;
- engine source under `src/` is LF;
- project files are LF;
- localization text under `text/` is left byte-exact as UTF-8;
- shader output has specific exceptions.

`CODING_CONVENTION.md` is explicit: **`descr_*` files must be CRLF.** A lone LF
can corrupt the parser state and produce assertions that look unrelated to the
file you edited. Do not use an editor or script that normalizes line endings
across a whole data file.

Before working:

```bash
git config core.autocrlf false
```

After working:

```bash
git status
git diff --stat
git diff --numstat
```

A diff that shows the whole file changed when you edited two lines is a
line-ending event. Fix it before continuing; do not commit a whole-file
normalization as part of a mod or engine change.

If you copy a campaign script from an installed game into a mod, use a binary-
safe copy/editor or explicitly convert to CRLF in a controlled way for the
target data file. Check the original file's convention first.

## 10.5 Data-only test loop

For a data/script change:

1. Put the file at its expected path under `<mod>/data` or `<mod>/script`.
2. If the engine caches data, restart the campaign/battle (or restart the game)
   so it reads the new file. Scripts may have a reload command, but campaign
   scripts and many databases are read at setup.
3. Check the overlay and log for parse errors or "file not found" warnings.
4. If the change belongs in a release package rather than a mod, copy it back
   into the correct source data root and package; do not assume a file added
   under `data_shared` is automatically in the right port tree.

No `REX.exe`/`M2EX.exe` rebuild is required for this loop. If the data-only
change doesn't behave, first verify that the game is actually loading your file
(path, campaign name, mod argument, pack priority), not whether the compiler
needs to run.

## 10.6 When an engine rebuild is required

You need a rebuild when you change:

- a trigger class, hook, condition, or C++ action;
- an event export table row (the script layer must see the new table);
- the scripting runtime or a binding;
- an engine-owned data schema or serialization path.

Build the affected solution and install its executable, runtime, and matching
data package. Do not copy one `REX.exe` from one configuration into a package
built for another configuration, and do not mix an executable with a stale
`.xdb`. For Retail packages, keep the matching executable, `.xdb`, runtime, and
data together.

The Linux pipeline's branch build is the safer way to do this because it records
which branch/commit was built and packages the matching data. Switching a branch
in a source checkout does not update any installed game; only a successful
build/install step does.

## 10.7 Packaging and pack assets

`build.py` packages the game data; the built `medieval2.sln` also produces the
modder pack tool (shipped as `tools/pack.exe` and related files). The pack/PAK
formats are documented in `docs/pack_formats.md`. For most trigger and script
work you do not need to author packs:

- loose files are easier to iterate on and easier to inspect in a log;
- pack only when you are ready to distribute or when the asset pipeline
  requires it;
- a pack still participates in the overlay; keep a test mod with loose files to
  diagnose what is winning.

If you do create a pack, test both "pack only" and "pack + loose override" cases.
The engine's VFS logs the mounted packs and scopes at startup; read those lines
when an asset unexpectedly fails to resolve.

## 10.8 Deployment checklist for a player-facing change

For a data-only release:

```text
<mod>/
  data/...
  script/...             # if the mod ships plugins
  tools?                # normally not needed; the game package ships tools
```

Document the exact launch argument for each game and the campaign(s) affected.
Test with a clean install and the mod, not with the mod merged into base data.

For an engine + data release:

1. Build the matching configuration for the port(s).
2. Install the full package (executable, `.xdb` where present, runtime, data).
3. Keep the mod's data/scripts separate and test them with both ports if the
   feature is shared.
4. Run the headless smoke and then an actual event/monitor test. The smoke test
   only proves loading.
5. Include the source commit and build stamp from `system.log.txt` in your own
   test notes so a report can be reproduced.

Do not publish or push anything from a local test branch unless the user or
maintainer explicitly asked for it. This tutorial set is for local development.

## 10.9 Common deployment failures

| Symptom | Check |
|---|---|
| Edited source file has no effect | The installed build/game is still the old one; data was not repackaged; or the game loaded a different mod path |
| A data-only change needs a restart to appear | Some databases/scripts are read at setup; expect to restart the campaign/game |
| Pack overrides disappear | Overlay mount order or a pack with a different scope; check startup VFS log |
| Whole file diff after two-line edit | CRLF/LF normalization; restore the file and re-edit with line endings preserved |
| Works in a copied game folder but not a clean install | Missing base data/pack, missing runtime DLL, or a stale installed binary; compare package contents and build stamp |
| Engine build works but players see old data | Executable installed without matching packaged data/runtime, or mod uses a source data path that was not staged |
| Data_shared build fails | A path collision between `data_shared` and a port data tree; run `util/shared_data.py check --port all` |
| A new event works locally but a distributed mod crashes | Players lack the rebuilt executable/export table; engine changes cannot be delivered by a data-only mod |

## 10.10 Checklist

- [ ] I know whether this change is data, script, or engine C++.
- [ ] The test file lives in a mod, and the game is launched with the matching
      mod argument.
- [ ] I preserved CRLF/LF conventions and inspected the diff for whole-file
      normalization.
- [ ] I understand that `data_shared` is staged into both packages and checked
      for collisions.
- [ ] I packaged/installed the matching executable, `.xdb`, runtime, and data for
      an engine change.
- [ ] I tested from a clean install and not only from a modified base directory.
- [ ] I archived the engine/build logs needed to reproduce the result.
- [ ] I did not push or publish anything unless explicitly asked.

Back to the [index](README.md).
