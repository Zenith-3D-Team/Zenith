"""Runs the bridge's data-final-fixes.lua against a small fake data.raw (base-style prototypes and
odd modded ones) and checks the graphics list it makes (scripts/gfx_extract.lua).

    python3 tools/mod_tests/test_data_stage.py

Lupa embeds Lua 5.2, as Factorio's data stage uses.
"""

import json
import pathlib
import sys

from lupa import lua52

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import protocol  # noqa: E402

# A FAIL line can hold any character: on Windows, output to a file or pipe is in the system's code page,
# and one character it lacks stopped the run with UnicodeEncodeError.
sys.stdout.reconfigure(errors="backslashreplace")

MOD = ROOT / "mod" / "factorio-3d-bridge"

failures = []


def check(cond, what):
    if not cond:
        failures.append(what)
        print("FAIL:", what)


# A data.raw as Factorio has it once every mod has run: base-style prototypes and a mod's.
RAW = r"""
local raw = {
  item = {
    ["iron-plate"] = { type = "item", name = "iron-plate", icon = "__base__/graphics/icons/iron-plate.png", stack_size = 100 },
    ["gizmo"] = { type = "item", name = "gizmo", icon = "__my-mod__/graphics/icons/gizmo.png", icon_size = 32, stack_size = 50 },
    ["barrelled"] = { type = "item", name = "barrelled", stack_size = 10, icons = {
      { icon = "__base__/graphics/icons/fluid/barreling/empty-barrel.png" },
      { icon = "__base__/graphics/icons/fluid/barreling/barrel-side-mask.png", tint = { r = 255, g = 128, b = 0, a = 191 } },
      { icon = "__my-mod__/graphics/icons/small.png", icon_size = 32, scale = 0.25, shift = { 4, -4 } },
    } },
    ["box"] = { type = "item", name = "box", icon = "__my-mod__/graphics/icons/box.png", stack_size = 50 },
    ["broken"] = { type = "item", name = "broken", icons = "not a table", stack_size = 1 },
  },
  ["gun-ish-modded-item"] = {
    ["laser-pointer"] = { type = "gun-ish-modded-item", name = "laser-pointer", icon = "__my-mod__/graphics/icons/laser.png", stack_size = 1 },
  },
  fluid = {
    ["goo"] = { type = "fluid", name = "goo", icon = "__my-mod__/graphics/icons/goo.png" },
  },
  recipe = {
    ["gizmo"] = { type = "recipe", name = "gizmo", results = { { type = "item", name = "gizmo", amount = 1 } } },
    ["gizmo-fast"] = { type = "recipe", name = "gizmo-fast", results = { { type = "item", name = "gizmo", amount = 2 } } },
    ["goo-making"] = { type = "recipe", name = "goo-making", results = { { type = "fluid", name = "goo", amount = 10 } } },
    ["two-things"] = { type = "recipe", name = "two-things", main_product = "box", results = {
      { type = "item", name = "box", amount = 1 }, { type = "item", name = "gizmo", amount = 1 } } },
    ["tinted-a"] = { type = "recipe", name = "tinted-a", crafting_machine_tint = { primary = { r = 1, g = 0.5, b = 0, a = 1 }, tertiary = { 0, 0, 1 } } },
    ["tinted-b"] = { type = "recipe", name = "tinted-b", crafting_machine_tint = { primary = { r = 1, g = 0.5, b = 0, a = 1 }, tertiary = { 0, 0, 1 } } },
    ["tinted-c"] = { type = "recipe", name = "tinted-c", crafting_machine_tint = { quaternary = { 0, 1, 0, 0.5 } } },
    ["tinted-bad"] = { type = "recipe", name = "tinted-bad", crafting_machine_tint = { primary = { r = "red" } } },
    ["own-icon"] = { type = "recipe", name = "own-icon", icon = "__my-mod__/graphics/icons/own.png", results = {} },
  },
  technology = {
    ["gizmos"] = { type = "technology", name = "gizmos", icon = "__my-mod__/graphics/technology/gizmos.png", icon_size = 256 },
  },
  ["virtual-signal"] = {
    ["signal-gizmo"] = { type = "virtual-signal", name = "signal-gizmo", icon = "__my-mod__/graphics/icons/signal.png" },
  },
  ["item-group"] = {
    ["gizmos"] = { type = "item-group", name = "gizmos", icon = "__my-mod__/graphics/item-group/gizmos.png", icon_size = 128 },
  },
  ["battery-equipment"] = {
    ["big-battery"] = { type = "battery-equipment", name = "big-battery", icon = "__my-mod__/graphics/equipment/battery.png" },
  },
  shortcut = {
    ["my-shortcut"] = { type = "shortcut", name = "my-shortcut", action = "lua", icon = "__my-mod__/graphics/shortcut.png", icon_size = 56 },
  },
  resource = {
    ["my-ore"] = { type = "resource", name = "my-ore", stage_counts = { 1000, 500, 100, 10 } },
    ["my-oil"] = { type = "resource", name = "my-oil", stage_counts = { 0 } },
    ["my-bad-ore"] = { type = "resource", name = "my-bad-ore", stage_counts = { "many", "few" } },
  },
  module = {
    ["my-module"] = { type = "module", name = "my-module", stack_size = 50, icon = "__my-mod__/m.png",
      beacon_tint = { primary = { 1, 0, 0 }, secondary = { 0, 128, 255 } } },
  },
  beacon = {
    ["my-beacon"] = { type = "beacon", name = "my-beacon", collision_box = { { -1, -1 }, { 1, 1 } }, graphics_set = { no_modules_tint = { 1, 0, 0 } } },
    ["odd-beacon"] = { type = "beacon", name = "odd-beacon", collision_box = { { -1, -1 }, { 1, 1 } } },
  },
  ["electric-pole"] = {
    ["my-pole"] = { type = "electric-pole", name = "my-pole", collision_box = { { -0.5, -0.5 }, { 0.5, 0.5 } },
      pictures = { filename = "__my-mod__/pole.png", size = 64, direction_count = 1 },
      connection_points = {
        { wire = { copper = { 0, -2.5 }, red = { 0.5, -2 }, green = { -0.5, -2 } }, shadow = {} },
        { wire = { copper = { 0, -2.5 }, red = { x = 0.25, y = -2 } }, shadow = {} } } },
  },
  ["rail-signal"] = {
    ["my-signal"] = { type = "rail-signal", name = "my-signal", collision_box = { { -0.2, -0.2 }, { 0.2, 0.2 } },
      ground_picture_set = { structure = { filename = "__my-mod__/signal.png", size = 64, direction_count = 16 },
        circuit_connector = { { points = { wire = { red = { 0.5, 0.5 }, green = { 0.25, 0.5 } } } }, { points = { wire = { red = { 1, 0 }, green = { 1, 1 } } } } } } },
  },
  ["power-switch"] = {
    ["my-switch"] = { type = "power-switch", name = "my-switch", collision_box = { { -1, -1 }, { 1, 1 } }, draw_copper_wires = false,
      power_on_animation = { filename = "__my-mod__/switch.png", size = 64 },
      left_wire_connection_point = { wire = { copper = { -1, -0.5 } } }, right_wire_connection_point = { wire = { copper = { 1, -0.5 } } },
      circuit_wire_connection_point = { wire = { red = { 0.25, 1 }, green = { 0.5, 1 } } } },
  },
  ["decider-combinator"] = {
    ["my-decider"] = { type = "decider-combinator", name = "my-decider", collision_box = { { -0.4, -0.9 }, { 0.4, 0.9 } },
      sprites = { north = { filename = "__my-mod__/decider.png", size = 64 } },
      input_connection_points = { { wire = { red = { 0, 1 }, green = { 0.5, 1 } } } },
      output_connection_points = { { wire = { red = { 0, -1 }, green = { 0.5, -1 } } } },
      equal_symbol_sprites = { north = { filename = "__my-mod__/signs.png", width = 30, height = 22, scale = 0.5, shift = { 0, -0.25 } },
        east = { filename = "__my-mod__/signs.png", width = 30, height = 22, scale = 0.5, shift = { 0, -0.5 } } },
      greater_symbol_sprites = { north = { filename = "__my-mod__/signs.png", width = 30, height = 22, x = 30, scale = 0.5 } },
      not_equal_symbol_sprites = { north = { filename = "__my-mod__/other.png", width = 30, height = 22, scale = 0.5 } } },
  },
  container = {
    ["wired-box"] = { type = "container", name = "wired-box", collision_box = { { -0.4, -0.4 }, { 0.4, 0.4 } },
      picture = { filename = "__my-mod__/box.png", size = 64 }, draw_circuit_wires = false,
      circuit_connector = { { points = { wire = { red = { 0.25, 0 }, green = { 0.5, 0.125 } }, shadow = {} } } },
      circuit_connector_flipped = { { points = { wire = { red = { 0.25, 0 }, green = { 0.5, 0.125 } }, shadow = {} } } } },
    ["box"] = { type = "container", name = "box", icon = "__my-mod__/graphics/icons/box.png" },
    ["box-ruin"] = { type = "container", name = "box-ruin", icon = "__my-mod__/graphics/icons/ruin.png" },
  },
  tile = {
    ["my-floor"] = { type = "tile", name = "my-floor", layer = 70, layer_group = "ground-artificial",
      collision_mask = { layers = { ground_tile = true } }, map_color = { 100, 50, 25 }, tint = { 255, 51, 0 },
      variants = { material_background = { picture = "__my-mod__/graphics/terrain/floor.png", count = 4, scale = 0.5 } } },
    ["my-grass"] = { type = "tile", name = "my-grass", layer = 20, map_color = { r = 0.2, g = 0.5, b = 0.1 },
      transitions = {
        { to_tiles = { "lava" }, spritesheet = "__my-mod__/graphics/terrain/hot.png", layout = { side_y = 1152 } },
        { to_tiles = { "water", "deepwater" }, spritesheet = "__my-mod__/graphics/terrain/bank.png", layout = { side_y = 1152, side_tile_height = 2 } },
      },
      collision_mask = { layers = { ground_tile = true } },
      variants = { main = {
        { picture = "__my-mod__/graphics/terrain/grass.png", count = 16, size = 1, line_length = 16, scale = 0.5,
          weights = { 0.1, 0.2 } },
        { picture = "__my-mod__/graphics/terrain/grass.png", count = 8, size = 2, y = 128, probability = 0.5, scale = 0.5 },
      } } },
    ["my-swamp"] = { type = "tile", name = "my-swamp", layer = 4, layer_group = "water-overlay", effect = "my-swamp-fx",
      effect_color = { 74, 67, 38 },
      collision_mask = { layers = { water_tile = true, floor = true } }, map_color = { 10, 40, 10 },
      variants = { main = { { picture = "__my-mod__/graphics/terrain/swamp.png", count = 1, size = 1 } } } },
    ["my-void"] = { type = "tile", name = "my-void", layer_group = "zero", map_color = { 0, 0, 0 },
      collision_mask = { layers = { ground_tile = true, water_tile = true, empty_space = true, floor = true, object = true } },
      variants = { main = { { picture = "__my-mod__/graphics/terrain/void.png", count = 1, size = 1 } } } },
    ["my-lava"] = { type = "tile", name = "my-lava", map_color = { 200, 60, 0 },
      collision_mask = { layers = { water_tile = true, lava_tile = true, item = true } },
      variants = { main = { { picture = "__my-mod__/graphics/terrain/lava.png", count = 1, size = 1 } } } },
    ["no-pictures"] = { type = "tile", name = "no-pictures", variants = {} },
  },
  ["tile-effect"] = {
    ["my-swamp-fx"] = { type = "tile-effect", name = "my-swamp-fx", shader = "water", water = {
      shader_variation = "wetland-water", dark_threshold = { 0.3, 0.3 }, image_textures = { { filename = "__my-mod__/graphics/terrain/swamp-shader.png" } } } },
  },
  sprite = {
    ["my-gui-sprite"] = { type = "sprite", name = "my-gui-sprite", filename = "__my-mod__/graphics/gui/icons.png", width = 32, height = 32, x = 64, y = 0, scale = 0.5 },
    ["my-layered-sprite"] = { type = "sprite", name = "my-layered-sprite", layers = {
      { filename = "__my-mod__/graphics/gui/back.png", size = 64, position = { 0, 64 } },
      { filename = "__my-mod__/graphics/gui/front.png", size = 64 } } },
  },
  ["optimized-decorative"] = {
    ["pebbles"] = { type = "optimized-decorative", name = "pebbles", render_layer = "decals",
      collision_box = { { -1, -0.5 }, { 1, 0.5 } },
      pictures = { sheet = { filename = "__my-mod__/graphics/decorative/pebbles.png", width = 64, height = 32,
        variation_count = 12, line_length = 4, scale = 0.5, shift = { 0, -0.25 } } } },
    ["flowers"] = { type = "optimized-decorative", name = "flowers",
      pictures = { { filename = "__my-mod__/graphics/decorative/flower-1.png", size = 32 },
                   { layers = { { filename = "__my-mod__/graphics/decorative/flower-2.png", width = 40, height = 20 } } } } },
    ["stones"] = { type = "optimized-decorative", name = "stones",
      pictures = { { filename = "__my-mod__/graphics/decorative/stone-1.png", size = 32, tint = { 0.5, 0.25, 0.125 }, tint_as_overlay = true },
                   { filename = "__my-mod__/graphics/decorative/stone-2.png", size = 32, tint = { r = 0.5, g = 1, b = 1 } },
                   { filename = "__my-mod__/graphics/decorative/stone-3.png", size = 32, tint = { 1, 1, 1 }, tint_as_overlay = true } } },
    ["stains"] = { type = "optimized-decorative", name = "stains", render_layer = "decals",
      pictures = { { filename = "__my-mod__/graphics/decorative/stain.png", size = 32, tint = { 0.5, 0.25, 0.125 }, tint_as_overlay = true } } },
    ["boulders"] = { type = "optimized-decorative", name = "boulders",
      pictures = { layers = { { filenames = { "__my-mod__/b-1.png", "__my-mod__/b-2.png" }, width = 10, height = 20,
        variation_count = 4, line_length = 1, lines_per_file = 2 } } } },
    ["nothing"] = { type = "optimized-decorative", name = "nothing", pictures = {} },
  },
  ["mod-data"] = {},
  furnace = {
    ["my-smelter"] = { type = "furnace", name = "my-smelter", collision_box = { { -1.4, -1.4 }, { 1.4, 1.4 } },
      graphics_set = { animation = { layers = {
        { filename = "__my-mod__/graphics/entity/smelter.png", width = 200, height = 220, shift = { 0, -0.25 }, scale = 0.5, frame_count = 8, line_length = 4 },
        { filename = "__my-mod__/graphics/entity/smelter-shadow.png", width = 260, height = 120, scale = 0.5, draw_as_shadow = true },
        { filename = "__my-mod__/graphics/entity/smelter-light.png", width = 50, height = 50, draw_as_light = true },
      } },
      working_visualisations = {
        { animation = { filename = "__my-mod__/graphics/entity/smelter-fire.png", width = 40, height = 40, frame_count = 3,
          frame_sequence = { 1, 2, 3, 2 }, animation_speed = 0.5 } },
        { light = { intensity = 1 }, animation = { filename = "__my-mod__/graphics/entity/lamp.png", size = 8 } },
      } } },
  },
  ["assembling-machine"] = {
    ["my-anim"] = { type = "assembling-machine", name = "my-anim", collision_box = { { -1, -1 }, { 1, 1 } },
      graphics_set = { working_visualisations = {
          { apply_recipe_tint = "tertiary", animation = { filename = "__my-mod__/smoke.png", size = 32, blend_mode = "additive" } },
          { apply_recipe_tint = "primary", always_draw = true, north_animation = { filename = "__my-mod__/liquid.png", size = 32 },
            east_animation = { layers = { { filename = "__my-mod__/liquid-e.png", size = 32 }, { filename = "__my-mod__/liquid.png", size = 32 } } } },
          { apply_recipe_tint = "primary", light = { intensity = 1 } } },
        animation = { filenames = { "__my-mod__/a-1.png", "__my-mod__/a-2.png" }, lines_per_file = 2,
        width = 100, height = 100, frame_count = 16, line_length = 4, run_mode = "forward-then-backward" } } },
    ["my-striped"] = { type = "assembling-machine", name = "my-striped", collision_box = { { -1, -1 }, { 1, 1 } },
      graphics_set = { animation = { width = 50, height = 50, frame_count = 16,
        stripes = { { filename = "__my-mod__/s-1.png", width_in_frames = 4, height_in_frames = 2 },
                    { filename = "__my-mod__/s-2.png", width_in_frames = 4, height_in_frames = 2 } } } } },
  },
  ["mining-drill"] = {
    ["my-drill"] = { type = "mining-drill", name = "my-drill", collision_box = { { -1, -1 }, { 1, 1 } },
      circuit_connector = { { points = { wire = { red = { 1, 0 }, green = { 1, 0.5 } } } }, { points = { wire = { red = { 0, 1 }, green = { 0.5, 1 } } } } },
      circuit_connector_flipped = { { points = { wire = { red = { -1, 0 }, green = { -1, 0.5 } } } }, { points = { wire = { red = { 0, -1 }, green = { 0.5, -1 } } } } },
      graphics_set = { animation = {
        north = { filename = "__my-mod__/graphics/entity/drill-N.png", size = 128, scale = 0.5 },
        east = { filename = "__my-mod__/graphics/entity/drill-E.png", size = 128, scale = 0.5 },
        south = { filename = "__my-mod__/graphics/entity/drill-N.png", size = 128, scale = 0.5 },
        west = { filename = "__my-mod__/graphics/entity/drill-W.png", size = 128, scale = 0.5, tint = { 255, 0, 0 } },
      },
      status_colors = { idle = { 1, 0, 0 }, full_output = { 1, 1, 0 }, working = { 0, 1, 0 } },
      working_visualisations = {
        { always_draw = true, apply_tint = "status", north_animation = { filename = "__my-mod__/lamp-N.png", size = 32, blend_mode = "additive" },
          east_animation = { filename = "__my-mod__/lamp-E.png", size = 32 }, south_animation = { filename = "__my-mod__/lamp-N.png", size = 32 } },
        { always_draw = true, apply_tint = "status", light = { intensity = 0.2, size = 2 }, north_position = { 0.5, -1 }, east_position = { 1, 0 } } } } },
  },
  ["storage-tank"] = {
    ["my-tank"] = { type = "storage-tank", name = "my-tank", collision_box = { { -1, -1 }, { 1, 1 } },
      pictures = {
        flow_sprite = { filename = "__base__/graphics/entity/pipe/fluid-flow-low-temperature.png", width = 160, height = 20 },
        picture = { sheets = { { filename = "__my-mod__/graphics/entity/tank.png", size = 220, frames = 2 } } },
      } },
  },
  ["radar"] = {
    ["my-sender"] = { type = "radar", name = "my-sender", collision_box = { { -1, -1 }, { 1, 1 } },
      base = { filename = "__my-mod__/blank.png", size = 1 },
      base_animation = { filename = "__my-mod__/graphics/entity/sender.png", width = 120, height = 140 } },
  },
  ["ammo-turret"] = {
    ["my-turret"] = { type = "ammo-turret", name = "my-turret", collision_box = { { -1, -1 }, { 1, 1 } },
      folded_animation = { filename = "__my-mod__/graphics/entity/turret.png", width = 100, height = 80, direction_count = 8, line_length = 4 } },
    ["my-gun"] = { type = "ammo-turret", name = "my-gun", collision_box = { { -1, -1 }, { 1, 1 } },
      graphics_set = { base_visualisation = { animation = { filename = "__my-mod__/gun-base.png", width = 150, height = 118, scale = 0.5 } } },
      folded_animation = { filename = "__my-mod__/gun-head.png", width = 130, height = 130, direction_count = 8, line_length = 4, scale = 0.5 } },
  },
  ["lab"] = {
    ["my-miner"] = { type = "lab", name = "my-miner", collision_box = { { -1, -1 }, { 1, 1 } },
      integration_patch = { north = { filename = "__my-mod__/patch.png", width = 200, height = 200, scale = 0.5 } },
      graphics_set = {
        animation = { layers = {
          { filename = "__my-mod__/miner.png", width = 190, height = 208, frame_count = 4, line_length = 4, scale = 0.5 },
          { filename = "__my-mod__/miner-shadow.png", width = 220, height = 150, draw_as_shadow = true, scale = 0.5 },
          { filename = "__my-mod__/miner-glow.png", width = 40, height = 40, draw_as_glow = true, scale = 0.5 },
          { filename = "__my-mod__/miner-light.png", width = 100, height = 100, blend_mode = "additive", scale = 0.5 } } },
        working_visualisations = {
          { always_draw = true, north_animation = { filename = "__my-mod__/miner-front.png", width = 136, height = 148, scale = 0.5 } },
          { always_draw = true, apply_tint = "status", north_animation = { filename = "__my-mod__/lamp.png", width = 32, height = 32, scale = 0.5 } },
          { animation = { filename = "__my-mod__/miner-fire.png", width = 40, height = 100, frame_count = 8, scale = 0.5 } } } } },
  },
  tree = {
    ["my-tree"] = { type = "tree", name = "my-tree", collision_box = { { -0.4, -0.4 }, { 0.4, 0.4 } },
      variations = { { trunk = { filename = "__my-mod__/graphics/entity/trunk.png", width = 60, height = 120, scale = 0.5 },
                       leaves = { filename = "__my-mod__/graphics/entity/leaves.png", width = 90, height = 100, frame_count = 3, scale = 0.5 } } } },
  },
  explosion = {
    ["my-boom"] = { type = "explosion", name = "my-boom", collision_box = { { 0, 0 }, { 0, 0 } },
      animations = { filename = "__my-mod__/boom.png", size = 64 } },
  },
}
return raw
"""

