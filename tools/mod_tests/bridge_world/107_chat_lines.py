# Bridge test slice 107_chat_lines.py
# Chat (chat_lines.lua): a client's line is its player's own, to their force, to everybody or to one player; who may pass
# for whom; mutes; what players type in Factorio; the game's own lines; an admin's commands.

fresh_world()
ch_never = int(g.defines.print_skip.never)


def ch_event(name, **data):
    F["raise"](name, lua.table_from(data, recursive=True))


def ch_after(n=2):
    """What each client got since the last call: {port: [chat and msg messages]}."""
    tick(n)
    return {port: [{k: v for k, v in m.items() if k != "k"} for m in msgs if m["t"] in ("chat", "msg", "cmdr")]
            for port, msgs in take_by_port().items()}


def ch_send(msg, port=CLIENT_PORT, player=0, fresh=True):
    """That client's message, as if it came in on that player's machine: (what was printed, what each client got)."""
    if fresh:
        g.storage.f3d_said = None  # (the limit of lines has a check of its own)
    ch_after()
    F.prints, F.console_chats = lua.table(), lua.table()
    F.packet(json.dumps(msg), port, player)
    got = ch_after()
    for p in F.prints.values():
        check(p.skip == ch_never, f"chat: nothing said twice is left out: {p.to} {p.text}")
    return [(p.to, p.text.split("]", 1)[1]) for p in F.prints.values()], got


def ch_say(text, to=None, **how):
    return ch_send({"t": "chat", "text": text, **({} if to is None else {"to": to})}, **how)


def ch_heard():
    return [(int(c[1]), c[2]) for c in F.console_chats.values()]


def ch_chats(got, port):
    return [(m["from"], m["text"], m.get("to")) for m in got.get(port, []) if m["t"] == "chat"]


def ch_refused(got, port=CLIENT_PORT):
    return [m["text"] for m in got.get(port, []) if m["t"] == "msg"]


def ch_alive():
    send({"t": "hello", "v": 1, "sid": "ch1", "w": 1})
    send({"t": "hello", "v": 1, "sid": "ch2", "w": 1}, port=PORT_B)


# Nobody connected: nothing sent, no error.
ch_event("on_player_unmuted", player_index=1)
ch_event("on_console_chat", message="anybody?")
check(not ch_after(3), "chat: no client, nothing sent")

send({"t": "hello", "v": 1, "sid": "ch1", "w": 0})
tick(4)
ch_welcome = of_type(take(), "welcome")
check(ch_welcome and ch_welcome[-1].get("ct") == 1, "chat: welcome says that `to` is understood")
send({"t": "hello", "v": 1, "sid": "ch2", "w": 0}, port=PORT_B)
tick(10)
take_by_port()

# --- a character without a player -----------------------------------------------------------------------
ch_said, ch_got = ch_say("hello")
check(ch_said == [("force player", "Zenith[/color]: hello")] and not ch_heard(), f"chat: to its force, as Zenith, no player's line: {ch_said} {ch_heard()}")
check(ch_chats(ch_got, CLIENT_PORT) == ch_chats(ch_got, PORT_B) == [("Zenith", "hello", None)], f"chat: each client of the force gets it once: {ch_got}")
ch_said, ch_got = ch_say("me too", port=PORT_B)
check(ch_chats(ch_got, CLIENT_PORT) == ch_chats(ch_got, PORT_B) == [("Zenith", "me too", None)], f"chat: whichever of them speaks: {ch_got}")
ch_said, _ = ch_say("ok")
F.packet(json.dumps({"t": "chat", "text": "ok"}), CLIENT_PORT)
check(len(F.prints) == 2, "chat: the same word at once again is said again")

