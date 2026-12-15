# Reference: Canonical Game Data (popre wiki)

Source: https://wiki.popre.net — harvested 2026-07-26.
Facts below are only what the wiki pages state. Fields the pages do not
specify are marked **unknown**. Machine-readable version: `data/GameData.gd`.

## Buildings

| Building | Wood | Footprint | Function |
|---|---:|---|---|
| Hut | 3 | 3 × 3 | Dwelling/breeding building. Holds up to 5 followers; breeds braves; occupants generate extra mana. |
| Warrior Training Hut | 8 | 3 × 3 | Trains warriors — strongest unit by raw strength. First training hut given in the campaign. |
| Firewarrior Training Hut | 8 | 4 × 4 | Trains braves into firewarriors. |
| Spy Training Hut | 8 | 2 × 2 | Trains braves/followers into spies. Smallest building after the guard tower. |
| Temple (Preacher Hut) | 8 | 4 × 3 | Trains braves/followers into preachers. Training costs mana. |
| Guard Tower | 5 | 1 × 1 | Early-warning post; reveals nearby enemies (even invisible ones) on the minimap. |
| Guard Post | 0 | 1 × 1 | Guard/patrol marker; Ctrl-click chains posts into patrol routes. Invisible to other players. |
| Boat Hut | 5 | 3 × 3 | Braves build/operate boats — up to 5 braves, one boat each. Must sit adjacent to water. |
| Balloon Hut | 11 | 5 × 4 | Braves build balloons (3 wood per balloon). Largest building in the game. |
| Magical Prison | N/A — not player-buildable | 3 × 3 | Traps a Shaman at game start; freed Shaman reincarnates there. Empty prisons act as walls. |

### Building details

- **Hut** — breeding: base spawn times level 1/2/3 = 4000/3000/2000; occupant
  multipliers 1/2/3 occupants = 1.0×/1.5×/2.0×; empty huts still breed.
  Upgrades: 2 stages (3 levels total), driven by braves delivering wood to the
  entrance; red bar = upgrade progress, green bar = breeding progress.
  Garrisoned firewarriors shoot out; shamans can cast from inside; occupants
  are hidden from enemies. Mana: occupants generate more mana (values not
  stated on the wiki).
- **Warrior Training Hut** — explicitly does *not* produce mana. Training
  time/method/capacity: unknown. Upgrades: unknown.
- **Firewarrior Training Hut** — training duration unknown; mana and upgrades
  unknown. Needs relatively large space; cost comparable to Warrior Hut.
- **Spy Training Hut** — training time, mana, upgrades: unknown.
- **Temple** — generates no mana and houses no population; training preachers
  *requires* mana. Footprint one square longer than a hut, which mis-aligns
  surrounding huts. Upgrades: unknown.
- **Guard Tower** — can be placed anywhere (can seed a new settlement).
  Occupant effects: shaman/firewarrior/preacher get increased range; brave
  extends look-out range; warrior can call for help (B); spy unmasks enemy
  spies and hides nearby buildings/followers from worldview. High ground
  extends ranges. Mana/upgrades: unknown.
- **Guard Post** — free, placeable anywhere, owner-only visibility. Ctrl+Alt
  gives the same patrol effect without the structure; delete with
  Shift + right-click. No training; mana/upgrades: unknown.
- **Boat Hut** — construction submerges the adjacent water section for boat
  deployment. "Terribly vulnerable" to Flatten/Erode due to coastline spot.
  Mana/upgrades: unknown.
- **Balloon Hut** — balloon can be deployed anywhere on flat land.
  Mana/upgrades: unknown.
- **Magical Prison** — the only stone structure: fireproof, survives land
  sinking. Appears in campaign level 15 and UW "Prisons"; absent from official
  multiplayer maps. Imprisoned Shaman cannot be selected or cast.

## Spells

| Spell | Mana cost | Max charges | Range | Duration | Incantation | Effect |
|---|---:|---:|---:|---|---|---|
| Blast | 10,000 | 4 | 6 | N/A | "Ta-ka" | Kills most followers in one hit (not warriors/shamans); direct hits throw enemies forward; can be angled to knock units toward water. |
| Convert | 10,000 | 4 | 16 | 3 s | "Tsunama" | Converts wildmen to braves (groups work best). Cannot convert enemy tribesmen — that needs preachers. |
| Swarm | 40,000 | 4 | 12 | 15 s | "Wunaga" | Scatters enemy followers in panic; ejects occupants from boats, balloons, and guard towers. Kills ghosts instantly in MP (except shaman ghosts). |
| Landbridge | 70,000 | 4 | 10 | 5 s | "Tuscatsi" | Raises ocean floor to connect landmasses; also ramps up cliffs / joins hills. Cast shore-to-shore; fails mid-ocean. |
| Lightning | 80,000 | 4 | 12 | Instant | "Shoka" | Kills any follower in one shot (unless shielded); sets huts on fire (1 wood damage). Splash comparable to Blast; impact delayed by distance. |
| Tornado | 90,000 | 3 | 8 | 17 s | "Cheenak" | Twister that levels whole structures on a direct cast (ranged/autocast is weak). Scattered wood is not consumed — it drops along the path. |
| Swamp | 100,000 | 3 | 8 | 10 deaths | "Othenga" | Instant-kills followers entering it; expires after 10 kills. Blocks paths / stone-head worship. |
| Earthquake | 175,000 | 2 | 8 | 5 s | "Lakaii" | Sinks/breaks huts, opens lethal lava faults; land-only. Low ground: spreads lava, can crater water. High ground: large depressions instead. |
| Erode | 210,000 | 2 | 8 | 5 s | "Da-sanko" | Fast-forwards weathering: sinks buildings into water, smooths ravines, roughens terrain to collapse huts. |
| Firestorm | 400,000 | 2 | 8 | 20 s | "Tu-maga" | Rains fireballs, killing enemies (not caster's followers) and destroying up to 4 huts; panicking victims spread damage. Can kill an Angel of Death. Very weak vs towers. |

### Spell notes

- Charging behaviour beyond the listed max-charge counts is not stated on the
  wiki for any spell (**unknown**).
- **Blast** — one of the most-used spells; homing casts follow clicked targets
  and bounce forward; cheap enough to enable the "Blast Trick"; can accelerate
  friendly followers/shamans/vehicles.
- **Lightning** — does not hurt the casting shaman; reduced splash vs
  friendlies; strong vs guard towers and shamans; can deflect enemies into
  water.
- **Earthquake** — called probably the most widely-used destruction spell;
  common in rushes; units in lava can escape via Blast; Volcano's smaller
  counterpart.
- **Swamp** — own swamps deletable via shift+click (wiki ambiguous on which
  mouse button); removed if land sinks, lava touches, or a shaman reincarnates
  on the spot. Ghost Army units die on contact without adding to the kill
  count. In the WotG co-op campaign swamps damage rather than instant-kill.
- **Landbridge** — enables "Sidedoor" attacks; can save a drowning shaman;
  tricks: Mid Flatten, Hill Making Glitch.
- **Tornado** — colour varies by terrain (brown land / blue water / orange
  lava); firewarriors can attack while airborne; sustained Blasts drain an
  enemy tornado's health.
- **Erode** — more expensive than Landbridge (which enemies can cheaply
  rebuild with); Flatten is the wider, 3-shot alternative.
- **Convert** — AI opponents have an enhanced convert range beyond the
  player's.