HARNESS = r"""
local raw = ...
data = { raw = raw, extended = {} }
function data:extend(list)
  for _, p in ipairs(list) do
    self.raw[p.type] = self.raw[p.type] or {}
    self.raw[p.type][p.name] = p
    self.extended[#self.extended + 1] = p
  end
end
logged = {}
function log(s) logged[#logged + 1] = s end
"""


def run(raw_lua, extra=""):
    lua = lua52.LuaRuntime(unpack_returned_tuples=True)
    g = lua.globals()
    g.package.path = str(MOD / "?.lua") + ";" + g.package.path
    raw = lua.execute(raw_lua)
    lua.execute(extra)
    lua.execute(HARNESS, raw)
    lua.execute((MOD / "data-final-fixes.lua").read_text())
    return lua, g


lua, g = run(RAW)
proto = g.data.raw["mod-data"]["zenith-graphics"]
check(proto is not None, "the list is a mod-data prototype")
data = proto.data
check(proto.data_type == "zenith-graphics", "its data_type names it")
n = int(data.n)
parts = [data["p%d" % i] for i in range(1, n + 1)]
check(all(isinstance(p, str) for p in parts), "parts are JSON text")
merged = {}
for p in parts:
    obj = json.loads(p)
    for sec, v in obj.items():
        merged.setdefault(sec, {})
        if sec in ("icons", "looks"):
            for kind, names in v.items():
                merged[sec].setdefault(kind, {}).update(names)
        else:
            merged[sec].update(v)
check(int(data.b) == sum(len(p) for p in parts), "b is the bytes of all parts")
check(len(str(data.fp)) == 16, "a 16-digit fingerprint")
print("list:", n, "parts,", int(data.b), "bytes")
icons = merged.get("icons", {})
item = icons.get("item", {})
check(item.get("iron-plate") == [["__base__/graphics/icons/iron-plate.png", 64, None, None, None]],
      "a plain icon: its file, size 64 by default: %r" % item.get("iron-plate"))
check(item.get("gizmo", [[None, 0]])[0][1] == 32, "icon_size kept")
bar = item.get("barrelled") or []
check(len(bar) == 3, "three layers")
if len(bar) == 3:
    t = bar[1][2]
    check(t and abs(t[0] - 1) < 1e-4 and abs(t[1] - 128 / 255) < 1e-3 and abs(t[3] - 191 / 255) < 1e-3,
          "a 0-255 tint becomes 0-1: %r" % (t,))
    check(bar[2][3] == 0.25 and bar[2][4] == [4, -4], "scale and shift kept: %r" % (bar[2],))
check("broken" not in item, "an item whose icons aren't a table is left out")
check("laser-pointer" in item, "any type with stack_size is an item")
check("goo" in icons.get("fluid", {}), "fluids")
rec = icons.get("recipe", {})
check("gizmo" not in rec, "a recipe showing its item of the same name is left out")
check(rec.get("gizmo-fast") == item.get("gizmo"), "a recipe without an icon shows its only product's")
check(rec.get("goo-making") == icons["fluid"]["goo"], "... or its fluid's")
check(rec.get("two-things") == item.get("box"), "... or its main product's")
check("own-icon" in rec, "a recipe's own icon")
check(icons.get("technology", {}).get("gizmos", [[0, 0]])[0][1] == 256, "technologies, 256 px")
check("signal-gizmo" in icons.get("virtual-signal", {}), "virtual signals")
check("gizmos" in icons.get("item-group", {}), "item groups (crafting tabs)")
check("big-battery" in icons.get("equipment", {}), "equipment")
ent = icons.get("entity", {})
check("box" not in ent and "box-ruin" in ent, "entities only when no item has their name")
tiles = merged.get("tiles", {})
floor = tiles.get("my-floor", {})
check(floor.get("mat") == ["__my-mod__/graphics/terrain/floor.png", 4, 0.5], "material background: %r" % floor)
check(floor.get("layer") == 70 and floor.get("group") == "ground-artificial" and floor.get("water") == 0, "layer, group")
check([round(v, 2) for v in floor.get("tint", [])] == [1, 0.2, 0] and "liq" not in floor and "tint" not in tiles.get("my-grass", {}),
      "a tile's tint 0-1, no water colour on a floor: %r" % floor)
