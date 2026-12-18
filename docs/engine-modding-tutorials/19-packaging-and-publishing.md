# 19. Packaging and publishing an engine mod

An engine mod is normally two artifacts:

1. an **engine build** for each port it supports — executable, matching runtime
   files/config, and the matching data package (`<port>-<config>.7z` from the
   pipeline, with `.xdb` when the configuration produces one);
2. a **mod overlay** — the loose data, campaign scripts/includes, packs, and
   plugin entries that sit under `<mod>` and are selected with the game's mod
   argument.

They are versioned separately and tested together. A mod folder alone cannot
supply a new engine condition; an engine executable alone does not include your
campaign script or plugin.

This tutorial builds on [tutorial 10](10-data-assets-and-deployment.md) (data
and mod deployment) and [tutorial 11](11-using-the-modding-tab.md) (generated
mod files). Tool paths below are relative to `<tool-repo>`; game source paths are
relative to `<repo>`.

## 19.1 Build the branch you intend to ship

The game source is built from a committed branch/ref. Local branch work in this
tool is deliberately different from the committed source:

- The local branch repository is bare. You edit in a worktree or clone, commit,
  then build the branch by name.
- The build uses the **committed tip**. Uncommitted edits in your worktree are
  not what gets built.
- Creating or merging a local branch with the tool does not push anything.
  Remote writes are separate commands and should be an explicit decision.

Typical tool commands (documented in the tool README):

```bash
# Create a local branch from the normal base and build it.
<tool-repo>/launcher/m2tw-latest-build --create-branch my-fix --from 2022
<tool-repo>/launcher/m2tw-latest-build --branch my-fix --config Release --target all

# Merge another local/remote branch into it later (auto-merge, atomic on conflict).
<tool-repo>/launcher/m2tw-latest-build --merge-into my-fix --merge origin/2022
```

The tool keeps one published build per branch label and exposes the branch's
newest kept run; a package manifest records the branch and the source commit.
The Linux pipeline's run directory contains `manifest.json`, hashes, the build
log, and the packages. `--branch` is the label used for retention and
installation; `--ref` is the git ref the guest actually builds. For a local
branch the tool resolves the ref for you. Do not mix a package from one
configuration (for example `Retail`) with a binary, `.xdb`, or data tree from
another configuration.

Release hygiene:

- Build and test the exact configuration you publish. Use `Release`/`Fast` for
  iteration, but make the release artifact from a deliberate build of the same
  source.
- Make the package's commit stamp and hashes match the branch you tested. The
  executable carries the imported commit; `src/git_version.h` contains the full
  commit for the build.
- If you only changed data, you do not need a new engine package; ship the data
  change through the mod or a matching data package.
- If you changed a shared engine feature, build and test both ports before
  calling the release shared.

## 19.2 Install into a test folder, not your play folder

The build tool supports per-branch install targets. The settings are
semicolon-separated `branch=/absolute/game/folder` entries; a branch target
installs after every successful build of that branch, even when the global
auto-install switch is off. The examples in the tool README use:

```text
M2TW_BRANCH_REX_DIRS="2022=<game-dir-rex>;my-fix=<game-dir-rex-test>"
M2TW_BRANCH_M2EX_DIRS="2022=<game-dir-m2ex>;my-fix=<game-dir-m2ex-test>"
```

Rules that matter in practice:

- Targets must be absolute folders. Malformed and relative entries are ignored
  with a warning.
- Steam library folders are refused. Test in a copy/separate install, not by
  overwriting a Steam-managed game folder.
- The **Games** tab is the safer editor for these mappings; the launcher
  `--dry-run` prints the resolved targets before a build.
- After installing an engine build, run the headless menu/campaign/battle load
  tests if you want a quick install smoke test. A battle PASS means the battle
  loaded to `Conflict Phase`, not that your feature works.

Then put the mod in its own folder and launch it with the port's mod argument:

```text
; REX
REX.exe -mod:<mod> -strat:<campaign>

; M2EX
M2EX.exe --features.mod=<mod> --misc.bypass_to_strategy=<campaign>
```

Use the actual campaign folder name for the campaign you scoped. Test with a
clean base install plus the mod; do not test by copying your changed files over
the base data. A base-data overwrite hides missing-file and overlay-priority
bugs.

## 19.3 Loose overlay or packs

