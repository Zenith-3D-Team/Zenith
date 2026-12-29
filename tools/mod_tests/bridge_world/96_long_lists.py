# Bridge test slice 96_long_lists.py
# Every list that can outgrow a datagram goes through transport.send_list: split in order under the limit, and a
# short one keeps today's shape (no part, parts).

import json
import os
import pathlib

fresh_world()
check(lua.eval("""(function()
  local transport = package.loaded["scripts.transport"]
  local long = string.rep("x", 60)
  local shapes = {
    recipes = function(i) return long .. i end,
    rg = function(i) return { long, "a", "b " .. i, "c" } end,
    rmap = function(i) return { "crafting", long .. i } end,
    stops = function(i) return long .. i end,
    bpl = function(i) return { i, "blueprint", long, { { "item", long } } } end,
    pl = function(i) return { i, long, 1, 0, 0, 0, 0, "nauvis", 0, 0, "", "" } end,
    perms = function(i) return { "Default", { long .. i } } end,
  }
  for _, make in pairs(shapes) do
    local list, sent = {}, {}
    for i = 1, 2000 do list[i] = make(i) end
    transport.send_list(function(m) sent[#sent + 1] = m end, { t = "x" }, list)
    local n = 0
    for i, m in ipairs(sent) do
      if m.part ~= i or m.parts ~= #sent or #helpers.table_to_json(m) > 65507 then return false end
      for _, v in ipairs(m.l) do
        n = n + 1
        if v ~= list[n] then return false end
      end
    end
    if n ~= 2000 or #sent < 2 then return false end
    sent = {}
    transport.send_list(function(m) sent[#sent + 1] = m end, { t = "x" }, { make(1) })
    if #sent ~= 1 or sent[1].part or sent[1].parts then return false end
  end
  return true
end)()"""), "long lists: split in order under the datagram limit, a short one stays as it was")

# The real senders' parts, in small parts, are the client test's fixture (client/tests/long_lists_test.gd).
# ZENITH_WRITE_FIXTURE=1 writes it again.
ll_parts = json.loads(lua.eval("""(function()
  local transport = package.loaded["scripts.transport"]
  local bytes, now, reliable = transport.LIST_PART_BYTES, transport.send_now, transport.send_reliable
  local out, key = {}, nil
  local function keep(m)
    local k = key or (m.t == "gl" and "gl_" .. m.lk) or m.t
    out[k] = out[k] or {}
    out[k][#out[k] + 1] = m
  end
  transport.LIST_PART_BYTES, transport.send_now, transport.send_reliable = 60, keep, keep
  local names = {}
  for i = 1, 12 do names[i] = string.format("modded-recipe-%02d", i) end
  transport.send_list(keep, { t = "recipes" }, names)
  local groups = {}
  for i = 1, 12 do groups[i] = { "group", "g", "sg", tostring(i) } end
  local state = { u = 7, rl = names, rg = groups, tr = { stops = names } }
  package.loaded["scripts.screens"].split_lists(state)
  local map = package.loaded["scripts.crafting"].map_rows({ crafting = names, smelting = { "furnace" } }, true)
  transport.send_list(keep, { t = "rmap", lk = "cm" }, map)
  local records = {}
  for i = 1, 6 do records[i] = { i, "blueprint", "Plan " .. i, { { "item", "rail" } } } end
  transport.send_list(keep, { t = "bpl", src = "game", who = "" }, records)
  local players = {}
  for i = 1, 6 do players[i] = { i, "player" .. i, 1, 0, 0, 0, 0, "nauvis", 0, 0, "", "" } end
  transport.send_list(keep, { t = "pl", me = 1, u = 7 }, players)
  local rows = {}
  for i = 1, 6 do rows[i] = { "Default", { "player" .. i } } end
  transport.send_list(keep, { t = "perms", me = "Default", on = true }, rows)
  transport.LIST_PART_BYTES, transport.send_now, transport.send_reliable = bytes, now, reliable
  return helpers.table_to_json(out)
end)()"""))
ll_path = pathlib.Path(__file__).resolve().parents[2] / "client" / "tests" / "data" / "long_lists.json"
if os.environ.get("ZENITH_WRITE_FIXTURE"):
    ll_path.write_text(json.dumps(ll_parts, sort_keys=True) + "\n", encoding="utf-8", newline="\n")
check(json.loads(ll_path.read_text(encoding="utf-8")) == ll_parts and all(len(v) > 1 for v in ll_parts.values()),
      f"long lists: the client test's fixture is what the bridge sends, each list in several parts: {sorted(ll_parts)}")

# On the wire each part still says which list it is (every message's `k` is its tick).
send({"t": "hello", "v": 1, "sid": "ll", "w": 1})
tick(3)
take()
lua.execute("""
local transport = package.loaded["scripts.transport"]
local names = {}
for i = 1, 2000 do names[i] = string.rep("x", 40) .. i end
package.loaded["scripts.screens"].split_lists({ u = 7, rl = names, rg = {} })
transport.send_list(transport.send_reliable, { t = "rmap", lk = "cm" }, { { "crafting", "a" } })
""")
tick(20)
ll_msgs = take()
ll_rl = [m for m in of_type(ll_msgs, "gl") if m["lk"] == "rl"]
check(len(ll_rl) > 1 and sum(len(m["l"]) for m in ll_rl) == 2000, f"gl: every part names its list: {[m.get('lk') for m in of_type(ll_msgs, 'gl')]}")
check([m["lk"] for m in of_type(ll_msgs, "rmap")] == ["cm"], "rmap: so does the machine map")
