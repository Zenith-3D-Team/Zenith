// Contact shading under loose items (item_cards.gd contact): the soft dark rim round an item where it
// lies on a belt or the ground, as contact_shade.gdshader draws round a building's foot (the debug
// menu's strength and rim width sliders move both). Without it items on belts looked stood
// above the belt rather than on it (owner: "contact shadows for items on belts?").
//
// Hybrid uses one upward quad in the closest belt batch. UV.y is the model mask slot plus one. The
// depth test hides it behind cargo, and the receiver check accepts a flush belt but rejects gaps.
// Mesh mode uses the same placement and vertex format with the legacy decal volume instead: a box round
// the item's footprint reaching down from its base, drawn in the alpha pass as a decal. Each pixel the box
// covers reads the opaque scene's depth there (the copy the cloud shadows already take each frame), and
// darkens it by how far the surface there is outside the item's footprint and how far below its base: so the
// rim lands on whatever is under the item, the belt's surface between its rails (items ride on the rails' top,
// belt_items.gd item_height(), up to a few hundredths of a tile above it) or the ground, and never on the item
// itself. Not in the shadow pass (an alpha-only material casts none), no light of its own.
//
// CUSTOM0: the footprint's centre (x, z) and half size (x, z) in the mesh's units; UV.x the item's base (its
// mesh's lowest point). A pile's copies have none (their item has one), nor has an item hidden (belt_place).
shader_type spatial;
render_mode world_vertex_coords, unshaded, blend_mul, depth_draw_never, cull_back, shadows_disabled, fog_disabled;

#define BELT_IGNORE_VARIANTS
#include "res://shaders/belt_path.gdshaderinc"
#include "res://shaders/ground_height.gdshaderinc"

uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;
uniform sampler2D item_masks : filter_linear, repeat_disable, hint_default_white;
uniform vec2 mask_grid = vec2(16.0, 64.0);
uniform float mask_margin = 0.075;
uniform float mask_range = 0.1;
// Shown (Settings > Graphics > Contact shading; item_cards.gd sets it).
uniform bool on = true;
uniform bool belt_footprint = false;
uniform float footprint_range = 30.0;
// The rim's darkness at the footprint's edge and its falloff (tiles): contact_shade.gdshader's, and the
// debug menu's Contact strength and rim width sliders set both. `strength` scales it for items.
uniform float rim_dark = 0.47;
uniform float rim_falloff = 0.06;
uniform float strength = 0.35;
// Under the item the darkness eases from the rim's to this share of it at the middle (seen where the
// item doesn't cover its footprint: an icon card's clear corners, a gear's teeth).
uniform float inner = 0.30;
// How far past the footprint the rim reaches (tiles; the box's margin, item_cards.gd CONTACT_REACH).
uniform float reach = 0.055;
// A surface this far below the base (tiles) gets the whole rim, gone by gap_gone (the box's depth,
// item_cards.gd CONTACT_DROP); less than min_gap below the base, none (the item itself: a card's own pixels lie at its base).
uniform float gap_full = 0.045;
uniform float gap_gone = 0.11;
uniform float min_gap = 0.008;
// The rim is drawn while a pixel covers less than fade_from tiles, gone past fade_to (tighter than
// buildings' AoZoom.RIM_FULL/RIM_GONE: an item is ~0.3 tiles across and its 0.06-tile rim vanishes
// past ~20 px/tile; item_cards.gd CONTACT_FADE_FROM, CONTACT_FADE_TO).
uniform float fade_from = 0.025;
uniform float fade_to = 0.05;
uniform bool use_anchor = false;
uniform vec3 anchor_pos = vec3(0.0);
uniform float anchor_fade_from = 20.0;
uniform float anchor_fade_to = 32.0;
// The profile is on-screen (sRGB) darkness; the multiply is in linear light (contact_shade.gdshader).
uniform float profile_gamma = 2.2;
// Tilt-invariant pixel scale + outer taper that avoids packed-neighbor double-darkening (--item-contact-decal=old: false).
uniform bool tilt_invariant = true;

varying flat float footprint_fade;
varying flat vec2 origin_xz; // item origin, stable even far from the world origin
varying flat vec3 axes;    // its turn (cos, sin) and scale
varying flat vec4 rect;    // CUSTOM0
varying flat float cam_px; // tilt-invariant world tiles per screen pixel at the item
varying vec3 receiver;     // world xz and the base height over this part of the belt

