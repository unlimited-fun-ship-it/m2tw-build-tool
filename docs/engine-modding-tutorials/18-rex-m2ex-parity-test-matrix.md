# 18. REX/M2EX parity and the compatibility test matrix

The two ports share concepts and some source files, but they do not expose the
same vocabulary. The same feature name can be:

- present in both with different payload fields;
- present in one port only;
- present as an inert REX Remastered stub that parses but never fires;
- a script command in one port and only a console command in the other.

This tutorial is a way to *prove* the claim "it works in both ports" from
evidence. It is not a list of every difference; the source trees are the list.

## 18.1 Why source-level parity is not automatic

Both solutions use `src/game/` for shared engine code, but the REX project also
compiles its own trees for the pieces that actually differ: event triggers,
script command/semantics files, state inspection (conditions), and many game
systems. `#ifdef RTW` inside a shared file is not the only mechanism; some
features are separate files with the same names under `src/game_rtw/`.

The reliable checks are therefore:

1. `git grep` the token/class in **both** trees.
2. Build **both** affected solutions.
3. Inspect each port's own event export table and documentation dump.
4. Run the actual behavior in each port and read each port's log.
5. Regenerate/check the scripting reference for the port whose API or event
   table changed.

Compiling in M2EX does not prove REX compiles. A `docs/rtw_documentation/`
dictionary or a prose count is not the runtime registry. Even the generated
scripting reference only covers script bindings/events; it does not list the
full text condition dictionary.

At the inspected `origin/2022` snapshot, `kTokenCount` is `221` for M2EX and
`263` for REX. Counts change between snapshots and comments have been stale
(for example, different REX counts have been quoted in older prose). Read
`src/game/scripting/generated/event_exports_m2.h` and `event_exports_rtw.h` in
your checkout; use `kTokenCount` and the table, not a copied number.

## 18.2 Verified examples of divergence

These are from the inspected source, not general knowledge:

| Feature | M2EX | REX |
|---|---|---|
| `religion()` event accessor | Present on the common event bases | Absent |
| `amount()` / `crusade()` accessors | Present on the base | Absent |
| `unit_category()` / `senate_office()` accessors | Not on the base trigger | Present |
| Condition token `HasOffice`, `SenateOffice`, `PreciousMineCount`, `ArmyIsGarrison` | Not registered | Registered |
| Condition token `CrusadeOutcome`, `FactionReligion`, `FactionExcommunicated` | Registered | Not registered |
| Campaign-script command `add_money` | Registered | Not registered |
| Campaign-script command `create_unit` | Registered | Not registered |
| Campaign-script command `log`, `log_counter` | Registered | Not registered |
| Campaign-script command `script_log` | Not registered | Registered |
| Campaign-script command `finish_battle` | Not registered | Registered |
| Campaign-script command `terminate_battle` | Registered | Not registered |
| Campaign-script command `create_mercenary_pool` | Not registered | Registered |
| Event class `CrusadeCalled`, `BattleWinningPlaza`, `AddedToTrainingQueue` | Registered | Not registered as live events |
| Event class `EnteredBattle`, `NavalCombatStarted`, `TakeOffice` | Not registered | Registered |
| Event `BattleFinished` firing sites | `BATTLE::battle_end` and `BATTLE::trigger_battle_end` | `BATTLE::battle_end` only |
| Faction-level battle phase payload mask | Includes `Religion` | No religion field |
| `historic_event` arguments | accept/decline, movie path, factions | Parses M2 arguments for compatibility but has no accept/decline scroll or movie UI; still increments the event counter |
| Event-manager save version | Event counters carried in its save block | Counters are a version-4 trailer; older saves lack them |
| `EVENT_MANAGER` counter clearing | On world/event-manager close | Same |

The campaign-script command examples are especially useful because the same
names exist in the **console** in both ports. `add_money` and `create_unit` are
console commands in both, but only M2EX has them as campaign-script commands in
this snapshot. A campaign script containing them parses in M2EX and fails to
recognise the token in REX.

Other verified differences that matter when porting:

