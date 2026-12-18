# REX/M2EX Engine Modding Tutorials

Practical, source-grounded tutorials for changing the **REX** (Rome: Total War)
and **M2EX** (Medieval II: Total War) engine source, then testing the change in a
running campaign. The examples use the unified REX/M2EX source tree and its
Windows x64 build, driven by the Linux build pipeline.

These notes are documentation for changing the engine. They do not change the
game repository and they do not depend on a particular user account or
installation path.

## What this set covers

The tutorials are short enough to read in one sitting, but concrete enough to
copy from. They focus on native trigger events, the text campaign-script layer,
the Lua/Squirrel scripting layer, and the place where those meet: the generated
event export table.

| # | Tutorial | Use it when |
|---|---|---|
| 1 | [Engine architecture and the build loop](01-engine-architecture-and-build-loop.md) | You need the source map, output paths, or the fastest edit/build/test cycle |
| 2 | [Adding a native event](02-adding-a-native-event.md) | You need a new `WhenToTest`-style event or a new `monitor_event` token |
| 3 | [Conditions, context, and trigger requirements](03-conditions-and-event-context.md) | You need to understand why a condition vanished, returned false, or fails to compile in the other port |
| 4 | [Event actions and C++ safety](04-event-actions-and-cpp-safety.md) | You are deciding between a monitor action and a direct engine call |
| 5 | [Campaign scripts and event testing](05-campaign-scripts-and-event-testing.md) | You need to write a monitor, make it log, and find the evidence |
| 6 | [Scripting plugins: Lua, Squirrel, EOP](06-scripting-plugins-lua-squirrel-eop.md) | You want event handlers in `.nut` or `.lua`, or need `M2TWEOP.condition` / `callConsole` |
| 7 | [REX vs M2EX: porting and shared features](07-rex-vs-m2ex-porting.md) | You need one feature to work in both games without duplicating mistakes |
| 8 | [Debugging builds, logs, and duplicate events](08-debugging-builds-and-events.md) | Something compiled, but did not fire, fired twice, or fired in the wrong context |
| 9 | [Walkthrough: a settlement tax event end to end](09-walkthrough-settlement-tax-event.md) | You want one complete, tested example from `settlement.cpp` to a campaign log line |
| 10 | [Data, assets, and mod-side deployment](10-data-assets-and-deployment.md) | You only changed data/scripts, or you need to ship a rebuild together with a mod |
| 11 | [Using the Modding tab and generated mod files](11-using-the-modding-tab.md) | You want the GUI to generate a reviewed hook, campaign monitor, or Squirrel/Lua plugin module |
| 12 | [Adding a new engine condition](12-adding-a-new-engine-condition.md) | You need a new condition token, its parser behavior, documentation, or a condition probe |
| 13 | [Adding a script command or console command](13-adding-a-script-or-console-command.md) | You need a new campaign-script command or developer-console verb, with argument parsing and tests |
| 14 | [Adding an event action and exposing it in the build tool](14-adding-an-action-to-the-build-tool.md) | You need a new Modding-tab action or an emitter for C++/campaign/plugin output |
| 15 | [Battle and combat hooks, contexts, and testing](15-battle-hooks-and-contexts.md) | You need battle start/finish hooks, unit/army/character contexts, or a way to test them |
| 16 | [Save, once, and lifecycle semantics](16-save-once-and-lifecycle.md) | You need a save-safe once guard, a new-campaign/load hook, or hotseat/multiplayer cautions |
| 17 | [Re-entrancy, recursion, and performance safety](17-reentrancy-recursion-and-performance.md) | Events cascade, historic events recurse, or a hot hook needs measuring |
| 18 | [REX/M2EX parity and the compatibility test matrix](18-rex-m2ex-parity-test-matrix.md) | You need to prove a feature works in both ports, not just compile in one |
| 19 | [Packaging and publishing an engine mod](19-packaging-and-publishing.md) | You are packaging a branch build and mod overlay for testers or release |

