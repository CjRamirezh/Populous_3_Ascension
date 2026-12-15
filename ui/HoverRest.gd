extends RefCounted
#
# The engine's hover REST counter — what decides when a world thing's info
# popup opens on hover (docs/formats/building-info-popup.md 7.5.6).
#
# popTB FUN_0045c390 / D3D FUN_0044d0c0, the help tip for a THING, run once per
# DRAWN frame from the in-game frame (popTB 0x464234 -> 0x469020 -> 0x4690dc /
# 0x4690ff; D3D the same shape):
#
#   if tips off ([0x67c2f0] / D3D [0x684218]) or no thing: return
#   if kind == 4 and thing == last:                       ; same thing as before
#       if thr == 0: thr = max(measured_fps, 12)          ; [0x575658], latched ONCE
#       if count < thr: count += 1; return                ; still resting
#       if text empty: return
#       draw the tip                                      ; [0x683775] = 1
#       if count == thr: count += 1; call 0x4163f0        ; F(1, 0): open the POPUP
#   else:                                                 ; a different thing
#       kind = 4; last = thing; build its text; if text: count = 0
#
# and FUN_0045a370 (0x46423e, after the dispatch every frame) wipes kind, last
# and count whenever nothing at all was hovered. So the popup opens on the SAME
# frame the help tip first appears, thr + 1 frames after the pointer first
# lands on the thing — about one second at any frame rate >= 12 — exactly once
# per rest. Moving the pointer does not restart it; a change of the thing under
# it (another thing, bare ground, the panel, nothing) does.
#
# `step()` is that per-frame body; it returns true on the one frame the popup
# opens. The key is whatever names "the thing" (OURS: the popup subject).

var threshold := 0          # [0x575658]: 0 until first needed, then max(fps, 12)
var key = null              # [0x68477d] with kind [0x684779] == 4
var count := 0              # [0x684787]


func step(key_now, measured_fps: float) -> bool:
	if key_now == null:
		reset()
		return false
	if key == null or key_now != key:
		key = key_now
		count = 0
		return false
	if threshold == 0:
		threshold = maxi(int(measured_fps), 12)
	if count < threshold:
		count += 1
		return false
	if count == threshold:
		count += 1
		return true
	return false


func reset() -> void:
	key = null
	count = 0


# Not modelled: FUN_00406570 (CREATE of a building or shape popup by any route,
# e.g. the right-click query) sets count = thr + 1, so the rest never re-opens a
# popup that is already up. Main gets the same result by ignoring a rest that
# fires on the subject already shown.