check(floor.get("map") and abs(floor["map"][0] - 100 / 255) < 1e-3, "map colour 0-1")
grass = tiles.get("my-grass", {})
main = grass.get("main") or []
check(len(main) == 2 and main[0][:6] == ["__my-mod__/graphics/terrain/grass.png", 16, 1, 0, 0, 16]
      and main[0][7] == [0.1, 0.2] and main[0][8] == 0.5 and main[1][2] == 2 and main[1][4] == 128 and main[1][6] == 0.5 and main[1][7] is None,
      "main variants: %r" % main)
check(grass.get("group") == "ground-natural", "the default layer group")
check(grass.get("bank") == ["__my-mod__/graphics/terrain/bank.png", 0] and "bank" not in floor, "its edge at water: %r" % grass)
swamp = tiles.get("my-swamp", {})
check(swamp.get("water") == 1 and swamp.get("fx") == "__my-mod__/graphics/terrain/swamp-shader.png", "water and its wetland picture: %r" % swamp)
liq = swamp.get("liq", [])
check(len(liq) == 5 and abs(liq[0] - 74 / 255) < 1e-3 and liq[3] == 1 and liq[4] == 0.3, "the colour of its water and the effect's dark threshold: %r" % liq)
check(tiles.get("my-void", {}).get("water") == 0 and tiles.get("my-lava", {}).get("water") == 0,
      "empty space and lava carry water_tile too, but aren't water: %r %r" % (tiles.get("my-void"), tiles.get("my-lava")))
check("no-pictures" not in tiles, "a tile without pictures is left out")
spr = merged.get("sprites", {})
check(spr.get("my-gui-sprite") == [["__my-mod__/graphics/gui/icons.png", 64, 0, 32, 32, 0.5, 0, 0]], "a sprite prototype: its file, place and size: %r" % spr.get("my-gui-sprite"))
check(spr.get("my-layered-sprite") == [["__my-mod__/graphics/gui/back.png", 0, 64, 64, 64, 1, 0, 0], ["__my-mod__/graphics/gui/front.png", 0, 0, 64, 64, 1, 0, 0]],
      "a layered sprite, bottom first, position read: %r" % spr.get("my-layered-sprite"))
decor = merged.get("decor", {})
peb = decor.get("pebbles", {})
check(len(peb.get("pics", [])) == 8 and len(peb.get("more", [])) == 4, "a sheet's variations: eight in pics, the others in more")
if peb.get("pics"):
    check(peb["pics"][5] == ["__my-mod__/graphics/decorative/pebbles.png", 64, 32, 64, 32, 0.5, 0, -0.25],
          "variation 6 of a 4-wide sheet: %r" % peb["pics"][5])
check(peb.get("layer") == "decals" and peb.get("box") == [-1, -0.5, 1, 0.5], "layer and box")
fl = decor.get("flowers", {})
check(len(fl.get("pics", [])) == 2 and fl["pics"][0][3:5] == [32, 32] and fl["pics"][1][0].endswith("flower-2.png"),
      "a list of pictures, with size and layers: %r" % fl)
check(fl.get("layer") == "decorative", "the default render layer")
check(fl.get("more") == [], "more is there without further pictures: %r" % fl)
st = decor.get("stones", {}).get("pics", [])
check([p[8:] for p in st] == [[[0.5, 0.25, 0.125, 1, 1]], [[0.5, 1, 1, 1, 0]], []],
      "a decorative's tint, blended as an overlay or multiplied; none for white: %r" % st)
check([p[8:] for p in decor.get("stains", {}).get("pics", [])] == [[[0.5, 0.25, 0.125, 1, 0]]], "a decal's tint is multiplied, as the game does")
check([[p[0], p[2]] for p in decor.get("boulders", {}).get("pics", [])]
      == [["__my-mod__/b-1.png", 0], ["__my-mod__/b-1.png", 20], ["__my-mod__/b-2.png", 0], ["__my-mod__/b-2.png", 20]],
      "a decorative's variants over several files: %r" % decor.get("boulders"))
check("nothing" not in decor, "a decorative without pictures is left out")
check(any("graphics list:" in str(s) for s in g.logged.values()), "the log says what was made")
ents = merged.get("ents", {})
sm = ents.get("my-smelter", {})
check(sm.get("n") == [["__my-mod__/graphics/entity/smelter.png", 0, 0, 200, 220, 0.5, 0, -0.25, None,
                         {"f": 8, "l": 4, "s": 1, "x": 0, "y": 0}]] and set(sm) == {"n", "kn"},
      "a machine's first frame and how its 8 frames run, shadow and light left out, one direction: %r" % sm)
check(sm.get("kn", [[0]])[0][0].endswith("smelter-fire.png") and sm["kn"][0][9].get("q") == [1, 2, 3, 2]
      and sm["kn"][0][9].get("s") == 0.5 and len(sm["kn"]) == 1,
      "what it adds while working (its working visualisation), frame order and speed; a light left out: %r" % sm.get("kn"))
an = ents.get("my-anim", {}).get("n", [[0] * 10])[0]
check(len(an) == 10 and an[9].get("fs") == ["__my-mod__/a-1.png", "__my-mod__/a-2.png"] and an[9].get("p") == 2
      and an[9].get("m") == "forward-then-backward", "a sheet over several files, lines a file, the run mode: %r" % an)
sp = ents.get("my-striped", {}).get("n", [[0] * 10])[0]
check(len(sp) == 10 and sp[9].get("st") == [["__my-mod__/s-1.png", 4, 2, 0, 0], ["__my-mod__/s-2.png", 4, 2, 0, 0]],
      "a striped animation's stripes: %r" % sp)
tu2 = ents.get("my-turret", {})
check("o" not in tu2.get("n", [[0] * 9])[0][-1] if len(tu2.get("n", [[0] * 9])[0]) == 10 else True,
      "a rotated sprite without frames has no animation")
dr = ents.get("my-drill", {})
check(dr.get("n", [[0]])[0][0].endswith("drill-N.png") and dr.get("e", [[0]])[0][0].endswith("drill-E.png") and "s" not in dr
      and dr.get("w", [[0] * 9])[0][8] == [1, 0, 0, 1], "four directions, only those unlike north, tint kept: %r" % dr)
tu = ents.get("my-turret", {})
check(tu.get("n", [[0, 0, 0]])[0][1:3] == [0, 0] and tu.get("e", [[0, 0, 0]])[0][1:3] == [200, 0]
      and tu.get("s", [[0, 0, 0]])[0][1:3] == [0, 80], "a rotated sprite's frames by direction: %r" % tu)
tk = ents.get("my-tank", {})
check(tk.get("n", [[""]])[0][0].endswith("tank.png"), "a storage tank's own picture, not its fluid flow's: %r" % tk)
se = ents.get("my-sender", {})
check(se.get("n", [[""]])[0][0].endswith("sender.png"), "a blank 1x1 base is passed over for base_animation: %r" % se)
tr = ents.get("my-tree", {})
check(len(tr.get("n", [])) == 2 and tr["n"][1][0].endswith("leaves.png"), "a tree's trunk and leaves: %r" % tr)
check("my-boom" not in ents, "effects aren't listed")
mi = ents.get("my-miner", {})
check([l[0].rsplit("/", 1)[-1] for l in mi.get("n", [])] == ["patch.png", "miner.png", "miner-glow.png", "miner-front.png"]
      and [l[0].rsplit("/", 1)[-1] for l in mi.get("kn", [])] == ["miner-fire.png"],
      "every layer Factorio draws at rest in its order (patch, picture, glow, always-drawn front), no shadow, additive or status lamp: %r" % mi)
gu = ents.get("my-gun", {})
check([l[0].rsplit("/", 1)[-1] for l in gu.get("n", [])] == ["gun-base.png", "gun-head.png"], "a turret's folded head over its base: %r" % gu)

# FORMAT 4: where wires meet an entity (1/64 tile), status lamps, combinators' symbols, `looks`, shortcuts' icons.
check(icons.get("shortcut", {}).get("my-shortcut") == [["__my-mod__/graphics/shortcut.png", 56, None, None, None]], "a shortcut's icon")
check(ents.get("my-pole", {}).get("cp") == [[0, -160, 32, -128, -32, -128], [0, -160, 16, -128, None, None]], "a pole's points, a row a picture: %r" % ents.get("my-pole"))
check(ents.get("wired-box", {}).get("cp") == [[16, 0, 32, 8]], "a chest's connector, no copper: %r" % ents.get("wired-box"))
check(dr.get("cp") == [[64, 0, 64, 32], [0, 64, 32, 64]] and dr.get("cpf") == [[-64, 0, -64, 32], [0, -64, 32, -64]],
      "a machine's connector, and a flipped one's: %r" % dr)
check("cpf" not in ents.get("wired-box", {}), "none where a flipped one has it in the same places: %r" % ents.get("wired-box"))
check(ents.get("my-signal", {}).get("cp") == [[32, 32, 16, 32], [64, 0, 64, 64]], "a rail signal's points, from its pictures on the ground: %r" % ents.get("my-signal"))
sw = ents.get("my-switch", {})
check(sw.get("cp") == [[-64, -32, 16, 64, 32, 64]] and sw.get("cp2") == [[64, -32, 16, 64, 32, 64]], "a power switch's two sides: %r" % sw)
dc = ents.get("my-decider", {})
check(dc.get("cp") == [[0, 64, 32, 64]] and dc.get("cp2") == [[0, -64, 32, -64]], "a combinator's input and output: %r" % dc)
check(dc.get("sy") == [["__my-mod__/signs.png", 0, 0, 30, 22], [30, 0], None, ["__my-mod__/other.png", 0, 0, 30, 22], None, None]
      and dc.get("sp") == [0.5, 0, -16, 0, -32, 0, -16, 0, -16], "its symbols in the order of `op`, and where: %r" % dc)
lamp = dr.get("st") or {}
check([l[0][0].rsplit("/", 1)[-1] for l in (lamp.get("n"), lamp.get("e")) if l] == ["lamp-N.png", "lamp-E.png"] and set(lamp) == {"c", "n", "e", "p"},
      "the status lamp's pictures, additive too, only those unlike north: %r" % lamp)
check(lamp.get("p") == [32, -64, 64, 0, 0, 0, 0, 0] and lamp.get("c") == [[1, 0, 0, 1], [1, 0, 0, 1], [1, 1, 0, 1], [1, 0, 0, 1], [1, 0, 0, 1], None,
                                                                            [0, 1, 0, 1], [0, 1, 0, 1]],
      "its light's places and colours, Factorio's defaults filled in (idle's, working's, none without power): %r" % lamp)
check("st" not in ents.get("my-miner", {}) or ents["my-miner"]["st"]["c"][0] == [1, 1, 1, 1], "white without colours")
lk = merged.get("looks", {})
check(lk.get("rt") == {"tinted-a": 1, "tinted-b": 1, "tinted-c": 2} and lk.get("tl") == {"1": ["ff8000ff", None, "0000ffff", None], "2": [None, None, None, "00ff0080"]},
      "recipes' tints, the same ones once, an odd one left out: %r %r" % (lk.get("rt"), lk.get("tl")))
check(lk.get("vt") == {"my-anim": [["__my-mod__/smoke.png", 3, 0], ["__my-mod__/liquid.png", 1, 1], ["__my-mod__/liquid-e.png", 1, 1]]}, "the pictures that take them, each direction's: %r" % lk.get("vt"))
check(lk.get("rs") == {"my-ore": [1000, 500, 100, 10]}, "ore stages, none for oil or an odd one: %r" % lk.get("rs"))
check(lk.get("bt") == {"my-module": ["ff0000ff", "0080ffff", None, None]} and lk.get("bn") == {"my-beacon": "ff0000ff"}, "beacon tints: %r %r" % (lk.get("bt"), lk.get("bn")))
check(lk.get("nw") == {"my-switch": 1, "wired-box": 2}, "wires not drawn: %r" % lk.get("nw"))
check(all(set(r) <= {"n", "e", "s", "w", "kn", "ke", "ks", "kw", "cp", "cp2", "cpf", "st", "sy", "sp"} for r in ents.values()), "no other keys")

# The client's validator accepts the parts as `gfx` messages.
for i, p in enumerate(parts):
    msg = {"t": "gfx", "k": 1, "fp": str(data.fp), "part": i + 1, "parts": n, "d": json.loads(p)}
    probs = protocol.problems(msg)
    check(not probs, "gfx part %d validates: %s" % (i + 1, probs))