If you are new to the source, read 1, 2, 3, and 5 in that order. If you already
write campaign scripts, start with 2, 3, and 9. If you are porting an existing
mod feature, read 6, 7, and 8. For engine vocabulary additions read 12, 13, and
14; for battle and lifecycle work read 15, 16, and 17; before shipping read 18
and 19 after 10.

## The shortest useful mental model

An engine event is emitted by C++ in three layers:

1. A class derived from `EVENT_TRIGGER` (for example
   `FACTION_EVENT_TRIGGER` or `SETTLEMENT_EVENT_TRIGGER`) carries the event
   payload as references or values.
2. `DEFINE_TRIGGER_DATA(Class, "Token")` registers the token and its trigger
   container.
3. A hook calls `EVENT_TRIGGER::process_triggers(ET_Thing(...))` once, at the
   moment the state is settled.

From there:

- the **text DSL** (campaign script, trait/advice triggers) receives the event
  through `WORLD::notify_script_of_event`;
- **EOP-Lua** and **Squirrel** receive it through the per-port generated table in
  `src/game/scripting/generated/event_exports_*.h`;
- trait/advice triggers attached to the token evaluate afterward.

The text DSL does not depend on the generated export table. Lua and Squirrel do.
That distinction explains most "my campaign script works but my plugin handler
does not" bugs.

## Quick change map

| Change | Refresh needed |
|---|---|
| A campaign script, `descr_*` file, text file, or plugin under a mod folder | No engine rebuild. Restart the campaign/reload the script and the data overlay picks it up. |
| A trigger class, hook, event table, condition, or C++ action | Rebuild the affected engine. If both ports must behave the same, add and test both. |
| A changed `data_m2tw` / `data_rtw` / `data_shared` file in the source tree | No C++ rebuild, but it must be packaged or copied into the game/mod; editing the source tree alone does not change an installed game. |
| Switching a source branch | Nothing is installed automatically. Build and install the branch before testing. |
| A scripting binding or event table change | Rebuild, then regenerate/check the per-port scripting reference under `docs/scripting/generated/`. |

## Key paths

Paths are relative to the game source repository unless noted.

| Path | Contents |
|---|---|
| `src/game/` | M2EX game code. Several files here are also compiled into REX and guarded with `#ifdef RTW`. |
| `src/game_rtw/` | REX-specific files and overrides. The REX solution compiles files from here and from `src/game/`. |
| `src/game/triggers.h` | `EVENT_TRIGGER`, `DECLARE_TRIGGER_DATA`, `DEFINE_TRIGGER_DATA`, context base classes |
| `src/game/*_triggers.cpp` | Trigger classes and documented event tokens for M2EX |
| `src/game_rtw/*_triggers.cpp` | REX trigger classes, plus inert Remastered parity stubs |
| `src/game/scripting/generated/event_exports_m2.h` | M2EX script event token table and per-token payload masks |
| `src/game/scripting/generated/event_exports_rtw.h` | REX script event token table and per-token payload masks |
| `src/game/scripting/EventDispatch.cpp` | Lua/Squirrel fan-out, token lookup, activation gate |
| `src/game/scripting/EventPayload.h` | Script-visible payload field names for both skins |
| `src/game/event_manager.cpp` | Event counters and the automatic `EventCounter` event |
| `src/game/scripting/accessors/Game.cpp` | `M2TWEOP.condition`, counter helpers, script/task command bridge |
| `data_m2tw/`, `data_rtw/`, `data_shared/` | Source data roots; `data_shared` is staged into both packages |
| `docs/scripting/` | Scripting notes and the generated per-port API reference |
| `docs/rtw_documentation/` | Older trigger/condition/event dictionaries and command-line notes |
| `build.py`, `*.sln`, `*.vcxproj` | Windows build and packaging |

## Conventions used below

- `<repo>` is your local source checkout or bare clone.
- `<game-dir>` is an installed REX or M2EX game directory.
- `<mod>` is a mod folder relative to that game directory, for example
  `mods/MyTestMod`.
- `<run-dir>` is a build/test run folder produced by the Linux pipeline; it
  contains the run's `build.log` and, when tests were requested, the archived
  engine logs.
