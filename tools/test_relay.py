"""Tests server/relay.py over real localhost sockets: a fake bridge (a UDP socket, as Factorio's
--enable-lua-udp port) and Zenith stand-ins over TCP, then tools/mock_server.py behind the relay
losing 5% of its packets, with a Zenith that drops its connection and comes back.

    python3 tools/test_relay.py            # about half a minute
    python3 tools/test_relay.py --quick    # without the mock
    python3 tools/test_relay.py -v         # with the relay's own log
"""

import contextlib
import json
import logging
import os
import pathlib
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent / "server"))
import relay as relay_mod  # noqa: E402
import relay_check  # noqa: E402
from relay_check import RelayClient  # noqa: E402

failures = []
# The relay's own log (refusals, drops) only with -v: the checks say what happened.
logging.basicConfig(level=logging.INFO if "-v" in sys.argv else logging.ERROR, format="      relay: %(message)s")


def check(cond, what):
    print(("ok:   " if cond else "FAIL: ") + what)
    if not cond:
        failures.append(what)


def hello(sid):
    # As Zenith's: RelayClient.send sorts the keys as Godot's JSON.stringify does, which puts "t" past the
    # first 64 bytes (a relay that looked only there never found a real Zenith's session).
    return {"t": "hello", "v": 1, "sid": sid, "w": 0, "b": 1, "bs": 1, "dc": 1, "dd": 192, "dq": 1, "lv": 1, "mg": 0, "z": 1}


class FakeBridge:
    """The bridge's UDP port: what came from which port, and datagrams back to a port."""

    def __init__(self):
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8 << 20)
        self.sock.bind(("127.0.0.1", 0))
        self.port = self.sock.getsockname()[1]
        self.mux_said = []  # (source port, p) of every `mux` command the relay's links sent

    def take(self, count=1, timeout=2.0):
        """Up to `count` datagrams as (bytes, source port); the relay's `mux` commands are noted, not returned."""
        out = []
        end = time.monotonic() + timeout
        while len(out) < count:
            left = end - time.monotonic()
            if left <= 0:
                break
            self.sock.settimeout(left)
            try:
                data, addr = self.sock.recvfrom(65536)
            except socket.timeout:
                break
            except ConnectionResetError:
                continue
            if data.startswith(b'{"t":"mux"'):
                self.mux_said.append((addr[1], json.loads(data)["p"]))
                continue
            out.append((data, addr[1]))
        return out

    def send(self, port, data):
        self.sock.sendto(data, ("127.0.0.1", port))


def start(bridge, **options):
    relay, thread, stop = relay_check.start_relay(bridge.port, **options)
    return relay, stop


def connect(relay, **kw):
    return RelayClient(relay.address[0], relay.address[1], **kw)


def wait_until(cond, timeout=3.0):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if cond():
            return True
        time.sleep(0.02)
    return cond()


# --- the allow list, without sockets ---------------------------------------------------------------
lan = relay_mod.parse_allow(["lan"])
check(relay_mod.is_allowed("192.168.1.20", lan) and relay_mod.is_allowed("10.0.0.5", lan)
      and relay_mod.is_allowed("172.20.1.1", lan) and relay_mod.is_allowed("127.0.0.1", lan),
      "the default allows the private ranges and this PC")
check(not relay_mod.is_allowed("8.8.8.8", lan) and not relay_mod.is_allowed("172.32.0.1", lan)
      and not relay_mod.is_allowed("100.64.0.1", lan), "... and nothing on the internet")
check(relay_mod.is_allowed("::ffff:192.168.1.20", lan) and relay_mod.is_allowed("fe80::1%eth0", lan)
      and not relay_mod.is_allowed("2001:db8::1", lan), "IPv6: v4-mapped and link-local addresses read as LAN")
some = relay_mod.parse_allow(["192.168.1.0/24, 10.8.0.5"])
check(relay_mod.is_allowed("192.168.1.77", some) and relay_mod.is_allowed("10.8.0.5", some)
      and not relay_mod.is_allowed("192.168.2.1", some) and not relay_mod.is_allowed("10.8.0.6", some),
      "--allow takes subnets and single addresses, comma separated")
check(relay_mod.hello_sid(json.dumps(hello("abc"), separators=(",", ":"), sort_keys=True).encode()) == "abc"
      and relay_mod.hello_sid(b'{"t":"focus","x":1}') is None and relay_mod.hello_sid(b'{"t":"hello"') is None,
      "the session id is read from a hello only")