# Small parts: every entry in exactly one part, each part valid JSON.
ex = lua.eval('require("scripts.gfx_extract")')
entries = ex.entries(g.data.raw)
small = ex.parts(entries, 400)
names = []
for i in range(1, len(small) + 1):
    obj = json.loads(small[i])
    for sec, v in obj.items():
        if sec in ("icons", "looks"):
            for kind, d in v.items():
                names += ["%s/%s/%s" % (sec, kind, k) for k in d]
        else:
            names += ["%s/%s" % (sec, k) for k in v]
check(len(small) > 3, "a small limit gives several parts (%d)" % len(small))
check(len(names) == len(set(names)) == len(entries), "each entry once: %d of %d" % (len(set(names)), len(entries)))

# The same prototypes in another order make the same text and fingerprint.
reordered = RAW.replace('["iron-plate"] = {', '["zz"] = { type = "item", name = "zz", icon = "__my-mod__/zz.png", stack_size = 1 }, ["iron-plate"] = {')
_, g2 = run(reordered, "")
_, g3 = run(RAW)
check(str(g3.data.raw["mod-data"]["zenith-graphics"].data.fp) == str(data.fp), "the same data, the same fingerprint")
check(str(g2.data.raw["mod-data"]["zenith-graphics"].data.fp) != str(data.fp), "other data, another fingerprint")
# The format is in the fingerprint (no separate version field the client would have to read):
# FORMAT 1's fingerprints stay as they were, a later format makes clients fetch the list again.
texts = lua.table_from(["{}", "{\"a\": 1}"])
check(data.v is None and ex.FORMAT == 4 and ex.fingerprint(texts, 1) == ex.fingerprint(texts)
      and ex.fingerprint(texts, 2) != ex.fingerprint(texts) and ex.fingerprint(texts, 4) != ex.fingerprint(texts, 3), "the format goes into the fingerprint, not a field")

# A data.raw the extractor can't read only costs the list.
_, g4 = run("return { item = setmetatable({}, { __pairs = function() error('boom') end }) }")
check(g4.data.raw["mod-data"] is None or g4.data.raw["mod-data"]["zenith-graphics"] is None, "no list after an error")
check(any("not made" in str(s) for s in g4.logged.values()), "the error is logged")

# JSON: escapes, numbers, nulls.
enc = ex.encode
check(enc(lua.eval('{ "a\\"b\\\\c", 1, 0.5, -0.0, 1e-7 }')) == '["a\\"b\\\\c",1,0.5,0,1e-07]', "encoding: %s" % enc(lua.eval('{ "a\\"b\\\\c", 1, 0.5, -0.0, 1e-7 }')))

# The planets with lightning (the 0.2.1 hotfix: planets.lua looks for lightning often only on those).
_, g5 = run("""return { planet = {
  fulgora = { type = "planet", name = "fulgora", lightning_properties = { search_radius = 10 } },
  nauvis = { type = "planet", name = "nauvis" },
  aaa = { type = "planet", name = "aaa", lightning_properties = {} },
} }""")
pl = g5.data.raw["mod-data"]["zenith-planets"] if g5.data.raw["mod-data"] else None
check(pl is not None and pl.data_type == "zenith-planets" and list(pl.data.lightning.values()) == ["aaa", "fulgora"],
      "zenith-planets lists the planets whose prototype has lightning, sorted: %r" % (list(pl.data.lightning.values()) if pl else None))
# Each planet's colour table by the time of day, and the game's own: files as "mod/path", "" for the identity; a row
# that isn't a time and a file is left out, and a planet without a table (or with a broken one) isn't listed.
_, g5b = run("""return { planet = {
  mossy = { type = "planet", name = "mossy", surface_render_parameters = { day_night_cycle_color_lookup = {
    { 0, "__my-planet__/graphics/lut/day.png" }, { 0.45, "__my-planet__/graphics/lut/night.png" }, { "x" }, { 0.8, "identity" } } } },
  nauvis = { type = "planet", name = "nauvis" },
  odd = { type = "planet", name = "odd", surface_render_parameters = { day_night_cycle_color_lookup = "nonsense" } },
}, ["utility-constants"] = { default = { type = "utility-constants", name = "default",
  daytime_color_lookup = { { 0, "identity" }, { 0.45, "__core__/graphics/color_luts/lut-night.png" } } } } }""")
pl = g5b.data.raw["mod-data"]["zenith-planets"].data
rows = lambda t: [list(r.values()) for r in t.values()] if t else None
check(rows(pl.luts["mossy"]) == [[0, "my-planet/graphics/lut/day.png"], [450, "my-planet/graphics/lut/night.png"], [800, ""]],
      "a mod's planet keeps its own colour table: %r" % rows(pl.luts["mossy"]))
check(rows(pl.lut) == [[0, ""], [450, "core/graphics/color_luts/lut-night.png"]] and pl.luts["nauvis"] is None and pl.luts["odd"] is None,
      "the game's own table is there for planets without one: %r" % rows(pl.lut))
_, g6 = run("return {}")
pl = g6.data.raw["mod-data"] and g6.data.raw["mod-data"]["zenith-planets"]
check(pl is not None and len(list(pl.data.lightning.values())) == 0, "and an empty list without planets")

# The electric energy interfaces whose window opens, and for whom.
_, g6 = run("""return { ["electric-energy-interface"] = {
  open = { name = "open", gui_mode = "all" }, admins = { name = "admins", gui_mode = "admins" },
  none = { name = "none", gui_mode = "none" }, default = { name = "default" },
} }""")
gm = g6.data.raw["mod-data"]["zenith-gui-modes"] if g6.data.raw["mod-data"] else None
check(gm is not None and dict(gm.data.eei.items()) == {"open": "all", "admins": "admins"}, "zenith-gui-modes lists the energy interfaces with a window")

# How fast crafting machines' animations may run (machine_looks.lua); one that can't be read is left out, not the list.
_, g7 = run("""return {
  ["assembling-machine"] = {
    a = { name = "a", perceived_performance = { minimum = 0.125, maximum = 2.5 } },
    b = { name = "b", perceived_performance = { maximum = 1/0 } },
    plain = { name = "plain" },
    still = { name = "still", match_animation_speed_to_activity = false },
    bad = { name = "bad", perceived_performance = 5 },
    text = { name = "text", perceived_performance = { minimum = "slow", maximum = 3 } },
  },
  furnace = { f = { name = "f", perceived_performance = { minimum = 0.25 } } },
  lab = { l = { name = "l", perceived_performance = { minimum = 1 } } },
}""")
looks = g7.data.raw["mod-data"]["zenith-machine-looks"]
pp = {k: list(v.values()) for k, v in looks.data.pp.items()} if looks else None
check(pp == {"a": [0.125, 2.5], "b": [0, 1e9], "f": [0.25, 1e9], "text": [0, 3]}, "zenith-machine-looks lists the limits: %r" % pp)
check(looks is not None and dict(looks.data.fixed.items()) == {"still": True}, "and the machines drawn at one speed")

# J11: each minable entity's own mining_sound, as the file of its first variation without its number:
# a Sound with variations, one with a filename, and a bare list (sound_variations); none for those
# without (a tree) or that can't be mined.
_, g7 = run("""return {
  ["simple-entity"] = {
    ["huge-rock"] = { type = "simple-entity", name = "huge-rock", minable = { mining_time = 2 },
      mining_sound = { variations = { { filename = "__base__/sound/axe-mining-stone-1.ogg", volume = 0.5 },
                                      { filename = "__base__/sound/axe-mining-stone-2.ogg", volume = 0.5 } } } },
    ["fake-rock"] = { type = "simple-entity", name = "fake-rock", mining_sound = { filename = "__base__/sound/x.ogg" } },
  },
  resource = { stone = { type = "resource", name = "stone", minable = { mining_time = 1 },
    mining_sound = { filename = "__core__/sound/axe-mining-stone.ogg" } } },
  plant = { ["yumako-tree"] = { type = "plant", name = "yumako-tree", minable = { mining_time = 0.5 },
    mining_sound = { { filename = "__space-age__/sound/mining/axe-mining-yumako-tree-1.ogg", volume = 0.6 } } } },
  tree = { ["tree-01"] = { type = "tree", name = "tree-01", minable = { mining_time = 0.5 } } },
  wall = { ["stone-wall"] = { type = "wall", name = "stone-wall", minable = { mining_time = 0.2 },
    repair_sound = { { filename = "__base__/sound/manual-repair-simple-1.ogg", volume = 0.5 },
                     { filename = "__base__/sound/manual-repair-simple-2.ogg", volume = 0.5 } } } },
  ["assembling-machine"] = { ["assembling-machine-1"] = { type = "assembling-machine", name = "assembling-machine-1" } },
}""")
md = g7.data.raw["mod-data"] and g7.data.raw["mod-data"]["zenith-mining-sounds"]
ms = {k: v for k, v in md.data.ms.items()} if md is not None else None
check(ms == {"huge-rock": "base/sound/axe-mining-stone", "stone": "core/sound/axe-mining-stone",
             "yumako-tree": "space-age/sound/mining/axe-mining-yumako-tree"},
      "J11: zenith-mining-sounds has each minable entity's own mining sound: %r" % ms)
# K13: and each entity's own repair_sound the same way (a wall's hammering); none for one without.
rs = {k: v for k, v in md.data.rs.items()} if md is not None and md.data.rs is not None else None
check(rs == {"stone-wall": "base/sound/manual-repair-simple"},
      "K13: zenith-mining-sounds has each entity's own repair sound: %r" % rs)

# v032-open-sounds: entities' open_sound / close_sound as [prefix, volume x 100] (a Sound table, a bare file name,
# variations with the first one's volume, none -> 100); not an item's (a blueprint's window: no selection box);
# UtilitySounds machine_gui_open / close as `ou`.
_, g8 = run("""return {
  container = {
    ["iron-chest"] = { type = "container", name = "iron-chest", selection_box = { { -0.5, -0.5 }, { 0.5, 0.5 } },
      open_sound = { filename = "__base__/sound/metallic-chest-open.ogg", volume = 0.43 },
      close_sound = { filename = "__base__/sound/metallic-chest-close.ogg", volume = 0.3 } },
    ["mod-chest"] = { type = "container", name = "mod-chest", selection_box = { { -0.5, -0.5 }, { 0.5, 0.5 } },
      open_sound = "__my-mod__/sound/lid.ogg",
      close_sound = { variations = { { filename = "__my-mod__/sound/shut-1.ogg", volume = 0.8 },
                                     { filename = "__my-mod__/sound/shut-2.ogg", volume = 0.8 } } } },
    ["plain-chest"] = { type = "container", name = "plain-chest", selection_box = { { -0.5, -0.5 }, { 0.5, 0.5 } } },
  },
  blueprint = { blueprint = { type = "blueprint", name = "blueprint", open_sound = "__base__/sound/item-open.ogg" } },
  ["entity-ghost"] = { ["entity-ghost"] = { type = "entity-ghost", name = "entity-ghost",
    open_sound = { category = "gui-effect", filename = "__base__/sound/open-close/ghost-entity-open.ogg", volume = 0.7 } } },
  ["utility-sounds"] = { default = { type = "utility-sounds", name = "default",
    machine_gui_open = { filename = "__core__/sound/machine-gui-open.ogg", volume = 0.5 },
    machine_gui_close = { filename = "__core__/sound/machine-gui-close.ogg", volume = 0.29 } } },
}""")
md8 = g8.data.raw["mod-data"]["zenith-mining-sounds"].data
tolist = lambda t: [t[1], t[2]] if t is not None else None
os8 = {k: tolist(v) for k, v in md8.os.items()}
cs8 = {k: tolist(v) for k, v in md8.cs.items()}
check(os8 == {"iron-chest": ["base/sound/metallic-chest-open", 43], "mod-chest": ["my-mod/sound/lid", 100],
             "entity-ghost": ["base/sound/open-close/ghost-entity-open", 70]},
      "v032-open-sounds: open_sound per entity, a bare file name too, the ghost's (no selection box), no item's: %r" % os8)
check(cs8 == {"iron-chest": ["base/sound/metallic-chest-close", 30], "mod-chest": ["my-mod/sound/shut", 80]},
      "v032-open-sounds: close_sound per entity, variations with their volume: %r" % cs8)
check(md8.ou is not None and [tolist(md8.ou[1]), tolist(md8.ou[2])] == [["core/sound/machine-gui-open", 50], ["core/sound/machine-gui-close", 29]],
      "v032-open-sounds: ou the UtilitySounds machine_gui_open / close")
check(g7.data.raw["mod-data"]["zenith-mining-sounds"].data.ou is None, "and no ou without utility-sounds")

