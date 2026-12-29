-- Moving items by hand without changing them. A name and a count lose what a stack is: how far it has spoiled,
-- its health, the rounds left in its top magazine, a tool's wear, a blueprint's or an armour's own data. So every
-- move of the player's hands the game the stack itself (LuaItemStack), or a part of it that Factorio split off
-- (LuaItemStack.transfer_stack), and the game does the rest, averaging the age of two part-stacks by count as it
-- does for its own player (measured in 2.1.28: 10 at 0.5 onto 10 fresh ones are 20 at 0.25).
--
-- A `put` is a function(stack) that puts a LuaItemStack somewhere and returns how many of it landed.
-- The script inventories made here live only within one call, so nothing is kept in `storage`.

local M = {}

local function quality_of(stack)
  local ok, q = pcall(function() return stack.quality.name end)
  return ok and q or "normal"
end
M.quality_of = quality_of

-- Into an entity, a character or an inventory, wherever the game puts it. Refused: none landed.
function M.into(target)
  return function(stack)
    local ok, n = pcall(function() return target.insert(stack) end)
    return ok and n or 0
  end
end

-- On the ground at a character's feet.
function M.at_feet(c)
  return function(stack)
    local n = stack.count
    local ok = pcall(c.surface.spill_item_stack, { position = c.position, stack = stack })
    return ok and n or 0
  end
end

-- On the ground beside a machine, marked for its force's robots.
local function beside(e)
  return function(stack)
    local n = stack.count
    local ok = pcall(e.surface.spill_item_stack, { position = e.position, stack = stack, force = e.force, allow_belts = false })
    return ok and n or 0
  end
end

-- Whether the character reaches the machine (LuaControl::can_reach_entity). What a machine gives out when its recipe
-- changes goes to the bag only then. Changed from afar or in the map's view, Factorio puts it into the machine's own
-- trash slots (measured in 2.1.28, as the player). No script can: LuaInventory.insert takes nothing there. So it is
-- put on the ground beside the machine, where the game lets a full bag's things fall.
local function reaches(c, e)
  local ok, yes = pcall(function() return c.surface.index == e.surface.index and c.can_reach_entity(e) end)
  return ok and yes == true
end

-- Whether the stack's top item is used (a magazine with rounds gone, a worn repair pack): the others are full.
local function top_used(stack)
  local ok, used = pcall(function()
    local proto = stack.prototype
    if proto.type == "ammo" then
      return stack.ammo < proto.magazine_size
    elseif proto.type == "tool" or proto.type == "repair-tool" then
      return stack.durability < proto.get_durability(stack.quality)
    end
    return false
  end)
  return ok and used
end
M.top_used = top_used

-- Leaves `left` in the stack. 2.1.28's insert takes nothing out of a LuaItemStack it is given (2.1.23's did), so
-- the count is set, not lowered. `by_name(n)`: takes n away another way, should the stack not take the write.
local function leave(src, left, taken, by_name)
  local ok, done = pcall(function()
    if left <= 0 then
      if src.valid_for_read then
        src.clear()
      end
      return not src.valid_for_read
    end
    if src.count ~= left then
      src.count = left
    end
    return src.count == left
  end)
  if by_name and not (ok and done) then
    by_name(taken)
  end
end

local function move_part(src, n, put, by_name)
  local before = src.count
  local landed
  if n >= before then
    n = before
    landed = put(src)
  else
    -- (A stack of several items has no data of its own, so a copy of it is the same items.)
    local hold = game.create_inventory(2)
    local ok, got = pcall(function()
      hold[1].set_stack(src)
      hold[2].transfer_stack(hold[1], n)
      return put(hold[2])
    end)
    hold.destroy()
    if not ok then
      error(got, 0)
    end
    landed = got
  end
  landed = math.max(0, math.min(n, landed or 0))
  if landed > 0 then
    leave(src, before - landed, landed, by_name)
  end
  return landed
end