# --- datagrams both ways, unchanged, a port per Zenith ----------------------------------------------
bridge = FakeBridge()
relay, stop = start(bridge)
a = connect(relay)
check(a.greeting == relay_mod.GAME, "a Zenith is greeted")
a.send(hello("a"))
got = bridge.take()
check(len(got) == 1 and json.loads(got[0][0])["sid"] == "a", "its hello reaches the bridge")
check(json.loads(got[0][0]) == {**hello("a"), "rl": 1}, "... as it was sent, marked as come through the relay: %s" % got[0][0])
port_a = got[0][1] if got else 0
big = b"\n".join(json.dumps({"t": "sky", "k": i, "pad": "x" * 1200}).encode() for i in range(48))[:60000]
for bad in (b'{"t":"mux","p":5}', b'{"t":"focus","t":"hello","sid":"x"}', b"[1]", b'{"t":5}', b"\xff\xfe", b"[" * 5000, b'{"x":1}',
            b'{"t":"hello\\u0000x","sid":"a"}', b'{"t\\u0000a":"hello","t":"focus"}'):
    a.send(bad)
a.send(b'{"\\u0074":"\\u0068ello","sid":"a","rl":0}')
got = bridge.take(2, 1.0)
check([json.loads(d) for d, _ in got] == [{"t": "hello", "sid": "a", "rl": 1}], "what isn't a Zenith's own command is dropped, no hello hides that it came this way: %s" % got)
check(not [p for _, p in bridge.mux_said if p == 5], "... and `mux` is the relay's alone")
bridge.send(port_a, big)
bridge.send(port_a, b'{"t":"me","k":5}')
check(a.frame(2.0) == big and a.frame(2.0) == b'{"t":"me","k":5}',
      "the bridge's datagrams reach it whole and in order (a 60,000-byte batch, then a small one)")
for i in range(20):
    a.send({"t": "focus", "x": i, "y": 0, "r": 10})
cmds = bridge.take(20)
check(len(cmds) == 20 and all(json.loads(d)["x"] == i and p == port_a for i, (d, p) in enumerate(cmds)),
      "its commands reach the bridge in order, all from its port")

b = connect(relay)
b.send(hello("b"))
got = bridge.take()
port_b = got[0][1] if got else 0
check(port_b and port_b != port_a, "a second Zenith gets a port of its own (%d, %d): the bridge's second client" % (port_a, port_b))
bridge.send(port_b, b'{"t":"me","k":6}')
check(b.frame(2.0) == b'{"t":"me","k":6}' and a.frame(0.3) is None, "... and only its own datagrams")

# --- coming back ---------------------------------------------------------------------------------------
a.close()
check(wait_until(lambda: relay.by_sid.get("a") is not None and relay.by_sid["a"].zenith is None),
      "a Zenith that goes keeps its port for a while")
bridge.send(port_a, b'{"t":"me","k":7}')  # meanwhile: dropped, as UDP would
a2 = connect(relay)
a2.send(hello("a"))
got = bridge.take()
check(got and got[0][1] == port_a, "the same session connecting again gets its old port back (the bridge sees nothing change)")
bridge.send(port_a, b'{"t":"me","k":8}')
check(a2.frame(2.0) == b'{"t":"me","k":8}', "... and the bridge's datagrams again (none from while it was gone)")

a3 = connect(relay)
a3.send(hello("a"))
got = bridge.take()
check(got and got[0][1] == port_a and wait_until(lambda: a2.frame(0.05) is None and a2.closed),
      "the same session on a new connection while the old one hangs takes its place: the old one is closed")

c = connect(relay)
c.send({"t": "focus", "x": 1, "y": 2, "r": 3})
c.send(hello("c"))
got = bridge.take(2)
check(len(got) == 2 and json.loads(got[0][0])["t"] == "focus" and got[0][1] == got[1][1] and got[0][1] not in (port_a, port_b),
      "commands before the first hello wait for it, then go from the session's own port")
a4 = connect(relay)
a4.send(hello("a-restarted"))
got = bridge.take()
check(got and got[0][1] not in (port_a, port_b), "a new session (Zenith restarted) gets a new port")

# --- not Zenith, not allowed, too many ----------------------------------------------------------------
junk = RelayClient.__new__(RelayClient)
junk.sock = socket.create_connection(relay.address, timeout=2.0)
junk.sock.sendall(b"GET / HTTP/1.1\r\n\r\n")
junk.sock.settimeout(2.0)
try:
    answer = junk.sock.recv(100)
except OSError:
    answer = b""
check(answer == b"", "something that isn't Zenith is closed without an answer")
junk.sock.close()
stop.set()
for z in (b, a3, c, a4):
    z.close()