# v032-snd-w3: entities' own build_sound / mined_sound / rotated_sound ([prefix, volume x 100]), the entity-ghost's
# build sounds by size (gb), vehicles' engine/no-fuel/brake sounds (vs), tiles' TileBuildSound (or one Sound) and
# mined sound (ts), use-on-self capsules' eat sound (cu), UtilityConstants' size thresholds (ua, ba).
_, g9 = run("""return {
  tree = { ["tree-01"] = { type = "tree", name = "tree-01", selection_box = { { -0.5, -0.5 }, { 0.5, 0.5 } },
    mined_sound = { { filename = "__base__/sound/particles/tree-mined-1.ogg", volume = 0.4 },
                    { filename = "__base__/sound/particles/tree-mined-2.ogg", volume = 0.4 } } } },
  plant = { ["yumako-tree"] = { type = "plant", name = "yumako-tree", selection_box = { { -0.5, -0.5 }, { 0.5, 0.5 } },
    build_sound = { filename = "__space-age__/sound/entity/plants/build-organic.ogg", volume = 0.5 } } },
  ["mod-thing"] = { ["mod-thing"] = { type = "mod-thing", name = "mod-thing", selection_box = { { -1, -1 }, { 1, 1 } },
    rotated_sound = "__my-mod__/sound/click.ogg" } },
  ["entity-ghost"] = { ["entity-ghost"] = { type = "entity-ghost", name = "entity-ghost",
    build_sound = { filename = "__core__/sound/build-ghost-small.ogg", volume = 0.6 },
    medium_build_sound = { filename = "__core__/sound/build-ghost-medium.ogg", volume = 0.7 },
    large_build_sound = { filename = "__core__/sound/build-ghost-large.ogg", volume = 0.7 },
    mined_sound = { filename = "__core__/sound/deconstruct-ghost.ogg", volume = 0.4 } } },
  car = { car = { type = "car", name = "car", selection_box = { { -0.7, -1 }, { 0.7, 1 } },
    working_sound = { activate_sound = { filename = "__base__/sound/car-engine-start.ogg", volume = 0.67 },
                      deactivate_sound = { filename = "__base__/sound/car-engine-stop.ogg", volume = 0.67 } },
    sound_no_fuel = { filename = "__base__/sound/fight/car-no-fuel-1.ogg", volume = 0.6 },
    stop_trigger_speed = 0.15,
    stop_trigger = { { type = "play-sound", sound = { filename = "__base__/sound/car-breaks.ogg", volume = 0.2 } } } } },
  tile = {
    concrete = { type = "tile", name = "concrete",
      build_sound = { small = { variations = { { filename = "__core__/sound/building-concrete-small-1.ogg", volume = 1 } } },
                      medium = { filename = "__core__/sound/building-concrete-medium-1.ogg", volume = 0.8 },
                      large = { filename = "__core__/sound/building-concrete-large-1.ogg", volume = 0.5 } },
      mined_sound = { filename = "__base__/sound/deconstruct-bricks.ogg", volume = 0.8 } },
    ["mod-floor"] = { type = "tile", name = "mod-floor", build_sound = { filename = "__my-mod__/sound/floor.ogg", volume = 0.3 } },
    ["grass-1"] = { type = "tile", name = "grass-1" },
  },
  capsule = {
    ["raw-fish"] = { type = "capsule", name = "raw-fish", capsule_action = { type = "use-on-self", attack_parameters = {
      ammo_type = { action = { type = "direct", action_delivery = { type = "instant", target_effects = {
        { type = "damage", damage = { type = "physical", amount = -80 } },
        { type = "play-sound", sound = { { filename = "__base__/sound/eat-1.ogg", volume = 0.6 } } } } } } } } } },
    grenade = { type = "capsule", name = "grenade", capsule_action = { type = "throw", attack_parameters = {} } },
  },
  ["utility-constants"] = { default = { type = "utility-constants", name = "default",
    small_area_size = 1.5, medium_area_size = 6.5, large_area_size = 15, huge_area_size = 26,
    small_blueprint_area_size = 50, medium_blueprint_area_size = 200, large_blueprint_area_size = 400 } },
}""")
md9 = g9.data.raw["mod-data"]["zenith-mining-sounds"].data
pairs9 = lambda t: {k: tolist(v) for k, v in t.items()} if t is not None else None
check(pairs9(md9.bd) == {"yumako-tree": ["space-age/sound/entity/plants/build-organic", 50]},
      "v032-snd-w3: bd an entity's own build_sound (the ghost's are gb, not bd): %r" % pairs9(md9.bd))
check(pairs9(md9.md) == {"tree-01": ["base/sound/particles/tree-mined", 40], "entity-ghost": ["core/sound/deconstruct-ghost", 40]},
      "v032-snd-w3: md each entity's own mined_sound, a tree's tree-mined, the ghost's: %r" % pairs9(md9.md))
check(pairs9(md9.rd) == {"mod-thing": ["my-mod/sound/click", 100]}, "v032-snd-w3: rd a rotated_sound: %r" % pairs9(md9.rd))
gb9 = [tolist(md9.gb[i]) if md9.gb[i] != 0 else 0 for i in range(1, 5)] if md9.gb is not None else None
check(gb9 == [["core/sound/build-ghost-small", 60], ["core/sound/build-ghost-medium", 70], ["core/sound/build-ghost-large", 70], 0],
      "v032-snd-w3: gb the entity-ghost's build sounds by size, 0 for a missing huge: %r" % gb9)
vs9 = md9.vs["car"] if md9.vs is not None else None
vs9 = [tolist(vs9[i]) if vs9[i] != 0 else 0 for i in range(1, 5)] + [vs9[5]] if vs9 is not None else None
check(vs9 == [["base/sound/car-engine-start", 67], ["base/sound/car-engine-stop", 67], ["base/sound/fight/car-no-fuel", 60],
              ["base/sound/car-breaks", 20], 150],
      "v032-snd-w3: vs a car's engine start/stop, no fuel, brakes (stop_trigger's play-sound) and brake speed: %r" % vs9)
ts9 = {k: [tolist(v[i]) if v[i] != 0 else 0 for i in range(1, 5)] for k, v in md9.ts.items()} if md9.ts is not None else None
check(ts9 == {"concrete": [["core/sound/building-concrete-small", 100], ["core/sound/building-concrete-medium", 80],
                           ["core/sound/building-concrete-large", 50], ["base/sound/deconstruct-bricks", 80]],
              "mod-floor": [["my-mod/sound/floor", 30]] * 3 + [0]},
      "v032-snd-w3: ts a tile's build sounds by size (one Sound for all three) and mined sound, none for grass: %r" % ts9)
check(pairs9(md9.cu) == {"raw-fish": ["base/sound/eat", 60]}, "v032-snd-w3: cu raw fish's eat sound, not a thrown capsule's: %r" % pairs9(md9.cu))
check(md9.ua is not None and list(md9.ua.values()) == [1.5, 6.5, 15, 26] and list(md9.ba.values()) == [50, 200, 400],
      "v032-snd-w3: ua / ba UtilityConstants' size thresholds")
check(g7.data.raw["mod-data"]["zenith-mining-sounds"].data.ua is None, "and no ua without utility-constants")

# Step 5 task 3a: the steps' sounds (zenith-step-sounds): tiles, rails, resources, decoratives, armours and
# the two utility sounds, each sound once, a mod's oddly named files as a list, and a broken walking_sound
# (a string, or a file outside any mod) costing only its own entry: left out, so the client plays its
# table there, not silence (silent, 0, only for no walking_sound at all).
STEP_RAW = """
local function vars(prefix, n, volume)
  local out = {}
  for i = 1, n do out[i] = { filename = prefix .. "-" .. i .. ".ogg", volume = volume } end
  return out
end
return {
  tile = {
    ["grass-1"] = { type = "tile", name = "grass-1", walking_sound = { variations = vars("__base__/sound/walking/grass", 10, 0.8) } },
    ["grass-2"] = { type = "tile", name = "grass-2", walking_sound = { variations = vars("__base__/sound/walking/grass", 10, 0.8) } },
    ["dirt-1"] = { type = "tile", name = "dirt-1", walking_sound = vars("__base__/sound/walking/sand", 9, 0.8) },
    ["lab-white"] = { type = "tile", name = "lab-white", walking_sound = { filename = "__base__/sound/walking/concrete-1.ogg", volume = 0.5 } },
    ["one-file"] = { type = "tile", name = "one-file", walking_sound = { filename = "__my-mod__/sound/thud.ogg" } },
    ["odd-floor"] = { type = "tile", name = "odd-floor", walking_sound = { variations = {
      { filename = "__my-mod__/sound/floor/clank_a.ogg", min_volume = 0.4, max_volume = 0.6 },
      { filename = "__my-mod__/sound/floor/clank_b.ogg", min_volume = 0.4, max_volume = 0.6 } } } },
    ["deepwater"] = { type = "tile", name = "deepwater" },
    ["broken-tile"] = { type = "tile", name = "broken-tile", walking_sound = "__base__/sound/walking/grass-1.ogg" },
    ["no-mod-tile"] = { type = "tile", name = "no-mod-tile", walking_sound = { filename = "sound/walking/odd.ogg" } },
  },
  ["straight-rail"] = { ["straight-rail"] = { type = "straight-rail", name = "straight-rail",
    walking_sound = { variations = vars("__base__/sound/walking/rails/rails", 12, 0.6) } } },
  ["curved-rail-a"] = { ["curved-rail-a"] = { type = "curved-rail-a", name = "curved-rail-a",
    walking_sound = { variations = vars("__base__/sound/walking/rails/rails", 12, 0.6) } } },
  resource = {
    ["crude-oil"] = { type = "resource", name = "crude-oil", walking_sound = { variations = vars("__base__/sound/walking/resources/oil", 7, 0.7) } },
    ["iron-ore"] = { type = "resource", name = "iron-ore" },
    ["odd-ore"] = { type = "resource", name = "odd-ore", walking_sound = { filename = 7 } },
  },
  ["optimized-decorative"] = {
    ["brown-asterisk"] = { type = "optimized-decorative", name = "brown-asterisk",
      walking_sound = { variations = vars("__base__/sound/walking/plant/plant", 5, 0.4) } },
    ["small-rock"] = { type = "optimized-decorative", name = "small-rock" },
  },
  armor = {
    ["mech-armor"] = { type = "armor", name = "mech-armor",
      steps_sound = { variations = vars("__space-age__/sound/entity/mech-armor/mech-armor-steps-metallic", 5, 0.2) },
      moving_sound = { variations = vars("__space-age__/sound/entity/mech-armor/mech-armor-moves", 10, 0.4) } },
    ["power-armor"] = { type = "armor", name = "power-armor" },
  },
  unit = { ["small-biter"] = { type = "unit", name = "small-biter", collision_box = {}, walking_sound = { filename = "__base__/sound/x.ogg" },
    working_sound = { sound = { variations = vars("__base__/sound/creatures/biter-call", 5, 0.4) }, probability = 1 / 720, max_sounds_per_prototype = 2 },
    dying_sound = { variations = vars("__base__/sound/creatures/biter-death", 5, 0.5) }, dying_explosion = "small-biter-die" },
    ["odd-unit"] = { type = "unit", name = "odd-unit", collision_box = {}, warcry = 5, dying_sound = { filename = 3 } } },
  explosion = { ["small-biter-die"] = { type = "explosion", name = "small-biter-die", created_effect = { type = "direct",
    action_delivery = { type = "instant", target_effects = { { type = "create-particle" }, { type = "play-sound", sound = { filename = "__base__/sound/particles/small-gore-1.ogg", volume = 0.7 } } } } } } },
  gate = { gate = { type = "gate", name = "gate", selection_box = {}, opening_sound = { variations = vars("__base__/sound/gate-open", 5, 0.5) },
    closing_sound = { filename = "__base__/sound/gate-close-1.ogg" } } },
  ["agricultural-tower"] = { tower = { type = "agricultural-tower", name = "tower", collision_box = {},
    arm_extending_sound = { sound = { filename = "__x__/arm.ogg" }, stopped_sound = { filename = "__x__/arm-stop.ogg" } } } },
  ["mining-drill"] = { ["roving-drill"] = { type = "mining-drill", name = "roving-drill", collision_box = {},
    working_sound = { sound = { filename = "__x__/hum.ogg" }, sound_accents = { { sound = { filename = "__x__/start.ogg" }, play_for_working_visualisation = "head", frame = 8 } } },
    drilling_sound = { sound = { filename = "__x__/drill.ogg" } }, drilling_sound_animation_start_frame = 2, drilling_sound_animation_end_frame = 5,
    moving_sound = { sound = { filename = "__x__/move.ogg" }, stopped_sound = { filename = "__x__/move-stop.ogg" } },
    graphics_set = { shift_animation_waypoint_stop_duration = 12, shift_animation_transition_duration = 8, working_visualisations = { { name = "head", animated_shift = true,
      animation = { layers = { { filename = "a.png", frame_count = 2, frame_sequence = { 1, 2, 1, 2, 1, 2 }, animation_speed = 0.5 } } } } } } } },
  car = { ["dune-car"] = { type = "car", name = "dune-car", collision_box = { { -1, -1 }, { 1, 1 } }, deliver_category = "vehicle", impact_speed_to_volume_ratio = 4 } },
  ["deliver-impact-combination"] = { ["vehicle-tree"] = { type = "deliver-impact-combination", name = "vehicle-tree", deliver_category = "vehicle", impact_category = "tree",
    trigger_effect_item = { type = "play-sound", sound = { filename = "__base__/sound/car-tree-wood-impact-1.ogg", volume = 0.6 } } } },
  tree = { ["odd-tree"] = { type = "tree", name = "odd-tree", collision_box = { { -1, -1 }, { 1, 1 } }, impact_category = "tree" } },
  fire = { ["fire-flame"] = { type = "fire", name = "fire-flame", working_sound = { sound = { filename = "__base__/sound/fire-1.ogg", volume = 0.7 } } } },
  ["night-vision-equipment"] = { ["night-vision-equipment"] = { type = "night-vision-equipment", name = "night-vision-equipment",
    activate_sound = { filename = "__base__/sound/nightvision-on.ogg", volume = 0.5 },
    deactivate_sound = { filename = "__base__/sound/nightvision-off.ogg", volume = 0.5 } } },
  ["utility-sounds"] = { default = { type = "utility-sounds", name = "default",
    metal_walking_sound = vars("__core__/sound/walking/transport-belt", 9, 0.6),
    heat_pipe_walking_sound = vars("__core__/sound/walking/heat-pipe", 5, 0.7) } },
}
"""
_, g8 = run(STEP_RAW)
sd = g8.data.raw["mod-data"] and g8.data.raw["mod-data"]["zenith-step-sounds"]


