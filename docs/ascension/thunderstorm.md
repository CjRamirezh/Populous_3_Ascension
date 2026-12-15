# Thunderstorm

Thunderstorm stays over the target for 720 turns, about a minute. Clouds
gather for three seconds. Lightning stops during the final four seconds
as the cloud clears.

## Where lightning strikes

Every 24 to 48 turns, roughly two to four seconds, the simulation selects
a random point within four cells of the centre. If a follower, building
or tree lies within three cells of that point, the bolt has a 70% chance
of striking the nearest one. If no target is selected, the process repeats
once with a new point. A second unsuccessful attempt sends the bolt to
the ground at that point.

Each strike uses the impact routine for Lightning. The shockwave can
damage nearby buildings, set trees alight or scorch the ground. Rain
within 4.5 cells shortens the remaining lifetime of fires by two extra
turns on each update.

## Who is at risk?

Lightning from the storm can strike any tribe, including the caster’s own
followers and the shaman herself. Angels and shielded followers are safe.

## Appearance

The cloud and rain share the Hurricane renderer. Here the clouds turn
slowly, without a visible eye, debris or spiral bands. Each lightning
flash marks the position chosen by the simulation.

See the [Thunderstorm simulation](../../sim/ThunderstormSpell.gd),
[storm renderer](../../render/HurricaneFx.gd) and [overview of all six spells](spells.md).
