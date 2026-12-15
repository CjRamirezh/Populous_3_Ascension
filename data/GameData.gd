# GameData.gd — canonical building/spell data for the Populous: The Beginning
# reimplementation.
#
# Source: https://wiki.popre.net (per-building/per-spell pages), harvested
# 2026-07-26. Values reflect only what the wiki states; unknowns are encoded
# as -1 (ints) or "" / "unknown" (strings). See docs/reference-gamedata.md
# for the human-readable version with full notes.
#
# Conventions:
#   wood        int    wood cost; -1 = unknown or not player-buildable
#   footprint   String "WxH" in grid squares
#   mana_cost   int    mana required to charge one band; -1 = unknown
#   charges     int    max shots when fully charged; -1 = unknown
#   range       int    cast range in map squares; -1 = unknown
#   duration    String human-readable ("instant", "5 s", "10 deaths", "")
extends RefCounted
# NOTE: no class_name — the global class cache only builds in the editor.
# Use: const GameData = preload("res://data/GameData.gd")

const BUILDINGS := {
	"hut": {
		"name": "Hut",
		"wood": 3,
		"footprint": "3x3",
		"desc": "Basic dwelling/breeding building. Holds up to 5 followers; breeds braves; occupants generate extra mana (values unstated).",
		"capacity": 5,
		"levels": 3,
		"base_spawn_times": [4000, 3000, 2000],
		"occupant_spawn_multipliers": [1.0, 1.5, 2.0],
		"notes": "2 upgrade stages via braves delivering wood. Empty huts still breed. Garrisoned firewarriors fire out; shamans cast from inside; occupants hidden from enemies.",
	},
	"warrior_training_hut": {
		"name": "Warrior Training Hut",
		"wood": 8,
		"footprint": "3x3",
		"desc": "Trains warriors, the strongest unit by raw strength. First training hut received in the campaign.",
		"notes": "Explicitly produces no mana. Training time/capacity and upgrades: unknown.",
	},
	"firewarrior_training_hut": {
		"name": "Firewarrior Training Hut",
		"wood": 8,
		"footprint": "4x4",
		"desc": "Trains braves into firewarriors.",
		"notes": "Needs relatively large space; cost comparable to Warrior Hut. Training duration, mana, upgrades: unknown.",
	},
	"spy_training_hut": {
		"name": "Spy Training Hut",
		"wood": 8,
		"footprint": "2x2",
		"desc": "Trains braves or other followers into spies.",
		"notes": "Smallest building after the guard tower. Training time, mana, upgrades: unknown.",
	},
	"temple": {
		"name": "Temple (Preacher Hut)",
		"wood": 8,
		"footprint": "4x3",
		"desc": "Trains braves or other followers into preachers; training requires mana.",
		"notes": "Generates no mana, houses no population. One square longer than a hut, mis-aligning surrounding huts. Upgrades: unknown.",
	},
	"guard_tower": {
		"name": "Guard Tower",
		"wood": 5,
		"footprint": "1x1",
		"desc": "Early-warning post placeable anywhere; occupant sounds alarm and reveals nearby enemies (even invisible) on the minimap.",
		"notes": "Can seed a new settlement. Occupant effects: shaman/firewarrior/preacher gain range, brave extends lookout, warrior calls help (B), spy unmasks spies and cloaks surroundings. High ground extends ranges.",
	},
	"guard_post": {
		"name": "Guard Post",
		"wood": 0,
		"footprint": "1x1",
		"desc": "Guard/patrol marker; followers circle it, and Ctrl-click chains posts into patrol routes.",
		"notes": "Free, placeable anywhere, visible only to owner. Ctrl+Alt patrols without the structure; release paused units with N; delete via Shift+right-click.",
	},
	"boat_hut": {
		"name": "Boat Hut",
		"wood": 5,
		"footprint": "3x3",
		"desc": "Braves enter to build/operate boats: up to 5 braves, one boat each.",
		"notes": "Must be adjacent to water; construction submerges the adjacent water section. Very vulnerable to Flatten/Erode. Mana, upgrades: unknown.",
	},
	"balloon_hut": {
		"name": "Balloon Hut",
		"wood": 11,
		"footprint": "5x4",
		"desc": "Braves build balloons here at 3 wood per balloon; balloon deploys anywhere on flat land.",
		"notes": "Largest building in the game. Mana, upgrades: unknown.",
	},
	"magical_prison": {
		"name": "Magical Prison",
		"wood": -1,
		"footprint": "3x3",
		"desc": "Not player-buildable. Traps a shaman at game start (unselectable, cannot cast); once freed the shaman reincarnates here. Empty prisons act as walls.",
		"notes": "Only stone structure: fireproof and survives land sinking. Campaign level 15 and UW 'Prisons'; absent from official multiplayer maps.",
	},
}

