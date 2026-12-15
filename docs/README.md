# Inside Populous: Ascension

Why does the horizon flatten as the camera zooms out? Why can a temple
stand empty when the tribe has enough mana to train a preacher?
These notes trace the behaviour of the original game and its implementation in Godot.

## Playing Ascension

- [Graphics settings](ascension/settings.md) and [model comparisons](ascension/README.md)
- [The six additional spells](ascension/spells.md), including how to enable them
- [Building costs and original spell charges](reference-gamedata.md)

## Inside the engine

| Topic | What happens during play |
|---|---|
| [Terrain and buildings](engine/README.md) | How a hut responds when the ground beneath it moves |
| [Combat](engine/combat.md) | How health affects damage and how animations determine the interval between blows |
| [Computer players](formats/ai-computer-player.md) | How tribes choose between competing tasks |
| [Training on level 7](engine/decodes/ai_train_pace.md) | What triggers the warning about invisible enemies |
| [Boats and airships](engine/decodes/vehicles.md) | Who steers and where passengers can disembark |
| [Pathfinding](../native/README.md) | How routes are calculated and checked |
| [Rendering](rendering.md) | Why a flat map looks round |
| [Sound and music](audio.md) | How the game chooses the next drum passage |

## Research and development

- [Level headers and AI scripts](formats/README.md)
- [Reverse engineering](decoding-method.md) and [community research](community-tools.md)
- [Testing and campaign results](testing.md)
- [Building from source](../README.md#running-from-source), [reporting bugs](../README.md#reporting-bugs) and [contributing](../CONTRIBUTING.md)

The documentation in this directory is available under [CC0](LICENSE).
