# The world simulation

The world consists of 128 × 128 cells. Both axes wrap, so cells 127 and 0
are neighbours. A follower near one edge can reach a tree on the other
side in a few steps. The [route planner](../../native/README.md) takes this
into account, as do searches for nearby followers and spell targets.

## What happens when the ground moves?

A spell that changes the landscape updates the terrain and flags the affected
area. Each [building](../../sim/Buildings.gd) checks the land beneath its
footprint on its next update. The same check handles several spells, including
Land Bridge and Volcano.

The original ground check at `0x00408080` has three possible outcomes.

| Ground beneath the building | Outcome |
|---|---|
| More than five eighths of the footprint lies at or below sea level | The building sinks. |
| A cell differs from the footprint’s mean height by more than 200 raw height units | The building breaks apart. |
| The ground is only slightly uneven | The building draws the disturbed ground back towards level by two units per check. |

Small disturbances gradually disappear beneath an intact hut. This is why
the patch of ground under a building can stay level on a sloping hillside.

The same [terrain check](../../sim/Buildings.gd) applies to the crater
left by [Meteor](../ascension/meteor.md). A hut can collapse when the rim
rises under one side of its footprint.
