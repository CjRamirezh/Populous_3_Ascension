# Hurricane

Hurricane lasts 300 turns, about 25 seconds. Its centre drifts across the
landscape, so a follower can pass through the strongest winds twice as the
eye moves overhead.

## Where the wind is strongest

| Distance from the centre | Wind |
|---|---|
| 0 to 1.25 cells | The eye is almost calm. Wind speed reaches about 17% of its peak at the edge. |
| 3 cells | Wind speed peaks at the eyewall. |
| 3 to 9 cells | The wind weakens with distance and falls to zero at nine cells. |

Viewed from above, the storm rotates anticlockwise. The wind also draws
objects inwards at 25 degrees to the direction of rotation. The storm
builds over three seconds and weakens over its final five seconds.

## Effects on the village

- **Followers** at the eyewall have roughly a one in twelve chance per turn
  of being lifted. Strong gusts can cause 700 damage on landing. The casting
  shaman, shielded followers and people aboard vehicles are protected.
- **Buildings** can lose a load of wood. At peak wind a hut loses a load
  roughly once every 21 turns on average, about twice as often as other
  vulnerable buildings. Stone monuments withstand the wind.
- **Trees** can lose branches or fall. A felled tree can grow back.
- **Rain** shortens the remaining lifetime of fires within eight cells by
  three extra turns on each update.
- **Lightning** accompanies the thunder. Each flash has a one in four
  chance of producing a damaging strike credited to the caster.

## Appearance

Two cloud layers rotate at different speeds. A clear eye, a ring of dense
cloud and spiralling rain make the wind field visible. Dust and debris
follow the ground beneath the storm. The sky darkens as the camera approaches.

See the [Hurricane simulation](../../sim/HurricaneSpell.gd),
[storm renderer](../../render/HurricaneFx.gd) and [overview of all six spells](spells.md).
