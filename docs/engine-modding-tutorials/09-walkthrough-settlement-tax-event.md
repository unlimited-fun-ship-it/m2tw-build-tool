# 9. Walkthrough: a settlement tax event, end to end

This is the complete example. It adds one native event, makes it available to
text monitors and Lua/Squirrel, and proves it with logs in both REX and M2EX.

The event is:

```text
SettlementTaxChanged
```

It fires when a settlement's **effective** tax level changes. The subject is the
settlement, so the event derives from `SETTLEMENT_EVENT_TRIGGER`. Existing
`SettlementTaxLevel` conditions can read the new level; we do not add a new
payload accessor for the old/new value.

## 9.1 Design decisions

Do these checks before editing:

```bash
git -C <repo> grep -n 'SettlementTaxChanged' -- src/game src/game_rtw
git -C <repo> grep -n 'tax_level_set' -- src/game src/game_rtw
git -C <repo> grep -n 'SettlementTaxLevel' -- src/game src/game_rtw
```

Expected findings at the inspected snapshot:

- no existing `SettlementTaxChanged` token;
- one canonical setter, `SETTLEMENT::tax_level_set`, in each port;
- `SettlementTaxLevel` exists in both ports and requires a settlement context.

Design choices:

- **Emit only, do not act.** The hook fires the event; campaign monitors or plugins
  decide what to do.
- **Hook the setter, not the UI.** This catches AI, script, and console-driven tax
  changes as well as player clicks.
- **Guard on a real change.** Setting the same tax again emits nothing.
- **Fire after the state is settled.** Compute mechanics first, then notify.
- **No old-level payload.** If a mod needs the old level, it should add an
  explicit accessor and payload field as a separate, larger change. Do not hide
  the old value in a static variable.
- **Two ports, two tables.** M2EX has a religion payload; REX does not.

## 9.2 Add the class to both ports

Add the declaration to:

- `src/game/settlement_triggers.h` (M2EX)
- `src/game_rtw/settlement_triggers.h` (REX)

```cpp
// Generated event: SettlementTaxChanged
class ET_SETTLEMENT_TAX_CHANGED : public SETTLEMENT_EVENT_TRIGGER {
public:
    ET_SETTLEMENT_TAX_CHANGED(SETTLEMENT&);

private:
    DECLARE_TRIGGER_DATA
};
```

The comment is optional; the token spelling and class name are not.

Add the documentation record, data registration, and constructor to:

- `src/game/settlement_triggers.cpp`
- `src/game_rtw/settlement_triggers.cpp`

M2EX:

```cpp
DEFINE_EVENT_DOCUMENTATION_DEMON(ET_SETTLEMENT_TAX_CHANGED,
                                 /*Identifier*/ "SettlementTaxChanged",
                                 /*Event*/ "A settlement's effective tax level changed",
                                 /*Exports*/ "faction, settlement, region_id, religion",
                                 /*Author*/ "Modding tutorial")

DEFINE_TRIGGER_DATA(ET_SETTLEMENT_TAX_CHANGED, "SettlementTaxChanged")

ET_SETTLEMENT_TAX_CHANGED::ET_SETTLEMENT_TAX_CHANGED(SETTLEMENT& s)
    : SETTLEMENT_EVENT_TRIGGER(s) {}
```

REX uses the same class and constructor, but the documentation export string is:

```cpp
                                 /*Exports*/ "faction, settlement, region_id",
```

The `Exports` string is the human-readable documentation. The script payload is
controlled by the export table in the next step.

## 9.3 Add the export-table rows

Insert the token in sorted order in each port's table.

M2EX (`src/game/scripting/generated/event_exports_m2.h`) — between
`SettlementSelected` and `SettlementTurnEnd`:

```cpp
{ "SettlementTaxChanged", bit(Accessor::Faction) | bit(Accessor::RegionId) |
                          bit(Accessor::Religion) | bit(Accessor::Settlement) },
```

REX (`src/game/scripting/generated/event_exports_rtw.h`) — between
`SettlementSelected` and `SettlementTrade`:

```cpp
{ "SettlementTaxChanged", bit(Accessor::Faction) | bit(Accessor::RegionId) |
                          bit(Accessor::Settlement) },
```

Update the table counts in the same files:

```text
M2EX: kTokenCount 221 -> 222
REX:  kTokenCount 263 -> 264
```

Also update the comment block that records the per-source counts. At this
snapshot, the event belongs to `settlement_triggers.cpp`:

- M2EX settlement count `32 -> 33`, total `221 -> 222`;
- REX settlement count `23 -> 24`, table total `263 -> 264`.

