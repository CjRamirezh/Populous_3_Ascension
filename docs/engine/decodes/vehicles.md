# Boats and airships

The first occupant steers. The vehicle follows the next point on that
follower’s route, with the remaining occupants carried as passengers.
This explains why checking the driver’s order is useful when a boat
appears to have stopped moving.

| Property | Boat | Airship |
|---|---|---|
| Building | Boat House | Balloon Hut |
| Capacity including the driver | 5 | 2 |
| Wood required in engine units | 400 | 300 |
| At the end of its life | Sinks on water or breaks up on land | Rises and bursts |

The original vehicle record belongs to object type 4. Each subtype has
a 23-byte entry at `0x5a7938 + 23 × subtype`. The update routine starts at
`0x00463780`. Its position uses 512 units per map cell.

## Crossing water

A walking route can lead from a beach into a boat. The first passenger
to board an empty boat claims it for that tribe. Once the route returns
to land, the boat needs a suitable shore cell before anyone can disembark.
A route across the sea can therefore fail at its destination even if the
boat can reach the coast.

An empty, stationary vehicle also loses one point of health per turn.
An abandoned boat can disappear without an attack. Compare a stationary
empty boat with an occupied one when testing this behaviour.

See the [route planner](../../../sim/RoutePlanner.gd) and
[vehicle simulation](../../../sim/Vehicles.gd).
