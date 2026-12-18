# 11. Using the Modding tab and the generated mod files

This tutorial is the tool-assisted path through the same material covered in
tutorials 2–6. The Modding tab can either generate engine C++ for a vetted
native hook or generate campaign-script/plugin files for events that do not
need a new native event token.

For terminal and AI-agent use, the `m2tw-modding` command exposes the same hook/action catalogs, validation, rendering, branch insertion, and mod deployment without PyQt. In the build-tool repository the guide is `docs/modding-cli.md`.

## 11.1 Pick the port and the event shape

Open the **Modding (beta)** tab and choose the port first (REX or M2EX). The
vocabulary is per port. Choose either:

- **Brand-new native event** — pick one of the four trigger-source modes.
- **Derived from an existing engine event** — choose a base engine event and
  let the generated campaign/plugin code react to it.

Use the browser on the left to inspect the exact engine event and condition
names. The browser is generated metadata; the technical token in each row is
what the engine actually sees.

## 11.2 Native-hook events (requires a rebuild)

Choose **Generated native hook (advanced)** and a reviewed hook template. The
catalog now covers 24 sites, including:

- faction / character / settlement turn start and end;
- campaign start, campaign reload, and global new-turn start;
- building completed, queued, destroyed, ownership changed, and settlement
  turn end;
- character marriage, birth, coming of age, leader change;
- admiral and agent creation;
- faction destruction, war declaration, alliance declaration;
- battle conflict start.

Each template is tied to a single unique source line in both ports. **Insert
into branch…** patches both the REX and M2EX trigger class files, the hook
source, and both event-export tables in one commit. The generated event class
inherits the hook context, so the hook can use conditions that require the
same context.

The hook conditions are evaluated through the engine condition parser. The
tool prepends the parser's leading `and` token; do not remove it from generated
code.

Check the context warnings under **Conditions** before inserting. A condition
such as `FactionIsLocal` needs a faction event. If a condition's requirement
is not carried by the chosen hook, the tool warns you; the generated event may
compile but evaluate false or hit an event-data assertion at runtime.

## 11.3 Actions

The DO action list includes:

- set/increment event counters;
- set/increment script counters;
- add/remove money on the event faction;
- give/remove a trait or ancillary on the event character;
- give a settlement to a faction;
- destroy a building chain in the event settlement;
- run a whitelisted immediate campaign-script command.

Context-incompatible actions are rejected for native-hook insertion. C++ branch
insertion supports all of these action blocks. Campaign-script and plugin
outputs currently support the counter actions and whitelisted command actions;
the direct money/trait/ancillary actions are C++ only.

## 11.4 Campaign-script and plugin outputs for non-hook modes

For **Script-fired**, **State-evaluated**, **Both**, and **Derived** modes the
engine does not need a new C++ event class. The tool uses an event-counter
carrier:

- A script-fired event is raised by `inc_event_counter <Name> 1`.
- A generated monitor on `EventCounter` with `EventCounterType <Name>` runs the
  actions.
- State-evaluated events use a driver event (`NewTurnStart`,
  `FactionTurnStart`, `SettlementTurnStart`, or `CharacterTurnStart`) and
  conditions; the automatic path has an optional saved once guard.
- A derived event reacts to the selected base event and emits the same carrier.

The Edit → **Mod output** block can generate:

- a **Campaign script monitor** — writes a per-event include file under the
  campaign's `m2tw_build_manager/` folder and adds one managed `include_script`
  block to `campaign_script.txt`;
- a **Squirrel plugin** — writes a generated module under
  `script/m2tw_build_manager/` and adds a managed `require` line to the mod's
  Squirrel entry;
- a **Lua plugin (EOP)** — writes a generated module under
  `eopdata/eopscripts/m2tw_build_manager/` and adds a managed `require` line to
  the EOP entry.

Existing files are backed up under `.m2tw-build-manager/backups/` before they
are changed. The campaign output requires an existing campaign script. The
Squirrel output can create a minimal manifest/main pair when the mod has none;
an existing manifest's entry is parsed and extended rather than overwritten.

## 11.5 What not to assume

- A campaign-script or plugin output is **not** a new native engine event token.
  It is an event-counter carrier consumed by a monitor/plugin. Campaign scripts
  can monitor it with `EventCounter` and `EventCounterType <Name>`.
- The campaign `CONDITION_SET` parser only joins separate condition rows with
  AND. The Modding tab refuses OR-mode conditions for campaign-script output.
- Plugin condition evaluation does not have the live event trigger during
  dispatch, so plugin output is limited to context-free conditions. Use
  campaign output for conditions that need faction, settlement, or character
  context.
- Lua has one global handler per event token. If the mod already defines the
  same `on<Event>` handler, adding a generated require can replace it. Inspect
  the mod's existing plugin entry before enabling the generated Lua module.
- Event-dependent C++ actions can recurse if they change the same event
  counter or trigger that caused them; test with a guard counter.

## 11.6 Recommended workflow

1. Prototype on a branch, not on the build you play.
2. Test the exact event with a campaign-script monitor and a unique log line
   (see tutorial 5).
3. For a native-hook event, build and install the branch, then run a campaign
   where the hook fires.
4. For a non-hook event, deploy the campaign include (or plugin) to a test mod
   and run a campaign; check the system log and the event counter.
5. Keep the generic once guard and an explicit event counter name when testing
   repeated turns. Remove temporary `script_log`/`log` lines before shipping.
