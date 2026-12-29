# Bridge test slice 99_pipe_gui_closed.py
# A machine's window closed in the game (its recipe may have changed, and with it its pipe connections): the pipes
# beside it are sent again.

fresh_world()
send({"t": "hello", "v": 1, "sid": "pipegui", "w": 1})
send({"t": "focus", "x": fixed(30.5), "y": fixed(30.5), "r": 64})
send({"t": "sub", "c": [[0, 0]]})
pg_machine = spawn("assembling-machine-1", 30.5, 30.5, force="player")
pg_pipe = spawn("pipe", 30.5, 28.5, force="player")
tick(5)
take()
F["raise"]("on_gui_closed", lua.table_from({"entity": pg_machine, "gui_type": g.defines.gui_type.entity, "player_index": 1}))
tick(3)
pg_sent = str(take())
check(f"'e': [{pg_pipe.unit_number}, " in pg_sent, f"the pipe beside a machine whose window closed is sent again: {pg_sent[:300]}")

pg_machine.set_recipe("copper-cable")
F["raise"]("on_entity_settings_pasted", lua.table_from({"source": pg_machine, "destination": pg_machine, "player_index": 1}))
tick(3)
pg_sent = str(take())
check(f"'e': [{pg_pipe.unit_number}, " in pg_sent, f"the pipe beside a machine pasted onto in the game is sent again: {pg_sent[:300]}")

# A circuit network's recipe (no event): the watch of wired machines sends the pipes.
pg_comb = spawn("constant-combinator", 33.5, 30.5, force="player")
pg_machine.get_wire_connector(g.defines.wire_connector_id.circuit_red, True).connect_to(
    pg_comb.get_wire_connector(g.defines.wire_connector_id.circuit_red, True))
F["raise"]("script_raised_built", lua.table_from({"entity": pg_machine}))
tick(5)
take()
pg_machine.set_recipe("iron-gear-wheel")
tick(120)
pg_sent = str(take())
check(f"'e': [{pg_pipe.unit_number}, " in pg_sent, f"the pipe beside a machine whose circuit set a recipe is sent again: {pg_sent[:300]}")
