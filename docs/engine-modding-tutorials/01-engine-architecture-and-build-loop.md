# 1. Engine architecture, source layout, and the build loop

This tutorial gives you the map before the surgery. The important surprise for a
modder coming from data-only M2TW/RTW modding is that the two ports share a large
part of their C++ source tree. "M2EX code" and "REX code" are not two cleanly
separated directories.

## 1.1 The two targets

| | REX | M2EX |
|---|---|---|
| Game | Rome: Total War | Medieval II: Total War |
| Solution | `romans.sln` | `medieval2.sln` |
| Binary | `REX.exe` | `M2EX.exe` |
| Source emphasis | `src/game_rtw/` plus shared `src/game/` | `src/game/` |
| Port define | `RTW` | not defined |
| Data package root | `data_rtw/` | `data_m2tw/` |
| App id | `4760` | `4700` |

Both targets are x64 MSVC projects. The repository does not build a native Linux
binary; the Linux build pipeline orchestrates the Windows build. The manual
upstream commands in `docs/HOW_COMPILE.md` are:

```bat
msbuild medieval2.sln /t:NvTriStrip /p:Configuration=Release /p:Platform=x64
msbuild medieval2.sln /p:Configuration=Release /p:Platform=x64 /m

msbuild romans.sln /t:NvTriStrip /p:Configuration=Release /p:Platform=x64
msbuild romans.sln /p:Configuration=Release /p:Platform=x64 /m
```

`/m` matters. The first line builds the `NvTriStrip` prerequisite once per
configuration. The upstream packaging script is `build.py`:

```bat
py build.py m2 --release --build
py build.py rtw --release --build --pack
py build.py all --build
```

The Linux pipeline wraps the same solutions and packaging; use its Build Manager
or branch-build/install controls when you do not need to reproduce a step by
hand. The commands above are useful when reading a CI log or reproducing a
failure on the Windows builder.

Outputs are under:

```text
bin\medieval2\<Configuration>\M2EX.exe
bin\romans\<Configuration>\REX.exe
```

The corresponding `.pdb` and, for a Retail build, `.xdb` live alongside the
binary. `build.py` also copies the runtime DLLs and the relevant data tree into
the release directory, and stages `data_shared/` over both games.

## 1.2 Why `src/game` and `src/game_rtw` both exist

The REX solution consumes files from both directories. The exact split is
project-driven, not directory-driven. A useful inspection command is:

```bash
git -C <repo> grep -n 'campaign_triggers.cpp' -- romans.vcxproj medieval2.vcxproj
```

You will see:

- `medieval2.vcxproj` compiles `src\game\campaign_triggers.cpp`;
- `romans.vcxproj` compiles `src\game_rtw\campaign_triggers.cpp`.

But other files, especially the scripting runtime and many gameplay systems, are
compiled by both projects from `src/game/`. They rely on:

- the `RTW` preprocessor define in the REX project;
- `src/game_rtw/rtw_include_alias.h`, which redirects includes to REX-specific
  headers where a same-named M2 header exists;
- `src/res/romans_config.h`, force-included into REX translation units, which
  asserts `RTW` is defined and sets REX feature macros.

The practical rule is:

> If you edit `src/game/foo.cpp`, check whether `romans.vcxproj` also compiles it.
> If it does, wrap M2-only code in `#ifndef RTW` and add the REX implementation
> or a safe fallback.

The reverse is also true: adding a REX-only file to `src/game_rtw` does nothing
for M2EX unless the M2 project also consumes a shared implementation.

`CODING_CONVENTION.md` states the cross-port rule plainly: fixes in `src/game/`
mirror to `src/game_rtw/` unless there is a specific reason not to. Do not treat
one port as an afterthought until a player reports the crash.

## 1.3 The trigger-event half of the engine

The trigger system is the clearest example of the shared/port split.

Both trees have:

- `triggers.h` — the `EVENT_TRIGGER` base class, context base classes
  (`FACTION_EVENT_TRIGGER`, `SETTLEMENT_EVENT_TRIGGER`, character and battle
  bases), and the `DECLARE_TRIGGER_DATA` / `DEFINE_TRIGGER_DATA` macros;
