"""tools/belt_truth.py --session shared: which runs of one command can share one client (and, live, one server).

A `--compare "A" "B"` / `--repeat n` command used to start a new client (and for live runs a new scratch server) for every
side and every repeat: about a minute each. With `--session shared` (the default) the passes of a command whose
client switches differ only in live switches (belt_items.gd's LIVE / LIVE_VERIFY: the debug menu's Simulation switches,
`--toggle client:` names) run one after the other in one session: the switches are flipped with the truth command
`switch <id>=on|off|default`, then the character goes back to the station and the view settles (live) or the recording is
played again from its first frame in the same client (a fixture: the truth command `restart`).

The live ones that change what the client asks the bridge for in its hello (the schedule's predictions, group summaries,
certainty/exact verify reads, hand puts, quiet splitters, the walk handover, packed splitter rows: the bridge arms those per
client at the hello) are applied the same way and followed by `rejoin` in a live session: the client says `bye`, forgets the
connection and sends a fresh hello, the bridge welcomes it as a new client and the world loads again, in the same process (its
shaders and model loads kept). A fixture can't answer a hello, so there they are not shared (a changed hello is INVALID there).

What is not live keeps its own session (a restart, and the reason is printed): every switch that is not a belt_items.gd
live id (`--belt-engine`: v2's engine and its drawing nodes are made once when the client starts and a lot of the client
reads the choice, so a rejoin can't turn it; the model/graphics/settings switches, the other belt switches), and any switch
with a value that is not on/off.

Pure Python, no client needed; tools/test_belt_truth_session.py.
"""

import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parent.parent
BELT_ITEMS = ROOT / "client" / "scripts" / "world" / "belt_items.gd"

# Live ids whose switch changes the client's hello (belt_items.gd _take_live sets a Bridge property, or Bridge._send_hello
# reads the static): the bridge arms its per-client schedules, groups and hints from the hello, so these need a new join.
HELLO_IDS = frozenset((
    "predict", "mach", "loader", "summary", "atomic", "verify_exact", "verify_cert", "lane", "verify_hand",
    "split_quiet", "walk_handover", "split_packed", "groups",
))

_ENTRY = re.compile(r'^\t\["([a-z0-9_]+)", "([^"]*)", "((?:[^"\\]|\\.)*)"\],?\s*$')
_FLAG = re.compile(r"--[a-z0-9][a-z0-9-]*")


def live_ids(text=None):
    """{live id: [flags in its description]} from belt_items.gd's LIVE and LIVE_VERIFY tables (ordered as written)."""
    if text is None:
        text = BELT_ITEMS.read_text(encoding="utf-8", errors="replace")
    out, inside = {}, False
    for line in text.splitlines():
        line = line.rstrip("\r")
        if line.startswith("const LIVE := [") or line.startswith("const LIVE_VERIFY := ["):
            inside = True
            continue
        if inside and line.startswith("]"):
            inside = False
            continue
        if inside:
            m = _ENTRY.match(line)
            if m:
                out[m.group(1)] = _FLAG.findall(m.group(3))
    return out


def flag_table(text=None, hello=True):
    """{flag: live id} for every flag a live id's description names first in its parenthesis (the one its switch is);
    hello=False leaves out the ids that change the hello."""
    table = {}
    for ident, flags in live_ids(text).items():
        if ident in HELLO_IDS and not hello:
            continue
        for fl in flags[:1]:
            table.setdefault(fl, ident)
    return table


