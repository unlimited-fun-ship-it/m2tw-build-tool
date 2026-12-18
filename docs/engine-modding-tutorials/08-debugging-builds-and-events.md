# 8. Debugging builds, logs, and duplicate events

The hard part of trigger work is not usually the C++ line that calls
`process_triggers`. It is finding which layer dropped the fact:

```text
hook never ran
  -> trigger class/registration missing
    -> text monitor not registered or condition false
      -> plugin export table stale / handler typo
        -> action failed or fired twice
```

Use the layer order rather than changing five files at once.

## 8.1 Read the build log before the game log

The Linux build pipeline writes a run's build output to:

```text
<run-dir>/build.log
```

The Build Manager/launcher shows the same run directory and logs. The useful
information is usually:

- the first actual compiler error, not the cascade that follows it;
- whether the correct project/configuration built;
- whether packaging copied the expected data tree;
- whether the engine executable being installed was actually replaced.

A no-change build can be very fast, so "the build passed" may simply mean
nothing needed to be rebuilt. Check the timestamp of the installed
`REX.exe`/`M2EX.exe` or the build log's project lines when a behavior does not
change.

## 8.2 Unity compile errors

The generated `unity_*.cpp` files make some errors look like they are in the
wrong file. If a diagnostic points at a generated unity file:

1. Read the full error and the earlier `#include` context in that generated file.
2. Find the source `.cpp` that contains the failing line. Generated unity files
   are under the project's `obj` tree; `defaults.props` sets the intermediate
   directory as `obj\<solution>\<project>-<config>\`.
3. Fix the source; never fix the generated file.
4. If the error mentions a stale include or a file that has moved, clean the
   affected project/configuration and rebuild.

If the error is a collision (two sources in a bundle define the same helper),
apply the unity rules from [tutorial 4](04-event-actions-and-cpp-safety.md):
named detail namespaces, no file-scope `using namespace`, `OZ_UNITY_UNIQUE` for
external file-scope objects.

The `UnitySoloFiles` switch isolates selected files for iteration:

```bat
msbuild medieval2.sln /p:Configuration=Release /p:Platform=x64 /m /p:UnitySoloModified=true
msbuild medieval2.sln /p:Configuration=Release /p:Platform=x64 /m "/p:UnitySoloFiles=src\game\settlement.cpp;src\game\settlement_triggers.cpp"
```

A solo file no longer borrows includes from the rest of its bundle. That is
useful for finding missing `#include`s, but the final check must still be a
normal unity build.

## 8.3 The main engine log

The main log is:

```text
<game-dir>/system.log.txt
```

It is re-opened with truncation at each launch. Copy it somewhere safe after
every run; do not compare a new run against a still-open old file or assume the
last run's lines are still there.

The build/test tooling archives logs for you:

- a run's build output: `<run-dir>/build.log`;
- a headless game-load case: `<out>/<game>-<case>-system.log.txt`;
- the previous game log: `<out>/<game>-before-system.log.txt`;
- the case summary: `<out>/summary.json`.

The headless helper uses `rex`/`m2ex` and `menu`/`campaign`/`battle` as the log
name fragments, for example `rex-campaign-system.log.txt`.

### Evidence from the two ports

Real lines from this source line's runs illustrate the formats:

```text
; REX
[system.log] [info] [script_log] first-player-turn-started-fired

; M2EX
[game.script] [info] first-player-turn-started-fired
```

M2EX's `log` and `log_counter` go through the `game.script` channel. REX's
`script_log` writes the always-on system log and adds the `[script_log]` marker.
Several other channels are noisy at info/warn level; search for your unique
marker and the surrounding timestamp.

Useful strings when things go wrong:

| Log text | Meaning |
|---|---|
| `Couldn't open ...` / `Script '...' FAILED TO PARSE` | The campaign script failed to load or parse; fix the first parse error |
| `Condition eval:` | A condition's context was missing or it failed an evaluation assertion |
| `Trigger parsing error` | A trait/advice trigger data block is malformed |
| `script event dispatch: trigger token <...> is not in the generated export table` | Lua/Squirrel table is stale, or the event class was added without a table row |
| `unknown trigger token at script dispatch` | The same stale-table condition reached a development assert |
| `RR compatibility stub event` | A REX monitor registered an inert Remastered stub; it will never fire |
| `terminated with N active monitor(s)` | A campaign script ended without waiting for its monitors |
| `first-player-turn-started-fired` | An example marker line, useful for confirming the script/log path |

