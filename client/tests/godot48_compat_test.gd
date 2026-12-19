extends SceneTree
## Verifies the Godot 4.8 runtime features Zenith uses and the switches that keep the old behaviour:
## - Screen-Space Contact Shadows (`--item-contact=sscs|mesh|off`, `Visuals.sscs_active()`, `Looks`)
## - Multi-Bounce AO (`--ao-multibounce=off`, `Visuals.configure_ao_multibounce`)
## - Zero-alloc raycasts (`--raycast-into=off`, `AimPick.physics_raycast_into`, `CameraRig.ray_physics`)
## - Texture mip streaming bridge (`TextureStream48`, `--tex-mip-stream=off`)
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/godot48_compat_test.gd

const Switches := preload("res://scripts/switches.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const Looks := preload("res://scripts/world/looks.gd")
const SunShadows := preload("res://scripts/world/sun_shadows.gd")
const ContactShade := preload("res://scripts/world/contact_shade.gd")
const ItemCards := preload("res://scripts/world/item_cards.gd")
const TextureStream48 := preload("res://scripts/world/texture_stream_48.gd")

var _fails := 0


class MockSpace48 extends RefCounted:
	var into_calls := 0
	var fallback_calls := 0
	var should_hit := true
	var seen_results: Array = []

	func intersect_ray_into(_query: PhysicsRayQueryParameters3D, result: RefCounted) -> bool:
		into_calls += 1
		seen_results.append(result)
		if not should_hit:
			return false
		result.set(&"position", Vector3(1.0, 2.0, 3.0))
		result.set(&"normal", Vector3.UP)
		result.set(&"collider_id", 42)
		result.set(&"collider_shape", 1)
		result.set(&"collider_face_index", 7)
		return true

	func intersect_ray(_query: PhysicsRayQueryParameters3D) -> Dictionary:
		fallback_calls += 1
		if not should_hit:
			return {}
		return {
			"position": Vector3(4.0, 5.0, 6.0),
			"normal": Vector3.FORWARD,
			"collider_id": 99,
			"shape": 2,
			"face_index": 3,
		}


## A writable stand-in for PhysicsIntersectRayResult3D (read-only from GDScript) for MockSpace48 to fill.
class WritableRayResult extends RefCounted:
	var position: Vector3 = Vector3.ZERO
	var normal: Vector3 = Vector3.ZERO
	var collider_rid: RID = RID()
	var collider_id: int = 0
	var collider: Object = null
	var collider_shape: int = 0
	var collider_face_index: int = 0


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


func _test_switches() -> void:
	for flag: String in ["--item-contact", "--item-contact-decal", "--contact-rim", "--contact-shade-nature", "--ao-multibounce", "--raycast-into", "--tex-mip-stream"]:
		_check(Switches.REGISTRY.has(flag) and Switches.is_known(flag), "%s registered in Switches" % flag)


func _test_sscs_and_ao() -> void:
	_check(ClassDB.class_has_method(&"Light3D", &"set_allow_contact_shadows"), "Godot 4.8: Light3D has contact shadows")

	Switches.set_test_args(PackedStringArray())
	_check(Visuals.item_contact_mode() == "sscs" and Visuals.sscs_active(), "--item-contact defaults to sscs")

	Switches.set_test_args(PackedStringArray(["--item-contact=mesh"]))
	_check(Visuals.item_contact_mode() == "mesh" and not Visuals.sscs_active(), "--item-contact=mesh disables sscs")

	Switches.set_test_args(PackedStringArray(["--item-contact=off"]))
	_check(Visuals.item_contact_mode() == "off" and not Visuals.sscs_active(), "--item-contact=off disables sscs")

	Switches.set_test_args(PackedStringArray(["--item-contact=sscs"]))
	_check(Visuals.item_contact_mode() == "sscs" and Visuals.sscs_active(), "--item-contact=sscs keeps sscs")

	var sun := DirectionalLight3D.new()
	root.add_child(sun)
	var env := Environment.new()
	env.ssao_enabled = true
	Switches.set_test_args(PackedStringArray())
	var configured_sscs := Visuals.configure_sun_contact_shadows(sun)
	_check(configured_sscs and bool(sun.get(&"shadow_contact_shadows_allow")), "configure_sun_contact_shadows turns SSCS on the sun on")
	_check(ProjectSettings.has_setting(Visuals.AO_MULTIBOUNCE_SETTING), "Godot 4.8: multi-bounce AO project setting exists")

	Switches.set_test_args(PackedStringArray(["--ao-multibounce=off"]))
	_check(not Visuals.ao_multibounce_active(env), "--ao-multibounce=off disables multi-bounce AO")
	_check(not Visuals.configure_ao_multibounce(env), "configure_ao_multibounce returns false when disabled")

	Switches.set_test_args(PackedStringArray())
	env.ssao_enabled = false
	_check(not Visuals.ao_multibounce_active(env), "ao_multibounce_active is false when SSAO is off")

	var looks := Looks.new()
	root.add_child(looks)
	looks.attach(env, sun)
	looks.use("classic")
	looks.apply(0.0, 0.0, "nauvis", false)
	_check(looks.fill_light != null, "Looks.attach + apply succeed on current Godot version")

	# SunShadows + ContactShade.enabled + ItemCards.contact_mesh_allowed with the --item-contact modes.
	var ss := SunShadows.new()
	ss.sun = sun
	root.add_child(ss)
	ss.apply_quality("high")
	ss.apply_quality("low")
	_check(ss.quality == "low", "SunShadows.apply_quality cleanly configures SSCS")

	var was_cs := ContactShade.enabled
	ContactShade.enabled = false
	_check(not Visuals.configure_sun_contact_shadows(sun, Visuals.sscs_active() and ContactShade.enabled),
		"ContactShade.enabled=false cleanly disables SSCS")
	ContactShade.enabled = was_cs

	Switches.set_test_args(PackedStringArray())
	_check(not ItemCards.contact_mesh_allowed(), "ItemCards.contact_mesh_allowed skips mesh box under the default sscs")
	Switches.set_test_args(PackedStringArray(["--item-contact=mesh"]))
	_check(ItemCards.contact_mesh_allowed(), "ItemCards.contact_mesh_allowed enables mesh box under --item-contact=mesh")
	Switches.set_test_args(PackedStringArray(["--item-contact=off"]))
	_check(not ItemCards.contact_mesh_allowed(), "ItemCards.contact_mesh_allowed disables mesh box under --item-contact=off")
	Switches.set_test_args(PackedStringArray())

	# Foliage, tree leaves, and item card shaders must not opt out of directional / 4.8 contact shadows.
	for spath: String in [
		"res://shaders/decorative.gdshader",
		"res://shaders/decorative_grass.gdshader",
		"res://shaders/decorative_model.gdshader",
		"res://shaders/factorio_material_leaf.gdshader",
		"res://shaders/item_card.gdshader",
	]:
		var src := FileAccess.get_file_as_string(spath)
		_check(not src.contains("shadows_disabled"), "%s allows directional/4.8 contact shadows (no shadows_disabled)" % spath)

	ss.queue_free()
	looks.queue_free()
	sun.queue_free()

	# ItemCards mesh decal gating on Visuals.sscs_active() / --item-contact + --item-contact-decal.
	Switches.set_test_args(PackedStringArray())
	_check(not ItemCards.mesh_contact_active(), "ItemCards skips mesh contact decal when SSCS is active (default)")
	_check(ItemCards.contact_decal_tilt_invariant(), "ItemCards contact decal tilt-invariant mode on by default")

	Switches.set_test_args(PackedStringArray(["--item-contact=mesh"]))
	_check(ItemCards.mesh_contact_active(), "--item-contact=mesh enables ItemCards mesh decal")

	Switches.set_test_args(PackedStringArray(["--item-contact=off"]))
	_check(not ItemCards.mesh_contact_active(), "--item-contact=off disables ItemCards mesh decal")

	Switches.set_test_args(PackedStringArray(["--item-contact=mesh", "--item-contact-decal=old"]))
	_check(not ItemCards.contact_decal_tilt_invariant(), "--item-contact-decal=old restores legacy decal shader mode")

	var cards := ItemCards.new()
	cards.contact = true
	var box_mesh := BoxMesh.new()
	box_mesh.size = Vector3(0.25, 0.1, 0.25)
	Switches.set_test_args(PackedStringArray())
	_check(cards._with_contact(box_mesh, null, 1.0, true) == null,
		"ItemCards._with_contact returns null when SSCS is active (default)")
	Switches.set_test_args(PackedStringArray(["--item-contact=mesh"]))
	var with_decal := cards._with_contact(box_mesh, null, 1.0, true)
	_check(with_decal != null and with_decal.get_surface_count() == 2,
		"ItemCards._with_contact builds 2-surface mesh under --item-contact=mesh")
	_check(cards._contact_material != null and bool(cards._contact_material.get_shader_parameter("tilt_invariant")),
		"ItemCards contact material enables tilt_invariant by default")
	cards.free()

	var cards_old := ItemCards.new()
	cards_old.contact = true
	Switches.set_test_args(PackedStringArray(["--item-contact=mesh", "--item-contact-decal=old"]))
	var with_old := cards_old._with_contact(box_mesh, null, 1.0, true)
	_check(with_old != null and cards_old._contact_material != null and not bool(cards_old._contact_material.get_shader_parameter("tilt_invariant")),
		"ItemCards contact material disables tilt_invariant under --item-contact-decal=old")
	cards_old.free()

	# ContactShade building rim gating on Visuals.sscs_active() / --contact-rim.
	Switches.set_test_args(PackedStringArray())
	_check(ContactShade.rim_mode() == "both" and ContactShade.mesh_rims_active(),
		"ContactShade defaults to both (mesh rims kept alongside SSCS)")
	Switches.set_test_args(PackedStringArray(["--contact-rim=sscs"]))
	_check(ContactShade.rim_mode() == "sscs" and not ContactShade.mesh_rims_active(),
		"--contact-rim=sscs suppresses building mesh rims when SSCS is active")
	Switches.set_test_args(PackedStringArray(["--contact-rim=sscs", "--item-contact=mesh"]))
	_check(ContactShade.rim_mode() == "mesh" and ContactShade.mesh_rims_active(),
		"--contact-rim=sscs falls back to mesh when SSCS is disabled via --item-contact=mesh")
	Switches.set_test_args(PackedStringArray(["--contact-rim=off"]))
	_check(ContactShade.rim_mode() == "off" and not ContactShade.mesh_rims_active(),
		"--contact-rim=off disables building mesh rims")
	Switches.set_test_args(PackedStringArray(["--contact-rim=clamped"]))
	_check(ContactShade.rim_mode() == "mesh" and ContactShade.mesh_rims_active(),
		"--contact-rim=clamped keeps building mesh rims active")
	var parent3d := Node3D.new()
	var prep := ContactShade.Prepared.new()
	prep.empty = false
	Switches.set_test_args(PackedStringArray(["--contact-rim=off"]))
	_check(ContactShade.apply_prepared(parent3d, null, prep) == null,
		"ContactShade.apply_prepared returns null when --contact-rim=off")
	Switches.set_test_args(PackedStringArray(["--contact-rim=sscs"]))
	_check(ContactShade.apply_prepared(parent3d, null, prep) == null,
		"ContactShade.apply_prepared returns null when --contact-rim=sscs")
	parent3d.free()


func _test_raycast_into() -> void:
	# Loaded inside _initialize so autoload Bridge is registered before world.gd compiles.
	var AimPick: GDScript = load("res://scripts/world/aim_pick.gd") as GDScript
	var CameraRig: GDScript = load("res://scripts/player/camera_rig.gd") as GDScript
	_check(AimPick != null and CameraRig != null, "AimPick and CameraRig load cleanly")
	if AimPick == null or CameraRig == null:
		return

	Switches.set_test_args(PackedStringArray())
	var m48 := MockSpace48.new()
	_check(ClassDB.class_has_method(&"PhysicsDirectSpaceState3D", &"intersect_ray_into"),
		"Godot 4.8: PhysicsDirectSpaceState3D has intersect_ray_into")
	_check(AimPick.raycast_into_active(), "raycast_into_active true by default")

	var native_res: RefCounted = AimPick._ensure_ray_result()
	_check(native_res != null and native_res.is_class(&"PhysicsIntersectRayResult3D"),
		"AimPick._ensure_ray_result instantiates PhysicsIntersectRayResult3D")
	# Native PhysicsIntersectRayResult3D is read-only from GDScript; swap in a writable result for MockSpace48.
	AimPick._ray_result = WritableRayResult.new()

	var hit: Dictionary = {}
	var ok1: bool = bool(AimPick.physics_raycast_into(m48, Vector3.ZERO, Vector3(0, 0, -10), hit))
	_check(ok1 and hit.get("position") == Vector3(1.0, 2.0, 3.0) and int(hit.get("collider_id", 0)) == 42,
		"physics_raycast_into populates hit from intersect_ray_into")
	var ok2: bool = bool(AimPick.physics_raycast_into(m48, Vector3.ZERO, Vector3(0, 0, -10), hit))
	_check(ok2 and m48.into_calls == 2 and m48.fallback_calls == 0, "intersect_ray_into used without fallback")
	_check(m48.seen_results.size() == 2 and is_same(m48.seen_results[0], m48.seen_results[1]),
		"intersect_ray_into reuses a single result object across calls")

	m48.should_hit = false
	_check(not AimPick.physics_raycast_into(m48, Vector3.ZERO, Vector3(0, 0, -10), hit) and hit.is_empty(),
		"intersect_ray_into miss clears out Dictionary")
	AimPick._ray_result = native_res

	Switches.set_test_args(PackedStringArray(["--raycast-into=off"]))
	m48.should_hit = true
	_check(not AimPick.raycast_into_active(), "--raycast-into=off disables intersect_ray_into")
	var ok_off: bool = bool(AimPick.physics_raycast_into(m48, Vector3.ZERO, Vector3(0, 0, -10), hit))
	_check(ok_off and m48.fallback_calls == 1 and int(hit.get("collider_id", 0)) == 99,
		"--raycast-into=off falls back to intersect_ray")

	# --raycast-into=off still on: CameraRig's intersect_ray path, then back on: intersect_ray_into, one Dictionary.
	var rig: Node3D = CameraRig.new() as Node3D
	rig.vr_pointer = [Vector3(0.0, 5.0, 0.0), Vector3.DOWN]
	var cam_hit1: Dictionary = rig.ray_physics(Vector2.ZERO, 100.0, 0xFFFFFFFF, m48)
	_check(int(cam_hit1.get("collider_id", 0)) == 99 and m48.fallback_calls == 2,
		"CameraRig.ray_physics uses intersect_ray under --raycast-into=off")
	Switches.set_test_args(PackedStringArray())
	AimPick._ray_result = WritableRayResult.new()
	var cam_hit2: Dictionary = rig.ray_physics(Vector2.ZERO, 100.0, 0xFFFFFFFF, m48)
	_check(is_same(cam_hit1, cam_hit2) and int(cam_hit2.get("collider_id", 0)) == 42,
		"CameraRig.ray_physics reuses its hit Dictionary on both paths")
	AimPick._ray_result = native_res
	var rig_cam: Camera3D = rig.get("camera") as Camera3D
	if rig_cam != null and rig_cam.get_parent() == null:
		rig_cam.free()
	rig.free()


func _test_texture_stream() -> void:
	Switches.set_test_args(PackedStringArray())
	_check(Engine.has_singleton(&"TextureStreaming") and TextureStream48.streaming_singleton() != null,
		"Godot 4.8: the TextureStreaming singleton is there")
	_check(TextureStream48.memory_budget_bytes_used() >= 0, "memory_budget_bytes_used reads the singleton")
	TextureStream48.flush()

	var img := Image.create(32, 32, true, Image.FORMAT_RGBA8)
	img.fill(Color(0.25, 0.5, 0.75, 1.0))
	var tex := ImageTexture.create_from_image(img)
	var mgr := TextureStream48.new()
	mgr.track(&"chunk_tex", tex, Vector2(200.0, 0.0), img)

	_check(mgr.entry_tier(&"chunk_tex") == 0 and tex.get_width() == 32, "initial tier is 0 at full 32x32")

	var c1 := mgr.update_tiers(Vector2.ZERO)
	_check(c1 == 1 and mgr.entry_tier(&"chunk_tex") == 2 and tex.get_width() == 8 and mgr.evictions == 1,
		"far distance evicts mip 0 down to tier 2 (8x8)")

	var c2 := mgr.update_tiers(Vector2(130.0, 0.0))
	_check(c2 == 1 and mgr.entry_tier(&"chunk_tex") == 1 and tex.get_width() == 16,
		"mid distance promotes to tier 1 (16x16)")

	var c3 := mgr.update_tiers(Vector2(190.0, 0.0))
	_check(c3 == 1 and mgr.entry_tier(&"chunk_tex") == 0 and tex.get_width() == 32 and mgr.reloads == 1,
		"near distance reloads mip 0 back to 32x32")

	_check(mgr.evict_mip0(&"chunk_tex", 1) and tex.get_width() == 16, "explicit evict_mip0 drops to 16x16")
	Switches.set_test_args(PackedStringArray(["--tex-mip-stream=off"]))
	_check(TextureStream48.tier_for_distance(500.0, 0) == 0, "--tex-mip-stream=off keeps tier at 0")
	_check(mgr.update_tiers(Vector2.ZERO) == 1 and tex.get_width() == 32,
		"--tex-mip-stream=off reloads evicted textures back to mip 0")
	_check(not mgr.evict_mip0(&"chunk_tex", 1), "--tex-mip-stream=off blocks new evictions")
	var st := mgr.stats()
	_check(int(st.get("tracked", 0)) == 1 and int(st.get("tier0", 0)) == 1, "stats() reports tracked and tier counts")


func _initialize() -> void:
	await process_frame
	_test_switches()
	_test_sscs_and_ao()
	_test_raycast_into()
	_test_texture_stream()
	Switches.reset_cache()
	await process_frame
	print("godot48_compat_test: %s" % ("PASS" if _fails == 0 else "%d FAIL" % _fails))
	quit(1 if _fails > 0 else 0)
