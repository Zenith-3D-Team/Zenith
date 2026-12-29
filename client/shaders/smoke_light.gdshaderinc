// How much of noon's light falls on smoke, which no light of the scene reaches (it is unshaded): what the night leaves
// (scene_light.gd, linear, a channel at a time) and what lamps bring back. With Factorio's circles (f3d_lamp_ground) a
// puff over a lamp has its day back like the ground under it, however high it is: Factorio's smoke is flat on the
// picture. With the older map a lamp's light thins out with the height. Include after lamp_light.gdshaderinc.
vec3 smoke_light(vec3 left, vec3 at) {
	if (min(left.x, min(left.y, left.z)) >= 0.95) {
		return left;
	}
	if (f3d_lamp_tint.w > 0.5) {
		return min(left + lamp_ground_light(at.xz) / max(f3d_lamp_day.w, 0.001), vec3(1.0));
	}
	return min(left + lamp_light_sample(at.xz) * 0.6 / (1.0 + max(at.y, 0.0) * 0.42), vec3(1.0));
}