## 8.4 Diagnose the four layers

### Layer 1: did the hook run?

Put a temporary engine log at the hook, next to the `process_triggers` call:

```cpp
OZ_LOG_INFO(system_log) << "PROBE SettlementTaxChanged hook";
EVENT_TRIGGER::process_triggers(ET_SETTLEMENT_TAX_CHANGED(*this));
```

The `system_log` channel and `OZ_LOG_INFO` pattern are used throughout the
engine. If your translation unit does not get the logging header through its PCH,
add the appropriate core log include rather than relying on another file in the
unity bundle.

If this line never appears, the event is not being emitted. Look for:

- the hook is in a path not reached by your test;
- the state-change predicate is false (e.g., the tax value was already the same);
- the code you edited is in the port tree/target that was not built;
- the hook is in a function called during setup before your test starts.

If this line appears but no monitor line does, proceed to layer 2.

### Layer 2: does the text monitor receive it?

Create a monitor with no meaningful condition and a unique log:

```text
monitor_event SettlementTaxChanged TrueCondition
    log info PROBE text monitor saw SettlementTaxChanged
end_monitor
```

```text
; REX
monitor_event SettlementTaxChanged TrueCondition
    script_log PROBE text monitor saw SettlementTaxChanged
end_monitor
```

`TrueCondition` is a real debug condition in this engine. If the probe monitor
never logs but the hook does:

- verify the monitor is in the campaign script actually loaded;
- verify the campaign script is in the correct campaign folder;
- check the first parse error in the log;
- confirm the event token spelling, including capitalization;
- check that script setup has reached the point of registering monitors before
  the event fires.

Remember that adding a table row is *not* needed for this text-only test. The
text path receives the event before the plugin fan-out.

### Layer 3: does the table/plugin path receive it?

Add a Squirrel probe:

```nut
::events.on("SettlementTaxChanged", function(e) {
    println("PROBE plugin saw SettlementTaxChanged")
})
```

For Lua:

```lua
function onSettlementTaxChanged(eventData)
    print("PROBE lua saw SettlementTaxChanged")
end
```

If the text monitor logs but no plugin handler runs:

- check `event_exports_*.h` has the token row;
- check the table compiled (rebuild after editing it);
- check the handler name for Squirrel (no `on`) versus Lua (`on` prefix);
- check the Lua first parameter is literally `eventData`;
- run the scripting self-test / inspect the `script event dispatch` error.

`events.on` throwing on a bad name is useful here. A typo in a Lua global
function is silent; a typo in a Squirrel registration is loud.

### Layer 4: did the action succeed?

Once delivery is proven, test the monitor body. Log before and after the action,
or use `log_counter` (M2EX) / a guarded `script_log` (REX). Check:

- the action command is valid in both ports;
- the target resolves in the current context (faction, settlement, character);
- a condition did not silently reject the body;
- the action is durable across save/load when expected;
- a second event/handler did not undo it.

## 8.5 Find the right hook anchor

Search for the state transition, not the UI label:

```bash
# Find every setter and its callers
git -C <repo> grep -n 'tax_level_set' -- src/game src/game_rtw

# Find every construction of a candidate event
git -C <repo> grep -n 'ET_SETTLEMENT_TAX_CHANGED(' -- src/game src/game_rtw

# Find where a condition reads the state
git -C <repo> grep -n 'tax_level_get' -- src/game src/game_rtw
```

Good hook anchors share three properties:

1. the state has already been updated;
2. it is the canonical setter/action used by all callers (UI, AI, scripts,
   load);
3. there is a natural "changed" predicate so the event is emitted once per real
   change.

Bad anchors include UI button handlers (miss AI and script changes), constructors
(state not settled), and functions called repeatedly to refresh derived data
(duplicate events).

