# 2. Adding a new native event

A native event is the engine saying "this happened." It is not the action that
should follow from it. The clean shape is:

```text
engine hook  ->  trigger class  ->  process_triggers(...)
                                      |
                                      +-> text campaign monitors / trait triggers
                                      +-> Lua and Squirrel handlers (through the export table)
```

This tutorial uses the concrete event `SettlementTaxChanged`. The complete
tested walkthrough, including the files changed and the expected log lines, is
[tutorial 9](09-walkthrough-settlement-tax-event.md). Read this one first if you
want the general recipe.

## 2.1 Choose the context class before the name

An event class derives from the base that supplies the right script-visible
context:

| Base | You get | Typical source |
|---|---|---|
| `FACTION_EVENT_TRIGGER` | faction (and, in M2EX, religion) | faction-level notifications |
| `SETTLEMENT_EVENT_TRIGGER` | faction, settlement, region; M2EX also religion | settlement/building events |
| `CHARACTER_RECORD_EVENT_TRIGGER` | character record, faction, region, character type | character events |
| `EVENT_TRIGGER` | no subject by default; override the accessors you need | custom minimal events |

The bases and their virtual accessors are in `src/game/triggers.h` and
`src/game_rtw/triggers.h`. The generated event tables encode, per token, which
accessors the concrete class actually overrides. A class that inherits
`SETTLEMENT_EVENT_TRIGGER` without overriding anything extra gets exactly that
base's exported fields.

For `SettlementTaxChanged` the settlement is the subject and the owner faction is
already supplied by the same base, so `SETTLEMENT_EVENT_TRIGGER` is the right
choice. A global chat message that has no subject should use the plain
`EVENT_TRIGGER` base, not an arbitrary character or faction.

## 2.2 Declare the class and its trigger data

Put the class next to the other events for its subject. For this event, edit the
port's `settlement_triggers.h`.

M2EX (`src/game/settlement_triggers.h`):

```cpp
class ET_SETTLEMENT_TAX_CHANGED : public SETTLEMENT_EVENT_TRIGGER {
public:
    ET_SETTLEMENT_TAX_CHANGED(SETTLEMENT&);

private:
    DECLARE_TRIGGER_DATA
};
```

REX (`src/game_rtw/settlement_triggers.h`) gets the same declaration. Do not
put either class in a shared header: each port has its own concrete trigger
definitions and its own token table.

Then add the documentation record and the data definition in that port's
`settlement_triggers.cpp`:

```cpp
DEFINE_EVENT_DOCUMENTATION_DEMON(ET_SETTLEMENT_TAX_CHANGED,
                                 /*Identifier*/ "SettlementTaxChanged",
                                 /*Event*/ "A settlement's effective tax level changed",
                                 /*Exports*/ "faction, settlement, region_id, religion", // M2EX
                                 /*Author*/ "Modding tutorial")

DEFINE_TRIGGER_DATA(ET_SETTLEMENT_TAX_CHANGED, "SettlementTaxChanged")

ET_SETTLEMENT_TAX_CHANGED::ET_SETTLEMENT_TAX_CHANGED(SETTLEMENT& s)
    : SETTLEMENT_EVENT_TRIGGER(s) {}
```

For REX, change the `Exports` string to
`"faction, settlement, region_id"` because its settlement base has no
`religion()` accessor. The `Exports` line is documentation, not the executable
payload mask; the table entry is what controls script payload fields.

What each piece does:

- `DECLARE_TRIGGER_DATA` declares `triggers()`, `trigger_name()`, `clone()`, and
  the static registration members.
- `DEFINE_TRIGGER_DATA` defines those members. It must appear once, in exactly
  one `.cpp` for that class.
- The constructor stores the `SETTLEMENT&` in the base. The reference is valid
  for the synchronous `process_triggers` call; do not keep it after the call.
- `DEFINE_EVENT_DOCUMENTATION_DEMON` feeds the runtime documentation dump. It is
  compiled only when the documentation-demon feature is enabled, so it is not a
  substitute for the table entry.

The trigger base class is a good example of why you must read the other port:
`FACTION_EVENT_TRIGGER::religion()` exists in M2EX but not in REX. Adding a
shared trigger class that calls it will compile in M2EX and fail in REX. That is
a porting issue, not a build-system problem.

## 2.3 Add the event to the script export table

The export table is what lets Lua and Squirrel dispatch the token. The text
monitor parser and trait triggers use the trigger token registration; they do
not consult this table. In source:

```text
src/game/scripting/generated/event_exports_m2.h
src/game/scripting/generated/event_exports_rtw.h
```

Each entry has a token string and an accessor bitmask. For a plain settlement
event with no extra overrides:

M2EX:

```cpp
{ "SettlementTaxChanged", bit(Accessor::Faction) | bit(Accessor::RegionId)
                              | bit(Accessor::Religion) | bit(Accessor::Settlement) },
```

REX:

```cpp
{ "SettlementTaxChanged", bit(Accessor::Faction) | bit(Accessor::RegionId)
                              | bit(Accessor::Settlement) },
```

Insert the row in sorted order by token and update `kTokenCount`:

```cpp
inline constexpr std::size_t kTokenCount = 222; // M2EX example at this snapshot
```

The exact count at the inspected snapshot is:

| Port | `kTokenCount` before the new row | After adding this event |
|---|---|---|
| M2EX | `221` | `222` |
| REX | `263` | `264` |

The REX number is **not** a live-event count. In this tree, 82 of those rows are
inert Remastered-parity stubs registered through `DEFINE_RR_STUB_EVENT`, and
there is also an alias entry (`UnitHasRouted`). The per-source comment block in
the header is a cross-check, not something the compiler recomputes.

If you are implementing an event whose REX token already exists as an inert RR
stub, do not add a second registration. Find its `DEFINE_RR_STUB_EVENT(...)`
line, remove that stub (and its class/trigger registration), replace it with the
real trigger class and `DEFINE_TRIGGER_DATA`, and update the existing export-table
row's accessor mask instead of adding another row. The stub token set is also
what makes the "RR compatibility stub event (never fires in REX)" warning; the
warning would remain even after a real event with the same name was added if the
stub were left in place.

Important checks in the generated header:

- `static_assert(std::size(kTokens) == kTokenCount)` catches forgetting the
  count or the row length.
- `tokensAreSorted()` catches inserting the row out of order or duplicating a
  token.
- `kEopAliasCount` and the alias-resolution check exist only on the M2EX side.

### The generator is missing in this snapshot

The generated headers and `EventDispatch.cpp` comments tell you to rerun
`util/gen_event_exports.py`. In the inspected `2022` tree that file does not
exist. The latest native-event change in this snapshot edited the table by hand.
That is the verified path here.

Before editing manually, check your checkout:

```bash
git -C <repo> ls-tree -r --name-only HEAD | grep gen_event_exports.py
```

If the script is present, use it and verify that it changed only the intended
port tree. If it is absent, update the row and count by hand and use the tests
below. Do not invent a new generator as part of an event change unless you have
first reproduced the existing table convention.

### What happens if you forget the row

The text layer still receives the event because `WORLD::notify_script_of_event`
runs the DSL first and only then calls the Lua/Squirrel fan-out. The fan-out is
where the missing row shows up:

```text
script event dispatch: trigger token <SettlementTaxChanged> is not in the generated export table
```

In a development configuration this reaches an assertion; in Retail it is an
error log. In both cases, script handlers are not dispatched. A text-only
campaign test will not prove that the export table is correct. Add a Lua or
Squirrel handler, or run the scripting self-test, before calling the feature
done.

## 2.4 Insert the actual hook

The event should be emitted once, after the state has settled. In
`SETTLEMENT::tax_level_set`, the changed state is protected by the comparison,
so the hook belongs inside that branch, after the assignment and the mechanics
recalculation:

```cpp
void SETTLEMENT::tax_level_set(TAX_LEVEL settlement_tax) {
    // M2EX additionally forces castles to TAX_LEVEL_NORMAL here.
    if (m_settlement_tax != settlement_tax) {
        m_settlement_tax = settlement_tax;
        mechanics.recalculate();
        EVENT_TRIGGER::process_triggers(ET_SETTLEMENT_TAX_CHANGED(*this));
    }
}
```

The same hook goes in both `src/game/settlement.cpp` and
`src/game_rtw/settlement.cpp`, with each port's event class. The M2EX setter has
an extra castle normalization; retain it. This ensures the event reports the
effective tax level, not the caller's requested one.

Why inside the changed branch:

- Setting the same tax again does nothing and should not emit a duplicate event.
- `process_triggers` can synchronously run monitors and can queue events caused
  by Lua/Squirrel handlers. Emitting after the state update makes the payload
  and the read-only conditions agree.
- Emitting before `mechanics.recalculate()` would let a monitor see stale
  settlement mechanics.

Avoid these hook mistakes:

- **Do not construct a `CONDITION_SET` in the hook to filter the event.** The
  event is the fact; campaign monitors and trait triggers are the filters. This
  keeps the hook small and makes conditions editable without a rebuild.
- **Do not call `world.notify_script_of_event` directly.** The script dispatch
  contract requires the native engine path through `process_triggers`; calling
  the notifier yourself bypasses the trigger/advice path and the intended
  ordering.
- **Do not fire from constructors, destructors, or loaders unless the event's
  semantics really include setup changes.** `tax_level_set` can run while a
  campaign is being created, so this event may fire before script monitors are
  registered. If setup-time firing is undesirable, decide on a guard at the hook
  site rather than hiding the issue in a monitor.