# --- one line, whatever is sent ---------------------------------------------------------------------------
ch_said, ch_got = ch_say("  one\n[color=red]Ann\tjoined\u2028the\u202egame\x7f ")
check(ch_said == [("force player", "Zenith[/color]: one [color=red]Ann joined the game")], f"chat: control characters and line ends become spaces: {ch_said}")
ch_said, _ = ch_say("x" + "\u00e9" * 400)
check(len(ch_said) == 1 and ch_said[0][1] == "Zenith[/color]: x" + "\u00e9" * 249, f"chat: cut at 500 bytes between two characters: {len(ch_said[0][1])}")
for ch_bad in ({"text": ["", "x"]}, {"text": {"a": 1}}, {"text": 5}, {"text": ""}, {"text": " \n "}, {}, {"text": "x", "to": ["*"]}, {"text": "x", "to": 7},
               {"text": "x", "to": "a" * 101}, {"text": "x", "to": "a\nb"}):
    ch_said, ch_got = ch_send({"t": "chat", **ch_bad})
    check(not ch_said and not ch_got.get(PORT_B) and not ch_chats(ch_got, CLIENT_PORT), f"chat: {ch_bad} says nothing: {ch_said} {ch_got}")

ch_alive()
g.storage.f3d_said = None
F.prints = lua.table()
for _ in range(15):
    F.packet(json.dumps({"t": "chat", "text": "spam"}), CLIENT_PORT)
ch_got = ch_after()
check(len(F.prints) == 10 and len(ch_refused(ch_got)) == 1 and "Too many" in ch_refused(ch_got)[0], f"chat: ten lines at once, then told once: {len(F.prints)} {ch_refused(ch_got)}")
ch_said, ch_got = ch_say("still here", port=PORT_B, fresh=False)
check(len(ch_said) == 1, "chat: another client isn't held back by it")
g.game.speed = 1 / 60
ch_said, _ = ch_say("slowly", fresh=False)
g.game.speed = 1
check(not ch_said, "chat: a slow game doesn't let more through")
tick(300)
ch_said, _ = ch_say("again", fresh=False)
check(len(ch_said) == 1 and g.storage.f3d_said[PORT_B] is None, "chat: five seconds later it goes on, and what was counted is forgotten")

# --- the player a client plays ----------------------------------------------------------------------------
ch_alive()
ch_owner = F.make_offline_player(1, "owner", 0.5, 0.5)
F.commands["f3d-player"](lua.table_from({"name": "f3d-player", "parameter": "owner"}))
tick(2)
g.storage.f3d.owner_pick = None  # (as if the bridge had found them)
F.player_data[ch_owner].tag = "[AFK]"
ch_said, ch_got = ch_say("hi")
check(ch_said == [("force player", "owner [AFK][/color]: hi")] and not ch_heard(), f"chat: a stand-in speaks as its player: {ch_said}")
ch_line = ch_got[PORT_B][0]
check(ch_line == {"t": "chat", "from": "owner", "text": "hi", "tg": "[AFK]", "c": [0.2, 0.4, 0.6]}, f"chat: with their colour and tag: {ch_line}")
F.player_data[ch_owner].tag = ""
ch_real = spawn("character", 0.5, 0.5, force="player")
F.connect_player(ch_owner, ch_real)
ch_got = ch_after()
check(g.storage.f3d.puppet.unit_number == ch_real.unit_number, "chat: who joins still gets their character")
check([(m["ev"], m["pi"], m["ls"]) for m in ch_got[PORT_B]] == [("join", 1, ["multiplayer.player-joined-game", "owner"])], f"chat: and is told of: {ch_got}")
ch_said, ch_got = ch_say("hi")
check(ch_heard() == [(1, "hi")] and len(ch_said) == 1 and len(ch_chats(ch_got, CLIENT_PORT)) == len(ch_chats(ch_got, PORT_B)) == 1,
      f"chat: other mods hear a connected player's line once, the clients too: {ch_heard()} {ch_got}")
F.chat_error = "a mod's handler"
ch_say("hi")
F.chat_error = None
ch_event("on_console_chat", player_index=1, message="typed in Factorio")
check(ch_chats(ch_after(), PORT_B) == [("owner", "typed in Factorio", None)], "chat: another mod's error leaves nothing shut")