void vertex() {
	bool hide = !on || (belt_footprint && footprint_range <= 0.0);
	footprint_fade = 0.0;
	vec3 o = vec3(0.0);
	vec3 ax = vec3(1.0, 0.0, 0.0);
	if (!hide) {
		o = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
		ax = (MODEL_MATRIX * vec4(1.0, 0.0, 0.0, 0.0)).xyz;
		if (belt_base >= 0) {
			if (belt_tex == 2 && f3d_v2_fast_fetch > 0.5) {
				vec3 local_v = VERTEX;
				vec2 cs;
				int uid20;
				if (!v2_place_slot_fast(belt_base + INSTANCE_ID, f3d_belt_item_yaw, BELT_PILE_TURN, true, o, cs, uid20)) {
					hide = true;
				} else {
#ifndef BELT_NO_VIEW_CULL
					if (o.x < f3d_item_view_rect.x || o.x > f3d_item_view_rect.z || o.z < f3d_item_view_rect.y || o.z > f3d_item_view_rect.w) {
						hide = true;
					} else
#endif
					{
						ax = vec3(cs.x, 0.0, -cs.y);
						VERTEX = vec3(ax.x * local_v.x - ax.z * local_v.z, local_v.y, ax.z * local_v.x + ax.x * local_v.z) + o;
					}
				}
			} else if (belt_is_pile_copy(INSTANCE_ID)) {
				// A pile's copy: its item, under it, has the rim.
				hide = true;
			} else {
				vec3 local_v = VERTEX;
				belt_place(o, ax, INSTANCE_ID);
				if (o == vec3(0.0)) {
					hide = true;
				} else {
					// One call per vertex: belt_place turned (1, 0, 0) to (c.x, 0, -c.y) and placed (0, 0, 0) at o.
					VERTEX = vec3(ax.x * local_v.x - ax.z * local_v.z, local_v.y, ax.z * local_v.x + ax.x * local_v.z) + o;
				}
			}
		} else if (belt_base == -2) {
			if (INSTANCE_CUSTOM.x >= 64.0 || f3d_belt_clock < INSTANCE_CUSTOM.w || v2_far_owns(o.xz)) {
				hide = true;
			}
#ifndef BELT_NO_VIEW_CULL
			if (!hide && (o.x < f3d_item_view_rect.x || o.x > f3d_item_view_rect.z
					|| o.z < f3d_item_view_rect.y || o.z > f3d_item_view_rect.w)) {
				hide = true;
			}
#endif
		}
	}
	float v_cam_px = fade_to;
	if (!hide && belt_footprint) {
		// Fade once per quad, including subpixel rims when the camera zooms far out.
		float dist = use_anchor ? length(o.xz - anchor_pos.xz) : length(o - INV_VIEW_MATRIX[3].xyz);
		float clip_w = (PROJECTION_MATRIX * (VIEW_MATRIX * vec4(o, 1.0))).w;
		v_cam_px = 2.0 * clip_w / max(abs(PROJECTION_MATRIX[0][0]) * VIEWPORT_SIZE.x, 0.001);
		hide = dist >= footprint_range || clip_w <= 0.0 || v_cam_px >= fade_to;
		if (!hide) {
			footprint_fade = (1.0 - smoothstep(footprint_range * 0.5, footprint_range, dist))
					* (1.0 - smoothstep(fade_from, fade_to, v_cam_px));
		}
	} else if (!hide) {
		// Horizontal pixel scale perpendicular to the view ray (tiles per pixel): invariant to camera tilt.
		vec4 c0 = PROJECTION_MATRIX * VIEW_MATRIX * vec4(o, 1.0);
		vec4 c1 = PROJECTION_MATRIX * VIEW_MATRIX * vec4(o + INV_VIEW_MATRIX[0].xyz, 1.0);
		float tile_px = (c0.w > 0.0 && c1.w > 0.0) ? length((c1.xy / c1.w - c0.xy / c0.w) * VIEWPORT_SIZE * 0.5) : 0.0;
		v_cam_px = tile_px > 1.0e-4 ? (1.0 / tile_px) : fade_to;
		if (use_anchor) {
			hide = length(o.xz - anchor_pos.xz) >= anchor_fade_to;
		} else {
			// Past fade_to (tiles a pixel across the view) the rim is gone: no box, so a far view runs no pixels.
			hide = c0.w <= 0.0 || c1.w <= 0.0 || tile_px * fade_to < 1.0;
		}
	}
	if (hide) {
		VERTEX = vec3(0.0);
		axes = vec3(1.0, 0.0, 1.0);
		origin_xz = vec2(0.0);
		rect = CUSTOM0;
		cam_px = fade_to;
		receiver = vec3(0.0);
	} else {
		float s = max(length(ax.xz), 1.0e-4);
		// Follow the deck's vertex height on slopes, with the same single terrain lookup.
		float h = ground_h(belt_footprint ? VERTEX.xz : o.xz);
		VERTEX.y += h;
		// (cos, sin) of the turn: belt_place turns x to (c, 0, -s).
		axes = vec3(ax.x / s, -ax.z / s, s);
		origin_xz = o.xz;
		rect = CUSTOM0;
		cam_px = v_cam_px;
		receiver = vec3(VERTEX.x, o.y + h + UV.x * s, VERTEX.z);
	}
}

