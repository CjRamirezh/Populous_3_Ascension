# Building costs and spell charges

## Construction

A full load of wood is 100 units in the game files. The table gives the
number of loads needed to build each structure from the player’s building
panel. Vehicles require additional wood once the yard is complete.

| Building | Loads | Purpose |
|---|---:|---|
| Small Hut | 3 | Houses followers and produces braves |
| Guard Tower | 5 | Extends the view of the surrounding land |
| Temple | 8 | Trains preachers |
| Spy Training Hut | 8 | Trains spies |
| Warrior Training Hut | 8 | Trains warriors |
| Firewarrior Training Hut | 8 | Trains firewarriors |
| Boat House | 5 | Builds boats for four extra loads each |
| Balloon Hut | 11 | Builds airships for three extra loads each |
| Guard Post | 0 | Marks a position for followers to guard |

For example, a Boat House and the first boat require nine loads in total.
See [boats and airships](engine/decodes/vehicles.md) for passenger limits.

## Original spells

The table lists spells with a standard mana cost in the original game
constants. The level determines which spells are available. Right-clicking
a spell in the panel switches charging on or off. Disabling one spell
leaves more mana available to the others.

| Spell | Mana per charge | Maximum charges |
|---|---:|---:|
| Blast | 10,000 | 4 |
| Convert | 10,000 | 4 |
| Ghost Army | 18,000 | 4 |
| Swarm | 40,000 | 4 |
| Invisibility | 50,000 | 4 |
| Magical Shield | 60,000 | 4 |
| Land Bridge | 70,000 | 4 |
| Lightning | 80,000 | 4 |
| Hypnotism | 85,000 | 3 |
| Tornado | 90,000 | 3 |
| Swamp | 100,000 | 3 |
| Flatten | 125,000 | 3 |
| Earthquake | 175,000 | 2 |
| Erosion | 210,000 | 2 |
| Firestorm | 400,000 | 2 |
| Angel of Death | 510,000 | 1 |
| Volcano | 800,000 | 1 |

The [six Ascension spells](ascension/spells.md) recharge on separate timers.

The figures come from the converted building records and game constants
used by [BuildingTypes](../sim/BuildingTypes.gd) and
[SpellCharges](../sim/SpellCharges.gd).
