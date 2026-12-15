extends RefCounted
# What "resolution WxH" means: the original's own meaning.
#
# The original's windowed 640x480 (cnc-ddraw) is a window whose CLIENT AREA is
# 640x480 screen POINTS, rendering 640x480 pixels; a Retina Mac then shows each
# pixel 2x. Godot with hidpi on counts window sizes in BACKING PIXELS, so the
# same "640x480" became a 320x240-point window (tiny), and sizing it in points
# instead gave a 1280x960-pixel render that picks a different VCONFIG camera
# mode (the camera keys on viewport HEIGHT: Main._rebuild_cam_states) — a
# different focal length, UI scale and panel. So the two quantities are kept
# apart:
#
#   * the RENDER size is exactly WxH (content scale, viewport mode, KEEP) —
#     this is what the camera mode, UI scale and every screenshot see;
#   * the WINDOW is WxH points = WxH*scale backing pixels, shrunk uniformly
#     (aspect preserved, no letterbox) only if the screen cannot hold it.
#
# hidpi stays ON, so the HD/windowed-default path and fullscreen keep their
# crisp text; only an explicitly chosen resolution is rendered 1:1 and
# magnified by the OS, as the original is.

# The window's backing-pixel size for a render resolution `res`, on a display of
# backing `scale`, whose usable area (excluding menu bar, dock and the window's
# title bar) is `usable_pts` points. Pure — tests call this.
static func window_px(res: Vector2i, scale: float, usable_pts: Vector2) -> Vector2i:
	var s: float = maxf(scale, 1.0)
	var fit: float = 1.0
	if usable_pts.x > 0.0 and usable_pts.y > 0.0:
		fit = minf(1.0, minf(usable_pts.x / float(res.x), usable_pts.y / float(res.y)))
	# Points first (whole points: a window cannot be half a point wide on the
	# screen the user measures), then pixels — so 4:3 stays 4:3 to the pixel.
	var wpts := Vector2i(maxi(1, int(floor(res.x * fit))), maxi(1, int(floor(res.y * fit))))
	return Vector2i(int(round(wpts.x * s)), int(round(wpts.y * s)))


# Parse "WxH"; (0,0) when it is not one.
static func parse(res: String) -> Vector2i:
	var wh := res.split("x")
	if wh.size() != 2 or not wh[0].is_valid_int() or not wh[1].is_valid_int():
		return Vector2i.ZERO
	var w := int(wh[0])
	var h := int(wh[1])
	if w < 160 or h < 120:
		return Vector2i.ZERO
	return Vector2i(w, h)


# Make `win` render at `res` and (when windowed) be that many points across.
static func apply(win: Window, res: Vector2i) -> void:
	win.content_scale_mode = Window.CONTENT_SCALE_MODE_VIEWPORT
	win.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_KEEP
	win.content_scale_size = res
	if DisplayServer.window_get_mode() != DisplayServer.WINDOW_MODE_WINDOWED:
		return
	var scr := DisplayServer.window_get_current_screen()
	var s: float = DisplayServer.screen_get_scale(scr)
	var usable := DisplayServer.screen_get_usable_rect(scr)
	# Usable rect is in the same units as window sizes (backing pixels); the
	# title bar (~28 pt) is not part of the client area but does occupy room.
	var upts := Vector2(usable.size) / maxf(s, 1.0) - Vector2(0.0, 40.0)
	var px := window_px(res, s, upts)
	if DisplayServer.window_get_size() != px:
		DisplayServer.window_set_size(px)
		DisplayServer.window_set_position(
			usable.position + (usable.size - px) / 2)
