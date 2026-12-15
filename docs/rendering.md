# Why a flat world looks round

Try zooming out until the horizon flattens. The landscape has stayed put.
The change comes from the way the camera draws distant points.

## Drawing the horizon

The [world grid](engine/README.md) wraps in both directions. The renderer
first chooses the copy of each position nearest the camera’s focus. With
a map width of 128 cells, the visible coordinates extend 64 cells either
side of that focus. This keeps the join on the far side of the world as
the camera moves.

The [projection](../render/GlobeMesh.gd) then lowers distant points by an
amount proportional to the square of their distance. At the same zoom,
a point twice as far away drops four times as much.

| Original camera view | Curvature coefficient |
|---|---:|
| Close | 58,800 |
| Normal | 46,000 |
| Overhead | 0 |

The coefficients come from the original camera data. In engine units,
the drop is the whole-number part of distance squared times the coefficient
divided by 2³². A coefficient of zero gives a flat overview. The projection
also applies to the bases of models and effects so they stay on the ground.

## Sound and music

The [sound event system](../audio/SoundEvents.gd) connects game events to
sound effects. The [music director](../audio/MusicDirector.gd) selects a
drum bank at the start of a level and plays one drum passage at a time.
The next selection happens when the current passage finishes. Listening
across a transition helps distinguish a change of passage from another
instrument joining a track already in progress.
