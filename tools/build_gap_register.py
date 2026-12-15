#!/usr/bin/env python3
"""Assemble docs/gap-register.json and docs/gap-register.md from item files.

The everyday use — re-render the markdown from the hand-edited JSON:

    python3 tools/exe_coverage.py --clusters 60 --json cov.json
    python3 tools/build_gap_register.py --from-json --cov cov.json [--out-md PATH]

The original extraction (REPLACES the JSON, and with it every hand-closed row;
it refuses to overwrite an existing JSON without --force):

    python3 tools/build_gap_register.py tools/gap_register_src [--out-json docs/gap-register.json] [--out-md docs/gap-register.md] [--force]

    python3 tools/build_gap_register.py -h | --help      # this text; writes nothing

`tools/gap_register_src/` holds the extraction output (agentA..F/items.jsonl, one per slice of the
sources), `audit_rows.jsonl` (docs/inferred-audit.md rows, carried over), `unwired.json`
(`tools/unwired_consts.py --json`), the manual duplicate maps `dups.json` / `dups_titles.json`, and
(regenerated on demand, git-ignored) `cov.json` from `tools/exe_coverage.py --clusters 60 --json`.

Inputs under <items_dir>: every `*.jsonl` file (one item object per line, schema
in docs/gap-register.md "Item schema"), plus `cov.json` (tools/exe_coverage.py --json)
and `unwired.json` (tools/unwired_consts.py --json).  The merge step: drops items
that duplicate an inferred-audit row (`dup_of`), de-duplicates on shared address +
source file, assigns ids, orders packages by player-visible impact and writes both
outputs.  Kept in tools/ so the register can be rebuilt as gaps close; the items
themselves are the source of truth once checked in (docs/gap-register.json).
"""
import os, sys, json, glob, re, collections

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# Package definitions in PRIORITY order (player-visible impact in ordinary campaign play first).
PACKAGES = [
    ("P-PERSON", "People, movement and population",
     "How followers move, idle, gather, route around obstacles, get lost, form up and come back as wild men. Every minute of play shows this."),
    ("P-COMBAT", "Combat, guards, prison, spies and conversion",
     "Fights, firewarriors, guard towers and posts, prison, spy detection, preachers: what happens when two tribes meet."),
    ("P-BUILD", "Construction, huts, training and building damage",
     "Plans, crews, wood, huts and trainers, upgrades, burning and destruction, vehicle yards."),
    ("P-SPELL", "Spells, effects and worship",
     "Spell shots, Volcano, Armageddon, Angel of Death, Swarm, Vault and Discovery, mana and effect timing."),
    ("P-AI", "Computer player and AI scripts",
     "The script interpreter's remaining arms, starting availability, attack/defend logic, unreachable-target handling."),
    ("P-CAMPAIGN", "Campaign, level data, save games and level start",
     "Objectives, victory/defeat, fog, reincarnation base cell, save/load, level-start camera."),
    ("P-VEHICLE", "Boats and balloons",
     "Unload leap, waypoint retarget, stay-aboard, airship arithmetic, splash sprites."),
    ("P-UI", "In-game UI: panel, popups, pointer, drag-select, messages",
     "Side panel residue, cursors, click picking, tooltips, minimap, key bindings, debug options."),
    ("P-RENDER", "Rendering: terrain, sky, models, sprites, effects",
     "Visual constants still fitted or ours, effect drawing, lights, tree flames, smoke anchors."),
    ("P-AUDIO", "Audio",
     "Volume law, ambient sounds, sound events that decode but do not play, QMixer residue."),
    ("P-FRONT", "Front end: title, menus, planet select, intro, demo",
     "Planet-select residue, options, rolling demo, intro FMV placement, results screen."),
    ("P-NET", "Multiplayer",
     "Lobby, lockstep, transport, chat. None of it is needed for single-player campaign play."),
    ("P-FORMAT", "File formats and converters",
     "Data files never fully decoded, leftover files, converter hygiene."),
    ("P-PLATFORM", "Platform plumbing, debug overlays, library code",
     "Non-goals for a Godot build: recorded so the coverage figure is honest."),
]
PKG_ORDER = {p[0]: i for i, p in enumerate(PACKAGES)}
DIR_FOR_MANUAL = ["."]
EFF = {"S": 1, "M": 2, "L": 3}
IMP = {"H": 0, "M": 1, "L": 2}

UNWIRED_PKG = {
    "AIScript": "P-AI", "AISim": "P-AI", "AIVehicleTasks": "P-AI", "GameAISim": "P-AI",
    "AttackCommand": "P-COMBAT", "BuildingAttack": "P-COMBAT", "Combat": "P-COMBAT", "GuardPost": "P-COMBAT",
    "TowerOccupant": "P-COMBAT", "Census": "P-PERSON", "CantGetThere": "P-PERSON", "Celebration": "P-PERSON",
    "Person": "P-PERSON", "RoutePlanner": "P-PERSON", "DebrisFlight": "P-BUILD", "Placement": "P-BUILD",
    "WoodPiles": "P-BUILD", "Flyby": "P-CAMPAIGN", "LevelObjects": "P-CAMPAIGN", "GameSpeed": "P-UI",
    "Messages": "P-UI", "RollingDemoReplay": "P-FRONT", "SpellShot": "P-SPELL", "Spells": "P-SPELL",
    "VolcanoFireball": "P-SPELL", "World": "P-SPELL", "Worship": "P-SPELL", "Vehicles": "P-VEHICLE",
    "SidePanel": "P-UI", "BuildingInfoPopup": "P-UI", "OptionsModel": "P-FRONT", "Main": "P-UI",
}
UNWIRED_IGNORE = {"STATEFLAG_UNUSED", "T_NONE", "DEVICE_REFRESH"}   # documented-as-unused / string docs
UNWIRED_MEDIUM = {"FLAG_AMBIENT", "GLOBAL_ATT", "SND_CREATE", "PILE_SPRITE", "PILE_SPRITE_TINT", "SHOCK_LATERAL",
                  "SHOCK_UP", "SHOCK_R", "HINT_LB_BALLOON", "SND_GUARD_POST", "SOUND_EVENT", "click_turn"}