# Over the relay anybody can come: they don't pass for the player.
send({"t": "hello", "v": 1, "sid": "ch1", "w": 1, "rl": 1})
for _ in range(3):
    tick(230)
    ch_alive()
ch_said, _ = ch_say("I am the owner")
check(ch_said == [("force player", "owner (Zenith)[/color]: I am the owner")] and not ch_heard(), f"chat: a client of the relay is marked: {ch_said} {ch_heard()}")
send({"t": "hello", "v": 1, "sid": "ch9", "w": 0})
ch_said, _ = ch_say("and now?")
check(ch_said[0][1].startswith("owner (Zenith)"), f"chat: a new session on the port too: {ch_said}")
_, ch_got = ch_say("a secret", to="owner", port=PORT_B)
check(ch_chats(ch_got, CLIENT_PORT) == [], f"chat: and isn't given their whispers: {ch_got}")
g.storage.f3d.owner_pick = 1
ch_said, _ = ch_say("picked by name")
check(ch_said[0][1].startswith("owner[/color]"), f"chat: unless the server's owner picked the player: {ch_said}")
g.storage.f3d.owner_pick = None
g.storage.f3d_said = lua.table_from({"relay": {"at": int(g.game.tick), "n": 30}}, recursive=True)
ch_said, _ = ch_say("a new port each time", fresh=False)
check(not ch_said, f"chat: all who come over the relay have one count too: {ch_said}")
g.storage.f3d.client.rl = None
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "relay_mux off"}))  # (what is sent still goes to the client's own port)
send({"t": "mux", "p": 40000})  # an older relay's sign
ch_said, _ = ch_say("and now?")
check(ch_said[0][1].startswith("owner (Zenith)"), f"chat: an older relay is known by its mux: {ch_said}")
g.package.loaded["scripts.transport"].forget_mux(CLIENT_PORT)
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "relay_mux default"}))
g.storage.f3d.client.rl = None
send({"t": "hello", "v": 1, "sid": "ch1", "w": 0})
tick(10)
# A name of the client's own saying is marked too.
send({"t": "hello", "v": 1, "sid": "ch2", "w": 1, "pn": "bo_b"}, port=PORT_B)
ch_said, _ = ch_say("hello", port=PORT_B)
check(ch_said[0][1].startswith("bo_b (Zenith)[/color]"), f"chat: without a player, as the name over the character: {ch_said}")
send({"t": "hello", "v": 1, "sid": "ch2", "w": 1, "pn": "Server: log out now"}, port=PORT_B)
ch_said, _ = ch_say("hello", port=PORT_B)
check(ch_said[0][1].startswith("Zenith[/color]"), f"chat: a name no account can have isn't said: {ch_said}")
ch_alive()
# From a player's own machine it is that player's, whatever character is played there.
ch_ann, ch_ann_c = F.create_player(2, "ann", 6.5, 0.5)
ch_said, _ = ch_say("mine", player=2)
check(ch_said == [("force player", "ann[/color]: mine")] and ch_heard() == [(2, "mine")], f"chat: a line from ann's machine is ann's: {ch_said}")

# --- shout and whisper -----------------------------------------------------------------------------------------
ch_alive()
ch_said, ch_got = ch_say("all of you", to="*")
check(ch_said == [("*", "owner[/color] (command-output.shout): all of you")] and ch_chats(ch_got, PORT_B) == [("owner", "all of you", "*")] and not ch_heard(),
      f"chat: a shout goes to everybody: {ch_said} {ch_got}")
ch_said, ch_got = ch_say("psst", to="ann")
check(ch_said == [("ann", "owner[/color] (command-output.whisper): psst")] and ch_chats(ch_got, CLIENT_PORT) == [("owner", "psst", "ann")]
      and not ch_got.get(PORT_B), f"chat: a whisper reaches ann, its echo the sender, nobody else: {ch_said} {ch_got}")