- A command shown with `msbuild` runs on the Windows build machine. `py`/`python3`
  and the Linux pipeline are host-side helpers.
- "REX" means the Rome engine, `romans.sln`, `REX.exe`, and the
  `src/game_rtw` side of the event dictionaries. "M2EX" means Medieval II,
  `medieval2.sln`, `M2EX.exe`, and the `src/game` side.

## Ground rules that save time

1. **Set `core.autocrlf=false` before cloning or editing.** The repository mixes
   data files that require CRLF with source files that are LF. The `.gitattributes`
   file pins data `.txt` files to CRLF and engine source to LF. `descr_*` files
   in particular are CRLF-sensitive; a silent line-ending conversion can cause
   parser assertions for reasons that look unrelated to your edit.
2. **Do not edit generated files by hand unless you know why.** The
   `event_exports_*.h` tables, the scripting Markdown under
   `docs/scripting/generated/`, and unity `unity_*.cpp` files are generated.
   There is one important exception in this source snapshot: the generator for
   the C++ event export tables is missing, so that table is updated by hand. See
   [tutorial 2](02-adding-a-native-event.md) for the verified procedure.
3. **Build `Release` or `Fast` while iterating, and build both ports when you
   change shared behavior.** `Retail` re-runs whole-program link-time code
   generation on every edit.
4. **One change, one event: emit the event once, and let campaign monitors decide
   whether to act.** Do not bake monitor conditions into the C++ hook site.
5. **Do not test with a base-game overwrite if a test mod will do.** A test mod
   gives you a clean diff and protects saves and the installed baseline.

## Known limitations of this snapshot

These are called out here because they affect how you should work:

- **Missing event-table generator.** `src/game/scripting/EventDispatch.cpp` and
  the generated headers refer to `util/gen_event_exports.py`, but that path is
  not present in the inspected `2022` tree. The latest native-event change in
  this snapshot edited the table by hand. If your checkout happens to include
  the generator, prefer it; otherwise follow the manual procedure in tutorial 2
  and test the result.
- **Stale prose counts.** Some comments and generated docs still say "M2 221,
  REX 167/166". At the inspected snapshot, the tables are `kTokenCount = 221`
  for M2EX and `kTokenCount = 263` for REX. The REX number is not a count of live
  `DEFINE_TRIGGER_DATA` lines: it includes inert Remastered-parity stubs and an
  alias. Trust the source and `kTokenCount`, not prose.
- **No native Linux compiler path.** The engine is an MSVC x64 Windows project.
  The Linux pipeline orchestrates the Windows build; commands under "msbuild"
  below are for that Windows build machine.
- **The repository data tree is an overlay input, not a complete unpacked
  installation.** Some installed game content, including campaign scripts, may
  be present only in an installed/test build or in packs. Test against
  `<game-dir>` and a mod folder, and keep source-tree edits scoped to files the
  build actually stages.
- **The stock campaign-script command names for logging are not portable.**
  M2EX has `log` and `log_counter`; REX has `script_log`. See tutorial 5 before
  sharing test blocks between ports.

## Source anchors used for verification

Useful places to look when a tutorial statement needs checking:

- `src/game/triggers.h`, `src/game_rtw/triggers.h` — macro mechanics and base
  event contexts.
- `src/game/scripting/EventDispatch.cpp`, `EventExports.h`,
  `ScriptRuntime.cpp` — plugin dispatch, load order, and event table use.
- `src/game/scripting/generated/event_exports_m2.h`,
  `src/game/scripting/generated/event_exports_rtw.h` — authoritative token tables
  for this snapshot.
- `src/game/script_semantics.cpp`, `src/game_rtw/script_sundry.cpp` — logging
  commands.
- `src/game/settlement.cpp`, `src/game_rtw/settlement.cpp` — the walkthrough hook.
- `src/game/game_state_inspection.cpp`, `src/game_rtw/game_state_inspection.cpp`
  — condition parsing.
- `docs/scripting/README.md`, `docs/scripting/generated/README.md` — generated
  reference and regeneration switches.
- The local run logs and `system.log.txt` from an installed build — the final
  evidence that an event actually fired.