def load_items(d):
    items = []
    for p in sorted(glob.glob(os.path.join(d, "**", "*.jsonl"), recursive=True)):
        agent = os.path.basename(os.path.dirname(p))
        for n, line in enumerate(open(p, encoding="utf-8"), 1):
            line = line.strip()
            if not line:
                continue
            try:
                it = json.loads(line)
            except json.JSONDecodeError as e:
                print(f"skip bad json {p}:{n}: {e}", file=sys.stderr)
                continue
            it.setdefault("also", [])
            it.setdefault("dup_of", "")
            it["_origin"] = agent
            it["_k"] = f"{agent}:{n}"
            items.append(it)
    return items


def unwired_items(d):
    p = os.path.join(d, "unwired.json")
    if not os.path.exists(p):
        return []
    rows = [r for r in json.load(open(p)) if r["name"] not in UNWIRED_IGNORE]
    by = collections.OrderedDict()
    for r in rows:
        by.setdefault(r["file"], []).append(r)
    out = []
    for f, rs in by.items():
        stem = os.path.splitext(os.path.basename(f))[0]
        pkg = UNWIRED_PKG.get(stem, "P-RENDER" if f.startswith("render/") else "P-AUDIO" if f.startswith("audio/") else "P-UI")
        if f == "Main.gd":
            pkg = "P-UI"
        names = ", ".join(r["name"] for r in rs)
        addrs = sorted({r["address"] for r in rs if r["address"]})
        med = any(r["name"] in UNWIRED_MEDIUM for r in rs)
        ro = sum(1 for r in rs if r["test_reads"])
        out.append(dict(
            package=pkg, title=f"{stem}: decoded constants declared and never read ({names})"[:140], kind="unwired",
            status="DECODED value in code, no production reader", addresses=addrs,
            source=f"{f}:{rs[0]['line']}", also=[f"{f}:{r['line']}" for r in rs[1:]],
            evidence=f"{len(rs)} identifier(s) declared once and never referenced elsewhere in sim/render/ui/audio/Main.gd/Settings.gd "
                     f"({ro} read only by tests). Declarations: " + "; ".join(f"{r['name']} ({r['address'] or 'no address'})" for r in rs)[:300],
            next="For each: find the consumer the comment implies and wire it, or delete the constant if the behaviour is already built another way (check the cited address in its home doc first).",
            effort="S", impact="M" if med else "L", dup_of="", _origin="unwired_consts.py"))
    return out


def norm_title(t):
    return set(re.findall(r"[a-z0-9]{4,}", t.lower()))


def merge(items):
    audit_by_id = {it["audit_id"]: it for it in items if it.get("audit_id")}
    manual = {}
    mp = os.path.join(DIR_FOR_MANUAL[0], "dups.json")
    if os.path.exists(mp):
        manual = json.load(open(mp))
    kept, dropped = [], []
    for it in items:
        d = it.get("dup_of", "") or manual.get(it.get("_k", ""), "")
        if d and not it.get("audit_id") and d in audit_by_id:
            a = audit_by_id[d]
            if it.get("source") and it["source"] not in a["also"]:
                a["also"].append(it["source"])
            for ad in it.get("addresses", []):
                if ad not in a["addresses"]:
                    a["addresses"].append(ad)
            dropped.append(it)
        else:
            kept.append(it)
    # near-duplicates.  Against audit rows: shared non-trivial address + some title overlap, any package.
    # Between other items: same package and (same source line, or title overlap >= .6, or shared address and overlap >= .35).
    def addrset(x):
        return {a.lower().replace("0x00", "0x") for a in x.get("addresses", []) if len(a) >= 7}
    out = []
    pairs = []
    for it in kept:
        dup = None
        for o in out:
            a, b = norm_title(it["title"]), norm_title(o["title"])
            j = len(a & b) / max(len(a | b), 1)
            shared = addrset(it) & addrset(o)
            same_src = it.get("source") and it["source"] == o.get("source")
            if (o.get("audit_id") or it.get("audit_id") or it.get("kind") == "unwired" or o.get("kind") == "unwired"
                    or o.get("_wp") or it.get("_wp")):
                ok = False
            else:
                ok = o["package"] == it["package"] and (j >= 0.6 or (shared and j >= 0.35) or (same_src and j >= 0.3))
            if ok:
                dup = o
                break
        if dup:
            pairs.append((dup["title"][:70], it["title"][:70], it.get("source")))
            for v in [it.get("source")] + it.get("also", []):
                if v and v != dup.get("source") and v not in dup["also"]:
                    dup["also"].append(v)
            for ad in it.get("addresses", []):
                if ad not in dup["addresses"]:
                    dup["addresses"].append(ad)
            if it.get("kind") != "stale-marker" and dup.get("kind") == "stale-marker":
                dup["kind"] = it["kind"]
            dropped.append(it)
        else:
            out.append(it)
    # manual title-substring merges: [[keep, drop], ...] in <items_dir>/dups_titles.json
    tp = os.path.join(DIR_FOR_MANUAL[0], "dups_titles.json")
    if os.path.exists(tp):
        for keep_s, drop_s in json.load(open(tp)):
            ks = [o for o in out if keep_s.lower() in o["title"].lower()]
            ds = [o for o in out if drop_s.lower() in o["title"].lower()]
            if ks and ds and ks[0] is not ds[0]:
                for o in ds:
                    for v in [o.get("source")] + o.get("also", []):
                        if v and v != ks[0].get("source") and v not in ks[0]["also"]:
                            ks[0]["also"].append(v)
                    ks[0]["addresses"] = list(ks[0].get("addresses", [])) + [a for a in o.get("addresses", []) if a not in ks[0].get("addresses", [])]
                    pairs.append((ks[0]["title"][:70], o["title"][:70], o.get("source")))
                    out.remove(o)
                    dropped.append(o)
    merge.pairs = pairs
    return out, dropped



