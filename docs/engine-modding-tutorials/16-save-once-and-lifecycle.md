# 16. Save, once, and lifecycle semantics

"This feature should run once" fails in three different ways:

1. the hook fires more than once per event (per faction, per alliance, per
   general, or from two code paths);
2. the guard is a C++ static, so it is not in the save and is shared by every
   campaign in the process;
3. the feature is attached to a lifecycle signal that means something narrower or
   broader than expected (a save load, a campaign-map entry, a new campaign).

This tutorial separates those cases. Use saved engine state (an event counter)
for "once per campaign"; use context and explicit conditions for "once per
faction/settlement/character"; and use the right lifecycle event for "on load"
or "on new campaign".

## 16.1 What is persisted and what is process-local

| State | Saved with the campaign? | Cleared on a new campaign? | Notes |
|---|---|---|---|
| Event counters (`event_manager.event_counter_*`, `set_event_counter`) | Yes, in `EVENT_MANAGER`'s save data | Yes; `close_event_manager()` clears the table at world close | The counter is looked up by `RESOURCE_ID` name; new counters do not need a save-format bump. |
| Script counters (`declare_counter`, `inc_counter`) | Part of the script state | Yes, with the campaign/script state | Read by `I_CompareCounter`, not `I_EventCounter`. |
| C++ function/class statics | No | Not automatically; survives loads and new campaigns in the same process | The generated native-hook "once" guard is one of these. |
| Event pending list (`m_event_details`) | Yes | Yes | Pending historic/disaster events. |
| `EventCounter` trigger notifications on load | No | N/A | Loading counters inserts values directly; it does not call `event_counter_set`. |

The save path is visible in `EVENT_MANAGER`:

- `WORLD` saves with `event_manager.save_events(file)` and loads with
  `event_manager.load_events(file)` (`world.cpp`).
- M2EX `load_events` calls `close_event_manager()` / `open_event_manager()` and
  inserts the saved counters directly into `m_event_counters`.
- REX's `EVENT_MANAGER` save version is 4 at this snapshot; the named-counter
  trailer is read only when the save version is at least 4. A save made before
  that trailer has no counters, and Lua restores any persistent state it
  carries. Do not assume an old save has the counter your new guard expects.

Because loading does not go through `event_counter_set`, a saved counter does
not fire `EventCounter` monitors merely by being loaded. That is usually what
you want for a "once" guard. A script that runs at campaign start can still call
`set_event_counter` or `inc_event_counter` and cause those notifications.

## 16.2 New campaign, load, reload, and the script lifecycle

The game has several distinct boundaries. They are not interchangeable.

| Boundary | What the source does | Useful signal |
|---|---|---|
| New campaign | `romans_game.cpp` calls `ScriptRuntime::beginCampaign(New)`, runs `world.once_only_strat_init()`, then fires the `onNewGameLoaded` EOP hook. Before `world.open`, `onNewGameStart` fires. | New-campaign startup code; a saved once-guard (counter) for "first time" logic. |
| Loading a save | The load path calls `ScriptRuntime::beginCampaign(Loaded)` and, once the strat-map handler has successfully loaded the game, fires the native `GameReloaded` trigger. | `GameReloaded`; per-load reattachment. |
| Entering the strat map | `game_strat_handler.cpp` fires EOP `onCampaignMapLoaded` on every entry, including returning from a battle and loading a save. | Rebuild of map-dependent handles/UI, not once-per-campaign logic. |
| Closing a campaign | `ScriptRuntime::expireCampaign()` is called before `world.close()`; `world.close()` closes the event manager and clears its counters. | Teardown, persistence reset. |

`GameReloaded` is a native trigger token (class `ET_GAME_RELOADED`, no payload).
Source confirms it is fired only in the save-load path, after
`load_game` succeeds (`game_strat_handler.cpp`). A fresh campaign does not fire
it. Conversely, `onNewGameLoaded` is documented and wired as fresh-campaign only:
a save load never reaches `world.open()`. `onNewGameStart` runs before the world
is open and is the "nothing loaded yet" point.

Practical consequences:

- Do not use `onCampaignMapLoaded` for "once per campaign": it runs after every
  battle return and every load.
- Do not use `GameReloaded` to initialize a brand-new campaign; it will not run.
- Do not use `onNewGameLoaded` to reattach state after loading a save; use the
  save-load signal or, better, make the state part of the save.
- The tool's generated "campaign started" hook template is anchored after the
  first world update's `first_time_call()` (`world.cpp`), not at
  `GameReloaded`. Keep the distinction in test expectations.
- A new campaign closes the previous world and clears event counters; a
  process-local static does **not** clear. This is the main reason a static
  "once" guard behaves differently from a counter guard across campaign
  restarts in the same process.

## 16.3 Once without lying

### Saved guard in a campaign script

Use an event counter, and set it before the action it guards:

```text
; M2EX logging shown; REX uses script_log
monitor_event FactionTurnStart FactionIsLocal
    and I_EventCounter my_feature_done == 0
    set_event_counter my_feature_done 1
    log info my feature ran once
end_monitor
```

The counter is saved, so a load sees the guard. The new-campaign case clears it.
A per-faction "once" needs a per-faction name or condition:

```text
monitor_event FactionTurnStart FactionType england
    and I_EventCounter my_feature_done_england == 0
    set_event_counter my_feature_done_england 1
    ...
end_monitor
```

An event-counter guard is campaign-global. It is not a per-player lock, and in a
hotseat campaign the same counter table is shared by all human factions.

### Guard in C++

The owning helper is `src/game/event_manager.h` (and the REX counterpart):

