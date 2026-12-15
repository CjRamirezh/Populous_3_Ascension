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

That last case explains why huts tend to stand on flat patches even when
the surrounding terrain is uneven. A test of the boundary should include
exactly five eighths submerged as well as the next cell beyond it.

## Following a turn

The [world](../../sim/World.gd) holds the terrain, [people](../../sim/People.gd)
carry orders and state, and separate routines handle [combat](combat.md)
and [vehicles](decodes/vehicles.md). The [renderer](../rendering.md) projects
their positions onto the screen. A change in camera orientation leaves
their distances and routes unchanged.