# ---------------------------------------------------------------------------------------------
# Work packages: roughly one Opus-agent day each, ordered by player-visible impact, then completeness.
# `rank` is the priority; `docs` is the reading list a brief should start from.
WORK_PACKAGES = [
    ("WP01", "People: gathering, movement, routing and door queues", "PERSON",
     "Opus decode",
     "The gather/haul command walk, the mover and its re-route consumer, the route planner's departures, formation walks, door queues for command 8, the cant-get-there mark. Every follower on screen goes through this code.",
     ["docs/engine/decodes/mover.md", "docs/engine/decodes/group_walk.md", "docs/engine/decodes/cant_get_there.md", "docs/engine/decodes/hut_walk_in.md", "docs/engine/pathfinding.md", "docs/engine/decodes/idle_movement.md"]),
    ("WP02", "Population dynamics: souls, wild men, drowning, falls, celebration", "PERSON",
     "Opus decode",
     "What happens to the people the player loses and gains: the wild-man respawn, drowning aim, falls, spawn-time random draws, celebration, the census, per-state flag bits.",
     ["docs/engine/decodes/armageddon.md", "docs/engine/decodes/knockback_recovery.md", "docs/engine/people.md", "docs/engine/person.md", "docs/formats/person-states.md", "docs/engine/decodes/idle_movement.md"]),
    ("WP03", "Combat core: fights, firewarriors, clicked attacks, knockback", "COMBAT",
     "Opus decode, then Sonnet build",
     "The attack handler's own walks, clicked attacks (0x13/0x1c), firewarrior picks and aboard-vehicle arms, duel and melee residue, knockback relocation, the selectability bits.",
     ["docs/engine/combat.md", "docs/engine/decodes/firewarrior.md", "docs/engine/decodes/knockback_recovery.md", "docs/engine/decodes/cant_get_there.md"]),
    ("WP04", "Construction: crews, flattening, plans and wood", "BUILD",
     "Opus decode",
     "Jobs 8 and 9 (the flattener and the completion gate), hauler and delivery stand-ins, wood piles and the wood list's departures, placement rules, tree growth.",
     ["docs/engine/construction.md", "docs/building-construction.md", "docs/engine/decodes/wood_list.md", "docs/engine/decodes/wood_visuals.md", "docs/formats/ground-markers.md"]),
    ("WP05", "Huts, trainers, upgrades and building damage", "BUILD",
     "Opus decode",
     "Trainer queues and the shaman placeholder, the 'training' bit, burnt-but-standing buildings, upgrades, lodger ejection, debris, boat and balloon hut doors.",
     ["docs/engine/decodes/trainer_placeholder.md", "docs/formats/building-destruction-visuals.md", "docs/engine/construction.md", "docs/formats/hut-occupancy.md"]),
    ("WP06", "Computer player: availability, attack parties and tasks", "AI",
     "Opus decode",
     "An AI's starting availability copy, attack-party prologue and escorts, spy/sabotage, module 5 (lost people), task operands and executors, script timer.",
     ["docs/formats/ai-computer-player.md", "docs/formats/ai-scripts.md", "docs/ai-audit.md", "docs/engine/decodes/ai_worship_residue.md", "docs/engine/decodes/cant_get_there.md"]),
    ("WP07", "Spells A: shots, mana, cast orders, lightning, convert, landshaping", "SPELL",
     "Opus decode",
     "Spell-shot subtypes, mana accrual and busy rates, cast orders, Lightning's turn-1 work, Convert radius, Land Bridge/Earthquake gates, Teleport landings, Swarm drawing, omni stand-ins.",
     ["docs/engine/spells.md", "docs/engine/spell-shot.md", "docs/engine/mana.md", "docs/formats/spell-damage.md", "docs/formats/spell-cast-orders.md", "docs/formats/lightning.md"]),
    ("WP08", "Spells B: Armageddon, Angel of Death, Volcano, Tornado, Vault, reincarnation", "SPELL",
     "Opus decode",
     "Armageddon's input lock and soul release, the angel's person-side residue, Volcano ripple and fireball timing, Tornado sound nodes, Vault/Discovery think order, effect creators nobody has located.",
     ["docs/engine/decodes/armageddon.md", "docs/engine/decodes/angel_of_death.md", "docs/engine/decodes/angel_of_death_person_side.md", "docs/engine/decodes/tornado.md", "docs/engine/decodes/worship.md", "docs/engine/decodes/discovery_swirl.md", "docs/formats/reincarnation-site.md"]),
    ("WP09", "Guard towers, guard posts, prison, spies and preachers", "COMBAT",
     "Opus decode",
     "Tower occupants and sub-states, Guard Post rules, the Magical Prison attack stages, spy detection quirks, listener and preacher sub-states.",
     ["docs/engine/guard-tower.md", "docs/engine/decodes/guard_post.md", "docs/engine/decodes/guard_order.md", "docs/engine/decodes/prison.md", "docs/engine/decodes/spy.md"]),
    ("WP10", "Campaign data: save and load, objectives, victory, level headers", "CAMPAIGN",
     "Opus decode, then Sonnet build",
     "The save system (not built at all), objective types 3/4/5/7/8, victory and defeat residue, undecoded header bytes, the level-completed bit.",
     ["docs/formats/save-game.md", "docs/formats/objectives.md", "docs/formats/victory-and-endgame.md", "docs/formats/level-dat.md", "docs/formats/level-hdr-masks.md"]),
    ("WP11", "Level start: fog, reincarnation base, flyby and start camera", "CAMPAIGN",
     "Opus decode",
     "player+0x911 / +0x5a2 base cell, run-time fog reveals, the flyby's open precision items, start-camera residue, the reincarnation rite's fitted sparkle and fire constants.",
     ["docs/engine/decodes/visibility.md", "docs/engine/decodes/flyby.md", "docs/engine/decodes/start_camera.md", "docs/formats/reincarnation-site.md"]),
    ("WP12", "Pointer, orders, order chaining, drag-select and cursors", "UI",
     "Opus decode, then Sonnet build",
     "Ctrl order chaining, the pointer cell reading, drag-select filters, cursor sprite selection, hover brackets, spell-tile right-click bits.",
     ["docs/engine/decodes/pointer_actions.md", "docs/formats/spell-cursors.md", "docs/formats/unit-selection.md", "docs/formats/pointer-and-markers.md", "docs/formats/ground-markers.md"]),
    ("WP13", "Side panel, popups, messages and tooltips", "UI",
     "Opus decode, then Sonnet build",
     "Panel gaps-table rows, the building/swamp/occupant popups, message box flags and the red tip, the script timer drawer, the guest-spell cell, minimap categories.",
     ["docs/formats/panel-layout.md", "docs/formats/panel-draw.md", "docs/formats/building-info-popup.md", "docs/engine/messages.md", "docs/engine/decodes/message_box_pause.md"]),
    ("WP14", "Boats and balloons", "VEHICLE",
     "Opus decode, then Sonnet build",
     "Unload leap, waypoint retarget, the stay-aboard mark, the airship's arithmetic, splash sprites, balloon destruction by Lightning.",
     ["docs/engine/decodes/vehicles.md", "docs/engine/pathfinding.md"]),
    ("WP15", "Effect drawing: fire, smoke, lightning, swirl, souls, sparkles", "RENDER",
     "Opus decode, then Sonnet build",
     "Burnt-building darkening, smoke columns, Discovery swirl residue, soul rise, draw-clocked effects, lightning band, dynamic-light producers.",
     ["docs/formats/building-destruction-visuals.md", "docs/formats/dynamic-lights.md", "docs/engine/decodes/discovery_swirl.md", "docs/formats/lightning.md", "docs/engine/decodes/frame_clock.md"]),
    ("WP16", "Sprites, models, terrain and sky constants still fitted or ours", "RENDER",
     "Opus decode",
     "The HSPR pivot, sprite translucency in D3D, shade ramps, footprints, SHAPES markers, tribe recolour map, sky lens, plus decoded render constants nobody reads.",
     ["docs/rendering.md", "docs/formats/hspr.md", "docs/formats/models.md", "docs/formats/footprints.md", "docs/formats/sky-effects.md", "docs/formats/landscape.md"]),
    ("WP17", "AI wiring: decoded AI constants, stand-ins and cost", "AI",
     "Sonnet implement from existing decodes",
     "Declared-and-unread AI constants, cell-resolution stand-ins for the engine's walkable tests, id-order stand-ins for engine lists, AI step cost on large levels.",
     ["docs/ai-audit.md", "docs/formats/ai-computer-player.md"]),
    ("WP18", "Audio and front end", "FRONT",
     "Opus decode, then Sonnet build",
     "Volume law, ambient flag, emitter sounds, logo and FMV placement, planet-select ESC menu, front-end level list, overview, menu residue.",
     ["docs/formats/sdt-audio.md", "docs/formats/menu-system.md", "docs/formats/media.md", "docs/engine/globe-renderer.md", "docs/engine/decodes/clocks.md"]),
    ("WP19", "Exe routines cited only by the code maps", "EXECOV",
     "Opus decode (triage first)",
     "Routines and clusters no topic document or source comment mentions; only the three code maps describe them. Generated from tools/exe_coverage.py.",
     ["docs/engine/unmapped/0x401000-0x460000.md", "docs/engine/unmapped/0x460000-0x4c0000.md", "docs/engine/unmapped/0x4c0000-end.md"]),
    ("WP20", "File formats and leftover data", "FORMAT",
     "Opus decode (low value)",
     "constant.dat structure beyond the named integers, header sidecars, leftover files with no consumer, morph/aniob id spaces, the Underground Worlds exe.",
     ["docs/formats/leftover-files.md", "docs/formats/models.md", "docs/formats/level-dat.md"]),
    ("WP21", "Multiplayer", "NET",
     "Defer",
     "Lockstep, transport, lobby and chat. Decoded in prose; none of it is needed for single-player campaign play.",
     ["docs/engine/multiplayer-lockstep.md", "docs/engine/multiplayer-transport.md"]),
    ("WP22", "Cut content and non-goals", "PLATFORM",
     "Decide, do not decode",
     "Creatures, unreferenced leftover files, DirectSound3D, patched-build drag texture, debug switches. Recorded so the totals are honest.",
     ["docs/engine/decodes/creatures.md", "docs/formats/leftover-files.md"]),
    ("WP23", "Housekeeping: stale markers in comments and docs", "HOUSE",
     "Sonnet",
     "Comments and doc lines that still read OPEN or 'not built' although a later document or the code has closed them. No decoding needed; each is a one-line fix after checking.",
     ["docs/inferred-audit.md", "docs/status.md"]),
]
WP_BY = {w[0]: w for w in WORK_PACKAGES}
WP_ORDER = {w[0]: i for i, w in enumerate(WORK_PACKAGES)}