relay, stop = start(bridge, allow=["10.0.0.0/8"])
sock = socket.create_connection(relay.address, timeout=2.0)
sock.sendall(relay_mod.GAME)
sock.settimeout(2.0)
try:
    answer = sock.recv(100)
except OSError:
    answer = b""
check(answer == b"", "an address outside --allow is closed without an answer")
sock.close()
stop.set()

relay, stop = start(bridge, max_clients=1)
one = connect(relay)
two = connect(relay)
check(one.greeting == relay_mod.GAME and two.greeting == relay_mod.REFUSED and "max-clients" in (two.refused or ""),
      "past --max-clients a Zenith is told why: %r" % two.refused)
one.close()
two.close()

# --- RCON ---------------------------------------------------------------------------------------------
norcon = connect(relay, kind=relay_mod.RCON)
check(norcon.greeting == relay_mod.REFUSED and "rcon-port" in (norcon.refused or ""),
      "RCON through a relay without --rcon-port is refused, saying how")
norcon.close()
stop.set()

rcon_server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
rcon_server.bind(("127.0.0.1", 0))
rcon_server.listen(1)
relay, stop = start(bridge, rcon_port=rcon_server.getsockname()[1])
r = connect(relay, kind=relay_mod.RCON)
r.raw(b"\x0a\x00\x00\x00login")
rcon_server.settimeout(2.0)
up, _ = rcon_server.accept()
up.settimeout(2.0)
seen = b""
while len(seen) < 9:
    seen += up.recv(100)
up.sendall(b"answer-bytes")
r.sock.settimeout(2.0)
back = r.buf + r.sock.recv(100)
check(r.greeting == relay_mod.RCON and seen == b"\x0a\x00\x00\x00login" and bytes(back) == b"answer-bytes",
      "RCON is piped to the server's RCON port and back, byte for byte")
up.close()
check(wait_until(lambda: r._fill(0.05) is False and r.closed), "... and closed when the server closes it")
r.close()
rcon_server.close()
stop.set()

# --- the password ------------------------------------------------------------------------------------------
SECRET = "correct-horse-battery"
relay, stop = start(bridge, password=SECRET)
none = connect(relay)
check(none.greeting == relay_mod.REFUSED and (none.refused or "").startswith(relay_mod.NEEDS_PASSWORD) and "older" in none.refused,
      "without the password a Zenith is refused, saying so (an older one shows it): %r" % none.refused)
none.close()
right = RelayClient(*relay.address, password=SECRET)
right.send(hello("right"))
got = bridge.take()
check(right.greeting == relay_mod.GAME and got and json.loads(got[0][0])["rl"] == 1, "with it the game goes through, still marked as the relay's")
bridge.send(got[0][1], b'{"t":"me","k":1}')
check(right.frame(2.0) == b'{"t":"me","k":1}', "... and back")
right.close()

seen = []


class Listening(RelayClient):
    """Keeps every byte that goes either way."""

    def _fill(self, timeout):
        before = len(self.buf)
        more = super()._fill(timeout)
        seen.append(bytes(self.buf[before:]))
        return more


spoken = []
with contextlib.ExitStack() as undo:
    class Loud(socket.socket):
        def sendall(self, data, *a):
            spoken.append(bytes(data))
            return super().sendall(data, *a)
    socket.socket = Loud
    undo.callback(setattr, socket, "socket", Loud.__mro__[1])
    first = Listening(*relay.address, password=SECRET)
    said = b"".join(spoken)
    spoken.clear()
    second = Listening(*relay.address, password=SECRET)
    said2 = b"".join(spoken)
check(first.greeting == relay_mod.GAME and second.greeting == relay_mod.GAME and len(said) == 4 + 2 * relay_mod.NONCE
      and SECRET.encode() not in said + said2 + b"".join(seen) and said[-32:] != said2[-32:],
      "the password itself never crosses the line, and its proof is another one each time")
again = socket.create_connection(relay.address, timeout=2.0)
again.sendall(said)
again.settimeout(2.0)
answer = b""
with contextlib.suppress(OSError):
    while len(answer) < 40:
        more = again.recv(100)
        if not more:
            break
        answer += more
check(answer[:4] == relay_mod.CHALLENGE and answer[36:40] == relay_mod.REFUSED, "what somebody heard and says again isn't taken")
again.close()
first.close()
second.close()
relay.wrong.clear()

