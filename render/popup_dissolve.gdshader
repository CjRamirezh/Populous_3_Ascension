shader_type canvas_item;
//
// The info popup's popTB dissolve (ui/PopupDissolve.gd): FUN_00416110 blits the
// popup (painted into a private W x H surface at (0,0)) to the screen only where
// the mask bit is SET - so outside the W x H box nothing is drawn either, which
// is how the +28 overflow of a not-mine two-row popup is clipped for those
// frames. `mask` is an R8 image, one texel per mask pixel (255 = drawn); the
// mask pixel is `px` screen pixels wide (the popup's design scale).

uniform sampler2D mask : filter_nearest, repeat_disable;
uniform vec2 origin = vec2(0.0);   // viewport pixel of the box's top-left
uniform float px = 1.0;            // screen pixels per mask pixel
uniform vec2 msize = vec2(1.0);    // W, H of the mask
uniform bool active = false;

void fragment() {
	if (active) {
		vec2 m = floor((FRAGCOORD.xy - origin) / px);
		if (m.x < 0.0 || m.y < 0.0 || m.x >= msize.x || m.y >= msize.y) {
			discard;
		}
		if (texelFetch(mask, ivec2(m), 0).r < 0.5) {
			discard;
		}
	}
}
