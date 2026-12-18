# 4. Event actions, counters, and C++ safety

An event is a notification. The action belongs in a monitor, a trait/advice
effect, or a deliberate engine call. Keeping that separation makes the C++ hook
small, keeps behavior editable as data, and avoids surprising every player who
loads a mod with different balance assumptions.

This tutorial covers the two action layers, counter semantics, direct engine
access, and the lifetime/include rules that matter when you do cross the line
from emitting an event to changing state.

## 4.1 Prefer campaign-script actions

The campaign-script layer already has commands for counters, events, traits,
money, armies, settlements, and logging. A monitor is the natural owner of "when
this event happens, do that":

```text
monitor_event SettlementTaxChanged SettlementTaxLevel > tax_normal
    inc_counter high_tax_turns 1
    set_event_counter high_tax_seen 1
    if I_CompareCounter high_tax_turns = 3
        ...
    end_if
end_monitor
```

The exact command names and condition case are worth checking in the source
rather than guessing. For example, this tree registers:

- `declare_counter`, `inc_counter`, `set_counter` in
  `src/game/script_semantics.cpp` (and the REX equivalent);
- `set_event_counter`, `inc_event_counter` in
  `src/game/script_campaign.cpp` / `src/game_rtw/script_campaign.cpp`;
- logging as described in [tutorial 5](05-campaign-scripts-and-event-testing.md).

Two counters that look interchangeable but are not:

- **Script/local counters** are the `declare_counter` family used by
  `I_CompareCounter`. They live in the script's counter table.
- **Event counters** are the `EVENT_MANAGER` table used by
  `I_EventCounter`, `EventCounter`, `set_event_counter`, and
  `M2TWEOP.setScriptCounter`. Updating one can fire the `EventCounter` event.

That last point matters: writing an event counter is not a silent variable
assignment. If the value changes, it can invoke other monitors through
`ET_EVENT_COUNTER`. Do not set a counter in a loop just to "nudge" every event.

## 4.2 Event counters from C++

The public API is declared in `src/game/event_manager.h` and
`src/game_rtw/event_manager.h`:

```cpp
int32 event_counter_get(const RESOURCE_ID& id) const;
bool event_counter_exists(const RESOURCE_ID& id) const;
void event_counter_set(const RESOURCE_ID& id, int32 value);
int32 event_counter_inc(const RESOURCE_ID& id, int32 value = 1);
```

The manager is the global `event_manager`. A guarded direct action looks like
this:

```cpp
#include "event_manager.h"

const RESOURCE_ID flag("tutorial_high_tax_seen");
if (event_manager.event_counter_get(flag) == 0) {
    event_manager.event_counter_set(flag, 1);
}
```

`event_counter_set` creates an absent counter, overwrites an existing one, and
fires `ET_EVENT_COUNTER` only when the value actually changed. That makes the
guard above a once-only action. `event_counter_inc` fires the trigger when its
increment argument is non-zero. Read
`src/game/event_manager.cpp` (and the REX copy) before relying on the callback
count in a hot path.

Why this example is at the action layer rather than inside a trigger constructor:

- the trigger payload should describe what happened, not decide what to do;
- setting a counter re-enters the trigger system, so a hook that emits an event
  and immediately writes an event counter can cause a second event from inside
  the same call chain;
- the direct API is not a transaction. There is no rollback if a later handler
  throws or returns early.

For a simpler engine-side action, call an existing owning API rather than
poking a field:

```cpp
// Prefer this kind of call only when the state transition is genuinely native.
// The action must use the owning engine's API so its normal notifications run.
```

If you must replicate an engine-side state change, use the setter that already
has the save/invariant logic, not the raw member. A raw member write can leave
the UI, derived statistics, or script conditions disagreeing with each other.

## 4.3 Re-entrancy is normal, not an exception

There are two re-entrancy mechanisms:

1. **Script event dispatch.** `WORLD::notify_script_of_event` detects a re-entrant
   call while a script activation or a Lua/Squirrel handler is running. It clones
   the event and puts it on a pending queue. The outer call drains the queue in
   FIFO order after its dispatch completes. The consumer order is text DSL, then
   EOP-Lua, then Squirrel.
2. **Direct engine code inside a handler or hook.** If a handler calls a direct
   engine API that itself calls `process_triggers`, the engine can enter the
   trigger path before the outer handler returns. The script-dispatch gate
   serializes events caused by scripts, but it does not make arbitrary direct
   engine calls transactional.

Practical rules:

- Do not emit the same event recursively from a handler that runs on that event.
- Do not mutate the state that defines the event's condition and then immediately
  emit the same event again without a "changed" guard.
- Do not write event counters on every trigger invocation. Check old value/new
  value first, and keep the per-tick cost in mind.
- If a handler kills or replaces an event subject, later consumers re-verify
  the subject before running. Direct C++ code does not get that protection
  automatically. Null-check anything you fetched from an event.

One stable pattern is "emit, then act only if the state changed":

```cpp
if (m_settlement_tax == settlement_tax) {
    return;
}
m_settlement_tax = settlement_tax;
mechanics.recalculate();

const RESOURCE_ID flag("tutorial_high_tax_seen");
const bool first_time = event_manager.event_counter_get(flag) == 0;

EVENT_TRIGGER::process_triggers(ET_SETTLEMENT_TAX_CHANGED(*this));
if (first_time && m_settlement_tax > TAX_LEVEL_NORMAL) {
    event_manager.event_counter_set(flag, 1);
}
```

This emits the notification after the state is valid and only performs the
direct action once. It still accepts that a script handler may already have
performed the same action; choose one layer and stick to it.

## 4.4 Context safety

The base class gives the event its subject:

- `FACTION_EVENT_TRIGGER` holds a faction reference.
- `SETTLEMENT_EVENT_TRIGGER` holds a settlement reference.
- Character base classes hold a character record.
- Derived events can add more context by storing references and overriding the
  matching virtual accessors.

The reference is not ownership. A trigger object is valid for the synchronous
notification. If you keep a pointer to the character, settlement, or unit after
the call, it can survive a turn boundary, a load, or a script that kills the
subject. Store handles or IDs if you need state across calls; do not store
`EVENT_TRIGGER` pointers.

Before using an optional subject:

```cpp
const SETTLEMENT* s = et.settlement();
if (s == null) {
    return;
}
```

The same rule applies to a new condition or an action helper. The condition
layer's `CONDITION_EVAL_ASSERT_MSG` pattern logs and returns false; C++ code that
ignores the null case can corrupt memory.

The script layer is safer in this respect: `EventPayload` is a snapshot of
plain values and handles, not a live `EVENT_TRIGGER&`. A handler that keeps the
payload does not keep a dangling trigger reference, but its handles can still
become stale. The object accessors re-verify handles; the null checks are still
your responsibility.

## 4.5 Trigger class and ownership details

The trigger class normally stores references, not owned objects:

```cpp
class ET_SETTLEMENT_TAX_CHANGED : public SETTLEMENT_EVENT_TRIGGER {
public:
    ET_SETTLEMENT_TAX_CHANGED(SETTLEMENT& s)
        : SETTLEMENT_EVENT_TRIGGER(s) {}

private:
    DECLARE_TRIGGER_DATA
};
```

`EVENT_TRIGGER::clone()` is provided by `DEFINE_TRIGGER_DATA` in terms of the
class copy constructor. For reference members, that copies the reference
binding, not the referenced object. Do not add an owning raw pointer or a
reference to a temporary object to a trigger class without understanding the
clone path. Existing events use references to persistent campaign objects for
this reason.

If you add data that is meant to outlive the synchronous call, use an engine
handle, an event counter, or existing game state. A static C++ variable is not
save state and is shared by every campaign in the process. Static mutable state
is the wrong place for "this faction has already seen X".