ch_said, ch_got = ch_say("psst", to="owner", port=PORT_B)
check([p[0] for p in ch_said] == ["owner"] and ch_chats(ch_got, CLIENT_PORT) == [("Zenith", "psst", "owner")] == ch_chats(ch_got, PORT_B),
      f"chat: whispered to a client's player: {ch_said} {ch_got}")
ch_said, ch_got = ch_say("psst", to="nobody")
check(not ch_said and ch_refused(ch_got) == ['Player "nobody" was not found.'] and not ch_chats(ch_got, PORT_B), f"chat: nobody by that name: {ch_said} {ch_got}")
F.make_offline_player(3, "gone", 0.5, 0.5)
ch_said, ch_got = ch_say("psst", to="gone")
check(not ch_said and ch_refused(ch_got) == ["gone isn't online."], f"chat: not here: {ch_said} {ch_got}")
ch_said, ch_got = ch_send({"t": "cmd", "id": 1, "text": "/whisper ann old way"})
check(ch_said == [("ann", "owner[/color] (command-output.whisper): old way")] and [m for m in ch_got[CLIENT_PORT] if m["t"] == "cmdr"][0]["l"] == ["Whispered to ann: old way"],
      f"chat: /whisper as an older client sends it: {ch_said} {ch_got}")
ch_said, ch_got = ch_send({"t": "cmd", "id": 2, "text": "/whisper * hello all"})
check(not ch_said, f"chat: which is no way to shout: {ch_said}")

# --- typed in Factorio ------------------------------------------------------------------------------------------
ch_event("on_console_command", command="s", parameters="hey", player_index=2)
ch_got = ch_after()
check(ch_chats(ch_got, CLIENT_PORT) == ch_chats(ch_got, PORT_B) == [("ann", "hey", "*")], f"chat: /s in Factorio: {ch_got}")
ch_event("on_console_command", command="whisper", parameters="owner only you", player_index=2)
ch_got = ch_after()
check(ch_chats(ch_got, CLIENT_PORT) == [("ann", "only you", "owner")] and not ch_got.get(PORT_B), f"chat: /whisper in Factorio: {ch_got}")
for ch_name, ch_text in (("whisper", "gone hi"), ("whisper", "owner"), ("r", "hi"), ("c", "game.print(1)"), ("w", "")):
    ch_event("on_console_command", command=ch_name, parameters=ch_text, player_index=2)
check(not any(ch_chats(ch_after(), p) for p in (CLIENT_PORT, PORT_B)), "chat: other commands show nothing")

# --- another force ----------------------------------------------------------------------------------------------
ch_alive()
ch_blue = F.add_team("blue")
F.whole_team("blue")
g.storage.f3d_extra[PORT_B].puppet.force = ch_blue
_, ch_got = ch_say("our plan")
check(ch_chats(ch_got, CLIENT_PORT) and not ch_chats(ch_got, PORT_B), f"chat: another force doesn't get a client's line: {ch_got}")
ch_said, ch_got = ch_say("theirs", port=PORT_B)
check([p[0] for p in ch_said] == ["force blue"] and not ch_chats(ch_got, CLIENT_PORT) and ch_chats(ch_got, PORT_B), f"chat: nor the other way round: {ch_said} {ch_got}")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "team_sight off"}))
ch_event("on_console_chat", player_index=2, message="typed")
ch_got = ch_after()
check(ch_chats(ch_got, CLIENT_PORT) and not ch_chats(ch_got, PORT_B), f"chat: nor what is typed in Factorio: {ch_got}")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "team_sight default"}))
ch_event("on_console_chat", message="the server")
ch_got = ch_after()
check(ch_chats(ch_got, CLIENT_PORT) == ch_chats(ch_got, PORT_B) == [("", "the server", None)], f"chat: the server's own line goes to all: {ch_got}")
_, ch_got = ch_say("everyone", to="*")
check(ch_chats(ch_got, PORT_B), "chat: a shout does")
ch_event("on_player_died", player_index=2)
ch_got = ch_after()
check([m["ls"] for m in ch_got[CLIENT_PORT]] == [["multiplayer.player-died", "ann", "[gps=6,0,nauvis]"]] and not ch_chats(ch_got, PORT_B),
      f"chat: a death, with its place, only to its force: {ch_got}")
