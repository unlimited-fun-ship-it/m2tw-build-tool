"""Reviewed native-hook templates for generated events.

One record is the single source of truth for the Modding tab's template
dropdown, its C++ preview, and the source patcher.  Keep the existing keys and
order stable so old drafts and tests remain valid.

Each record describes a real engine trigger call site:
  label            user-facing name
  context          Faction / Character / Settlement (event exports)
  description      human explanation
  header           event class header relative to the port source directory
  cpp              trigger registration/definition file
  hook             file containing the anchor line
  anchor           exact existing process_triggers(...) line to follow
  event_arg        arguments used to construct the generated event
  base             trigger base class whose context accessors the event carries
  ctor_arg/decl    constructor parameter spelling for declaration
  ctor_init        base initializer
  exports          human-readable exports string (documentation)
  fire_expression  argument expression for the generated preview call
"""

HOOK_TEMPLATES: dict[str, dict[str, str]] = {
    "faction_turn_start": {
        "label": "Faction turn start",
        "context": "Faction",
        "description": (
            "Injects just after the existing FactionTurnStart trigger call in "
            "src/game/faction.cpp."
        ),
        "header": "campaign_triggers.h",
        "cpp": "campaign_triggers.cpp",
        "hook": "faction.cpp",
        "anchor": "EVENT_TRIGGER::process_triggers(ET_FACTION_TURN_START(*this));",
        "event_arg": "*this",
        "base": "FACTION_EVENT_TRIGGER",
        "ctor_arg": "FACTION& faction",
        "ctor_decl": "FACTION&",
        "ctor_init": "FACTION_EVENT_TRIGGER(faction)",
        "exports": "faction",
        "fire_expression": "*this",
    },
    "character_turn_start": {
        "label": "Character turn start",
        "context": "Character",
        "description": (
            "Injects just after a character's CharacterTurnStart trigger call in "
            "src/game/character.cpp."
        ),
        "header": "character_triggers.h",
        "cpp": "character_triggers.cpp",
        "hook": "character.cpp",
        "anchor": (
            "EVENT_TRIGGER::process_triggers("
            "ET_CHARACTER_TURN_START(m_char_record, is_in_settlement()));"
        ),
        "event_arg": "m_char_record",
        "base": "NC_CHARACTER_RECORD_EVENT_TRIGGER",
        "ctor_arg": "CHARACTER_RECORD& character_record",
        "ctor_decl": "CHARACTER_RECORD&",
        "ctor_init": "NC_CHARACTER_RECORD_EVENT_TRIGGER(character_record)",
        "exports": "character_record, faction, region_id",
        "fire_expression": "m_char_record",
    },
    "settlement_turn_start": {
        "label": "Settlement turn start",
        "context": "Settlement",
        "description": (
            "Injects just after the existing SettlementTurnStart trigger call in "
            "src/game/settlement.cpp."
        ),
        "header": "settlement_triggers.h",
        "cpp": "settlement_triggers.cpp",
        "hook": "settlement.cpp",
        "anchor": "EVENT_TRIGGER::process_triggers(ET_SETTLEMENT_TURN_START(*this));",
        "event_arg": "*this",
        "base": "SETTLEMENT_EVENT_TRIGGER",
        "ctor_arg": "const SETTLEMENT& settlement",
        "ctor_decl": "const SETTLEMENT&",
        "ctor_init": "SETTLEMENT_EVENT_TRIGGER(settlement)",
        "exports": "settlement, faction",
        "fire_expression": "*this",
    },
    "building_completed": {
        "label": "Building completed",
        "context": "Settlement",
        "description": (
            "Injects just after BuildingCompleted fires in "
            "src/game/settlement_construction.cpp."
        ),
        "header": "settlement_triggers.h",
        "cpp": "settlement_triggers.cpp",
        "hook": "settlement_construction.cpp",
        "anchor": (
            "EVENT_TRIGGER::process_triggers("
            "ET_BUILDING_COMPLETED(settlement, *m_faction, construction_item));"
        ),
        "event_arg": "settlement",
        "base": "SETTLEMENT_EVENT_TRIGGER",
        "ctor_arg": "const SETTLEMENT& settlement",
        "ctor_decl": "const SETTLEMENT&",
        "ctor_init": "SETTLEMENT_EVENT_TRIGGER(settlement)",
        "exports": "settlement, faction",
        "fire_expression": "settlement",
    },
    "settlement_owner_changed": {
        "label": "Settlement owner changed",
        "context": "Settlement",
        "description": (
            "Injects after the ownership change in SETTLEMENT::"
            "change_residence_controlling_faction in settlement.cpp. Covers "
            "captures, gifts and revolts."
        ),
        "header": "settlement_triggers.h",
        "cpp": "settlement_triggers.cpp",
        "hook": "settlement.cpp",
        "anchor": "m_races_held_message_sent = false;",
        "event_arg": "*this",
        "base": "SETTLEMENT_EVENT_TRIGGER",
        "ctor_arg": "const SETTLEMENT& settlement",
        "ctor_decl": "const SETTLEMENT&",
        "ctor_init": "SETTLEMENT_EVENT_TRIGGER(settlement)",
        "exports": "settlement, faction, region_id",
        "fire_expression": "*this",
    },
    "faction_destroyed": {
        "label": "Faction destroyed",
        "context": "Faction",
        "description": (
            "Injects at the final non-shadow faction death path in "
            "FACTION::grant_deathwish in faction.cpp."
        ),
        "header": "campaign_triggers.h",
        "cpp": "campaign_triggers.cpp",
        "hook": "faction.cpp",
        "anchor": (
            "give_armies_to_another_faction("
            "FACTION_DB::slave_faction_type_get(), true);"
        ),
        "event_arg": "*this",
        "base": "FACTION_EVENT_TRIGGER",
        "ctor_arg": "FACTION& faction",
        "ctor_decl": "FACTION&",
        "ctor_init": "FACTION_EVENT_TRIGGER(faction)",
        "exports": "faction",
        "fire_expression": "*this",
    },
    "building_queued": {
        "label": "Building added to queue",
        "context": "Settlement",
        "description": (
            "Injects when a building is added to a settlement construction "
            "queue in settlement_construction.cpp."
        ),
        "header": "settlement_triggers.h",
        "cpp": "settlement_triggers.cpp",
        "hook": "settlement_construction.cpp",
        "anchor": "m_building_queue.add(selected_item);",
        "event_arg": "m_settlement",
        "base": "SETTLEMENT_EVENT_TRIGGER",
        "ctor_arg": "const SETTLEMENT& settlement",
        "ctor_decl": "const SETTLEMENT&",
        "ctor_init": "SETTLEMENT_EVENT_TRIGGER(settlement)",
        "exports": "settlement, faction",
        "fire_expression": "m_settlement",
    },
    "unit_queued": {
        "label": "Unit added to recruitment queue",
        "context": "Settlement",
        "description": (
            "Injects when a unit is added to a settlement recruitment queue "
            "in settlement_construction.cpp."
        ),
        "header": "settlement_triggers.h",
        "cpp": "settlement_triggers.cpp",
        "hook": "settlement_construction.cpp",
        "anchor": "m_recruitment_queue.add(selected_item);",
        "event_arg": "m_settlement",
        "base": "SETTLEMENT_EVENT_TRIGGER",
        "ctor_arg": "const SETTLEMENT& settlement",
        "ctor_decl": "const SETTLEMENT&",
        "ctor_init": "SETTLEMENT_EVENT_TRIGGER(settlement)",
        "exports": "settlement, faction",
        "fire_expression": "m_settlement",
    },
    "building_destroyed_voluntary": {
        "label": "Building destroyed (voluntary)",
        "context": "Settlement",
        "description": (
            "Injects after a voluntarily destroyed building fires "
            "BuildingDestroyed in settlement.cpp."
        ),
        "header": "settlement_triggers.h",
        "cpp": "settlement_triggers.cpp",
        "hook": "settlement.cpp",
        "anchor": (
            "EVENT_TRIGGER::process_triggers(ET_BUILDING_DESTROYED("
            "*this, *building.building_description_get().level_id_get("
            "building.level_get())));"
        ),
        "event_arg": "*this",
        "base": "SETTLEMENT_EVENT_TRIGGER",
        "ctor_arg": "const SETTLEMENT& settlement",
        "ctor_decl": "const SETTLEMENT&",
        "ctor_init": "SETTLEMENT_EVENT_TRIGGER(settlement)",
        "exports": "settlement, faction",
        "fire_expression": "*this",
    },
    "character_married": {
        "label": "Character married",
        "context": "Character",
        "description": (
            "Injects after the marriage trigger in faction_event.cpp."
        ),
        "header": "character_triggers.h",
        "cpp": "character_triggers.cpp",
        "hook": "faction_event.cpp",
        "anchor": (
            "EVENT_TRIGGER::process_triggers(ET_MARRIAGE(character_in_action));"
        ),
        "event_arg": "character_in_action",
        "base": "NC_CHARACTER_RECORD_EVENT_TRIGGER",
        "ctor_arg": "CHARACTER_RECORD& character_record",
        "ctor_decl": "CHARACTER_RECORD&",
        "ctor_init": "NC_CHARACTER_RECORD_EVENT_TRIGGER(character_record)",
        "exports": "character_record, faction, region_id",
        "fire_expression": "character_in_action",
    },
    "character_born": {
        "label": "Character born",
        "context": "Character",
        "description": (
            "Injects after the birth trigger in faction_event.cpp."
        ),
        "header": "character_triggers.h",
        "cpp": "character_triggers.cpp",
        "hook": "faction_event.cpp",
        "anchor": "EVENT_TRIGGER::process_triggers(ET_BIRTH(character_record));",
        "event_arg": "character_record",
        "base": "NC_CHARACTER_RECORD_EVENT_TRIGGER",
        "ctor_arg": "CHARACTER_RECORD& character_record",
        "ctor_decl": "CHARACTER_RECORD&",
        "ctor_init": "NC_CHARACTER_RECORD_EVENT_TRIGGER(character_record)",
        "exports": "character_record, faction, region_id",
        "fire_expression": "character_record",
    },
    "character_coming_of_age": {
        "label": "Character comes of age",
        "context": "Character",
        "description": (
            "Injects after the ComingOfAge trigger in faction_event.cpp."
        ),
        "header": "character_triggers.h",
        "cpp": "character_triggers.cpp",
        "hook": "faction_event.cpp",
        "anchor": (
            "EVENT_TRIGGER::process_triggers(ET_COMING_OF_AGE(character_record));"
        ),
        "event_arg": "character_record",
        "base": "NC_CHARACTER_RECORD_EVENT_TRIGGER",
        "ctor_arg": "CHARACTER_RECORD& character_record",
        "ctor_decl": "CHARACTER_RECORD&",
        "ctor_init": "NC_CHARACTER_RECORD_EVENT_TRIGGER(character_record)",
        "exports": "character_record, faction, region_id",
        "fire_expression": "character_record",
    },
    "new_admiral_created": {
        "label": "New admiral created",
        "context": "Character",
        "description": (
            "Injects after NewAdmiralCreated fires in "
            "settlement_construction.cpp."
        ),
        "header": "character_triggers.h",
        "cpp": "character_triggers.cpp",
        "hook": "settlement_construction.cpp",
        "anchor": (
            "EVENT_TRIGGER::process_triggers(ET_NEW_ADMIRAL_CREATED("
            "settlement, *new_admiral));"
        ),
        "event_arg": "new_admiral->character_record_get()",
        "base": "NC_CHARACTER_RECORD_EVENT_TRIGGER",
        "ctor_arg": "CHARACTER_RECORD& character_record",
        "ctor_decl": "CHARACTER_RECORD&",
        "ctor_init": "NC_CHARACTER_RECORD_EVENT_TRIGGER(character_record)",
        "exports": "character_record, faction, region_id",
        "fire_expression": "new_admiral->character_record_get()",
    },
    "agent_created": {
        "label": "Agent created",
        "context": "Character",
        "description": (
            "Injects after AgentCreated fires in settlement_construction.cpp."
        ),
        "header": "character_triggers.h",
        "cpp": "character_triggers.cpp",
        "hook": "settlement_construction.cpp",
        "anchor": (
            "EVENT_TRIGGER::process_triggers(ET_AGENT_CREATED("
            "character->character_record_get(), "
            "character->character_type_get(), settlement));"
        ),
        "event_arg": "character->character_record_get()",
        "base": "NC_CHARACTER_RECORD_EVENT_TRIGGER",
        "ctor_arg": "CHARACTER_RECORD& character_record",
        "ctor_decl": "CHARACTER_RECORD&",
        "ctor_init": "NC_CHARACTER_RECORD_EVENT_TRIGGER(character_record)",
        "exports": "character_record, faction, region_id",
        "fire_expression": "character->character_record_get()",
    },
    "campaign_started": {
        "label": "New campaign started",
        "context": "Global",
        "description": (
            "Injects after the first world update's first_time_call() in "
            "world.cpp."
        ),
        "header": "campaign_triggers.h",
        "cpp": "campaign_triggers.cpp",
        "hook": "world.cpp",
        "anchor": "first_time_call();",
        "event_arg": "",
        "base": "EVENT_TRIGGER",
        "ctor_arg": "",
        "ctor_decl": "",
        "ctor_init": "",
        "exports": "",
        "fire_expression": "",
    },
    "game_reloaded": {
        "label": "Campaign reloaded",
        "context": "Global",
        "description": (
            "Injects after the GameReloaded trigger in game_strat_handler.cpp."
        ),
        "header": "campaign_triggers.h",
        "cpp": "campaign_triggers.cpp",
        "hook": "game_strat_handler.cpp",
        "anchor": "EVENT_TRIGGER::process_triggers(ET_GAME_RELOADED());",
        "event_arg": "",
        "base": "EVENT_TRIGGER",
        "ctor_arg": "",
        "ctor_decl": "",
        "ctor_init": "",
        "exports": "",
        "fire_expression": "",
    },
    "new_turn_start": {
        "label": "New global turn start",
        "context": "Global",
        "description": (
            "Injects after the global NewTurnStart trigger in world.cpp."
        ),
        "header": "campaign_triggers.h",
        "cpp": "campaign_triggers.cpp",
        "hook": "world.cpp",
        "anchor": "EVENT_TRIGGER::process_triggers(ET_NEW_TURN_START());",
        "event_arg": "",
        "base": "EVENT_TRIGGER",
        "ctor_arg": "",
        "ctor_decl": "",
        "ctor_init": "",
        "exports": "",
        "fire_expression": "",
    },
    "faction_turn_end": {
        "label": "Faction turn end",
        "context": "Faction",
        "description": (
            "Injects after the FactionTurnEnd trigger in faction.cpp."
        ),
        "header": "campaign_triggers.h",
        "cpp": "campaign_triggers.cpp",
        "hook": "faction.cpp",
        "anchor": (
            "EVENT_TRIGGER::process_triggers(ET_FACTION_TURN_END(*this));"
        ),
        "event_arg": "*this",
        "base": "FACTION_EVENT_TRIGGER",
        "ctor_arg": "FACTION& faction",
        "ctor_decl": "FACTION&",
        "ctor_init": "FACTION_EVENT_TRIGGER(faction)",
        "exports": "faction",
        "fire_expression": "*this",
    },
    "settlement_turn_end": {
        "label": "Settlement turn end",
        "context": "Settlement",
        "description": (
            "Injects after the SettlementTurnEnd trigger in settlement.cpp."
        ),
        "header": "settlement_triggers.h",
        "cpp": "settlement_triggers.cpp",
        "hook": "settlement.cpp",
        "anchor": (
            "EVENT_TRIGGER::process_triggers(ET_SETTLEMENT_TURN_END(*this));"
        ),
        "event_arg": "*this",
        "base": "SETTLEMENT_EVENT_TRIGGER",
        "ctor_arg": "const SETTLEMENT& settlement",
        "ctor_decl": "const SETTLEMENT&",
        "ctor_init": "SETTLEMENT_EVENT_TRIGGER(settlement)",
        "exports": "settlement, faction, region_id",
        "fire_expression": "*this",
    },
    "character_turn_end": {
        "label": "Character turn end",
        "context": "Character",
        "description": (
            "Injects after the CharacterTurnEnd trigger in character.cpp."
        ),
        "header": "character_triggers.h",
        "cpp": "character_triggers.cpp",
        "hook": "character.cpp",
        "anchor": (
            "EVENT_TRIGGER::process_triggers("
            "ET_CHARACTER_TURN_END(m_char_record, s));"
        ),
        "event_arg": "m_char_record",
        "base": "NC_CHARACTER_RECORD_EVENT_TRIGGER",
        "ctor_arg": "CHARACTER_RECORD& character_record",
        "ctor_decl": "CHARACTER_RECORD&",
        "ctor_init": "NC_CHARACTER_RECORD_EVENT_TRIGGER(character_record)",
        "exports": "character_record, faction, region_id",
        "fire_expression": "m_char_record",
    },
    "faction_leader_changed": {
        "label": "New faction leader",
        "context": "Character",
        "description": (
            "Injects after the BecomesFactionLeader trigger in faction.cpp."
        ),
        "header": "campaign_triggers.h",
        "cpp": "campaign_triggers.cpp",
        "hook": "faction.cpp",
        "anchor": (
            "EVENT_TRIGGER::process_triggers("
            "ET_BECOMES_FACTION_LEADER(*m_leader));"
        ),
        "event_arg": "*m_leader",
        "base": "NC_CHARACTER_RECORD_EVENT_TRIGGER",
        "ctor_arg": "CHARACTER_RECORD& character_record",
        "ctor_decl": "CHARACTER_RECORD&",
        "ctor_init": "NC_CHARACTER_RECORD_EVENT_TRIGGER(character_record)",
        "exports": "character_record, faction, region_id",
        "fire_expression": "*m_leader",
    },
    "war_declared": {
        "label": "Faction war declared",
        "context": "Faction",
        "description": (
            "Injects after the FactionWarDeclared trigger in faction_diplomacy.cpp."
        ),
        "header": "campaign_triggers.h",
        "cpp": "campaign_triggers.cpp",
        "hook": "faction_diplomacy.cpp",
        "anchor": (
            "EVENT_TRIGGER::process_triggers("
            "ET_FACTION_WAR_DECLARED(*by, *on));"
        ),
        "event_arg": "*by",
        "base": "FACTION_EVENT_TRIGGER",
        "ctor_arg": "const FACTION& faction",
        "ctor_decl": "const FACTION&",
        "ctor_init": "FACTION_EVENT_TRIGGER(faction)",
        "exports": "faction",
        "fire_expression": "*by",
    },
    "alliance_declared": {
        "label": "Faction alliance declared",
        "context": "Faction",
        "description": (
            "Injects after the shared alliance message in faction_diplomacy.cpp."
        ),
        "header": "campaign_triggers.h",
        "cpp": "campaign_triggers.cpp",
        "hook": "faction_diplomacy.cpp",
        "anchor": "MESSAGE_EVENT_HANDLER::alliance_declared(*by, *on);",
        "event_arg": "*by",
        "base": "FACTION_EVENT_TRIGGER",
        "ctor_arg": "const FACTION& faction",
        "ctor_decl": "const FACTION&",
        "ctor_init": "FACTION_EVENT_TRIGGER(faction)",
        "exports": "faction",
        "fire_expression": "*by",
    },
    "battle_started": {
        "label": "Battle conflict phase starts",
        "context": "Faction",
        "description": (
            "Injects after the per-faction BattleConflictPhaseCommenced trigger "
            "in battle.cpp."
        ),
        "header": "campaign_triggers.h",
        "cpp": "campaign_triggers.cpp",
        "hook": "battle.cpp",
        "anchor": (
            "EVENT_TRIGGER::process_triggers("
            "ET_BATTLE_CONFLICT_PHASE_COMMENCED("
            "*alliance.faction_get(faction_index)));"
        ),
        "event_arg": "*alliance.faction_get(faction_index)",
        "base": "FACTION_EVENT_TRIGGER",
        "ctor_arg": "const FACTION& faction",
        "ctor_decl": "const FACTION&",
        "ctor_init": "FACTION_EVENT_TRIGGER(faction)",
        "exports": "faction",
        "fire_expression": "*alliance.faction_get(faction_index)",
    },
}
