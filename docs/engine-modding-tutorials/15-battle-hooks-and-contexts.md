# 15. Battle and combat hooks, contexts, and testing

Battle events are ordinary trigger events (`EVENT_TRIGGER::process_triggers`)
fired from battle code. Their difficulty is not the registration; it is that
battle state has several notions of "subject" (alliance, faction, army, unit,
character) and several firing sites. A condition that works on one battle event
can return false on another because the event does not carry the accessor it
needs.

[Tutorial 2](02-adding-a-native-event.md) covers the mechanics of adding an
event. This tutorial focuses on the battle-specific hooks, payloads, and test
routes.

## 15.1 What the tree already fires

The class definitions are in `src/game/battle_triggers.h` and
`src/game_rtw/battle_triggers.h`. The important contexts:

| Event token | Class/base | Context | Firing site (inspected tree) |
|---|---|---|---|
| `PreBattle` | `NC_CHARACTER_RECORD_EVENT_TRIGGER` | character | Registered, but no `process_triggers(ET_PRE_BATTLE(...))` call was found. Treat it as not wired in this snapshot. |
| `PreBattleWithdrawal` | `NC_CHARACTER_RECORD_EVENT_TRIGGER` | character, faction, region | `BATTLE::setup_withdraw_from_battle` in `battle.cpp` |
| `BattleAiCommenced` | `FACTION_EVENT_TRIGGER` | faction | `BATTLE::update_battle_ai` when `GTA_TICKS_TO_ESTABLISH_PLAN` is reached |
| `BattleDelayPhaseCommenced` | `FACTION_EVENT_TRIGGER` | faction | `BATTLE::delay_start` |
| `BattleDeploymentPhaseCommenced` | `FACTION_EVENT_TRIGGER` | faction | `BATTLE::deployment_start` |
| `BattleConflictPhaseCommenced` | `FACTION_EVENT_TRIGGER` | faction | `BATTLE::conflict_start` |
| `BattlePlayerUnitAttacksEnemyUnit` | `EVENT_TRIGGER` with unit overrides | `player_unit`, `enemy_unit`, infer helpers | unit attack code |
| `BattleUnitRouts`, `BattleArmyRouted`, etc. | `BATTLE_EVENT` variants | unit or army, depending on overrides | battle unit/army code |
| `BattleFinished` | `BATTLE_EVENT` | **no payload** (`Exports: none`, mask 0 in both export tables) | `BATTLE::battle_end` in both ports, plus M2EX `BATTLE::trigger_battle_end` |
| `PostBattle` | `NC_CHARACTER_RECORD_EVENT_TRIGGER` | character, faction, region | `FACTION::strat_update` after battle resolution, per general |

This table is a map, not a promise that every event fires on every path. Use
the actual `process_triggers` call as the authority:

```bash
git -C <repo> grep -n 'process_triggers(ET_BATTLE' -- src/game src/game_rtw
git -C <repo> grep -n 'process_triggers(ET_POST_BATTLE' -- src/game src/game_rtw
```

Two consequences are easy to miss:

- **The phase events are per faction, not per battle.** The loops in
  `battle.cpp` iterate every alliance and every faction in the alliance. In a
  two-sided battle that means multiple notifications for the same battle.
- **`BattleFinished` is per alliance.** Both ports loop over
  `m_number_of_alliances` and call `process_triggers(ET_BATTLE_FINISHED(...))`
  for each alliance. A monitor on `BattleFinished` is not a "once per battle"
  hook. The REX `Battle::battle_end` site is the only one; M2EX has a second site
  in `BATTLE::trigger_battle_end`. Porting a hook from one site in REX to only one
  site in M2EX is a parity bug.

`EVENT_TRIGGER::process_triggers` also returns immediately in the campaign editor
and in a battle with more than one human player (`battle_game` and a human
players mask total greater than one). Do not build multiplayer battle rules on
these callbacks; the engine deliberately skips trigger processing there.

## 15.2 What result and success data is available

The battle result/success values live in the battle and alliance state:

- `WonBattle` tests the event character's army result. Its trigger requirement
  is `character_record`.
- `BattleSuccess` tests the event character's alliance battle-success rating
  (`close`, `average`, `clear`, `crushing`). It also requires
  `character_record`.
- `I_WonBattle <faction>` looks up the named faction's alliance in
  `const_battle`; its trigger requirement is empty because it does not read the
  event trigger. The code implements it even though its documentation metadata
  has been stale in this tree.

That means `BattleFinished` cannot answer `WonBattle` or `BattleSuccess`: it has
no character. A monitor on `BattleFinished` with either condition will log an
event-data error and evaluate false. Use `PostBattle` when you need per-general
result/success conditions, or use a global condition such as `I_WonBattle` on
`BattleFinished` (and account for the per-alliance firing).

For unit-context conditions, the same rule applies. For example,
`BattlePlayerUnitClass` checks `et.player_unit()`, and its documentation says
its trigger requirement is `player_unit`. An event that only supplies a unit via
`unit()` or only supplies a faction will not satisfy it. Read the condition's
`test_condition` and `Trigger Requirements` together before choosing an event:

```cpp
CONDITION_EVAL_ASSERT_MSG(et.player_unit() != null,
                          "BattlePlayerUnitClass needs a player unit.\n");
```

## 15.3 Adding a battle event with the right context

Choose the context from the conditions the event must support, not from the
screen that triggered it:

- **Faction-level phase/notification** — derive from `FACTION_EVENT_TRIGGER`.
  Faction conditions and religion (in M2EX) work.
- **Per-general result** — derive from `NC_CHARACTER_RECORD_EVENT_TRIGGER` (as
  `PostBattle` does) so character, army-result, and trait/advice conditions work.
- **Unit event** — derive from `BATTLE_EVENT` and override `unit()`,
  `player_unit()`, or `enemy_unit()` as appropriate. The existing
  `ET_BATTLE_PLAYER_UNIT_ATTACKS_ENEMY_UNIT` class is the model: it stores the
  two `const UNIT&` references and exposes `infer_attacking_unit`,
  `infer_defending_unit`, `player_unit`, and `enemy_unit`.
- **Alliance-level end** — `BattleFinished` is the current class. Adding a
  character or result accessor to it is not a small edit: the accessor must
  exist on `EVENT_TRIGGER`, have a payload slot in `EventPayload`, have a mask
  bit in both export tables, and be documented. Prefer an existing context
  unless you truly need a new script-visible field.

The references stored in a trigger are synchronous. `process_triggers` runs
monitors immediately; the object is not a persistent record. Do not cache a
`UNIT*` or `ARMY*` from a trigger for use later in the campaign. Script payloads
are snapshots; direct C++ must null-check and re-verify what it fetches.

When you find a firing site, check all of them. A hook in a single `if` branch
can miss the other end path. This is especially visible at battle end:

- M2EX: `BATTLE::battle_end` and `BATTLE::trigger_battle_end` both call
  `ET_BATTLE_FINISHED`.
- REX: only `BATTLE::battle_end` does.

If your feature is "on battle end, do X once," decide whether "battle end" means
each alliance's end notification (the current semantics) or something you must
guard with an event counter. Do not silently change the existing event's firing
count for mods that already rely on it.

## 15.4 Testing battle hooks

The tool's headless battle smoke test is a **load** test:

```bash
m2tw-latest-build --test-battle
```

It launches a shipped custom battle, waits for the engine's `Conflict Phase`
log marker, and closes the game. It does not play the battle to completion and
does not assert your monitor fired. The archived `system.log.txt` in the run
folder is the useful part. The test is described in the tool's README under
headless game-load tests; the relevant configuration switches include
`--test-game`, `--test-mod`, `--test-battle-name`, and `--test-out`.

Practical test routes:

1. **Battle start/phase events** — a Squirrel/Lua plugin handler (or a
   campaign-script monitor in a campaign battle) that writes a unique log line.
   For a standalone custom battle, use a plugin handler rather than a
   campaign-script include, because there is no campaign script loaded in the
   custom-battle path.
2. **Unit events** — use an event whose conditions match the unit context, or
   log the event token without conditions and inspect which payload fields are
   present. Remember that conditions can short-circuit and that an
   `event_data` error is logged rather than crashing.
3. **Battle end** — play a small campaign battle or a custom battle to its end
   and search the engine log for the marker. `BattleFinished` fires per
   alliance; `PostBattle` path is skipped for withdrawals (the source comments
   around `ET_POST_BATTLE` explicitly exclude `CONFLICT_TYPE_WITHDRAW`). Use
   `PreBattleWithdrawal` for the withdrawal case.
4. **Filtering sides** — use `FactionIsLocal`/`CharacterIsLocal` where the
   context supplies them, or compare the payload's faction/character. Be aware
   that a hotseat game changes which faction is local. For a reliable test,
   filter on a specified faction or a test marker rather than "the local side".
5. **Both ports** — test the same scenario in each port. A built M2EX binary is
   not evidence for REX. The hook may have a different number of call sites
   (see `BattleFinished` above) and different payload fields.

Headless test switches are in the tool's launcher documentation; the skill of
building a test mod and adding a monitor/plugin is covered in
[tutorial 5](05-campaign-scripts-and-event-testing.md) and
[tutorial 6](06-scripting-plugins-lua-squirrel-eop.md). The run logs are the
final evidence; a PASS for battle loading only means the battle loaded.

## 15.5 Checklist

- [ ] I know whether the event is per faction, per general, per unit, or per
      alliance, and I tested the actual firing count.
- [ ] Every condition I use on the event reads an accessor the event supplies;
      I read the condition's `test_condition`, not just its description.
- [ ] I found all `process_triggers` sites for the event in both ports, including
      M2EX's extra `trigger_battle_end` site.
- [ ] I used `PostBattle`/character context for result and success conditions;
      I did not expect `BattleFinished` to carry character data.
- [ ] I do not store battle object pointers beyond the synchronous call.
- [ ] I considered the early return in `process_triggers` for multiplayer
      battles and the campaign editor.
- [ ] I tested with a logging plugin/monitor, not just with a headless
      `Conflict Phase` PASS.
- [ ] I tested both ports and both a start path and an end/withdrawal path where
      applicable.

Next: [save, once, and lifecycle semantics](16-save-once-and-lifecycle.md).