def rx(*words):
    return re.compile("|".join(words))


R_PERSON_MOVER = rx(r"gather", r"haul", r"mover", r"re-?route", r"route", r"planner", r"passab", r"cant", r"can't", r"formation",
                    r"group", r"walker pass", r"door queue", r"command 8", r"queue", r"wander", r"idle", r"boredom", r"hut walk",
                    r"sidestep", r"stand-aside", r"wood search", r"carrier", r"hut_walk_in", r"mover\.md", r"pathfinding")
R_PERSON_TRAIN = rx(r"trainer")
R_BUILD_HUT = rx(r"trainer", r"\btrain", r"\bhut", r"upgrade", r"burn", r"damage", r"destruction", r"state 1\b", r"state 5\b", r"lodger",
                 r"debris", r"shell", r"breed", r"boat", r"balloon", r"yard", r"swamp", r"building state", r"attacked", r"scorch",
                 r"dakini", r"shatter", r"occupan")
R_COMBAT_GUARD = rx(r"guard", r"tower", r"prison", r"\bspy", r"preach", r"listener", r"sermon", r"spotted", r"trainer")
R_SPELL_B = rx(r"armageddon", r"angel", r"volcano", r"tornado", r"vault", r"discovery", r"worship", r"reincarnation", r"\bsoul",
               r"effect creates", r"effect 11", r"kill-bit", r"ghost army", r"fire floor")