def py(v):
    if lupa_type(v) == "table":
        items = list(v.items())
        if items and all(isinstance(k, int) for k, _ in items) and sorted(k for k, _ in items) == list(range(1, len(items) + 1)):
            return [py(v[i]) for i in range(1, len(items) + 1)]
        return {k: py(x) for k, x in items}
    return v


lupa_type = lua52.lua_type

# Programmable speakers (speaker_notes.lua): each note's whole file (its number is the note, not a variation) and
# volume, how far it carries; a mod's note with variations by its first, a cyclic one by its middle, one with neither 0.
_, gsp = run("""return { ["programmable-speaker"] = {
  ["programmable-speaker"] = { type = "programmable-speaker", name = "programmable-speaker", audible_distance_modifier = 2, instruments = {
    { name = "drum-kit", notes = { { name = "kick-1", sound = { filename = "__base__/sound/programmable-speaker/kit-01.ogg" } },
                                   { name = "kick-2", sound = { filename = "__base__/sound/programmable-speaker/kit-02.ogg", volume = 0.5 } } } },
    { name = "odd", notes = { { name = "a", sound = { variations = { { filename = "__my-mod__/a-1.ogg", volume = 0.25 }, { filename = "__my-mod__/a-2.ogg" } } } },
                              { name = "b", cyclic_sound = { begin_sound = "__my-mod__/b-in.ogg", middle_sound = { filename = "__my-mod__/b.ogg" } } },
                              { name = "c" } } } } },
  mute = { type = "programmable-speaker", name = "mute" },
} }""")
spd = gsp.data.raw["mod-data"] and gsp.data.raw["mod-data"]["zenith-speakers"]
spl = py(spd.data.sp) if spd is not None else {}
check(spl.get("programmable-speaker") == {"r": 200, "n": [
          [["base/sound/programmable-speaker/kit-01.ogg", 100], ["base/sound/programmable-speaker/kit-02.ogg", 50]],
          [["my-mod/a-1.ogg", 25], ["my-mod/b.ogg", 100], 0]]}
      and spl.get("mute", {}).get("r") == 100, f"zenith-speakers: every note's file and volume: {spl}")

step = py(sd.data) if sd is not None else {}
snd = step.get("s", [])


def sound(i):
    return snd[i - 1] if i else None


tile = step.get("tile", {})
check(sd is not None and sd.data_type == "zenith-step-sounds", "zenith-step-sounds is a mod-data prototype")
check(sound(tile.get("grass-1")) == ["base/sound/walking/grass", 80, 10] and tile.get("grass-1") == tile.get("grass-2"),
      f"steps: a tile's variations as their prefix, volume and count, the same sound listed once: {sound(tile.get('grass-1'))}")
check(sound(tile.get("dirt-1")) == ["base/sound/walking/sand", 80, 9],
      f"steps: a bare list of variations (sound_variations), dirt-1's sand as Factorio has it: {sound(tile.get('dirt-1'))}")
check(sound(tile.get("lab-white")) == ["base/sound/walking/concrete", 50, 1] and sound(tile.get("one-file")) == ["my-mod/sound/thud", 100, 1],
      f"steps: a bare filename, numbered or not, volume 1 when none is given: {sound(tile.get('lab-white'))} {sound(tile.get('one-file'))}")
check(sound(tile.get("odd-floor")) == [["my-mod/sound/floor/clank_a.ogg", "my-mod/sound/floor/clank_b.ogg"], 50, 2],
      f"steps: a mod's oddly named files as their list, min and max volume's middle: {sound(tile.get('odd-floor'))}")
check(tile.get("deepwater") == 0 and len(tile) == 7,
      f"steps: a tile without a sound listed silent (0), the others still there: {tile}")
check("broken-tile" not in tile and "no-mod-tile" not in tile,
      f"steps: a tile whose sound can't be read left out (the client's table), not silent: {tile}")
ent = step.get("entity", {})
check(sound(ent.get("straight-rail")) == ["base/sound/walking/rails/rails", 60, 12] and ent.get("curved-rail-a") == ent.get("straight-rail")
      and sound(ent.get("crude-oil")) == ["base/sound/walking/resources/oil", 70, 7] and set(ent) == {"straight-rail", "curved-rail-a", "crude-oil"},
      f"steps: rails and resources with a walking sound; not a biter's, nor ore without one or with one that can't be read: {ent}")
dec = step.get("decorative", {})
check(sound(dec.get("brown-asterisk")) == ["base/sound/walking/plant/plant", 40, 5] and set(dec) == {"brown-asterisk"},
      f"steps: a decorative's rustle: {dec}")
arm = step.get("armor", {})
check([sound(i) for i in arm.get("mech-armor", [])] == [["space-age/sound/entity/mech-armor/mech-armor-steps-metallic", 20, 5],
      ["space-age/sound/entity/mech-armor/mech-armor-moves", 40, 10]] and "power-armor" not in arm,
      f"steps: an armour's steps and moving sounds: {arm}")
check([sound(i) for i in step.get("u", [])] == [["core/sound/walking/transport-belt", 60, 9], ["core/sound/walking/heat-pipe", 70, 5]],
      f"steps: the utility sounds, metal (belts) and heat pipes: {step.get('u')}")
check([sound(i) for i in step.get("nv", [])] == [["base/sound/nightvision-on", 50, 1], ["base/sound/nightvision-off", 50, 1]],
      f"steps: the night vision equipment's activate and deactivate sounds: {step.get('nv')}")
ev = step.get("events", {})
biter = ev.get("small-biter", {})
check(sound(biter.get("ws")) == ["base/sound/creatures/biter-call", 40, 5] and biter.get("wp") == 1389 and biter.get("wm") == 2
      and sound(biter.get("dy")) == ["base/sound/creatures/biter-death", 50, 5] and sound(biter.get("dx")) == ["base/sound/particles/small-gore", 70, 1],
      f"steps: a biter's call with its chance and cap, its death and its dying explosion's splash: {biter}")
check(sound(ev.get("gate", {}).get("op")) == ["base/sound/gate-open", 50, 5] and sound(ev.get("gate", {}).get("cl")) == ["base/sound/gate-close", 100, 1],
      f"steps: a gate's opening and closing: {ev.get('gate')}")
check(sound(ev.get("tower", {}).get("ax")) == ["x/arm", 100, 1] and sound(ev.get("tower", {}).get("ay")) == ["x/arm-stop", 100, 1],
      f"steps: an interruptible sound and what it stops with: {ev.get('tower')}")
check("odd-unit" not in ev and "small-biter-die" not in ev, f"steps: sounds that can't be read left out, the rest kept: {set(ev)}")
check([sound(i) for i in step.get("named", {}).get("fire-flame", [])] == [["base/sound/fire", 70, 1], None],
      f"steps: a fire's sound by its name: {step.get('named')}")
roving = ev.get("roving-drill", {})
check([sound(roving.get(k))[0] for k in ("dr", "dm", "dn")] == ["x/drill", "x/move", "x/move-stop"]
      and [roving.get(k) for k in ("da", "db", "dw", "dl")] == [4, 10, 12, 20]
      and [r[:3] for r in step.get("accents", {}).get("roving-drill", [])] == [[10, 500, 8]],
      f"steps: a drill's drilling and moving with their ticks, its accent once a round: {roving} {step.get('accents')}")
crash = step.get("crash", {})
check(crash.get("by", {}).get("dune-car") == ["vehicle", 4] and crash.get("of", {}).get("odd-tree") == "tree"
      and sound(crash.get("s", {}).get("vehicle/tree")) == ["base/sound/car-tree-wood-impact", 60, 1],
      f"steps: a vehicle's crash into a tree: {crash}")
check(len({json.dumps(x) for x in snd}) == len(snd), "steps: each sound once")

# One sound listing more files than a part holds keeps those that fit, with a log line.
fit_mod = lua52.LuaRuntime(unpack_returned_tuples=True)
fit_mod.globals().package.path = str(MOD / "?.lua") + ";" + fit_mod.globals().package.path
fit_mod.execute("fit_log = {}; function log(s) fit_log[#fit_log + 1] = s end")
fitter = fit_mod.execute('return require("scripts.step_sounds")')
big = fit_mod.execute("""
local files = {}
for i = 1, 200 do files[i] = "a-mod/sound/walking/a-rather-long-and-unnumbered-step-file-name_" .. i .. ".ogg" end
return { files, 70, 200 }""")
fitted = py(fitter.fit(big, 3))
fitted_size = len(json.dumps({"t": "steps", "part": 1, "parts": 1, "s": [fitted]}, separators=(",", ":")))
check(0 < fitted[2] == len(fitted[0]) < 200 and fitted[0] == py(big)[0][:fitted[2]] and fitted_size < 4096
      and len(list(fit_mod.globals().fit_log.values())) == 1,
      f"steps: a sound with too many files for a part cut to fit ({fitted[2]} of 200, {fitted_size} bytes), logged once")
small = fit_mod.execute('return { "base/sound/walking/grass", 80, 10 }')
check(fit_mod.eval("function(m, s) return m.fit(s, 1) == s end")(fitter, small), "steps: a sound that fits is left as it is")

# Without the utility sounds or any tile, and with nothing at all, a list is still made.
_, g9 = run("return {}")
sd9 = g9.data.raw["mod-data"] and g9.data.raw["mod-data"]["zenith-step-sounds"]
check(sd9 is not None and py(sd9.data.u) == [0, 0], "steps: an empty list without prototypes")

# The runtime side: the messages from the list, in parts under PART_BYTES, the sounds first; none without a list.
rt = lua52.LuaRuntime(unpack_returned_tuples=True)
rt.globals().package.path = str(MOD / "?.lua") + ";" + rt.globals().package.path
steps_mod = rt.execute('return require("scripts.step_sounds")')
rt.execute("prototypes = { mod_data = {} }")
reg = rt.eval("{ tile_id = function(n) return 1 end, entity_id = function(n) return 1 end, decorative_id = function(n) return 1 end, item_id = function(n) return 1 end }")
check(len(list(steps_mod.messages(reg).values())) == 0, "steps: no message when the data stage made no list (the client keeps its table)")
rt2 = lua52.LuaRuntime(unpack_returned_tuples=True)
rt2.globals().package.path = str(MOD / "?.lua") + ";" + rt2.globals().package.path
steps_mod2 = rt2.execute('return require("scripts.step_sounds")')
rt2.execute("""
local s, tile = {}, {}
for i = 1, 300 do s[i] = { "a-mod/sound/walking/ground-number-" .. i, 70, 6 }; tile["t" .. i] = i end
tile.missing = 5
prototypes = { mod_data = { ["zenith-step-sounds"] = { get = function(k)
  return ({ s = s, tile = tile, entity = {}, decorative = {}, armor = {}, u = { 1, 0 } })[k] end } } }
ids = {}
for i = 1, 300 do ids["t" .. i] = i end
""")
reg2 = rt2.eval("{ tile_id = function(n) return ids[n] or 0 end, entity_id = function() return 0 end, decorative_id = function() return 0 end, item_id = function() return 0 end }")
msgs2 = [py(m) for m in steps_mod2.messages(reg2).values()]
sizes = [len(json.dumps(m, separators=(",", ":"))) for m in msgs2]
all_s = [e for m in msgs2 for e in m.get("s", [])]
all_tl = [e for m in msgs2 for e in m.get("tl", [])]
check(len(msgs2) >= 4 and all(sz < 4096 for sz in sizes) and [m["part"] for m in msgs2] == list(range(1, len(msgs2) + 1))
      and all(m["parts"] == len(msgs2) for m in msgs2) and len(all_s) == 300 and len(all_tl) == 300
      and msgs2[0]["u"] == [1, 0] and all("u" not in m for m in msgs2[1:]),
      f"steps: a long list in parts each under the smallest byte budget, every entry once, an unknown name left out: {sizes}")