The install is an overlay. A mod wins over the base game for the same path; packs
participate in the same overlay rather than being a separate universe. The
practical consequences:

- Loose files are easier to inspect and iterate on. Start with a test mod.
- Packs are appropriate for distribution when the asset pipeline requires them,
  but a pack still follows the scope/mount rules. Keep the loose test mod to
  diagnose which copy is winning.
- The engine's VFS logs mounted packs/scopes at startup. Check those lines when a
  file appears to be missing or the wrong version.
- If you ship a mod with generated campaign includes or plugin modules, those
  files must be in the same delivered overlay as the campaign/script entry that
  references them. Do not ship the modified `campaign_script.txt` without the
  `m2tw_build_manager/` include directory (or the reverse).
- Test the exact form you ship: pack-only, loose-only, or both. A loose file in
  a test mod can mask a missing file in a pack.

The pack formats and staging roots are covered in tutorial 10; this section only
adds the engine-mod packaging consequence: the engine package and the mod
overlay are separate layers, and both must be present for the build to behave as
tested.

## 19.4 Campaign include files

The Modding tab's campaign output writes a per-event include under the campaign
folder and adds one managed `include_script` block to the campaign script:

```text
<mod>/data/world/maps/campaign/<campaign>/campaign_script.txt
<mod>/data/world/maps/campaign/<campaign>/m2tw_build_manager/<slug>.txt
```

The campaign script gets a block shaped like:

```text
; >>> m2tw-build-manager: event MyEvent >>>
include_script m2tw_build_manager/my_event.txt
; <<< m2tw-build-manager: event MyEvent <<<
```

`include_script` resolves the path relative to the including script first, then
from the data root, in both ports. The tool writes the include under the
campaign folder, so the relative path matches. If the include file is missing,
the script parser reports that it could not open the included script; the block
and file must be packaged together. Keep the marker block intact — re-running
the deploy step replaces the managed block rather than appending a second
include. Existing campaign scripts are backed up before modification under:

```text
<mod>/.m2tw-build-manager/backups/<UTC-stamp>/<relative-path>
```

The backups are local tool state. Do not ship them in a player package; remove
or ignore that directory in your release process. The engine's `.gitattributes`
pins data `.txt` files to CRLF; a newly created include from the tool is written
from Python text, so check the line endings if your release process requires
CRLF. The script parser normalizes line endings when reading script files, but
the repository data convention is CRLF.

For a custom include, prefer a `m2tw_build_manager/`-style path below the
campaign directory rather than absolute paths or `..`, and test on both ports
from a copy of the campaign script. A missing include is a parse/setup error, not
a silent no-op.

## 19.5 Plugin entry coexistence

### Squirrel

A Squirrel plugin is a `script/manifest.nut` returning a table with `name`,
`entry`, and optional `apiVersion`. Each plugin scope is loaded base-first, and
each manifest's entry is pinned to its own scope; a mod entry does not replace
the base entry of the same name. The tool's Squirrel output:

- writes `<mod>/script/m2tw_build_manager/<slug>_events.nut`;
- appends a managed `require("m2tw_build_manager/<slug>_events")` block to the
  mod manifest's entry (or to `<mod>/script/main.nut`);
- creates a minimal `script/manifest.nut` and `main.nut` if the mod has neither;
- parses and extends an existing manifest's `entry` rather than overwriting it.

When shipping:

- Keep `manifest.nut`, the entry module, the generated module, and all
  `require` targets together as a path set.
- Keep the marker blocks around generated `require` lines; they allow the tool to
  update its own line without duplicating it.
- Avoid generic module names that collide with another plugin. The generated
  `m2tw_build_manager/` prefix is intentional.
- Squirrel `::` root-table assignments are last-writer-wins across plugins; a
  generated module and another plugin claiming the same global can overwrite each
  other.
- The mod's `script/` tree is an overlay: a file at the same path as a base
  script replaces that path, while a manifest adds a plugin. Decide which model
  you are shipping.

### EOP-Lua

EOP-Lua has one plugin entry per active game, resolved through the overlay:

```text
eopdata/eopscripts/luapluginscript.lua          # current layout
youneuoy_data/plugins/lua/luapluginscript.lua   # historical layout
```