R_CAMP_START = rx(r"fog", r"camera", r"flyby", r"reincarnation", r"visib", r"cloak", r"invisible", r"sparkle", r"stone fire", r"pickable",
                  r"base cell", r"shaman_home", r"start")
R_UI_POINTER = rx(r"pointer", r"order", r"chain", r"drag", r"cursor", r"click", r"select", r"hover", r"bracket", r"commandee", r"band",
                  r"beam", r"aim", r"digit", r"spell tile", r"right-click", r"eject")
R_RENDER_EFFECT = rx(r"effect", r"fire", r"smoke", r"lightning", r"swirl", r"discovery", r"soul", r"sparkle", r"flame", r"burn", r"ribbon",
                     r"tornado", r"light", r"scorch", r"palette", r"flight", r"particle", r"bolt", r"footprint", r"wake", r"splash",
                     r"angel", r"worship", r"armageddon", r"knocked", r"dust", r"draw-clock", r"draw clock")


def assign_wp(it):
    k, pk = it.get("kind", ""), it.get("package", "")
    t = (it.get("title", "") + " " + it.get("source", "") + " " + it.get("evidence", "")[:160]).lower()
    ti = it.get("title", "").lower()
    if k == "stale-marker":
        return "WP23"
    if k in ("nongoal", "cutcontent") or pk == "P-PLATFORM":
        return "WP22"
    if it.get("_wp"):
        return it["_wp"]
    if pk == "P-PERSON":
        if R_PERSON_TRAIN.search(ti):
            return "WP05"
        return "WP01" if R_PERSON_MOVER.search(ti) else "WP02"
    if pk == "P-BUILD":
        return "WP05" if R_BUILD_HUT.search(ti) else "WP04"
    if pk == "P-COMBAT":
        return "WP09" if R_COMBAT_GUARD.search(ti) else "WP03"
    if pk == "P-SPELL":
        return "WP08" if R_SPELL_B.search(ti) else "WP07"
    if pk == "P-AI":
        return "WP17" if k in ("unwired", "stand-in", "partial") else "WP06"
    if pk == "P-CAMPAIGN":
        return "WP11" if R_CAMP_START.search(ti) else "WP10"
    if pk == "P-VEHICLE":
        return "WP14"
    if pk == "P-UI":
        return "WP12" if R_UI_POINTER.search(ti) else "WP13"
    if pk == "P-RENDER":
        return "WP15" if R_RENDER_EFFECT.search(ti) else "WP16"
    if pk in ("P-AUDIO", "P-FRONT"):
        return "WP18"
    if pk == "P-NET":
        return "WP21"
    if pk == "P-FORMAT":
        return "WP20"
    return "WP20"


def norm_addr(a):
    """Canonical `0x4d9636` form; None for offsets, masks and other non-addresses (outside 0x401000..0xd30000)."""
    a = a.strip().lower()
    m = re.fullmatch(r"(?:0x|fun_|lab_|dat_)0*([0-9a-f]{5,8})", a)
    if not m:
        return None
    v = int(m.group(1), 16)
    if not (0x401000 <= v < 0xd30000):
        return None
    return "0x%x" % v if v >= 0x1000000 else "0x%06x" % v


def clean_addrs(lst):
    out = []
    for a in lst:
        n = norm_addr(a)
        if n and n not in out:
            out.append(n)
    return sorted(out)


