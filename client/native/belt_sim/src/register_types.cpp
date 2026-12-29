#include "building_joins_native.h"
#include "acid_goo_native.h"
#include "alt_icons_native.h"
#include "anim_native.h"
#include "belt_draw_native.h"
#include "belt_items_native.h"
#include "belt_lines_native.h"
#include "belt_lines_draw_native.h"
#include "belt_playback_live_native.h"
#include "belt_lattice_native.h"
#include "belt_mv_native.h"
#include "belt_sim_native.h"
#include "blueprint_preview_native.h"
#include "biter_anim_native.h"
#include "biter_gore_native.h"
#include "biter_ragdoll_native.h"
#include "bridge_queue_native.h"
#include "mod_files_native.h"
#include "movers_native.h"
#include "overboard_native.h"
#include "decor_native.h"
#include "distant_horizon_native.h"
#include "disk_cache_native.h"
#include "far_bake_native.h"
#include "environment_native.h"
#include "light_cull_native.h"
#include "plume_sort_native.h"
#include "pollution_native.h"
#include "robot_sweep_native.h"
#include "script_draw_native.h"
#include "sfx_native.h"
#include "far_gather_native.h"
#include "frame_budget_native.h"
#include "game_clock_native.h"
#include "belt_present_clock.h"
#include "ground_blocks_native.h"
#include "highlight_native.h"
#include "chunk_build_native.h"
#include "inserter_arms_native.h"
#include "inserter_ingest_native.h"
#include "inserter_pose_native.h"
#include "inserter_swing_native.h"
#include "job_pool_native.h"
#include "lod_mesher_native.h"
#include "main_cores_native.h"
#include "map_layers_native.h"
#include "rail_planner_native.h"
#include "sprite_fx_native.h"
#include "tree_smoke_native.h"
#include "standing_fx_native.h"
#include "model_assets_native.h"
#include "terrain_field_native.h"
#include "terrain_mesher_native.h"
#include "terrain_tex_gen_native.h"
#include "texture_compress_native.h"
#include "udp_socket_native.h"
#include "weather_native.h"
#include "ui_core_native.h"
#include "factorio_ui_native.h"
#include "wire_decode_native.h"
#include "world_bridge_hot_native.h"
#include "world_store_native.h"
#include "belt_asks_native.h"
#include "belt_lane_router_native.h"
#include "cliff_wall_native.h"
#include "collector_arms_native.h"
#include "contact_shade_native.h"
#include "creature_mesh_slice_native.h"
#include "model_lod_native.h"
#include "wires_native.h"
#include "weapon_fx_native.h"
#include "character_rig_native.h"
#include "player_tools_native.h"
#include "debug_probes_native.h"
#include "menu_core_native.h"
#include "world_assets_native.h"
#include "cinematic_camera_native.h"
#include "programs_native.h"

#include <gdextension_interface.h>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/defs.hpp>
#include <godot_cpp/godot.hpp>

using namespace godot;

extern "C" const char zenith_source_mark[]; // source_mark.gen.cpp, written by SConstruct

