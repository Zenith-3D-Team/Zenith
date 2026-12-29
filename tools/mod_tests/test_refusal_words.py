"""The bridge's refusals with Factorio's own words (scripts/refusal_words.lua): the keys sent as `ls`, the item
named, and none for what Factorio has no text for.
    python tools/mod_tests/test_refusal_words.py
"""
import pathlib
import sys

from lupa.lua52 import LuaRuntime

ROOT = pathlib.Path(__file__).resolve().parents[2]
SOURCE = (ROOT / "mod/factorio-3d-bridge/scripts/refusal_words.lua").read_text(encoding="utf-8")

lua = LuaRuntime(unpack_returned_tuples=True)
words = lua.execute(SOURCE)
item_name = lua.eval('function(n) if n == "iron-plate" then return "IRON" end end')


def ls(text):
    got = words.ls(text, item_name)
    return None if got is None else list(got.values())


fails = 0
for text, want in [
    ("Out of reach", ["cant-reach"]),
    ("Inventory full", ["inventory-full-message.main"]),
    ("Missing ingredients for gear", ["not-enough-ingredients"]),
    ("You have no iron-plate", ["missing-item", "IRON"]),
    ("Can't put iron-plate in there", ["inventory-restriction.cant-be-placed-in-output-slot", "IRON"]),
    ("Can't put that in there", None),
    ("Still busy with the last areas", None),
]:
    got = ls(text)
    ok = got == want
    print(("ok   " if ok else "FAIL ") + f"{text!r}: {got}")
    fails += 0 if ok else 1

# The two refusal senders use it.
puppet = (ROOT / "mod/factorio-3d-bridge/scripts/puppet.lua").read_text(encoding="utf-8")
ok = puppet.count("ls = ls or words_for(text)") == 1 and puppet.count("ls = words_for(text)") == 1
print(("ok   " if ok else "FAIL ") + "puppet.refuse and refuse_any send them")
fails += 0 if ok else 1
sys.exit(1 if fails else 0)
