# The tribal shaman's FIST: curl the right hand's finger bones about the staff's
# axis so the hand closes on it. Shared by prep_shaman_staff.py (which finds the
# axis and the curl's sign in the idle pose and writes them to the rig's json
# sidecar) and bake_unit_vat.py (which re-applies the curl every sample, before
# any `+upright` wrist turn). The retargeted clips leave the finger bones at
# rest, so the grip is ours to pose.
import math
from mathutils import Vector, Matrix

# degrees per joint, base to tip (joint k bends about its own head)
FINGERS = ("Index", "Middle", "Ring", "Pinky")
FINGER_DEG = (70.0, 65.0, 45.0)
THUMB_DEG = (25.0, 30.0, 20.0)


def joint_spec(side="Right", scale=1.0):
    spec = []
    for f in FINGERS:
        for k, d in enumerate(FINGER_DEG, 1):
            spec.append(("%sHand%s%d" % (side, f, k), d * scale))
    for k, d in enumerate(THUMB_DEG, 1):
        spec.append(("%sHandThumb%d" % (side, k), d * scale))
    return spec


def curl(arm, bones, axis_world, sign, spec):
    """Bend each joint (parents first) by sign * degrees about `axis_world`
    (a world-space direction) through its own head."""
    W = arm.matrix_world
    axis = Vector(axis_world).normalized()
    for name, deg in spec:
        try:
            pb = bones[name]
        except KeyError:        # a rig with fewer fingers (the blue shaman has three)
            continue
        mw = W @ pb.matrix
        hw = mw.translation.copy()
        r = Matrix.Rotation(sign * math.radians(deg), 4, axis)
        pb.matrix = W.inverted() @ (Matrix.Translation(hw) @ r @ Matrix.Translation(-hw) @ mw)
        # children read the parent's new pose
        import bpy
        bpy.context.view_layer.update()