ch_event("on_player_died", player_index=2, cause={"valid": True, "type": "unit", "name": "small-biter", "localised_name": ["entity-name.small-biter"]})
ch_line = ch_after()[CLIENT_PORT][0]
check(ch_line["ls"] == ["multiplayer.player-died-by", "ann", ["entity-name.small-biter"], "[gps=6,0,nauvis]"] and ch_line["pi"] == 2 and "small biter" in ch_line["text"],
      f"chat: by what: {ch_line}")
g.storage.f3d_extra[PORT_B].puppet.force = g.game.forces.player

# --- muted ------------------------------------------------------------------------------------------------------
ch_alive()
ch_event("on_player_muted", player_index=1)
ch_said, ch_got = ch_say("can you hear me")
check(not ch_said and ch_refused(ch_got) == ["You are muted"], f"chat: a muted player's client says nothing: {ch_said} {ch_got}")
ch_said, ch_got = ch_send({"t": "cmd", "id": 3, "text": "/whisper ann hello"})
check(not ch_said, f"chat: nor by /whisper: {ch_said}")
ch_said, _ = ch_say("from my machine", port=PORT_B, player=1)
check(not ch_said, f"chat: nor from their machine with another character: {ch_said}")
ch_event("on_console_command", command="shout", parameters="hey", player_index=1)
ch_event("on_console_command", command="w", parameters="ann hey", player_index=1)
check(not any(ch_chats(ch_after(), p) for p in (CLIENT_PORT, PORT_B)), "chat: nor by /shout and /whisper in Factorio")
ch_event("on_player_unmuted", player_index=1)
check(len(ch_say("back")[0]) == 1, "chat: unmuted, again")
ch_event("on_player_banned", player_index=1, player_name="owner")
check(not ch_say("still here")[0], "chat: nor does who stands in for a banned player")
ch_event("on_player_unbanned", player_index=1, player_name="owner")
check(len(ch_say("back")[0]) == 1 and not list(g.storage.f3d_banned.keys()) and not list(g.storage.f3d_muted.keys()), "chat: nothing is kept of it")
ch_after()

# --- the game's own lines ------------------------------------------------------------------------------------------
ch_alive()
ch_why = g.defines.disconnect_reason
for ch_name, ch_data, ch_want in [
    ("on_player_joined_game", {"player_index": 2}, ("join", ["multiplayer.player-joined-game", "ann"])),
    ("on_player_left_game", {"player_index": 2, "reason": ch_why.quit}, ("leave", ["multiplayer.player-left-game", "ann"])),
    ("on_player_left_game", {"player_index": 2, "reason": ch_why.dropped}, ("leave", ["multiplayer.player-dropped", "ann"])),
    ("on_player_left_game", {"player_index": 2, "reason": ch_why.kicked}, None),
    ("on_player_left_game", {"player_index": 2, "reason": ch_why.banned}, None),
    ("on_player_kicked", {"player_index": 2, "by_player": 1, "reason": "a\\nb"}, ("kick", ["player-was-kicked", "ann", "owner", "a b"])),
    ("on_player_banned", {"player_index": 2, "player_name": "ann", "by_player": 1}, ("ban", ["player-was-banned", "ann", "owner", ["unspecified"]])),
    ("on_player_banned", {"player_name": "stranger", "by_player": 1}, ("ban", ["unknown-player-was-banned", "stranger", "owner", ["unspecified"]])),
    ("on_player_unbanned", {"player_index": 2, "player_name": "ann", "by_player": 1}, ("unban", ["player-was-unbanned", "ann", "owner"])),
    ("on_player_promoted", {"player_index": 2}, ("promote", ["player-was-promoted", "ann", ["script"]])),
    ("on_player_demoted", {"player_index": 2}, ("demote", ["player-was-demoted", "ann", ["script"]])),
    ("on_player_muted", {"player_index": 2}, ("mute", ["command-output.player-muted", "ann", ["script"]])),
    ("on_player_unmuted", {"player_index": 2}, ("unmute", ["command-output.player-unmuted", "ann", ["script"]])),
]:
    ch_event(ch_name, **ch_data)
    ch_got = ch_after()
    for ch_port in (CLIENT_PORT, PORT_B):
        ch_lines = [(m["ev"], m["ls"]) for m in ch_got.get(ch_port, []) if m["t"] == "chat"]
        check(ch_lines == ([ch_want] if ch_want else []), f"chat: {ch_name} {ch_data} on {ch_port}: {ch_lines}")