```cpp
#include "event_manager.h"

const RESOURCE_ID flag("my_feature_done");
if (event_manager.event_counter_get(flag) == 0) {
    event_manager.event_counter_set(flag, 1);
    // do the one-time work
}
```

`event_counter_set` fires `EventCounter` only when the value changes, so the
guard is idempotent. It creates the counter if absent. `event_counter_inc` fires
`EventCounter` whenever its increment is non-zero, even if you do not care about
the resulting value; use `set` for a boolean flag, and use `get`/`exists` to
distinguish "absent" from "present and zero" when that matters.

Setting the guard before the action avoids a re-entrant second entry while the
action is still running. If the action can fail halfway, make it idempotent or
use a separate "started" guard rather than assuming the operation is
transactional.

### The generated native-hook once guard

The Modding tab's generated C++ `once` option is implemented as:

```cpp
static bool _generated_event_fired = false;
```

This is process-local. It is not saved, is not cleared by a new campaign, and is
shared by every campaign in that game process. It is acceptable for a
single-session test hook, but it is **not** a save-safe once-per-campaign guard.
For a shipped feature, replace it with an event-counter check, or move the
once logic into a campaign monitor that uses a saved event counter.

The generated campaign and plugin outputs do not have this problem: their once
guard uses an event counter named `<event>_fired` and sets it before the action.
The event counter is saved with the campaign.

## 16.4 Multiplayer and hotseat cautions

- `EVENT_TRIGGER::process_triggers` returns early in a battle when more than one
  human player is in the battle. Battle hooks and battle-trigger actions are not
  a reliable enforcement mechanism in multiplayer battles.
- Trait/advice triggers are also skipped in multiplayer battles and replays
  because they consume random numbers; see [tutorial 4](04-event-actions-and-cpp-safety.md).
- In hotseat, the campaign state (including event counters) is shared. The
  "local player" changes as the turn passes, so `FactionIsLocal` and
  `CharacterIsLocal` can be true for different factions at different times. A
  global once-counter blocks every player after the first, not each player.
- The developer console can be disabled for hotseat multiplayer unless the
  administrator has logged on. A test that relies on console commands may not
  work in that mode.
- Direct side effects must be deterministic and idempotent. A load on two
  clients, or a `GameReloaded` handler that mutates shared state, is not a
  synchronization mechanism. Event counters are save state, not locks.
- A battle or phase event that fires per faction/alliance will run once per
  notification on every client that processes it. Test the real hotseat/MP case
  before shipping, not just a single-player campaign.

## 16.5 Hooks that are not "once"

Even with a saved guard, remember these engine behaviors:

- `BattleFinished` is fired once per alliance, from `BATTLE::battle_end` (both
  ports) and additionally from M2EX `BATTLE::trigger_battle_end`.
- Battle phase events (`BattleAiCommenced`, `BattleDeploymentPhaseCommenced`,
  `BattleConflictPhaseCommenced`) are fired per faction in the battle.
- `PostBattle` is fired in `FACTION::strat_update` for the generals reached
  there; it is not a single battle-level notification and is skipped for
  withdrawals (`CONFLICT_TYPE_WITHDRAW`).
- `EventCounter` is fired by `historic_event` (both ports increment the named
  event counter) and by event-counter sets/increments. A monitor that responds
  by doing the same thing again is a cascade, not a once guard. See
  [tutorial 17](17-reentrancy-recursion-and-performance.md).
- A computed `GameReloaded` or `onCampaignMapLoaded` effect can run on every
  load/map entry. Guard it if the effect is not idempotent.
- A script include or plugin `require` that is inserted twice by hand can make
  two monitors/handlers run. The build tool replaces managed marker blocks
  instead of duplicating them; keep those blocks intact.

## 16.6 A save/load test that proves something

For a stateful feature:

1. Start a new campaign with a test mod and a unique log marker.
2. Trigger the condition once; confirm the counter/flags in the log or by
   behavior.
3. Save the game.
4. Quit and restart the game process.
5. Load the save; confirm the feature does not fire a second time and the
   state is still correct.
6. Start a new campaign in the same process and confirm whether the feature is
   supposed to reset. For saved counters it resets; for C++ statics it will not.
7. If the feature is claimed for both ports, repeat with each port.
8. If the feature is claimed for hotseat or multiplayer, run the relevant
   session and repeat the load/boundary checks with more than one player.

For a new-campaign hook, verify that the post-load hook and the new-campaign
hook do not cross: a new campaign should not depend on `GameReloaded`, and a
load should not depend on `onNewGameLoaded`. A test that only runs one path can
miss the other.

## 16.7 Checklist

- [ ] The "once" state is saved (event counter) if it must survive save/load.
- [ ] I know whether the guard is campaign-global or per-faction/per-player.
- [ ] I did not use a C++ static or the generated C++ once flag as save state.
- [ ] The once flag is set before the action, and the action is idempotent or
      guarded on the next run.
- [ ] I used the correct lifecycle signal: `GameReloaded` for load,
      new-campaign hooks for fresh campaigns, per-turn events for turn logic.
- [ ] I checked event firing counts (per faction/alliance/general) and multiple
      call sites in both ports.
- [ ] I tested a save/load in a fresh process and a new campaign in the same
      process.
- [ ] I tested hotseat/multiplayer paths if the feature claims them, including
      the early return in `process_triggers` for multiplayer battles.
- [ ] I did not treat an event counter as a cross-client lock.

Next: [re-entrancy, recursion, and performance safety](17-reentrancy-recursion-and-performance.md).