first_tl = next(i for i, m in enumerate(msgs2) if "tl" in m)
check(all("s" not in m for m in msgs2[first_tl + 1:]), "steps: the sounds come before the names that point at them")
for m in msgs2:
    m.update({"k": 1, "r": 1, "t": "steps"})
    for problem in protocol.problems(m):
        check(False, f"steps: protocol: {problem}")

# --- smoke_data.lua: machines' smoke sources and standing effects (`smk`) ----------------------------------------
SMOKE_RAW = """
local function gas(w) return { filename = "__base__/graphics/gas-" .. w .. ".png", width = w, height = 188, frame_count = 47, line_length = 16,
  animation_speed = 0.3, scale = 1.5, shift = { -0.0625, -4 }, tint = { r = 0.06, g = 0.06, b = 0.06, a = 0.2 } } end
return {
  ["trivial-smoke"] = {
    smoke = { type = "trivial-smoke", name = "smoke", duration = 600, fade_away_duration = 600, spread_duration = 600, start_scale = 0.2,
      color = { r = 0.4, g = 0.4, b = 0.4, a = 0.4 }, animation = { filename = "__base__/graphics/smoke.png", width = 152, height = 120, frame_count = 60, line_length = 5 } },
    still = { type = "trivial-smoke", name = "still", duration = 60, affected_by_wind = false, movement_slow_down_factor = 0,
      color = { 128, 128, 128 }, animation = { filename = "__base__/graphics/smoke.png", width = 152, height = 120, frame_count = 60, line_length = 5 } } },
  furnace = {
    ["stone-furnace"] = { type = "furnace", name = "stone-furnace", collision_box = { { -1, -1 }, { 1, 1 } }, energy_source = { type = "burner",
      smoke = { { name = "smoke", deviation = { 0.1, 0.1 }, frequency = 5, position = { 0.5, -0.8 }, starting_vertical_speed = 0.08 } } } },
    ["odd-furnace"] = { type = "furnace", name = "odd-furnace", collision_box = {}, energy_source = { type = "burner", smoke = { 7, { name = "none", frequency = 3 } } } } },
  boiler = { boiler = { type = "boiler", name = "boiler", collision_box = {}, energy_source = { type = "burner", smoke = { { name = "still", frequency = 15,
      north_position = { -1, -1.5 }, east_position = { 0.6, -2 }, south_position = { 1, -1 }, west_position = { -0.6, -0.25 } } } } } },
  generator = { ["steam-engine"] = { type = "generator", name = "steam-engine", collision_box = {}, energy_source = { type = "electric" },
      smoke = { { name = "smoke", north_position = { 0.9, 0 }, east_position = { -2, -2 }, frequency = 10 / 32, starting_vertical_speed = 0.08 } } } },
  car = { car = { type = "car", name = "car", collision_box = {}, energy_source = { type = "burner", smoke = { { name = "smoke", frequency = 200 } } } } },
  ["assembling-machine"] = { ["chemical-plant"] = { type = "assembling-machine", name = "chemical-plant", collision_box = {}, energy_source = { type = "electric" },
      graphics_set = { working_visualisations = { { animation = { filename = "__base__/graphics/chemical-plant-smoke-outer.png" } } } } },
    lathe = { type = "assembling-machine", name = "lathe", collision_box = {}, energy_source = { type = "electric" } } },
  ["furnace-mod"] = { ["flare-stack"] = { type = "furnace", name = "flare-stack", collision_box = {}, energy_source = { type = "electric" },
      graphics_set = { working_visualisations = {
        { animation = { layers = {
          { filename = "__Flare Stack__/graphics/fire.png", frame_count = 29, width = 48, height = 105, shift = { 0, -4.3 }, scale = 0.5, draw_as_glow = true },
          { filename = "__Flare Stack__/graphics/glow-top.png", repeat_count = 29, width = 320, height = 320, draw_as_light = true } } } },
        { animation = { layers = { { filename = "__Flare Stack__/graphics/smoke.png", frame_count = 29, width = 48, height = 105 } } } },
        { always_draw = true, animation = { filename = "__Flare Stack__/graphics/smoke.png", frame_count = 29, width = 48, height = 105 } },
        { apply_recipe_tint = "primary", animation = { filename = "__Flare Stack__/graphics/smoke.png", frame_count = 29, width = 48, height = 105 } },
        { animation = { filename = "__Flare Stack__/graphics/gears.png", frame_count = 29, width = 48, height = 105 } },
        { animation = { filename = "__base__/graphics/smoke.png", frame_count = 29, width = 48, height = 105 } },
        { animation = { filename = "__recycler__/graphics/smoke.png", frame_count = 29, width = 48, height = 105 } },
        { animation = { filename = "__Flare Stack__/graphics/smoke-still.png", width = 48, height = 105 } } } } } },
  resource = { ["crude-oil"] = { type = "resource", name = "crude-oil", collision_box = {}, draw_stateless_visualisation_under_building = false,
      stateless_visualisation = { { count = 1, render_layer = "decorative", animation = { filename = "__base__/graphics/pool.png", width = 62, height = 46, frame_count = 32, line_length = 8, scale = 0.5 } },
        { count = 1, render_layer = "smoke", animation = gas(90) } } } },
  ["simple-entity"] = { chimney = { type = "simple-entity", name = "chimney", collision_box = {}, stateless_visualisation_variations = {
      { { count = 1, render_layer = "smoke", offset_x = 0.3, offset_y = -3.5, animation = gas(90) } }, {} } },
    ruin = { type = "simple-entity", name = "ruin", collision_box = {}, stateless_visualisation = { period = 0, animation = { sheet = { filename = "__base__/graphics/ruin.png", width = 90, height = 90 } } } },
    odd = { type = "simple-entity", name = "odd", collision_box = {}, stateless_visualisation = { animation = 5, positions = "x" } } },
  ["burner-generator"] = { ["burner-generator"] = { type = "burner-generator", name = "burner-generator", collision_box = {}, energy_source = { type = "electric" },
      burner = { type = "burner", smoke = { { name = "smoke", north_position = { 0.9, 0 }, east_position = { -2, -2 }, frequency = 9 } } } } },
  ["optimized-decorative"] = { iceberg = { type = "optimized-decorative", name = "iceberg", stateless_visualisation = {
      animation = { { filename = "__base__/graphics/iceberg.png", width = 740, height = 460, frame_count = 31, line_length = 8, animation_speed = 0.1 } } } },
    ["lava-fire"] = { type = "optimized-decorative", name = "lava-fire", stateless_visualisation = {
      min_count = 1, max_count = 2, offset_x = { -0.05, 0.05 }, scale = { 0.6, 1 }, positions = { { 0.5, -1 }, { 0, -2 } },
      animation = { { filename = "__base__/graphics/flame.png", width = 84, height = 94, frame_count = 90, line_length = 10, animation_speed = 0.2, draw_as_glow = true } },
      nested_visualisations = { { count = 10, period = 120, particle_tick_offset = 4, probability = 0.5, begin_scale = 0.5, end_scale = 1.5, speed_z = 8 / 240,
        movement_slowdown_factor_z = 0.985, affected_by_wind = true, fade_in_progress_duration = 0.1, fade_out_progress_duration = 0.3, animation = gas(253) } } } } },
}
"""
_, g_sm = run(SMOKE_RAW)
smd = g_sm.data.raw["mod-data"] and g_sm.data.raw["mod-data"]["zenith-smoke"]
sm = py(smd.data) if smd is not None else {}
check(sm != {}, "smoke: zenith-smoke is a mod-data prototype")
sm_e = sm.get("entity", {})
check(sorted(sm_e) == ["boiler", "burner-generator", "steam-engine", "stone-furnace"], f"smoke: burners and generators with a source, no vehicle, no odd shape: {sorted(sm_e)}")
check(sm_e.get("stone-furnace", [[0]])[0][1:] == [5000, 500, -800, 800, 500, -500, 800, -800, -500, 100, 100, 0, 8000, 0, 965],
      f"smoke: `position` turned with the machine: {sm_e.get('stone-furnace')}")
check(sm_e.get("boiler", [[0]])[0][1:10] == [15000, -1000, -1500, 600, -2000, 1000, -1000, -600, -250], f"smoke: a place of its own a direction: {sm_e.get('boiler')}")
check(sm_e.get("steam-engine", [[0]])[0][1:10] == [313, 900, 0, -2000, -2000, 900, 0, -2000, -2000], f"smoke: a generator the same both ways along: {sm_e.get('steam-engine')}")
check(sm_e.get("burner-generator", [[0]])[0][2:10] == [900, 0, -2000, -2000, 900, 0, -2000, -2000], f"smoke: a burner generator too: {sm_e.get('burner-generator')}")
check(sorted(sm.get("decor", {})) == ["lava-fire"] and not any("iceberg" in r[0] for r in sm.get("an", [])),
      f"smoke: a decorative that is nothing but its picture is left out: {sorted(sm.get('decor', {}))}")
sm_smokes = {tuple(r[:12]) for r in sm.get("sm", [])}
check(sm_smokes == {(600, 0, 600, 600, 200, 1000, 400, 400, 400, 400, 1, 995), (60, 0, 0, 0, 1000, 1000, 502, 502, 502, 1000, 0, 0)},
      f"smoke: life, fades, scales, colour (0 to 255 too), wind and slowing: {sm_smokes}")
sm_work = sm.get("working", {})
sm_flare = [sm["vs"][i - 1] for i in sm_work.get("flare-stack", [])]
sm_files = [[sm["an"][i - 1][0] for i in v["a"][0]] for v in sm_flare]
check(sorted(sm_work) == ["flare-stack"] and sm_files == [["Flare Stack/graphics/fire.png"], ["Flare Stack/graphics/smoke.png"]],
      f"smoke: a mod machine's fire and smoke while it works, no light layer, no still or tinted or own-game picture: {sm_work} {sm_files}")
check(sm.get("picture") == {"chemical-plant": 1, "flare-stack": 1}, f"smoke: a machine whose smoke is a picture of its own: {sm.get('picture')}")
sm_an, sm_vs = sm.get("an", []), sm.get("vs", [])
check(sorted(sm.get("standing", {})) == ["chimney", "crude-oil"], f"smoke: standing effects that move, no still ruin, no odd one: {sorted(sm.get('standing', {}))}")
oil = sm["standing"]["crude-oil"]
check(oil[1] == 1 and len(oil[0][0]) == 2 and sm_vs[oil[0][0][0] - 1].get("g") == 1 and "g" not in sm_vs[oil[0][0][1] - 1]
      and sm_an[sm_vs[oil[0][0][1] - 1]["a"][0][0] - 1] == ["base/graphics/gas-90.png", 90, 188, 47, 16, 300, 1500, -62, -4000, 60, 60, 60, 200, 0, 0, 0],
      f"smoke: oil's pool lies on the ground, its gas stands, none under a building: {oil}, {sm_an}")
chim = sm["standing"]["chimney"]
check(len(chim[0]) == 2 and not chim[0][1] and sm_vs[chim[0][0][0] - 1]["o"] == [300, 300, -3500, -3500, 0, 0], f"smoke: a chimney by variation: {chim}")
fire = sm_vs[sm["decor"]["lava-fire"][0][0] - 1]
check(fire["n"] == [1, 2] and fire["ps"] == [500, -1000, 0, -2000] and sm_an[fire["a"][0][0] - 1][13] == 1 and fire["u"][0]["n"] == [10, 10]
      and fire["u"][0]["p"] == 120 and fire["u"][0]["pr"] == 500 and fire["u"][0]["v"] == [0, 0, 0, 0, 3333, 3333] and fire["u"][0]["d"][2] == 985
      and fire["u"][0]["w"] == 1, f"smoke: a decorative's flames with their own smoke: {fire}")