for i in range(relay_mod.TRIES):
    bad = RelayClient(*relay.address, password="not-the-password-%d" % i)
    if i == 0:
        check((bad.refused or "").startswith(relay_mod.WRONG_PASSWORD), "a wrong password is refused: %r" % bad.refused)
    bad.close()
late = RelayClient(*relay.address, password=SECRET)
check("try again in a minute" in (late.refused or ""), "after %d wrong ones nothing from that address is looked at: %r" % (relay_mod.TRIES, late.refused))
late.close()
for tries in relay.wrong.values():
    tries[1] -= relay_mod.TRIES_SECONDS + 1
late = RelayClient(*relay.address, password=SECRET)
check(late.greeting == relay_mod.GAME, "... a minute later it is again")
late.close()
r = RelayClient(*relay.address, kind=relay_mod.RCON)
check((r.refused or "").startswith(relay_mod.NEEDS_PASSWORD), "RCON needs the relay's password too")
r.close()
r = RelayClient(*relay.address, kind=relay_mod.RCON, password=SECRET)
check("rcon-port" in (r.refused or ""), "... and with it stays off without --rcon-port: %r" % r.refused)
r.close()
stop.set()
relay, stop = start(bridge)
spare = RelayClient(*relay.address, password=SECRET)
check("has no password" in (spare.refused or ""), "a password at a relay that has none is said, not taken as proof")
spare.close()
stop.set()
check(relay_mod.address_key("::ffff:10.0.0.7") == "10.0.0.7" and relay_mod.address_key("2001:db8:1:1::1") == relay_mod.address_key("2001:db8:1:1:2::3")
      != relay_mod.address_key("2001:db8:1:2::1"), "an IPv6 machine's many addresses on the internet count as one")
check(all(relay_mod.address_key(one) != relay_mod.address_key(two) for one, two in (("fe80::1%4", "fe80::2%4"), ("fd00::1", "fd00::2"))),
      "... in a home network each machine counts for itself")

# (Zenith's side, relay_door.gd, is held to the same two: client/tests/net_address_test.gd.)
check([relay_mod.proof(SECRET, who, relay_mod.GAME_PASSWORD, b"\1" * 32, b"\2" * 32).hex() for who in ("zenith", "relay")]
      == ["a3b795e96a5cbb05282c541865aadc9e19d35cd069cb4b077ade09ba1b02d677",
          "93b24150c17360f818ccaad4e85e4206edf08b72e5bcb9bf35bdf23581f0f4ad"], "the proofs are the ones Zenith reckons")

# --- many connections --------------------------------------------------------------------------------------
relay, stop = start(bridge, max_clients=8)
quiet_ones = [socket.create_connection(relay.address, timeout=2.0) for i in range(600)]
wait_until(lambda: len(relay.zeniths) <= relay_mod.ADDRESS_MAX, 5.0)
check(relay.zeniths and len(relay.zeniths) <= relay_mod.ADDRESS_MAX, "600 connections from one address: %d are kept" % len(relay.zeniths))
for s in quiet_ones:
    s.close()
check(wait_until(lambda: not relay.zeniths, 5.0), "... none once they are closed")
fine = connect(relay)
check(fine.greeting == relay_mod.GAME, "... and the relay still serves")
fine.close()
before = relay_mod.ADDRESS_MAX
relay_mod.ADDRESS_MAX = 1000
quiet_ones = [socket.create_connection(relay.address, timeout=2.0) for i in range(100)]
fine = connect(relay)
check(fine.greeting == relay_mod.GAME and len(relay.zeniths) <= relay_mod.UNKNOWN_MAX + 1,
      "from many addresses: %d silent ones at most, and a Zenith still gets in" % relay_mod.UNKNOWN_MAX)
relay_mod.ADDRESS_MAX = before
for s in quiet_ones + [fine]:
    s.close()
for i in range(80):
    z = connect(relay)
    z.send(hello("new-%d" % i))
    bridge.take()
    z.close()
wait_until(lambda: not relay.zeniths, 5.0)
check(len(relay.links) <= 4 * 8 + 1, "a session a connection: %d ports to the bridge are kept" % len(relay.links))
stop.set()

# --- one connection's trouble is its own ------------------------------------------------------------------
def reset(relay, first, then, wait):
    """Says `first`, reads the challenge, proves the password, says `then` and is gone with a reset."""
    s = socket.create_connection(relay.address, timeout=3.0)
    s.settimeout(3.0)
    try:
        s.sendall(first + b"n" * 32)
        nonce = b""
        while len(nonce) < 36:
            nonce += s.recv(36 - len(nonce)) or b"?" * 36
        s.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("hh" if os.name == "nt" else "ii", 1, 0))
        s.sendall(relay_mod.proof(SECRET, "zenith", first, b"n" * 32, nonce[4:36]) + then)
        time.sleep(wait)
    except OSError:
        pass
    s.close()


