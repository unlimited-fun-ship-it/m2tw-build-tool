# 7. REX vs M2EX: porting and keeping one feature working in both

The two ports share a lot of code, but they are not two skins over one game.
Differences appear at every layer: project membership, event payloads, trigger
tokens, text conditions, script APIs, logging commands, and command-line syntax.
This tutorial is a porting checklist rather than a list of every difference.

## 7.1 Source and build differences

| | REX | M2EX |
|---|---|---|
| Solution | `romans.sln` | `medieval2.sln` |
| Define | `RTW` | not defined |
| Forced include | `src/res/romans_config.h` | none equivalent |
| Include redirection | `src/game_rtw/rtw_include_alias.h` | no alias |
| Primary event tree | `src/game_rtw/` | `src/game/` |
| Event export table | `event_exports_rtw.h` (`Accessor` count 32 at this snapshot) | `event_exports_m2.h` (`Accessor` count 44) |
| Table rows | `263` at this snapshot, including inert Remastered stubs and one alias | `221` at this snapshot |
| Game data root | `data_rtw/` | `data_m2tw/` |
| Mod option | `-mod:<path>` | `--features.mod=<path>` |
| Campaign bypass | `-strat:<campaign>` | `--misc.bypass_to_strategy=<campaign>` |
| Text test log command | `script_log` | `log` / `log_counter` |
| Scripting switches | single-dash form (`-script_run:`, `-script_extra_dir:`) | dotted form (`--script.run=`, `--script.extra_dir`) |

The `RTW` define is not a synonym for "REX only file." Many files in `src/game/`
are compiled into **both** binaries and use `#ifdef RTW` to select the REX
behavior. `docs/scripting/README.md` and
`docs/scripting/REX-scripting-stub-audit.md` document the scripting side of that
shared tree.

The solution's project file is the final authority on what is built. A file
existing in `src/game_rtw/` does not automatically mean REX compiles it, and a
file in `src/game/` is not automatically M2EX-only.

## 7.2 Event payloads are different by design

The two `EVENT_TRIGGER` base classes are not identical. Examples verified in the
inspected tree:

| Accessor | M2EX | REX |
|---|---|---|
| `religion()` | present on relevant event bases | absent |
| `amount()` | present | absent |
| `crusade()` | present | absent |
| `unit_category()` | not on the base trigger here | present on `EVENT_TRIGGER` |
| `senate_office()` | not on the base trigger here | present |

`SETTLEMENT_EVENT_TRIGGER` and `FACTION_EVENT_TRIGGER` also expose `religion()`
only in M2EX. So the same settlement event has these export masks:

- M2EX: `Faction | RegionId | Religion | Settlement`;
- REX: `Faction | RegionId | Settlement`.

Copying the M2EX table row into the REX table is not a harmless duplicate. It can
reference a non-existent accessor bit, produce a payload that cannot be
extracted, or fail compilation. Copy the *concept* and derive the mask from the
actual class overrides in that port.

The script-visible field spellings also differ between skins:

- house Squirrel fields are camelCase (`regionId`, `characterRecord`, `unitType`);
- EOP-Lua fields are EOP's names (`regionID`, `character`, `stratCharacter`).

The per-port generated references are the authority. The files are deliberately
split:

```text
docs/scripting/generated/m2/
docs/scripting/generated/rtw/
```

Each binary regenerates and checks only its own subtree. Do not make one tree by
copying the other.

## 7.3 Trigger token sets are not the same

Both ports register hundreds of tokens, but the sets differ. M2EX has crusade,
guild, college, and other Medieval-specific event classes. REX has Roman
institutions and, importantly, an explicit **Remastered event dictionary parity
layer**: unimplemented Remastered events are registered as inert triggers so a
script using them parses and its monitor can register. These are the
`DEFINE_RR_STUB_EVENT` entries in `src/game_rtw/campaign_triggers.cpp`.

An inert stub:

- exists in `EVENT_TRIGGER` lookup and the script event table;
- never fires;
- causes a one-time warning when a monitor registers:
  `RR compatibility stub event (never fires in REX; monitor conditions will not run)`;
- is counted in the REX export table and the `kTokenCount`/comment totals.

Do not mistake a stub for a feature. Before porting an event into REX, search:

```bash
git -C <repo> grep -n 'MyEventToken' -- src/game_rtw
```

If it is already a stub, implementing it means replacing that stub, not adding a
second registration with the same token. Remove the `DEFINE_RR_STUB_EVENT(...)`
line for the token, replace it with the real trigger class and
`DEFINE_TRIGGER_DATA`, and update the already-existing export row's mask rather
than changing the row count (unless you are also changing how many tokens exist).
The stub-token warning set is populated by `register_rr_stub_event_token`; it does
not know that a real event later took over the name.

On the M2EX side, do not add an event just because a REX/M2TW mod script refers
to it. Search both trigger trees and both generated tables first.

## 7.4 Conditions and text scripts

Text conditions are duplicated or guarded per port. A condition that passes REX
may not exist in M2EX, and vice versa. Examples:

- `SettlementTaxLevel` exists in both `settlement_state_inspection.cpp` files, so
  the tax example is genuinely portable.
- `religion` payloads are M2-only, so a condition using `et.religion()` is not
  portable as written.
- Crusade conditions require M2's crusade payload; they are not REX conditions.
- `I_...` global conditions are the easiest to keep portable; event-context
  conditions need the matching event base in both trees.

The generated scripting reference does **not** list text trigger conditions. To
compare text dictionaries, use the runtime `dump_docudemon` command in each
port's development build and diff the resulting
`documentation/docudemon_conditions.txt` and
`documentation/docudemon_events.txt`.

The text logging command is also port-specific:

```text
; M2EX
log info my marker
log_counter info my_counter

; REX
script_log my marker
```

A shared campaign script with logging in it must be split per port. A shared
feature's production logic can stay in one script if it avoids port-specific
commands; its test wrapper usually needs a port-specific copy.

## 7.5 Porting a native event: the reliable checklist

Suppose you want `SettlementTaxChanged` in both REX and M2EX.

1. **Pick the correct context base in each port.** Read both `triggers.h` files.
   Does the base exist in both? Does the accessor you need exist in both?
2. **Add the class and `DEFINE_TRIGGER_DATA` to each port's trigger pair.**
   For this event:
   - `src/game/settlement_triggers.h/.cpp`
   - `src/game_rtw/settlement_triggers.h/.cpp`
3. **Add or update the export row in each port's table.**
   - M2EX: `event_exports_m2.h`
   - REX: `event_exports_rtw.h`
   Use that port's actual class-override mask. Update `kTokenCount` and the
   per-source comment block.
4. **Add the hook to each port's corresponding code path.**
   - `src/game/settlement.cpp`
   - `src/game_rtw/settlement.cpp`
   Do not assume the method signatures or surrounding invariants are identical.
   For example, M2EX's tax setter has castle normalization that REX does not.
5. **If a REX token was a stub, remove the stub and its inert registration.**
6. **Add a text monitor or trait trigger for each port.** The event token is
   the same, but the logging/condition catalog might not be.
7. **Add or update plugin handlers in both script skins.** Squirrel token
   spelling is the same; EOP uses `on` + token. Payload fields may differ.
8. **Build both solutions.** A successful M2EX build is not evidence for REX.
9. **Test both ports from a clean test mod.** Text monitor delivery, plugin
   delivery, and the action (if any).
10. **Regenerate both scripting references.**
    ```text
    M2EX.exe --generate-script-docs   <repo>/docs/scripting/generated
    REX.exe  -generate-script-docs:<repo>/docs/scripting/generated
    ```
    Check them with the matching `--check-script-docs` / `-check-script-docs`.

The point of doing both is not just compilation. A porting change is successful
when the same observable behavior happens in both, including payload fields,
event frequency, and save/load behavior.

## 7.6 Porting conditions and script APIs

For a condition:

1. Search both trees for the token and class:
   ```bash
   git -C <repo> grep -n 'CONDITION_TOKEN.*"MyCondition"' -- src/game src/game_rtw
   ```
2. If it is shared source compiled by both, replace M2-only calls with guarded
   branches or a common accessor.
3. If the behavior needs an M2-only subsystem, keep the condition M2-only and
   give the REX version a documented alternative. Do not return "true" as a
   fallback unless that is genuinely harmless.
4. If the condition is new in both, register it in both and document both. A
   missing `CONDITION_TOKEN` makes a text script fail to parse or makes
   `M2TWEOP.condition` return false.
5. Test with a monitor or with `M2TWEOP.condition` against a loaded event.

For a scripting API:

- both ports expose many EOP-compatible names, but the generated API references
  differ;
- the documented M2-only modules in this tree include `animations`,
  `campaignVoice`, and `unitAudio`;
- some fields exist only in one engine and read as null, return no value, or
  refuse a write in the other;
- the REX generated docs and M2EX generated docs are the per-port truth, not
  comments in a shared source file.

The `#ifdef RTW` / `#ifndef RTW` pattern around a single row or binding is normal
in shared scripting code. The generated event tables are separate for a reason:
the accessor enum values themselves do not have the same numeric meaning across
ports. Never hardcode a numeric accessor index.

## 7.7 Data and save compatibility

The coding conventions warn that data read from disk is a wire format. Porting
an event or adding runtime state can affect:

- save files (event counters, script state, new engine fields);
- existing mod campaign scripts (token names, conditions, logging commands);
- existing plugin handlers (event names and payload field names);
- `descr_*` trigger files (condition/token names and line endings).

If the feature is for existing saves, prefer adding new event counters or deriving
state from existing fields over changing a saved layout. If a new state must be
persisted, check both ports' save/load paths and test a load in each.

## 7.8 Cross-port test matrix

At minimum, for a feature that claims both ports:

| Test | REX | M2EX |
|---|---|---|
| Clean build of the relevant solution | required | required |
| Text monitor sees the event | required | required |
| Plugin handler sees the event | if the mod ships plugins | if the mod ships plugins |
| Action persists across save/load | required if stateful | required if stateful |
| Existing campaign script loads without parse errors | required | required |
| Generated scripting docs check | if bindings changed | if bindings changed |

The Linux tool's headless game-load tests can smoke-test both builds, but they
only prove that a menu/campaign/battle loads. They do not replace the monitor or
plugin assertions. See [tutorial 5](05-campaign-scripts-and-event-testing.md).

## 7.9 A compact porting decision tree

```text
Does the feature depend on an engine subsystem that exists only in one port?
  yes -> implement it only there, or design an explicit replacement.
  no  -> can it live in shared src/game code?
          yes -> guard M2-only accessors with #ifdef RTW; add both build tests.
          no  -> duplicate the implementation per port and keep the public token
                 and observable behavior aligned.

Does the feature add a native event?
  yes -> add class/data to both trigger trees; add both export rows; add both
         hooks; remove any REX stub with the same token.
  no  -> only touch the layer that owns it (condition, script, data).

Does the feature expose a script API?
  yes -> check generated M2/REX references; regenerate if bindings or event
         rows changed.
```

## 7.10 Checklist

- [ ] I searched both trigger and condition trees, not only the port I play.
- [ ] I checked payload accessors and used the port's own mask.
- [ ] I did not copy an M2 event-table row into REX.
- [ ] I checked for an existing inert REX stub and replaced it if needed.
- [ ] I used `#ifdef RTW` only where the differing behavior is intentional and
      documented.
- [ ] I have a port-specific logging/test wrapper where the text commands differ.
- [ ] I built both solutions when the feature is shared.
- [ ] I regenerated/checked both scripting references if the API/event surface
      changed.
- [ ] I tested save/load and existing campaign scripts in both ports.

Next: [debugging builds, logs, and duplicate events](08-debugging-builds-and-events.md).