sm_rt = lua52.LuaRuntime(unpack_returned_tuples=True)
sm_rt.globals().package.path = str(MOD / "?.lua") + ";" + sm_rt.globals().package.path
sm_mod = sm_rt.execute('return require("scripts.smoke_data")')
sm_rt.globals().prototypes = sm_rt.table_from({"mod_data": {"zenith-smoke": {"get": lambda key: sm_rt.table_from(sm.get(key, {}), recursive=True)}}}, recursive=True)
sm_reg = sm_rt.eval("{ entity_id = function() return 7 end, decorative_id = function() return 3 end }")
for m in [py(m) for m in sm_mod.messages(sm_reg).values()]:
    m.update({"k": 1, "r": 1})
    check(len(json.dumps(m, separators=(",", ":"))) < 4096, "smk: a part under the smallest byte budget")
    for problem in protocol.problems(m):
        check(False, f"smk: protocol: {problem}")

# --- flashes.lua: every camera effect (the fullscreen flash) gets a `script` effect that says where it goes off -----------
flash_rt = lua52.LuaRuntime(unpack_returned_tuples=True)
flash_rt.globals().package.path = str(MOD / "?.lua") + ";" + flash_rt.globals().package.path
flash_raw = flash_rt.execute(r"""
local shared = { { type = "damage" }, { type = "camera-effect", strength = 0.75, duration = 20, max_distance = 70 } }
return {
  projectile = {
    bomb = { action = { type = "direct", action_delivery = { type = "instant", target_effects = { { type = "create-entity", entity_name = "x" },
      { type = "camera-effect", strength = 6, duration = 60, ease_in_duration = 5, ease_out_duration = 60, delay = 0,
        full_strength_max_distance = 200, max_distance = 800 } } } } },
    one = { action = { type = "direct", action_delivery = { target_effects = shared } } },
    two = { action = { { type = "direct", action_delivery = { target_effects = shared } } } },
    bullet = { action = { type = "direct", action_delivery = { target_effects = { { type = "damage" } } } } },
  },
  lightning = { lightning = { created_effect = { type = "direct", action_delivery = { target_effects = { type = "camera-effect", strength = 1, duration = 9 } } } } },
}
""")
flash_mark = flash_rt.eval('require("scripts.flashes").mark')
check(flash_mark(flash_raw) == 3, "flashes: three marked, a list two prototypes share once")
flash_of = lambda t: [e["effect_id"] if e["type"] == "script" else e["type"] for e in t.values()]
check(flash_of(flash_raw.projectile.bomb.action.action_delivery.target_effects)[0] == "zenith-flash/6000/60/5/60/0/200/800",
      "flashes: a bomb's numbers in its mark")
check(flash_of(flash_raw.projectile.two.action[1].action_delivery.target_effects) == ["zenith-flash/750/20/0/0/0/0/70", "damage", "camera-effect"],
      "flashes: what isn't given is 0")
check(flash_of(flash_raw.lightning.lightning.created_effect.action_delivery.target_effects) == ["zenith-flash/1000/9/0/0/0/0/0", "camera-effect"],
      "flashes: a single effect becomes a list of two")
check(len(flash_of(flash_raw.projectile.bullet.action.action_delivery.target_effects)) == 1 and flash_mark(flash_raw) == 0,
      "flashes: a bullet is left alone, and a second walk marks nothing again")

# --- blasts.lua: every trigger that changes the ground gets a `script` effect before it, any mod's too ---------
BLAST_RAW = r"""
local shared = { { type = "destroy-decoratives", radius = 3 } }
return {
  projectile = {
    grenade = { type = "projectile", name = "grenade", action = { { type = "direct", action_delivery = { type = "instant", target_effects = {
      { type = "create-entity", entity_name = "x" }, { type = "destroy-decoratives", radius = 2.25 } } } } } },
    atomic = { type = "projectile", name = "atomic", action = { type = "direct", action_delivery = { type = "instant", target_effects = {
      { type = "destroy-cliffs", radius = 9 }, { type = "destroy-decoratives", radius = 14 },
      { type = "create-decorative", spawn_max_radius = 15 } } } } },
    bullet = { type = "projectile", name = "bullet", action = { type = "direct", action_delivery = { type = "instant", target_effects = {
      { type = "damage" } } } } },
    one = { type = "projectile", name = "one", action = { type = "direct", action_delivery = { type = "instant", target_effects = shared } } },
    two = { type = "projectile", name = "two", action = { type = "direct", action_delivery = { type = "instant", target_effects = shared } } },
  },
  explosion = { burnt = { type = "explosion", name = "burnt", created_effect = { type = "direct", action_delivery = { type = "instant",
    target_effects = { type = "set-tile", tile_name = "nuclear-ground", radius = 12 } } } } },
  ["segmented-unit"] = { worm = { type = "segmented-unit", name = "worm", update_effects = {
    { distance_cooldown = 1, effect = { type = "destroy-cliffs", radius = 4 } } } } },
  plant = { gleba = { type = "plant", name = "gleba", created_effect = { type = "direct", action_delivery = { type = "instant",
    source_effects = { { type = "create-decorative", spawn_max_radius = 3 } } } } } },
  capsule = { ["cliff-explosives"] = { type = "capsule", name = "cliff-explosives", capsule_action = { type = "destroy-cliffs", radius = 1.5,
    attack_parameters = { type = "projectile" } } } },
}
"""
blast_rt = lua52.LuaRuntime(unpack_returned_tuples=True)
blast_rt.globals().package.path = str(MOD / "?.lua") + ";" + blast_rt.globals().package.path
blast_raw = blast_rt.execute(BLAST_RAW)
blast_n = blast_rt.eval('require("scripts.blasts").mark')(blast_raw)


def effects_of(t):
    return [(e["type"], e["effect_id"]) if e["type"] == "script" else e["type"] for e in t.values()]


proj = blast_raw.projectile
check(blast_n == 5, f"blasts: five lists marked, one of them shared by two prototypes: {blast_n}")
check(effects_of(proj.grenade.action[1].action_delivery.target_effects) == [("script", "zenith-blast/d/-/225"), "create-entity", "destroy-decoratives"],
      "blasts: a grenade says where it goes off before it clears the grass")
check(effects_of(proj.atomic.action.action_delivery.target_effects)[0] == ("script", "zenith-blast/cd/-/1500"),
      "blasts: one mark for a bomb's cliffs and plants, as far as the furthest of them")
check(effects_of(proj.bullet.action.action_delivery.target_effects) == ["damage"], "blasts: a bullet is left alone")
check(effects_of(proj.two.action.action_delivery.target_effects) == [("script", "zenith-blast/d/-/300"), "destroy-decoratives"],
      "blasts: a list two prototypes share is marked once")
check(effects_of(blast_raw.explosion.burnt.created_effect.action_delivery.target_effects) == [("script", "zenith-blast/t/-/1200"), "set-tile"],
      "blasts: a single effect becomes a list of two")
check(effects_of(blast_raw["segmented-unit"].worm.update_effects[1].effect) == [("script", "zenith-blast/c/-/400"), "destroy-cliffs"],
      "blasts: a demolisher's way through cliffs too")
check(effects_of(blast_raw.plant.gleba.created_effect.action_delivery.source_effects) == ["create-decorative"],
      "blasts: plants that only make decoratives aren't marked (thousands as a map is generated)")
check(blast_raw.capsule["cliff-explosives"].capsule_action["type"] == "destroy-cliffs", "blasts: the capsule's own action stays as it is")

# Every field that takes effects (prototype-api.json: each property of type TriggerEffect), with one effect or a list.
# Factorio's own data has the four in target_effects, source_effects and update_effects' `effect` (2.1's base and space-age).
EFFECT_FIELDS = """alarm_trigger clamps_off_trigger clamps_on_trigger close_door_trigger_effect crash_trigger damaged_trigger_effect
doors_trigger drive_over_elevated_tie_trigger drive_over_tie_trigger dying_trigger_effect effect ended_in_water_trigger_effect
ended_on_ground_trigger_effect flying_trigger leg_hit_the_ground_trigger leg_hit_the_ground_when_attacking_trigger
open_door_trigger_effect placed_effect raise_rocket_trigger range_effects regular_trigger_effect source_effects stop_trigger
target_effects trigger_effect trigger_effect_item""".split()
# ... and every one that holds a Trigger, whose deliveries hold the effects.
TRIGGER_FIELDS = """action attractor_hit_effect created_effect default_destroyed_dropped_item_trigger destroy_action destroyed_by_dropping_trigger
explosion_effect final_action impact_trigger initial_action meltdown_action mining_trigger non_colliding_fail_result on_damage_tick_effect
on_fuel_added_action player_effects spawn_blocked_trigger strike_effect tool_attack_result trigger""".split()
mark_of = blast_rt.eval('require("scripts.blasts").mark')
for kind, letter in (("set-tile", "t"), ("damage-tile", "t"), ("destroy-cliffs", "c"), ("destroy-decoratives", "d")):
    effect = f'{{ type = "{kind}", radius = 4 }}'
    for shape, body in (("alone", effect), ("in a list", f'{{ {{ type = "damage" }}, {effect} }}')):
        for field in EFFECT_FIELDS:
            raw = blast_rt.execute(f'return {{ thing = {{ one = {{ type = "thing", name = "one", {field} = {body} }} }} }}')
            got = effects_of(raw.thing.one[field]) if mark_of(raw) == 1 else []
            side = "s" if field == "source_effects" else "-"
            check(got[:1] == [("script", f"zenith-blast/{letter}/{side}/400")] and kind in got, f"blasts: {kind} {shape} in {field}: {got}")
        for field in TRIGGER_FIELDS:
            for deep in (f'{{ type = "direct", action_delivery = {{ type = "instant", target_effects = {body} }} }}',
                         f'{{ {{ type = "area", action_delivery = {{ {{ type = "instant", target_effects = {{ {{ type = "nested-result", action = '
                         f'{{ type = "direct", action_delivery = {{ type = "delayed", source_effects = {body} }} }} }} }} }} }} }} }}'):
                raw = blast_rt.execute(f'return {{ thing = {{ one = {{ type = "thing", name = "one", {field} = {deep} }} }} }}')
                check(mark_of(raw) == 1, f"blasts: {kind} {shape} somewhere in {field}")
# damage-tile without its radius (optional: it hits one tile), and what other mods keep in mod-data for themselves.
raw = blast_rt.execute('return { projectile = { p = { target_effects = { { type = "damage-tile", damage = { amount = 1, type = "fire" } } } } }, '
                       '["mod-data"] = { m = { data = { target_effects = { { type = "set-tile", radius = 3 } } } } } }')
check(mark_of(raw) == 1 and effects_of(raw.projectile.p.target_effects) == [("script", "zenith-blast/t/-/50"), "damage-tile"]
      and effects_of(raw["mod-data"].m.data.target_effects) == ["set-tile"], "blasts: damage-tile without a radius is marked, mod-data isn't")
# The startup setting off: data-final-fixes.lua leaves the prototypes alone.
for value, want in (("true", True), ("false", False)):
    lua2, g2 = run('return { projectile = { g = { type = "projectile", name = "g", target_effects = { { type = "set-tile", radius = 3 } } } }, item = {}, recipe = {} }',
                   f'settings = {{ startup = {{ ["f3d-blast-marks"] = {{ value = {value} }} }} }}')[:2]
    first = lua2.eval('data.raw.projectile.g.target_effects[1].type')
    check((first == "script") == want, f"blasts: f3d-blast-marks {value}: the first effect is {first}")
    lua2, g2 = run('return { projectile = { b = { type = "projectile", name = "b", target_effects = { { type = "camera-effect", strength = 6, duration = 60 } } } }, '
                   'item = {}, recipe = {} }', f'settings = {{ startup = {{ ["f3d-blast-marks"] = {{ value = {value} }} }} }}')[:2]
    first = lua2.eval('data.raw.projectile.b.target_effects[1].type')
    check((first == "script") == want, f"flashes: f3d-blast-marks {value}: the first effect is {first}")
# Tables that point back at themselves, and one already marked (another mod ran our walk's result through its own copy).
raw = blast_rt.execute('local p = { type = "projectile", name = "loop", target_effects = { { type = "set-tile", radius = 2 } } } p.self = p p.target_effects.up = p '
                       'return { projectile = { loop = p } }')
check(mark_of(raw) == 1 and mark_of(raw) == 0, "blasts: a table that holds itself is walked once, a marked one is left alone")
# A reactor's meltdown only makes the bomb, whose own trigger is the one marked.
raw = blast_rt.execute('return { reactor = { r = { meltdown_action = { type = "direct", action_delivery = { type = "instant", target_effects = { '
                       '{ type = "create-entity", entity_name = "atomic-rocket" } } } } } } }')
check(mark_of(raw) == 0, "blasts: a trigger that makes the bomb isn't one that changes the ground")

print("DATA STAGE FAILS: %d" % len(failures))
sys.exit(1 if failures else 0)