deaf = socket.socket()
deaf.bind(("127.0.0.1", 0))
deaf.listen(200)
one_hello = json.dumps(hello("gone")).encode()
for what, first, then in (("RCON", relay_mod.RCON_PASSWORD, b"xxxx"), ("a game", relay_mod.GAME_PASSWORD, relay_mod.frame(one_hello))):
    relay, thread, stop = relay_check.start_relay(bridge.port, password=SECRET, rcon_port=deaf.getsockname()[1])
    until = time.monotonic() + 12.0
    tries = 0
    while tries < 400 and time.monotonic() < until and thread.is_alive():
        reset(relay, first, then, (tries % 20) * 0.00005)
        tries += 1
    # (none connected can be a moment between two still waiting to be accepted: wait for the ports too)
    wait_until(lambda: not relay.zeniths and not [k for k in list(relay.links) if k.zenith is not None], 3.0)
    check(thread.is_alive() and not relay.zeniths, "%s that is gone with a reset while it is let in, %d times: the relay goes on" % (what, tries))
    check(not [k for k in list(relay.links) if k.zenith is not None], "... and no port to the bridge is held for one that is gone")
    # The same to the point: gone in the very write that lets it in.
    real_flush = relay._flush

    def gone_in_flush(s, owner=None):
        if owner is None and s.kind is not None and s.out:
            relay._drop(s, "reset (the test)")
        else:
            real_flush(s, owner)

    relay._flush = gone_in_flush
    for kept in [k for k in list(relay.links)]:
        kept.sid = None
    relay.by_sid.clear()
    if thread.is_alive():
        reset(relay, first, then, 0.2)
    relay._flush = real_flush
    wait_until(lambda: not relay.zeniths, 2.0)
    check(thread.is_alive() and "gone" not in relay.by_sid, "... gone in the very write that lets it in: nothing is made for it")
    stop.set()
deaf.close()
bridge.take(1000, 0.5)

lines = []
catcher = logging.Handler()
catcher.emit = lambda record: lines.append(record.getMessage())
relay_mod.log.addHandler(catcher)
relay_mod.log.propagate = False
relay, thread, stop = relay_check.start_relay(bridge.port)
real_send = relay._send_bridge


def broken(link, data):
    if b"PRIVATE" in data:
        raise RuntimeError("PRIVATE")
    real_send(link, data)


relay._send_bridge = broken
steady = connect(relay)
steady.send(hello("steady"))
bridge.take()
for i in range(3):
    bad = connect(relay)
    bad.send(hello("PRIVATE-%d" % i))
    check(wait_until(lambda: bad.frame(0.05) is None and bad.closed), "an error nobody expected ends the connection it came from (%d)" % i)
    bad.close()
steady.send({"t": "focus", "x": 5})
got = bridge.take()
check(thread.is_alive() and got and json.loads(got[0][0])["t"] == "focus", "... and the others go on")
told = [line for line in lines if "RuntimeError" in line]
check(len(told) == 1 and "PRIVATE" not in told[0], "... said once, without what was sent: %s" % told)
steady.close()
stop.set()
relay_mod.log.removeHandler(catcher)
relay_mod.log.propagate = True

# A server's RCON that doesn't answer holds nobody up.
with socket.socket() as unused:
    unused.bind(("127.0.0.1", 0))
    nobody = unused.getsockname()[1]
relay, stop = start(bridge, rcon_port=nobody)
steady = connect(relay)
steady.send(hello("steady"))
port_steady = bridge.take()[0][1]
asking = socket.create_connection(relay.address, timeout=5.0)
asking.sendall(relay_mod.RCON)
time.sleep(0.1)
at = time.monotonic()
bridge.send(port_steady, b'{"t":"me","k":1}')
check(steady.frame(3.0) == b'{"t":"me","k":1}' and time.monotonic() - at < 0.5, "a server's RCON that isn't there holds nobody up (%.2f s)" % (time.monotonic() - at))
said = asking.recv(4096)
check(said[:4] == relay_mod.REFUSED and b"doesn't answer" in said, "... and is said: %r" % said)
asking.close()
steady.close()
stop.set()

# --- how it is started -------------------------------------------------------------------------------------
check(relay_mod.is_loopback("127.0.0.1") and relay_mod.is_loopback("::1") and relay_mod.is_loopback("localhost")
      and not any(relay_mod.is_loopback(h) for h in ("0.0.0.0", "::", "192.168.1.5", "server.local")), "what counts as this PC only")