Trigger constructors are not automatically side-effect-free. The event dispatch
self-test in `src/game/scripting/EventDispatch.cpp` notes that some existing
event constructors themselves fire other triggers or play sounds. Keep a new
event constructor simple: store the subject, do not perform actions.

## 8.6 Duplicate events and duplicate tokens

There are two different duplicate problems.

### The same event fires too often

Look for:

- a hook outside the actual-change guard;
- the same event constructed at multiple call sites;
- a state update followed by a second normalization/update that changes the
  state again;
- a handler that writes the condition's input and re-triggers the same event;
- a load/setup path that emits the event in addition to the gameplay path.

Search all constructor calls:

```bash
git -C <repo> grep -n 'ET_MY_EVENT(' -- src/game src/game_rtw
```

If there are multiple intentional sites, consider giving the event a context
field or an event token specific to the action rather than relying on the
consumer to guess which site fired. A counter and an event are not substitutes
for a well-defined event.

### The same token is registered twice

This is worse than a duplicate firing. `EVENT_TRIGGER_TOKEN` registers a token
against a trigger container. Registering the token twice overwrites/loses one
registration, and the observed behavior depends on static initialization order.
Search:

```bash
git -C <repo> grep -n '"SettlementTaxChanged"' -- src/game src/game_rtw
```

In REX, check for an existing `DEFINE_RR_STUB_EVENT` before adding the real
class. Remove the stub instead of registering both. In both ports, check that you
did not add the same token to two trigger `.cpp` files.

The generated event tables also enforce distinct, sorted tokens with
`static_assert`. A duplicate table row will fail that compile-time check even if
the source registration was missed.

## 8.7 Event-table checks

The generated tables are self-checking for:

- the array size matching `kTokenCount`;
- strict sorted order (no duplicate/unsorted token);
- the EOP alias table resolving to real M2 tokens.

They do **not** check that every live `DEFINE_TRIGGER_DATA` in the engine has a
row. At this snapshot, the comments in the generated headers that refer to a
generator are not runnable because `util/gen_event_exports.py` is not in the
tree. The latest native-event change was hand-edited. Verify by:

1. grepping the token in the trigger source and the table;
2. rebuilding;
3. running a text monitor and a plugin probe;
4. (if available) running the scripting self-test.

For REX, remember that the table count includes 82 inert stubs and one alias at
this snapshot. A raw count of `DEFINE_TRIGGER_DATA` lines will not match
`kTokenCount`; that is expected, not proof of a broken table.

## 8.8 Generated documentation drift

The Markdown under `docs/scripting/generated/` is generated and checked per
port:

```text
M2EX.exe --check-script-docs   <repo>/docs/scripting/generated
REX.exe  -check-script-docs:<repo>/docs/scripting/generated
```

After adding an event or changing a binding, regenerate the appropriate tree.
Do not edit generated Markdown to make a check pass; fix the binding/table and
run the generator. The scripting docs self-test also writes a
`selftest.txt` with the generator's verdict.

## 8.9 What to keep from a debugging session

- The smallest test mod and campaign script that reproduces the issue.
- The exact source branch/commit built and the configuration (`Fast`, `Release`,
  `Retail`).
- The built executable timestamp or install run id.
- The archived `system.log.txt` and any `build.log`.
- The specific event counter/state value before and after.
- The exact hook anchor and whether it is in both ports.

This is much more useful than "it did not fire" and lets the next person
reproduce the experiment without guessing which branch or binary was under test.

## 8.10 Checklist

- [ ] I looked at the installed executable's timestamp/build id, not just "build
      passed".
- [ ] I found the first compile error and know which source file the generated
      unity bundle was compiling.
- [ ] I saved the run's `system.log.txt`; I did not read a log left by a later
      launch.
- [ ] I proved the hook with a temporary engine log.
- [ ] I proved text delivery with a loose monitor.
- [ ] I proved plugin delivery with a named handler.
- [ ] I checked duplicate constructor calls and duplicate token registrations.
- [ ] I distinguished a REX inert stub from a real event.
- [ ] I removed temporary probes or lowered their log level before delivery.
- [ ] I regenerated scripting docs if the API/event table changed.

Next: [walkthrough: a settlement tax event end to end](09-walkthrough-settlement-tax-event.md).