- **Do not store the `EVENT_TRIGGER` object or a pointer to it.** Event base
  classes hold references to live engine objects. The useful lifetime is the
  synchronous notification; script payloads are snapshots and handles.

Hook placement should be found by the state transition, not by the screen or UI
button that usually causes it. Hooking the UI would miss AI, script, and
console-driven changes.

## 2.5 Add a campaign-script monitor

The minimal text monitor is:

```text
monitor_event SettlementTaxChanged SettlementTaxLevel > tax_normal
    log info high tax reached
end_monitor
```

That `log info` line is M2EX. The REX equivalent is:

```text
monitor_event SettlementTaxChanged SettlementTaxLevel > tax_normal
    script_log high tax reached
end_monitor
```

Note the syntax:

- The first condition is on the `monitor_event` line, with no leading `and`.
- The token is the registered string, `SettlementTaxChanged`, not the C++ class
  name `ET_SETTLEMENT_TAX_CHANGED`.
- The condition uses the new event's context. `SettlementTaxLevel` needs
  `et.settlement()`, which this event supplies.
- If you add another condition on a following line, it starts with `and`.
  See [tutorial 3](03-conditions-and-event-context.md).

For a full campaign-script structure, log variants, and test procedures, see
[tutorial 5](05-campaign-scripts-and-event-testing.md).

## 2.6 Make the scripting reference agree

After the table is updated, the generated scripting reference under
`docs/scripting/generated/` will be stale: it contains the event list and the
per-event handler documentation. Regenerate it with the rebuilt binary:

```text
M2EX.exe --generate-script-docs   <repo>/docs/scripting/generated
REX.exe  -generate-script-docs:<repo>/docs/scripting/generated
```

The check form is:

```text
M2EX.exe --check-script-docs   <repo>/docs/scripting/generated
REX.exe  -check-script-docs:<repo>/docs/scripting/generated
```

Run the command from the port's game data directory so the databases open. Pass
the generated **root**; the executable appends its own `m2` or `rtw` directory.
The generated tree is committed input to the documentation gate, not hand-edited
Markdown.

If you do not regenerate the reference, expect `--check-script-docs` to report
drift. That is a real CI/documentation failure even if the game runs.

## 2.7 Build and test both layers

For a port that received the event, build that solution in `Release` (or `Fast`
first), install it, and test:

1. **Text layer:** a campaign monitor with the event name and a visible log line.
2. **Script layer:** `events.on("SettlementTaxChanged", ...)` in Squirrel, or
   `function onSettlementTaxChanged(eventData)` in EOP-Lua.
3. **Export-table sanity:** build with the event table updated; if you have a
   development build, run the scripting self-test and check for token failures.
4. **Both ports:** build and repeat if the feature is meant to be shared.

The practical test order is text monitor first, plugin handler second. If the
text monitor works but the plugin handler does not, suspect the export table,
the handler spelling, or the payload mask, not the hook.

## 2.8 Common failure modes

| Symptom | Likely cause |
|---|---|
| Text monitor never fires | Hook not reached, wrong token spelling, monitor condition is false, or the event fired before monitoring started |
| Text monitor fires but Squirrel/Lua does not | Missing/stale export table row, handler registered under the wrong event name, or script layer not running |
| Both fail | Hook is in the wrong port tree, state change predicate is wrong, or the event is only fired in a code path you did not exercise |
| Fires several times | Hook sits outside the "state actually changed" guard, or is in a code path called once per entity/UI refresh |
| Works in M2EX, not REX | REX has its own trigger class/source/table; a shared hook with M2-only APIs will not compile or will not exist |
| Build fails on a missing member | You copied an M2 class/accessor into REX; `religion()` and other M2-only payload methods are common examples |
| Build links but triggers never appear | The class `.cpp` is not in the project, or `DEFINE_TRIGGER_DATA` is missing |
| Compiles after insertion but script dispatch asserts | The table row is missing, unsorted, or has a mask that does not match the class overrides |

## 2.9 Checklist

- [ ] The event name is new and not duplicated in either port.
- [ ] The context base supplies every condition you intend to use.
- [ ] The class is declared in the port's trigger header and defined once in its
      trigger `.cpp`.
- [ ] `DEFINE_TRIGGER_DATA` uses the exact public token spelling.
- [ ] The hook is inside the state-changed branch, after the state is settled.
- [ ] The event export row is present, sorted, and the accessor mask matches the
      class's actual overrides.
- [ ] `kTokenCount` and source-count comments are updated.
- [ ] The scripting reference was regenerated, or the expected drift is recorded.
- [ ] Text monitor and plugin handler are both tested.

Next: [conditions, context, and trigger requirements](03-conditions-and-event-context.md).
