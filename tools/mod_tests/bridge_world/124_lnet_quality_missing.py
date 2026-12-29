# Bridge test slice 124_lnet_quality_missing.py
# The networks window's Requests (logistics.lua): a request for "rare or better" is met by better ones too.

fresh_world()
send({"t": "hello", "v": 1, "sid": "lq", "w": 1})
tick(6)
take()

lq_chest = spawn("requester-chest", 220.5, 220.5, force="player")
lq_secs = lq_chest.get_logistic_sections()
lq_secs.add_section()
lua.execute("""local chest = ...
  chest.get_logistic_sections().get_section(1).filters = { { value = { type = "item", name = "iron-plate",
    quality = "rare", comparator = "\\226\\137\\165" }, min = 30 } }""", lq_chest)
lq_net = F.make_network(61, lua.table_from([0, 0, 0, 0]),
                        lua.table_from([lua.table_from(["iron-plate", 40, "epic"])]))
lq_net.requesters[1] = lq_chest
F.lnets = lua.table_from({"nauvis": lua.table_from([lq_net])})
send({"t": "lnet", "id": 61})
tick(6)
lq = of_type(take(), "lnet")
check(bool(lq) and lq[-1].get("req") == [["iron-plate", 30, 0, "rare"]],
      f"lnet: a rare-or-better request is met by epic ones: {lq[-1:]}")
F.lnets = lua.table()