- `PostBattle` and `PreBattle` are in both trees, but `PreBattle` has no firing
  site in this snapshot; `PreBattleWithdrawal` and the `PreBattlePanelOpen` UI
  trigger have their own sites. Do not infer that an event is live from its
  registration.
- The REX trigger tree includes inert Remastered-parity stubs created with
  `DEFINE_RR_STUB_EVENT` (82 lines at this snapshot). Examples are
  `EnteredCityView` and `BattlePlayerUnitSelected`. They register the token and
  export row, warn on monitor registration, and never fire. They are not proof
  of a feature.
- Build configuration can differ as well. At this snapshot the REX config
  header `src/res/romans_config.h` defines `__TRIGGER_DIAGNOSTICS`, while the
  M2EX `src/game/romans_config.h` has it commented out. Do not assume identical
  diagnostics or performance side effects from the same source line.

## 18.3 How to compare the vocabularies

### Source search

```bash
# Conditions: one tree has the class and CONDITION_TOKEN, the other may not.
git -C <repo> grep -n 'CONDITION_TOKEN.*"YourCondition"' -- src/game src/game_rtw

# Script commands: TOKEN registration lives in the port's script files.
git -C <repo> grep -n 's_token("your_command"' -- src/game src/game_rtw

# Events: live registration vs inert stub.
git -C <repo> grep -n 'DEFINE_TRIGGER_DATA.*"YourEvent"\|DEFINE_RR_STUB_EVENT.*"YourEvent"' \
    -- src/game src/game_rtw

# Firing sites: a registered token with no process_triggers call does not fire.
git -C <repo> grep -n 'process_triggers(ET_YOUR_EVENT' -- src/game src/game_rtw
```

Remember that the source set is not always one file per token; a command may be
in `script_semantics.cpp` (core control) and an event may live in any of the
`*_triggers.cpp` files. Search the whole tree, then check the project file if a
file is not obviously part of that build.

### Runtime dictionaries

In a DOCUDEMON development build, both ports accept:

```text
dump_docudemon
```

It writes `documentation/docudemon_conditions.txt`,
`documentation/docudemon_commands.txt`, `documentation/docudemon_events.txt`,
and `documentation/console_commands.txt` relative to the working directory. Run
it once per port from the same working folder (or copy the files into separate
folders) and diff the condition/command/event lists. This is the effective
runtime token set, not a grep approximation. The same dump also surfaces the
`Trigger Requirements` and `Implemented` metadata, which can be stale; treat the
code and runtime behavior as authoritative.

For conditions and events, if you need a script-layer probe:

```lua
-- EOP-Lua, inside an event handler or a test script
local ok = M2TWEOP.condition("YourCondition > 0")
local ran = M2TWEOP.scriptCommand("your_command", "arg 1")
```

```squirrel
// Squirrel equivalents
local ok = game.evaluateCondition("YourCondition > 0");
local ran = game.runScriptCommand("your_command", "arg 1");
```

A false return from a condition probe can mean "false" **or** "parse failure";
check the log. A script command probe returns true when the token parsed and its
`exec` was invoked; a runtime exec error is logged separately and does not change
that return value. `scriptCommand` cannot run a scope-opening command (`if`,
`while`, `monitor_event`); use a real campaign script for those. Hide probes in a
test mod or test branch, not in a shipped mod.

### Documentation gates

If you changed event/binding surfaces:

```text
M2EX.exe --generate-script-docs   <repo>/docs/scripting/generated
REX.exe  -generate-script-docs:<repo>/docs/scripting/generated

M2EX.exe --check-script-docs   <repo>/docs/scripting/generated
REX.exe  -check-script-docs:<repo>/docs/scripting/generated
```

Each binary writes and checks its own `m2/` or `rtw/` subtree. The check is
byte-for-byte and is a real gate. The self-test switches are
`--script.selftest` for M2EX and `-script_selftest` for REX (the REX parser does
not accept dotted switches). A passing text parse or monitor does not test the
Lua/Squirrel export table; a passing plugin handler does not prove the text
condition dictionary. Test the layer you changed.

## 18.4 A compatibility test matrix

Use a matrix per feature, not one global "works in both" checkbox.