made = {}


class Started(Exception):
    pass


def fake_relay(host, *args, **options):
    made.update(options, host=host)
    raise Started


def started(*args):
    made.clear()
    real, relay_mod.Relay = relay_mod.Relay, fake_relay
    with tempfile.TemporaryDirectory() as folder:
        file, relay_mod.PASSWORD_FILE = relay_mod.PASSWORD_FILE, pathlib.Path(folder) / "data" / "relay-password.txt"
        try:
            relay_mod.main(list(args))
        except Started:
            pass
        finally:
            relay_mod.Relay, relay_mod.PASSWORD_FILE = real, file
    return made.get("host"), made.get("password")


check(started() == ("127.0.0.1", ""), "started plainly it listens on this PC only")
check(started("--allow", "any") == ("127.0.0.1", ""), "... whatever --allow says")
host, made_one = started("--lan")
check(host == "0.0.0.0" and len(made_one or "") >= 16 and made_one != started("--lan")[1], "--lan: every interface, with a password of its own")
check(len(started("--host", "192.168.1.5")[1] or "") >= 16, "any other --host asks for one too")
check(started("--lan", "--no-password") == ("0.0.0.0", ""), "--no-password leaves it out")
with tempfile.TemporaryDirectory() as folder:
    short = pathlib.Path(folder) / "p.txt"
    short.write_text("abc\n")
    check(started("--lan", "--password-file", str(short)) == (None, None), "a password that is too short is no start")
    short.write_text("a-long-enough-one\nand another line\n")
    check(started("--lan", "--password-file", str(short)) == (None, None), "... nor a file of two lines")
    kept = pathlib.Path(folder) / "q.txt"
    one = relay_mod.load_password(kept)
    check(one == relay_mod.load_password(kept), "the one it made is kept")
    if os.name != "nt":
        check(kept.stat().st_mode & 0o077 == 0, "... for this user alone")
