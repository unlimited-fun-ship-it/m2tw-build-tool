# 6. Scripting plugins: Squirrel, Lua/EOP, and events

The engine has two script consumers in both ports:

1. **EOP-compatible Lua**, exposed through the `M2TWEOP` namespace and
   `on<Event>` global functions.
2. **House Squirrel**, exposed through `events.on("<Event>", handler)` and
   the generated `docs/scripting/generated/<port>/squirrel/` reference.

Both receive native trigger events after the text campaign-script layer. Both
also receive hand-placed lifecycle hooks (for example `campaignMapLoaded`).
This tutorial covers loading, event registration, and the EOP compatibility
bridge.

## 6.1 What loads, and in what order

### Squirrel plugins

A Squirrel plugin declares itself in:

```text
<scope>/script/manifest.nut
```

The manifest is a Squirrel chunk that must **return a table literal**:

```nut
return {
    name = "my_mod_plugins"
    entry = "main"
    apiVersion = 1
}
```

- `name` is required and non-empty.
- `entry` is required. It is resolved relative to the manifest's directory.
- `apiVersion` is optional and defaults to 1 in this snapshot. A manifest that
  asks for a higher API version is loaded with a warning, not refused.

The loader looks in every overlay scope, base game first and then the mod. Each
plugin's entry is **pinned to its own scope**. A mod entry called `main`
therefore loads alongside the base `main`, rather than replacing it.

Other script files resolve through the overlay, highest-priority scope first.
That gives you two ways to ship content:

| Goal | Ship |
|---|---|
| Replace one base script/UI file | The file at the same relative path; no manifest is required |
| Add logic or listeners | A `script/manifest.nut` and its entry |

One thing to watch: publishing to the root table (`::name <- value`) is
last-writer-wins across plugins. Two mods claiming `::console` do not merge.

### EOP-Lua plugins

Lua uses the older EOP layout, not the Squirrel manifest. The loader looks for one
of these entries, in overlay priority order:

```text
eopdata/eopscripts/luapluginscript.lua          # current layout
youneuoy_data/plugins/lua/luapluginscript.lua   # historical layout
```

This is **one Lua plugin** per active game, resolved through the overlay; it is
not a directory of independently loaded Lua plugins. Modern layout wins when both
are present. `require()` resolves through the engine's script loader and the
mod's EOP script roots. Do not add a Squirrel-style manifest for Lua.

### Data-only script override

For a shared base UI file, simply place the replacement at the same path under
your mod's `script/` tree. The base game's `data_shared/script/ui/*.nut` files
are resolved through the overlay. This applies to both ports.

## 6.2 Registering for events in Squirrel

The house API registers an event by its **engine token without the `on` prefix**:

```nut
::events.on("SettlementTaxChanged", function(e) {
    if (e.settlement != null) {
        println("tax changed: " + e.settlement.displayName)
    }
})
```

Properties:

- Handlers for a token are multi-handler and run in registration order.
- A handler that throws is logged; it does not stop the other handlers.
- Registering an unknown name throws immediately. This is intentional: a typo
  should be loud, not a handler that waits forever.
- A trigger event passes one payload object. Missing fields read as null.
- Lifecycle hooks are registered in the same table with their own lower-camel
  names, for example:
  ```nut
  ::events.on("campaignMapLoaded", function() {
      // world scripts are active
  })
  ```

House payload fields are camelCase. Examples from `EventPayload.h`:
`faction`, `settlement`, `regionId`, `characterRecord`, `targetFaction`,
`unit`, `eventName`. Field names that do not exist for that token read null.

The base game's `data_shared/script/main.nut` uses this API to load modules under
`script/modules/` on the first campaign-map or battle frame. That is a useful
pattern for a small self-contained mod module:

```nut
::events.on("campaignMapLoaded", function() {
    // one-time setup, with campaign state available
})
```

### A complete Squirrel test plugin

Put this in a test tree or mod:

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

