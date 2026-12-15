# Models and animation

Open **Esc → Options → Ascension → Viewer** to compare an original model
with its Ascension counterpart. The views share the same angle and zoom,
so the silhouette, scale and tribe colours can be checked together.

## Buildings

The [model renderer](../../render/AscensionModels.gd) selects the replacement
for each building type and tribe. A dwelling’s footprint still comes from
the simulation. A roof can extend beyond the walls without making the hut
occupy more cells or changing where followers can walk.

Each tribe’s [crest](../../ascension/emblems/README.md) appears on the wall
panels of its dwellings.

## Followers

A 3D follower uses the same position, facing and animation frame as the
original sprite. During preparation, each pose is stored as a row of vertex
positions in a texture. The [unit renderer](../../render/UnitModels.gd)
selects the row for the current pose and blends towards the next one between
turns. A held pose, such as a pause during worship, suspends that blend.

Switching graphics while a brave is praying preserves the exact point
in the gesture. If a 3D animation is unavailable, the original sprite
continues the action.