- `campaign_triggers.{h,cpp}`, `character_triggers.{h,cpp}`,
  `settlement_triggers.{h,cpp}`, `mission_triggers.{h,cpp}`,
  `battle_triggers.{h,cpp}`, and `ui_triggers.{h,cpp}` — concrete event classes
  and their tokens;
- `triggers.cpp` — `EVENT_TRIGGER::process_triggers`, which notifies the script
  layer and then evaluates trait/advice triggers.

Each port has a different trigger token set and a different set of context
methods. For example, `SETTLEMENT_EVENT_TRIGGER` in M2EX exposes `religion()` in
addition to `faction()`, `settlement()`, and `region_id()`; REX's settlement base
does not expose `religion()`. That difference is visible in the generated event
payload tables.

The scripting fan-out is shared source. `src/game/scripting/EventDispatch.cpp`
is compiled into both engines, includes `scripting/EventExports.h`, and that
header selects either:

```cpp
#ifdef RTW
#include "scripting/generated/event_exports_rtw.h"
#else
#include "scripting/generated/event_exports_m2.h"
#endif
```

The tables use different `Accessor` bit layouts, so a row copied from one port to
the other is not automatically correct. See
[tutorial 7](07-rex-vs-m2ex-porting.md).

## 1.4 Where data and scripts live

The source repository contains three data roots:

| Root | Purpose |
|---|---|
| `data_rtw/` | REX game data. Contains `data/`, the BI and Alexander trees, and `script/`. |
| `data_m2tw/` | M2EX game data. Contains `data/`, `mods/`, `packs/`, and `script/`. |
| `data_shared/` | Files staged into both packages. Contains shared data and the base `script/` plugin (including `script/manifest.nut`). |

`build.py` copies the port's data root into the release directory and then calls
`util/shared_data.py` to stage and verify `data_shared/`. `data_shared` must not
collide with a path already present in either port tree; the verifier treats a
file/directory collision as an error. Run:

```bash
python3 util/shared_data.py check --port all
```

Data paths are not all in the repository. The source data tree is an input to the
pack builder and is deliberately incomplete in places. Vanilla campaign scripts
and other large assets may be supplied by the installed game or its packs. When
you test, use an installed `<game-dir>` and a mod folder rather than assuming
that `data_m2tw/data` contains every shipped file.

### Base data versus a mod overlay

At runtime, a mod is an overlay. In broad strokes:

- REX: pass `-mod:<path>`; the engine uses that setup root and its `data/` tree.
- M2EX: pass `--features.mod=<path>`; the engine mounts that mod root.
- Data lookups try the higher-priority overlay before the vanilla data.
- Script files are also resolved through the overlay. Squirrel plugins and Lua
  EOP entries have their own discovery rules; see
  [tutorial 6](06-scripting-plugins-lua-squirrel-eop.md).

For a local test, keep the edited file in the mod:

```text
<mod>/
  data/
    world/maps/campaign/imperial_campaign/campaign_script.txt
  script/
    manifest.nut
    main.nut
```

The exact campaign folder names differ between base game and expansions/mods.
Use the folder name of the campaign you are actually launching.

## 1.5 What the build actually compiles

The game projects use unity builds. MSBuild concatenates source files into
generated `unity_*.cpp` bundles; `defaults.props` sets a fixed bundle size (94
files for the game projects) so a recompilation is deterministic across
machines. Consequences:

- Editing one `.cpp` recompiles its whole unity bundle, not just that file.
- Editing a widely included header recompiles most of the game.
- A new `.cpp` can gain or lose include context when bundles change. Include
  what you use; do not depend on a neighbouring file's includes or macros.

The project uses C++23 and header units in the `exh` project, but that does not
change the practical rule for trigger work: keep includes explicit and keep heavy
system headers out of widely included headers.

Useful development configurations:

| Configuration | Best use |
|---|---|
| `Fast` | Quick compile check; no PDB; assertions are dialogs |
| `Debug` | Stepping through code; W4 + `/analyze` |
| `Release` | Optimized test build with W4 + `/analyze`; the best pre-ship check |
| `Retail` | Players' build: LTCG, `FINAL_RELEASE`, asserts log instead of opening dialogs |