-- Moves up to `n` items off the stack `src` through `put`; returns how many landed, the rest stays in `src`.
function M.move(src, n, put, by_name)
  n = math.min(n, src.count)
  if n <= 0 then
    return 0
  end
  if n > 1 and top_used(src) then
    -- Writing a stack's count fills its top item up again, so the used one goes by itself, first (as Factorio
    -- splits a stack: the part taken gets it).
    local one = move_part(src, 1, put, by_name)
    return one == 0 and 0 or one + move_part(src, n - 1, put, by_name)
  end
  return move_part(src, n, put, by_name)
end

local function is_item(stack, name, quality)
  return stack.valid_for_read and stack.name == name and quality_of(stack) == quality
end

-- Moves up to `n` of an item in one quality out of an inventory through `put`: the stack in slot `first` (what
-- the client's hand holds) before the others, those from the first slot on, as LuaInventory.remove takes them.
function M.move_item(inv, name, quality, n, put, first)
  quality = quality or "normal"
  first = math.floor(tonumber(first) or 0)
  local landed = 0
  if first >= 1 and first <= #inv and is_item(inv[first], name, quality) then
    landed = M.move(inv[first], n, put)
  end
  for i = 1, #inv do
    if landed >= n then
      break
    end
    if i ~= first and is_item(inv[i], name, quality) then
      landed = landed + M.move(inv[i], n - landed, put)
    end
  end
  return landed
end

-- The stack at `i` of a transport line, up to `n` of it, through `put`.
function M.move_line_stack(line, i, n, put)
  local st = line[i]
  local name, quality = st.name, quality_of(st)
  return M.move(st, n, put, function(k)
    pcall(line.remove_item, { name = name, count = k, quality = quality })
  end)
end

-- Up to `n` of an item in one quality off a transport line, its front first, through `put`.
function M.move_line_item(line, name, quality, n, put)
  local landed, i = 0, 1
  while landed < n and i <= #line do
    local len = #line
    if is_item(line[i], name, quality or "normal") then
      landed = landed + M.move_line_stack(line, i, n - landed, put)
    end
    if #line == len then
      i = i + 1
    end
  end
  return landed
end

-- What another mod wrote onto an item (an item-with-tags: a packed Factorissimo factory knows its inside by it), or nil.
function M.tags_of(stack)
  local ok, tags = pcall(function()
    return stack.prototype.type == "item-with-tags" and stack.tags or nil
  end)
  return ok and tags and next(tags) ~= nil and tags or nil
end

-- Why the character can't take the building `e` up by script, or nil: it gives an item-with-tags, onto which its mod
-- writes what the building holds (a Factorissimo factory: which inside is its own) when it hears that a player or a
-- robot mined it. LuaControl.mine_entity and a script's fast replace tell nobody (measured in 2.1.24), so the item
-- would come out bare and what it stood for be out of reach.
function M.taken_bare(e)
  local ok, bare = pcall(function()
    for _, product in pairs(e.prototype.mineable_properties.products or {}) do
      local item = product.type == "item" and prototypes.item[product.name]
      if item and item.type == "item-with-tags" then
        return true
      end
    end
    return false
  end)
  return ok and bare and "Another mod keeps its data in this: let robots take it, or pick it up in Factorio" or nil
end

-- Copies of stacks about to be handed back by the game as names and counts (a recipe's change, a ghost built over
-- things on the ground), for M.give_back to hand over as they were. Destroy it afterwards.
function M.copies(list)
  local held = game.create_inventory(math.max(1, #list))
  for i, stack in ipairs(list) do
    held[i].set_stack(stack)
  end
  return held
end

-- Every stack in the inventories these functions answer with (an entity needn't have them all).
local function stacks_in(gets)
  local list = {}
  for _, get in ipairs(gets) do
    local ok, inv = pcall(get)
    for i = 1, ok and inv and #inv or 0 do
      if inv[i].valid_for_read then
        list[#list + 1] = inv[i]
      end
    end
  end
  return list
end

local function input_of(e)
  local okd, index = pcall(function() return defines.inventory.crafter_input end)
  return e.get_inventory(okd and index or defines.inventory.assembling_machine_input) -- (2.0's name)
end

-- Every stack of an entity's input and output inventories.
function M.machine_stacks(e)
  return stacks_in({ function() return input_of(e) end, function() return e.get_output_inventory() end })
end

-- Gives the character `count` of an item the game returned by name, as the copies say it was; what doesn't fit goes
-- on the ground. More than was copied (what a craft in progress had taken) is as old as the copies of it.
-- `e`: the machine it came out of, which keeps it by itself when the character doesn't reach it.
function M.give_back(c, held, name, count, quality, e)
  local puts = e and not reaches(c, e) and { beside(e) } or { M.into(c), M.at_feet(c) }
  quality = quality or "normal"
  local spoiled
  for i = 1, #held do
    if not spoiled and is_item(held[i], name, quality) then
      local ok, v = pcall(function() return held[i].spoil_percent end)
      spoiled = ok and v and v > 0 and v or nil
    end
  end
  local done = 0
  for _, put in ipairs(puts) do
    done = done + M.move_item(held, name, quality, count - done, put)
  end
  for _, put in ipairs(puts) do
    if done < count then
      done = done + put({ name = name, count = count - done, quality = quality, spoil_percent = spoiled })
    end
  end
end

-- A rocket silo's own trash slots. (Every crafting machine has a crafter_trash too.)
local function silo_trash(e)
  return e.type == "rocket-silo" and e.get_inventory(defines.inventory.rocket_silo_trash) or nil
end

-- Every stack a recipe's change can move or delete: ingredients, products (not with `no_output`), modules, and what is
-- thrown out already.
local function crafter_stacks(e, no_output)
  return stacks_in({
    function() return input_of(e) end,
    function() return not no_output and e.get_output_inventory() or nil end,
    function() return e.get_module_inventory() end,
    function() return silo_trash(e) end,
    function() return e.get_inventory(defines.inventory.crafter_trash) end,
  })
end

local function recipe_of(e)
  local ok, recipe, quality = pcall(e.get_recipe)
  return ok and recipe and recipe.name .. "/" .. (quality and quality.name or "normal") or ""
end

-- Whether a craft is done and waits for room in the output: a recipe's change then puts its products there and gives no
-- ingredients back (measured in 2.1.28; the status isn't the same for every machine, the progress is).
local function finished(e)
  return e.is_crafting() and e.crafting_progress >= 1
end

-- What the machine's recipe takes and makes: {["name/quality"] = true}.
local function recipe_items(e)
  local out = {}
  local recipe, quality = e.get_recipe()
  for _, list in ipairs(recipe and { recipe.ingredients, recipe.products } or {}) do
    for _, it in ipairs(list) do
      out[it.name .. "/" .. (quality and quality.name or "normal")] = true
    end
  end
  return out
end

-- One craft's item ingredients, if the machine has one under way, as stacks for a script inventory: in the recipe's
-- quality, as old as the machine's other ones (`list`) of them. They are in no inventory any more, but the game's own
-- paste gives them back in full as well (measured in 2.1.28). A finished one gives its products instead (`finished`).
local function craft_under_way(e, list)
  local out = {}
  if not e.is_crafting() or finished(e) then
    return out
  end
  local recipe, quality = e.get_recipe()
  for _, it in ipairs(recipe and recipe.ingredients or {}) do
    if it.type == "item" then
      local st = { name = it.name, quality = quality and quality.name or "normal" }
      for _, had in ipairs(list) do
        if not st.spoil_percent and is_item(had, st.name, st.quality) and had.spoil_percent > 0 then
          st.spoil_percent = had.spoil_percent
        end
      end
      local left, size = it.amount, prototypes.item[it.name].stack_size
      while left > 0 do
        local n = math.min(left, size)
        out[#out + 1] = { name = st.name, quality = st.quality, spoil_percent = st.spoil_percent, count = n }
        left = left - n
      end
    end
  end
  return out
end

-- Two stacks that look the same are the same items, nothing done to either.
local function look(stack)
  local out = { stack.name, quality_of(stack), stack.count }
  for _, k in ipairs({ "health", "spoil_percent", "ammo", "durability" }) do
    local ok, v = pcall(function() return stack[k] end)
    out[#out + 1] = ok and v or "-"
  end
  return table.concat(out, "/")
end

-- What `held` (copies of all a machine had, its craft under way too) says is gone from it: into the character's
-- bag, where the game puts it for its own player in reach, the rest on the ground at the machine, marked for the
-- force's robots; all of it without `c`.
-- `done`: a craft was finished; the products it put into the output are new,
-- so they don't stand for those that went. Answers whether the bag got any.
local function return_missing(e, held, c, done)
  local left, still = {}, {}
  local there = crafter_stacks(e, done)
  if done then
    local known = recipe_items(e) -- (what the new recipe has a slot for stays, the old ones with the new)
    for _, st in ipairs(stacks_in({ function() return e.get_output_inventory() end })) do
      if known[st.name .. "/" .. quality_of(st)] then
        there[#there + 1] = st
      end
    end
  end
  for _, st in ipairs(there) do
    local k = look(st)
    left[k] = (left[k] or 0) + 1
    local item = st.name .. "/" .. quality_of(st)
    still[item] = (still[item] or 0) + st.count
  end
  -- The stacks still there first, so that of two of an item the one that went comes back, as it was.
  for i = 1, #held do
    local k = look(held[i])
    if (left[k] or 0) > 0 then
      left[k] = left[k] - 1
      local item = held[i].name .. "/" .. quality_of(held[i])
      still[item] = still[item] - held[i].count
      held[i].clear()
    end
  end
  local gone, at = {}, {}
  for i = 1, #held do
    local st = held[i]
    if st.valid_for_read then
      local item = st.name .. "/" .. quality_of(st)
      if not at[item] then
        gone[#gone + 1] = { name = st.name, quality = quality_of(st), n = -(still[item] or 0) }
        at[item] = gone[#gone]
      end
      at[item].n = at[item].n + st.count
    end
  end
  local bagged = false
  for _, g in ipairs(gone) do
    if c and c.valid and g.n > 0 then
      local n = M.move_item(held, g.name, g.quality, g.n, M.into(c))
      g.n, bagged = g.n - n, bagged or n > 0
    end
    if g.n > 0 then
      M.move_item(held, g.name, g.quality, g.n, beside(e))
    end
  end
  return bagged
end

-- Runs `act`, which may give these crafting machines other recipes, and hands back the items the game deletes with
-- that (LuaItemStack.build_blueprint without a player: ingredients, products and modules the new recipe doesn't take,
-- and a craft under way, measured in 2.1.28). Fluids go, as in the game. The bag gets nothing out of a machine `c` doesn't
-- reach. Answers with act's result and whether the bag got any.
function M.keep_contents(machines, c, act)
  local was = {}
  for _, e in ipairs(machines) do
    local list = crafter_stacks(e)
    for _, st in ipairs(craft_under_way(e, list)) do
      list[#list + 1] = st
    end
    if #list > 0 then
      was[#was + 1] = { e = e, recipe = recipe_of(e), done = finished(e), held = M.copies(list) }
    end
  end
  local ok, result = pcall(act)
  local bagged = false
  for _, w in ipairs(was) do
    if w.e.valid and recipe_of(w.e) ~= w.recipe then
      bagged = return_missing(w.e, w.held, c and reaches(c, w.e) and c or nil, w.done) or bagged
    end
    w.held.destroy()
  end
  if not ok then
    error(result, 0)
  end
  return result, bagged
end

return M