The modern layout wins when both exist. The tool's Lua output writes
`<mod>/eopdata/eopscripts/m2tw_build_manager/<slug>_events.lua` and appends a
managed `require` block to the mod's `luapluginscript.lua` (creating the entry
if needed). It does not add a Squirrel manifest for Lua. There is no
directory-of-plugins behavior to rely on: if two mods each ship their own EOP
entry, only the active overlay's entry is used. Keep the whole set — entry,
generated modules, and any `require` dependencies — in the same mod overlay.

Lua also has one global handler per event token. A generated module that defines
an existing `on<Event>` handler can replace the mod's handler. Inspect the
existing entry before enabling a generated module; the generated `require` is
not additive if the global name collides.

## 19.6 Versioning, backups, and a release record

For an engine mod, record at least:

- source branch and full commit of the game tree;
- tool version and branch label used for the build (the build manifest records
  the source branch);
- port(s), configuration (`Release`, `Retail`, etc.), and the package hash;
- mod version and the campaign(s) tested;
- any data-only files shipped separately from the engine package;
- whether a save was tested from the previous release.

Backups come from two layers:

- **Source/build**: commit engine changes on a branch; local branches are kept in
  the branch repository, and old published runs are retained by the pipeline.
  A local branch build does not include uncommitted worktree edits.
- **Mod files**: the deploy step backs up existing files it modifies under
  `.m2tw-build-manager/backups/`. Keep this directory while editing locally; do
  not include it in a player download. Keep a copy of the original
  `campaign_script.txt`/plugin entry if you are not using the tool's backup.

A player-facing package should be reproducible from the recorded commit and
configuration. If you changed C++ and script docs, keep the matching generated
script reference with the source commit. If you changed only a campaign include
or plugin, the mod-only release does not need a new engine binary; state that in
the release notes so testers know which artifact to update.

## 19.7 What must be rebuilt

| Change | Engine rebuild? | Ship/update |
|---|---|---|
| New native event, hook, condition, script command, C++ action, event export row, or scripting binding | Yes, affected port(s) | New engine package plus the mod if the feature is exposed through data |
| Generated C++ from the Modding tab's native hook | Yes | The generated code goes into the source branch and is built; the tool itself is not needed at runtime |
| Generated campaign monitor or Squirrel/EOP-Lua plugin | No engine rebuild | Ship the include/plugin files and entry changes in the mod overlay |
| Campaign script, campaign include, `descr_*`, data, plugin module | No | Ship in the mod overlay/pack; restart the campaign or reload as appropriate |
| Changed source data under `data_m2tw`, `data_rtw`, `data_shared` | No C++ rebuild | It must be packaged or copied into the game/mod; editing the source tree alone does not install it |
| Build-tool action/vocabulary change | No engine rebuild | It changes generation only; regenerate the tool outputs and rebuild the engine only for generated C++ |
| Documentation-only change to the scripting reference | No | Regenerate with the rebuilt binary; commit/check it |

The Modding tab is a generator. Its Python changes do not ship to players and do
not change the engine by themselves. What ships is the generated C++ (requiring
an engine build) or the generated data/scripts (requiring no engine build).

## 19.8 Release checklist

- [ ] The engine branch/commit and configuration are recorded; the package
      manifest/hash matches the build I tested.
- [ ] Both ports were built and installed if the feature is shared. The mod was
      tested against the installed engine build, not against a source checkout.
- [ ] The test installation uses a separate test folder/mod; base data was not
      overwritten.
- [ ] I tested the exact overlay form I ship (loose, pack, or both), including
      every campaign include and plugin entry.
- [ ] Campaign include blocks are intact and their files are in the package.
- [ ] Squirrel manifest/entry and EOP-Lua entry changes are included, and no
      generated `require` marker is duplicated.
- [ ] The engine package contains the executable, runtime, matching data, and
      `.xdb` for a Retail configuration.
- [ ] A save/load check was done when persisted state or counters changed;
      old-save compatibility is stated honestly.
- [ ] Backup/tool-state directories and temporary diagnostic logs are excluded
      from the player package.
- [ ] A clean-install smoke test and at least one real monitor/plugin assertion
      passed in each claimed port.
- [ ] The release notes say what must be updated (engine, mod, or both), the
      branch/commit, and the known limitations.

See also: [REX/M2EX parity test matrix](18-rex-m2ex-parity-test-matrix.md) ·
[tutorial index](README.md)