The REX total is not the sum of live `DEFINE_TRIGGER_DATA` lines; it includes
inert stubs and the `UnitHasRouted` alias. Keep the existing convention in that
header rather than "fixing" its arithmetic.

Verify the source references:

```bash
git -C <repo> grep -n 'SettlementTaxChanged' -- src/game/settlement_triggers.cpp src/game_rtw/settlement_triggers.cpp
git -C <repo> grep -n 'SettlementTaxChanged' -- src/game/scripting/generated/event_exports_m2.h src/game/scripting/generated/event_exports_rtw.h
```

This snapshot's event-table generator is not present in the `2022` tree under
`util/gen_event_exports.py`, so this manual edit is the verified path. If your
checkout contains a generator, use it after checking its output; the procedure
above is still the correct fallback.

## 9.4 Fire the event from the tax setter

M2EX (`src/game/settlement.cpp`):

```cpp
void SETTLEMENT::tax_level_set(TAX_LEVEL settlement_tax) {
    //@# override tax level in castle ???
    if (is_castle()) {
        settlement_tax = TAX_LEVEL_NORMAL;
    }
    if (m_settlement_tax != settlement_tax) {
        m_settlement_tax = settlement_tax;
        mechanics.recalculate();
        EVENT_TRIGGER::process_triggers(ET_SETTLEMENT_TAX_CHANGED(*this));
    }
}
```

REX (`src/game_rtw/settlement.cpp`) has no castle normalization:

```cpp
void SETTLEMENT::tax_level_set(TAX_LEVEL settlement_tax) {
    using namespace SM;
    if (m_settlement_tax != settlement_tax) {
        m_settlement_tax = settlement_tax;
        mechanics.recalculate();
        EVENT_TRIGGER::process_triggers(ET_SETTLEMENT_TAX_CHANGED(*this));
    }
}
```

Both `.cpp` files already include `settlement_triggers.h`. If your local tree has
changed that, include it explicitly. The event is constructed on the stack, the
base stores the `SETTLEMENT&`, and `process_triggers` performs the synchronous
notification. Do not retain the trigger object afterward.

The fire is inside the "value actually changed" branch and after
`mechanics.recalculate()`. A monitor that runs during notification therefore
sees the new tax level and recalculated mechanics. A request that resolves to
the same level emits nothing. M2EX castle writes normalize to normal before the
comparison, so a castle that is already at normal does not emit.

## 9.5 Add a text test

For M2EX, in the test campaign's `campaign_script.txt`:

```text
script
    declare_counter high_tax_events

    monitor_event SettlementTaxChanged SettlementTaxLevel > tax_normal
        inc_counter high_tax_events 1
        log_counter info high_tax_events
    end_monitor

    wait_monitors
end_script
```

For REX:

```text
script
    monitor_event SettlementTaxChanged SettlementTaxLevel > tax_normal
        script_log SettlementTaxChanged above normal
    end_monitor

    wait_monitors
end_script
```

The first condition is on the `monitor_event` line and has no leading `and`.
The condition is supplied by the event's settlement context. If the campaign
starts with all settlements at normal tax, this monitor will not fire until
something changes tax.

You can trigger the change manually through the settlement UI, or use the
plugin below to make the test self-driving. The hook also responds to AI and
script-driven tax changes, which is intentional; do not assume a manual click is
the only source.

## 9.6 Make a self-driving Squirrel test

Put this throwaway plugin in a loose test tree or a test mod:

```text
<test-tree>/script/manifest.nut
<test-tree>/script/main.nut
```

`manifest.nut`:

```nut
return {
    name = "tax_event_probe"
    entry = "main"
    apiVersion = 1
}
```

`main.nut`:

```nut
local tested = false

::events.on("campaignMapLoaded", function(e) {
    if (tested) return
    tested = true

    local campaign = ::game.campaign()
    if (!campaign.isOpen) return

    local i = 0
    while (i < campaign.settlementCount) {
        local s = campaign.settlement(i)
        i += 1
        if (s == null) continue

        // M2EX castles normalize all tax writes to normal. In REX this is false.
        if (s.isCastle) continue

        // Exactly one effective change for any starting level.
        local target = (s.taxLevel == 2) ? 3 : 2
        s.taxLevel = target
        return
    }
})

::events.on("SettlementTaxChanged", function(e) {
    if (e.settlement != null) {
        println("PROBE SettlementTaxChanged " + e.settlement.displayName)
    }
})
```

The probe skips castles because M2EX's `tax_level_set` forces them to normal; a
write to a castle may legitimately produce no event. The `isCastle` field exists
in both generated Squirrel references at this snapshot (in REX it reads as city),
but the skip primarily matters for M2EX.