## 4.6 Includes, unity builds, and compile pitfalls

Unity builds concatenate many `.cpp` files into one translation unit. That gives
you two opposite failure modes:

- **Borrowed context:** a new file compiles because an earlier file in the bundle
  included something. The grouping changes and it breaks. Include what you use.
- **Name collisions:** two files each define the same helper or file-scope
  symbol. The bundle fails even though the files look independent. Follow the
  upstream rules:
  - no anonymous namespaces; use a named `detail` namespace;
  - no file-scope `using namespace`;
  - file-scope objects with external linkage use `OZ_UNITY_UNIQUE`;
  - `#undef` file-local macros at the end of the file.

For trigger work:

- Include the event header in the `.cpp` that constructs it. For the settlement
  tax event, `settlement.cpp` already includes `settlement_triggers.h` in both
  ports, but confirm this before editing.
- Include `"event_manager.h"` if you use event-counter APIs.
- Keep `#include` additions out of widely included headers where possible.
  `src/game/faction.h` is included by hundreds of files; a new heavy include
  there costs a large rebuild even for an unrelated change.
- Do not add a new `.cpp` to `src/game` without adding its `ClCompile` entry to
  both project files that need it. Prefer editing an existing trigger `.cpp`.
- Do not put `DEFINE_TRIGGER_DATA` in a header. It defines static members and a
  constructor object; a header will create duplicate definitions or multiple
  registrations.
- If you introduce a new event-table row, update both the row and
  `kTokenCount`. If you introduce a new accessor, update the base interface,
  both ports' classes, `EventPayload`, and the generated masks; this is a much
  larger change than a normal event.

`docs/HOW_COMPILE.md` has the full unity-build contract; the rules above are the
ones that most often bite event work.

## 4.7 Determinism and multiplayer

Narrative campaign events can usually run on every faction's turn. If a mod is
intended for multiplayer or replay compatibility, direct actions must be
deterministic:

- do not use wall-clock time, unseeded randomness, or the filesystem as an input
  to an action that changes game state;
- remember that trait/advice triggers are skipped in multiplayer battles and
  battle replays because they consume random numbers;
- do not put "fire once per client" side effects in C++ where each client can
  observe the event at slightly different times;
- prefer event counters / monitor guards that are saved with the campaign, and
  test a save/load and a turn-boundary case.

The script layer reports some nondeterministic calls in `system.log` (for
example, `math.randomseed` or wall-clock use). If you see those warnings in a
campaign that you expect to stay reproducible, fix the script, not the warning
filter.

## 4.8 A safe action recipe

When you need an engine-side action, use this order:

1. **Can a monitor do it?** If yes, do that. It is data, saveable, and easier for
   other mods to inspect and override.
2. **Can an existing setter/API do it?** Use the owning object's API so derived
   statistics, UI, and secondary notifications remain consistent.
3. **Does the action require context the event does not carry?** Add the
   smallest context to the event class or hook it at the point where the context
   exists. Do not fetch unrelated global state and assume it is the event's
   subject.
4. **Is the action idempotent?** Guard repeated sets and avoid re-entrant
   emission.
5. **Is it saved?** If the action changes persistent state, make sure the state
   has a save path. Event counters and engine fields do; static C++ members do
   not.

## 4.9 Checklist

- [ ] The event itself is only a notification.
- [ ] The action is in a monitor, trait effect, or a deliberate owning API call.
- [ ] I distinguished script counters from event counters.
- [ ] I guarded counter writes and checked whether `EventCounter` fired.
- [ ] I null-check event subjects before dereferencing.
- [ ] I do not store `EVENT_TRIGGER` pointers or references beyond the call.
- [ ] I used persistent engine/scripted state, not a static mutable variable.
- [ ] My includes are self-contained under unity builds.
- [ ] I considered re-entrancy, save/load, and multiplayer determinism.

Next: [campaign scripts and event testing](05-campaign-scripts-and-event-testing.md).