static void initialize_belt_sim(ModuleInitializationLevel p_level) {
	// (Pointed at so that no linker drops it: tools/release/native_check.py reads it in the built file.)
	const char *volatile kept = zenith_source_mark;
	(void)kept;
	if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
		return;
	}
	GDREGISTER_CLASS(AcidGooNative);
	GDREGISTER_CLASS(AltIconsNative);
	GDREGISTER_CLASS(AnimNative);
	GDREGISTER_CLASS(CollectorPartsNative);
	GDREGISTER_CLASS(CollectorArmsNative);
	GDREGISTER_CLASS(BeltSimNative);
	GDREGISTER_CLASS(BlueprintPreviewNative);
	GDREGISTER_CLASS(BeltDrawNative);
	GDREGISTER_CLASS(BeltItemsNative);
	GDREGISTER_CLASS(BeltLinesNative);
	GDREGISTER_CLASS(BeltLaneRouterNative);
	GDREGISTER_CLASS(BeltAsksNative);
	GDREGISTER_CLASS(BeltPlaybackLive);
	GDREGISTER_CLASS(BeltLinesDrawNative);
	GDREGISTER_CLASS(BeltLatticeNative);
	GDREGISTER_CLASS(BeltMvNative);
	GDREGISTER_CLASS(BiterAnimNative);
	GDREGISTER_CLASS(BiterGoreNative);
	GDREGISTER_CLASS(BiterRagdollNative);
	GDREGISTER_CLASS(ModFilesNative);
	GDREGISTER_CLASS(MoversNative);
	GDREGISTER_CLASS(OverboardNative);
	GDREGISTER_CLASS(UdpSocketNative);
	GDREGISTER_CLASS(DecorNative);
	GDREGISTER_CLASS(DistantHorizonNative);
	GDREGISTER_CLASS(DiskCacheNative);
	GDREGISTER_CLASS(FarBakeNative);
	GDREGISTER_CLASS(EnvironmentNative);
	GDREGISTER_CLASS(LightCullNative);
	GDREGISTER_CLASS(PlumeSortNative);
	GDREGISTER_CLASS(ScriptDrawNative);
	GDREGISTER_CLASS(BuildingJoinsNative);
	GDREGISTER_CLASS(PollutionNative);
	GDREGISTER_CLASS(RobotSweepNative);
	GDREGISTER_CLASS(SfxNative);
	GDREGISTER_CLASS(FarGatherNative);
	GDREGISTER_CLASS(FrameBudgetNative);
	GDREGISTER_CLASS(GameClockNative);
	GDREGISTER_CLASS(BeltPresentClock);
	GDREGISTER_CLASS(WireDecodeNative);
	GDREGISTER_CLASS(BridgeQueueNative);
	GDREGISTER_CLASS(WorldBridgeHotNative);
	GDREGISTER_CLASS(WorldStoreNative);
	GDREGISTER_CLASS(ChunkBuildNative);
	GDREGISTER_CLASS(ChunkWalkNative);
	GDREGISTER_CLASS(InserterArmsNative);
	GDREGISTER_CLASS(InserterSwingNative);
	GDREGISTER_CLASS(InserterPoseNative);
	GDREGISTER_CLASS(GroundBlocksNative);
	GDREGISTER_CLASS(HighlightNative);
	GDREGISTER_CLASS(InserterIngestNative);
	GDREGISTER_CLASS(JobPoolNative);
	GDREGISTER_CLASS(LodMesherNative);
	GDREGISTER_CLASS(MainCoresNative);
	GDREGISTER_CLASS(MapLayersNative);
	GDREGISTER_CLASS(RailPlannerNative);
	GDREGISTER_CLASS(SpriteFxNative);
	GDREGISTER_CLASS(TreeSmokeNative);
	GDREGISTER_CLASS(StandingFxNative);
	GDREGISTER_CLASS(ModelAssetsNative);
	GDREGISTER_CLASS(TerrainFieldNative);
	GDREGISTER_CLASS(TerrainMesherNative);
	GDREGISTER_CLASS(TerrainTexGenNative);
	GDREGISTER_CLASS(TextureCompressNative);
	GDREGISTER_CLASS(ModelLodNative);
	GDREGISTER_CLASS(CreatureMeshSliceNative);
	GDREGISTER_CLASS(ContactShadeNative);
	GDREGISTER_CLASS(CliffWallNative);
	GDREGISTER_CLASS(WiresNative);
	GDREGISTER_CLASS(WeaponFxNative);
	GDREGISTER_CLASS(CharacterRigNative);
	GDREGISTER_CLASS(PlayerToolsNative);
	GDREGISTER_CLASS(WeatherNative);
	GDREGISTER_CLASS(UiCoreNative);
	GDREGISTER_CLASS(FactorioUiNative);
	GDREGISTER_CLASS(DebugProbesNative);
	GDREGISTER_CLASS(MenuCoreNative);
#ifdef _WIN32
	GDREGISTER_CLASS(ProgramsNative);
#endif
	GDREGISTER_CLASS(WorldAssetsNative);
	GDREGISTER_CLASS(CinematicCameraNative);
}

static void uninitialize_belt_sim(ModuleInitializationLevel p_level) {
}

extern "C" {
GDExtensionBool GDE_EXPORT belt_sim_library_init(GDExtensionInterfaceGetProcAddress p_get_proc_address,
		const GDExtensionClassLibraryPtr p_library, GDExtensionInitialization *r_initialization) {
	godot::GDExtensionBinding::InitObject init_obj(p_get_proc_address, p_library, r_initialization);
	init_obj.register_initializer(initialize_belt_sim);
	init_obj.register_terminator(uninitialize_belt_sim);
	init_obj.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
	return init_obj.init();
}
}
