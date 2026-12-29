-- What one craft (or one mined thing) gives on average, and with what chance: one place for the crafting tooltip
-- (crafting.lua), Factoriopedia (pedia.lua), the machine windows (machine_info.lua) and the pointer's card
-- (modules.lua).
--
-- Factorio 2.1.7 replaced a product's `probability` by `independent_probability` times the width of its
-- `shared_probability` {min, max} (products that share it: at most one of them comes out). `extra_count_fraction` is
-- the chance of one more item on top of the amount: recycling an iron gear wheel gives amount 0 and 0.5 of it, half a
-- plate. The expected amount is Factorio's own sum (core/lualib/util.lua product_amount).

local M = {}

local PLACES = 100000  -- (0.7% of one item, and finer for mods)

local function round(v)
  return math.floor(v * PLACES + 0.5) / PLACES
end

-- The chance that a product (or an ingredient: 1) comes out at all.
function M.chance(p)
  if p.independent_probability or p.shared_probability then
    local shared = p.shared_probability
    return (p.independent_probability or 1) * (shared and shared.max - shared.min or 1)
  end
  return p.probability or 1  -- before 2.1.7
end

-- The lowest and highest amount when it does, without the one more item that may come on top.
local function range(p)
  local lo = p.amount or p.amount_min or 1
  return lo, p.amount or math.max(lo, p.amount_max or lo)
end

-- The average amount of a craft; `productivity` (0.5 = +50%) adds its bonus crafts, which leave out what the product
-- has ignored_by_productivity (Kovarex's 40 uranium-235).
function M.expected(p, productivity)
  local lo, hi = range(p)
  local amount = (lo + hi) / 2 + (p.extra_count_fraction or 0)
  if productivity and productivity > 0 then
    amount = amount + math.max(0, amount - (p.ignored_by_productivity or 0)) * productivity
  end
  return amount * M.chance(p)
end

-- [[type, name, average amount], ...] of a recipe's ingredients or products.
function M.amounts(list)
  local out = {}
  for _, p in ipairs(list or {}) do
    out[#out + 1] = { p.type or "item", p.name, round(M.expected(p)) }
  end
  return out
end

-- [[chance, lowest amount, highest amount, extra?], ...] beside M.amounts: what Factorio's rows show ("0.7% ×
-- Uranium-235", "24-50 × Stone"); nil when every entry is a certain, fixed amount. With `extra`, the chance of one more
-- item, the highest has that one in it: Factorio writes "0-1 × Iron plate" and "50% chance of additional product".
function M.detail(list)
  local out, odd = {}, false
  for _, p in ipairs(list or {}) do
    local chance = round(M.chance(p))
    local lo, hi = range(p)
    local extra = round(p.extra_count_fraction or 0)
    if extra > 0 then
      hi = hi + 1
    end
    out[#out + 1] = { chance, round(lo), round(hi), extra > 0 and extra or nil }
    odd = odd or chance ~= 1 or lo ~= hi
  end
  return odd and out or nil
end

-- [type, name, thousandths a second, chance?] for `crafts` crafts a second; the chance only when it isn't certain.
-- What comes out at all is never 0 thousandths.
function M.rate(p, crafts, productivity)
  local each = M.expected(p, productivity) * crafts
  local chance = round(M.chance(p))
  return { p.type or "item", p.name, each > 0 and math.max(1, math.floor(each * 1000 + 0.5)) or 0,
    chance ~= 1 and chance or nil }
end

return M