ch_event("on_console_command", command="mute", parameters="ann", player_index=2)
ch_event("on_player_muted", player_index=2)
check([m["ls"][2] for m in ch_after()[PORT_B]] == [["script"]], "chat: a command from who is no admin did nothing")
F.player_data[ch_owner].admin = True
for ch_first in (True, False):  # who typed it, the command's event before or after
    for ch_name, ch_data in sorted([("on_console_command", {"command": "mute", "parameters": "ann", "player_index": 1}), ("on_player_muted", {"player_index": 2})], reverse=not ch_first):
        ch_event(ch_name, **ch_data)
    ch_got = ch_after()
    check([m["ls"] for m in ch_got[PORT_B]] == [["command-output.player-muted", "ann", "owner"]], f"chat: muted by whom (command first: {ch_first}): {ch_got}")
g.game.mute_player(2)
ch_got = ch_after()
check([m["ls"] for m in ch_got[PORT_B]] == [["command-output.player-muted", "ann", "<server>"]], f"chat: muted by another mod, told once: {ch_got}")
ch_event("on_player_removed", player_index=2)
check(not list(g.storage.f3d_muted.keys()), "chat: a removed player's number carries no mute on")

# --- an admin's commands --------------------------------------------------------------------------------------------
ch_alive()


def ch_command(text, player, port=PORT_B):
    F.console_acts = lua.table()
    _, got = ch_send({"t": "cmd", "id": 5, "text": text}, port=port, player=player)
    return [tuple(a.values()) for a in F.console_acts.values()], [m for m in got.get(port, []) if m["t"] == "cmdr"][0], got


F.player_data[ch_owner].admin = True
for ch_text in ("/kick ann", "/ban ann", "/unban ann", "/mute ann", "/unmute ann", "/promote ann", "/demote owner"):
    ch_acts, ch_reply, _ = ch_command(ch_text, 0)
    check(not ch_acts and "needs RCON" in ch_reply["l"][0], f"chat: {ch_text} from the server's side (the relay's too) isn't done: {ch_acts} {ch_reply}")
    ch_acts, ch_reply, _ = ch_command(ch_text, 2)
    check(not ch_acts and ch_reply.get("na") == 1, f"chat: {ch_text} from who is no admin isn't done: {ch_acts} {ch_reply}")
# Another PC's packets from the same port take nothing over.
ch_alive()
for ch_msg in ({"t": "hello", "v": 1, "sid": "thief", "w": 1}, {"t": "bye"}, {"t": "mux", "p": 5}):
    ch_send(ch_msg, port=PORT_B, player=2)
    ch_client = g.storage.f3d_extra[PORT_B].client
    check(ch_client is not None and ch_client.sid == "ch2" and not ch_client.rl, f"chat: {ch_msg['t']} from another PC's same port does nothing")
g.storage.f3d_extra[PORT_B].client.rl = True  # a relay beside the admin's own game
for ch_text in ("/promote ann", "/kick ann"):
    ch_acts, ch_reply, _ = ch_command(ch_text, 1)
    check(not ch_acts and "needs RCON" in ch_reply["l"][0], f"chat: {ch_text} over a relay on the admin's machine isn't done: {ch_acts} {ch_reply}")
