-- Hand-crafting for Factorio's crafting window: every hand-craftable recipe with its ingredients,
-- products, time and place in the crafting tabs; how many of each the character can make now; and
-- the crafting queue, which the client can cancel entries from.
--
-- Signatures live in storage and change only in on_tick and events, so this is deterministic.

local transport = require("scripts.transport")
local puppet = require("scripts.puppet")
local inventory = require("scripts.inventory")
local products = require("scripts.products")
local perf = require("scripts.perf")
local conditions = require("scripts.surface_conditions")

local M = {}

local DETAILS_INTERVAL = 600   -- research unlocks recipes; research.lua also asks for a resend
local CRAFTABLE_INTERVAL = 30
local QUEUE_INTERVAL = 10
local QUEUE_RESEND = 300   -- the empty queue again every 5 s, as `cq` is sent unreliably
local RECIPES_PER_MESSAGE = 40
-- Recipes whose craftable count is read a tick while the counts are worked out in slices
-- (f3d-spread-jobs): on the owner's save all 230 at once cost a tick 45-80 ms every time the
-- inventory changed, about every 1.5 s. The counts are sent when the last slice is done.
M.craftable_slice = 32  -- (a field for tests)

local function spread()
  return settings.global["f3d-spread-jobs"].value
end

-- The force's enabled, visible recipes the character can craft by hand, sorted by name. The
-- candidates come from prototypes (puppet.hand_recipe_names), so this reads `enabled` for those
-- only, not every recipe of the force.
local function hand_recipes(c)
  local recipes = c.force.recipes
  local list = {}
  for _, name in ipairs(puppet.hand_recipe_names(c)) do
    local recipe = recipes[name]
    if recipe and recipe.enabled and not recipe.hidden then
      list[#list + 1] = recipe
    end
  end
  return list
end

-- All force-enabled visible recipes (including fluid and machine-only recipes), sorted by name.
local function all_recipes(c)
  local recipes = c.force.recipes
  local list = {}
  for _, name in ipairs(puppet.all_recipe_names(c)) do
    local recipe = recipes[name]
    if recipe and recipe.enabled and not recipe.hidden then
      list[#list + 1] = recipe
    end
  end
  return list
end

local function group_of(recipe, key)
  local ok, g = pcall(function() return recipe[key] end)
  if ok and g then
    return g.name, g.order
  end
  return "", ""
end

-- [name, energy (seconds), categories, group, group order, subgroup, subgroup order, order,
--  ingredients [[type, name, amount], ...], products [[type, name, average amount], ...],
--  detail? [[chance, lowest, highest], ...] of the products unless all are certain, fixed amounts]
function M.record(recipe)
  local group, group_order = group_of(recipe, "group")
  local subgroup, subgroup_order = group_of(recipe, "subgroup")
  return {
    recipe.name, recipe.energy, puppet.recipe_categories(recipe), group, group_order, subgroup,
    subgroup_order, recipe.order, products.amounts(recipe.ingredients),
    products.amounts(recipe.products), products.detail(recipe.products),
  }
end

local cat_machines_cache

local function proto_get(obj, key)
  local ok, v = pcall(function() return obj[key] end)
  if ok then
    return v
  end
  return nil
end

-- Prototype-cached map: crafting category -> non-hidden, non-character crafting entity names
-- sorted by Factorio order ((e.order or "") .. "|" .. name).
local function category_machines()
  if cat_machines_cache then
    return cat_machines_cache
  end
  local entries = {}
  for name, e in pairs(prototypes.entity) do
    local cats = proto_get(e, "crafting_categories")
    if cats and not proto_get(e, "hidden") and proto_get(e, "type") ~= "character" then
      local order = proto_get(e, "order")
      entries[#entries + 1] = {
        name = name,
        key = (type(order) == "string" and order or "") .. "|" .. name,
        cats = cats,
      }
    end
  end
  table.sort(entries, function(a, b) return a.key < b.key end)
  local out = {}
  for _, entry in ipairs(entries) do
    for cat, allowed in pairs(entry.cats) do
      if allowed then
        out[cat] = out[cat] or {}
        out[cat][#out[cat] + 1] = entry.name
      end
    end
  end
  cat_machines_cache = out
  return cat_machines_cache
end

-- {recipe -> [[property, min, max], ...]} of those with surface conditions, or nil when none has.
local function surface_conditions(names)
  local out
  for _, name in ipairs(names) do
    local list = conditions.list(prototypes.recipe[name])
    if list then
      out = out or {}
      out[name] = list
    end
  end
  return out
end

-- A map as [key, value] rows in key order; with `each`, one row for each entry of a value's list.
function M.map_rows(map, each)
  local keys, rows = {}, {}
  for key in pairs(map) do
    keys[#keys + 1] = key
  end
  table.sort(keys)
  for _, key in ipairs(keys) do
    for _, v in ipairs(each and map[key] or { map[key] }) do
      rows[#rows + 1] = { key, v }
    end
  end
  return rows
end

local function send_details(c, s, recipes, hand)
  local hand_names = {}
  for i, recipe in ipairs(hand) do
    hand_names[i] = recipe.name
  end
  s.hand_recipes = hand_names
  local names = {}
  for i, recipe in ipairs(recipes) do
    names[i] = recipe.name
  end
  local hc = puppet.hand_categories(c)
  local with_conditions = perf.on("recipe_conditions")
  local sig = table.concat(names, ",") .. "|" .. table.concat(hc, ",") .. (with_conditions and "|sc" or "")
  if sig == s.rdet_sig then
    return
  end
  s.rdet_sig = sig
  local parts = math.max(1, math.ceil(#recipes / RECIPES_PER_MESSAGE))
  local long = {}
  for part = 1, parts do
    local slice = {}
    for i = (part - 1) * RECIPES_PER_MESSAGE + 1, math.min(part * RECIPES_PER_MESSAGE, #recipes) do
      slice[#slice + 1] = M.record(recipes[i])
    end
    local msg = { t = "rdet", part = part, parts = parts, hc = hc, l = slice }
    if part == 1 then
      msg.cm = category_machines()
      if with_conditions then
        msg.sc = surface_conditions(names)
      end
      -- (A map too long to ride along follows the list in `rmap` parts.)
      for _, k in ipairs({ "cm", "sc" }) do
        local rows = msg[k] and M.map_rows(msg[k], k == "cm")
        if rows and transport.list_bytes(rows) > transport.LIST_PART_BYTES / 2 then
          long[#long + 1] = { k, rows }
          msg[k] = nil
        end
      end
    end
    transport.send_reliable(msg)
  end
  for _, map in ipairs(long) do
    transport.send_list(transport.send_reliable, { t = "rmap", lk = map[1] }, map[2])
  end
end

-- What a recipe's craftable count depends on: the main inventory's items among its ingredients, and among the
-- ingredients of the hand recipes that give one of those (crafted on the way), and so on down. Reading every
-- hand recipe's get_craftable_count cost ~22 ms in one tick on the owner's save (230 recipes, a full
-- inventory), so only the recipes a changed item can reach are read again: an item no recipe uses (a repair
-- pack the robots take in a fight) costs nothing.

-- item -> the recipes of s.hand_recipes it can reach. From prototypes alone, so every peer builds the same;
-- made again when the recipe list changes (s.rdet_sig). Module-local.
local users, users_sig

local function recipe_users(c, s)
  if users and users_sig == s.rdet_sig then
    return users
  end
  local ingredients, producers = {}, {}
  for _, name in ipairs(puppet.hand_recipe_names(c)) do
    local recipe = prototypes.recipe[name]
    if recipe then
      local list = {}
      for _, x in pairs(recipe.ingredients or {}) do
        list[#list + 1] = x.name
      end
      ingredients[name] = list
      for _, p in pairs(recipe.products or {}) do
        producers[p.name] = producers[p.name] or {}
        producers[p.name][#producers[p.name] + 1] = name
      end
    end
  end
  local out = {}
  for _, name in ipairs(s.hand_recipes or {}) do
    local seen, stack = {}, {}
    for _, item in ipairs(ingredients[name] or {}) do
      stack[#stack + 1] = item
    end
    while #stack > 0 do
      local item = table.remove(stack)
      if not seen[item] then
        seen[item] = true
        out[item] = out[item] or {}
        out[item][#out[item] + 1] = name
        for _, maker in ipairs(producers[item] or {}) do
          for _, under in ipairs(ingredients[maker]) do
            stack[#stack + 1] = under
          end
        end
      end
    end
  end
  users, users_sig = out, s.rdet_sig
  return out
end

-- The main inventory as quality -> item -> count.
local function contents(c)
  local inv = c.get_main_inventory()
  local have = {}
  for _, it in ipairs(inv and inv.get_contents() or {}) do
    local q = it.quality or ""
    have[q] = have[q] or {}
    have[q][it.name] = it.count
  end
  return have
end

-- The recipes the items that differ between `a` and `b` reach, added to `dirty`.
local function mark_changed(a, b, reach, dirty)
  for q, items in pairs(a) do
    local other = b[q]
    for item, n in pairs(items) do
      if not other or other[item] ~= n then
        for _, name in ipairs(reach[item] or {}) do
          dirty[name] = true
        end
      end
    end
  end
end

local function finish_craftable(s)
  local list, parts = {}, {}
  local counts = s.craft_n
  for _, name in ipairs(s.hand_recipes or {}) do
    local n = counts[name]
    if n then
      list[#list + 1] = { name, n }
      parts[#parts + 1] = name .. "=" .. n
    end
  end
  local sig = table.concat(parts, ",")
  if sig ~= s.craftable_sig then
    s.craftable_sig = sig
    transport.send_reliable_priority({ t = "craftable", l = list })
  end
end

-- Reads up to `most` of the dirty recipes from place `first` on; the place to go on from, or nil when the list
-- is done.
local function count_dirty(c, s, first, most)
  local names = s.hand_recipes or {}
  local dirty, counts = s.craft_dirty, s.craft_n
  for i = first, #names do
    local name = names[i]
    if dirty[name] then
      if most <= 0 then
        return i
      end
      most = most - 1
      dirty[name] = nil
      local n = c.get_craftable_count(name)
      counts[name] = n > 0 and n or nil
    end
  end
  return nil
end

-- [[recipe, how many the character could craft now], ...] for every non-zero count. The names
-- come from the last details check, so the recipe list isn't walked twice a second. With
-- f3d-spread-jobs the counts are read CRAFTABLE_SLICE recipes a tick (s.craft_job, in storage: the
-- same on every peer) and sent when the last slice is done; a change meanwhile starts over.
local function send_craftable(c, s)
  -- (Everything again when the recipe list, the character's planet or the cheat mode changed: they can change
  -- any count with the same items.)
  local key = (s.rdet_sig or "") .. "|" .. c.surface.index .. (c.player and c.player.cheat_mode and "c" or "")
  local have = contents(c)
  local all = key ~= s.craft_key or s.craftable_sig == nil
  if all then
    s.craft_n, s.craft_dirty = {}, {}
    for _, name in ipairs(s.hand_recipes or {}) do
      s.craft_dirty[name] = true
    end
  else
    local reach = recipe_users(c, s)
    local before = s.craft_have
    local found = {}
    mark_changed(have, before, reach, found)
    mark_changed(before, have, reach, found)
    if next(found) == nil then
      s.craft_have = have
      return
    end
    for name in pairs(found) do
      s.craft_dirty[name] = true
    end
  end
  s.craft_key, s.craft_have = key, have
  if spread() then
    s.craft_job = { i = 1 }
    return
  end
  s.craft_job = nil
  count_dirty(c, s, 1, math.huge)
  finish_craftable(s)
end

-- One slice of the counts a tick while a job is open.
local function craftable_slice(c, s)
  local job = s.craft_job
  if not job then
    return
  end
  if not s.craft_dirty then  -- (a save made mid-job by an older version: the next check reads all again)
    s.craft_job = nil
    return
  end
  job.i = count_dirty(c, s, job.i, M.craftable_slice)
  if not job.i then
    s.craft_job = nil
    finish_craftable(s)
  end
end

-- The queue while it has something in it, once more when it empties, and then the empty queue
-- every QUEUE_RESEND ticks: a lost last one would leave the client showing a finished craft.
local function send_queue(c, s)
  local queue = c.crafting_queue or {}
  if #queue == 0 and not s.queue_sent and game.tick - (s.queue_empty_tick or -QUEUE_RESEND) < QUEUE_RESEND then
    return
  end
  if #queue == 0 then
    s.queue_empty_tick = game.tick
  end
  local list = {}
  for _, item in ipairs(queue) do
    list[#list + 1] = { item.index, item.recipe, item.count, item.prerequisite and 1 or 0 }
  end
  s.queue_sent = #queue > 0
  local progress = #queue > 0 and c.crafting_queue_progress or 0
  transport.send_now({ t = "cq", pr = math.floor(progress * 1000 + 0.5), l = list })
end

-- Factorio puts a player's hand-crafting in the force's production statistics, and that is also
-- what sets off "craft an item" research triggers (2.x: a lab unlocks red science). A character
-- with no player gets neither (checked in 2.1.23: a lab hand-crafted, the statistics still 0 and
-- the trigger never fired; recording it with on_flow fired it), so the bridge records its
-- character's finished crafts itself. A character a player is in is left to Factorio.
--
-- (What a craft uses up the game counts itself, player or none: measured in 2.1.28, where the ingredients recorded
-- here too stood in the save twice.)
--
-- What a recipe gives for certain is counted from its prototype. What it gives with a chance (2.1.7: a product's
-- `independent_probability` times the width of its `shared_probability`; `extra_count_fraction`; an amount range) is
-- counted as it landed in the bag: the difference between M.look, after everything the bridge does in a tick or for
-- a packet, and the next M.settle, before it does more. Only the game's own work lies between the two.

-- recipe name -> {item -> the most one craft gives} of the products it gives with a chance, or false. From
-- prototypes alone, like registry.lua's.
local chances = {}

local function chances_of(name)
  local out = chances[name]
  if out == nil then
    out = false
    local recipe = prototypes.recipe[name]
    for _, p in pairs(recipe and recipe.products or {}) do
      if p.type == "item" then
        local shared = p.shared_probability
        local chance = (p.independent_probability or 1) * (shared and shared.max - shared.min or 1)
        local extra = (p.extra_count_fraction or 0) > 0 and 1 or 0
        if chance < 1 or extra > 0 or not p.amount then
          out = out or {}
          out[p.name] = (out[p.name] or 0) + (p.amount or p.amount_max or 1) + extra
        end
      end
    end
    chances[name] = out
  end
  return out
end

-- How many of an item the character has where a craft puts it, or Factorio's auto-trash from there.
local function in_bag(c, name)
  local trash = c.get_inventory(defines.inventory.character_trash)
  return c.get_item_count(name) + (trash and trash.get_item_count(name) or 0)
end

local function add(to, name, n)
  to[name] = (to[name] or 0) + n
end

-- `done`: {{recipe, crafts}, ...} finished since the last look. `held_up`: the recipe whose craft is done but still
-- putting its products in a full bag, one after the other, or nil.
local function record_crafts(c, s, done, held_up)
  local stats = c.force.get_item_production_statistics(c.surface)
  local sure, most, ignored = {}, {}, {}
  local function chance(name, crafts)
    for item, n in pairs(chances_of(name) or {}) do
      add(most, item, n * crafts)
    end
  end
  for _, d in ipairs(done) do
    local recipe = prototypes.recipe[d[1]]
    if recipe then
      local by_chance = chances_of(d[1]) or {}
      for _, p in pairs(recipe.products or {}) do
        if p.type == "item" then
          local skip = p.ignored_by_stats or 0
          if by_chance[p.name] then
            add(ignored, p.name, skip * d[2])
          else
            add(sure, p.name, p.amount * d[2])
            if p.amount > skip then
              stats.on_flow(p.name, (p.amount - skip) * d[2])
            end
          end
        end
      end
      chance(d[1], d[2])
    end
  end
  if held_up then
    chance(held_up, 1)
  end
  for item, n in pairs(most) do
    local before = s.craft_bag and s.craft_bag[item]
    if before then
      local landed = math.min(n, in_bag(c, item) - before - (sure[item] or 0)) - (ignored[item] or 0)
      if landed > 0 then
        stats.on_flow(item, landed)
      end
    end
  end
  inventory.mark_dirty()
end

local function held_up(c)
  return c.crafting_queue_progress >= 1
end

-- The bag as it is now: the products the queue's recipes give with a chance (seldom any), and whether the front
-- craft waits for room.
local function look_in_bag(c, s)
  local bag
  for _, entry in ipairs(s.craft_seen or {}) do
    for item in pairs(chances_of(entry[1]) or {}) do
      bag = bag or {}
      bag[item] = bag[item] or in_bag(c, item)
    end
  end
  s.craft_bag = bag
  s.craft_held_up = bag and held_up(c) or nil
end

local function read_queue(c)
  local now = {}
  for i, item in ipairs(c.crafting_queue or {}) do
    now[i] = { item.recipe, item.count }
  end
  return now
end

-- The character whose crafts are counted. With no client (before its hello is handled, after its goodbye) only one that
-- is there: puppet.get would decide who is played, and make a character, before anybody said who they are.
local function crafter(s)
  if s.client then
    return puppet.get()
  end
  return s.puppet and s.puppet.valid and s.puppet or nil
end

-- After a command: the queue and the bag as they are now, nothing counted.
function M.look()
  local s = storage.f3d
  local c = crafter(s)
  if not c or (s.craft_seen == nil and c.crafting_queue_size == 0) then
    return
  end
  local now = read_queue(c)
  s.craft_seen = #now > 0 and now or nil
  s.craft_unit = c.unit_number
  look_in_bag(c, s)
end

-- The end of a tick's work: the queue is as M.settle left it, the bag may not be.
function M.end_tick()
  local s = storage.f3d
  local c = s.craft_seen and puppet.get()
  if c then
    look_in_bag(c, s)
  end
end

-- Before a tick's or a command's work: counts what was crafted since the last look. Between commands the queue only
-- changes by crafting, which finishes its front: whole entries gone, then fewer of the next.
function M.settle()
  local s = storage.f3d
  local c = crafter(s)
  local seen = s.craft_seen
  if not c or (seen == nil and c.crafting_queue_size == 0) then
    return
  end
  local now = read_queue(c)
  if seen and s.craft_unit == c.unit_number and #now <= #seen then
    local done = {}
    local gone = #seen - #now
    for i = 1, gone do
      done[#done + 1] = seen[i]
    end
    local next, left = seen[gone + 1], now[1]
    if next and left and next[1] == left[1] and left[2] < next[2] then
      done[#done + 1] = { next[1], next[2] - left[2] }
    end
    local waits = left and s.craft_bag and (s.craft_held_up or held_up(c)) and left[1] or nil
    if not c.player and (#done > 0 or waits) then
      record_crafts(c, s, done, waits)
    end
    if #done > 0 then
      s.craft_done = true  -- (the next M.tick sends the inventory)
    end
  end
  s.craft_seen = #now > 0 and now or nil
  s.craft_unit = c.unit_number
  look_in_bag(c, s)
end

---------------------------------------------------------------------------------------------
-- Commands

-- Cancels n crafts of queue entry i (the index from `cq`); ingredients go back to the character. `r`: the recipe the
-- click was on. Indexes move as entries finish or go, so a click made before the client heard of it names another
-- recipe's entry: nothing is cancelled then. A client from before sends none.
function M.cancel_craft(cmd)
  local c = puppet.get()
  local i, n = math.floor(tonumber(cmd.i) or 0), math.floor(tonumber(cmd.n) or 1)
  if not (c and i >= 1 and n >= 1) then
    return
  end
  for _, item in ipairs(c.crafting_queue or {}) do
    if item.index == i then
      if cmd.r == nil or cmd.r == item.recipe then
        c.cancel_crafting({ index = i, count = math.min(n, item.count) })
        inventory.mark_dirty()
      end
      send_queue(c, storage.f3d)
      return
    end
  end
end

---------------------------------------------------------------------------------------------

function M.tick()
  local s = storage.f3d
  local c = puppet.get()
  if not c then
    return
  end
  if s.craft_done then
    s.craft_done = nil
    puppet.send_inventory_now()
  end
  if game.tick % DETAILS_INTERVAL == 0 or s.rdet_sig == nil then
    send_details(c, s, all_recipes(c), hand_recipes(c))
  end
  if game.tick % CRAFTABLE_INTERVAL == 0 then
    send_craftable(c, s)
  end
  craftable_slice(c, s)
  if game.tick % QUEUE_INTERVAL == 0 then
    send_queue(c, s)
  end
end

-- Everything again: a new client, or research changed what can be crafted.
function M.invalidate()
  local s = storage.f3d
  s.rdet_sig = nil
  s.craftable_sig = nil
  s.craft_key = nil
  s.craft_job = nil
  s.queue_sent = true
  inventory.mark_dirty()
end

return M