::events.on("campaignMapLoaded", function() {
    if (tested) return
    tested = true

    local campaign = ::game.campaign()
    if (!campaign.isOpen) return

    local i = 0
    while (i < campaign.settlementCount) {
        local s = campaign.settlement(i)
        i += 1
        if (s == null || s.isCastle) continue

        // M2EX castles normalize all tax writes to normal; skip them.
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

This is a test fixture, not production code. It uses the settlement API to cause
the state change and then observes the engine event. The event caused by the
write is queued by the activation gate and delivered after the current handler
returns. That is why the `SettlementTaxChanged` handler can be registered in the
same plugin and still receive it.

## 6.3 Registering for events in EOP-Lua

EOP-Lua uses one global function per event. The event token is prefixed with
`on`:

```lua
function onCampaignMapLoaded(eventData)
    -- one-time setup
end

function onSettlementTaxChanged(eventData)
    if M2TWEOP.condition("SettlementTaxLevel > tax_normal", eventData) then
        print("tax changed to a high level")
    end
end
```

Two details are easy to miss:

1. **The first parameter must be named `eventData`** to receive the current
   object-style payload. The host uses that name to choose the modern calling
   convention. A first parameter with any other name selects the pre-3.0.0
   positional argument convention.
2. Unknown global functions are not "registered" anywhere. A typo in the function
   name simply means it is never called. Check the per-port generated globals
   reference or the engine log if a handler does not run.

The EOP skin protects handlers: an error is logged with its traceback and does
not take down the whole game. That is useful for development, but a silent
missing handler is still a bug.

### EOP event names and shapes

Most event handlers are `on<Token>` and receive an event table when the first
parameter is named `eventData`. EOP has a few historical misspellings and one
name repaired from the engine's doubled `BattleBattle...` typo. The M2EX
generated export header's alias table documents the compatibility names; use
`docs/scripting/generated/<port>/lua/_globals.md` as the authoritative list.

EOP payload field names are not identical to house Squirrel names. For example:

- EOP uses `regionID` where house Squirrel uses `regionId`.
- EOP uses `character` for the character **record** and `stratCharacter` for
  the map character; house Squirrel uses `character` for the map character and
  `characterRecord` for the record.

Do not blindly copy a payload field between a `.lua` and a `.nut` handler. Use
the matching generated reference.

## 6.4 The EOP compatibility APIs you will actually use

The names below are present in the generated M2EX **and** REX references in the
inspected tree. Availability of one function does not make an entire M2-only
system available; the generated reference is per-port.

### `M2TWEOP.condition(condition, eventData)`

```lua
local ok = M2TWEOP.condition("SettlementTaxLevel > tax_normal", eventData)
```

It evaluates one campaign-script condition line against the trigger currently in
scope. The second argument is accepted and ignored; the payload is a snapshot,
not the live trigger. The implementation uses the current engine scope, which
inside a handler is the trigger that fired that handler.

Limits:

- one condition line, not a block;
- no leading `and` or `Condition` keyword;
- parse failure and a false result both return false, so check the log if your
  condition text is experimental;
- outside a handler there is no live trigger, so only global `I_...` conditions
  can be trusted.

### `M2TWEOP.callConsole(command, args)`

This runs a **developer-console** verb (the verbs the console `?` listing
shows), not a campaign-script command. Example:

```lua
M2TWEOP.callConsole("add_money", "1000")
```

The return is a string. A long-standing EOP quirk is that the success case for
many verbs returns the literal string `"error"` because no message was written.
Do not treat the return value as a boolean success indicator without checking the
verb.

### `M2TWEOP.scriptCommand(command, args)`

This runs one **campaign-script** command through the engine's own parser and
token table:

```lua
M2TWEOP.scriptCommand("set_event_counter", "tutorial_flag 1")
```

It returns a bool. Scope-opening commands (`if`, `while`, `monitor_event`, and
similar) fail because the matching terminator is not on the line. Use
`M2TWEOP.condition` for conditions and campaign scripts for multi-line control
flow.

### Event counters

```lua
M2TWEOP.setScriptCounter("tutorial_flag", 1)
local value = M2TWEOP.getScriptCounter("tutorial_flag") -- 0 if absent
```

These access the `EVENT_MANAGER` table, the same counters that
`set_event_counter` writes and `I_EventCounter` tests. `setScriptCounter` writes
through `event_manager.event_counter_set`, so a real value change fires the
`EventCounter` event. This is the practical bridge from a plugin handler to a
text campaign monitor.

## 6.5 Testing scripts without repacking a mod

### `--script.extra_dir` / `-script_extra_dir`

This mounts a loose script tree ahead of the overlay. It is ideal for a
throwaway `.nut`/`.lua` test tree because you do not have to edit a mod.

M2EX:

```text
--script.extra_dir <test-tree>
```

REX:

```text
-script_extra_dir:<test-tree>
```

The tree has the normal layout:

```text
<test-tree>/script/manifest.nut
<test-tree>/script/main.nut
```

The extra tree loads **last** for Squirrel plugins, so it can shadow/override base
files. Files resolve through it before the VFS. This is a testing aid, not a
replacement for a mod-local script tree in a released mod.

### `--script.run` / `-script_run`

These execute one loose `.lua` or `.nut` file after the databases are open. The
extension selects the VM.

M2EX:

```text
--script.run=<file>
```

REX:

```text
-script_run:<file>
```

The path is a loose OS path, not a VFS/overlay path. This is useful for a quick
startup check, not for loading a whole plugin with its `require` graph.

### Other diagnostics

| Switch / command | Use |
|---|---|
| M2EX `--script.selftest`, REX `-script_selftest` | Run scripting self-tests after databases open, then exit; details in `system.log.txt` |
| M2EX `--script.disable`, REX `-script_disable` | Do not start the scripting runtime; clean baseline for separating engine from script bugs |
| Console `script_selftest events` | Run the event/table self-test suite in a running game |
| Console `script_status` | Show which VMs are up and what they loaded |
| Console `script_run <file>` | Run a loose script in the live VM |
| Console `script_reload` | Rebuild the script VMs from disk; a failing new entry leaves the running scripts untouched |

The generated API reference is built from the same registration code as the
runtime. For a port, regenerate/check it with:

```text
M2EX.exe --generate-script-docs   <repo>/docs/scripting/generated
REX.exe  -generate-script-docs:<repo>/docs/scripting/generated

M2EX.exe --check-script-docs   <repo>/docs/scripting/generated
REX.exe  -check-script-docs:<repo>/docs/scripting/generated
```

Run from that port's game data directory. The check compares the generated
`m2` or `rtw` subtree byte for byte and exits non-zero on drift. See
`docs/scripting/README.md` and `docs/scripting/generated/README.md`.

## 6.6 Native events versus lifecycle hooks

There are two families in the same event table:

- **Trigger events** are generated from the engine's trigger tokens (for example
  `SettlementTaxChanged`, `FactionTurnStart`, `UnitTrained`). They pass a
  payload object with fields determined by the event class.
- **Lifecycle hooks** are hand-placed calls such as `campaignMapLoaded`,
  `battleTick`, `characterDied`, `factionDied`, `gameInit`, and the
  `onCreateSaveFile`-style callback chain. They have their own argument lists,
  not a standard payload object.

When a new native event is added, it belongs to the first family. It needs a
trigger class, hook site, and export-table row; see
[tutorial 2](02-adding-a-native-event.md). Do not invent an `EopHooks` lifecycle
hook for ordinary game facts that fit the trigger model. Lifecycle hooks are for
places where the engine has no trigger token and a return/override chain or
special argument is needed.

## 6.7 Port differences to check before shipping

Both ports expose EOP-style names, but the generated surfaces are not identical:

- trigger token sets differ, so `events.on` / `onX` listeners do not port blindly;
- event payload accessors differ (for example `religion` is M2-only);
- some types and modules exist only in M2EX; the documented examples include
  `animations`, `campaignVoice`, and `unitAudio`;
- Squirrel's house API has M2-only type details and fields that are unavailable or
  read as null/refuse writes in REX.

Use `docs/scripting/generated/m2/` and `docs/scripting/generated/rtw/` as
different API references, not one reference with a note. `M2TWEOP` being present
on both sides is compatibility surface, not proof that every backing system is
present.

## 6.8 Common plugin failures

| Symptom | Check |
|---|---|
| Manifest not found | Path must be `script/manifest.nut`; the entry is relative to that directory |
| Mod plugin does not run | Manifest invalid (`name`/`entry` missing), script VM disabled, or the mod root is not the one the engine mounted |
| Base and mod both run `main` but one is missing | Entry is scope-pinned; a mod entry does not replace the base entry |
| Squirrel handler never runs | Unknown event name should throw at registration; check the log; event must be in the export table |
| Lua handler never runs | Function name typo, or the first parameter must be exactly `eventData` for the object convention |
| `events.on` throws "unknown event" | The trigger token is wrong or the new event's table row was not added/compiled |
| A supplied file does not win | Overlay priority or a pack is supplying a higher scope; inspect the script runtime/loader log |
| `script.run` fails | It uses a loose OS path and requires `.lua` or `.nut`; it is not VFS-relative |
| EOP `M2TWEOP.condition` always false | Missing trigger context, a malformed single line, or you are outside a dispatch |
| New event works in text but not Lua | Export table row missing, mask mismatch, or handler named with `on` in a Squirrel `events.on` call |

## 6.9 Checklist

- [ ] I know whether this is a Squirrel manifest plugin, an EOP-Lua entry, or a
      plain file override.
- [ ] A Squirrel manifest returns a table with `name`, `entry`, and a sensible
      `apiVersion`.
- [ ] Lua's first handler parameter is named `eventData` when using the modern
      payload API.
- [ ] Squirrel handlers use `events.on("<Token>", ...)`, without the `on` prefix.
- [ ] I used the per-port generated reference for payload field names.
- [ ] The event is in the correct port's export table before testing plugin
      delivery.
- [ ] I tested with `--script.extra_dir` or a throwaway mod, not by polluting the
      installed base data.
- [ ] Any Lua `callConsole` use targets a dev-console verb; campaign commands use
      `scriptCommand`.
- [ ] The generated scripting reference check is clean if the API surface changed.

Next: [REX vs M2EX: porting and shared features](07-rex-vs-m2ex-porting.md).