# The way it was started before says what to add.
probe = subprocess.Popen([sys.executable, str(HERE.parent / "server" / "relay.py"), "--port", "0", "--rcon-port", "1"],
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
time.sleep(1.5)
probe.terminate()
said = probe.communicate(timeout=10)[0]
check("ONLY THIS PC" in said and "server/relay.py --lan --port 0 --rcon-port 1" in said, "the old way of starting it says exactly what to add")

# --- silence and memory ---------------------------------------------------------------------------------
relay, stop = start(bridge, timeout=0.6, keep=0.6)
quiet = connect(relay)
quiet.send(hello("quiet"))
bridge.take()
check(wait_until(lambda: quiet.frame(0.05) is None and quiet.closed, 3.0), "a Zenith silent past --timeout is closed")
check(wait_until(lambda: not relay.links, 3.0), "... and its port to the bridge is let go after --keep")
quiet.close()
stop.set()

relay, stop = start(bridge, max_buffer=256 << 10)
slow = connect(relay, rcvbuf=64 << 10)
slow.send(hello("slow"))
port_slow = bridge.take()[0][1]
payload = bytes(range(256)) * 234  # 59,904 bytes
sent = 300
for i in range(sent):
    bridge.send(port_slow, i.to_bytes(4, "big") + payload)
    if i % 8 == 7:
        time.sleep(0.004)
time.sleep(0.5)
behind = next(iter(relay.zeniths)).dropped if relay.zeniths else 0
seen = []
while True:
    d = slow.frame(1.0)
    if d is None:
        break
    seen.append(d)
whole = all(len(d) == 4 + len(payload) and d[4:] == payload for d in seen)
order = [int.from_bytes(d[:4], "big") for d in seen]
check(behind > 0 and 0 < len(seen) < sent and whole and order == sorted(order),
      "a Zenith that doesn't keep up: the relay holds --max-buffer, then drops whole datagrams (%d of %d came, "
      "%d dropped, each whole, in order)" % (len(seen), sent, behind))
slow.close()
stop.set()

# --- the mux socket: one datagram from the bridge for every Zenith -------------------------------------
def mux_frames(*pieces):
    """A datagram on the mux socket: (client port, bytes) pieces as [port u16 LE][length u32 LE][bytes]."""
    return b"".join(struct.pack("<HI", port, len(data)) + data for port, data in pieces)


relay, stop = start(bridge)
check(relay.mux_sock is not None and relay.mux_port, "the relay opens a mux socket by default (127.0.0.1:%d)" % relay.mux_port)
ma, mb = connect(relay), connect(relay)
ma.send(hello("mux-a"))
mb.send(hello("mux-b"))
got = bridge.take(2)
pa = next(p for d, p in got if json.loads(d)["sid"] == "mux-a")
pb = next(p for d, p in got if json.loads(d)["sid"] == "mux-b")
bridge.take(1, 0.3)
check({m for m in bridge.mux_said if m[0] in (pa, pb)} == {(pa, relay.mux_port), (pb, relay.mux_port)},
      "each link tells the bridge the mux port from its own port, once its hello is through: %s" % bridge.mux_said)
bridge.mux_said.clear()
bridge.take(1, 2.0)
check({m for m in bridge.mux_said if m[0] in (pa, pb)} == {(pa, relay.mux_port), (pb, relay.mux_port)},
      "... and again every second (the bridge forgets it otherwise)")
# Several frames for several players in one datagram: each gets its own, in order, none lost or doubled.
a_msgs = [b'{"t":"me","k":%d}' % i for i in range(1, 6)]
b_msgs = [b'{"t":"sky","k":%d,"pad":"%s"}' % (i, b"y" * (i * 700)) for i in range(1, 6)]
pieces = []
for i in range(5):
    pieces += [(pa, a_msgs[i]), (pb, b_msgs[i])]
bridge.send(relay.mux_port, mux_frames(*pieces[:6]))  # cut between players' frames
bridge.send(relay.mux_port, mux_frames(*pieces[6:]))
got_a = [ma.frame(2.0) for _ in range(5)]
got_b = [mb.frame(2.0) for _ in range(5)]
check(got_a == a_msgs and got_b == b_msgs and ma.frame(0.3) is None and mb.frame(0.3) is None,
      "a mux datagram of frames for two Zeniths is cut right: each gets exactly its own, in order, none doubled")
check(relay.mux_frames == 10 and relay.mux_unknown == 0 and relay.mux_bad == 0, "... counted: %d frames" % relay.mux_frames)
# A frame for a port the relay doesn't know is dropped and counted; the frames round it are not.
bridge.send(relay.mux_port, mux_frames((pa, b'{"t":"me","k":10}'), (7, b"nobody"), (pb, b'{"t":"me","k":11}')))
check(ma.frame(2.0) == b'{"t":"me","k":10}' and mb.frame(2.0) == b'{"t":"me","k":11}' and relay.mux_unknown == 1,
      "a frame for an unknown port is dropped and counted, its neighbours come through")
# A datagram cut short: what was whole comes, the rest is dropped and counted.
whole = mux_frames((pa, b'{"t":"me","k":12}'), (pb, b'{"t":"me","k":13}'))
bridge.send(relay.mux_port, whole[:-3])
check(ma.frame(2.0) == b'{"t":"me","k":12}' and mb.frame(0.3) is None and relay.mux_bad == 1,
      "a mux datagram cut short: the whole frames come, the broken one is dropped and counted")
bridge.send(relay.mux_port, b"\x01\x02")
bridge.send(pb, b'{"t":"me","k":14}')
check(mb.frame(2.0) == b'{"t":"me","k":14}' and relay.mux_bad == 2,
      "a stub shorter than a header is dropped, and the link's own socket is still read (the bridge's fallback)")
# A 60,000-byte datagram through the mux, and a Zenith that is gone.
big = (b"z" * 59990)
bridge.send(relay.mux_port, mux_frames((pa, big)))
check(ma.frame(2.0) == big, "a 59,990-byte frame (a full mux datagram) comes whole")
mb.close()
check(wait_until(lambda: relay.by_sid["mux-b"].zenith is None), "a Zenith goes ...")
before = relay.mux_unknown
bridge.send(relay.mux_port, mux_frames((pb, b"for nobody"), (pa, b'{"t":"me","k":15}')))
check(ma.frame(2.0) == b'{"t":"me","k":15}' and relay.mux_unknown == before and relay.by_sid["mux-b"].unsent >= 1,
      "... a frame for its kept port is dropped like a datagram on the link's own socket (not 'unknown')")
ma.close()
stop.set()

relay, stop = start(bridge, mux=False)
check(relay.mux_sock is None and relay.mux_port == 0, "--no-mux: no mux socket")
na = connect(relay)
na.send(hello("no-mux"))
got = bridge.take(1)
bridge.mux_said.clear()
bridge.take(1, 2.3)
check(len(got) == 1 and not bridge.mux_said, "... and no `mux` command to the bridge, ever")
bridge.send(got[0][1], b'{"t":"me","k":1}')
check(na.frame(2.0) == b'{"t":"me","k":1}', "... datagrams come on the link's own socket, as before")
na.close()
stop.set()
bridge.sock.close()

# --- the mock behind the relay, losing packets ----------------------------------------------------------
if "--quick" not in sys.argv:
    probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    probe.bind(("127.0.0.1", 0))
    mock_port = probe.getsockname()[1]
    probe.close()
    # Its output to a file, not a pipe nobody reads while it runs (a full pipe would stop it).
    mock_log = tempfile.TemporaryFile()
    mock = subprocess.Popen([sys.executable, str(HERE / "mock_server.py"), "--host", "127.0.0.1", "--port", str(mock_port),
                             "--drop", "0.05"], stdout=mock_log, stderr=subprocess.STDOUT)
    try:
        time.sleep(1.0)
        relay, stop = start(type("B", (), {"port": mock_port})())
        lines = []
        problems = relay_check.check(relay.address[0], relay.address[1], seconds=40.0, reconnect=True, relay=relay,
                                     say=lambda s: lines.append(s))
        for line in lines:
            print("      " + line)
        check(not problems, "the mock behind the relay losing 5%% of its packets: the world comes through, the same "
              "session comes back on its port, a new one is welcomed%s" % ("" if not problems else ": " + "; ".join(problems)))
        stop.set()
    finally:
        mock.terminate()
        try:
            mock.wait(5)
        except subprocess.TimeoutExpired:
            mock.kill()
        mock_log.seek(0)
        out = mock_log.read().decode("utf-8", "replace").strip()
        mock_log.close()
        if failures and out:
            print("      the mock's last output:\n" + out[-2000:])

    # The mock answering through the mux socket (--mux), two Zeniths: each gets its own world, no gap, no doubling.
    for label, mock_args, relay_args in (("mux", ["--mux"], {}), ("--no-mux relay", ["--mux"], {"mux": False}),
                                         ("mock without --mux", [], {})):
        probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        probe.bind(("127.0.0.1", 0))
        mock_port = probe.getsockname()[1]
        probe.close()
        mock_log = tempfile.TemporaryFile()
        mock = subprocess.Popen([sys.executable, str(HERE / "mock_server.py"), "--host", "127.0.0.1", "--port",
                                 str(mock_port)] + mock_args, stdout=mock_log, stderr=subprocess.STDOUT)
        sessions, links = [], []
        try:
            time.sleep(1.0)
            relay, stop = start(type("B", (), {"port": mock_port})(), **relay_args)
            results = {}

            def play(i):
                link = RelayClient(relay.address[0], relay.address[1])
                links.append(link)
                s = relay_check.Session(link, "mux-check-%d-%d" % (i, int(time.time() * 1000)))
                sessions.append(s)
                s.hello()
                results[i] = s.run(30.0, lambda x: x.complete())

            threads = [threading.Thread(target=play, args=(i,), daemon=True) for i in range(2)]
            for th in threads:
                th.start()
            for th in threads:
                th.join(45.0)
            # (a little longer, so the stream carries on after the world is whole)
            time.sleep(1.0)
            datagrams = sum(s.datagrams for s in sessions)
            problems = [p for s in sessions for p in s.problems]
            gaps = sum(s.gaps for s in sessions)
            via_mux = relay.mux_frames
            ok = len(results) == 2 and all(results.values()) and not problems and gaps == 0
            check(ok, "the mock behind the relay (%s), two Zeniths: both get the whole world, no gap, no protocol "
                  "problem (%s)" % (label, "; ".join(s.summary() for s in sessions)))
            if label == "mux":
                check(via_mux > 0 and relay.mux_unknown == 0 and relay.mux_bad == 0 and relay.own_frames <= 4,
                      "... and their datagrams came through the mux socket (%d frames, %d on the links' own sockets "
                      "before the first `mux`; none unknown or broken)" % (via_mux, relay.own_frames))
            else:
                check(via_mux == 0 and relay.own_frames > 0, "... none through a mux socket (%d)" % via_mux)
            stop.set()
        finally:
            for link in links:
                link.close()
            mock.terminate()
            try:
                mock.wait(5)
            except subprocess.TimeoutExpired:
                mock.kill()
            mock_log.seek(0)
            out = mock_log.read().decode("utf-8", "replace").strip()
            mock_log.close()
            if failures and out:
                print("      the mock's last output:\n" + out[-2000:])

print("\n%d failure(s)" % len(failures) if failures else "\nall relay checks passed")
sys.exit(1 if failures else 0)
