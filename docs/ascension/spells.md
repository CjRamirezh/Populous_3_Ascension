# The six Ascension spells

The second spell page is available under Ascension rules. Changing the
graphics during a Faithful campaign leaves the available spells unchanged.

| Spell | Effect | Simulation |
|---|---|---|
| Meteor | An impact opens a crater with a raised rim. The molten floor cools over time. | [Terrain and heat](../../sim/MeteorStrike.gd) |
| Hurricane | A moving vortex sweeps followers around a calm eye. | [Wind and rainfall](hurricane.md) |
| Thunderstorm | A stationary rain cloud repeatedly strikes the ground with lightning. | [Strike selection](thunderstorm.md) |
| Blizzard | A whiteout chills nearby followers and coats buildings in frost. | [Cold and exposure](../../sim/BlizzardSpell.gd) |
| Shockwave | The shaman strikes the ground with her staff, throwing nearby followers outwards. | [Impact timing](../../sim/ShockwaveSpell.gd) |
| Sacrifice | The shaman sacrifices herself and nearby followers to damage surrounding enemies and buildings. | [Gathering and release](../../sim/SacrificeSpell.gd) |

## Separating the effect from the rules

The [spell registry](../../sim/CustomSpells.gd) connects each spell to its
casting requirements and charges. The simulation determines the outcome
on a particular turn. The renderer draws the effect at the resulting position.

For example, Meteor changes the heights stored in the world grid. Nearby
buildings then perform their usual [ground checks](../engine/README.md).
The visible glow can change with the graphics settings while the crater
and its consequences remain the same.
