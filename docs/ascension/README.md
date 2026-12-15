# Models and animation

Open **Esc → Options → Ascension → Viewer** to compare an original model
with its Ascension counterpart. The views share the same angle and zoom,
so the silhouette, scale and tribe colours can be checked together.

## Buildings

The [model renderer](../../render/AscensionModels.gd) selects the replacement
for each building type and tribe. A dwelling’s footprint still comes from
the simulation. A roof can extend beyond the walls without making the hut
occupy more cells or changing where followers can walk.

The [tribe crests](../../ascension/emblems/README.md) are applied to wall
panels during model preparation. When comparing a replacement with the
original, check the entrance and ground contact as well as the roofline.
A misplaced entrance becomes particularly visible when a follower goes inside.

## Followers

A 3D follower uses the same position, facing and animation frame as the
original sprite. During preparation, each pose is stored as a row of vertex
positions in a texture. The [unit renderer](../../render/UnitModels.gd)
selects the row for the current pose and blends towards the next one between
turns. A held pose, such as a pause during worship, suspends that blend.

This gives a useful comparison test. Switch graphics while a brave is
praying. The model should continue at the same point in the gesture, even
if the camera has moved. Where a replacement clip is unavailable, the
sprite can still represent the action.

See [graphics settings](settings.md) for individual controls and
[spell design](spells.md) for effects that also change gameplay.