def exe_items(d):
    p = os.path.join(d, "cov.json")
    if not os.path.exists(p):
        try:
            import subprocess
            subprocess.run([sys.executable, os.path.join(REPO, "tools", "exe_coverage.py"), "--clusters", "60", "--json", p],
                           check=True, stdout=subprocess.DEVNULL)
        except Exception as e:                       # no game files here: build the register without coverage rows
            print(f"cov.json missing and exe_coverage.py failed ({e}); continuing without it", file=sys.stderr)
            return [], {}
    cov = json.load(open(p))
    items = []
    want = {"sim": "gameplay simulation", "ai": "AI executors", "ui": "UI and input", "render": "rendering",
            "fileio": "file IO (saves, settings, key bindings)", "audio": "audio objects", "net": "multiplayer"}
    for b, name in want.items():
        rows = cov["uncited"].get(b, [])
        if not rows:
            continue
        tot = sum(r[1] for r in rows)
        top = rows[:12]
        items.append(dict(
            package="P-EXECOV", title=f"{len(rows)} {name} routines ({tot:,} bytes) cited by no topic document or source comment",
            kind="undecoded", status="described only in docs/engine/unmapped/*.md (census one-liners)",
            addresses=[r[0] for r in top],
            source="tools/exe_coverage.py", also=[],
            evidence="Largest: " + "; ".join(f"{r[0]} {r[1]}B {r[3][:60]}" for r in top[:4]),
            next="Read the census row for each, decide gameplay-relevant or plumbing, and write the relevant ones into a home doc (or code comment) so the next coverage run counts them.",
            effort="M" if b in ("sim", "ai", "ui", "render") else "S", impact="M" if b in ("sim", "ai") else "L", dup_of="", _wp="WP19"))
    seen = 0
    for c in cov["clusters"]:
        if c["bucket"] not in want or c["bytes"] < 350:
            continue
        seen += 1
        items.append(dict(
            package="P-EXECOV", title=f"Uncited cluster {c['start']}-{c['end']} ({c['bytes']:,} B, {c['routines']} routines, {want[c['bucket']]})"[:140],
            kind="undecoded", status="described only in the code maps",
            addresses=[c["start"], c["end"]], source="tools/exe_coverage.py", also=[],
            evidence=(("Census reading: " + c["purposes"][0] + ". ") if c["purposes"] else "") + (("Strings touched: " + "; ".join(c["strings"][:3]) + ". ") if c["strings"] else "") + f"External callers: {c['callers']}.",
            next="Triage: is the feature visible in play? If yes decode it; if plumbing, mark it a non-goal in the census.",
            effort="S", impact="L", dup_of="", _wp="WP19"))
    return items, cov


def effort_days(items):
    return sum({"S": 0.1, "M": 0.35, "L": 1.0}.get(i.get("effort", "M"), 0.35) for i in items)


def is_closed(it):
    return str(it.get("status", "")).startswith("CLOSED")


def is_nongoal(it):
    return str(it.get("status", "")).startswith("NON-GOAL")


def render_from_json(args):
    """Re-render docs/gap-register.md from the (hand-maintained) JSON.

        python3 tools/build_gap_register.py --from-json [--cov cov.json] [--out-md PATH]

    The JSON is the source of truth once rows are edited by hand (closed rows carry
    `status` "CLOSED: ..." and `closed_by`); this mode never touches it.  `--cov` is the
    output of `tools/exe_coverage.py --clusters 60 --json`; without it the coverage
    section is left out.
    """
    out_json = os.path.join(REPO, "docs", "gap-register.json")
    out_md = os.path.join(REPO, "docs", "gap-register.md")
    if "--out-md" in args:
        out_md = args[args.index("--out-md") + 1]
    reg = json.load(open(out_json))
    cov = None
    if "--cov" in args:
        cov = json.load(open(args[args.index("--cov") + 1]))
    write_md(reg, cov, out_md, None)
    print("rendered", out_md)


def main():
    args = sys.argv[1:]
    if not args or "-h" in args or "--help" in args:
        print(__doc__)
        return 0
    if "--from-json" in args:
        return render_from_json(args)
    d = args[0]
    if d.startswith("-") or not os.path.isdir(d):
        sys.exit("build_gap_register: %r is not an items directory (see --help; "
                 "to re-render the markdown use --from-json)" % d)
    DIR_FOR_MANUAL[0] = d
    out_json = os.path.join(REPO, "docs", "gap-register.json")
    out_md = os.path.join(REPO, "docs", "gap-register.md")
    if "--out-json" in args:
        out_json = args[args.index("--out-json") + 1]
    if "--out-md" in args:
        out_md = args[args.index("--out-md") + 1]
    if os.path.exists(out_json) and "--force" not in args:
        sys.exit("build_gap_register: %s exists and holds the hand-closed rows; the "
                 "extraction would replace it. Re-render with --from-json, or pass "
                 "--force to rebuild from scratch." % out_json)
    ex, cov = exe_items(d)
    items = load_items(d) + unwired_items(d) + ex
    if not items:
        sys.exit("build_gap_register: no items found under %r; nothing written" % d)
    merged, dropped = merge(items)
    for it in merged:
        it["wp"] = assign_wp(it)
        it["addresses"] = clean_addrs(it.get("addresses", []))
        it["also"] = [x for x in it.get("also", []) if x]
        if "audit_id" in it:
            it["audit_ref"] = it.pop("audit_id")
        for k in ("_origin", "_k", "_wp", "dup_of"):
            it.pop(k, None)
        it["subsystem"] = it.pop("package")
    merged.sort(key=lambda x: (WP_ORDER[x["wp"]], IMP.get(x.get("impact", "L"), 2), EFF.get(x.get("effort", "M"), 2), x.get("source", "")))
    cnt = collections.Counter()
    for it in merged:
        cnt[it["wp"]] += 1
        it["id"] = "%s-%02d" % (it["wp"], cnt[it["wp"]])
        it["package"] = it["wp"]
        it.pop("wp")
    reg = {
        "generated": "2026-10-23",
        "note": "Machine-readable twin of docs/gap-register.md. Rebuild with tools/build_gap_register.py; item text is the source of truth once edited by hand.",
        "packages": [dict(code=c, name=n, subsystem=ss, agent=who, summary=s, read_first=docs) for c, n, ss, who, s, docs in WORK_PACKAGES],
        "exe_coverage": cov.get("summary", {}) if cov else {},
        "items": merged,
    }
    json.dump(reg, open(out_json, "w"), indent=1)
    if "--show-dups" in args:
        for a, b, c in merge.pairs:
            print("KEEP:", a, "| MERGED:", b, c)
    write_md(reg, cov, out_md, d)
    print(f"{len(items)} raw items -> {len(merged)} kept, {len(dropped)} merged as duplicates")


