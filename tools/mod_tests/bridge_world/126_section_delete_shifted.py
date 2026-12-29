# Bridge test slice 126_section_delete_shifted.py
# Deleting a logistic section after another player removed one above it (space.lua write_section): the index has
# moved on to another section, which must stay.

fresh_world()

sd_chest = spawn("requester-chest", 220.5, 220.5, force="player")
send({"t": "hello", "v": 1, "sid": "sd1", "w": 0, "b": 1})
tick(2)
sd_run = lua.eval("""function(chest, i, item)
  local space = package.loaded["scripts.space"]
  local secs = chest.get_logistic_sections()
  space.write_section(secs, { i = i, del = 1, was_g = "", was_n = 1, was_1 = { item, "normal", 10, -1, "", -1 } })
  local names = {}
  for _, s in ipairs(secs.sections) do
    names[#names + 1] = s.filters[1].value.name
  end
  return table.concat(names, " ")
end""")
lua.execute("""local chest = ...
  local secs = chest.get_logistic_sections()
  for _, item in ipairs({ "iron-plate", "copper-plate", "iron-gear-wheel" }) do
    secs.add_section().filters = { { value = { type = "item", name = item, quality = "normal", comparator = "=" }, min = 10 } }
  end""", sd_chest)
secs_before = sd_run(sd_chest, 1, "iron-plate")
check(secs_before == "copper-plate iron-gear-wheel", f"a section shown as it is can be deleted: {secs_before}")
# A window drawn before that still has copper as section 2.
secs_after = sd_run(sd_chest, 2, "copper-plate")
check(secs_after == "copper-plate iron-gear-wheel", f"a stale delete leaves the section that moved there: {secs_after}")

# A shared group's signal ahead of the requests isn't sent to the client: the first request is the first shown.
sd_signal = lua.eval("""function(chest)
  local space = package.loaded["scripts.space"]
  local removed = 0
  local sec = { group = "", filters = { { value = { type = "virtual", name = "signal-A" }, min = 1 },
    { value = { type = "item", name = "iron-plate", quality = "normal", comparator = "=" }, min = 10 } } }
  local secs = { get_section = function() return sec end,
    remove_section = function() removed = removed + 1 return true end }
  space.write_section(secs, { i = 1, del = 1, was_g = "", was_n = 2, was_1 = { "iron-plate", "normal", 10, -1, "", -1 } })
  return removed
end""")
check(sd_signal(sd_chest) == 1, "a section with a signal ahead of its requests can be deleted")