void fragment() {
	// Legacy ground-projected pixel size (computed before any discard so quad derivatives stay valid).
	float legacy_px = max(length(dFdx(receiver.xz)), length(dFdy(receiver.xz)));
	// Tilt-invariant pixel scale avoids low-pitch dFdy foreshortening that prematurely faded/blurred rims.
	float px = (belt_footprint || tilt_invariant) ? cam_px : legacy_px;
	float fade = 1.0;
	if (belt_footprint) {
		fade = footprint_fade;
	} else if (use_anchor) {
		float ad = length(origin_xz - anchor_pos.xz);
		if (ad >= anchor_fade_to) {
			discard;
		}
		fade = 1.0 - smoothstep(anchor_fade_from, anchor_fade_to, ad);
	} else {
		if (px >= fade_to) {
			discard;
		}
		fade = 1.0 - smoothstep(fade_from, fade_to, px);
	}
	float depth = texture(depth_texture, SCREEN_UV).r;
	vec4 wp = INV_VIEW_MATRIX * (INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, depth, 1.0));
	vec3 pos = wp.xyz / wp.w;
	float gap = receiver.y - pos.y;
	if (gap < min_gap || gap >= gap_gone) {
		discard;
	}
	// Back into the item's own frame (belt_path.gdshaderinc's turn, undone), in its mesh's units.
	vec2 w = (pos.xz - origin_xz) / axes.z;
	vec2 local = vec2(axes.x * w.x - axes.y * w.y, axes.y * w.x + axes.x * w.y) - rect.xy;
	vec2 half_size = max(rect.zw, vec2(0.01));
	float d;
	if (belt_footprint && UV.y > 0.5) {
		// Use the actual projected triangles, including holes and separate pieces.
		float slot = round(UV.y) - 1.0;
		vec2 cell = vec2(mod(slot, mask_grid.x), floor(slot / mask_grid.x));
		vec2 st = 0.5 + 0.5 * local / (rect.zw + vec2(mask_margin));
		vec2 texel = clamp(st * mask_grid.y, vec2(0.5), vec2(mask_grid.y - 0.5));
		vec2 at = (cell * mask_grid.y + texel) / vec2(textureSize(item_masks, 0));
		d = textureLod(item_masks, at, 0.0).r * mask_range * axes.z;
	} else {
		float corner = min(half_size.x, half_size.y) * (belt_footprint ? 1.0 : 0.5);
		vec2 q = abs(local) - (half_size - vec2(corner));
		d = (length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - corner) * axes.z;
	}
	if (d >= reach) {
		discard;
	}
	float dd = max(d, 0.0);
	float rim;
	if (belt_footprint) {
		// One smooth fade over the available slat. Applying the box's exponential as well
		// left almost all of a packed plate's visible contact in the first filtered pixel.
		float width = clamp(rim_falloff, 0.0001, reach);
		rim = rim_dark * (1.0 - smoothstep(0.0, width, dd));
	} else {
		float eff_falloff = min(rim_falloff, reach * 0.55);
		float k = max(max(eff_falloff, px * 0.7), 0.0001);
		float outer_taper = 1.0 - smoothstep(tilt_invariant ? 0.0 : reach * 0.5, reach, dd);
		rim = rim_dark * (eff_falloff / k) * exp(-dd / k) * outer_taper;
	}
	// Inside the footprint: the rim's darkness at the edge, easing to `inner` of it at the middle.
	float mid = min(half_size.x, half_size.y) * axes.z;
	rim *= d < 0.0 ? mix(1.0, inner, clamp(-d / max(mid, 0.01), 0.0, 1.0)) : 1.0;
	// A flush deck must get full contact strength even at zero gap.
	float gap_enter = (!belt_footprint && tilt_invariant) ? smoothstep(min_gap, min_gap + 0.012, gap) : 1.0;
	float dark = rim * strength
		* gap_enter
		* (1.0 - smoothstep(gap_full, gap_gone, gap))
		* fade;
	ALBEDO = vec3(pow(1.0 - clamp(dark, 0.0, 0.38), profile_gamma));
}
