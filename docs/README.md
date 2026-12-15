# Inside Populous: Ascension

Why does the horizon flatten as the camera zooms out? How does a tribe
decide when to train a preacher? These notes trace what happens on screen
back to the game files, the original executable and the Godot implementation.

## Understanding the original game

- [Research methods](decoding-method.md) explains how to distinguish a measured result from an inference and how to check a finding.
- [File formats](formats/README.md) follows a level from its header to a running AI script.
- [Community tools](community-tools.md) describes the contributions of model extractors, editors and community research.
- [Buildings and spells](reference-gamedata.md) summarises the community reference tables.

## Inside the engine

| Topic | What happens during play |
|---|---|
| [Terrain and buildings](engine/README.md) | Why a hut can survive a small change in ground height but collapse beside a crater |
| [Combat](engine/combat.md) | How an encounter becomes a melee and how health affects a blow |
| [Computer players](formats/ai-computer-player.md) | How a scripted order competes with the tribe’s other tasks |
| [Training on level 7](engine/decodes/ai_train_pace.md) | Why the first preacher can arrive at different times |
| [Boats and airships](engine/decodes/vehicles.md) | Who steers a vehicle and how a passenger disembarks |
| [Pathfinding](../native/README.md) | How the C++ route planner is checked against GDScript |
| [Rendering and sound](rendering.md) | How a flat map appears curved and how sound follows the action |

## Developing Ascension

- [Models and animation](ascension/README.md) covers the building and follower artwork, animation timing and comparisons between editions.
- [Spell design](ascension/spells.md) describes all six additional spells, with detailed notes on Hurricane and Thunderstorm.
- [Graphics settings](ascension/settings.md) describes the controls under **Esc → Options → Ascension**.

## Testing and contributing

[Campaign testing](testing.md) covers victory conditions, progression and
AI behaviour across 37 levels. For a reproducible example, see the
[build instructions](../README.md#running-from-source) and
[bug reporting guide](../README.md#reporting-bugs).

Read the [contribution guide](../CONTRIBUTING.md) before submitting changes.
The documentation in this directory is available under [CC0](LICENSE).