const SPELLS := {
	"blast": {
		"name": "Blast",
		"mana_cost": 10000,
		"charges": 4,
		"range": 6,
		"duration": "",
		"incantation": "Ta-ka",
		"desc": "Kills most followers in one hit (not warriors/shamans). Direct hits throw enemies forward; can be angled to knock units toward water.",
		"notes": "One of the most-used spells. Homing casts follow clicked targets; enables the 'Blast Trick'; can accelerate friendly units and vehicles.",
	},
	"convert": {
		"name": "Convert",
		"mana_cost": 10000,
		"charges": 4,
		"range": 16,
		"duration": "3 s",
		"incantation": "Tsunama",
		"desc": "Converts wildmen into braves; best on groups. Cannot convert enemy tribesmen (preachers needed).",
		"notes": "AI opponents have an enhanced convert range beyond the player's.",
	},
	"swarm": {
		"name": "Swarm",
		"mana_cost": 40000,
		"charges": 4,
		"range": 12,
		"duration": "15 s",
		"incantation": "Wunaga",
		"desc": "Scatters enemy followers in panic; forces occupants out of boats, balloons, and guard towers.",
		"notes": "In multiplayer, instantly kills ghosts (except shaman ghosts). Good vs incoming attacks and preachers.",
	},
	"landbridge": {
		"name": "Landbridge",
		"mana_cost": 70000,
		"charges": 4,
		"range": 10,
		"duration": "5 s",
		"incantation": "Tuscatsi",
		"desc": "Raises the ocean floor to connect landmasses; can ramp cliffs or join hills. Cast shore-to-shore; fails mid-ocean.",
		"notes": "Enables 'Sidedoor' attacks; can save a drowning shaman. Tricks: Mid Flatten, Hill Making Glitch.",
	},
	"lightning": {
		"name": "Lightning",
		"mana_cost": 80000,
		"charges": 4,
		"range": 12,
		"duration": "instant",
		"incantation": "Shoka",
		"desc": "Kills any follower in one shot (unless magically shielded); sets buildings on fire for one wood of damage. Splash comparable to Blast.",
		"notes": "Impact delayed by distance; never damages the caster; reduced splash vs friendlies. Strong vs guard towers and shamans.",
	},
	"tornado": {
		"name": "Tornado",
		"mana_cost": 90000,
		"charges": 3,
		"range": 8,
		"duration": "17 s",
		"incantation": "Cheenak",
		"desc": "Small twister that levels entire structures on a direct cast and sends followers flying; ranged/autocast use is weak.",
		"notes": "Wood from destroyed buildings/trees scatters along its path, not consumed. Colour: brown/land, blue/water, orange/lava. Blasts drain an enemy tornado's health.",
	},
	"swamp": {
		"name": "Swamp",
		"mana_cost": 100000,
		"charges": 3,
		"range": 8,
		"duration": "10 deaths",
		"incantation": "Othenga",
		"desc": "Instantly kills followers who enter; vanishes after 10 kills. Blocks paths or stone-head worship.",
		"notes": "Own swamps deletable via shift+click (wiki ambiguous on button). Removed by sinking land, lava, or shaman reincarnation on the spot.",
	},
	"earthquake": {
		"name": "Earthquake",
		"mana_cost": 175000,
		"charges": 2,
		"range": 8,
		"duration": "5 s",
		"incantation": "Lakaii",
		"desc": "Sinks/breaks huts and opens lethal lava faults; land-only. Low ground spreads lava and can crater water; high ground forms large depressions instead.",
		"notes": "Probably the most-used destruction spell; common in rushes. Units in lava can escape via Blast. Volcano's smaller counterpart.",
	},
	"erode": {
		"name": "Erode",
		"mana_cost": 210000,
		"charges": 2,
		"range": 8,
		"duration": "5 s",
		"incantation": "Da-sanko",
		"desc": "Accelerates weathering: sinks buildings into water, smooths ravines, or roughens terrain to collapse huts.",
		"notes": "More expensive than Landbridge, which enemies can cheaply rebuild with. Flatten is the wider three-shot alternative.",
	},
	"firestorm": {
		"name": "Firestorm",
		"mana_cost": 400000,
		"charges": 2,
		"range": 8,
		"duration": "20 s",
		"incantation": "Tu-maga",
		"desc": "Fireballs rain down, killing enemies (caster's followers immune) and destroying up to four huts; panicking victims spread the damage.",
		"notes": "Can defeat an Angel of Death. Very ineffective against towers - do not use vs firewarriors in towers.",
	},
}