ch_said, _ = ch_say("I am the owner", port=PORT_B, player=1)
check(ch_said == [("force player", "Zenith[/color]: I am the owner")] and not ch_heard(), f"chat: nor said as the admin: {ch_said}")
ch_said, _ = ch_say("the desktop's own", player=1)
check(ch_heard() == [(1, "the desktop's own")], f"chat: another port of that machine is the admin's still: {ch_said}")
g.storage.f3d_extra[PORT_B].client.rl = None
check(ch_ann.admin is False and ch_owner.admin is True, "chat: and nobody was promoted or demoted")
ch_acts, ch_reply, ch_got = ch_command("/kick ann being rude", 1)
check(ch_acts == [("kick", "ann", "being rude")] and ch_reply["l"] == ["Kicking ann"], f"chat: an admin on their own machine kicks: {ch_acts} {ch_reply}")
for ch_port in (CLIENT_PORT, PORT_B):
    ch_lines = [m["ls"] for m in ch_got[ch_port] if m.get("ev") == "kick"]
    check(ch_lines == [["player-was-kicked", "ann", "owner", "being rude"]], f"chat: and {ch_port} hears of it once: {ch_lines}")
ch_acts, ch_reply, ch_got = ch_command("/promote ann", 1)
check(ch_ann.admin is True and [m["ls"] for m in ch_got[CLIENT_PORT] if m["t"] == "chat"] == [["player-was-promoted", "ann", "owner"]], f"chat: promotes: {ch_got}")
ch_command("/demote ann", 1)
check(ch_ann.admin is False, "chat: demotes")
check([ch_command(t, 1)[0] for t in ("/mute ann", "/unmute ann", "/ban stranger", "/unban stranger")]
      == [[("mute", "ann")], [("unmute", "ann")], [("ban", "stranger")], [("unban", "stranger")]], "chat: mutes, bans, and takes both back")
ch_acts, ch_reply, _ = ch_command("/kick nobody", 1)
check(not ch_acts and "was not found" in ch_reply["l"][0], f"chat: nobody by that name: {ch_reply}")

# --- the map setting off ---------------------------------------------------------------------------------------------
ch_alive()
g.settings["global"]["f3d-chat-as-player"] = lua.table_from({"value": False})
F.printed, F.prints = lua.table(), lua.table()
ch_after()
g.storage.f3d_said = None
send({"t": "chat", "text": "as before"})
ch_got = ch_after()
check("[color=0.6,0.8,1][Zenith][/color]: as before" in [str(p) for p in F.printed.values()] and ch_chats(ch_got, CLIENT_PORT) == [("Zenith", "as before", None)]
      and not ch_chats(ch_got, PORT_B), f"chat: f3d-chat-as-player off: [Zenith] to everybody, the echo to the sender: {ch_got}")
ch_event("on_player_joined_game", player_index=2)
ch_event("on_player_muted", player_index=1)
check(not any(ch_chats(ch_after(), p) for p in (CLIENT_PORT, PORT_B)) and g.storage.f3d_muted[1] is True, "chat: none of the game's lines, mutes are remembered all the same")
ch_event("on_player_unmuted", player_index=1)
ch_said, ch_got = ch_say("still a secret", to="ann")
check([p[0] for p in ch_said] == ["ann"] and not ch_got.get(PORT_B), f"chat: a whisper stays one: {ch_said} {ch_got}")
g.storage.f3d_extra[PORT_B].puppet.force = ch_blue
ch_event("on_console_chat", player_index=2, message="typed")
ch_got = ch_after()
check(ch_chats(ch_got, CLIENT_PORT) == [("ann", "typed", None)] and not ch_chats(ch_got, PORT_B), f"chat: what is typed in Factorio stays its force's: {ch_got}")
ch_event("on_console_chat", message="the server")
ch_got = ch_after()
check(ch_chats(ch_got, CLIENT_PORT) == ch_chats(ch_got, PORT_B) == [("", "the server", None)], f"chat: the server's own line is everybody's: {ch_got}")
g.storage.f3d_extra[PORT_B].puppet.force = g.game.forces.player