def short(s, n):
    s = " ".join(str(s).split()).replace("|", "/")
    return s if len(s) <= n else s[:n - 1].rstrip() + "..."


def write_md(reg, cov, out_md, d):
    all_items = reg["items"]
    closed_items = [i for i in all_items if is_closed(i)]
    items = [i for i in all_items if not is_closed(i)]
    by = collections.defaultdict(list)
    for it in items:
        by[it["package"]].append(it)
    kinds = collections.Counter(i["kind"] for i in items)
    L = []
    w = L.append
    w("# Gap register: what is not yet decoded or not yet wired")
    w("")
    w(f"*Public domain ([CC0](LICENSE)).* Built 2026-10-23 from a sweep of every document, every code marker and the executable's own call graph; every open row re-checked against the repository on {reg['generated']} (rows closed since carry their commit in `closed_by`). Machine-readable twin: [`gap-register.json`](gap-register.json).")
    w("")
    w("This is the single list of open work about the original game. It is a consolidation, not a new decode: every row points at the document line or code line that states the gap, and rows that a later document marks closed were dropped. Rules of the road are the same as everywhere else in this directory: nothing below is a verdict, each row is a to-do for a decode agent, and a status of INFERRED or ESTIMATED means \"assume wrong until read from the executable\".")
    w("")
    w("## How to use it")
    w("")
    w("1. Pick a work package (section 3). They are ordered by how often the gap shows in ordinary campaign play, then by completeness. Each is sized for roughly one decode-agent day.")
    w("2. Read the package's `read_first` documents, then its rows. Each row names addresses, the evidence already gathered, and a concrete next step.")
    w("3. When a row closes, set its `status` to `CLOSED: <reason>` and add `closed_by` (the commit) in `gap-register.json`; a row that needs no work gets `NON-GOAL: <reason>`. Then re-run `python3 tools/exe_coverage.py --clusters 60 --json cov.json` and `python3 tools/build_gap_register.py --from-json --cov cov.json` so the tables and coverage figures move.")
    w("4. Rows tagged `stale-marker` need no decoding: they are comments or doc lines that read OPEN although the answer exists (package WP23).")
    w("")
    w("### Row schema")
    w("")
    w("`id`, `package` (WPnn), `subsystem` (the subsystem the extraction filed it under), `title`, `kind`, `status`, `addresses[]`, `source` (`file:line` of the clearest statement), `also[]`, `evidence`, `next`, `effort` (S one routine / M a few routines or a missing system / L a new system), `impact` (H visible in ordinary play / M at the margin or on some levels / L cosmetic, one-turn ordering, cheat paths, unreached). Kinds: `undecoded` (not read from the exe), `inferred` / `estimated` (a value our code relies on that was reasoned or fitted), `unbuilt` (decoded, not in code), `partial`, `unwired` (a decoded constant declared and never read), `stand-in` (our code substitutes for a routine), `observed-unexplained` (retail behaviour with no explanation), `stale-marker`, `cutcontent`, `nongoal`.")
    w("")
    w("## 1. Totals")
    w("")
    gap_items = [i for i in items if i["kind"] not in ("stale-marker", "nongoal", "cutcontent")]
    ng = [i for i in items if is_nongoal(i)]
    w(f"{len(all_items)} rows in all: **{len(closed_items)} closed**, {len(ng)} marked NON-GOAL (kept for the record), **{len(items) - len(ng)} open** (of which {len([i for i in items if i['kind'] == 'stale-marker' and not is_nongoal(i)])} are stale markers). The tables below list the {len(items)} rows that are not closed.")
    w("")
    w("Rows that are not closed, by kind:")
    w("")
    w("| kind | rows |")
    w("|---|---:|")
    for k, n in kinds.most_common():
        w(f"| {k} | {n} |")
    w("")
    w("| package (priority order) | rows | H | M | L | est. agent-days | suggested agent |")
    w("|---|---:|---:|---:|---:|---:|---|")
    for c, n, ss, who, s, docs in WORK_PACKAGES:
        its = by[c]
        ic = collections.Counter(i.get("impact", "L") for i in its)
        w(f"| {c} {n} | {len(its)} | {ic['H']} | {ic['M']} | {ic['L']} | {effort_days(its):.1f} | {who} |")
    w("")
    w("Agent-days are a rough sum (S 0.1, M 0.35, L 1.0); use them to compare packages, not to schedule. Only a handful of rows are rated H: the gaps that remain are mostly M/L because the visible mechanics were closed first. Packages are ordered by the number and weight of their H/M rows, then by completeness, so WP01-WP09 are the ones a player could notice in a campaign game.")
    w("")
    if cov:
        s = cov["summary"]
        w("## 2. Executable coverage")
        w("")
        w(f"`python3 tools/exe_coverage.py` lists every routine start in D3DPopTB.exe's `.text` (call targets, census rows, function-pointer tables) and checks whether any document or source file cites its address. The three code maps under `docs/engine/unmapped/` are excluded from the scan, because they list every routine by construction.")
        w("")
        w(f"* All routines: **{s['cited']} of {s['routines']} cited ({100*s['cited']/s['routines']:.1f}%)**, {100*s['bytes_cited']/s['bytes']:.1f}% of bytes.")
        w(f"* Game code (everything outside the Win32/CRT/2-D/png/sound/video libraries): **{s['game_cited']} of {s['game_routines']} routines ({100*s['game_cited']/s['game_routines']:.1f}%)**, **{100*s['game_bytes_cited']/s['game_bytes']:.1f}% of bytes**.")
        w("* Caveat: documents also cite popTB.exe addresses (a different numbering), so these figures are upper bounds. \"Cited\" means someone wrote the address down, not that it is decoded.")
        w("")
        w("| subsystem | routines | cited | uncited | bytes | uncited bytes | % routines cited |")
        w("|---|---:|---:|---:|---:|---:|---:|")
        for b, t in sorted(cov["by_bucket"].items(), key=lambda kv: -kv[1]["bytes_none"]):
            w(f"| {b} | {t['n']} | {t['exact']+t['inner']} | {t['none']} | {t['bytes']:,} | {t['bytes_none']:,} | {100*(t['exact']+t['inner'])/t['n']:.0f}% |")
        w("")
        bb = cov["by_bucket"]
        def pc(b, byt=False):
            t = bb.get(b)
            if not t:
                return 0
            return 100 * (t["bytes_cited"] / max(t["bytes"], 1) if byt else (t["exact"] + t["inner"]) / t["n"])
        w(f"Reading it: the simulation (`sim`, `ai`) is {pc('sim'):.0f}% and {pc('ai'):.0f}% cited by routine and {pc('sim', True):.0f}% / {pc('ai', True):.0f}% by bytes, so gameplay code is almost fully mapped. "
          "The row `game (class not in census)` is game-region code the census tables do not classify because it was already documented when they were written; it is cited almost entirely. "
          "The uncited mass is library code (CRT, libpng/zlib, the 2-D draw library, the sound manager, the video decoder) that a Godot build replaces, DirectDraw/D3D device plumbing, IME handling and debug overlays. "
          f"What is left in `ui` and `render` ({bb['ui']['none']} and {bb['render']['none']} routines) is mostly front-end widgets and the D3D batcher; the clusters that matter are listed as WP19 rows. "
          "The `data` and `crt` rows are jump tables and compiler thunks that decode as code.")
        w("")
        w("Largest uncited game clusters (non-library), from the tool:")
        w("")
        w("| range | bytes | routines | subsystem | external callers | what the census says |")
        w("|---|---:|---:|---|---:|---|")
        for c in cov["clusters"][:16]:
            w(f"| `{c['start']}`-`{c['end']}` | {c['bytes']:,} | {c['routines']} | {c['bucket']} | {c['callers']} | {short((c['purposes'] or [''])[0], 90)} |")
        w("")
    w("## 3. Work packages, in priority order")
    w("")
    for c, n, ss, who, s, docs in WORK_PACKAGES:
        its = by[c]
        if not its:
            continue
        ic = collections.Counter(i.get("impact", "L") for i in its)
        ad = collections.Counter(a for i in its for a in i["addresses"] if re.fullmatch(r"0x[0-9a-f]{6}", a))
        w(f"### {c}. {n}")
        w("")
        w(f"{s}")
        w("")
        w(f"* Suggested agent: {who}. Rows: {len(its)} (impact H {ic['H']} / M {ic['M']} / L {ic['L']}); about {effort_days(its):.1f} agent-days.")
        w("* Read first: " + ", ".join(f"`{x}`" for x in docs) + ".")
        if ad:
            w("* Most-cited addresses: " + ", ".join(f"`{a}`" for a, _ in ad.most_common(10)) + ".")
        w("")
        w("| id | kind | I/E | what | status | addresses | source |")
        w("|---|---|---|---|---|---|---|")
        for i in its:
            adr = ", ".join(f"`{a}`" for a in i["addresses"][:3])
            w(f"| {i['id']} | {i['kind']} | {i.get('impact','?')}/{i.get('effort','?')} | {short(i['title'], 100)} | {short(i['status'], 70)} | {adr} | `{i['source']}` |")
        w("")
        cl = [i for i in closed_items if i["package"] == c]
        if cl:
            w(f"Closed in this package ({len(cl)}): " + ", ".join(i["id"] for i in cl) + ". Each carries its reason in `status` and, where a commit closed it, `closed_by` in the JSON.")
            w("")
    w("## 4. Method and limits")
    w("")
    w("* Sources swept: `docs/status.md`, `docs/inferred-audit.md`, `docs/decode-debt.md`, `docs/ai-audit.md`, `docs/history/BLOCKERS.md`, `docs/observed-behaviours.md`, every file under `docs/engine/` and `docs/formats/`, the three code maps, and the marker comments in `sim/`, `render/`, `ui/`, `audio/`, `Main.gd` and `Settings.gd`.")
    w("* The rows from `docs/inferred-audit.md` were carried over unchanged (they were audited the same day); the other rows were extracted section by section and de-duplicated on shared addresses and title overlap. Expect a small number of leftover duplicates.")
    w("* Rows whose status says `unsure-closed` could not be confirmed either way from a grep; check the code before briefing an agent.")
    w("* Unwired constants come from `python3 tools/unwired_consts.py` (a declared `const` or address-annotated `var` that appears nowhere else in production code). It cannot see names built at run time.")
    w("* Executable coverage cannot see an address cited in an unusual form, and a cluster that is cited is not thereby decoded.")
    w("")
    open(out_md, "w", encoding="utf-8").write("\n".join(L) + "\n")


if __name__ == "__main__":
    main()