def classify(arg, table=None, hello=True):
    """One client argument: ("live", id, "on"|"off") when it is a live switch set to on or off (bare or =on|true|yes|1 /
    =off|false|no|0), else ("fixed", why)."""
    table = flag_table(hello=hello) if table is None else table
    name, eq, value = arg.partition("=")
    if name in table:
        if not eq or value.lower() in ("on", "true", "yes", "1"):
            return ("live", table[name], "on")
        if value.lower() in ("off", "false", "no", "0"):
            return ("live", table[name], "off")
        return ("fixed", "%s: a value that is not on/off, which a live switch can't take" % arg)
    ids = live_ids()
    for ident, flags in ids.items():
        if ident in HELLO_IDS and name in flags[:1]:
            return ("fixed", "%s changes the client's hello (the bridge arms it per client at the join)" % arg)
    return ("fixed", "%s is not a live belt switch (belt_items.gd LIVE / LIVE_VERIFY)" % arg)


def normalise(args):
    return [str(a) for a in args if str(a)]


def plan(sides, mode="shared", extra=None, table=None, hello=True):
    """Groups of passes that can share a client.

    sides: [(label, [client args of that side])]; extra (a command's own --client-arg) is on every pass.
    Returns {"mode", "common": [args every pass launches with], "passes": [{"label", "live": [(id, on|off)], "fixed":
    [args]}], "groups": [[pass indexes]], "reasons": [str]}. mode "per-run": every pass its own group (the old
    behaviour). A pass's `fixed` args (not live, not in every pass) decide its group: the same fixed args, one session."""
    table = flag_table(hello=hello) if table is None else table
    extra = normalise(extra or [])
    args = [normalise(a) for _, a in sides]
    common = [x for x in args[0] if all(x in other for other in args[1:])] if args else []
    passes, reasons = [], []
    for (label, _), a in zip(sides, args):
        live, fixed = [], []
        for x in a:
            if x in common:
                continue
            c = classify(x, table, hello)
            if c[0] == "live":
                live.append((c[1], c[2]))
            else:
                fixed.append(x)
                if c[1] not in reasons:
                    reasons.append(c[1])
        passes.append({"label": label, "live": live, "fixed": fixed})
    # (a live id one side sets and another leaves: the other's value is the client's own default, `switch id=default`)
    ids = sorted({i for p in passes for i, _ in p["live"]})
    state = {}
    for p in passes:
        have = {i for i, _ in p["live"]}
        p["live"] = [(i, v) for i, v in p["live"]] + [(i, "default") for i in ids if i not in have]
        # (a hello-changing id whose value changes from the pass before: the pass rejoins after applying it)
        p["rejoin"] = any(i in HELLO_IDS and state.get(i, "default") != v for i, v in p["live"])
        state.update(dict(p["live"]))
    groups = []
    if mode == "per-run":
        groups = [[i] for i in range(len(passes))]
    else:
        keys = {}
        for i, p in enumerate(passes):
            keys.setdefault(tuple(p["fixed"]), []).append(i)
        groups = list(keys.values())
    return {"mode": mode, "common": common + extra, "passes": passes, "groups": groups, "reasons": reasons, "ids": ids}


def describe(pl):
    """The plan in words, for the report's top: which session each pass is in and what restarts."""
    lines = ["session: %s" % pl["mode"]]
    if pl["mode"] == "per-run":
        lines.append("  every pass starts its own client (--session per-run, the old way)")
        return lines
    for n, g in enumerate(pl["groups"]):
        labels = ", ".join(pl["passes"][i]["label"] for i in g)
        fixed = pl["passes"][g[0]]["fixed"]
        lines.append("  session %d: %s%s" % (n + 1, labels, (" (launched with %s)" % " ".join(fixed)) if fixed else ""))
    if len(pl["groups"]) > 1:
        lines.append("  more than one session: these switches are not live, so their side restarts:")
        for r in pl["reasons"]:
            lines.append("    - " + r)
    live = [(p["label"], p["live"]) for p in pl["passes"] if p["live"]]
    for lab, sw in live:
        lines.append("  %s applies live: %s" % (lab, " ".join("%s=%s" % s for s in sw)))
    for p in pl["passes"]:
        if p.get("rejoin"):
            lines.append("  %s: its switches change the hello, so the client leaves and joins the server again (same process)" % p["label"])
    return lines