| Test | REX | M2EX | Evidence |
|---|---|---|---|
| Clean build of the affected solution | Required | Required | Build log, correct branch/ref |
| Event token is live, not a stub | Required for events | Required for events | Source `process_triggers` site; no `DEFINE_RR_STUB_EVENT`; runtime dump |
| Text monitor receives the event/condition | Required | Required | Engine log with a unique marker; port-specific logging command |
| Plugin handler receives the event | If the mod ships plugins | If the mod ships plugins | Squirrel/Lua log; handler is registered for the exact token |
| Payload fields match the intended use | Required if fields are read | Required if fields are read | Export mask/class overrides and runtime handler output |
| Script command available | Required if used | Required if used | Parser accepts a test monitor/line; `scriptCommand` probe where applicable |
| Conditions available and meaningful | Required if used | Required if used | Runtime dump plus a false/true test case |
| Save/load preserves the state | Required if stateful | Required if stateful | Fresh process, save, load, repeat |
| Existing scripts still parse | Required | Required | Load a real campaign script; check parse log |
| Generated docs check | If API/events changed | If API/events changed | `--check-script-docs`/`-check-script-docs` |
| Headless load | Recommended for install smoke | Recommended for install smoke | Menu/campaign/battle markers; not gameplay proof |
| Real event assertion | Required | Required | Monitor/plugin log and visible state change |

The headless test's battle case only proves the battle reaches `Conflict Phase`;
it does not prove battle-end or combat hooks. See
[tutorial 15](15-battle-hooks-and-contexts.md).

## 18.5 How to prove parity without assuming it

1. **Name the exact token and the exact behavior.** "Battle result event" is
   not testable; `BattleFinished` with a condition on `I_WonBattle` is.
2. **Check both trees for registration and firing sites.** Use the greps above.
   Check for a REX stub before adding a second token. If a stub exists, replacing
   it means removing the stub registration and updating the existing export row,
   as described in tutorials 2 and 7.
3. **Choose the port's real context.** An M2 event that carries `religion` does
   not necessarily have a REX counterpart; a REX condition that reads
   `senate_office` has no M2 counterpart. A shared campaign script cannot use
   either unless both ports register the tokens and the data supplies the
   context.
4. **Build both ports.** A feature compiled only in M2 is still an M2 feature.
5. **Dump both runtime dictionaries and diff them.** This catches a token that
   exists in source but is not compiled, and a condition whose name was changed
   in only one port.
6. **Test the text layer in both ports with port-specific logging.** Do not
   reuse a monitor containing `log` in REX or `script_log` in M2. Keep the
   production logic in one script if it avoids port-specific commands; keep the
   test wrapper separate.
7. **Test the plugin layer in both ports.** Check the handler token spelling and
   the payload field names in that port's generated reference. A Squirrel
   handler that receives an empty payload might be reading a field the mask does
   not carry.
8. **Test the state change and a save/load.** Event counters and other engine
   state save differently; verify a load in a fresh process, not only a monitor
   firing in the current session.
9. **Run the documentation gate and, if applicable, the script self-test.**
   Record the branch/commit and configuration with the result.
10. **Do not treat the tool's curated lists as proof.** `SHARED_SCRIPT_COMMANDS`
    in the build tool and the Modding tab's vocabulary are generated/curated
    aids. They are not the engine registries, and a token can be shared by name
    while its arguments or semantics differ.

## 18.6 Checklist

- [ ] I searched both source trees for the token, class, and firing sites.
- [ ] I distinguished a live event from a REX RR stub (if REX is involved).
- [ ] I checked the port's actual payload accessors, not just the token name.
- [ ] I built and installed both ports when the feature is shared.
- [ ] I compared runtime condition/command/event dictionaries in both ports.
- [ ] I tested the text and plugin layers that the feature claims.
- [ ] I tested a save/load in a fresh process and, if relevant, a real
      hotseat/multiplayer path.
- [ ] I regenerated/checked the scripting reference for every port whose API or
      event table changed.
- [ ] I did not quote a token count, stub count, or "works in both" claim
      without checking the current checkout.
- [ ] I kept port-specific test wrappers separate while sharing the production
      logic where possible.

Next: [packaging and publishing an engine mod](19-packaging-and-publishing.md).
