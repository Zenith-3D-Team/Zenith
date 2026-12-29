-- The bridge's refusals that Factorio has its own words for, as LocalisedStrings (`msg` `ls`): the client fills
-- them in from the player's install, in their language. The English stays in `text`; a refusal Factorio has no
-- text for has no `ls` and stays ours.

local M = {}

local KEYS = {
  ["Out of reach"] = "cant-reach",
  ["The rocket silo is out of reach"] = "cant-reach",
  ["Inventory full"] = "inventory-full-message.main",
  ["Out of ammo"] = "entity-status.no-ammo",
  ["This recipe cannot be crafted by hand."] = "recipe-not-craftable-in-hand",
  ["Can't mine that"] = "cant-be-mined",
  ["This can't be flipped"] = "cant-be-flipped",
  ["That vehicle is full"] = "vehicle-is-full",
  ["That vehicle belongs to someone else"] = "cant-enter-enemy-vehicles",
  ["Someone else is driving this train"] = "vehicle-already-has-driver",
  ["Nothing to connect to"] = "no-stock-to-connect-found",
  ["Nothing to disconnect"] = "no-stock-to-disconnect-found",
  ["Wire can't reach that far"] = "wire-cant-reach",
  ["That can't take a circuit wire"] = "cant-be-connected-to-wire",
  ["Can't build there"] = "cant-build-reason.cant-build-here",
  ["You can't build in an uncharted area"] = "cant-build-reason.uncharted-area",
  ["No rail nearby"] = "gui-train.too-far-from-rail",
  ["No path to destination"] = "gui-train.no-path-to-destination",
  ["Space platforms can't be deleted while passengers are on board."] = "gui-space-platforms.cant-delete-platform",
}

-- Refusals that name an item: the English up to the name and after it, and Factorio's text that takes the name.
local NAMED = {
  { "^You have no (.+)$", "missing-item" },
  { "^Can't put (.+) in there$", "inventory-restriction.cant-be-placed-in-output-slot" },
}

-- `item_name(name)`: the item's localised name, nil when there is no such item.
function M.ls(text, item_name)
  local key = KEYS[text]
  if key then
    return { key }
  end
  if text:find("^Missing ingredients for ") then
    return { "not-enough-ingredients" }
  end
  for _, row in ipairs(NAMED) do
    local name = text:match(row[1])
    local shown = name and item_name(name)
    if shown then
      return { row[2], shown }
    end
  end
  return nil
end

return M