Do not iterate in `Retail` unless you are measuring release-only behavior. The
upstream guide reports a one-file `Release` build around 74 seconds versus
roughly 416 seconds for `Retail` on its reference machine, most of the
difference being link-time code generation.

### Solo files for faster iteration

You can compile selected files outside their unity bundle:

```bat
msbuild medieval2.sln /p:Configuration=Release /p:Platform=x64 /m /p:UnitySoloModified=true
msbuild medieval2.sln /p:Configuration=Release /p:Platform=x64 /m "/p:UnitySoloFiles=src\game\faction.cpp;src\game\unit.cpp"
```

`UnitySoloModified` uses the `.cpp` files Git reports as modified against
`HEAD`; `UnitySoloFiles` takes an explicit list relative to the repository root.
This is a build convenience, not a way to skip includes or compile correctness:
a solo file no longer borrows includes from its bundle neighbours. See
`Directory.Build.Targets` and `docs/HOW_COMPILE.md`.

### If the build complains about a generated unity file

1. Read the first real error, not the generated file's line number alone.
2. Find which source is included in the generated bundle. Generated files live
   under the project's `obj` directory, set by `defaults.props` as
   `obj\<solution>\<project>-<config>\`.
3. Clean the affected project/configuration and retry. Do not edit a generated
   `unity_*.cpp`; it will be overwritten.
4. If you added a new `.cpp`, verify its `ClCompile` entry exists in the correct
   `.vcxproj` file for each port that needs it.

The Linux pipeline has stale-unity recovery for the full-solution build; a
manual build may need the clean step. This is why "weird errors after a rebase"
often turns into "delete the generated unity bundles and rebuild".

## 1.6 The edit → build → test loop

A safe loop for engine work is:

1. **Inspect the token/class in both ports.**
   ```bash
   git -C <repo> grep -n 'WhenToTest\|DEFINE_TRIGGER_DATA' -- src/game src/game_rtw
   ```
   Start with small text queries for the event name or the action API you want
   to hook.
2. **Make the smallest C++ change.** Usually that means editing an existing
   trigger `.cpp`/`.h` and one hook, not adding a new project file.
3. **Build the affected port in `Fast` or `Release`.** For a two-port event,
   build both solutions. Do not assume a successful M2EX build proves REX.
4. **Deploy the built engine.** Use the pipeline's install action, or copy the
   built executable/xdb/runtime files with their matching configuration into a
   test installation. Do not copy one file from a different configuration into
   an existing package and expect the packaged data to match.
5. **Run a test campaign with logging enabled.**
6. **Capture `system.log.txt`** before the next launch overwrites it. The engine
   opens the main log file with truncation on each launch.
7. **Try the same campaign under the other port** if the feature is shared.
8. **Build `Retail` only when the behavior is correct**, then package and repeat
   the smoke test.

The Linux pipeline does 3–5 for you when it builds a branch and installs the
result. When you use it, still read `build.log` and the archived engine log
instead of relying on the PASS/FAIL summary alone.

## 1.7 A few source-reading shortcuts

These are often faster than searching your memory:

```bash
# Show a file from the branch without checking it out
git -C <repo> show 2022:src/game/settlement_triggers.cpp

# Find every event token in the two port trees
git -C <repo> grep -n 'DEFINE_TRIGGER_DATA' -- src/game src/game_rtw

# Find the class and the event token separately
git -C <repo> grep -n 'ET_SETTLEMENT_TURN_START\|SettlementTurnStart' -- src/game

# Find all callers of a hook or API
git -C <repo> grep -n 'tax_level_set' -- src/game src/game_rtw
```

In this bare-clone setup, replace `git -C <repo> show 2022:...` with the branch
or commit you intend to build.

## 1.8 Checklist before moving on

- [ ] I know whether my change belongs in `src/game/`, `src/game_rtw/`, or both.
- [ ] I checked whether the shared file is compiled by both solutions.
- [ ] I know which solution/configuration I will build and install.
- [ ] I set `core.autocrlf=false` and know that data `.txt` files use CRLF.
- [ ] I have a test mod and a test campaign, not just the base game install.
- [ ] I know where the engine's `system.log.txt` will be written and will archive
      it before the next run.

Next: [adding a native event](02-adding-a-native-event.md).