The handler picks a target level that differs from the current level, so it
causes exactly one tax change for a non-castle. The write while the
`campaignMapLoaded` handler is running is queued by the script activation gate
and delivered after that handler returns, so the `SettlementTaxChanged` handler
registered in the same plugin is live by then.

## 9.7 Build and install

Build only the port you are testing, then install it:

```bat
msbuild medieval2.sln /p:Configuration=Release /p:Platform=x64 /m
```

```bat
msbuild romans.sln /p:Configuration=Release /p:Platform=x64 /m
```

Use the Linux builder to install the freshly built branch if that is your normal
workflow. Make sure the installed build is the one you just built: the engine
logs the commit/build stamp, and the executable timestamp changes.

If you test both ports, build both. A table row for M2EX does not exist in REX and
vice versa.

## 9.8 Run the test

For a direct launch on Windows:

```text
; REX
REX.exe -mod:<mod> -script_extra_dir:<test-tree> -strat:imperial_campaign

; M2EX
M2EX.exe --features.mod=<mod> --script.extra_dir <test-tree> --misc.bypass_to_strategy=imperial_campaign
```

The Squirrel test tree is loaded as an extra script scope. If you use the Linux
game-load helper instead, it has no `--script.extra_dir` option; place the plugin
under `<mod>/script/` and run the helper with `--test-mod <mod>`, or use your
normal direct-launch path. The helper is only a load smoke test; it does not
assert that our event fired.

Open the game log `<game-dir>/system.log.txt` after the campaign map loads.

Expected text-layer lines:

```text
; M2EX
[game.script] [info] high_tax_events = 1

; REX
[system.log] [info] [script_log] SettlementTaxChanged above normal
```

Expected plugin layer:

```text
PROBE SettlementTaxChanged <settlement display name>
```

The exact timestamp, channel prefix, and display name vary by build and
campaign. The presence of the unique marker is the assertion. If the text monitor
fires but the plugin line does not, check the export table and rebuild. If the
hook probe appears but neither consumer does, check the layer order in
[tutorial 8](08-debugging-builds-and-events.md).

## 9.9 Edge cases to test

1. **Same tax written twice.** No event on the second write.
2. **AI or script changes tax.** The event still fires; the hook is not UI-only.
3. **M2EX castle.** A tax write normalizes to normal; only an effective change
   fires.
4. **Campaign setup.** The setter can be called while a campaign is being
   constructed. If the event fires before the campaign script registers its
   monitor, that firing is observed only by anyone who was already attached
   (possibly a plugin). This is a semantic property of an engine-level change
   event, not a bug in the monitor.
5. **Save/load.** The event adds no new saved state. After loading, the next tax
   change should fire normally.
6. **M2EX religion payload.** A plugin reading `e.religion` on this event receives
   the faction's religion; on REX, that payload field is not exported. Do not
   write shared handler code that assumes it exists.
7. **Text monitor after export table omission.** Text monitors still work (the
   DSL runs before the Lua/Squirrel fan-out), but plugin handlers do not. Test
   the plugin layer separately.

## 9.10 Remove or extend it

To remove the feature cleanly:

1. remove the `ET_SETTLEMENT_TAX_CHANGED` class declarations;
2. remove the documentation macro, `DEFINE_TRIGGER_DATA`, and constructor from
   both trigger `.cpp` files;
3. remove the table rows and restore `kTokenCount` plus the comment totals;
4. remove the `process_triggers` calls from both `settlement.cpp` files;
5. regenerate both scripting references;
6. remove the test mod/plugin and restore the campaign script.

To extend it, add the missing context to the event class deliberately. For
example, if you want the old tax value, add a member and a virtual accessor, then
extend the port's `EVENT_TRIGGER` interface, `EventPayload` field map, and both
export masks. That is a cross-cutting feature change; do it only if a condition
or script genuinely needs the data and both ports can supply it.

## 9.11 Checklist

- [ ] I searched for an existing token before adding it.
- [ ] Both ports (if shared) have the class, docs, `DEFINE_TRIGGER_DATA`, export
      row, hook, and hook guard.
- [ ] I used each port's own payload mask.
- [ ] I used the canonical setter and fired only on an effective change.
- [ ] Text monitors work in both ports with their own logging command.
- [ ] The Squirrel probe causes and observes the event without manual UI work.
- [ ] I checked save/load and the M2EX castle normalization.
- [ ] I regenerated/checked the per-port scripting reference.

Back to the [index](README.md).
