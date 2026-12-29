# Bridge protocol (v1)

How `factorio-3d-bridge`, `client/` (`wire_decode.gd` / `WireDecodeNative`), `tools/mock_server.py`, and `tools/protocol.py` communicate. Changes must keep all five in sync.

> **Quick Nav:** [Transport & Binary Frames](#transport) · [TCP Relay](#over-the-network-the-relay) · [Conventions & Reliability](#conventions) · [Client → mod](#client--mod) · [Mod → client](#mod--client) · [Subsystem Messages](#combat)

## Transport

- **Local UDP (`127.0.0.1`):** Bridge binds `--enable-lua-udp <port>` (default **34200**); client binds **34201** (`34202–34208` for multi-client) and sends single JSON commands.
- **Batching & counters:** With `b: 1` in `hello`, the bridge packs multiple `\n`-separated messages per datagram (up to `60,000` bytes; Factorio caps datagrams at `65,507` bytes and each `send_udp` costs ~1 ms regardless of size). A single message over the cap is not sent: the bridge logs `datagram of N bytes is over UDP's 65507-byte limit, not sent: <type>` once per type a load (eprops-split); big messages go in `part`/`parts`. With `dq: 1`, every datagram ends with `{"t":"dg","n":N,"k":tick,"b":bytes}` (or binary Kind `1`) so dropped packets are distinguished from silent ticks (`tools/udp_loss_check.py`).
- **Network play:** Uses TCP relay `server/relay.py` beside the server; see [Over the network](#over-the-network-the-relay).

### Versions

`v` (in `hello` and `welcome`) is 1 and has not changed: a new message or field is added under it, and the side that lacks it passes it over. So a client and a bridge of two releases still connect, and what only one of them knows does nothing: a command an older bridge has no handler for is dropped without an answer, and a field it has no code for is not read. What a client must not send or show to an older bridge is announced in `welcome` (`sq`, `psi`, `ct`, `ra`) and what the bridge must not send to an older client is asked for in `hello` (below). The two are released together: where `welcome`'s `mod` and the client's own version are both `x.y.z` and differ, the client says once which of the two to update (`--version-note=off`: not said). The bridge tells a client whose hello has `sxp` but no `clp` (0.3.3) once per player that it is older: the player's chat (`f3d-launch.old-client`) and, after the handshake, a `msg` (`/f3d-perf old_client_note off`: neither).

### Binary frames

Clients sending `bin: N` in `hello` (with `f3d-binary-messages` enabled; `--binary-messages=off` disables) receive `bin: M` (`min(N, 12)`) in `welcome` and little-endian framed datagrams starting with `0xF3` instead of JSON lines. Lower-versioned clients still receive unsupported newer kinds as JSON inside Kind `0` frames. Binary `string.pack` takes ~40 ns per number vs ~290–670 ns as JSON text.

```mermaid
flowchart LR
    HDR["Datagram Header<br/>0xF3 (u8) | wire_ver (u8, 1..12)"] --> FRM["Frame Envelope<br/>kind (u8) | flags (u8, bit0=R) | length (u32)"]
    FRM --> K0["kind 0: JSON line<br/>plain text t/k/r message"]
    FRM --> K1["kind 1: Datagram seq (dg)<br/>n, k, b (u32)"]
    FRM --> K16["kinds 16-25: Packed binary<br/>k (u32) + [r (u32)] + scalars + typed blocks<br/>(block: width u8 4/8 | count u32 | signed ints)"]
```

Every binary frame checks bounds (bad frames drop the remainder of the datagram and increment `Bridge.stats["bad_frames"]`). Binary messages are never delta-coded (`z`); numeric lists overflowed beyond 32-bit switch blocks cleanly to `width = 8`, or fall back to Kind `0` JSON if `string.pack` rejects floats.

| Kind | Msg | Wire Ver | Reliable | Payload layout (little-endian after `k`, optional `r`) |
|---:|---|---:| :---: |---|
| `0` | any JSON | `1+` | varies | UTF-8 JSON message text (fallback for non-binary or float-containing messages). |
| `1` | `dg` | `1+` | — | Last frame in datagram: `n`, `k`, `b` (`u32`, pre-frame byte count). |
| `16` | `mv` | `1+` | — | `part, parts, p` (`0` = absent) + movers block (`5` ints: `unit, proto, x, y, orientation*1000` or `-1`). |
| `17` | `bs` | `2+` | — | `part, parts, p, w, fx, fy (i32), fr, ld` + blocks `lm` (14/lane), `sl`, `ew` (5), `sh` (3), `pc` (6), `pu` (4), `dl` (2), `of` (2: unit number, 0 or 1); lane keys split `(unit, line)`; then `qu` as a block of its uids and its names as one comma-joined UTF-8 text (`u32` byte length first). Wire `v5+` appends `sx` crossing hints (`7` ints/record). Wire `v6+`: a part with lane groups has the `sx` block (count `0` when no hints) then `lg` (`[gid, flags, n, key x n]`, keys whole). Wire `v7+`: a part with the sources' schedule has the `sx` and `lg` blocks (counts `0` when none) then `ss` (11/record), `sv` (12) and `sb` (2), each maybe empty. Wire `v8+`: a part with lane groups' summaries has the `sx` to `sb` blocks (counts `0` when none) then `gs` (6/record); one with whole group reads has the `sx` to `gs` blocks (counts `0` when none) then `gr` (`[gid, tick, lanes, seq, key, n, (uid, item, pos, stack) x n]` a lane, keys whole). Wire `v9+`: a part with item spoilage ticks appends the `sx` to `gr` blocks (counts `0` when none) then `sp` (`[uid, spoil_tick, ...]`). Wire `v10+`: a part with piece fingerprints appends the `sx` to `sp` blocks (counts `0` when none) then `pf` (`[unit, line, tick, total, mid_pos, hash, ...]`, `6` ints/record with lane key split `(unit, line)`, joined on decode to stride-5 `[key, tick, total, mid_pos, hash]`); a part with compressed homogeneous runs (`hello` `gh=1`) appends an optional trailing `gh` block after `pf` (`[gid, tick, state*8+stack, kind, total_n, front_uid, front_pos, back_pos]`, `8` ints/record; omitted when empty or `gh` unset). |
| `18` | `bfar` | `2+` | — | `cx, cy` (`i32`) + blocks `l`, `c`, `h` (`count=0` when empty). |
| `19` | `chunk` | `3+` | R | Snapshot tiles only (`none`/`same` stay Kind `0`): `cx, cy` (`i32`), `parts, rs, rv, n` + tile-run block. |
| `20` | `ents` | `3+` | R | `cx, cy` (`i32`), `part, parts` + entity records block (`5` ints: `unit, proto, x, y, dir`) + `xi` indices + `u32` byte len & JSON array text `xt` for extras (`xe`). |
| `21` | `st` | `3+` | R | Blocks `l`, `lc`, `ao` (`count=0` when empty). |
| `22` | `ih` | `3+` | — | `part, parts, p` + hands block (`4` ints: `unit, hx, hy, item`). |
| `23` | `rb` | `4+` | optional | `part, parts, p, sm, snap` + `u` robots block (`RB_STRIDE = 11` ints) + `g` gone units (`count=0` when empty). |
| `24` | `pb` | `11+` | — | No blocks: `e, on, part, parts` (`u8`), counts of items, lanes and gone lanes (`u32` each): 20 bytes with `k`. Items `n`: `uid u32, item u16, stack u8`. Gone lanes `d`: key `u48`. Lanes `l`: key `u48`, count `u8`, then `uid u32, place u16` an item. The rest of the frame: `qu` as JSON text (nothing without). |
| `25` | `mst` | `12+` | R | No blocks: count `u32`, then `unit u32, status u8, second byte u8` a machine: 18 bytes of frame and 6 a machine. The frame ends after them. A value past 16 bits (a beacon's tiers) doesn't fit: that message is JSON text. |

Both `tools/protocol.py` (`decode_frames`, `encode_message`, `split_datagram`) and `client/scripts/net/wire_decode.gd` (plus C++ `WireDecodeNative`) decode binary frames transparently (`WireDecode.plain()` reconstructs JSON equivalents for debug/captures).

### Over the network (the relay)

Factorio's Lua UDP reaches only 127.0.0.1, so for a server on another PC the relay runs beside it
(docs/RUNNING.md, "Server on another PC"). Toward the bridge it is an ordinary local client per Zenith
(a UDP socket of its own on 127.0.0.1, so a port of its own); toward Zenith it speaks TCP (34200 by
default, the same number as the bridge's UDP port). Nothing in a datagram changes; the bridge doesn't
know.

- Zenith opens a TCP connection and says what it wants in 4 ASCII bytes: `ZRL1` for the game stream,
  `ZRC1` for the server's RCON. The relay answers the same 4 bytes once it has taken the connection,
  or `ZRL!` followed by one frame (below) whose text says why not (too many Zeniths, no RCON), and
  closes.
- A relay with a password (`--lan`) refuses those two with a text that begins `needs a password`; Zenith then
  asks the player and says `ZRL2` or `ZRC2` and 32 random bytes N. The relay answers `ZRL?` and 32 of its own,
  M. Zenith sends HMAC-SHA256(password, `zenith relay zenith ` + what it said + N + M), 32 bytes, and only
  then anything else. If it is right the relay answers `ZRL1` or `ZRC1` and the same with `zenith relay relay `
  in front, by which Zenith knows the relay; if not, `ZRL!` with a text that begins `didn't take the password`.
  Both compare in constant time. This keeps the password from whoever listens. It encrypts nothing.
  A relay without a password refuses `ZRL2` with a text that begins `has no password`; Zenith then asks the
  player before it says `ZRL1`. If the connection closes without a word, Zenith says so too.
- An address outside its `--allow` list, or a connection that says anything else, is closed
  without an answer.
- After `ZRL1`, both ways, each datagram is a **frame**: its length as 4 bytes, big-endian, then the
  datagram's bytes as they were (a bridge datagram of up to 65,507 bytes, a batch of `b` messages; one
  command from Zenith). A frame over 1 MB ends the connection. A zero-length frame is nothing.
- After `ZRC1` the connection is piped byte for byte to the server's RCON port on 127.0.0.1 (the
  Source RCON protocol as Factorio speaks it, password and all).
- The relay picks the UDP socket for a connection by the session id (`sid`) of its first `hello`
  (frames before it wait up to 3 s): a connection from the same machine with the session of one that
  dropped gets that one's port again, kept for `--keep` seconds after it went, so the bridge sees the
  same client go on. A second connection with a live connection's session takes its place and the
  older one is closed. Zenith sends its last hello first on every new connection.
- Ordered and complete: TCP brings what was sent. Datagrams the bridge sends while no connection holds
  their port, or while a Zenith is more than `--max-buffer` (8 MB) behind, are dropped whole, and the
  sequencing above asks for what was lost, as over UDP. A connection silent for `--timeout` (30 s;
  Zenith says hello every second) is closed.

#### The relay's mux socket

A datagram costs the game about 1.5 ms to send whatever its size, so with four players through the relay the bridge
spent four sends a tick. The relay therefore opens **one extra UDP socket** on 127.0.0.1 (any free port; `--no-mux`
leaves it out) and each link tells the bridge about it with `{"t":"mux","p":<port>}`, sent from the link's own UDP
socket right after the first datagram it forwards (the hello) and again every second (the bridge forgets it after
300 ticks without one, and when the client leaves or a save loads).

For a client with a fresh `mux` (and `/f3d-perf relay_mux` on, the default) the bridge puts the datagram it would
send to that client into one buffer for the mux port and sends the buffer once a tick. A buffer is a sequence of
frames, no gaps and no header of its own, at most 60,000 bytes:

    [client port u16 LE][length u32 LE][length bytes: the datagram, as it would have gone to that port]

The relay queues each piece to the Zenith whose link's UDP port is the client port, as it does a datagram read from
that link; a piece for a port it does not know, or a buffer cut short, is dropped (counted). A datagram that with its
6 header bytes would pass 60,000 bytes goes on the client's own port as before, and the relay keeps reading every
link's own socket too. Either side alone behaves as before: an older bridge ignores `mux` (unknown commands are
dropped) and an older relay never sends it. A client on the server's own PC without the relay is not affected.

## Conventions

- **Positions** are integers in 1/256 tile, the engine's own resolution: `x = round(tiles * 256)`.
  Factorio `x` is east and `y` is south. In Godot that is `(x, height, y)`.
- **Directions** are Factorio's 16-way `defines.direction`: north 0, east 4, south 8, west 12.
- **Orientation** (vehicles, trains) is sent as thousandths of a turn, clockwise from north.
- **Entity identity:** `unit_number` when the entity has one. Otherwise (trees, rocks, ore) it is
  the prototype id plus the exact fixed-point position.
- Every server message has `t` (type) and `k` (game tick when sent).
- **What the mod accepts** from a command: positions the tick goes on using (`focus`, `shoot`,
  `view`) are clamped to the map (a million tiles from the centre), chunks off the map are left out
  of `sub` and `resync`, a `walk` `d` of 16 or more stops. Areas (`decon`, `upgrade`, `copy`) may be
  at most 2048 tiles a side; a bigger one is refused with a `msg`. `bp_set` parts are 8192
  characters at most.

## Reliability

World data must not be lost even when UDP drops packets:

```mermaid
flowchart LR
    OUT["Mod Outbox<br/>reliable msg gets seq r<br/>saved in 256-frame ring"] -->|"UDP / LAN TCP (ZRL1)"| CLI["Client Receiver<br/>checks r continuity"]
    CLI -->|"r jumps ahead &lt; 256 frames"| NACK["Client sends nack (missing r)<br/>Mod retransmits exact frame"]
    CLI -->|"~250 ms NACK timeout /<br/>cold chunk / r rewind"| RSYNC["Fallback: resync<br/>full=0 (chunks c) or full=1"]
    NACK -.-> OUT
```

- **Reliable** messages carry monotonic `r` (`1, 2, 3…` per `welcome`), capped by `f3d-bytes-per-tick` (128 KB/tick by default) and retained in a `256`-frame retransmit ring keyed by `r` (`/f3d-perf nack_ring`).
- **Low-latency NACK:** On gaps after prototypes finish, the client sends `nack` naming `1–64` missing `r` numbers; the mod immediately resends any matching frame in the ring with its original `r` (pure send-only recovery; deterministic chunk `c` requeue only runs when `nack_ring` is off).
- **Resync fallback:** If a `nack` times out (~250 ms), `--nack=off`, prototypes are incomplete, or a subscribed chunk stays empty 8 s while quiet 2 s, the client requests `resync` (`full: 0` with `c`, or `full: 1` if incomplete or `r` went backward after save reload).
- **Immediate** messages (all types not marked `R` in `## Mod → client`, such as `me`, `mv`, `bs`, `bi`, `ih`, `rb`, `msg`, `gui`) have no `r` and are superseded by the next update (`tools/protocol.py` enforces `RELIABLE` vs `IMMEDIATE` against `## Mod → client`).
- Background self-heal: the mod periodically re-sends one subscribed chunk every 5 seconds to clear any missed delta.

## Session

1. The client sends `hello` every second. A new `sid` (client restart) starts a fresh session.
2. The mod answers with `welcome`, then, a stage a tick or more under the work budget (see "Work
   budget"): the dictionaries `protos`, `tprotos`, `iprotos`, `fprotos` (and `dprotos` for a
   client whose hello says `dc`); `ready` and `eprops`; `iuse`; `phist`; `names`; `mshort`; the character's state (`inv`,
   `recipes`, `slots`, `qb`, `quals`, `ccol`, `surfs`, `planet`, `eq`, `cinfo`...); then the recipe
   details and technologies (`rdet`, `techs`, a part at a time).
3. The client sends `sub` (the square of chunks around its camera) and `focus`.
4. The mod streams chunk snapshots, deltas and live state.
5. With no `hello` for 10 seconds, the mod drops the client and stops sending.
6. When the controlled character is replaced (it died and a new one took its place), the mod
   starts over from 2 with a new `welcome` naming it.
7. When the character moves to another surface (onto a space platform and back, or wherever the
   single-player player went), the mod sends `surface` and drops all chunk subscriptions. The
   client drops its world (prototypes, inventory, quickbar and research stay) and subscribes
   again. Everything reliable about the old surface came before `surface`; see "Space platforms".
8. A welcome with `ext` carries the add-ons' messages to their Factorio mods (`ext` both ways, best-effort,
   outside the reliable sequence); a client sends no `ext` to a bridge whose welcome lacks it. See
   "Messages for add-ons and their mods".

### Work budget

A big request must never make one slow server tick, so the mod works through everything that can
be big in slices, a few a tick, paid for from a per-tick budget counted in work units (a mod can't
read a clock: it would differ between peers). One unit is about one entity read and turned into
a chart's pixels (15-30 us on the laptop the owner's save was measured on; a chunk snapshot's
record is two units); 16 tiles read are one unit. The default is 300 units a tick; `budget` changes it (clamped to 50-20000). What is sliced:

- chunk snapshots: how many entities, the tiles, the entities in 1-8 strips of rows, the
  decoratives; `chunk`, `ents` and `dec` go out together when the last slice is read, and a chunk
  something was built in meanwhile is read again;
- charts for `map` the same way, the `chart` sent after its last strip;
- the handshake after `welcome`: a stage a tick or more (dictionaries, `ready` and `eprops`,
  `iuse`, the character's initial state; meanwhile nothing else is sent), and the technologies
  (`techs`) a part at a time;
- one-off answers (`pedia_index`, `sig_index`, `pedia`, `lnets`, `lnet`, `stats`, `bonuses`, `perms`,
  `trains_list`, `hinfo`) are queued and answered in order under the budget, so they can come a
  tick or more after the ask;
- the radars the map and the 3D remote view need (`mtr`, `cov`) and the cargo landing pads
  (`lpad`) are found by a scan of the surface in squares, kept current by build and removal events,
  instead of a search of the whole surface;
- the roboports for `mrp` are read from the force's logistic networks' cells, a slice of cells at a
  time;
- the graphics list's parts (`gfx`) a few a tick.

A job's last slice may run past what is left of the tick's budget; `wb` counts those ticks.

### Several clients

On a server (headless or hosted) up to 8 clients can play at once, each from its own UDP port
(the client binds 34201, or the next free port up to 34208 when another client on the machine has
it). The first client is served as always. A `hello` from another port starts another session
with its own state (chunk subscriptions, focus, reliable numbering, screens, quickbar...) and its
own character; every message above goes to the client it concerns, and each sees the others'
characters as movers. A client that says `bye` or times out is dropped; its character waits for
the same `cid` (the client's lasting id, see `hello` `cid`) to come back, or for one that says none for
the same `sid`. At most 16 characters wait without a `cid`: past that a new client takes over the one
that has waited longest (with one: 64, counted apart). In single-player the game plays one character, so a hello from a
new port takes over the session, as before.

## Client → mod

`build`, `tile`, `tile_mine`, `rails` and `drop` carry `dk`?: the game's tick at which the client drew the character as the
player clicked (`k` of the `me`s it drew between). The bridge measures the reach from where the game had the character at
that tick, at most 60 ticks back, or from where it is now, with nothing added; without `dk`, from any of its places in the
last 6 ticks. Old bridges ignore it.

| `t` | Fields | Meaning |
|---|---|---|
| `hello` | every field: "The fields of `hello`", below this table | Keep-alive and handshake, about once a second by the clock (the client's I/O thread repeats the last one while a frame takes seconds); the mod drops a client after 10 s without one. With `w: 0` the mod re-sends the welcome (at most every 2 s) |
| `bye` | | Client is closing |
| `sub` | `o`: `[cx, cy]`, `r`, `w`: `[[cy, x, count, x, count, ...], ...]`, `h`?; or `c`: `[[cx, cy], ...]`, `h`? | The full set of chunks to stream. What the client sends is its square: `o` the middle chunk (the focus's), `r` how far it reaches (0-50 chunks, the view distance; more is clamped), and per row of chunks with any wanted, `w`: the row's chunk y, then runs of wanted chunks in it as the first chunk x and how many. Rows and runs outside the square are left out, overlapping runs merge. The bridge sends them nearest `o` first: by squared distance, then row by row (north first), then west to east, as the client's `ring_order`; between two squares it touches only the chunks that came or went. A full 101x101 square is about 1.5 KB. Or `c`, a list nearest first, at most 10,201 chunks (the bridge drops the rest), for tools and tests (about 12 bytes a chunk, so a long one won't fit a datagram). `h`, optional: `[[si, cx, cy, rv, n], ...]`, chunks among them the client kept from before (surface index, the `rv` and `n` their `chunk` carried): each still unchanged is answered with `chunk` `same` instead of a snapshot. `f`, optional (with `o`): `[fx, fy]`, the client's view direction (where its camera looks and its character goes), each -256..256, about 256 long; the bridge then queues a chunk behind it as if further away (squared distance plus 3 × (`dx·fx + dy·fy` / 256)² where that is negative: straight behind, twice as far), as the client's own order. A new `f` orders the queue again |
| `focus` | `x`, `y` (fixed), `r` (tiles), `vr`? (tiles), `rv`?, `ir`?, `pa`? | Centre and radius for movers and machine states. `pa`, optional (Q28): `[x, y, r]`, a second small view the client draws (the locomotive window's camera on a train away from the character): its middle (fixed) and half side (tiles, clamped 8-64); the movers in that square are sent in `mv` with the focus's (`/f3d-perf pip_movers`, on; units with a unit number only; searched again every 10 ticks), nothing else (no machine states, belt items or hands there); absent or malformed: none, as before. The client asks for that square's chunks in its own `sub`: rows outside its view square, with `r` raised to reach them (still at most the welcome's `sq`). Optional `vr` (tiles, clamped 12–96) gives the camera's ground half-radius for tight on-screen belt/splitter priority. `ir`, optional: the live inserter radius the client's view wants (whole tiles, 0-128; anything else is ignored): inserter hands (`ih`, `ie`) are sent within `f3d-detail-radius` raised to `ir`, never past `r`; `ir` 0 is `f3d-detail-radius` alone, and without `ir` the bridge raises it to 64 (clients before it). `rv` = 1 while the 3D remote view is on: then moving things (`mv`, `bi`, `ih`, `en`, `ts`, `tf`, `pj`, `gf`) are sent only where a working radar or the character sees (the chunks `cov` lists) or a roboport's construction area reaches (a chunk whose centre lies in one; the client has them from `mrp`), as Factorio's remote view shows them, and the mod sends `cov` |
| `resync` | `full`: 0 or 1, optional `c`: `[[cx, cy], ...]` | `full: 1` restarts the session. `full: 0` resends the listed subscribed chunks (the client names at most 1,000), or all of them without `c`. Rate-limited to once every 2 s, except `full: 0` with `c` |
| `nack` | `r`: `[int, ...]` (1–64 positive sequence numbers), optional `c`: `[[cx, cy], ...]` | Requests retransmission of dropped reliable frames still in the mod's 256-frame retransmit ring (resending matches with their original `r`, send-only); when `nack_ring` is off it requeues `c`, otherwise the client falls back to `resync` after 250 ms |
| `walk` | `d`: direction, or -1 to stop; `a`? (0–999): walk at this angle, thousandths of a turn clockwise from north | Repeat every ~150 ms while held; it expires after 0.5 s. With `a` the mod steps each tick in whichever of the two 8-way directions either side of the angle brings the path back to the line (Factorio's character walks only 8 ways), so the path zig-zags a few hundredths of a tile about it; `d` (the nearest 8-way direction) is for mods without `a` |
| `mine` | `u`, `p`, `x`, `y` (the target's identity), or `gi` (1) and `x`, `y` (an item lying on the ground, where `gi` has it), or `n` (1: nothing under the cursor); `ox`, `oy`? (where the cursor is from the character as the client draws it, 1/256 tiles) | Repeat while held; mining continues as long as it is repeated, and while it does the character stands: a `walk` held meanwhile goes on once mining stops (J10, as Factorio's). The client sends a new target at once and repeats every 0.15 s. With `ox`, `oy` (J26) the bridge follows that point from the character each tick as Factorio's selection follows the cursor (the view goes with the character): what is under it is mined, a new target from nothing, none keeping the progress without mining (the walk then goes on), the same one again on from where it was; so walking with the button held along a line of belts mines each in turn. A target the client names that is gone, or `n`, keeps what the point has; one it names elsewhere than the point while the point is on the one being mined is taken as the client's view being behind. Vehicles, ghosts and items on the ground are only mined as named. Without `ox`, `oy` a target not found stops mining, as before. A ghost (entity or tile ghost) is removed at once, with no mining time, as Factorio does; the client hides it as it sends. With `gi` the item lying nearest the point (within 0.25 tiles) is picked up at once, in reach (J18: Factorio mines it in a tick or two); the client hides it as it sends and the next `gi` shows it again if it stayed |
| `mine_stop` | | |
| `repair` | `u`, `p`, `x`, `y` (the target's identity), `item` (the repair tool held), `q`? (its quality, not normal), `hs`? (the held stack's main inventory slot); or nothing (stop) | K13: the left button held with a repair tool in the hand on a building, as Factorio repairs: the client sends it for the entity under the mouse at once, again every 0.15 s while it stays on it and at once on another, and one without a target as the button lets go or the mouse leaves. A command lasts 30 ticks. The bridge (repair.lua) mends an entity of the character's force (or a friend's) within reach, not `not-repairable` or a character, while it is damaged: each tick it uses one unit of the tool's durability (from the `hs` slot when that holds the tool, else the first of it at that quality in the main inventory; the next pack takes over when one runs out) and adds the tool's `speed` health for it times the target prototype's `repair_speed_modifier` (a normal repair pack: 2 health a tick, stone walls 4; its 300 durability last 5 s), stopping at full health. Out of reach it says "Out of reach". The entity joins `hp`'s damaged list, so its bar rises; `me` has `rp` while it works, and the slot shows the pack wearing (`slots`). Factorio's own LuaControl.repair_state needs a player's cursor: not used |
| `pickup` | | Like holding F: repeat while held; picks up the items on the ground and on belts (their visible lanes, not an underground's tunnel) within the character's `item_pickup_distance` (from the character's middle to the item's), every one in range a tick, nearest first, at most 16 a tick, as Factorio's "Pick up items" does (issue #18); what it took is said at once (`pku`). `/f3d-perf belt_pickup off`: the ground only, two a tick, nothing said but the next `gi`, as before |
| `pickup_stop` | | F let go: the pickup ends at once (the client sends it on release; without it a pickup runs on 30 ticks after the last `pickup`, as clients before it rely on). `/f3d-perf pickup_stop off` ignores it. Old mods ignore it |
| `build` | `item`, `x`, `y` (fixed cursor position), `d`, optional `q` (quality), `ghost` (1), `m` (1), `sf` (1), `bm` (0/1/2), `st` (stroke id), `hs` (the main inventory slot the client's hand holds the item from) | Place one item's entity, snapped to the grid like the game does (rails to their two-tile grid). With `hs`, the stack in that slot pays while it is the item in the quality built, as Factorio builds out of the cursor's stack, and without `q` its quality is the one built (L7); a slot holding something else, or used up, is passed over and any stack of the item pays, as without it. Over the same entity it turns it; over one it can fast-replace (a faster belt) it replaces it and gives the old one back (recorded for undo, grouped by `st`, Q10). Rolling stock goes onto the nearest rail; over a locomotive or wagon of its fast-replace group (another quality, or another prototype of the group) it replaces that one where it stands, its train and contents kept, the old one to the character (B7, 2.1.7; `/f3d-perf stock_replace`; the client sends the stock's position). One that is a train by itself keeps its schedule, group, interrupts and mode too (the game drops them there). A carriage, car, tank or spidertron on a ghost of itself fills in the ghost under (`x`, `y`), the nearest one, where that stands, off the grid too, with what the blueprint gave it (a train's schedule and group; a vehicle's trunk filters, requests, wished equipment, name and colour), in the quality of the item; what the item itself holds (equipment, a name, requests) stays in it. Where it can't be filled in, the build is refused and the ghost stays. Built in quality `q` if the character has it, else normal, else whatever quality it has. `ghost: 1` places an entity ghost instead (Shift+click, or a pipette with none left): no item and no reach needed; with `bm: 1` (Shift+click, forced, Q5) colliding trees, rocks, plants and — when `cliff_deconstruction_enabled` — cliffs are marked for deconstruction; with `bm: 2` or `sf: 1` (Ctrl+Shift+click, super-forced) colliding buildings are marked for deconstruction too and the ghost goes there anyway. `m: 1` builds it flipped (`create_entity{mirror}`). An underground belt or pipe-to-ground that completes a pair mines the plain run of belts (pipes) between its ends into the character, as Factorio's player build does, each said with `mnd` and `del` (M2, `/f3d-perf under_clear`); one fast-replacing a belt or pipe hands it and its items to the character |
| `rotate` | `u`, `p`, `x`, `y`, `rev` | Rotate an entity. An underground belt's other end turns with it (2.1.24 flips a connected pair together, entrance and exit swapped, with no event for the other end): the bridge sends `upd` for both, also when a player turns one in the game (J23). With a mover's `u` (R1, R over a locomotive or wagon) it turns that rolling stock round (`LuaEntity.rotate`; 2.1.24 turns one standing alone, not one coupled to others or in a moving automatic train), seen in the next `mv` |
| `craft` | `recipe`, `n` | Hand-craft |
| `blueprint` | `i` (main inventory slot, or -1: the stack taken from the library), `x`, `y` (fixed), `d`, optional `sf` (1), optional `bm` (0 / 1 / 2) | Place the blueprint's ghosts there (a book: its active page). `bm` is Factorio's build mode: 0 normal (a click: nothing where something is in the way), 1 forced (Shift+click: trees and rocks in the way marked for deconstruction), 2 super-forced (Ctrl+Shift+click; `sf: 1` too). Without `bm`: forced. Optional `m` (1): flipped east-west (H; V is this with `d` + 8): the mod places a mirrored copy (positions, directions, rails to their mirror directions, the `mirror` flag of crafting machines, splitter sides, inserter vectors); blueprints with signals, train stops or rolling stock are refused. `st`: the client's number for a drag, whose copies are one `hist` |
| `decon` | `i` (slot of a deconstruction planner, -1 the library one, or 0 for everything), `x1`, `y1`, `x2`, `y2`, `cancel` (0/1), optional `sf` (0/1), `nh` (1) | Mark an area for deconstruction, or unmark it; `sf: 1` (Ctrl+Shift and a drag with a deconstruction planner) marks super-forced: what the planner's filters let through, with the tiles and the tiles hidden under them (`super_forced` of `deconstruct_area`; ignored with `cancel: 1`, and by a bridge before it, which marks as without it; `/f3d-perf decon_super`); `nh: 1` isn't remembered for undo (the client's own undo of a building); optional `u`, `p`: only that entity (by unit number) in the area is marked (a train mined from the remote view, not the rail under it). A planner with the depleted-drill filter (`zenith_depleted_drills` in its settings, see "Exchange strings, the library, undo") marks or unmarks only the force's mining drills with nothing left to mine, through its whitelist or blacklist |
| `upgrade` | `i` (slot of an upgrade planner, or -1), `x1`, `y1`, `x2`, `y2`, `cancel` (0/1), optional `down` (1) | Mark an area for upgrade by the planner's mappings, or unmark it; `down: 1` is Factorio's right-drag downgrade (the mappings the other way round). Locomotives and wagons are marked too (2.1.7, quality upgrades among them; robots come only for manual trains or ones waiting at a stop), undoably |
| `bp_get` | `q` (request id), `i` (slot, -1: library stack, -2: clipboard), optional `to` (main slot, 0: first empty main slot, -1: library stack) | Answers `bp`: that blueprint, book or planner as Factorio's exchange string; with `to`, copies the stack straight into slot `to` (`set_stack`) and answers `bp_ok` (without `new`) |
| `bp_set` | `q`, `i` (slot, 0: a new stack in an empty slot, -1: the library stack), `s` (the string), or the string in parts: `id`, `part`, `parts`, `d`; optional `a` (1, with an `id` also beside `s`: the client wants to hear how it goes, see "Exchange strings, the library, undo"); optional `no` (the number of the item in slot `i`, from `bp` or `bp_ok`; 0: not known) | Writes the string into the stack (`import_stack`); answers `bp_ok`. With `no` above 0 only into the item of that number, wherever it is in the main inventory now; with `no` at all, or with `a`, a string that went nowhere is answered with `bp` and `err`. Without `no` (older clients) whatever planner is in slot `i` is written over; older mods ignore it |
| `bp_page` | `i` (slot or -1), `a` (1-based) | A book's active page |
| `bp_lib` | | Answers `bpl` for the game's library and, when the bridge plays a save's player, theirs |
| `bp_del` | `i` (main inventory slot, or -1), optional `no` (its item's number) | The planner window's delete button: destroys the blueprint, book or planner there (nothing else); with `no` only the item of that number, wherever it is in the main inventory now |
| `bp_rec` | `q`, `src` (`game` / `player`), `ix`, optional `to` (-1) | Answers `bp` with that library record's string; with `to: -1` imports it into the library stack instead and answers `bp_ok` |
| `undo` / `redo` | `h` (from `hist`) | Undoes or redoes what the mod remembered |
| `shoot` | `m`, `x`, `y` (fixed aim point) | `m` 0: shoot at enemies near the character, the game picks the target (Factorio's Space); 1: shoot at the aim point (C); -1: stop. Repeat every ~150 ms while held; it expires after 0.5 s |
| `gun` | `i` | Use gun slot `i` (1-based); empty slots are ignored |
| `enter` | | Like Factorio's Enter: get out of the vehicle the character is in, or into the nearest one in reach, wagons too (the driver's seat, or a car's or spidertron's second seat if someone drives it; the game's own Enter, `LuaControl.driving`): one whose collision box is within the character prototype's `enter_vehicle_distance`, 3 tiles (`/f3d-perf enter_reach off`: 5 tiles from centre to centre, and no wagons) |
| `drive` | `a` (0 nothing, 1 accelerate, 2 brake, 3 reverse), `s` (-1 left, 0 straight, 1 right), optional `h` (1: the opposite key brakes to a stop and holds there until let go, cars, tanks and locomotives; old mods ignore it), optional `hd` (0–999: Heading mode desired world heading in thousandths of a turn clockwise from north; R5; cars and tanks only, ignored for locomotives and spidertrons), optional `rd` (1/0: start/drive or stop remote driving locomotive `u` at `x`, `y`, optional `si`; R4; remote driving forces the train into manual mode), optional `rv` (1 with `rd` 1: the client is in the remote view; without it the bridge refuses with "Out of reach" unless another surface's view or a hub is active) | Repeat every ~150 ms while held; it expires after 0.5 s, and `a: 0, s: 0` (without `hd`) stops driving input at once; `rd: 1` keeps remote-driving state active until `rd: 0` or the locomotive ends |
| `couple` | `c` (1 connect, 0 disconnect), optional `u`, `p`, `x`, `y`, `si` | Factorio's connect-train (J) and disconnect-train (K) for the rolling stock the character is in or remotely driving (R4), or with `u` (R2) the locomotive or wagon the client points at, found as `rotate` finds a mover (by unit, near `x`, `y`, on `si` if given), of the character's force and in reach ("That vehicle belongs to someone else", "Out of reach"; no reach from the remote view or remote drive): `connect_rolling_stock` / `disconnect_rolling_stock` at its front and back. Says "Not in a train" without `u` on foot or in a car, "Nothing to connect to" / "Nothing to disconnect" when neither end changed |
| `open` | `u`, `p`, `x`, `y` (the target's identity), `rv`?, `si`? | Open the entity's machine screen (needs a unit number, the character's force and reach). Replaces any open screen. With `rv` (from the remote view, on surface `si`) a building out of reach opens where radars cover it (a working radar's nearby chunks, worked out by the mod: a headless server reveals nothing itself), in a chunk whose centre lies in a roboport's construction area (H13; Factorio's roboports don't reveal, Zenith's do) or within 96 tiles of the character; such a screen takes settings but `take`, `put` and transfers answer "Out of reach". A character's corpse (`u` 0) opens too, whoever's it was, if the character reaches it, never with `rv`: see `gui` |
| `close` | | Close the machine screen |
| `set_recipe` | `u`, `recipe` (name, `""` to clear), `q`? | Assemblers only. `q`: the recipe's quality (Space Age), one the force has researched; absent for normal. Items the machine gives back go to the character (spilled if full) when it reaches the machine; from farther off they lie on the ground beside it, marked for robots (Factorio puts them into the machine's trash slots, which no script can fill) |
| `take` | `u`, `item`, `n`, optional `inv` (role) | Move up to `n` of an item from the open machine (from that inventory, or any) to the character |
| `put` | `u`, `item`, `n` | Move up to `n` of an item from the character's main inventory into the open machine, wherever the game inserts it |
| `set_cb` | `u`, `cb` | Set the open combinator's settings, in the shape `gui.cb` has |
| `map` | `cx1`, `cy1`, `cx2`, `cy2`, `res`, `si`?, `h`? | Charts of chunks `cx1..cx2` x `cy1..cy2` (inclusive) at `res` tiles per pixel (2, 4, 8, 16 or 32; else 4), and the tags; `h`: `[[cx, cy, stamp], ...]`, the pictures the client holds (a chart's `st`), answered with `same` while unchanged; see "Map" |
| `lod_sub` | `act` (`map`, `revs`, `want`, `stop`), `si`?, `q`?, `rg`?, `res`?, `c`? | Distant Horizon LOD requests (only for charted, already-generated chunks; see "Distant Horizon"): `map` asks for charted-chunk overview `lodm` pages plus non-zero `lodr` region revisions on `si`; `revs` checks up to 512 `[rx, ry, rev]` entries and answers with differing `lodr`; `want` replaces the `lod` queue (up to 256 `[cx, cy]` chunks at `res` 2/4/8/16/32); `stop` clears pending `lod` work |
| `tag_add` | `x`, `y`, `text`, `icon`?, `si`? | A map tag at a fixed position; `icon` is `[signal type, name]` |
| `modreq` | `u`, `p`, `x`, `y` (the target, as `open`; or `u` alone for the open screen's entity), `item`, `q`? (quality), `s`? (slot, 1-based, from the machine screen), `role`? (inventory role, default `"modules"`; no items are asked into `"output"` or `"burnt"`, which only give), `n`? (item count for non-module deliveries), `clr`? (1: clear requests, slot `s`'s or all), `rm`? (1: toggle bot removal of existing item/module in slot `s` via `removal_plan`) | A module or remote inventory item clicked on a building or ghost, Factorio 2.x's way: within the character's reach (its own surface, not from the remote view, no slot given, `role` `"modules"`) it goes in from the inventory; otherwise it creates/updates `item-request-proxy` (or ghost) `insert_plan` / `removal_plan`. For `"modules"` clicking an occupied slot with a different module swaps via `removal_plan` + `insert_plan`. Pending requests report back in `gui.mrq` (modules) and additive `gui.irq` / `gui.rrq` (`role -> [[slot, item, count, quality], ...]` / `[[slot, count], ...]`). Works from remote view on another surface (`view`) and from a platform's hub |
| `unghost` | `x`, `y`, `si`?, `q` | Right-click on the map: removes the force's ghost under that point (a building's before a tile's), answered with `unghost` |
| `pick` | `x`, `y`, `r`? (1/256 tiles round the point, at most 12 tiles), `si`?, `map`? (1 from the 2D map: only trains and train stops are picked, and any carriage answers with its train's locomotive), `q` | Left click or hover on the map: asks which building, train or vehicle of the force is under that point (highest selection priority, then nearest centre); answered with `pick`. The client then opens it with `open` + `rv` (the radar and roboport coverage rule is `open`'s) |
| `rpatch` | `x`, `y`, `si`?, `q` | The map's mouse rests on a tile (L6): the resource patch there, answered with `rpatch`. Queued under the work budget (`requests.lua`, a big job's price) |
| `rblk` | `u` | Rail unit numbers (`[unit, ...]`) at junctions/crossings when placing signals or train stops: answered with `rblk` |
| `hinfo` | `q`, `u`, `p`, `x`, `y` (the target, as `open`) | The entity under the mouse is a machine with module slots, a beacon, anything electric or burning fuel, something with an inventory, a pipe, pipe to ground, storage tank or infinity pipe, a fluid-bearing entity, a ghost (QOL E4), or a resource (L6, L11; a resource has no unit number: `u` is a negative key of its place, echoed back): answered by `hinfo`, for the entity info panel's effects (G12), electricity (H20), contents (I2), fluid segment totals (`fseg`), and progress and fuel bars (I26), and a roboport's links (H14). Reads only; the client asks when the hovered entity changes and about once a second while it stays |
| `cmd` | `id`, `text` | A console command from the client's console ("/cheat all") for the bridge to run for its character (console.lua): `/cheat` [`all`, `off`, a planet or platform], `/version`, `/seed`, `/time`, `/evolution` [surface], `/players`, `/admins`, `/server-save` (once a minute at most), `/f3d-debug` (the debug menu's: `state`; `daytime <0-1>` (0 is noon, 0.5 midnight) and `freeze [on \| off]` on the character's surface; `speed <x>` (game.speed, held to 0.05-16); `pause [on \| off]` (game.tick_paused); `hold [on \| off]` (a screenshot's hold, shot_pause.gd: game.speed at Factorio's slowest, 0.01, so the bridge still ticks and reads the client; the speed before comes back on `off`, and by itself 30 ticks after the last `on` (about 50 s); a tick-paused game isn't held; a speed set meanwhile is kept); `teleport <x> <y>` (tiles, on the character's surface, not while in a vehicle)), `/f3d-setting list <from> [count]` and `get <name>` (every mod's settings as one line of JSON, read only: save_back.lua) and the mod's `/f3d-*` commands (not `/f3d-platform new`, which is for Factorio's console and RCON; `/f3d-profile trace` up to 36000 ticks); answered with `cmdr`. In a multiplayer game only for admins: a packet that came in on a player's machine needs that player to be an admin (one on the server itself always may); otherwise the answer is "Console commands are for admins in a multiplayer game", with `na` 1. Lua (`/c`) is never run from a packet: the client sends it over RCON |
| `ext` | `ch`, `d` | An add-on's message for its own Factorio mod (link.lua): `ch` the channel (`<mod>[/<topic>]`), `d` any JSON but null. Raised as the bridge's custom event for that mod; dropped silently when the channel is bad, the mod isn't in the game, the datagram is over 4096 bytes, the client is over its cap, its handshake isn't done or the channel was closed after repeated errors. See "Messages for add-ons and their mods" |
| `mpress` | `ix` | A mod's button the client shows, marked `ck` in `mgui` (a mod with a remote interface the bridge knows: Informatron), pressed: the bridge does what the mod's own click handler would, through that interface (mod_gui.lua `PRESSERS`), and reads the windows again on the next tick; a mod button without `ck` is clicked in Factorio's window by the client instead (hybrid, Windows) |
| `mset` | `ix`, `v` | The player changed the value of a mod's element the client shows (mod windows, off by default): a textfield (`v` the text), checkbox or radio button (`v` true/false; a radio button is never switched off), drop-down or list-box (`v` the 1-based index within its items) slider (`v` the number, put at its step and within its range), switch (`v` `left`, `right`, `none` only with `allow_none_state`) or choose-elem-button (`v` a name, `{type, name}` for a signal, `false` to clear). The bridge sets it on the mod's element (`text`, `state`, `selected_index`, `slider_value`) and raises the bridge's own `on_gui_text_changed`, `on_gui_checked_state_changed`, `on_gui_selection_state_changed`, `on_gui_value_changed`, `on_gui_switch_state_changed` or `on_gui_elem_changed` (ids from the `zenith` remote interface's `gui_events()`; Factorio's own events can't be raised by a script) with `element`, `player_index` and `text` / `state` / `selected_index` / `value` / `switch_state` / `element_value`. A disabled element, a wrong kind of value or an index out of range changes nothing. The windows are read again on the next tick (mod_gui.lua `set`) |
| `bfar` | `r`, `n`?, `m`?, `u`?, `st`?, `fs`? | Draw belt lanes as icons out to `r` tiles from the focus (0 stops): the mod starts sending `bfar` for subscribed chunks within it. `st` 1 (far-static, the client's `--far-static`): far icons are static snapshots: each chunk is read and sent once, then again only when a belt in it is built, removed, rotated or upgraded, on `bfr`, or by the slow safety refresh (`/f3d-perf bfar_safety <seconds>`, 300 by default, 0 off, spread a few chunks a round); for a `bs` client chunks wholly inside its square are never read (the client keeps what its simulation last had on a lane as it leaves the square). Without `st` (or with `/f3d-perf bfar_rounds on`) every chunk is read again round and round, as below. `n` (0-640): send items on belts (`bi`) within `n` tiles instead of the map setting `f3d-detail-radius` (and not limited by the focus radius). `m` (200-100,000, or 0 for no cap; absent: the mod's 6,000): the most an update reads, counting each item (stack) and each lane checked, before it stops at the last whole ring round the focus (`fr`): the client's Belt updates, so items move as far out as `m` reaches within `n`, and lane icons start there. `u`, optional: work units of belt items read a tick (100 to 10,000,000; absent or 0: the mod's own slices of 1,000): a large `u` reads each update in one tick, so items update every interval. For a `bs` client: `n` is how far the square of simulated lanes reaches (absent: the map setting `f3d-detail-radius`, not limited by the focus radius); `m` and `u` are ignored: every belt within `n` is simulated, whatever the Belt updates setting, and the square is cut from the outside only by the bridge's own bound (the belts' work a tick over 60% of the work budget, `budget`, for 3 updates running: cut to 85% of its half side, at least 16 tiles; grown back a step after 30 updates under 60% of the bound), which `bs` `fr` says. `fs`, optional (full-view belts, the client's `--belt-fullsim`; absent or 0: off, as before; additive, no version bump): the simulated radius in tiles (up to 640, never under `n`): a `bs` client's square of simulated lanes reaches `fs` (the bridge keeps it as `storage.f3d.fs_r`), while `n` is then the draw window, the square the client draws moving items in (up to 256), and the far lane icons (`bfar`) cover the simulated lanes past `n` too; the client sends `fs` 0 once when it turns full-view off, and the bridge drops the lanes past `n` |
| `bfr` | `c`: `[cx, cy, ...]` (at most 256 chunks) | For a `bfar` `st` 1 client: chunks whose far lane icons it wants read and sent again (a lane it couldn't hand over from its own simulation); read in the next round and sent if what they carry changed |
| `gre` | `l`: `[group id, ...]` (1 to 32) | For a `bs` client whose hello says `gr` (`--belt-verify-atomic`): lane groups (their `lg` ids) whose summary (`gs`) its simulation disagrees with; with `/f3d-bs grp_read` on the bridge reads each whole on one tick at its next summaries' step and sends it as `bs` `gr` (at most 128 waiting, once each; a group gone since is dropped). Not input (mp.lua). The client sends no second `gre` for a group while one waits, asks again once after 30 ticks, then drops it (belt-predict P7). With `u` 1: groups the client holds unsettled (it applies their lanes' reads as before and asks no reads): not read, only kept unsettled on the bridge for 600 ticks, so `grp_nopc` / `grp_norun` keep reading them; sent again every 300 ticks while they are |
| `bre` | `l`: `[lane key, ...]` (at most 512), `lv`?: `[level, ...]` | For a `bs` client: lanes it has otherwise than their drift check (`bs` pc) says, or lacks (read or checked without their `lm` ever coming: an update lost on the way, or one that came before the client's world was ready): the mod reads them in full in the next update made and sends them with their meta (`lm` and `sl`). Optional `lv` is a parallel array of integer levels `1..5` (same length as `l`; omitted = all Level 5 full reads for backwards compatibility; levels `<= 3` may be answered with lighter `pc` or `sl` checks). A lane the mod doesn't have, nor is about to load, is answered with its `dl` (`/f3d-bs bre_gone`, on) |
| `rate` | `l` (0-3) | Send the costliest periodic updates less often, for a server under load (rate.lua): 0 as normal; each level doubles the interval of the jobs at that tier and above, up to each job's longest. From level 1: `bi` (at most every 48 ticks), far lanes (`bfar` rounds), `mv` (at most every 16); from 2: `st`, wire checks, `seg`, `en`, `pg`/`sp`/`fz`; from 3: `fl`/`ht`/`pw`, `tr`, `ts`, `ih`, `gi`, `rc`, and `bs` (at most every 12: its updates are reads of the belts' input spots, so a longer gap is a staler simulation; `/f3d-bs own_rate off` stretches it as `bi`). A stretched job runs on a tick of its own. `me` is never slowed. `mv`, `bi` and `ih` say how far apart they are (`p`); after a slow-down `mv` and `bi` also keep their old ticks for 120 more while `p` already says the new spacing, so the client can draw them further behind without running out of positions. A new client starts at 0; the level stays through resyncs. `/f3d-rate <0-3>` sets it from the console |
| `mtr` | `si`? | The map view or minimap is open: asks for the trains on that surface's map (about once a second; the mod ignores asks closer than 20 ticks), answered with `mtr` (read under the work budget: when the pass the ask started ends, some ticks later on a big network; an ask while it runs waits for it) |
| `mrp` | `si`?, `q` | Asks for every roboport of the force on that surface (the character's without `si`), for the map's logistic networks layer and what counts as seen; answered with `mrp` parts. The client asks every 10 s while a map or the 3D remote view needs them. An ask for the same surface within 60 ticks of the last, or while it is being listed, is ignored; one for another surface waits for the listing in progress |
| `lpad` | `si`, `q` | The map view switched to a planet: where the force's cargo landing pad there is, answered with `lpad` (at most 10 s later, while the surface's scan looks for one) |
| `ups` | `u`, `ul`, `ld`, `h` | The game's UPS as the client measures it (the bridge governor, gov.lua; docs/multiplayer/bridge-governor.md), once a second while the world is ready: `u` over the last 3 s and `ul` over the last 10 s, each times 10 as a whole number 0-6000 (0: no reading yet); `ld` 1 while the client's first belt load or join burst lasts (its readings are not judged), else 0; `h` 1 when the player's "Hold the game at 60 UPS" is on, 0 when off (a reading the bridge shows but never acts on). A bridge without the governor ignores the message (unknown types are dropped); a client without it sends none, which means no pressure. It is not a player's input (it does not wake an idle server). |
| `mux` | `p` | Sent by `server/relay.py`, never by Zenith, from a client's own UDP socket (so from its port): the relay's one extra UDP socket on 127.0.0.1, `p` a whole number 1-65535, once the client has said hello, and again every second ("The relay's mux socket" under Transport). The bridge (`/f3d-perf relay_mux`) then sends that client's datagrams to `p` instead, framed. Not a player's input; an older bridge ignores it. The port isn't stored. From a relay older than `hello` `rl` it also says that the client came through one |
| `budget` | `u` | The mod's work budget per tick in work units (see "Work budget"), clamped to 50-20000; the default is 300 |
| `photo` | `on` (1 or 0) | Photo mode (photo.lua): the client is taking a screenshot and waits for every chunk its camera sees, its picture held. While on, chunk snapshots start up to 8 a tick (instead of 4, or `f3d-chunks-per-tick` when that is higher), take up to 85% of the work budget (instead of 70%; the budget itself stays the client's `budget`, which its UPS governor raises while the game holds 60 UPS), are read while up to 256 messages wait to be sent (instead of 64), and the outbox sends 4 times `f3d-bytes-per-tick` a tick. It lapses 900 game ticks after the last `photo` `on` (the client says it again every 4 s while it waits), ends with `on` 0, and with the client (a new hello, a timeout, a full resync). `wb` `ph` says it is on. An older bridge ignores it |
| `view` | `si`, `x`, `y` | The remote view looks at another surface (a planet, or one of the force's platforms) round (`x`, `y`): the mod streams that surface's world instead of the character's and answers with `surface` (`view` = 1); `si` 0 (or the character's) goes back. The view stays while the character goes to a third surface (no `surface` is sent); it ends when the character comes to the surface watched, or that surface is deleted or cleared. Meanwhile what Factorio's remote view allows acts on that surface: `build`, `tile` and `rails` place ghosts only, and planners, `rotate`, `paste_settings`, `copy`, `paste`, `undo`/`redo`, `unghost` and `modreq` work there; what needs the character's hands (`mine`, `pickup`, `shoot`, `drop`, `fast`, wires, `throw` but for the artillery remote's `si`) is refused with a message. Opening buildings works (`open` `rv`, `si`) |
| `tag_del` | `id`, `si`? | Remove the map tag with that id (on surface `si`, else the character's) |
| `tag_move` | `id`, `x`, `y`, `si`? | M5, Factorio's move-tag (the tag dragged on the map): that tag at the new fixed position, its number, text, icon and last user kept (`LuaCustomChartTag.position`, writable since 2.0.68; else made again there with the same text, icon and last user); only onto charted ground (otherwise a `msg`). Answered with `tags` |
| `msearch` | `q`, `s` (the text, lower case, at most 60 characters), `n`? (at most 400 prototype names: recipes, items, fluids and entities whose names in the player's language contain it), `si`? | M4, the remote view's Search (Factorio 2.0's surface-wide search for recipe production, resources and train stations; the map tags are the client's own): a search on that surface, in place of one still running, carried on under the work budget and answered once with `msearch`; see "Map" |
| `set_schedule` | `u`, `records` | The open rolling stock's train gets these schedule records, in the shape `gui.tr.sched.records` has; see "Trains" |
| `train_go` | `u`, `i`, `keep`? | Send the open rolling stock's train to its schedule record `i` (1-based), which puts it in automatic. `keep` 1: only the stop it was heading for anyway, at its new place after the `set_schedule` just before; `set_schedule` has seen to that, so it does nothing (an older bridge takes it as without) |
| `train_mode` | `u`, `auto`?, `ctc`? | `auto` 1: the open rolling stock's train runs its schedule; 0: manual. `ctc` 1 / 0: the open locomotive copies its colour from the stop it is bound for (`gui.tr.ctc`) |
| `set_stop` | `u`, `name`?, `all`?, `limit`?, `pri`?, `cb`? | Rename the open train stop, set its trains limit (-1: none), priority (0-255) and circuit settings; see "Trains" |
| `set_interrupts` | `u`, `interrupts` | The open train's schedule interrupts; see "Trains" |
| `rename_interrupt` | `u`, `old`, `new` | Factorio's "Edit interrupt name": the interrupt is renamed for every train (or, on a hub, platform) of the force; see "Trains" |
| `train_temp` | `u`, `station` or `rail`, `r`?, `si`? | The open train goes to a stop (or rail position) now, as a temporary record with Factorio's 5 s wait; with `r` it is a Ctrl+click on the map or the train's camera (see "Trains") |
| `train_add_stop` | `u`, `station` or `x`, `y`, `r` (`si`?), `waits`? | "Add station" by name, or a Shift+click on the map or the train's camera: a stop added at the end of the open train's schedule with `waits` |
| `train_station` | `u`, `i`, `station` | Factorio's "Change station": record `i` (from 1) of the open train's schedule goes to `station`, its waits kept |
| `train_access` | `u` | "Add station" opened: which stops the open train can get to (`tra`, queued) |
| `trains_list` | | Factorio's trains overview: every train of the force (`trl`) |
| `stations_list` | | The overview's Stations tab: the force's train stops grouped by surface and name (`tsl`) |
| `train_path` | `id` or `u`, `x`, `y` (fixed), `si`? | The path a train will take, for the map (`tpath`): train `id`'s (the open locomotive's), or with `u` the paths of the trains heading for that train stop (the hovered one; found at `x`, `y` on surface `si`, else the character's) |
| `train_mode_id` | `id`, `auto` | Automatic (1) or manual (0) for any train of the force, from the overview |
| `set_train_group` | `u`, `g`, `all`? | Factorio's "Change train group": the open rolling stock's train joins group `g` (a new name makes one, `""` leaves its group); `all: 1` (Ctrl) renames the train's whole group to `g` instead |
| `spider_go` | `l`, `x`, `y`, `q`?, `f`?, `pk`? | The spidertron remote: the force's spidertrons with these unit numbers walk to `x`, `y` (fixed; their waypoints are replaced, several keep their formation); `q: 1` (Shift) adds it to each one's queue instead. `f` (a vehicle's or character's unit number, without `q`): they follow it (`follow_target`; never themselves, only on their surface). `pk` (with `q`): the click was on the queue's waypoint `pk` (1-based, not the last): each patrols round its own waypoints from that one to the end (2.1.7, `autopilot_patrol_size`), nothing added. Answers with `spd` |
| `spider_q` | `l` | The waypoints of these spidertrons (`spd`), while the remote is held |
| `pin_q` | `l` | QOL M3: where these pinned vehicles, wagons and characters are now (`pinp`), about once a second while any is pinned |
| `set_requests` | `u`, `l` | The open requester or buffer chest's or spidertron's requests: `[[item, min, max (-1 none), quality?, comparator?], ...]`; see "Logistics" |
| `set_storage_filter` | `u`, `item`, `q`? | What the open storage chest takes (`""`: anything), with optional quality `q` |
| `set_chest_logistics` | `u`, `tu`?, `rb`?, `on`?, `mv`? | The open requester or buffer chest's, landing pad's, rocket silo's, roboport's or spidertron's "Trash unrequested" (`tu`, 1/0), requester's "Request from buffer chests" (`rb`, 1/0), requester point enabled (`on`, 1/0) and spidertron's "Logistics while moving" (`mv`, 1/0); see "Machine screens" |
| `land` | | From a platform stopped at a planet (in its hub or beside it), down to its surface in a cargo pod: to the force's landing pad there, else beside its spawn; see "Riding to a platform" |
| `set_char_requests` | `l`?, `on`?, `trash`? | The character's logistic requests (as `set_requests`), whether they are on (1/0), and auto-trash of unrequested items (1/0) |
| `lg_info` | | The group popup opened in the character's window: what each logistic group holds, answered by `lgd` (machine windows carry it in `gui`). Reads only |
| `set_char_color` | `c` | The character's colour `[r, g, b]` in 0-255 (`LuaEntity.color`), and its player's colour and chat colour when a player plays it; `ccol` answers |
| `move` | `from`, `fi`, `to`, `ti`, optional `n`, `u`, `fc`, `tc` | Move the stack in slot `fi` (1-based) of inventory `from` to slot `ti` of `to`, like a click in Factorio: into an empty slot or onto the same item (as much as fits), or swap with a different item. `n` moves only that many (0 or absent: all). Roles: the character's `main`, `guns`, `ammo`, `armor`, `trash`, `vammo` (the ammo of the car or spidertron it sits in, N3), or the open screen's `chest`, `input`, `output`, `fuel`, `burnt`, `modules`, `cargo`, `ammo`, `hand` (inserter `held_stack`), `belt_1`, `belt_2` (transport belt lanes) (with `u`). With `u`, `trash` is the open building's own trash slots; `fc` 1: `from` is the character's `trash` instead, `tc` 1: `to` is. Without them (a client from before) `trash` in a building that has none is the character's |
| `xfer` | `from`, `fi`, `k`, `u`?, `trash`?, `fc`? | Factorio's Shift / Ctrl clicks on slot `fi` of inventory `from` (`LuaPlayer.stack_transfers`' four actions): `k` `stack` (Shift+click: that stack), `half` (Shift+right click: the smaller half, 18 of 37), `all` (Ctrl+click: every stack of that item, or of everything from an empty slot), `allhalf` (Ctrl+right click: the smaller half of each). From the character to the open screen's entity (with `u`; wherever an inserter would put it: fuel to fuel, ingredients to the input), from the screen to the character (including `hand` on inserters and `belt_1`/`belt_2` on transport belts), with `trash: 1` from `main` to character `trash`, and with nothing open from the main inventory to the gun, ammo and armour slots (other items stay: "Nowhere to put that") and back. `fc` 1 with `u`: `from` `trash` is the character's, not the building's, as in `move`. With a player playing the character the game's own `stack_transfers` does it |
| `sort` | `inv` (`main`, `trash`, or open screen's role `chest`/`cargo`/`trunk`), `u`? | Sort and merge an inventory |
| `inv_filter` | `i` (slot), `item` (`""` clears), `u`? | Filter a slot of the character's main inventory (Factorio's middle click; `LuaInventory.set_filter`), or with `u` of the open cargo wagon's cargo or the open car's, tank's or spidertron's trunk (its `gui` answers, `wfl`) |
| `filter_copy` | `inv` (`main`, `cargo` or `trunk`), `i`, `u` (with `cargo` and `trunk`: the open wagon or vehicle) | Factorio's copy-inventory-filter (Shift+right click on an empty slot, I1): the mod keeps that slot's filter, its quality and comparator too (none when it has none), for `filter_paste`. Between the character's main inventory and an open cargo wagon or trunk |
| `filter_paste` | `inv`, `i`, `u`? | Factorio's paste-inventory-filter (Shift+left click on an empty slot): sets the slot's filter to the one `filter_copy` kept (none: clears it); nothing before a copy. The main inventory's answer is `slots` (`fl`), a wagon's or trunk's its `gui` (`wfl`) |
| `qb_set` | `i` (1–100), `item` (`""` clears), `q`? (the pin's quality; without it the pin has none), `rec`? | Put an item in a quickbar slot (10 pages of 10). With `rec` (I3), a blueprint-library record instead, as Factorio's quickbar holds one: `{src, item, label, ic, path \| ix}`, `src` `mine` (the client's own library, `path` its place there: indices from the top, into books) or `game` / `player` (the libraries `bpl` lists, `ix` the record's index there); `item` is the record's kind as its item (`blueprint`, `blueprint-book`, `deconstruction-planner`, `upgrade-planner`), `label` and `ic` (`[[type, name], ...]`, up to 4) what the slot shows. Pressing the slot takes the record into the cursor (the client: `bp_set` -1 or `bp_rec` to -1). A player's own quickbar (single-player, a taken-over player) gets `game` and `player` records itself (`set_quick_bar_slot` with a `QuickBarSlot` `{type = "record"}`); the mod keeps the rest |
| `qb_sel` | `i` (0 for none) | Select a quickbar slot: the mod keeps it and sends it back in `qb` (`sel`, `held`); nothing in the game uses it. No client sends it since the Factorio-style quickbar, which keeps its own selection; kept for tests |
| `qb_page` | `p` (1–10) | Show a quickbar page |
| `cancel_craft` | `i` (queue index from `cq`), `n`, `r?` (that entry's recipe) | Take `n` crafts off a crafting queue entry; the ingredients come back. With `r`, nothing is cancelled if entry `i` is another recipe by now |
| `research` | `name` | Start researching a technology, or queue it. Its prerequisites that are neither researched nor queued are queued first, each after its own, as Factorio's technology screen does (L12; LuaForce.add_research alone refuses a technology whose prerequisites aren't researched or queued before it); nothing is queued, with a `msg` saying why, when one of them is a trigger technology or the queue (7, the current research counted) can't hold them all. `/f3d-perf research_chain off`: add_research alone, as before. `rs` `q` is Factorio's research_queue, the current research first |
| `research_cancel` | `name` | Take a technology off the queue, or stop it if it is the current research |
| `research_move` | `name`, `to` | Move a queued technology to place `to` of the queue, counted from 1 (the research in progress). Where a technology would come before one it needs, the order stays and a `msg` says which. A name that isn't queued, or a `to` that isn't a place in the queue, changes nothing. `rs` answers with the queue as it is; `techs` follows when another technology is now researched (the stopped one's saved progress). A bridge that doesn't know it ignores it |
| `plat_pause` | `i`, `p` (1 pause, 0 resume) | Pause or resume the platform's thrust and schedule. No client sends it since Factorio's platform panel (the hub's screen: `set_schedule`, `set_hub` `pa`); kept for tests |
| `plat_del` | `i`, `c`? (1: cancel) | Delete the platform (`LuaSpacePlatform.destroy`): it leaves `plat.l` for `plat.dl` and is gone when the countdown there ends; `c` = 1 cancels that. Only the force's own, and refused while anybody is on it, in its hub or flying to it, in the remote view too |
| `plat_name` | `i`, `n` (1-100 bytes, no control characters, not only spaces) | Rename the platform (`LuaSpacePlatform.name`); `plat` and `surfs` with the new name follow at once |
| `drop` | `item`, `x`, `y` (fixed), `hs`? (the inventory slot the client's hand holds it from: that stack's item, in its quality, is the one dropped, L7), `hr`? (character inventory role holding it: `"main"` default, `"guns"`, `"ammo"`, `"armor"`, `"trash"`) | Factorio's Z: one of the item from the held character inventory into the entity there if it takes it, else onto a belt or the ground there (`spill_item_stack{allow_belts}`), within the character's `drop_item_distance` |
| `fast` | `u`, `p`, `x`, `y`, `item`?, `n`?, `q`?, `hs`?, `hr`?, `half` (0/1) | Fast transfer (Ctrl+click, also dragged across entities): with `item`, the held stack (`n` of it, else a full stack; half of that with `half`; quality `q`; `hs` the slot and `hr` the character inventory role the client holds it from, which the items leave first, so that stack is what empties and the client's hand drops) into the entity wherever an inserter would put it; without, everything (half of each) from its output and burnt fuel, else what it holds (chest, trunk, cargo, a lab's science packs), and when nothing was taken (`/f3d-perf fast_take_fuel`, on by default), falls back to the entity's fuel inventory (`get_fuel_inventory`), into the character. On a belt the items go onto its lanes (`insert_at_back`) or come off them. Needs reach. The `slots` are sent at once after it |
| `paste_settings` | `f` (`[u, p, x, y]` of the source), `u`, `p`, `x`, `y` (the target), `drag`? (`0/1`) | Shift+left click after Shift+right click: `LuaEntity.copy_settings`, between different types too (Factorio's special pastes, the engine decides; `/f3d-perf paste_any_type off`: only same type, assembler -> logistic chest, chest <-> chest); items the old settings held come back to the character, or stay at a machine out of its reach, as for `set_recipe` (`drag: 1` suppresses empty-target/incompatible `ui_sfx`) |
| `flip` | `u`, `p`, `x`, `y`, `v` (0/1) | H / V over an entity (or ghost): 2.1.7's `LuaEntity.flip{horizontal = v ~= 1}`, Factorio's own flip over the map's vertical (H) or horizontal (V) axis (an east-facing inserter's H turns it west and toggles its `mirroring`; an underground belt swaps its ends, its other end's record sent too); "This can't be flipped" when the engine refuses. Without that call, or `/f3d-perf engine_flip off`: its `mirroring` toggled, and `v: 1` also turns it half way, as before (which was V's flip for an entity facing east or west, B6) |
| `toggle_entity` | `u`, `p`, `x`, `y` | Factorio's "Toggle entity" (`toggle-entity`, unbound by default) over an entity (QOL E2): a constant combinator's on/off switch, a power switch's (refused with "Controlled by circuit network" while its enable/disable condition is wired to a circuit network or its logistic one is connected), a locomotive's train between automatic and manual; anything else is left as it is. Not when frozen, or out of reach outside the remote view |
| `copy` | `x1`, `y1`, `x2`, `y2`, `cut` (0/1), `bp` (0/1) | Copies the area into the bridge's clipboard (a blueprint in a script inventory) and answers with `clip`; `cut: 1` also marks the area for deconstruction; `bp: 1` instead puts a new blueprint of it in the main inventory (Alt+B); with `bp: 1` and optional `to` (a main slot or -1) it goes into that blueprint instead, its label and description kept (the blueprint window's "Select new contents"), answered with `bp_ok` `new: 1`; optional `no` with `to`: that blueprint's item number, as in `bp_set` (when it has left the inventory, the area goes into a new blueprint, as without `to`). Optional `q` (not with `bp`): the client's number for this copy, on its `clip`. A cut marks nothing when the client couldn't paste it again: a floor alone (Factorio cuts one; the client can't draw or paste tiles), or a copy too big for a client without hello `clp` (a `msg` says so) |
| `paste` | `x`, `y`, `d`, optional `q`, `bm`? (0 / 1 / 2, default 1), `m`? (0 / 1, default 0), `st`? | Builds the clipboard's ghosts centred there, as `blueprint` does a held one: `bm` 0 normal (a click), 1 forced (Shift+click), 2 super-forced (Ctrl+Shift+click); `m` 1 flipped east-west (H; V is this with `d` + 8), refused with signals, train stops or rolling stock in it. `st`: the client's number for a click or a drag, whose pastes are one `hist`; without it each paste is one. `/f3d-perf paste_modes off`, and older mods: always forced, not flipped, each paste one `hist`. `q`: the number of the copy the client draws (its `clip`'s `q`, 0 when it had none); when the clipboard holds another one (a `clip_cycle` lost or overtaken on the way) nothing is built, a `msg` says so and the `clip` comes again, with `g` = `q`. Without `q`, and by older mods, whatever the clipboard holds is built |
| `clip_cycle` | `s` (1 / -1), optional `q` (this copy's number, on its `clip`) | QOL-GAPS B3, while pasting (Shift+mouse wheel up / down, Factorio's `cycle-clipboard-forwards` / `backwards`): the next (`1`: the copy made after the clipboard's, round to the oldest) or previous (`-1`: the one made before, round to the newest) of the last 20 copies (`copy` and its cut; not Alt+B's) goes into the clipboard, answered with its `clip`; "The clipboard is empty" with none. A `copy` of nothing (or an area too big) keeps the clipboard's copy and sends its `clip` again instead of an empty one. `/f3d-perf clip_history off`: one clipboard, ignored, as before. With `q`, a step that changes nothing (no copies, the history off) is answered with the clipboard as `clip_get` is. Old mods ignore it |
| `clip_get` | optional `q` | The clipboard once more, for a client whose copy hasn't arrived after 3 s of the game's time, or a step's after 1 s (`q`: that copy's number): answers its `clip` with `g` = `q`. When that `clip`'s own `q` is another, the game never made the copy asked for. Old mods ignore it |
| `alt` | `on` (0/1) | Alt-mode, the old way (clients from before issue #9, 0.1.1): while on, `ai` lists the icons near the focus once a second, at most 400. Newer clients don't send it: the icons come with the records (`extra.ai`) |
| `altc` | `on` (0/1), `g`, `lf`? (1: also read the locomotives' fuel; `--loco-fuel-icons=on`, off by default) | Alt-mode is on (1) or off (0), for the chests' contents (J6), which no record carries: while on, the bridge reads the containers in the focus square in rounds and sends `ac`. `g` is the client's count of Alt-mode turnings on, sent back in every `ac`, so an answer to an earlier turning is dropped; on again starts over (every chest sent). The same rounds read the machines with module slots and the labs for `am` (K1, K2). A handshake turns it off, so the client says it again after each welcome; another surface (the bridge's world dropped) sends every chest and machine again. An older bridge ignores it |
| `chat` | `text`, `to`? | Says a line in the game's chat (chat_lines.lua): `text` one line of at most 500 bytes (control characters become spaces), under the name of the player the client plays (see `chat` `from` below). `to` absent or `""`: to their own force; `"*"`: to everybody; else a player's name, at most 100 bytes: only to them (nobody by that name, or not there: a `msg`). **Only to a bridge whose `welcome` has `ct`:** an older one ignores `to` and would say a whisper to the whole server. At most 10 lines in 5 s a client; a muted player's are refused with a `msg`. Each client it is for, the sender too, gets it back as `chat`. With the map setting `f3d-chat-as-player` off a line goes to everybody as "[Zenith]" and back to the sender only, as before |
| `set_inserter` | `u`, `f`?, `q`?, `qc`?, `m`?, `use`?, `st`?, `sp`? | The open inserter's filters (`[item or "", ...]` by slot), with `f` their qualities `q` (`""` any) and comparisons `qc` (`=`, `>`, `<`, `≥`, `≤`, `≠`) by slot (a slot with no item and a quality filters that quality alone; without `q` a slot keeping its item keeps its quality), mode (`whitelist` / `blacklist`), whether it uses filters (0/1), stack size override (0: none), spoil priority (`none`, `fresh-first`, `spoiled-first`) |
| `alov` | | Factorio's Alert overview, once a second while its window is open: answered by `alov` (an older bridge doesn't answer) |
| `bonuses` | | Factorio's Bonuses window: answered by `bonus` |
| `perms` | | Factorio's Permissions window: answered by `perms` |
| `wfacts` | `m`? (1: the mods too) | What Zenith writes down about a world it plays on its own server ([SAVES-IN-PLACE.md](SAVES-IN-PLACE.md#what-is-written-down-about-a-world)); answered by `wfacts`. Not a player's input (`mp_idle`). A bridge from before it doesn't answer |
| `stats` | `kind` (`item`, `fluid`, `kill`, `build`, `pollution`, `electric` with `u`, `p`, `x`, `y` of a pole), `prec` (1–8, or 9 for "All"), `si`? (a surface index, 0 all; the character's by default), `q`? (quality filter for `item`/`build`/`kill`/`electric`: `"separate"` default, `"merged"`, or a quality name), `g`? (keys to draw graph lines for, `[]` the five busiest), `sg`? (keys for `electric` accumulator graph lines, `[]` the busiest) | Statistics over a time scale (5 s, 1 min, 10 min, 1 h, 10 h, 50 h, 250 h, 1000 h; "All" has the 1000 h rates and graph, its rows chosen and ordered by all-time totals); answered by `stats` |
| `pedia_index` | | Factoriopedia's index; answered by `pidx` (see "Information windows") |
| `sig_index` | | What a signal chooser can offer; answered by `sigx` (see "Circuit network"). An older bridge doesn't answer |
| `pedia` | `kind`, `name`, optional `live` (1) | One Factoriopedia page; answered by `pedia`. With `live`: only what changes on it in play (a planet's `ev`), asked every 2 s while its page is open; a bridge before it (`welcome.pv` 0) sends the page again |
| `pedia_locked` | `hide?` (0/1), `all?` (0/1) | Factoriopedia's "Show unresearched" button (2.1.7, QOL E5): `hide` sets the save's choice (kept in `storage`, per save as 2.1.9 keeps it); `all: 1` asks for the locked list even when `hide` is 0 (for red slots); answered by `plock` |
| `lnets` | | Every logistic network of the force; answered by `lnets` |
| `lnet` | `id` | One logistic network's robots, members, requests, transit and items; answered by `lnet` |
| `set_lnet_name` | `id`, `name` | Rename a logistic network (`LuaLogisticNetwork.custom_name`); answered by `lnets` |
| `lnet_find` | `id`, `item`?, `q`?, `proto`?, `role`? | Locate chests, providers, requesters or members in logistic network `id`; answered by `lnet_locs` |
| `set_loader` | `u`, `i`?, `f`?, `q`?, `m`? | One of the open loader's filters: slot `i` (from 1) to item `f` (`""` none) of quality `q` (normal without it); its filter mode `m` (`none`: filters off, `whitelist`, `blacklist`) |
| `set_editor_entity` | `u`, `inf`?, `rm`?, `ipf`?, `link`?, `prod`?, `use`?, `buf`? | The open map editor entity's settings, by its type. Infinity chest: one filter, `inf` `[slot, item or "", count, mode (at-least, at-most, exactly), quality?]`, and `rm` (0/1: items without a filter are removed). Infinity pipe: `ipf` `[fluid or "", percent, mode (also add, remove), temperature?]` (the fluid's own temperature without it). Linked chest: `link` (0..4294967295). Electric energy interface: `prod`, `use` (joules a tick), `buf` (joules). Refused, as `open`, where the prototype's `gui_mode` is `admins` and the player who is played isn't an admin |
| `set_splitter` | `u`, `i`?, `o`?, `f`?, `q`?, `qc`? | The open splitter's input and output priority (`left`, `none`, `right`) and filter (`""` none), with `f` its quality and comparison (without `q`: the item in any quality, as before) |
| `set_bar` | `u`, `n` | The open chest's, cargo wagon's or asteroid collector's limit: machines may use its first `n` slots (its size: no limit) |
| `set_switch` | `u`, `on` (0/1) | The open power switch |
| `eq_put` | `kind` (`char` or `veh`), `u` (the vehicle, for `veh`), `fi`, `x`?, `y`? | One of the equipment in main inventory slot `fi` into the grid with its top left at `x`, `y`; without them wherever it first fits (Factorio's Shift+click). See "The character's gear" |
| `eq_take` | `kind`, `u`?, `x`, `y`, `ti`? | The equipment covering grid cell `x`, `y` back into main inventory slot `ti` when that is empty, else wherever it fits |
| `eq_move` | `kind`, `u`?, `x`, `y`, `tx`, `ty` | The equipment covering `x`, `y` moves so its top left is at `tx`, `ty` |
| `eq_toggle` | `kind`?, `u`?, `what` (`roboport` or `movement`), `on` (0/1) | Factorio's Alt+F (personal roboport: `allow_dispatching_robots`) and Alt+E (exoskeletons: the grid's `inhibit_movement_bonus`) |
| `respawn` | | The death screen's Respawn button: a player waiting on it (single-player) respawns now. The bridge's own character respawns by itself when its time is up |
| `set_panel` | `u`, `text`?, `icon`?, `show`?, `chart`?, `msgs`? | The open display panel's text and icon (a signal, `{}` none), always show in Alt-mode and show in chart (0/1), and its messages `[{text, icon, cond}, ...]`; see "Circuit network" |
| `set_cc` | `u`, `f` | The open entity's circuit and logistic connection settings: `{field: value}` with any of `gui.cc.f`'s fields; see "Circuit network" |
| `set_color` | `u`, `c` | The open lamp's, train stop's, locomotive's or spidertron's colour, `[r, g, b]` in 0-255 |
| `set_vehicle` | `u`, `lbl`?, `wo`?, `wi`? | The open spidertron's name (`entity_label`) and auto targeting without / with a gunner (0/1) |
| `set_artillery` | `u`, `on` | The open artillery turret's or wagon's "Auto targeting" (0/1) |
| `flush` | `u`, `pipe` | The open storage tank's or pipe's flush buttons: `pipe: 0` empties the entity (`remove_fluid`), `pipe: 1` its whole fluid segment (`clear_fluid_segment_fluid`) |
| `set_lamp` | `u`, `ao` | The open lamp's "Always on" (0/1) |
| `set_desc` | `u`, `text` | The open combinator's description |
| `set_speaker` | `u`, `vol`?, `mode`?, `poly`?, `vctl`?, `vsig`?, `inst`?, `note`?, `pitch`?, `stop`?, `al`? | The open programmable speaker, in `gui.spk`'s shape (`al` may hold any of its keys) |
| `set_pump` | `u`, `f` | The open pump's fluid filter (`""` none) |
| `set_targets` | `u`, `l`?, `ign`? | The open turret's priority targets (entity names, in order) and whether it ignores the rest (0/1) |
| `wire` | `k`, `a`, `b` | Wire tools: a red (`r`), green (`g`) or copper (`w`) wire between ends `a` and `b`, each `{u, p, x, y, mx, my}` (the entity, and where it was clicked: a combinator's output is on the side it faces, a power switch's left or right copper connector by side). Disconnects them if that wire is there already. Both must be in reach; the wire must reach (`can_wire_reach`); copper needs Electronics, red and green Circuit network researched. Refused, as `wire_clear` is, on another force's entity unless that force lists the player's as a friend; `neutral`'s can be wired. Both ends are sent again as `upd` |
| `wire_clear` | `u`, `p`, `x`, `y` | Factorio's "remove pole cables": removes every copper cable of a pole, or when it has none its red and green wires as one entry (`/f3d-perf pole_clear_circuit off`: copper only). It and each `wire` made or removed are undo entries (`hist` `wire` / `wire removal`) |
| `tile` | `item`, `x`, `y` (fixed: the brush's centre), `n` (brush size, 1–32), optional `ghost` (1), `r` (1), `hs` (the main inventory slot the client's hand holds the item from: that stack pays first, L7) | Lays the item's tile (`place_as_tile_result`) under an `n`×`n` brush (odd sizes centre on the tile, even ones on the nearest tile corner) where its condition lets it go and nothing collides, one item each, within reach (`surface.set_tiles`, raising `script_raised_set_tiles`, so `tiles` follows). A mineable tile under it comes back as its item. `ghost: 1` places tile ghosts (`tile-ghost` entities) instead; `r: 1` lays hazard concrete's other direction (`next_direction`). Optional `st`: the client's number for the drag, so all of a drag is one undo entry (`hist` `tiles`). See "Tiles, capsules and the rail planner" |
| `tile_mine` | `x`, `y`, `n`, optional `st` (as `tile`'s) | Mines the placed tiles under the brush back into the inventory (`LuaControl.mine_tile`: the tile it was laid on returns) and removes tile ghosts there; one undo entry a drag (`hist` `tile removal`) |
| `throw` | `item`, `x`, `y`, `si`? (the surface aimed at, the character's without it: only for the artillery remote and only where `welcome` said `ra`; then also from the remote view and from inside a platform's hub, on ground the force has charted), `hs`? (the main inventory slot the client's hand holds it from: thrown out of that stack, L7), `q`? (the cursor's quality, not sent for normal: without that stack, one of the item in this quality is thrown) | Uses a capsule at the target (`LuaItemStack.use_capsule`), one per cooldown of the character's last one, of whatever kind (a throw that comes sooner does nothing; other players' throws don't count): grenades, cliff explosives (only with a cliff in their radius), poison, slowdown and robot capsules thrown if within the capsule's range; fish and other use-on-self capsules used on the character |
| `rails` | `item` (a rail planner), `l`: `[[entity, x, y, d], ...]`, optional `ghost` (1), `q` (the cursor's quality, not sent for normal: the pieces are built, paid for and left as ghosts in it) | Builds the rail planner's path in order: rails, half-diagonals, curves, their elevated kinds, ramps and supports (only what the planner's `rails` and `support` are). Pieces already there are skipped; the rest are paid for from the inventory (`items_to_place_this`) while it lasts and in reach, ghosts after that (`msg` says how many). Nothing is built if a piece can't go where it should. `ghost: 1` (Shift, or the client's Ctrl obstacle avoidance, B5: the path it sends then goes round what it knows stands in the way) makes every piece a ghost |
| `plat_board` | `i` | `i > 0`: move the character onto platform `i`, which must be stopped at the planet the character is on and only for a player whom Factorio lets cheat (cheat mode, the map editor): in the game only a rocket goes up (`ride`; for tests `/f3d-platform board`, an admin's), so for anybody else it is refused. (The mock server lets everybody.) `i = 0`: drop from the character's platform to the planet it is stopped at. See "Space platforms" |
| `smap` | | Asks for the solar system; answered by `smap`. See "Space Age's screens" |
| `plat_new` | `planet`?, `q`?, `u`?, `name`? | A new platform over the planet (default: the open silo's or character's), waiting for a starter pack (`create_space_platform`); when `u` is an open rocket silo carrying a starter pack in its rocket inventory, uses that pack (and its quality) and launches immediately if ready; when that silo has automatic requests from space platforms on, no pack is needed: the platform waits and the silo requests it |
| `set_section` | `u`, `i` (0 adds one), `del`? 1, `was`?, `now`?, `f`?, `g`?, `on`?, `m`? | The open hub's, landing pad's, rocket silo's, roboport's, spidertron's or requester / buffer chest's logistic section `i` (`g` on an existing section puts it in that logistic group, a new name makes one, `""` takes it out): one request changed, from `was` to `now` (an entry of `f`; without `was` a new one, without `now` it is taken away; the section's others stay as they are now; for a section that came with `n`), or its filters, the way of a client before 0.3.4 (`f`: `[[item, quality, min, max (-1 none), import from ("" anywhere), minimum delivery (-1 default), comparator?], ...]`), group, on/off, multiplier; `del: 1` removes it (with `was_g`, `was_n`?, `was_1`?: the group, request count and first request shown; refused when section `i` no longer matches). `u: 0` is the character's own requester point (its sections in `clog.sec`) |
| `set_hub` | `u`, `prov`? 0/1, `reqc`? 0/1, `pa`? 0/1 | The open hub: provide to other platforms; request missing construction materials; pause the platform |
| `set_silo` | `u`, `auto`? 0/1, `tr`? 0/1 | The open rocket silo: send to orbit automatically (`auto`); automatic requests from space platforms (`tr`, `use_transitional_requests`) |
| `silo_launch` | `u`, `to?` (platform index) | Launch the open silo's ready rocket to a platform orbiting this planet: to its hub, or the starter pack it waits for. Without `to` the base game's rocket just launches and Factorio decides; a silo whose rockets need a platform (`rk.pf` 1, Space Age) refuses |
| `ride` | `u`, `to` (platform index) | Get into the open silo's ready rocket and ride it up to platform `to`'s hub (the platform orbits this planet and has a hub; the silo is within reach) |
| `set_pad` | `u`, `read`?, `req`?, `empty`? (0/1) | The open landing pad's circuit settings: read contents, set requests, read empty slots |
| `set_collector` | `u`, `f` | The open asteroid collector's chunk filters (`[chunk or "", ...]` by slot) |

### The fields of `hello`

Every field a client may say, one row each (tools/check_docs.py compares them with what Zenith sends and the bridge
reads; add a new one at the end). An optional one that is absent leaves the bridge as it was before there was one.

| Field | Value and meaning |
|---|---|
| `v` | Protocol (`/f3d-status` says when it isn't the bridge's) |
| `sid` | Session id |
| `w` | 1 if a welcome was received (read: a client may say 1 before it has handled it, and sends a hello as it reads one) |
| `z` | 1 for delta-coded `bi`, `ih` and `mv` (optional) |
| `dc` | 1 for decoratives (`dprotos`, `dec`; optional: turning it on later sends the dictionary and every subscribed chunk again, a hello without it turns them off) |
| `b` | 1 for several messages to a datagram (optional, see Transport) |
| `mg` | 0 when the client doesn't draw mods' windows, 1 when it does (optional, absent counts as 1: with 0 the bridge doesn't read them or send `mgui`, but for one last empty `mgui` when it turns them off) |
| `bl` | 1 to keep belt lanes that aren't sent again (optional, see `bi`) |
| `bg` | 1 (with `bl`) for packed lanes as belt groups (optional, see `bi` bg) |
| `br` | 1 (with `bl`) to move the items of straight runs' plain lanes itself (optional, see `bi` pl; with `bg` the watched lanes still come as groups) |
| `bs` | 1 for a client that simulates belts itself: it gets `bs` instead of `bi` (optional, see `bs`) |
| `ie` | 1 for a client that plays the inserters' swings from events: it gets `ie` instead of `ih`; 2 for one that wants both (optional, see `ie`) |
| `ho` | 1 (with `ie`) for the items inserters put on belts, by id: `ie` kind 6 (optional; the client's belt simulation hands items to and from the hands: --inserter-handoff) |
| `rb` | 1 for simulated worker robots (`rb` instead of `mv`+`rc` for logistic/construction robots; optional) |
| `rci` | 1 for robot carried items (`rc` alongside `rb` for 3D held items; optional) |
| `dq` | 1 for numbered datagrams (optional, see Transport) |
| `lv` | 1 to be told the counts of chunks it keeps after they leave its square (optional, see `kept`) |
| `dd` | How far (tiles) it draws decoratives (optional, with `dc`; see `dec`) |
| `chr` | How many chunks round its character are charted as it goes, 3 to 5 (optional; absent: 2, as Factorio charts round a player; with more than one team always 2, map.lua `chart_reach`) |
| `pn` | A string of at most 100 characters, in every `hello` (optional): the account the client PC's Factorio plays multiplayer games under (Zenith reads `player-data.json`'s `service-username`). On a server, while the bridge plays its own character (no save's player, no `/f3d-player` choice), a player of that name joining (or already in the game when it is first said) takes over the first client's character (`set_controller`), the character the game gave them emptied into it without freeplay's starting kit and removed (only the owner of that character, see `cid`, when somebody else plays it meanwhile). In a save with players and without such a choice, the player of that name is the one played, also when an earlier hello or bridge had chosen another (who gets everything back); no player of that name: the save's only player, while they are away, else a new character as a visitor, who makes room for a hello that names one of the save's players (`msg`, and the same character beside the first place at its next hello). A client without `pn` goes on when the player it stands in for joins, and is told once (`msg`). While the first client may be only the one the save was made with, a hello naming another of the save's players isn't answered (at most 240 ticks). When the player the first client plays is in the game under another name than its `pn`, the client is told (`msg`) and gets a character of its own at its next hello. After a claim they are that client's player from then on, the bridge standing in for them while they are away (L13). A hello without it forgets it. A player of that name who is away while the bridge plays its own character is not taken over: the client is told once a save, in a `msg` at its first `walk`, that `/f3d-player <name>` puts the two together (puppet.lua `tell_split`); not one that only plays another's character meanwhile (`cid`). `/f3d-perf zenith_join off` ignores it. The name also stands over the character as `<name> (Zenith)` for its own force (map setting `f3d-name-tag`), never bare: a client can say any name |
| `bin` | The highest binary wire version it reads (optional, see Transport, "Binary frames") |
| `fc` | 1 to ask for a verified initial exploration chart with `lod` |
| `lod` | 1 when the client asks for Distant Horizon LOD streams (`lod_sub`, `lodm`, `lodr`, `lod`; optional) |
| `sxp` | 1 when it reads packed splitter rows in `bs` `sx` (out0 -1; optional, see `bs` `sx`: a client without it gets none) |
| `sf` | 1 when its belt v2 engine predicts splitter filters with a quality or comparator rule (see `bs` `lm` extra): the `welcome` then has `sfq`, the quality names by level (hidden ones left out), and each item's quality is its `qu` entry, normal when none. Left out with `--split-filters=old` and by older clients, which get the sentinel; an older bridge ignores it |
| `lg` | 1 for a client that reads lane groups (`bs` lg; optional, sent only with `/f3d-bs grp` on and, for a binary client, wire version 6 or later) |
| `ss` | 1 for a client that reads the sources' schedule (`bs` ss, sv, sb; optional, sent only with `/f3d-bs sched` and `sched_send` on and, for a binary client, wire version 7 or later) |
| `gs` | 1 for a client that reads lane groups' summaries (`bs` gs; optional, Zenith says it only with `--belt-verify-summary`; sent only with `/f3d-bs grp` and `grp_sum` on, to a client that also says `lg` and, for a binary client, wire version 8 or later) |
| `gr` | 1 for a client that asks for whole group reads (`gre`, `bs` gr; optional, Zenith says it with `--belt-verify-exact` or with `--belt-verify-summary` and `--belt-verify-atomic`; answered only with `/f3d-bs grp_read` on) |
| `vl` | 1 for a client that verifies its grouped lanes' reads (`--belt-verify-lane`; with `/f3d-bs grp_nopc` / `grp_norun` the bridge leaves out drift checks and packed-run rereads inside its settled groups) |
| `sp` | 1 (with `ss`) for a client that predicts the drills' puts itself (`--belt-verify-predict`; optional: with `/f3d-bs sched_noread` on, a drill's put on schedule onto a belt only drills put on is told by its `sv` alone, sent for every such put, not by a read of the drop lane; a hello without it gets the reads back at once) |
| `spm` | 1 (with `sp`) for a client that predicts the machine chains' puts and takes too (`--belt-verify-mach`; optional: with `/f3d-bs sched_noread` and `sched_mach` on, a chain's put or take on schedule onto or off a belt only chains on the schedule use is told by its `sv` alone, sent for every such event (a take's names the item taken), not by a read of the belt; a hello without it gets the reads back at once) |
| `spl` | 1 (with `sp`) for a client that runs the scheduled loaders itself (`--belt-verify-loader`; optional: with `/f3d-bs sched_noread` and `sched_loader` on, a loader's check that hits is told by its compact `sv` alone, `hit` + 8, not by reads of its lanes and the belt next to it; a hello without it gets the reads back at the next check) (belt/all2, `/f3d-bs sched_plain_reads`, on: only for a client saying `sp` / `spm` / `spl` may the schedule take that kind's sources off the bridge's polls and belt watch; for any other it only looks on and the client's reads are as with the schedule off, see `bs` ss) |
| `wlp` | 1 for a client whose new lanes are to be loaded first while its square is still loading as it walks (optional, Zenith says it with `--belt-walk-handover`; acted on only with `/f3d-bs walk_load_prio` on: its first loads go ahead of the steady checks, at most half the tick's budget left, the steady queue keeping at least half its limit and drift checks thinned to a quarter, in full again after 120 ticks; a client without it is served as with the option off) |
| `hp` | 1 for a client that goes by inserters' hands (`hsw`; optional: with `/f3d-bs hand_puts` on, its inserters' belt reads are left out and it is sent their swings instead; any other client's reads are unchanged) |
| `sq` | 1 for a client that carries a settled splitter side on by the rule itself (optional: with `/f3d-bs split_quiet` on, a side it has been taught by `sx` hints gets no reads, hints or packed rows but in the verification windows, whose hints carry each crossing's own tick; its `bre` for a lane of such a side puts it back on hints; any other client's reads are unchanged) |
| `cr` | 1 for certainty-scored verification reads (`--belt-verify-cert`, optional: with `/f3d-bs cert_reads` on, drops blind `pc`/beat/reread/tail/settle polls and schedules lowest-certainty exact `gs`/`gr`/`pu` checks with `wb.cr`; with `--belt-engine=v2` (opt-in), Zenith sends `cr=1` and optional `gr=1` without `gs=1`/`lg=1`; the default `--belt-engine=v1` keeps `cr/lg/gs/gr=1`; a client without `cr` gets unchanged reads) |
| `ef` | 1 for a client that lets its lanes leading out of the square go by the bridge's runs (`ef`; optional, Zenith sends it by default with `--belt-engine=v2` and `--belt-v2-edge-flow` on; sent only with `/f3d-bs edge_flow` on; any other client's reads and walls are unchanged) |
| `gh` | 1 for a client that reads compressed homogeneous full belt runs (`bs.gh`, wire `v10+`, `/f3d-bs hrun_compress`; absent clients receive no `gh` block) |
| `pb` | 1 for a client that takes the lanes near its camera read whole, some every tick (`pb`; optional: Zenith says it only with `--belt-playback=live`; sent only with `/f3d-bs playback` on; every other message is unchanged) |
| `cx` | 1 for a client that reads the stumps and dead enemies lying in a chunk (`crp`; optional: Zenith says it unless `--corpses=old`) |
| `sk` | 1 for a client that draws what sticks to creatures (`sk`; optional: Zenith says it unless `--stickers=off`; absent: none is sent) |
| `dr` | 1 for a client that draws mods' drawings in the world (`rdr`; optional: Zenith says it with `--mod-drawings=on`; absent: nothing is read or sent) |
| `skn` | 1 (with `sk`) for the stickers' names as numbers in a list (`sk` `n`; optional: without it each row has its name) |
| `spks` | 1 for what the programmable speakers play and their alerts (`spks`, and `al`'s `custom`; optional: Zenith says it with `--speakers` on; without it neither is sent and nothing is read for them) |
| `calerts` | 1 for mods' custom alerts in `al`'s `custom`, whose message may then be a LocalisedString (optional: Zenith says it with `--mod-alerts` on) |
| `tv` | 1 for a client that draws each tree as the game does (optional, `--tree-state=old` leaves it out): `extra.tv` in a tree's record, and `tv` when trees change |
| `smk` | 1 for a client that reads `smk` (smoke from the prototypes, the generators' load and the wind; optional: Zenith says it unless `--smoke-data=old`; without it none is sent) |
| `ha` | 1 for a client that knows `again` in `hist`: an undo entry told again for its count alone (optional; without it a repeated id is only sent while it is the newest) |
| `mst` | 1 for a client that takes what each machine is doing and how fast it runs (`mst`; optional: Zenith says it unless `--machine-state=old`, and only when its native library reads kind 25; every other message is unchanged, a client without it is sent nothing more) |
| `mt` | 1 (with `mst`) for beacons' two module tiers above the second byte ([Machine status and speed](#machine-status-and-speed-mst); optional: without it, or to an older bridge, the number is 16 bits and says no tiers) |
| `fzc` | 1 for a client that keeps frozen machines by cells (`fz` with `cx`, `cy`; optional) |
| `rl` | 1, set by `server/relay.py` in every hello it passes on, never by Zenith, and nothing a client sends can take it out: the relay's password is one for all, so such a client doesn't pass for a player in the chat (`chat` `from`), isn't given what is whispered to them and, in a multiplayer game, runs only the console commands that change nothing (permissions.lua `PLAYER_COMMANDS`; `/f3d-perf relay_commands`). It stays for the port |
| `cid` | A string of 32 to 64 letters and digits, in every `hello` (optional): the client's lasting id, 16 random bytes in hex, made once per Zenith user folder (`user://client-id.txt`) and holding nothing about the player or the PC. On a server a character belongs to it: a client that comes back with a new `sid` or port, after a `bye`, a loaded save or a new bridge version, gets the character its `cid` left (the last one left, when two clients with one user folder left two), with its quickbar, clipboard and undo history (these two are the `cid`'s own also when several play the first character by turns), never one that waits for another `cid`. The first client's character belongs to the first `cid` that played it (noted in single-player too): a new `cid` with no character of its own that connects while the first place is empty plays it, as before, until its owner says hello; then it is the owner's again and the other client is told (`msg`) and gets one of its own at its next hello. A new `cid` whose `pn` is known to differ from the owner's doesn't play it: it gets one of its own at once. A save from before `cid`: the first `cid` whose `pn` is the save's player's name, or that of the first client the save was made with, is the owner, also after another `cid`; a character that was left without a `cid` goes once to a `cid` with the same `pn`. `/f3d-first` lists the clients or names the owner. The same `sid` and `cid` from another port is the same client, at once. While a client of the same `cid` (or one without, when the asker has no character and the names don't differ) may be the asker's own last session (not heard since the asker's first hello, for less than 240 ticks) the hello isn't answered; one heard since is another Zenith beside it, and the asker gets a character of its own. Who has the `cid` can get the character: it isn't sent on, logged or shown. Absent, or anything else: by `sid` alone, as before |
| `clp` | 1 for a client that joins a big copy's parts (`clip`; optional: without it a copy comes whole, and one over 65,000 bytes not at all) |

## Mod → client

Messages marked **R** are reliable.

| `t` | | Fields |
|---|---|---|
| `welcome` | R | `v`, `mod` (the bridge mod's version: the client warns in its log when `v` isn't its own, tells the player when `mod` isn't its own version ("Versions") and lists `mod` in a bug report), `surface`, `si` (surface index), `pf` (the platform's index, on a space platform) or `planet` (the planet's name, on a planet's surface), `u` (the controlled character's unit number), `x`, `y`, `mp` (on a server), `sq` (the furthest square `sub` the bridge takes, in chunks: 50; without it the client sends a list of its nearest 625), `pv`? (the version of Factoriopedia's pages and index as this bridge makes them, 1 or more: the client keeps them on its disk by `gf`, `mod` and this; bridges before it send none), `tv`? (1: trees' records carry `extra.tv`, for a hello with `tv`; the client keeps such copies of chunks apart from others), `sid`? (a name for this client's stay in the save, its map seed and the tick the bridge met the client: the client keeps its copies of chunks, the map and the far view under it; a new version of the bridge gives a new one, and so does a further client's return after it was dropped), `wid`? (the save's own name, the same for every client and kept across versions of the bridge: the first client's first `sid`. The client keeps pins, look-only turns and building models under it, I9; without it, a bridge before 0.3.4, under `sid`), `mods` (the game's active mods, name -> version: which copy of each mod's files the client reads), `gf`? and `gn`? (the graphics list's fingerprint and how many parts it has; see "Mods' graphics"), `ext`? (the add-on link's version, 1: the bridge carries `ext`; see "Messages for add-ons and their mods"), `bin`? (the binary wire version it sends this client, when its hello asked: see "Binary frames"), `lod`? (1 when the client's `hello` asked for Distant Horizon LOD), `fog`? (nearby explored runs), `cue`? (a filmed scene's cue tick, set by a mod's `remote.call("zenith", "set_cue", tick)`: a client joining later has it), `psi`? (1: the planning commands take the surface they are for, `si`; see "Map". The client's undo and redo of its own building and mining also send it, for what was done on another surface), `ra`? (1: `throw` takes `si`, `/f3d-perf remote_artillery`), `intro`? (what freeplay tells someone new to a new world, a LocalisedString: a text or `[key, parameters...]`; only on a server, in a world that was new when the bridge first met a client, in the welcomes of the first 10 s after a person, the hello's `pn`, first came; the client shows it once per `sid`), `ct`? (1: `chat` takes `to`) `sfq`? (only for a hello with `sf`): the quality names by level, `"normal"` first; an exact splitter filter's mask counts in this order (`bs` `lm` extra). |
| `cue` | R | `c`: a filmed scene's cue tick, set while running by a mod's `remote.call("zenith", "set_cue", tick)` (link.lua), `-1` when cleared; sent at once to every client (a later client has it in its welcome's `cue`). The client keeps it as `Bridge.cue_tick`, add-ons read it as `api.world.cue_tick()` (it replaces `--cue-tick`) and hear `api.cue_changed`. Older clients ignore it |
| `surface` | R | `surface`, `si`, `pf` or `planet` as in `welcome`, `x`, `y`, `fog`? (nearby explored runs), `view`?: the character is now on another surface, there. See "Space platforms". With `view` = 1 the character hasn't moved: the remote view looks at that surface (`view`), so the world is that surface's round (`x`, `y`) and the avatar isn't drawn; a `surface` without `view` brings the character's world back |
| `protos` | R | `part`, `parts`, `l`: `[[id, name, type, x1, y1, x2, y2, r, g, b, tile_w, tile_h], ...]`. Box = selection box (tiles, north-facing); colour = map colour |
| `tprotos` | R | `part`, `parts`, `l`: `[[id, name, r, g, b], ...]` |
| `fprotos` | R | `part`, `parts`, `l`: `[[id, name, r, g, b], ...]`: fluid prototypes with their base colour, for `fl` |
| `iprotos` | R | `part`, `parts`, `l`: `[[id, name], ...]`: item prototypes, for `bi`, `ih` and `gi`. An item that builds an entity of another name has it third: `[id, "rail", "straight-rail"]`; one named like an entity it doesn't build has `""` third (`[id, "rocket", ""]`: the rocket item and the rocket projectile). Items that spoil send 5 or 6 values `[id, name, place_or_empty, spoil_result_id, trigger_01(, next_spoil_ticks)]` |
| `ready` | R | Prototype dictionaries are complete |
| `eprops` | R | `part`, `parts` (from 1; a bridge before eprops-split sends it whole, without them), `l`: in each part a slice of `[[proto id, underground reach, wire reach, supply area, overlay?], ...]` for underground belts and pipes-to-ground (their `max_underground_distance`, tiles) and electric poles (`get_max_wire_distance()`, and `get_supply_area_distance()`: half the side of the square they power) and beacons (`get_supply_area_distance()`: the tiles their effect reaches past their own edges), for the build cursor's previews. `overlay` (optional) is what hover and the build cursor draw, for the entity facing north: `ip`, `id` an inserter's pickup and drop vectors `[x, y]` from its centre and `rs`, `es` its hand's rotation (turns a tick) and extension (tiles a tick) speed at normal quality (`get_inserter_rotation_speed()`, `get_inserter_extension_speed()`; quality multiplies both: the client's swing model, inserter_arms.gd); `lr`, `cr` a roboport's logistic and construction radius; `mr` a mining drill's mining radius and `vp` where it drops (also on an assembling machine or furnace that puts its results out, a recycler: Alt-mode's arrow, issue #9); `fb` fluid connections `[[x, y, direction the pipe leaves by, "i"\|"o"\|"b" (input, output, both)], ...]` (ordinary ones the game shows), `fo: 1` when those show only while the recipe needs fluid (an assembler's; a drill's only when one of its connections takes fluid in: not a pumpjack's, L8; the client also ignores it on connections that are all outputs, as bridges before sent it); `tbd: 1` for a turret whose base has a fixed direction (`turret_base_has_direction`, e.g. `flamethrower-turret`, `railgun-turret`); `tr` a turret's range (tiles, `attack_parameters.range`, an artillery turret's from its gun; `turret_range` when there are no attack parameters), `tmr` its `min_range` when it has one, `ttr` its `turn_range` (the share of a full turn it aims over, centred on its direction) when less than all round: the build cursor's range rings (B2); `fj` the same for where a storage tank or valve joins a pipeline (every ordinary connection of its fluid boxes, hidden ones too; never drawn as arrows, as Factorio shows none on them: the pipeline visualization joins a tank into its pipes' segment by it, N9; pipes, pipes to ground and infinity pipes join by their records' `pc` instead); `hc` its heat connections `[[x, y, direction it leaves by], ...]` for the entity facing north (its heat buffer's or heat energy source's: heat pipes, reactors, heat exchangers), by which the client joins heat pipes to machines and reactors to each other; `rk` a mining drill's resource categories (a list, `resource_categories`) or a resource's own (a string), `rr: 1` a drill that needs a resource under it to be built (`require_resources_to_place`), `hl: 1` a resource Factorio marks while a drill that mines it is held (its prototype's `highlight`, which the runtime can't read: given to the infinite resources whose product is a fluid, crude oil and Space Age's three, the ones that set it) (L8), `rf: 1` a resource that needs a fluid to be mined (`mineable_properties.required_fluid`: uranium ore; a drill with a fluid input over it is refused until the force can mine with fluid, a drill without one can't mine it); `cw` how far a circuit wire reaches from it (`get_max_circuit_wire_distance()`) and `ww` a power switch's copper wire reach, for the wire tools; `fg` its `fast_replaceable_group` (the build cursor: what a held entity fast-replaces, with the same tile size unless belts), `pb` its `items_to_place_this[1].name` when different from `proto.name` (Q18: curved, half-diagonal and elevated rails -> `"rail"` for Q pipette), `cb` its collision box `[x1, y1, x2, y2]` facing north when it isn't the selection box (trees' crowns are selectable, not solid), `wb: 1` a placeable entity that water under it stops (its collision mask has `water_tile`); `tb` the tiles it needs and keeps off (`tile_buildability_rules`, I10: an offshore pump's water in front and land under it) `[[x1, y1, x2, y2, need, avoid], ...]`, each rule's area from its centre facing north and the tiles it needs all of and may have none of, "w" water tiles, "g" ground tiles, "" none (the build cursor colours each tile red or green); `ms` its own mining sound (J11: the prototype's `mining_sound`, which the bridge's data stage lists in its `zenith-mining-sounds` mod-data), the file of its first variation from the data folder without the variation's number and extension (`"core/sound/axe-mining-stone"`), what each swing of the character's hand plays (without one, Factorio's default: trees' wood, everything else the ore sound); `ids` where Alt-mode draws its own icon, `[shift x, shift y, scale]` (its `icon_draw_specification`, tiles from its centre, y south; only when not the default `{0, 0}`, 1, and only for those with an Alt-mode icon: crafters, drills, labs, beacons, inserters, loaders, splitters, chests; the client multiplies its icon size by the scale); `isq` the rows of small icons Alt-mode draws for its inventories (K1, K2: its `icons_positioning`, one IconSequencePositioning each) `[[kind, shift x, shift y, scale, icons a row, rows, separation, first row's lift], ...]`, kind `"m"` its modules, `"l"` a lab's science packs, `"a"` an ammo turret's ammo, `"f"` a locomotive's fuel, `"c"` a cargo wagon's load (one row of four along it, Zenith's own: 2.1 lists none) (Factorio's `shift`, `scale`, `max_icons_per_row`, `max_icon_rows`, `separation_multiplier`, `multi_row_initial_height_modifier`; a machine with module slots and no `icons_positioning` gets Factorio's documented defaults for its modules: `{0, 0.7}`, 0.5, its selection box's width / 0.75 and / 1.5, 1.1, -0.1, and so does an ammo turret or a locomotive without one for its ammo or fuel: in 2.1's data only the gun turret, `{0, -0.25}`, and the locomotive, `{0, 0.3}` three a row, list theirs); `rsd` its own repair sound the same way (K13: the prototype's `repair_sound`, from the same mod-data; stone walls and furnaces `"base/sound/manual-repair-simple"`), what plays while a repair pack mends it (without one, Factorio's `default_manual_repair`, `"core/sound/manual-repair-advanced"`); `os`, `cs` its window's own open and close sounds (v032-open-sounds: the prototype's `open_sound`, `close_sound`, from the same mod-data, entities only) as `[the file of the first variation without its number and extension, volume x 100]` (`["base/sound/open-close/inserter-open", 60]`), what plays as its window opens and closes; and on the message itself, both optional (an older bridge sends neither, the client then plays nothing), `ou` `[open, close]` Factorio's UtilitySounds `machine_gui_open` / `machine_gui_close` the same way (0 for one missing), which the client plays for an entity with none, and `og` `[open, close]` the entity-ghost prototype's own, a ghost's window's; `bd`, `md`, `rd` its own `build_sound`, `mined_sound`, `rotated_sound` the same way (v032-snd-w3, from the same mod-data: Space Age's plants' `build-organic`, trees' `tree-mined`, fish, stone furnaces' bricks, the ghosts' `deconstruct-ghost`), what building, mining out and turning it plays instead of the utility sound of its size class; `vs` a vehicle's `[engine start, stop, no fuel, brakes, brake speed x 1000]` (its working sound's `activate_sound`, `deactivate_sound`, its `sound_no_fuel`, the play-sound of its `stop_trigger` and `stop_trigger_speed` in tiles a tick x 1000), each sound or 0; and on the message, each optional (an older bridge sends none: the client's defaults and size rule then): `gb` the entity-ghost's build sounds by size `[small, medium, large, huge]` (`build_sound`, `medium_build_sound`, `large_build_sound`, `huge_build_sound`, each sound or 0), `ua` UtilityConstants' `[small_area_size, medium_area_size, large_area_size, huge_area_size]` (an entity's tile area below each plays that class, else behemoth: `[1.5, 6.5, 15, 26]` in 2.1) and `ba` `[small_blueprint_area_size, medium_, large_]` (`[50, 200, 400]`), `tsd` the tiles' `[[tile id, build small, build medium, build large, mined], ...]` (a TileBuildSound's three, or one Sound for all three; each sound or 0), `cu` `{capsule item: sound}` for use-on-self capsules, the play-sound of their action (raw fish's `base/sound/eat`); `air` `[take-off speed, full-height speed, height, twin]` on a mod's vehicle that flies, one whose collision mask has none of the layers buildings, trees, water and players are on (a legged one: neither have its legs'): the speed (tiles a tick) the mod AircraftRealism puts it in the air at and back on the ground under, the speed that mod's shadow has moved all the way off at, the height its prototype gives (tiles, a spider vehicle's `height`), and the prototype id of the car that takes its place on the ground; each 0 when not known. The client works the height it draws the plane at out of these and its places in `mv` (`planes.gd`); a client that doesn't know it leaves it out, and without it (an older bridge) planes stay on the ground. The list is sent again when a map setting changes a take-off speed; `spd`, `low`, `epm`, `ept` on worker robots (`logistic-robot`, `construction-robot`): flight speed (tiles a tick), low-energy speed multiplier (`speed_multiplier_when_out_of_energy`), `energy_per_move` (J/tile) and `energy_per_tick` (J/tick). Entries with only an overlay have 0 reaches. The list is split into parts of about 30,000 bytes of records (with Space Age the whole message was 84 KB, over UDP's 65,507-byte datagram, and never arrived); `ou`, `og`, `gb`, `ua`, `ba`, `tsd`, `cu` ride on part 1 only, and the client joins the parts into one message before using any (`parts_join.gd`). A client before it takes each part as a whole `eprops`: reaches and overlays all arrive (they add up), but entities' mining/repair sounds keep only the last part's. Right after `ready` |
| `iuse` | R | `part`, `parts`, `l`: `[[item, kind, ...], ...]`: what items do besides building their entity. `"t"` tiles: `[item, "t", tile, other direction's tile or "", [tile ids it may go on]]` (from `place_as_tile_result`'s condition, `invert` and `tile_condition`); `"c"` capsules: `[item, "c", action type ("throw", "destroy-cliffs", "use-on-self", ...), range, radius, cooldown in ticks]`; `"r"` rail planners: `[item, "r", support entity or "", elevated rails allowed (0/1, the force's rail_planner_allow_elevated_rails)]`; `"b"` belts: `[item, "b", their underground belt's item]` (`related_underground_belt`); `"p"` pipes: `[item, "p", their pipe-to-ground's item]`; `"m"` modules: `[item, "m", module category]` (clicked on a building or ghost they go in or are asked for, `modreq`); `"h"` repair tools: `[item, "h", speed (health a unit of durability mends), durability at normal quality]` (K13: held, the left button on a damaged building sends `repair`). Right after `eprops` |
| `chunk` | R | `cx`, `cy`, `tiles` (run-length `[id, count, ...]`, row by row, 1024 tiles), `parts`, and `rs`, `rv`, `n`: the surface index, the chunk's change count (raised by every build, mine, rotation, death, tile change and generation in it, from events; raised to the tick of the change, never less than one more, so two plays of one save don't give a chunk the same count and the client's disk copy of the other play can't match: `f3d-rev-ticks` map setting, off counts by one as before) and how many entities it holds (remnants aside; on a space platform plus 4096 for each empty tile, as lost foundation raises no event), for the client's chunk cache: the client only gives it back. Or `none: true` if the chunk isn't generated yet, or the client's force has not explored it ("Explored ground"): it is sent once it is. Or `rs`, `same`: the chunk is unchanged since the copy the client offered (`sub` h, with that `rv` and `n`): nothing else is sent, the client draws its copy (its `chunk`, `ents` and `dec` as they came) |
| `kept` | R | `rs`, `l`: `[cx, cy, rv, n, ...]`: chunks that left the client's `sub` (hello `lv`), told a tick or a few later: the change count and entity count its copy of each now matches (`rv`, `n` as `chunk` carries them), so it may offer them in a later `sub` `h` and be answered `same`, even when things were built there while it was subscribed (its copy got those as `add`, `del`, `upd` and `tiles`). Only for a chunk that was sent and not queued again when it left, unchanged since (no event in it), and whose entities number what the bridge last counted there; up to 16 counted a tick, under the chunks' share of the work budget. An older client ignores it (it doesn't say `lv`) |
| `ents` | R | `cx`, `cy`, `part`, `parts`, `e`: entity records. Replaces the chunk's entities. For a hello with `tv` a tree's record carries `extra.tv`, its own look in one number: picture from 0 (bits 0-4), colour of the prototype's `colors` from 0 (5-12), leaves lost 0-15 (13-16, `tree_stage_index` as a share of its most: 15 is bare), greyed 0-15 (17-20, `tree_gray_stage_index`). Trees change without an event: `tv` says so. Trees without colours (dead ones) have none, and a client without `tv` picks picture and colour by the place. Powered lamps carry lightweight snapshot hints `extra.lp` (bit 0 powered/connected, bit 1 Always on; omitted when unpowered/unplugged/disabled) and optional `extra.lc` (`0xRRGGBB` when non-white) so lamps past `focus.r` still light at night; rail signals and chain signals carry `extra.sg` (`1` green, `2` yellow, `3` red, `4` blue) so distant signals keep their colour and glow, and `extra.el = 1` when on elevated rails (`rail_layer`; the client stands them at the elevated track's height); live `st` (`l`, `lc`, `ao`) overrides hints inside `focus.r` |
| `steps` | R | `part`, `parts`, and in each part a slice of: `s` the sounds `[[prefix or [files], volume x 100, variations], ...]`, numbered from 1 across all parts (a prefix like `"base/sound/walking/grass"` names the files `prefix-1.ogg` to `prefix-<variations>.ogg`, or `prefix.ogg` for one; a mod's files that aren't numbered so come as their list, `["my-mod/sound/a.ogg", ...]`; the volume is the first variation's; a sound that carries less or more far than usual or is limited adds `, reach x 100, most at once (0 no limit), 1 when the rest are dropped`); `tl` `[[tile id, sound], ...]` every tile, 0 for one without a walking sound (walked on in silence: deep water, lava, empty space); `el` `[[proto id, sound], ...]` the rails and resources that have one; `dl` `[[decorative id, sound], ...]` the decoratives that have one (ids as `dprotos` gives them, sent whether or not the client has `dc`); `al` `[[item id, steps sound, moving sound], ...]` armours with a `steps_sound` or `moving_sound` (0 none); `u` `[metal walking sound, heat pipe walking sound]` (utility sounds: belts and heat pipes; in part 1); `nv` `[activate sound, deactivate sound]` (the night vision equipment's own, 0 none; in part 1; the client plays them as night vision turns on and off); `xl` `[[proto id, code, sound, code, sound, ...], ...]` an entity's event sounds, only those it has: `ws` working sound, `wi` idle, `wa` activate, `wd` deactivate, `op`/`cl` a gate or roboport door opening/closing, `rd` a logistic chest's hatch, `do`/`ds` a wagon's doors opening/opened, `dc`/`dt` closing/closed, `ch` robot charging, `rp` repairing, `dy` dying, `dx` its dying explosion's splash, `wc` warcry, `at` starting to attack, `as` its attack, `pr`/`pd`/`fo` a turret or worm preparing/prepared/folding, `rt` rotating, `ro`/`hr` a demolisher's roar/hurt roar, `lg` a leg coming down, `ax`/`ay` agricultural tower arm extending/stopped, `cx`/`cy` turning/stopped, `gx`/`gy` grappler/stopped, `pl` planting, `hv` harvesting, `ae`/`ar` asteroid collector arm out/back, `mu` munch, `de` deposit, `pa`/`pc` a pump's arm swinging/clamping, `ti` wheels over a rail tie, `te` over one of an elevated rail, `pv` a turret's prepared_alternative_sound with its chance `pw` x 1000, `dr` a drill's drilling_sound and `dm`, `dn` its moving_sound and the stop, with the ticks `da` and `db` the drilling is heard between, `dw` its head moves on at and `dl` of the whole round, `el` on elevated rail, `ho`/`hc` a cargo hatch opening/closing; and plain numbers, `td` the tiles between ties x 10, `ts` the speed a wagon must have over them in tiles a tick x 1000, `rx` a demolisher's chance to roar each tick in millionths, `wm` the working sound's `max_sounds_per_prototype` and `wp` its chance to start each tick in millionths (a call or chirp; without it the sound loops); `nl` `[[prototype name, working sound, activate sound], ...]` fires, clouds, beams, streams and projectiles (0 none); `tm` `[[tile id, driving sound, mech armour landing sound], ...]`; `af` `[[item id, take-off, flight, landing], ...]` armours that fly. `ac` `[[proto id, frames, speed a tick x 1000, frame, sound, directions, ...], ...]` a machine's sound accents by the animation they go by (`directions`: 1 north, 2 east, 4 south, 8 west, 0 all); `ap` and `at` `[[proto id or tile id, sound, radius x 10, least, most, sounds for each x 1000, average pause in seconds x 10, darkness threshold x 100 (0 none, below 0 a day sound)], ...]` what trees and plants, and tiles, sound like around the listener. `xl`, `nl`, `tm`, `af`, `ac`, `ap` and `at` are optional: an older bridge sends none, an older client ignores them. The character's steps from Factorio's own prototypes (each one's `walking_sound`), which the runtime can't read: the bridge's data stage lists them in its `zenith-step-sounds` mod-data (step_sounds.lua). Parts of about 3 kB at most, the sounds before the names. Right after `eprops`, and again with every handshake (a full resync, a reconnect); a bridge whose data stage couldn't make the list, or an older one, sends none and the client uses its own table. The client takes a list once its last part is in, and forgets it on a `welcome` |
| `smk` | R | Smoke from the prototypes (scripts/smoke_data.lua), for a client whose hello says `smk` 1. After `steps`, in parts (`part`, `parts`), each with a slice of these lists, whose records are numbered from 1 across all parts. Whole numbers: tiles, scales and colours x 1000, speeds (tiles a tick) x 100000, durations in ticks. `an` animations: `[file ("base/graphics/..."), width, height, frames, frames a line, frames a tick x 1000, scale, shift x, shift y, r, g, b, a, 1 for a glow, x, y]`. `sm` trivial-smokes: `[duration, fade in, fade away, spread, start scale, end scale, r, g, b, a, 1 when wind moves it, slowing, animation (0 none), 1 with a glow]`; colours are premultiplied, as Factorio's are. `e` machines: `[proto id, [[smoke, frequency, north x, y, east x, y, south x, y, west x, y, deviation x, y, height, vertical speed, its deviation, vertical slowdown], ...]]`. `wp` machines whose smoke is a picture of their own (a chemical plant): `[proto id]`. `vs` standing effects (StatelessVisualisation), an object with what differs from the defaults: `a` `[[animation of each layer, ...] for each variation]`, `n` count from and to, `o` offset x, y and z from and to, `s` scale from and to, `p` period, `po` tick offset, `pr` probability, `be` begin scale, end scale, spread, `f` fade in and out (parts of the life), `v` speed x, y and z from and to, `d` slowing x, y and z, `w` 1 moved by wind, `g` 1 lies on the ground, `ps` positions `[x, y, ...]`, `u` nested ones. `v` entities with them: `[proto id, [[effect, ...] for each variation], 1 when hidden under a building]`; `dv` decoratives: `[decorative id, [[effect, ...], ...]]`; `wk` a mod machine's fire and smoke while it works (`working_visualisations`, only a mod's own glowing or smoke pictures; optional, a client without it ignores it): `[proto id, [effect, ...]]`. Without `part`, every two seconds at most (less often at a higher rate level): `ld` `[unit, load in hundredths, ...]` for generators near the player whose load changed by a twentieth, began or ended, -1 for one that is gone or no longer near; `w` `[wind orientation x 1000, wind speed x 100000]` when it changed. After a `resync` both come again, with `all` 1: `ld` (empty when there is none) is every generator near, and any other load the client has is forgotten |
| `names` | R | `part`, `parts`, `l`: `[[kind, name, localised name], ...]` (kinds item, entity, fluid, recipe, tile), at the handshake after `phist`: what a thing is called where that isn't the locale's text for its inner name (`["entity", "tree-02-red", ["entity-name.tree-red"]]`; a LocalisedString or a plain string, put into the client's language there). Effects and corpses are left out, and a text of 4000 bytes or more; parts of about 6000 bytes, each good by itself. The client forgets them at the welcome of another game. Older clients ignore it |
| `phist` | R | `part`, `parts`, `l`: `[[created, [changed, ...], kind, [names...]], ...]` (QOL E5): where prototypes come from, for tooltips' "Base mod › Space Age" (Factorio's Interface setting "Show mod owners in tooltips"): the mod that made each one and those that changed it, in order (`prototypes.get_history`), for kinds `item`, `entity`, `fluid`, `recipe`, `technology`, `tile`; one row per history and kind (a long one in several). The base mod's own unchanged prototypes are left out (no line). Parts of about 3 kB (one with an empty `l` when nothing is listed, a game of the base mod alone); with the handshake, right after `iuse`. A bridge on a Factorio without the API sends none |
| `mshort` | R | `part`, `parts`, `s`, `hk`: mods' own shortcut buttons and hotkeys, from the prototypes (mod_shortcuts.lua), once in the handshake; one part with both empty when no mod has any. `s`: `[[name, action, item or "", technology or "", toggleable 0/1, title, control or ""], ...]` in Factorio's order: `action` as the prototype has it (`lua`, `spawn-item`, `toggle-alt-mode`...), `item` what `spawn-item` puts in the hand, `technology` what must be researched first, `title` a LocalisedString, `control` the hotkey or Factorio control whose key its tooltip names. `hk`: `[[name, default keys, linked control or "", title], ...]`, a mod's together: the keys as the prototype writes them (`CONTROL + SHIFT + G`, `""` for none), because the ones a player set are in no API. Left out: the base game's, the built-in mods', the bridge's own, hidden and disabled ones. No script can press either: the client says "Use in Factorio (Ctrl+F9)" where it can't do the same itself |
| `mshst` | | `l`: `[[name, available 0/1, switched on 0/1], ...]`: a mod's `lua` shortcuts as Factorio has them for the real player the bridge plays; when it changed (looked at once a second) and every 10 s; `[]` once the player has left; never sent without a real player |
| `goal` | | `text`, `lv`, `cp`?: the scenario's goal, which Factorio shows at the top left (`LuaPlayer.get_goal_description`) for the real player the bridge plays: a LocalisedString, `""` once there is none (also for a text over 8000 bytes). `lv` and `cp` are `script.level`'s `level_name` and `campaign_name`: a scenario's own texts stand beside it, not with the mods'. When it changed (looked at once a second) and every 10 s; never sent while no goal was set or without a real player. An older client ignores it |
| `dprotos` | R | `part`, `parts`, `l`: `[[id, name], ...]`: decorative prototypes (grass, flowers, small rocks), only for a client with `dc`; in the handshake before `ready`, or when it turns `dc` on |
| `dec` | R | `cx`, `cy`, `part`, `parts`, `l`: `[decorative id, x, y, amount, ...]`, x and y the tile within the chunk (0-31), amount 1-255 how many pieces of it lie on that tile (Factorio puts each somewhere on the tile and draws one of its pictures; where and which isn't told, so the client decides both by the place). After the chunk's `ents`, for a client with `dc`; replaces the chunk's decoratives (an empty list clears them). Sent again within half a second when tiles are placed or mined in the chunk, something is built in it (both remove decoratives; nothing says which) or a blast cleared some (`/f3d-perf blast_ground`), and with the chunk's periodic refresh, which also picks up `destroy_decoratives` by other mods. For a client whose hello says `dd`, a chunk's `dec` comes only while the chunk's middle is within `dd` + 64 tiles of the middle of the client's square (`sub` o; the focus for a list), and a chunk left out gets it once the square's middle brings it inside or `dd` grows; a `same` answer for a chunk the client got no `dec` for brings its `dec` (`/f3d-perf dec_distance`) |
| `tv` | R | `cx`, `cy`, `b`: a bit for each of the chunk's eight bands of four rows of tiles, the northernmost bit 0, `l`: `[x, y (1/256 tile, in the chunk), leaves lost + 16 * greyed (each 0-15), ...]`. How the trees in those bands look now, for a client whose hello says `tv`: the listed ones so, all others whole. Pollution and fire change trees without an event, so the bridge looks at each chunk's in turn and says what changed, a chunk at most every two minutes and all together at most 1,800 an hour; the chunk's change count goes up with it, and the client keeps the message with its copy, as `upd`. After a fire all eight bands come, changed or not |
| `crp` | R | `cx`, `cy`, `l`: `[corpse prototype id, prototype id of what died, x, y (1/256 tile), direction 0-15, graphics variation, ...]`. The tree stumps and dead enemies lying in a chunk, at most 256, for a client whose hello says `cx` 1 (map setting `f3d-corpses-streamed` off: none). After the chunk's snapshot (or its `same`), read in slices, only when it differs from the last one sent for that chunk; replaces it (an empty list clears it). A chunk that leaves the client's square is forgotten on both sides, and told again after its next snapshot or `same` (an empty list too where something had been told and nothing lies there now). After a `resync` every chunk's is told again whatever it holds: the listed chunks' at once, the others' at their turn in the slow look, as the client can't know that one was lost. Again within half a second when a tree is felled, 5 s when an enemy dies, but one to five seconds after the last one (longer the more lies there), and on the chunk's turn in the slow look, which sees those Factorio took away (after 15 minutes, or built over: neither raises an event). The map setting turned off: an empty one for each chunk told. An empty list carries `off`: 0 nothing lies there, so the client also takes away the corpses it laid itself that this chunk's list had held (the last one built over), 1 the setting is off, and the client's own stay; without `off` (an older bridge) they stay. How long one has lain isn't told. The client leaves out one it laid itself, and takes that one away when a later list, under 192 long, lacks it (built over) |
| `add` / `upd` | R | `e`: one entity record |
| `del` | R | `u`, `p`, `x`, `y`, optional `by` (v032-snd-w3): `"p"` a player mined it (`on_player_mined_entity`, or another Zenith player's character), `"r"` a robot (`on_robot_mined_entity`); without it, anything else (a death, a script, the bridge's own). The client plays a robot's `deconstruct_robot` and another player's mining near it |
| `mnd` | | `u`, `p`, `x`, `y` (as `del`'s; `p` 0 for an item on the ground, with `gi` 1), `g` (1: the entity is gone, 0: still there, ore mined a unit at a time), `l`: `[[item, count], ...]`: what the character got (its main, gun, ammo and trash inventories before and after, the entity's own products first, at most 8): the tick the character's hand-mining finishes, outside the reliable outbox, so the client can take the entity away and fly the items to the character before the `del` comes through the chunk snapshots ahead of it (J20, puppet.lua; `/f3d-perf mined_now`); also each belt or pipe a build of the character's mines with it (M2: the run between an underground pair, `build`), the inventory then sent once after them. The inventory (`inv`, `slots`) is sent at once too. An older client ignores it |
| `pku` | | `k` the tick, `l`: `[[item, count, x, y, lane key, unique id, left, item id], ...]` (at most 32): what F (`pickup`) took that tick, nearest first: the item's name and id (`iprotos`), how many the character got, where it was on tick `k` (1/256 tile; on a belt where the game had it, `get_line_item_position`), its lane (`bs`'s key: the belt's unit number x 8 + line index) and its unique id on the lane (both 0 for an item on the ground), and how many stayed (0: gone; more when the inventory took part of a stack). Sent the tick the character took it, outside the reliable outbox (puppet.lua, issue #18): the client hides an item taken off the ground, takes one off its simulated belt on that tick by the inserters' take (an `ie` pick with no inserter: the item of that kind nearest where the game had it), and flies them to the character. The lanes taken from are also read in full in the next `bs` update (`/f3d-perf put_lanes`), and the inventory and slots are sent at once (at most every 6 ticks while F keeps taking). An older client ignores it |
| `tiles` | R | `l`: `[x, y, tile id, ...]` in whole tiles, a message to a chunk; it comes after a snapshot of that chunk still being read or waiting to be sent |
| `st` | R | `l`: `[unit, state, ...]`: machines that started or stopped working (1 working, also at low power: a brownout keeps them running, slowed, `/f3d-perf st_low_power`, off: only `working`; 0 not); for rail and chain signals their colour (1 green, 2 yellow, 3 red, 4 blue: a chain signal with only some exits open), accumulators 1 charging, 2 discharging, 0 neither, power switches 1 on, 0 off, train stops what their two lights show (0 none: on no rail, `not_connected_to_rail`; 1 free; 2 a train on its way, `trains_count` above 0; 3 a train standing there, `get_stopped_train`; 4 switched off by the circuit network, also with a train standing there; the client blinks them, no message a blink), rocket silos 1 building a rocket, 2 lights blinking and doors opening, 3 the rocket rising, 4 up (ready, launching, flying), 5 doors closing (`rocket_silo_status`), gates 0 closed, 1 opening, 2 opened, 3 closing (`LuaEntity.is_opening` / `is_closing` / `is_opened`; only those within 64 tiles of the focus, read every 3 ticks and sent on the priority lane when they change, all again every 300 ticks; `/f3d-perf gate_state off` sends none, and a client then guesses from the movers near; added in protocol as it was, no bump: an older client draws a gate from its guess and ignores the state), splitters and lane splitters 1 while items pass through them (what their lanes hold changed since the last check), belts and loaders 5 switched off by the circuit or logistic network, 0 running again (only those: a belt never mentioned runs; belt_switch.lua watches the ones with a wire or a logistic condition, every 30 ticks at most, and tells those off again every 10 s) `lc`, optional (K10): `[unit, colour, ...]`, the colour a lit lamp shows, `0xRRGGBB`, or -1 for white (Factorio's plain light, which the client draws warm): its circuit network's colour signals while Use colors is on (`LuaLampControlBehavior.color`), else the colour set in its window (`LuaEntity.color`). The client forgets a lamp's colour with each state it gets for it, so the colour comes in the same message as every state sent for a lamp that shows one, and otherwise only when it changes; only lit lamps are read (a message may then have an empty `l`). `ao`, optional (K20): `[unit, 1 or 0, ...]`, whether a lit lamp is set to Always on (`LuaEntity.always_on`, the checkbox in its window), sent as `lc` is: 1 with every state sent for such a lamp, 1 or 0 when it changes, forgotten by the client with each state. The client lights a lamp only when it is dark unless it has `ao` 1 (a lamp whose state it no longer hears must not stay lit into the day). A lamp is 1 while its status is `working` or `low_power` (`st_low_power`; by day a plain one is `turned_off_during_daytime`, 0); should 2.1 report an always-on lamp `turned_off_during_daytime` by day, the bridge counts it as 1 |
| `mst` | R | What each machine near is doing and how fast it runs, for a client whose hello says `mst` (machine_state.lua; `/f3d-perf machine_state off` sends none; also needs `states_near`): `l`: `[unit, value, ...]`, value = status + 256 * second byte ([Machine status and speed](#machine-status-and-speed-mst)). On change only, beside `st`, which stays as it is. The client keeps each unit's value until its `del`, a new world or the next `mst` naming it |
| `inv` | R | `l`: `[[item, count], ...]`, sent when it changes |
| `recipes` | R | `l`: hand-craftable recipe names, sent when they change. A list over about 30 KB (overhaul mods) comes in several messages with `part` and `parts`, the client putting them together; a shorter one has neither |
| `slots` | R | `l`: `{role: [slot, ...]}` for the character's inventories it has (`main`, `guns`, `ammo`, `armor`, `trash`), every slot in order; a slot is `[item, count]`, `[item, count, quality]` (not normal quality), `[item, count, quality, freshness]` for an item that spoils (freshness in thousandths, 1000 fresh; quality then always given), `[item, count, quality, freshness or -1, durability]` for a tool whose top one is worn or a part-used magazine (`/f3d-perf magazine_bars`; K13: a repair pack, a science pack taken out of a lab; durability left in thousandths of its full durability at its quality, 0-999; -1 freshness: it doesn't spoil), or `0` when empty. Machine screens' `slots` use the same form. Sent when anything changes (checked twice a second) and right after `move` or `sort`. `fl`: `[[slot, item], ...]`, the main inventory's slot filters, when it has any. `ic`: `[[slot, [[signal type, name], ...]], ...]`, the icons of the main inventory's blueprints, books and planners that have any (`preview_icons`, in order), which Factorio draws over the item; an upgrade planner without any comes with what it upgrades to (its mappers' `to`, each once, up to four: `get_mapper`; Q3x, `/f3d-perf upgrade_to_icons`) as `[slot, [[type, name], ...], 1]`, the third element marking them as its targets (`--upgrade-icons=old` ignores those) |
| `qb` | R | `p` (page), `sel` (the slot `qb_sel` chose, or 0) and `held` (its item or `""`): no client reads these two, `l`: 100 item names, `""` when empty, `lq`? (`[[i, quality], ...]`: the slots whose pin names a quality; absent: none), `rec`? (I3): the slots holding a library record, `[{i, src, path \| ix, item, label, ic}, ...]` as `qb_set`'s `rec` with its slot `i` (absent: none; a record slot's `l` entry is `""`). Sent at the handshake and after each quickbar command; in single-player the quickbar is the player's own (`get_quick_bar_slot`; a record slot there of a library the mod reads comes as `src` `game` / `player`), also resent when it changes in the Factorio window |
| `clog` | R | `on` (1/0), `trash` (1/0), `l` (requests `[[item, min, max (-1 none), quality?, comparator?], ...]`, every active section's), `sec` (its logistic sections one by one, as the hub's `sec`: `[{i, g, on, m, man, n, f}, ...]`; edited with `set_section` `u: 0`), `lgs` (the force's logistic group names), `del`? (`[[item, count, quality?], ...]`), `pick`? (`[[item, count, quality?], ...]`): the character's logistic requests, at the handshake and when they change |
| `lgd` | R | `lgd`: `{group: [member_count, [preview_item, ...]]}` (at most 50 groups, 4 items each), answering `lg_info` |
| `ccol` | R | `c`: the character's colour `[r, g, b]` in 0-255, at the handshake and when it changes |
| `planet` | R | `name` (`space` on a platform), `props` (surface properties: `gravity`, `pressure`, `magnetic-field`, `solar-power`, ...), `day` (ticks per day), `always` (1/0), `mb` (minimum brightness), `sol` (solar power multiplier), `dusk`, `evening`, `morning`, `dawn` (thousandths), `heat` (`[[entity proto id, heating radius], ...]`), `nb` (the buildable entities this surface's conditions forbid, see "Space Age's screens"), `ic`? (1: Factorio checks no conditions on this surface, `ignore_surface_conditions`): at the handshake and on every surface change; see "Planets" |
| `gl` |  | `u`, `lk` (`rl`, `rg` or `stops`), `l`, `part`?, `parts`?: a list too long to go inside the window's `gui` state, sent ahead of it and left out of it |
| `rmap` | R | `lk` (`cm` or `sc`), `l`: `[[key, value], ...]` (`cm`: one row a machine), `part`?, `parts`?: `rdet`'s map when it is too long to ride on it, sent after the list |
| long lists |  | `recipes`, `bpl`, `pl`, `perms`, `gl`, `rmap`: over about 30 KB they come in several messages with `part` and `parts`; a shorter list has neither, as before. `perms` then may repeat a group's row (500 names a row) |
| `rdet` | R | `part`, `parts`, `hc`? (character hand-crafting category names), `cm`? (map of crafting category to sorted entity names on `part` 1), `sc`? (on `part` 1: `{recipe: [[property, min, max], ...]}`, the surface conditions of the listed recipes that have any; see "Space Age's screens"), `l`: `[[name, energy (s), categories, group, group order, subgroup, subgroup order, order, ingredients, products, detail?], ...]` for every enabled visible recipe; ingredients and products are `[[type, name, amount], ...]` (products' amount is the expected amount: chances, ranges and `extra_count_fraction` averaged, `scripts/products.lua`); `detail`, only when a product comes with a chance or a range: `[[chance, lowest, highest, extra?], ...]`, one a product (`[0.007, 1, 1]`: "0.7% × Uranium-235"); `extra` is the chance of one item more, which `highest` counts (`[1, 0, 1, 0.5]`: a recycled gear wheel's plate). At the handshake and when research changes the list |
| `craftable` | R | `l`: `[[recipe, count], ...]`: how many the character could craft now, non-zero only. Sent when it changes |
| `techs` | R | `part`, `parts`, `l`: `[[name, order, prerequisites, ingredients [[name, amount], ...], unit count, seconds per unit, state, trigger, effects, level, max level, trigger detail, saved progress, count formula, essential], ...]`; state 0 locked, 1 available, 2 researched; trigger is how a technology without science packs is unlocked (`craft-item`, `mine-entity`, ...) or `""`; effects `[[type, recipe or modifier target, value], ...]` (`unlock-recipe` with the recipe, bonuses with their modifier); max level -1 for infinite technologies (the level is the one being researched); trigger detail `[type, item or entity, count]` or `[]`; saved progress in thousandths (a stopped research's); the count formula of infinite technologies or `""`; essential 1 for the technologies Factorio's "Show only essential technologies" keeps, else 0; a 16th value, only when some were, says how many effects were left out to keep a record under 30 KB (a recycling technology with thousands of modded recipes). Each message's records stay under 40 KB, so one block of technologies may take several messages: `parts` counts the messages sent and still to come, and only the last message's `part` reaches it. Older mods sent the first 8 or 14 values. Hidden technologies and disabled ones that aren't shown are left out. At the handshake, when research finishes or is undone, and when the current research is stopped (`research_cancel`: its saved progress) |
| `rdone` | R | Research finished (`on_research_finished`, the character's force only): `tick`, the tick they finished in, and `l`: `[[technology, level], ...]`, every one that finished in that tick, in order; level is the level just done for a technology of several (infinite ones and other levelled ones; LuaTechnology's `level` is already the next by then, unless it was the last), 0 for a technology of one level. At most 100 are named; `n`, only when more finished, says how many were left out (a `/cheat` researching everything). One message a tick, sent with the next flush; an `rs` follows the tick after. The client plays Factorio's `research_completed` sound once a message (Factorio plays it once when several finish on the same tick), writes "<icon> <name> researched." in the console for each, and the research panel says the last one finished until the next research starts |
| `guns` | R | `sel` (selected gun slot, 1-based), `l`: `[[gun, ammo, magazines, rounds, magazine size], ...]` one per gun slot, `""` and 0 when empty; rounds are what is left in the magazine in use (`LuaItemStack.ammo`) and the size is the ammo's `magazine_size`, for the ammo slot's green bar (older mods send only the first three). Sent when it changes (so after each shot while firing). While the character sits in a car, tank or spidertron with guns, the list is the vehicle's (its prototype's `indexed_guns` in slot order, each over its slot of `car_ammo` / `spider_ammo`), `sel` is the vehicle's `selected_gun_index` and `v` is the vehicle's unit number (N3; absent on foot); `gun` then picks the vehicle's gun |
| `me` | | `csi` (only while the remote view shows another surface: the index of the surface the character is on), `u`, `x`, `y`, `d`, `w` (walking), `hp`, `q` (crafting queue), `mhp` (max health), `sh` (1 while firing), and while mining `m` (0–100), `mx`, `my`. While repairing with a repair pack (K13, `repair`), `rp` = 1 and `rx`, `ry`, the mended entity's position (1/256 tiles): the client swings the character's tool and plays the repair sound there. While walking at an angle, `a` (the `walk` command's, thousandths of a turn): the client draws the character along it rather than along the zig-zag. In a vehicle but not its driver (a second seat or a wagon), `pas` = 1 (the keys drive nothing). In a vehicle, `v` (its unit number), `vs` (its speed in thousandths of a tile per tick, negative in reverse), optional `vo` (Q15: vehicle orientation in thousandths of a turn clockwise from north, 0–999), and `x`, `y` are the vehicle's. With shields in the armour, `sd` and `msd` (its shield and most shield, whole points). Flying in mech armour (Space Age; `LuaControl.is_flying`), `fl` = 1 and `fh`, its `flight_height` in thousandths of a tile; both left out on the ground: the client lifts the body by `fh` and draws take-off, hovering and landing. Inside a space platform's hub, `hub` (its unit number): the character can't walk, builds ghosts and opens the platform's buildings as from the remote view. Riding a rocket or cargo pod, `pod` (its unit), `ps` (`cargo_pod_state`: `awaiting_launch`, `ascending`, `surface_transition`, `descending`, `parking`...), `up` (1 leaving this surface, 0 arriving) and `gx`, `gy`: the ground point the flight is seen from (where it set off, or where it comes down); `x`, `y` are the pod's, which Factorio moves north of that point by its height. See "Riding to a platform" |
| `eq` | | `kind` (`char`: the armour's grid; `veh`: the grid of the vehicle the character has open or sits in), `u` (its owner's unit, 0 none), `w`, `h` (0 without a grid), `l`: `[[name, x, y, w, h, quality, energy (J), max energy, shield, max shield, ghost 0/1], ...]`, and with a grid `sh`, `msh` (shields), `bat`, `mbat` (energy in batteries, J), `gen` (power made, W), `mv` (movement bonus, thousandths), `inv` (inventory bonus), `mvon` (exoskeletons on), `nv` (powered night vision), `rb` (personal roboports on, when the owner can have them), `rp` (only with a roboport in the grid: `[max robots, charging spots, construction radius]` from the equipment prototypes, mods' too; an older bridge sends none and the client counts vanilla's two). Twice a second when it changed, at once after a command, at least every 5 s |
| `cinfo` | | The character tab: `craft`, `mine`, `run` (crafting, mining and running speed, thousandths of normal), `speed` (running speed now, thousandths of a tile per tick), `eqmv` (equipment's movement bonus, thousandths), `reach`, `build`, `rreach`, `pick`, `loot`, `drop` (distances, tenths of a tile), `invb` (bonus inventory slots), `eqinv` (slots from the worn armour: its own, more at higher quality, and its grid's), `slots` (main inventory size), `trash`, `hp` (max health), `hpb` (health bonus), `robots` (follower robot bonus); `mwf` (0/1, optional: whether the force may mine with fluid, `mining_with_fluid`, the "Uranium mining" research's effect; the build cursor's drill over uranium ore; absent counts as 1), `cde` (0/1, optional, Q5: whether `force.cliff_deconstruction_enabled` is true, cliff explosives researched). Once a second when it changed |
| `dead` | | `left` (ticks until the respawn; 0 waiting for the Respawn button), `x`, `y` (where it died): every half second while the client's character is dead. No `me` meanwhile; the respawned character is a new one, so a new `welcome` follows |
| `won` | R | The scenario is finished (`on_pre_scenario_finished`): `w` (0/1: won), `played` (`game.ticks_played`), `sa` (0/1: Space Age is active), `lv` (`script.level.level_name`, `freeplay` in a normal game: a client shows that scenario's own words, which the API can't read back). Once for each ending, to the clients connected then, every team's alike (the event names no force); not at a handshake. The game goes on by itself when nobody is connected to it in Factorio |
| `bonus` | | `l`: `[[kind, value, [item names]], ...]`: the bridge's force's bonuses that aren't zero, after `bonuses`. Kind is a LuaForce modifier (`inserter_stack_size_bonus`, `mining_drill_productivity_bonus`, `laboratory_speed_modifier`, `worker_robots_speed_modifier`, ...), `ammo_damage:<ammo category>`, `gun_speed:<ammo category>`, `turret_attack:<turret>`, or `recipe_productivity:<recipe>` (from `LuaRecipe.productivity_bonus`); the value as the API gives it (fractions for modifiers, counts for bonuses); the items (or recipe name for `recipe_productivity`) are the ones Factorio draws over that bonus |
| `perms` | | `me` (the permission group that counts for the client's character: its player's, the Default group for the bridge's own character; `""` when unknown, and from older bridges for the bridge's own character), optional `on` (0/1: whether the bridge enforces permission groups, map setting `f3d-enforce-permissions`; absent from a bridge that can't), `l`: `[[group name, [player names]], ...]` Factorio's permission groups, after `perms` |
| `wfacts` | | After `wfacts`, read over about 7 ticks with Space Age (`world_facts.lua`), and only once there is a character. With `m`: 1 first the mods, `part`, `parts`, `ml`: `[[name, version], ...]`, without the bridge. Then one with `tk` (`game.ticks_played`), `vis`? (planets the character is on or the force has built on), `un`? (space locations unlocked), `pf`? (platforms, without those being deleted), `rk`? (rockets launched), `rd`, `rt` (technologies researched, of those enabled; not the hidden ones and those without an end), `sp`? (`[[name, 1 / 0], ...]`: the science packs of all technologies in Factorio's order, 40 at most, and whether something was researched with each, a level of an endless technology too), `rc`? (the current research), `won`? (1 / 0; not there when a scenario other than free play has ended: Factorio doesn't say how). All of the character's force. A fact that can't be read isn't there; if the whole answer fails, none comes and Factorio's log has a line |
| `pl` | | `me` (the player the client plays, 0 for the bridge's own character), `u` (the client's character), `l`: `[[index, name, connected 0/1, r, g, b, character unit (0 none), surface, admin 0/1, afk ticks, tag, armour], ...]` every player of the game. `armour` is the item in the character's armour slot ("" none): the client draws that armour's look on the character (light armour plain, heavy and modular the level 2 look, power armour MK1/MK2 level 3, mech armour the mech); older mods leave it out. Once a second when it changed |
| `plp` | | `si` (the surface index), `l`: `[[player index, x, y, direction 0-15], ...]` the connected players but the client's own on the surface the client's world shows, positions in 1/256 tiles: the map and minimap draw them in their colour (from `pl`), with their names on the map. Once a second when someone moved half a tile or more, and every 10 s |
| `mv` | | `part`, `parts`, `l`: `[[unit, proto, x, y, orientation?], ...]`, every 2 ticks within the focus (`f3d-mover-interval`, longer at a `rate` level). `orientation` in thousandths of a turn: always for vehicles and rolling stock, for units (biters, spitters) when first seen and while they stand still (one that walks shows it by its steps), for nothing else. `p`, optional: ticks between updates, so the client draws movers far enough behind to glide over the whole gap. Delta-coded for a client that asks. Binary (kind 16) for a client whose hello says `bin`. Leaves out `logistic-robot` and `construction-robot` while `rb` is active |
| `rb` | | Worker robot legs & state for a client whose hello says `rb: 1` (robots.lua; `/f3d-perf robot_sim off` reverts to `mv`+`rc`): `part`, `parts`, `p` (heartbeat period, ticks), `sm` (thousandths of `1 + force.worker_robots_speed_modifier`), optional `snap: 1` (reset/snap), `u`: flat list of stride 11 (`[unit, proto, t0, sx, sy, tx, ty, nx, ny, ori, flags, ...]`: start `sx,sy` and target `tx,ty` at tick `t0` in 1/256 tile, optional leg-2 target or follow unit `nx,ny`, orientation thousandths `ori`, `flags`: bits `0..2` state `0=FLY_TARGET, 1=FLY_DIR, 2=HOVER, 3=ORBIT, 4=FOLLOW`, `8` cargo, `16` low energy, `32` has next, `64` next cargo, `128` working, `256` charging, `512` snap, `1024` returning to personal roboport, `2048` working at a repair), optional `g`: gone unit numbers. Binary (kind 23) for wire version 4+ |
| `bi` | | `part`, `parts`, `l`: `[unique id, item id, x, y, ...]` flat: every item on a belt within `f3d-detail-radius` (or the client's `bfar` `n`) of the focus, every `f3d-detail-interval` ticks (default 6). Parts of one update share `k`; an empty update means no items. `fx`, `fy` (1/256 tile) and `fr` (tiles), optional: the square the update covers, its centre and half side, where the client hands over to far lane icons: the update holds the items of every belt whose centre is less than `fr` from (`fx`, `fy`) in x and in y, and the client draws lane icons only for the belts outside. `p`, optional: ticks between updates (longer at a `rate` level, and on a big base, where an update is read over several ticks, a few milliseconds a tick: about half a second apart for 6,000 items): the client draws items about that far behind the game, so they glide evenly. `w`, optional: the work units the update's reading took, or would have needed when it was cut short for time (about 2 us each on the owner's PC; `w` / `p` a tick): Moving belt items' Automatic grows its cap only while a fifth more would fit its share of the tick and the cap is what stops the reading (`fr` under the client's `bfar` `n`), and shrinks it when the reading runs well over. Every position is where the item is on tick `k` (items read on earlier ticks of the update are carried on at the speed they moved), and an item read last time but not this time (it moved on to a belt read earlier, or was taken off) is carried on along its way for one update. Delta-coded for a client that asks (see "Delta-coded lists"). For a client whose hello says `bl`, only lanes that changed are sent: each lane (a belt's transport line) is checked by its item count and its front and back items' positions, and read and sent in full only when that differs from its last read, once more after a change (to see it settled), and every 64 updates; otherwise it is held. `ln`: `[lane key, count, ...]`, which lane each run of the part's items came from, in order (key = the belt's unit number × 8 + line index; key 0: an item carried on, in no lane), counts adding up to the part's items; each part also lists first, with count 0, the lanes read with nothing to send since the part before (a last part with no items may carry only those). `dl` (first part): lanes no longer read (out of the square, the belt gone). `st`, optional: `[unique id, size, ...]`, the part's items that are stacks of more than one (2-4: a stack inserter puts up to 4 in one place, one entry on the belt); the others are single items. A lane is checked by its item count too, so a stack an inserter takes part of is sent again. The client keeps the items of a lane not in an update where they are (a backed-up belt holds still), lets an item go when its lane is sent again without it, and drops a `dl` lane's items at once. A quiet lane (unchanged at its last three checks) is checked at most every 12 ticks. A client that says `bs` gets `bs` instead |
| `btrace` | | Dev-only immediate JSON, including during binary sessions. `/f3d-bs viewer on [radius]` through the admin command path subscribes this session for 360 ticks, renewed while displayed. The default half-width is 14 tiles around focus, clamped to 3–48. `off` stops the stream. `/f3d-bs viewer state` returns a JSON string in `cmdr.l[0]` with `flags`, `perf`, `tick`, `speed`. `/f3d-debug speed 1/60` sets one tick per second at nominal UPS. Each tick has `k`, `si`, `sp`, 1-based `part` of `parts`, `lost` (capped), `missing` (uncached geometry) and `rows` of `[lane key, reason, stack count or -1, kind, x0,y0,xm,ym,x1,y1]` in `bs.lm` units. Empty ticks are sent. At most 40 rows per part, 360 per tick or 1600 at speed ≤0.1. Ordered events on a lane can include multiple causes. Optional on `part == 1`: `fr_meta` (or `[]`: `{by_cause?, dc_total?, dc_reused?, dup_suppressed?, reads_avoided?, chains?}` where `by_cause` maps `cause_str -> [ev, uniq, dc, cached, dup, avoided, redun, cost_u]` and `chains` maps `key_str -> chain_str`, or `[]`) and `sp_bridge` (or `[]`: `{checks_avoided?, by_unit?}` where `by_unit` maps `unit_str -> [checks_avoided, reason_str]`, or `[]`). See `belt_logic_trace.gd` for reason codes. The stream never drives the simulation. |
| `bs` | | Belts for a client that simulates them (hello `bs`; belt_sim.lua, docs/BELT-SIM-PLAN.md), every `f3d-detail-interval` ticks (stretched by `rate` only at level 3, to 12 at most: rate.lua's own `bs` job; `/f3d-bs own_rate off` stretches them as `bi`), in parts sharing `k` (`part`, `parts`), every list flat and optional. `p`: ticks between updates. `w`: the work units the update took, first loads left out (Moving belt items' Automatic sizes the square by it). `ld`: 1 while lanes inside the square are still to load (Automatic waits meanwhile). `fx`, `fy` (1/256 tile), `fr` (tiles): every lane of every belt whose centre is less than `fr` from (`fx`, `fy`) in x and in y is loaded (has had its `lm` and `sl`) and simulated; the client hands over to far lane icons outside it (as `bi`'s); lanes a little outside it may be loaded too. With `/f3d-bs area trace` only the belts within the bridge's near square, those feeding them back to their origins and those they feed a few belts on are loaded: `fr` is then the near square at most, and the far lanes (`bfar`) leave out every belt loaded beyond it, so nothing is drawn twice. `lm`: lane meta, 12 integers a lane: `[key, kind, length, step, x0, y0, xm, ym, x1, y1, extra, next, ...]`: key = the belt's unit number × 8 + line index (1-8); kind 1 straight belt, 2 curve, 3 underground's visible half (lines 1-2), 4 an entrance's hidden line (3-4), 5 splitter input (1-4), 6 splitter output (5-8), 7 loader, 8 other (linked belt, an exit's unused lines 3-4); a lane splitter's lines 1-2 are 5 (its inputs) and 3-4 are 6 (its outputs); length: `line_length` in 1/256; step: the belt's speed in 1/256 a tick; x0..y1: where line positions 0 (the exit end), length / 2 and length (the entry end) are on the map (1/256 tile; `get_line_item_position`, which clamps the last a step short); extra: a splitter's input priority (0 none, 1 left, 2 right) + 3 × output priority + 9 × filter item id (or negative sentinel `-(1 + inp + 3 × out)` in `-9..-1` when the splitter uses a non-default quality/comparator filter or `"deconstruction"`, telling the client to use `MODE_OBSERVED` without an item filter; a client whose hello says `sf` gets an exact quality or comparator filter instead as `-(1 + inp + 3 × out + 9 × (mask + 256 × item id))`, -10 or less: bit i of `mask` (8 bits) set when the filter takes the welcome's `sfq`[i], item id 0 a quality-only filter; `"deconstruction"`, more than 8 qualities or none taken stay the sentinel; a plain filter is unchanged), for a `linked-belt` 1 when input else 0, else 0; next: the key items go on into when the game says so (an entrance's lines 1-2: its own 3-4; its lines 3-4: its exit's 1-2, the same side), else 0 (the client joins lanes by geometry); negative when the lane leads out of what is sent (the belt its own items go on into isn't loaded: outside the square; a splitter's output lanes each by their half's belt, an entrance's hidden lines by its exit): -1, or minus the key it goes on into when the game says so. A lane's `lm` is sent again, with its `sl` read on that tick, whenever its next changes: when the belt it feeds loads (no longer negative) and when that belt leaves (negative, in the update with that belt's `dl`); also when a lane is found told otherwise (`/f3d-bs lane_next`, on; off, as before: a belt leading out had every exit lane negative, and the next stayed negative once the belt it fed loaded). Until that lane comes the client holds the lane's front where its last `sl` had it: the line behind moves on only as far as each newer `sl` of the lane has its front item, and items ahead of that item run off (such lanes are checked on every update's own tick and sent whenever they changed, so the client's front is the game's at `k`; one whose items only moved on alike, or a packed one that moved on whole gaps, is sent as `ew` instead of `sl`). `ew`: `[key, tick, front unique id, its position, ...]`: a lane leading out whose items only moved on: its front item and where it was at `tick`, the client's new wall (its items are not set again). Sent with or before a lane's first `sl` in the same update, and again when anything is built, mined or rotated near it, with a `bre`, and when the belt it fed leaves (it then leads out). `sh`: `[key, tick, ...]`: splitters' inputs (lines 1-4, a lane splitter's 1-2) checked on `tick` and found as their last `sl` left them (count, front and back positions and items; a packed one by its front and back items' ids too), nothing sent of them since: the client puts such a lane back as that `sl` had it where it simulated it otherwise, and its items don't cross into the splitter's outputs until the lane's next `sl` (`/f3d-bs hold_inputs`, on; the game's own update order holds a backed-up balancer's input a tick or more where the belt rules let its item go, and a watched lane is sent only when the game's changes). With `/f3d-bs crossings game` a splitter's output lanes are checked on every update, never quiet, packed ones by their ids, and sent in `sl` whenever anything but an even flow happened (not the default: docs/RUNNING.md). `sx` (`/f3d-bs crossings hints`, the default; an older client ignores it): splitter crossing hints, `[splitter unit, side, tick, out0, out1, in0, in1, ...]`, 7 integers a record: on `tick` (the tick the bridge read them, the same as an `sl` read on that tick: the lanes as the game has them after that tick's update; at or before the part's `k`) splitter `unit`'s side (0 or 1: a splitter's lines 1, 3 in and 5, 7 out, or 2, 4 and 6, 8; a lane splitter has only side 0, lines 1, 2 in and 3, 4 out) had item `out0` on its half 0 output and `out1` on its half 1 output (unique ids, 0: none), and `in0`, `in1` at the fronts of its half 0 and half 1 inputs. A side's hint is one record per pair of output items, the outputs' items back first (the last to come in first), `in0`, `in1` the same in each, all with the same tick; at least one record. Sent for a side whose output lanes changed since their last check (their count, places or front and back ids; an output packed with mixed items is checked by its ids too), unless every lane of the side with items is packed end to end (every gap 64, its front within a gap of the exit and its back of the entry: 2 items on a splitter's output or input, 4 on a belt's lane) with one kind of item, stacked or not; outputs are otherwise watched as any lane (quiet when standing). Hints and their id checks have their own 400 work units an update (`hint_units`) and none go while the bridge's bound has the square cut, so a side can go without one; none go to a binary client below wire version 5. The inputs aren't sent in full for it. The client holds an item that a hint at its crossing's tick or later still has at an input's front, and sends a crossing item into the output a hint has it on (`--belt-sim-split-hints`). **Packed rows** (`/f3d-bs sx_packed`, on; only to a client whose hello says `sxp`): a record with out0 -1 is a packed row, `[splitter unit, side, tick, -1, since, f0, f1]`: for a side that gets no hints (every lane of the side with items packed with one kind, as above, or a side whose hint the 400 units couldn't pay for) the items at the fronts of its half 0 and half 1 inputs on `tick` that stand there (read unchanged at 2 checks running; unique ids, 0: none or flowing, nothing held; a row that lets both go, `0, 0`, comes again in the next `/f3d-bs let_repeat` updates, 2, with its first `since`), from the inputs' reads and id checks on that tick (their ids read for it where the watch didn't, out of their own 3,000 units an update, `sx_units`, sides whose outputs changed first; a front it couldn't read is sent as 0 unless the side has stood a while, then kept). Such a side's inputs get no `sh`, and a splitter whose rows hold a front is checked every update. Sent when a held front changes (to another or to 0) and again every `sx_beat` ticks while one is held (300; the same fronts, the last change's since); a side hinted again, far from the focus, or with the switch off ends with a row of fronts 0, 0. `since` (<= `tick`): the last tick the bridge had the item a row's front replaces at that front, so that item crossed after `since`. The client holds an item a row has at an input's front until a later row names another front for that input, then the old one until `since`, its input tried again on since + 1; `sh` holds give way to them on such a side; a side with no row for 1800 ticks goes by the rules again (`--belt-sim-split-packed`). Two rows of one side and tick: the first with the earlier `since` (one front changed), the second with both. An older client never gets them (it would take one for a hint with out1 an item). `lg` (only to a client whose hello says `lg`, with `/f3d-bs grp` on, off by default; belt_sim_group.lua; lane-group verification T1): lane groups, `[gid, flags, n, key x n, ...]`: the lanes the bridge counts as one line, front first (the lane items leave by first, each next one feeding the one before it), `gid` the front lane's key. A group is a chain of loaded lanes of kinds 1-4 each with exactly one lane feeding it and one it goes on into, cut at splitters, loaders and other kinds (their lanes in no group), a change of belt speed, a lane with a side-load into it or a second feeder, a lane leading out of what is sent, actor and circuit belts (inserters' and drills' belts, belts with a control behaviour: their lanes in no group), and softly every 256 lanes; a loop is cut at its lowest lane key (its front). `flags`: 1 a loop, 2 a soft cut at its front (the piece before it is the same line), 4 a soft cut at its back. Sent with its lanes' `lm` (load, build, rotate, a `bre`, a next told again) and whenever the group forms again (a belt round it loaded, changed or dropped): a client takes a group whole, its lanes leaving any group they were in (whose other lanes come formed again in the same update), and drops a lane's group with its `dl`. Membership only: nothing about the items. `ss`, `sv`, `sb` (only to a client whose hello says `ss`, with `/f3d-bs sched` and `sched_send` on, both off by default; belt_sim_sched.lua; belt-predict P1 + P2): the sources' schedule. A source is a mining drill (kind 1) or its productivity bar (kind 6), or, with `/f3d-bs sched_mach` on as well (off by default; belt-predict P5), an inserter between a crafting machine and a belt: kind 4 puts the machine's products on the belt (its lane is the drop lane), kind 5 takes from the belt into the machine (its lane is the pickup lane, line pos where it takes); or, with `/f3d-bs sched_loader` on as well (off by default; belt-predict P4), a loader: kind 2 fills its belt from its chest (lane key its own line 1, standing for both its lanes, which it puts on on the same ticks; line pos 120, the put spot of its 128-long lane), kind 3 drains its belt into its chest (line pos 0); its id is its unit number × 8 + kind. `ss`: `[id, kind, lane key, line pos, item id, stack, rate, prog0, t0, seq, state, ...]`, 11 integers a record: the lane and line position (1/256) its items are put at (0 and -1 until its first put is seen), the item id and stack size of what it puts (0 and 1 until seen), `rate` its progress a tick and `prog0` its progress read on tick `t0`, both × 2^24, measured from two reads of the game (so modules, beacons, quality, research and low power are in it), `seq` raised at every change of these, `state` 0 running, 1 blocked (its put waits for room on the lane), 2 starved (not for drills), 3 off (no power, no ore, disabled, no fuel, no productivity), 4 gone (forget it). Its put k (1, 2, ...) after `t0` is first on its lane at the read of tick `t0 + floor((k × 2^24 - prog0) / rate) + 2` (the game wraps a progress past 1, carrying the rest, and the item is on the belt at the read after the wrap); a productivity bar's put that wraps on the same tick as the drill's comes a tick later, further back on the lane. Sent with the `lm` of the source's drop belt (load, rejoin, reload) and when the source is armed, learns its lane, changes state or goes. `sv`: `[id, seq, tick, hit, lane count, front pos, new uid, its pos, state, prog0, t0, rate, ...]`, 12 integers a record: the bridge's check of a put on the first read that can show it: `tick` the put's tick (the progress gives it when the check came late), `hit` 1 when it was the predicted one, 2 when its spot was taken and it came the tick room came (the hold rule: its cycle goes on from that put; new parameters, sent once), + 4 (5, 6; only to a client saying `sp`, with `/f3d-bs sched_noread` on) when the source's next put goes without a read of its drop lane (the client predicts that one; a put not so announced is read as before), the drop lane's count and front position then, the new item's unique id and position (0, -1 when none), and the source's parameters after the check: after a hit (sent for the 1st, 2nd, 4th ... `sched_verify_max` (16) since the source's last `ss` or miss) they are unchanged; after a miss (`hit` 0: late, early, blocked, off or put elsewhere) they are the new ones (`seq` raised), and the record is sent again in the next two updates. For a machine chain (kinds 4, 5) the same formula gives its puts' or takes' ticks: a machine-paced chain's `rate` and `prog0` are the machine's crafting progress (over the crafts one put needs) with `t0` shifted by the chain's lag (finish to put: 1 + the hand's leg, 13 ticks for a fast inserter; finish to take: 1); a hand-paced one (the output has items when the hand comes back) has `rate` = 2^24 / its period (two legs), `prog0` 0 and `t0` its last put - 2. A loader's `rate` is its lane's speed v (1/256 tile a tick) x 2^18 (v / 64 x 2^24) and, for a fill, `prog0` (A0 + 1) x 2^18 with `t0` the read's tick - 1 (A0 = 120 - the newest item's line pos, moved under 2^24 by raising `t0`): put k is then on both its lanes at the read of the drills' tick, at line pos 120 - ((A0 + v (t - T)) mod 64), each 64/256 behind the last; a drain's `prog0` is 0 (running: its lane's end takes whatever reaches it). A loader's `sv` comes from a check over the ticks since its last (every N ticks: a fill's every put since counted by its new ids on its own and the next belt's lanes, the newest where predicted; a drain's items all gone), its `tick` the check's, `new uid` the newest item put (fill) or taken (drain) and `its pos` then; state 1, 2 or 3 means handed back to the watch (blocked or full, empty, too many misses). With `sched_noread` in force for the loaders (hello `sp` and `spl`, belt-predict P4 client half) a check that hits, the loader steady (2 hits on), its belt in front at its own speed and no actor on either, is sent unread: `hit` 1 + 8, no `sl` of its lanes or the belt next to it, and its fields compact: `lane count` the puts a lane since the check before (fill; a drain: the items taken of those there at the check before), `front pos` lane 2's newest item (fill; a drain: its lane 1 front), `new uid` lane 1's newest (fill; a drain: the newest taken), `its pos` where the newest is; any other check is read as before. A chain's state 1, 2 or 3 means handed back to polling (blocked, starved, off or too many misses): no prediction until its next `ss`/`sv` says 0. Its `sv` on a hit (`hit` 1) carries new parameters (`seq` raised, sent again in two more updates) when the chain's pace changed though the event was on time; a take's `sv` names the item taken (its unique id and its position on the tick before), and a take whose item can't be told apart sends none. A take chain's `ss` item id is the item it takes, once its first take is seen (0 before: any). With `sched_noread` in force for the chains (hello `spm`, belt-predict P5) the `sv` of every put and take not read is sent (not only the 1st, 2nd, 4th ...). `sb`: `[id, seq, ...]`, the beat: each source's seq every `grp_beat` (300) ticks, so a lost `ss` or `sv` shows. `gs` (only to a client whose hello says `lg` and `gs`, with `/f3d-bs grp` and `grp_sum` on, both off by default; belt_sim_group_sum.lua; belt-predict P6): lane groups' summaries, `[gid, tick, count, id hash, front pos, hash, ...]`, 6 integers a record: what group `gid` (its `lg`) held at `tick`. Light (`count` < 0, the items `-1 - count`): over the group's front and back lanes only, sent when either's cheap check (item count, front item's place) changed since the bridge last looked (every group once an update, round-robin under `grp_sum_units`); full (`count` >= 0): over every lane, each group once every `grp_beat` ticks (longer in far bands and at a `rate` level), a share of the groups an update; with `grp_sum_sched`, light at a drill's put found on time, for the group its lane is in or leads into. `front pos`: the first item over those lanes, front lane first, its place along the group (1/256 from the front lane's exit: the `lm` lengths of the lanes before its own plus its line position; `-1` when none); `hash` (belt-predict P7: what is drawn, no ids): `h = (h * 31 + item id * 8 + stack) mod 2^31` over the items in that order (item id and stack as `sl` sends them, stack at most 4); `id hash`: `h = (h * 31 + uid * 4 + stack) mod 2^31` likewise (`0` when none), for logs only (the client moves a packed lane without learning which items left, so ids never decide). Other positions aren't in it. With `/f3d-bs grp_sum_min N` (0 = every change) a group is summed lightly at most every N ticks (a standing one only on change). The client checks its simulation against it at `tick` (`--belt-verify-summary`: agreement is the same count and hash and the front within one tick's travel of the front lane; belt_groups.gd, BeltSim's claims); a summary for a tick it has passed is late, never a mismatch. `gr` (only to a client whose hello says `gr`, with `/f3d-bs grp_read` on, off by default; belt_sim_group_read.lua; belt-predict P7): whole group reads, a lane a record, `[gid, tick, lanes, seq, key, n, (uid, item id, pos, stack) x n, ...]`: the answer to a `gre`, every lane of group `gid` (and of its soft-cut chain, front first) read on the one `tick`, `lanes` the number of lanes in that read, `seq` this lane's place in it (0 first), its items as `sl`'s (quality in `qu`). Read at the bridge's next summaries' step, under `grp_sum_units` (the first group of an update always). The client keeps the lanes until all `lanes` came and swaps them in on `tick` together (`--belt-verify-atomic`). Nothing else changes for a client that doesn't read them: the drop belt's lanes are read and sent as before when a put is found. Which client's sources come off the polls (`/f3d-bs sched_plain_reads`, on): only a client whose hello says it predicts that kind (`sp` drills and productivity bars, `spm` machine chains, `spl` loaders) has that kind's sources checked at their puts instead of polled every update, their drop belts left out of the every-update watch and their put reads made by the schedule; for every other client the schedule only looks on (it keeps sources only for a client sent `ss`, learning their rates and counting hits from reads of its own, and sends `ss` / `sv` / `sb` as above), and its `sl` reads, drift checks and blocks are exactly as with the schedule off. Off: every client as one that predicts all three (before). First loads go nearest ring first, each belt after the belts it feeds (so a lane rarely leads out for a while only because the next isn't loaded yet); when a belt loads, the loaded belts feeding it that led out are read again on that tick, and the loaded belts it feeds are read again (and on, as far as items can have gone since they were read) for what came in from it meanwhile. `sl`: lanes read in full: `[key, tick, n, uid, item id, pos, stack, ... (n items), key, ...]`: the tick the lane was read on, its items front first (pos, the line position in 1/256, smallest first, 0 at the exit end; stack 1-4); the client sets the lane's items to exactly these at that tick and simulates on. `qu`: `[unique id, quality name, ...]` for items in `sl` of a quality other than normal. `sp` (wire `v9+`, optional): `[unique id, spoil_tick, ...]` for spoiling items in `sl` (`gr`), skipped from the `one_kind` fast path. `dl`: `[key, ...]` lanes no longer sent (out of the square, the square cut by the bridge's bound, their belt gone). `pc`: drift checks, `[key, tick, count, front, back, ...]` (count: entries on the lane; front, back: the smallest and largest positions, -1, -1 when empty) for each loaded lane (but those fed from outside or leading out; watched ones only with `/f3d-bs drift_watched`, off by default), about every 32 updates (a few each update; 64 and 128 further out), read on `tick`; the client compares and asks again with `bre`. With `/f3d-bs quiet_pc` (on) an unwatched lane's belt whose checks keep agreeing, nothing touching it, is checked twice as far apart each time, at most `quiet_pc_max` ticks (a minute), and every turn again once touched: the message is unchanged, `pc` only comes less often. `pu`: `[key, front unique id, back unique id, ...]` in the same part for the `pc` lanes that are packed (every gap 64, one item counting as packed): a packed lane a whole gap off has the same count, front and back, so the client compares its front and back items' ids too. `pf` (optional, wire `v10+` in binary): piece interior verification fingerprints `[key, tick, total, mid_pos, hash, ...]` (stride 5 in JSON; lane key split into `(unit, line)` for stride 6 in binary) paired with `pc` by `(key, tick)`: `total` is the total item stack sum on the lane (`>= 0`, or `-1` when omitted), `mid_pos` is a rotating interior position probe in 1/256 tile at index `1 + ((tick + key) % (count - 2))` (0-indexed) when `count >= 3` and no hash was computed (`-1` otherwise), and `hash` is a 31-bit deterministic interior hash (`0` when omitted; otherwise `1 .. 2^31 - 1`, mixing `(pos, uid, item, stack)` front-first with `h = (h * 65599 + (v % 2147483647) + 1) % 2147483647` from seed `18652614`, mapping `0 -> 1`). `gh` (optional, emitted only when `hello` includes `gh=1` and `/f3d-bs hrun_compress` is on; wire `v10+` trailing block after `pf` in binary): compressed homogeneous full-belt run state `[gid, tick, state * 8 + stack, kind, total_n, front_uid, front_pos, back_pos, ...]`, `8` ints a record (`state`: `0=OFF`, `1=PACKED_STANDING`, `2=PACKED_MOVING`; `stack`: uniform stack size `1..4`; `kind`: prototype item id; `total_n`: total stack-items in the run; `front_uid`/`front_pos`: front lane's front item id & position; `back_pos`: back lane's tail position; `-1` when cleared). On `hrun_break` (`state=0`), the bridge drops back cleanly to lossless atomic `gr` or boundary `sl` with genuine UIDs. `of`: `[unit number, 0 or 1, ...]`: belts switched off by a circuit connection (`disabled_by_control_behavior`) or Aquilo freeze (`defines.entity_status.frozen`, `/f3d-bs freeze_watch`) since the last update (and an off one when it is loaded; splitters with `splitter_fix` emit `of` only for frozen). Watched lanes (checked every update by count, front and back positions and item count, sent in `sl` when that changed): inserters' pickup and drop belts and the belts behind a pickup belt, drills' drop belts, belts next to a loader, splitters, loaders, linked belts and lane splitters, belts with a circuit connection, and the square's outermost ring. A watched lane unchanged at its last three checks is checked every 12 ticks until it changes, and one whose items all moved on alike with none coming or going isn't sent (the client simulates that). Lanes fed from outside what is sent (a belt feeding them isn't loaded) are checked on every update's tick instead, never quiet, a packed one by its front and back items' ids too, and sent whenever they changed, items only moving on too: what comes in at their backs is news to the client. Inserters and drills that use belts are checked every update themselves (an inserter's hand: how many it holds; a drill's mining progress and its bonus progress); one that took or put wakes the belts it uses (a pickup belt's feeders too), whose lanes are then checked at once, never quiet, packed ones by their ids; otherwise a quiet input spot (inserters' and drills' belts, the belt behind a pickup belt, loaders and their neighbours, circuit-connected belts) is checked every 60 ticks. Input spots are checked before the other watched lanes and drift checks; a changed lane's tails and the reads round a settled one (below) are made on its own tick but outside the update's steady work limit. A packed lane whose front is within a gap of its end is checked by its front item's id too (it can move on a whole gap and look the same). A watched belt that changed has the belts it feeds read on the same tick, as far as an item can have gone since its last check (an item an inserter took there, that the client carried on meanwhile, goes; one dropped there that ran on shows); a watched lane that settles (unchanged at three checks after changing) is sent once more, with the belts it feeds and the belts feeding it whose lanes are full at the back. The id checks and those reads are made only round inserters', drills' and splitters' belts, and they and drift checks' `pu` share 2,000 work units an update (about 4 ms), so a big square doesn't cost more for them (lanes leading out are checked whatever that says). Every other lane is read once and then only drift-checked (`pc`, watched lanes have none) or re-read on `bre`: the lanes of one `bre` on belts next to each other are read on one tick, with the packed run round them (ahead and behind while the run goes on across belts' ends, at most 6 belts each way, while the reads for accuracy have room): the client moves a read's packed run with it except for items another read set on the same tick, so lanes of one run read a tick apart tore it |
| `ih` | | `part`, `parts`, `l`: `[unit, hand x, hand y, held item id or 0, ...]` flat: every inserter within the same radius, every `f3d-detail-interval` ticks (longer at `rate` level 3). `p`, optional: ticks between updates. Delta-coded for a client that asks. Not sent to a client whose hello says `ie` 1 (unless `/f3d-ih samples on`); sent with `ie` for one that says 2 |
| `ie` | | Inserter hands as events, for a client whose hello says `ie` (inserters.lua; `/f3d-ih events on` sends them to any client, `off` to none). `part`, `parts`, `l`: `[kind, unit, tick, a, b, c, hand x, hand y, belt, ...]` flat, 9 integers a record: the hand's position (1/256 tile) at the record's `tick`, and `belt` the unit number of the belt the item came from or went to (0: not a belt, or not known). Kinds: 1 picked (the held count rose: `a` the count now, `b` the item id, `c` how many ticks before `tick` it may have happened: 0 when the hand was checked that tick or the tick the speeds said it arrives; `belt` the pickup belt), 2 dropped (the count fell: `a` what is left, `b` the item, `c` as above; `belt` the drop belt), 3 status (changed: `a` count, `b` item, `c` the code: 0 working, 1 waiting for items, 2 for room, 3 for more items (a stack inserter's hand filling), 4 low power, 5 no power or fuel, 6 frozen, 7 disabled, 8 waiting for a train or a target, 9 other), 4 sync (the same fields as status: a position read, when a hand is first seen, every 300 ticks, under 4-7 whenever it moved, and with `belt` 1 once or twice mid-swing for the sweep's side (a hand taking from a chest sweeps the other side each cycle, one taking from a belt the same side), with `belt` 2 when the hand is found on its way later than its pick or drop said: the leg starts from there), 5 gone (left the square, or mined), 6 placed (only for a client whose hello says `ho`: after a dropped onto a belt, each item the hand put there, found on the belt at that check: the newest unique ids within 0.6 tile of the hand, as many as the drop's count; `a` the lane key (belt unit x 8 + line index, as `bs`), `b` its line position (1/256 tile, as `sl`), `c` the item's unique_id, hand x the item id, hand y its stack size, `belt` the belt unit; unit 0, no inserter: an item the character's Z (`drop`) put on a belt, told the tick it went on, `/f3d-perf drop_put`). Every record is sent again in each message of the next `n` ticks (3 messages: a lost datagram loses none; the client keeps each tick, kind and count once). `p`: ticks between messages (2; 4 at `rate` level 3). An empty message every 30 ticks when nothing happened. The mod checks each hand when something can have happened: on its way, at the tick its prototype's speeds say it arrives (so pick and drop ticks are exact); at a belt, every 2 ticks (`/f3d-ih chase 1` every tick); waiting at a chest, less and less often (up to every 30 ticks). Delta-coded for a client that asks. Optional `sp`: `[unique id, spoil_tick, ...]` for spoiling items placed (`PLACED`) in the message |
| `ef` | | Edge flow, for a client whose hello says `ef`, with `/f3d-bs edge_flow` on (belt_sim_edge.lua). The lanes leading out of the client's square that moved in the last 1,800 ticks (at most `edge_flow_cap` of them, the latest to move first; 0 = all) are sampled every tick, and the runs of their front are sent the tick they are known (`edge_flow_open` under 6, default 1; `edge_flow_open 6`: at the next flush, every 4 ticks). `k` the tick, `part`, `parts`, `l`: flat, 4 integers a record `[lane, start, distance, ticks]` (delta-coded, each against the record before in the part, for a `z` client): `lane` the lane key (unit * 8 + line, as `bs`), `start` the first tick the front moved, `ticks` the run's length. `distance` >= 0: the front went this far (1/256 tile; an item leaving the lane counts its place + 1, the next item then as front) over ticks `start` .. `start + ticks - 1` and stood after (with `/f3d-bs edge_flow_end` also for a run handed back before: its last 12 ticks at most); -1: a run still going at `edge_flow_open` ticks (1 by default, its first tick; let it go; its record follows); -2: hand back, the lane goes by `ew` walls and reads again (sent once: a run at 60 ticks is a flow, sampling missed a tick, the lane stood 1,800 ticks, left the square, is over the cap, or the governor's pressure reached 6; `ticks` > 0 when a run was under way since `start`). Standing and flowing lanes stay on `ew`; nothing is left out of `bs` for a client saying `ef`. JSON only (a binary client gets it inside a Kind `0` frame) |
| `pb` | | Belt playback, for a client whose hello says `pb` and `bs`, with `/f3d-bs playback` on (belt_playback.lua; off by default). The lanes nearest the focus (whole belts, inside `focus.vr`, at most `playback_lanes`, fewer at a higher rate level) are each read whole every `e` ticks (6), always on the ticks with the same `k % e`; the lanes of a joined line share that phase, a splitter's outputs start a new one. A phase holds at most 1.5 times its fair share of lanes (`1.5 * playback_lanes / e`; 225): a line that fills it goes on with another from there. So two neighbouring lanes of one line may have different phases, there and where a belt joins two lines that are both in already; an item crossing there can be in both lanes' last readings or in neither. **One `pb` goes every tick, also with nothing in it: a tick without one is a reading lost**, never sent again. `k` the tick read, `e`, `on` (0 on 3 ticks after it stopped, with nothing else: forget every lane; the client's rate level, the switch, another surface), `part`, `parts`; `l`: `[lane, n, (uid, place) x n, ...]`, a lane's items front first (`uid` = unique id mod 2^32, `place` = line position in 1/256 tile); `n`: `[uid, item, stack, ...]` what those items are; `d`: lanes that left (removed, out of view, too many at the rate level now, or no longer to be seen by this player); `qu` as in `bs`. A lane due at `k` and not in `l` is as at its last reading. A lane is listed when it differs from its last reading, once more at the next one, its first reading twice also when empty, and at least every 10th reading; an item is in `n` the first two times its lane is listed, whenever its lane is listed as that 10th reading, and whenever it is listed with `(floor(k / e) + uid) % 10 == 0`, so one that moves is told again within 10 readings (20 when it crosses between two phases just then); a lane that left is in `d` on the two next ticks of its phase. So one lost message is made good `e` ticks later, any loss after `10 * e`; a lane not listed for longer than that can be dropped. **Kinds outlive lanes:** the bridge remembers what it told for up to 1200 ticks and doesn't count an item as new again until then, so keep an item's kind for 1200 ticks after a lane with it was last listed, also when that lane left. **A lane on another phase:** when a lane you know (listed within `10 * e` ticks, not in `d` since) comes with another `k % e`, or `e` changed, the bridge started anew and you missed it: forget everything, kinds too, then take that message. A message with a `k` not after the last `on` 0 is an old one: ignore it. Only belts of the player's own force and neutral ones are read; another force's stay with `bs`. When the player's own force changes, nothing of the old one's is read from that tick on: `on` 0 on 3 ticks, then a new start. A single belt that changes to another force is found within 15 ticks and may be read until then. Say `pb` only when your reader knows kind `24`: one that doesn't drops the rest of the datagram too. Kind `24` for `bin` 11 and up, else JSON |
| `hsw` | | Inserters by the hand, for a client whose hello says `hp`, with `/f3d-bs hand_puts` on (belt_sim_hand.lua; docs/BELT-DETERMINISM.md section 12 has the rules a client follows). `k` the tick, `part`, `parts`, `l`: flat, 11 integers a record `[kind, unit, tick, item, count, quality, ticks, belt, line, place, since]` (delta-coded as `ie` for a `z` client): `unit` the inserter, `tick` the check that saw it, `item` the item id, `quality` its level, `belt` a belt's unit number. Kinds: 1 swing (the hand holds `count` of `item` and its first item is on belt `belt` at tick `tick + ticks`; `line` and `place` (1/256 along the line, counting down as items move on) where this hand's items landed before, 0 and -1 while not yet seen; `since` the ticks since the pickup by the whole leg; a later swing record of the same inserter replaces the one before), 2 take (the hand took `count` of `item` off belt `belt` at a tick in `(tick - ticks, tick]`; `line` the item's unique id when a read named it, else 0: the client takes one by its own rule), 3 blocked (the hand still holds `count` at `ticks` past its landing tick: the lane had no room; the forecast is void until a landed record), 4 landed (`count` items of a swing landed at a tick in `(tick - ticks, tick]`, not as forecast; the belt is read in the same update, as without the switch), 5 gone (the inserter with a swing under way is gone). No record: the swing went as its record said. The bridge leaves out the belt reads these records stand for, but for one every `hand_verify` ticks an inserter and none while the governor's pressure is at `hand_p` or more; inserters inside the `ie` square of a client with `ie` and `ho` are told by `ie` as before, not here. Optional `bs`: flat `[unit, belt_stack, ...]` pairs for stack-capable swinging inserters (`belt_stack > 1`) |
| `gi` | | `part`, `parts`, `l`: `[item id, x, y, ...]` flat: every item lying on the ground (`item-entity`) within the same radius, every 30 ticks, or at the `bi` interval while the character is picking up. Parts of one update share `k`; an empty update means none |
| `fl` | | `part`, `parts`, `l`: `[unit, box, fluid id, amount, capacity, temperature, ...]` flat: every fluid box with fluid in it (pipes, tanks, pumps, boilers, machines...) within `f3d-detail-radius` of the focus, once a second |
| `pw` | | `part`, `parts`, `l`: `[unit, 0, 1 or 2, ...]` flat: electric machines near the focus with no power (0), low power (1) or not connected to any pole (2), once a second; the rest have enough |
| `ht` | | `part`, `parts`, `l`: `[unit, temperature, ...]` flat: heat pipes, reactors, heat interfaces and boilers run on heat (the heat exchanger; not from older bridges) within `f3d-detail-radius` of the focus, in whole °C, once a second. `hr`, optional, in the first part: `[entity prototype id, minimum_glow_temperature, max_temperature, ...]` flat, of the heat pipes, reactors and heat boilers whose glow doesn't go from 350 to 1000 °C (Space Age's heating tower: 50) |
| `pol` | | `si`: the surface; `w`: the square's side in chunks, 0 when there is no pollution to draw (none round the focus, a space platform, pollution switched off in the map settings: the client clears its own). With `w` > 0: `cx`, `cy` the square's first (north-west) chunk, `l`: `w` × `w` whole pollution amounts (`surface.get_pollution`), row by row from the north-west, and `md`: the map's `min_pollution_to_damage_trees` (60 by default). Sent every 300 ticks (`pollution.lua`, longer at `rate` level 3) and promptly on focus moves/connect, covering at least `view_radius + 4` chunks up to 24 chunks either side of the focus' chunk. The client greys and strips trees, greens lakes and lays a smog over polluted chunks |
| `pols` | | `si`: the surface; `md`: `min_pollution_to_damage_trees`; `l`: `[cx, cy, amount, ...]` sparse triplets of charted chunks outside the live `pol` square whose pollution changed since it was last told (0: none left), a few hundred chunks looked at every 240 ticks, 60 with `/f3d-perf event_gate off` (`pollution.lua`; the square itself is read over a few ticks and sent whole, `/f3d-perf pol_spread`) |
| `sky` | | `d`: daytime in thousandths (0 noon, 500 midnight), `n`: darkness in thousandths (0 in daylight, ~850 at night); `ad`: 1 while the surface is set to always day, else left out: the client then draws noon's colours whatever `d` says. Once a second |
| `msg` | | `text`: something to show the player ("Out of reach"). Optional `s` (v032-snd-w2): a utility sound's name the client plays with it (`utility_sounds.gd`), `cannot_build` on a refused build or an action out of reach (`puppet.refuse`); optional `rf` = 1 (v032-snd-w2b, with `s`): any other refused action (`puppet.refuse_any`: not enough items, inventory full, wrong item, not researched, ...), which `--action-sounds=build` leaves silent; optional `pm` (with `rf`): the player's permission group doesn't allow the command (`permissions.lua`), 1 to 8 names of `defines.input_action`, which `text` also ends with in English and the client shows by Factorio's own names; sent once while a button is held; a refused `cmd` is answered by `cmdr` with `na` 1 instead; information (confirmations, status, errors) has neither. Optional `ls`: the same in Factorio's own words, a LocalisedString (`["cant-build-reason.entity-in-the-way", ["entity-name.wooden-chest"]]`) the client reads from the player's install in their language, `text` being its English (`build_refusal.lua`: why something can't be built there; `refusal_words.lua`: the other refusals Factorio has a text for); an older client shows `text`. `--action-sounds=off` ignores both. Bridges before `rdone` also sent one with `tech` (the technology's name) when research finished; the client takes it as an `rdone` of that technology |
| `hp` | | `part`, `parts`, `l`: `[unit, health in thousandths, ...]` flat: every damaged entity near the focus, every 10 ticks. Entities at full health are left out; an empty update means none. `s`, optional, in the last part: `[unit, energy shield in thousandths, ...]` flat, the characters, cars, tanks and spidertrons near the focus hit lately whose equipment grid's shields are not full |
| `vc` | | `l`: `[unit, 0xRRGGBB or -1, alpha 0-255, ...]` flat: the colours of cars, tanks and spidertrons near the focus (`LuaEntity.color`; a car with a driver or passenger shows theirs, as in Factorio), sent when one is first seen or its colour changes, and all of them again half a second after a change and every 300 ticks; -1, 0 for one without a colour (the client may still hold one it had). The alpha is how much of the bare picture the colour covers (a new spidertron's orange: about half). Old clients ignore it |
| `rdr` | R | Mods' drawings in the world (`rendering.draw_text`, `draw_line`, `draw_circle`, `draw_rectangle`; drawings.lua, `/f3d-perf drawings`), for a client whose hello says `dr` 1. `clear` 1: forget them all (a start, a new surface). `a`: records new or changed (the whole record, by id); `x`: ids gone or out of range; `more`: how many weren't sent over the 2,000 cap. A record is `[id, kind, flags, r, g, b, a, ttl, ...]`: kind 1 text, 2 line, 3 circle, 4 rectangle; flags 1 Alt-mode only, 2 on the ground, 4 filled, 8 text scales with zoom, 16 rich text, plus 32 times the blink interval in ticks (0: steady); colour 0-255 as the game holds it (premultiplied by alpha); `ttl` ticks left (0: no limit). A point is `unit, x, y` (1/256 tile, the world position now; `unit` the entity it hangs on, else 0). Circle: point, radius, width; rectangle: two points, width; line: two points, width, gap, dash, dash offset; text: point, scale in 1/1000, align (0 left, 1 centre, 2 right), vertical (0 top, 1 middle, 2 baseline, 3 bottom), orientation in 1/1000, the text (a string or LocalisedString). Lengths and widths in 1/256 tile |
| `sk` | | `l`: `[unit, sticker's prototype name, ticks left, ...]` flat, for a client whose hello says `sk` 1: what sticks to the creatures, characters and vehicles within 48 tiles of the focus (type `sticker`: `fire-sticker`, `slowdown-sticker`, `acid-sticker-*`...), the full list four times a second while there is any (less often at a higher rate level), then one empty list (stickers.lua, `/f3d-perf stickers`). Names, as in `gf`: stickers aren't in `protos`. For a client whose hello says `skn` 1 `n` lists them, and `l` has a name's number there (from 1) in its place; an older bridge sends no `n` |
| `tf` | | `u` turret unit and `x,y` target position in 1/256 tiles; sent when an ammo, electric or fluid turret actually damages a target (at most every 2, 4 or 6 ticks per turret: bullets, lasers, flames) |
| `ts` | | `l`: `[[unit, orientation, shots, gun, target x?, target y?], ...]`, every 6 ticks (turrets.lua): turrets (ammo, electric, fluid, artillery) and armed vehicles (car, tank, spidertron, artillery wagon) near the focus that have a target, fired or turned since the last report, and every one of them every 120 ticks. `orientation` in thousandths of a turn (0 north, 250 east): the weapon's (`LuaEntity.orientation`; an artillery turret's `relative_turret_orientation`), a vehicle's turret relative to its body (`relative_turret_orientation`), a spidertron's torso (`torso_orientation`). `shots` since the last report, from the ammo inventory going down (turret, car, spider and artillery ammo) or, for electric and fluid turrets, 1 when they hit something. `gun` a vehicle's `selected_gun_index` (0 for turrets). Target x, y (1/256 tiles): the turret's `shooting_target`, or where a vehicle's gunner shoots (`shooting_state`); left out without one. A turret missing from reports has no target |
| `afx` | | `fx` (`blood` or `burn`), `u` damaged character/unit number (0 for player character without one), `x,y` hit position in 1/256 tiles, `cx,cy`? attacker/cause position (1/256 tiles), `dt`? damage type name, `dmg`? damage in thousandths of `max_health` (>= 0), `hp`? remaining health in thousandths (0..1000), `src`? weapon or projectile name; immediate, for local creature/player hit effects |
| `atk` | | `u` attacker unit, `p` its prototype, `x,y` its position (1/256 tiles): an enemy unit's melee attack landed (cause and source the unit; a biter's bite on a building, wall or the character) near the focus, at most once per 20 ticks per attacker; the client plays its attack roar. Optional: old clients ignore it |
| `shot` | | `u`, `g` (gun), `a` (ammo), `x`, `y` (the target): one round from the character; see "What weapons fire" |
| `pj` | | `p` projectiles and streams, `b` beams, `x` explosions, `e` those that ended, flat lists, every other tick while anything flies within 48 tiles of the focus (`/f3d-perf shots_radius` widens it to 256, no message changes); see "What weapons fire" |
| `gf` | | `l`: `[id, name, x, y, ticks to live, ...]`, the fires, clouds and artillery flares near the focus four times a second (once a second with nothing but flares); `fl`? (`[id, x, y, ...]`) with `si` (the surface index): the force's own artillery flares on the whole surface, for the map; `m`, `mn`, `ma`? the scorch marks; see "What weapons fire" |
| `en` | | `l`: `[unit, target x, target y, ...]` flat: enemies near the focus that are attacking, every 10 ticks: units (biters, spitters) in range of the target of their attack command or distraction, and worms (`turret`) with a shooting target; target positions in 1/256 tiles. Not sent while none attack; the client lets an attack lapse when its unit stops being listed (0.5 s). Old clients ignore it |
| `died` | | `u` (0 without a unit number), `p`, `x`, `y`: something died near the focus, `cx,cy`? attacker/cause position (1/256 tiles), `dt`? damage type name, `dmg`? lethal damage in thousandths of `max_health` (>= 0), `src`? weapon or attacker name. A static entity also gets its `del` |
| `cq` | | `pr` (the first entry's progress in thousandths), `l`: `[[index, recipe, count, prerequisite 0/1], ...]`: the crafting queue, every 10 ticks while it has something in it, once when it empties and then every 300 ticks while it stays empty (it is unreliable) |
| `rs` | | `cur` (the technology being researched or `""`), `pr` (its progress in thousandths), `q` (the research queue, Factorio's research_queue: the current research first; the mock leaves it out, and the client takes either): once a second and after research commands. With the mod Disco Science (DiscoScience) active, also `ds`, optional (absent without it; an older client passes it over): `c`, the colours of the current research's packs in ingredient order as `[r, g, b, ...]` 0..255, asked of the mod's remote interface `getIngredientColor` (packs it has no colour for left out; `[255, 0, 255]` with none or no research, as the mod), `q` 1 with its "high quality" setting, else 0, and `l`, the labs it lights `[[name, scale], ...]` (the lab prototypes its data stage prepared; scale = tile width / 3; `{}` when none) (disco_science.lua) |
| `chart` | | `cx`, `cy`, `n`, `pal`, `px`, `ov`?, `rc`?, `si`, `st`?: one chunk of the map, its map view layers and cached resource cells, after `map`; or `cx`, `cy`, `si`, `same`, `pol`?, `ov`?: the picture the client holds is still the chunk's; see "Map" |
| `lodm` | | `si`, `q`, `part`, `parts`, `w`: `[[cy, x, count, x, count, ...], ...]` row-run encoded charted chunks on `si` (sorted by `cy` then `cx`, paginated under ~30 KB; `[]` on 1 part when empty), after `lod_sub` `map` |
| `lodr` | | `si`, `q`, `l`: `[rx, ry, rev, ...]` flat 16x16-chunk region revisions (`rx = floor(cx/16)`, `ry = floor(cy/16)`, `[]` when none match/differ), after `lod_sub` `map` or `revs` |
| `lod` | | `si`, `cx`, `cy`, `res` (`2\|4\|8\|16\|32`), and either `none: 1` (uncharted or ungenerated) or `rv` (chunk revision), `pol`? (whole chunk pollution >= 0 when present), `tl` (`[tile_id, count, ...]` RLE covering `n*n` cells, `n = 32 / res`), `el` (`[proto_id, flags, count, ...]` RLE covering `n*n` cells; `proto_id` 0 empty, `flags` bits 0..3 density 0..15, bits 4..5 night glow 0..3, bits 6..7 category hint 0 auto / 1 building / 2 tree / 3 ore-rail-belt); see "Distant Horizon" |
| `terr` | | `si`, `part`, `parts`, `l`: `[[x1, y1, x2, y2, ...], ...]`, `c`?: every demolisher territory on the world's surface (`si`, the character's or the remote view's) that a demolisher still holds, as the coordinates of its explored chunks (Vulcanus; sent again two seconds after new ground is explored); a territory whose demolisher was killed is cleared and left out (`c` counts those, Factorio no longer draws their border); after the handshake, a surface change, once a minute (territories grow as the planet is explored) and as soon as a demolisher dies; an empty `l` clears them |
| `unghost` | | `q` (the request's), `n` (ghosts removed, 0 or 1): the answer to `unghost`; with 0 the client adds a tag there instead |
| `pick` | | `q` (the request's), `u`, `p`, `x`, `y` (the entity's unit number, prototype id and place in 1/256 tiles; all absent when nothing is there), and for a locomotive or wagon `cars` (its train's first 32 carriages, five integers each: x, y in 1/256 tile, orientation in 1/1000 turn, length, width in 1/256 tile): the answer to `pick` |
| `rpatch` | | `q` (the request's), and for a resource the force has charted there (L6, Factorio's map view's patch under the mouse): `n` its name, `a` the amounts of its patch summed, `c` how many entities, `y`? an infinite one's yields summed (each amount over the prototype's normal amount, in percent: Factorio's "combined yield"), `more`? 1 when stopped at 10,000, `o` the tiles its entities cover (their collision boxes: an oil well three by three) as rows `[y, x, length, x, length, ...]` (at most 600 rows, 6,000 numbers), for the white outline. A patch is every resource of that name within the prototype's `resource_patch_search_radius` of one already in (3 tiles; crude oil 12). Only `q` when there is none |
| `hinfo` | | `q`, `u` (the request's), and what Factorio's entity info shows: `eff`? `{sp, pr, co, po, q}` in thousandths (`LuaEntity.effects`: a machine's total from its modules and beacons; a beacon's its modules' sum before the distribution effectivity, as 2.1.23 reports it), `m`? its modules `[[name, count, quality?], ...]`, `b`? how many beacons reach a machine (`get_beacons`), `n`? how many machines a beacon reaches (`get_beacon_effect_receivers`), `de`? a beacon's distribution effectivity (thousandths), `el`? `{e, b, mx, mn}` for something that draws electricity (not generators or accumulators): the joules in its buffer and the buffer's size (Factorio's Electricity bar), its Max. consumption (watts: the most it draws with its modules and beacons, plus its drain) and Min. consumption (its drain, watts), `pw`? `{out?, max?, e?, b?}` for power producers and electric storage (generators, solar panels, accumulators, lightning attractors, electric energy interfaces: current and maximum watts `out`/`max`, stored joules and buffer capacity `e`/`b`), `temp`? `[current, max]` rounded entity temperature and `heat_buffer_prototype.max_temperature` in °C (`0` when unbuffered), `tc`? the same temperature in hundredths of a degree (as `gui`; an older bridge sends none and the client shows `temp`), `kills`? integer kill count on turrets, `held`? `[item, count, quality?]` stack currently held by an inserter, `rn`? `[x, y, ...]` in 1/256 tiles: for a roboport the roboports its logistic cell is joined to (`LuaLogisticCell.neighbours`), which the client links it to (H14); for a logistic chest in a network its nearest roboport (`LuaLogisticNetwork.find_cell_closest_to`), then the ones that one is joined to (the client follows the links on from there and shows the network's coverage), absent outside any network (both absent on another team's), `ln`? `{id, name?, mode?, log?, con?, ch?, f?, fq?, req?}` logistic network summary, storage filter/quality and active requests on hovered roboports and logistic chests, `inv`? `[[role, [[item, count, quality?], ...]], ...]`: what is inside, totals per item (at most 30 kinds an inventory), empty inventories left out, in the panel's order: a chest's `chest` and `trash`, a wagon's `cargo`, a vehicle's `trunk`, a turret's or vehicle's `ammo`, a machine's `input` and `output`, a roboport's `robots` and `repair`, a rocket silo's `rocket`, then `fuel` and `burnt` (modules are `m`; I2), `pr`? and `ps`? for a crafter, mining drill or lab: its craft/mining/research progress in thousandths and rate per second (`ps` in thousandths, as `gui`), `cs`? effective speed in thousandths (crafting speed, mining speed, research speed, or pump speed × 1000 fluid/s), `ms`? total milliseconds per cycle (recipe, mining cycle, or lab unit energy divided by effective speed, rounded once, independent of progress), both positive integers when known, `st`? machine state from Factorio (`working`, `full` for blocked output or full charge, `power` for no power, `idle` for missing ingredients/fuel/ammo/resources/recipe/research/fluid or disabled, omitted for other states). Machines also report `reason`? (the exact `defines.entity_status` name even when `st` is omitted), `finished`? (`products_finished`, an integer independent of output stock), `last`? (the last player's in-game name when available), and `hp`? and `maxhp`? (rounded current health and quality-adjusted maximum health). `rawq`? is the signed negative module quality modifier in thousandths when Factorio clips the effect to zero, only when all installed modules can be evaluated and no beacons are present. `pollution`? is operating pollution in thousandths per minute (electric or burner pollution per joule times active watts excluding drain times 60). `bn`? the burning fuel left in thousandths (as `gui`; I26), `io`? `{i, o}` for a crafter (a furnace's last recipe when idle), mining drill, lab or offshore pump: `[[item or fluid, name, thousandths a second, chance?], ...]` its ingredients (`i`) and products (`o`; the rate is the average one, the chance of a craft giving it stands fourth when it isn't certain) a second running flat out at its speed now (modules and beacons in it, crafter/drill products with productivity; J15), `pl`? `[extent, limit]` for a pipe, pipe to ground or storage tank: its pipeline's extent (its fluid segment's extent box's longer side, whole tiles) and the limit (UtilityConstants' `default_pipeline_extent`, 320), Factorio's "Pipeline extent: 333/320" (L11), `ox`? 1 when that pipeline is overextended (status `pipeline_overextended`), `fseg`? `[fluid or "", amount, capacity, temperature]` for a pipe, pipe to ground, storage tank, infinity pipe, or fluid-bearing machine with a connected fluid segment (its first fluid box's segment fluid, total amount, total capacity, and rounded temperature or 15 when empty), `fl`? `[{fluid, amount, capacity, temperature?, role?}, ...]` for a hovered fluid wagon or fluid-bearing machine (`assembling-machine`, `furnace`, `rocket-silo`, `mining-drill`, `offshore-pump`, `pump`, `boiler`, `generator`, `reactor`, `fusion-reactor`, `fusion-generator`, `fluid-turret`, `thruster`), reporting local boxes including empty filtered ones (amount 0), with `role` of `input` or `output` only for boxes with unambiguous flow and excluding connected pipes. `ra`? a resource's amount now (L6), and for a ghost or a building with an item request proxy (QOL E4, `/f3d-perf ghost_info`) `rq`? its pending deliveries `[[item, count, quality?], ...]` (a ghost's `item_requests`: the modules asked for with it; a proxy's `item_requests`), `pu`? a proxy's pending pickups (its `removal_plan`, summed), `ow`? what construction robots of the networks round it are bringing now (their `robot_order_queue`: a `construct` order for the ghost counts the item that builds it, a `deliver_items` order for its proxy that item and count; read while some robots are busy and at most 600 of them, else left out). Optional building-tooltip fields (all read-only, O(1) or capped): `recq`? non-normal recipe quality string, `pw` may also include `in` (EEI power usage W) and `sol` (solar surface multiplier ×1000), `temp` may include a 3rd integer `min_work` °C, `rk`? rocket silo `{p, n, s?, a?, w?, l?}`, `md`? mining drill `{a?, y?, dr?}`, `dr`? lab science pack drain %, `ag`? agricultural tower `{p, r, g, n?}`, `ac`? asteroid collector `{u, c, a, f?}`, `nb`? reactor/fusion neighbour bonus ×1000, `en`? electric pole network `{sat, dem, prod, cap, ae, ac}`, `pf`? pump fluid filter name, `pflow`? pump fluid/s ×1000, `hi`? heat-interface mode, `ip`? infinity-pipe `[fluid, pct, temp, mode]`, `la`? lightning attractor `[range, eff_x1000]`, `slots`? inventory `[used, usable, total]`, `bay`? cargo-bay owner name (`""` if unconnected), `lc_id`? linked container id, `ins`? inserter `{cap?, ov?, fm?, use?, sp?}`, `lt`? loader `"i"\|"o"`, `ug`? underground/linked belt `[connected, dist?, max?]`, `ts`? train-stop `{c, lim, pri}`, `sig`? rail signal state name, `plat`? space-platform hub `{st?, loc?, to?, d?, sp?}`, `rad`? radar `{nr, sr, ch?}`, `tur`? turret `{pt?, ign?, auto?, cap?}`, `mine`? land-mine `{arm, left?, tot?}`, `cb`? combinator compact summary `{k: "a"\|"d"\|"s"\|"c", ...}`, `lp`? lamp `{ao, col?, cm?, cc?}`, `sw`? power-switch `{on, cc?, ln?}`, `dp`? display-panel `{text?, icon?, show?, chart?, msgs?}`, `spk`? programmable-speaker `{vol?, mode?, show?, icon?, msg?, act?, cond?}`, `lbl`? spidertron custom label. Every signal in `cb`, `dp`, `spk` and in a condition (`cb.c`, `sw.cc`, `spk.cond`) is its name alone; `sg`? beside it says the rest: `{field: [type, quality? (not normal)]}` for the fields `s1`, `s2`, `out`, `o` and `icon` that are there, and for a constant combinator's `s` a list `[[type, quality?], ...]` in the order of its rows (an older bridge sends no `sg`; an older client ignores it). Nothing but `q` and `u` when there is no such entity |
| `cmdr` | R | `id` (the request's), `l` (the answer's lines, strings), `ok` = 0 when the bridge doesn't run that command, `na` = 1 when the sender may not run console commands there (multiplayer, not an admin), `dbg` after `/f3d-debug`: the game's state then, {`dt` time of day 0-1 (3 decimals), `fz` 1 frozen, `sp` game speed, `pa` 1 tick-paused, `hd` 1 held for a screenshot (`hold`), `ad` 1 always day, `s` the surface, `x`, `y` the character and `sx`, `sy` its force's spawn there (1/256 tiles; none of the four without a character)}: the answer to `cmd` |
| `mtr` | | `si`, `part`, `parts`, `l`: `[x, y, orientation, length, width, colour, ...]`, six integers per carriage that a working radar covers or within 96 tiles of the character or that stands on a charted chunk (as Factorio's map shows trains): its centre (1/256 tile), its orientation in 1/1000 turns, its collision box's length and width (1/256 tile), and its map colour `0xRRGGBB` (the carriage's own colour, else Factorio's locomotive red or a wagon grey). Each part has `lp`: one entity prototype id per carriage of its `l`, for its `minimap_representation`. The last part has `v`: the force's other vehicles the map sees (cars, tanks, spidertrons; kept with the radars' scan and build events), `[x, y, orientation, length, width, prototype id, ...]` as `l` with the prototype id for the colour. Several parts on a big network; an empty `l` means none. The first part has `cov` (left out until the mod has looked through that surface for radars once, which takes a few seconds: the map then greys nothing out): `[cx, cy, d, ...]`, each working radar's chunk and how many chunks round it it reveals (`max_distance_of_nearby_sector_revealed`); the map dims charted chunks outside these squares and the 96 tiles round the character. On a space platform that part also has `all` = 1: the whole platform is seen, as `cov` says. The mod looks for radars at most every 5 s |
| `tags` | | `l`: `[[id, x, y, text, icon type, icon name], ...]`, `si`: every map tag on the surface ("" for no icon); after `map`, tag commands and tag changes in the game |
| `msearch` | | `q`, `si` (the ask's), `p`: `[[recipe, x, y, n, [bx, by, size, ...]], ...]` the force's crafting machines making a matching recipe, a group of them (each within 32 tiles of another) per entry: its middle (1/256 tile), how many, and each machine's middle in half tiles and its width in tiles; `res`: `[[resource, x, y, n, [cy, cx, length, ...]], ...]` a matching resource's patch on charted ground per entry: its middle, how many entities, and the 8-tile cells it lies in as runs along rows (in cells); `st`: `[[name, x, y], ...]` the force's train stops whose name holds the text; `more`? 1 when a list was cut short (60 entries a list, 1,000 machines, 1,200 runs, 4 resources: the answer stays well inside one datagram). The biggest entries first. The answer to `msearch` (M4) |
| `trl` | | `part`, `parts`, `l`: Factorio's trains overview, after `trains_list`; see "Trains" |
| `tra` | | `u`, `l`: after `train_access`, the stop names not every stop of which the open train can get to, `[[name, accessible, stops], ...]`; see "Trains" |
| `tsl` | | `part`, `parts`, `l`: the force's train stops by surface and name, after `stations_list`; see "Trains" |
| `tpath` | | `id`, `u`, `si`, `l`: `[[train id, x, y, x, y, ...], ...]` train paths for the map, after `train_path`; see "Trains" |
| `spd` | | `l`: `[[unit, [[x, y], ...], patrol, follow unit, follow x, follow y, [r, g, b]], ...]`: each spidertron's queued autopilot waypoints (fixed), how many of the last ones it patrols round (`autopilot_patrol_size`, 0 none), the entity it follows and where that is (0, 0, 0 none) and its colour (the lines to its waypoints are drawn in it), after `spider_go` and `spider_q`. One asked about that is gone has no waypoints in its record. Bridges before T3 sent `[unit, [[x, y], ...]]` |
| `pinp` | | QOL M3, after `pin_q`: `l`: `[[unit, x, y (fixed), surface index], ...]` where each asked-about entity of the character's force or a friend's is now, `g`: `[unit, ...]` the ones no longer there (another force's are in neither) |
| `surfs` | R | `l`: `[[index, name, planet, platform name, platform index], ...]`: the surfaces the map can show (planets, the force's platforms, then any other surface with planet and platform name both `""`: Factorio's "Other"); see "Map" |
| `tr` | | `l`: `[[train id, state, manual 0/1, speed, stop unit, destination, [carriage units], [cols]?], ...]` for trains with a carriage near the focus, every 30 ticks (and immediately on carriage color change, Q20); optional 8th `cols` is parallel to `units`, each `0xRRGGBB` when painted or `-1` when default; see "Trains" |
| `ln` | | `id` (0 outside any network), `log`, `con` (`[available, all]` logistic and construction robots): the logistic network the character stands in, once a second |
| `rc` | | `l`: `[unit, item id, count, ...]` flat, optional `q`: `[unit, quality, ...]` for non-normal carried stacks: robots near the focus that carry something, every 10 ticks when `altc` is on (within `f3d-detail-radius`) or `rb: 1` is inactive; while `rb: 1` + `rci: 1` is active without `altc`, sent on cargo changes and every 120 ticks within `min(2 * f3d-detail-radius, focus.r)` (up to 1,500 nearest robots, without `q`). Cleared with empty `l` when both `rci` and `altc` turn off |
| `plat` | | `on` (index of the platform the character is on, 0 on a planet), `here` (the planet's name, on a planet), `dest` (space locations platforms can be sent to), `l`: the force's platforms (not the hidden ones), `dl`: those being deleted, `[[index, name, ticks left, by whom], ...]`, which are not in `l` (`by whom` is "" unless a Zenith client's `plat_del` did it), `dt`? (ticks a deletion takes: the time `plat_del` can be undone), `k` (the game's tick), `days`: `[[planet, ticks per day, daytime (hundred-thousandths, 0 is noon), frozen 0/1], ...]` for each planet a platform is at or travels between, so the client turns the planet in a platform's sky once per day there, its lit side where that surface's time of day puts it (a planet with no surface yet: its prototype's `day-night-cycle` and a time of day counted from the tick); see "Space platforms". Once a second while the force has platforms or the character is on one, else every 10 s |
| `seg` | | `l`: `[[unit, proto id, [segment proto id, x, y, orientation, ...]], ...]`: segmented units (demolishers) with a segment near the focus, head first, every 2 ticks |
| `lt` | | `l`: `[[x, y, caught 0/1], ...]`: lightning strikes near the focus, each once; where it hit (an attractor's position when caught, otherwise within 15 tiles in x and 3 in y). `f`, optional (then `l` may be empty): `[x, y, strength in 1/1000, duration, ease in, ease out, delay (ticks), seen in full up to, ends at (tiles)]`, one camera effect (Factorio's fullscreen flash: an atomic bomb, lightning) anywhere on the surface shown, inside the distance it ends at (flashes.lua). Old clients ignore it |
| `legs` | | `l`: `[[unit, [x, y, ...]], ...]`: the feet of spider units (pentapods) and spidertrons near the focus, every 4 ticks |
| `pg` | | `l`: `[unit or 0, x, y, growth, ...]` flat: plants within `f3d-detail-radius`, growth in thousandths, once a second |
| `sp` | | `l`: `[unit, units out, ...]` flat: spawners (biter nests, egg rafts) near the focus, once a second. Opt-in: only with `/f3d-perf life_sp on` (off by default) |
| `fz` | | `cx`?, `cy`?, `l`: units of frozen machines near the focus (Aquilo). For a client whose hello says `fzc` 1, by cells of 32 x 32 tiles: `l` takes the place of what was said of the cell `cx`, `cy` alone; a cell comes when something in it froze or thawed and again every 4 s, one where all thawed empty three times. Three empty lists without a cell come first after a handshake and on another surface and clear all. For any other client the whole list, without `cx`, `cy`, once a second; the empty list three times after the last one thawed. That one looks at the first 2000 things there that can freeze, warm ones too: in a bigger base some frozen ones are missing |
| `cp` | | `l`: `[[unit, state, destination type, destination surface(, landing x, y)], ...]`: cargo pods near the focus, every 10 ticks; a descending pod also says where it lands (1/256 tile) |
| `rk` | | `u` (silo unit), `x`, `y`, `s` (surface): a rocket launch was ordered |
| `pst` | | `i`, `st`, `old` (space_platform_state names), `loc` (where it is, `""` travelling): a platform's state changed |
| `bf` | | `part`, `parts`, `l`: `[unique id, freshness, ...]` flat: spoiling items on belts (with `bi`), freshness in thousandths. Opt-in: only with `/f3d-perf belt_fresh on` (off by default) |
| `bq` | | `l`: `[[unique id, quality], ...]`: belt items better than normal (with `bi`); one empty list clears them |
| `bfar` | | `cx`, `cy`, `l`: `[x, y, direction, lane 1 item id, lane 2 item id, ...]`, five integers per belt in that chunk carrying anything (x, y its centre in 1/256 tile; item ids from `iprotos`, 0 an empty lane, by the item that lane carries most of). `c`, optional: `[lane 1 count, lane 2 count, ...]`, how many items each lane of each belt in `l` holds (0-4), so a full belt is drawn full. `h`, optional (only when some lane has stacks): `[lane 1 height, lane 2 height, ...]`, how high each lane's icons are piled (1-4: its items over its icons, rounded up), where stack inserters put more items on a lane than it has icons. For drawing lanes far away as icons of what they carry: sent while the client asks (`bfar` command), for subscribed chunks within that distance, read a few hundred belts per tick round and round, a chunk only when what it carries changed; an empty `l` clears the chunk. A chunk wholly inside the square the last `bi` (or `bs`) update covered (`fr` less a tile) isn't read or sent (its items move there, and the client draws no icons inside the square); it is sent again once the square leaves it |
| `wb` | | Once a second: `b` the work budget per tick (units), `avg` and `max` the units used per tick over the last `n` ticks, `over` how many of them went past `b` (a job's last slice), `q` `{name: length}` the queues still waiting (`chunks`, `map`, `lod`, `reqs`, `radars` surfaces still being scanned, `techs` parts, `gfx` parts of the graphics list, `area_jobs` marks, copies and undos of big areas still at work, `roboports` 1 or 2 while the roboport listing (`mrp`) is at work or asked for again). `events`: entities whose game event is queued for their record (`events_enqueue`). `ph`: 1 while photo mode is on (`photo`). `gv`, optional: only while the bridge governs this client (it had an `ups` report with `h` 1 in the last 300 ticks and `/f3d-perf gov` is on): `[p, p_max, level, entity_cap, item_cap, updates_cap]`, six whole numbers >= 0: the pressure now, the pressure's limit, the rate level this client is served at, and the three caps in tiles / items (0: not capped); an older bridge sends none. `cr`, optional: only for a client saying `cr` 1 when `/f3d-bs cert_reads` is on: `[uncertain_groups, uncertain_lanes, checks, ok, drift, stale_max, lat_max, min_score]`, eight whole numbers >= 0 (`min_score` 0..1000, `ok + drift <= checks`). See "Work budget" |
| `mrp` | | `si`, `q` (the ask's), `part` (from 1), `last` (1 on the final part), `l`: `[x, y, logistic radius, construction radius, ...]`, four integers per roboport (1/256 tile), up to 500 a part, from the force's logistic networks' cells (personal roboports left out). The map's logistic layer draws each one's two squares, and a chunk whose centre lies in a construction area counts as seen, as a radar's: not dimmed on the map, no fog over it in the 3D remote view |
| `lpad` | | `si`, `q` (the ask's), `x`, `y` (1/256 tile): the force's cargo landing pad on that surface (the lowest unit number found); no `x`, `y` when there is none. The map view centres there unless it was moved meanwhile |
| `cov` | | `si`, `l`: `[cx, cy, d, ...]`, and `x`, `y` (1/256 tile), `cr` (tiles) when the character is on that surface; `all` = 1 on a space platform (everything seen). While the client's `focus` has `rv` = 1, about once a second (and as it turns on): what the 3D remote view sees on the surface it shows. Each working radar's chunk and how many chunks round it it reveals, and the character's place: a chunk whose centre is within `cr` + 16 tiles of it is seen. The client greys out the rest and hides moving things there, except where a roboport's construction area reaches (from `mrp`) |
| `mgui` | | `ids`: the indexes of the player's top-level mod GUI elements now; `l`: `[{i index, r root (top, left, center, screen, relative), at [x, y] (screen: where the mod put it, pixels at UI scale 1), an [relative_gui_type, relative_gui_position, name] (relative), e tree}]`, the elements whose tree changed (one per message; all of them every 5 s). A tree node is `{t type, n name, ix the element's index, c caption and tt tooltip (LocalisedString), st style, vis false, en false, dr true (a drag handle: drag_target set), ml true (a label whose style isn't single-line: Factorio wraps it) with mw its maximal width in pixels at UI scale 1, ck true (a button the bridge can press itself: send `mpress`), sz [min width, max width, min height, max height] from its style (pixels at UI scale 1, 0 for none), hs/vs true when it stretches horizontally/vertically, ig true (ignored_by_interaction: clicks go through it) with fs true when its style covers the player's screen (a watermark), a children, cut true (cut at 1,500 elements)}` plus its type's values: sp sprite, nu number, tg toggled, s state, tx text, v value, it items, si selected index, cc column count, d direction, et/ev elem type and value, lc/rc a switch's labels, tb a tabbed pane's [tab, content] pairs; a `minimap`'s, `camera`'s or `entity-preview`'s: po [x, y] the place it shows (1/256 tile) with sf its surface's index, zm its zoom, ent and u the name and unit number of the entity it follows or previews (po is then that entity's tile, so a moving one changes the tree once a tile), of true for a minimap of another force's chart; `ds` (optional): `[width, height, UI scale]` of the player's Factorio window, so the client can click an element where Factorio has it (hybrid). Sent only with a real player (hybrid, or the player the bridge plays while connected) to a client whose hello doesn't say `mg` 0, every 30 ticks when something changed; read-only except the buttons marked `ck` and the values set with `mset` (mod_gui.lua) |
| `gfx` | | `fp`, `part`, `parts`, `d`: a part of the mod's graphics list, when the client asks (`gfx`); see "Mods' graphics" |
| `ext` | | `ch`, `d`: a Factorio mod's message for its add-on (remote.call("zenith", "send", ...)), sent at once, not in the reliable sequence; or `ch`, `err` (no `d`): the channel's mod's handler failed; see "Messages for add-ons and their mods" |
| `dg` | | The last line of every datagram to a client whose hello says `dq`: `n` the datagram's number (from 1 since the mod loaded), `b` the bytes before the line. Counting only (see Transport): the client never handles it as a message |
| `raise` | | none: the player pressed "Show in Zenith" (Ctrl+F9, the mod's custom input) in the real game, joined to the same world; the client playing their character brings its window to the front. With no client playing them, the mod sends `{"t":"launch","k":tick}` to 127.0.0.1:34209 instead (from the pressing player's machine), where `server/factorio-with-zenith.ps1` starts Zenith and answers `{"t":"launching"}` from 34209 to Factorio's UDP port (read on that player's machine), or `{"t":"launching","need":"zenith","moved":0\|1}` when it has no Zenith to start (never opened on this PC: 0; moved or removed since: 1). On a server, for those 45 ticks, the mod drops every other packet that came in on a player's machine (the event's `player_index` over 0): it isn't for this server. No answer within 45 ticks: the mod opens its `f3d-launch-help` window for the player with both steps (get Zenith, then paste the launch options line that Zenith's Settings > Other copies); with `need` it opens the window with only the first. Neither is a message to the client |
| `ptd` | | `si`, `l`: `[x, y, lost health, ...]` in whole tiles: the damaged foundation of the platform the client's world is on (`si`), each tile's lost health 1-49 of 50 (at 50 it is gone: the chunk is sent again); at most 300 tiles, the nearest to the focus. When it changed (looked at once a second) and again every 10 s; an empty `l` when the last one is mended. Off: `/f3d-perf plat_damage off` |
| `pej` | | `si`, `l`: `[[item id, x, y, vx, vy, born, ends], ...]`: items thrown overboard from that platform (`LuaSpacePlatform.ejected_items`): where each was launched (1/256 tile), its movement then (1/256 tile a second), and the ticks it was launched and vanishes. Each once, within a second; all of them again every 10 s. The game keeps no other place of them: the client works out where they are (each tick the movement shrinks to 0.999 of it). Off: `/f3d-perf plat_ejected off` |
| `ach` | | `l`: `[[chunk name, x, y, vx, vy], ...]`: asteroid chunks near the focus on a platform every 10 ticks, movement in 1/256 tile per second; one empty list clears them |
| `acol` | | `l`: `[[unit, arms, arm speed, moving 0/1/2, [chunk filter, ...]], ...]`, `g`: `[[unit, chunk name, x, y], ...]`, either or both, every 10 ticks on a platform: the asteroid collectors near the focus (up to 64) when that list changes and every 2 s, and the chunks each caught. Arms: the prototype's `arm_count_base` plus one per quality level; speed in 1/1000 tile a tick (`arm_speed_base` plus 0.05 per level, times `unpowered_arm_speed_scale` on low power); moving 1 working (or slowed by low power), 0 held where they are (a full output), 2 switched off (no power, the circuit network, a script, marked for deconstruction): the arms fold back home; no filters takes every chunk. A caught chunk is one its filters take (all, without filters) that was in the collector's catch circle (`collection_radius` 7.5 round a point `collection_box_offset` 5 tiles in front, plus the head's 0.6) and is gone from where its movement took it, at that place (a chunk the filters leave alone also goes by hitting the platform); 2.1.23 removes it the tick the arm's head reaches it. One empty `l` clears them off a platform |
| `smap` | | `loc`: `[[name, type, x, y, unlocked 0/1, has surface 0/1, magnitude, draw orbit 0/1, label orientation], ...]` (star map position, the prototype's `magnitude` and `label_orientation` in thousandths; older mods send the first six), `con`: `[[from, to, length km, danger 0-1000], ...]`: the solar system, answering `smap` |
| `ac` | R | `g` (the `altc` it answers), `l`: `[[unit, item, [more items]?] or [unit], ...]`: chests whose Alt-mode icons changed (J6). Factorio's Alt-mode draws what is in a container: here the kinds it holds most of, most first, up to four (`more`: the three after the first; drawn as the requester chest's 2 x 2 grid), no counts; `[unit]`: none now (emptied, gone, out of the focus square or the client's chunks). Only while `altc` is on: the containers (`container`, `logistic-container`, `infinity-container`, `linked-container`) in the focus square, a round at most every 60 ticks (longer at `rate` level 2 and 3), 32 chests a tick under the work budget; each round sends only the chests that changed; a chest a known action changed (a take, a put, a fast replace: `/f3d-perf alt_now`) comes on the next tick. The client draws them over chests without an icon of their own (`extra.ai`: a requester's requests, a storage chest's filter come first) |
| `am` | R | `g` (the `altc` it answers), `l`: `[[unit, modules, [science packs, ammo, fuel or a cargo wagon's four most-stacked kinds]?] or [unit], ...]`: machines whose Alt-mode inventory icons changed (K1, K2). Factorio's Alt-mode draws the modules in a machine (an assembling machine, furnace, rocket silo, mining drill, lab or beacon with module slots) and the science packs in a lab as rows of small icons, one a module and one a pack slot holding something, in slot order, no counts: each list here is of items, a name or `[name, quality]` when the quality isn't normal; `modules` is 0 when it has none but packs; `[unit]`: none now (emptied, gone, out of the focus square or the client's chunks). Read in `ac`'s rounds (3 work units a machine), only while `altc` is on and `/f3d-perf alt_machines` is (the default): the entities in the focus square whose prototype has `eprops` `isq`. An ammo turret's ammo and a locomotive's fuel come the same way, where a lab's packs go (`modules` 0), one item a filled slot (`/f3d-perf alt_ammo_fuel`, on by default); a locomotive is a mover, so its unit names no record: the client draws its icons where the mover is. The client lays them out by the prototype's `isq` (a beacon's only while the mouse is on it, as Factorio 2.1 draws them) |
| `aiu` | R | `l`: `[[unit, icon type, name, more?] or [unit, ""], ...]`: Alt-mode icons that changed with no new record (issue #9); `""`: it shows none now. `spr`?: `[[unit, priorities or ""], ...]` for splitters among them (the record's `extra.spr`, `""` none now). The mod watches furnaces (their recipe follows what is put in) and the machines with a red or green wire (a circuit network may set their recipe or filters), a few a tick under the work budget (a round at most every 2 s); it also checks the client's open screen's entity twice a second and when it closes, and an entity after `on_gui_closed` or `on_entity_settings_pasted` in the real game. Scripts that change the others are seen when the chunk is next sent. `fa` (with every row): `[[unit, fluid mask 0-3, connections?], ...]`, the new `extra.fa` of each (0: none) and, with a mask, its new `extra.fc` (L10; left out: none, or `/f3d-perf fluid_icons` off). `dpm`?: `[[unit, icon type, icon name, text, show] or [unit, ""], ...]` for display panels among them (the record's `extra.dpm`, `""` none now); a wired display panel is watched like a wired machine (its messages' conditions change it with no event) |
| `ai` | | `l`: `[[unit, icon type (item, fluid, recipe), name, more?], ...]`: (only for `alt`, clients from before issue #9) Alt-mode icons near the focus (an assembler's or furnace's recipe, an inserter's, splitter's, loader's, mining drill's or storage chest's filter), once a second while `alt` is on; `more`: an inserter's or loader's other filters' item names, when it has several (all are drawn, shrunk to fit) |
| `clip` | R | `l`: `[[proto id, x, y, direction, extra?], ...]`: the clipboard's entities after `copy`, `clip_cycle`, or on join (Q11; an empty one when the save has none), positions relative to its centre (fixed), optional `extra` `{ai?, fa?, fc?, u?, f?}` for Alt-mode/underground/mirror preview; empty when nothing was copied. `q`: the number the client gave the copy (`copy`, `clip_cycle`), absent when it gave none; `g`: the `q` of the `clip_get` (or refused `paste`) this answers. A copy of more than about 20,000 bytes comes in parts to a client whose hello says `clp`: `part`, `parts` (from 1, only when there is more than one), each with a slice of `l`; the client (`clip_inbox.gd`) makes them its clipboard together. Another client gets it whole up to 65,000 bytes, and past that an empty one (whole, it is over a datagram and was lost, and the client drew the copy before it). `w` 1, with no rows: a big area's copy, asked for with `clip_get`, is still being made (it is copied a slice at a time, `/f3d-perf area_slices`) and comes by itself; the client goes on waiting |
| `esnd` | | `p`, `c`, `x`, `y`: something of prototype `p` near the focus made one of its event sounds (`steps` `xl` codes) that only the game sees: `pl` an agricultural tower planted, `hv` it harvested, `hr` a demolisher's health fell below one of its `hurt_thresholds`, `im` a vehicle ran into it, with `s` the sound's number in `steps` `s` (the prototypes' `deliver-impact-combination` of the vehicle and what was hit) and `v` its loudness in percent, by speed, `bd` (`p` 0) an item the character dropped burnt up there (lava: the tile's `destroys_dropped_items`), a puff of smoke and no sound (event_sounds.lua, ui_actions.lua; `--event-sounds=off` ignores it, but for `bd`'s puff). `bt` is no sound: a car, tank, spidertron, locomotive or wagon was built there just now (by a player, a robot or a script), facing `o` (thousandths of a turn, clockwise from north): what `add` tells of a building, for its puff of smoke (`--build-smoke`). Not sent for one that drives into view, comes from another surface or is cloned. An older client ignores the message, and `bt` |
| `vsnd` | | `u`, `s`: a vehicle's prototype sound for the client to play (v032-snd-w3): `s` `"nf"` its `sound_no_fuel` (`eprops` `vs`), as the character tries to drive it with nothing to burn (with the "No fuel" message) |
| `rd` | | `u`: the remote-driven locomotive's unit number (`0` when remote driving stopped on the bridge: the locomotive destroyed, another driver took over, or the world is being saved by `/f3d-save`, which ends every client's remote drive; R4). A `drive` with `rd: 1` that arrives during such a save is answered `0`, and for 2 s after it one that isn't a start (`a: 0, s: 0` without `h` and `hd`) too. A client that isn't driving answers a unit number with `drive` `rd: 0` |
| `ui_sfx` | | `s`: a Factorio utility sound's name, `-` or `_` (`entity-settings-pasted`, `cannot-build`, ...): the client plays it from the install's `utility-sounds` table (`utility_sounds.gd`), an unknown name nothing. v032-snd-w2: `wire_connect_pole` after a `wire` connects, `wire_disconnect` after one disconnects or a `wire_clear` removes cables (`--action-sounds=off` ignores these two). Also from event_sounds.lua, ignored with `--event-sounds=off`: `achievement_unlocked`, `alert_expansion_base_built` (the game's own expansion alert, unless the player muted or disabled it), `console_platform_created`, `console_platform_destroyed`, and in multiplayer `console_player_respawned` for another player |
| `rblk` | | `b`: `[[rail_unit, block_id], ...]`: rail signal block IDs for requested junction rails (`rblk`). A block's id is the lowest unit number among the rails that query grouped, so two queries may name one block differently (the client puts an already-answered rail of each block first and renames on a change). The reply may leave asked rails out (the walk's step, group and call caps, and the work budget after the first step): the client asks for those again later |
| `bp` | R | `q` (the request's), `part`, `parts`, `s` (this part of the exchange string), `item` (the stack's item, `""` for a library record), `i` (the slot asked about; -1 library, -2 clipboard), optional `err` (nothing there, or a `bp_set` with `no` or `a` that wrote nothing: `s` is empty), `src` and `ix` (a library record), `no` (the item's own number, see "Exchange strings, the library, undo") |
| `bp_ok` | R | `q`, `i` (the slot the string went into; -1 the library stack), `item`, optional `new` (1: a blueprint Alt+B's area just made, whose window the client opens), `no` (after `bp_set`: the number of the item written) |
| `bp_up` | R | `q`, `id` (of a `bp_set` with `a` in parts), `w` (the first part still missing, from 1) |
| `bpl` | R | `src` (`game` / `player`), `who` (the player's name, `""` for the game's), `l`: `[[index, item, label, [[icon type, name], ...]], ...]` |
| `hist` | R | `h` (id), `what` (`blueprint`, `deconstruction`, `cancel deconstruction`, `upgrade`, `cancel upgrade`, `settings`, `rotation`, `wire`, `wire removal`, `tiles`, `tile removal`), `n` (how many entities, wires or tiles it touched), `nm` (their name when they are all the same: an entity or tile name, or for wires `red`, `green` or `copper`): an action the mod remembers for undo. A drag of the tile brush (`tile` / `tile_mine` with the same `st`) adds to its entry while it is the newest, as does a drag of ghosts (`build` with the same `st`) and a big area once it is marked: `hist` comes again with the same `h`, the new `n` and `again` = 1; with `n` 0 the entry held nothing and is gone. Older mods sent no `n`, `nm` or `again` |
| `quals` | R | `l`: `[[name, level, unlocked (0/1), colour "rrggbb"], ...]`, lowest level first, hidden qualities left out: what the client cycles through for `build`'s `q`. With the handshake and after research changes. Optional `up` (1): this mod answers `bp_set`'s `a` |
| `chat` | | `from` (who says it: a player's name; "Zenith", or `<account> (Zenith)` when its hello says `pn`, for a character without one; `<name> (Zenith)` for a client that came over the relay and plays a player nobody picked by name; `""` for the server's console and the game's own lines), `text`: a line of the game's chat, `c`? the name's colour `[r, g, b]` (0–1), `tg`? the player's tag, shown after the name, `to`? `"*"` for a shout, else the name of the player it was whispered to (who and the sender are the only ones to get it). Plain lines go to the clients of the speaker's force. The text is Factorio rich text (`[item=…]`, `[gps=x,y,surface]`, `[color=…]`…); the client draws it. The game's own lines, in multiplayer (deaths always): `ev` (`join`, `leave`, `died`, `kick`, `ban`, `unban`, `promote`, `demote`, `mute`, `unmute`; an unknown one is shown all the same), `ls` Factorio's text as a LocalisedString (`["multiplayer.player-joined-game", "Ann"]`), `pi` the player's index (0: not on the map), `text` the same in English for a client that can't read `ls`; `died` goes to the dead player's force only. What other mods and scripts print raises no event and can't be shown |
| `stats` | | `kind`, `prec` as asked, `si` (the surface, 0 all; not for `electric`), `q`? (quality filter echoed when asked), `l`: `[[key, in, out, in total, out total], ...]`, at most 60, busiest first (`key` is the prototype name for normal/merged, or `"name@quality"` for non-normal qualities). `in` / `out` are `get_flow_count` rates per minute averaged over the time scale (items: produced / consumed; kills: kills / losses; build counts: built / removed; pollution: emitted / absorbed; electric: consumption / production in joules per minute); totals are all-time. With `g` in the request, `gr`: `[[key, [in...], [out...]], ...]`, 60 points each (every 5 of the 300 samples averaged), oldest first. `electric` also has `st`: `[[key, stored, stored now], ...]`, the network's accumulators by prototype (`storage_counts`; joules averaged over the time scale, and now), `sgr`?: `[[key, [stored...]], ...]`, 60 points each of accumulator charge over the time scale (when `sg` or `g` is requested), and `ef`?: `[met, demand, used, available, stored, capacity]`, the network's last update in joules per tick (2.1's `LuaElectricNetwork.flow_last_tick`: `maximum_consumption` × `consumption_satisfaction`, `maximum_consumption`, `maximum_production` × `production_satisfaction`, `maximum_production`, `accumulator_energy`, `accumulator_capacity`) for Factorio's three summary bars |
| `al` | | `l`: `[[kind, count, [[x, y, surface index, name, unit, subject?], ...]], ...]`: the force's alerts once a second, and at once (at most every 6 ticks) when the unplugged machines, the turrets out of ammo, the machines out of fuel or the drills with nothing to mine round the focus change (see "Information windows"). `custom` (only with hello `spks`), a programmable speaker's alert, has eight values an entity: `[x, y, surface index, name, unit, message, icon, map]`, `icon` `[signal type, name, quality?]` or `""` for none, `map` 1 when it shows on the map; it goes at once as it begins |
| `spks` | R | `l`, `on`?, `p`?, `ps`?: what the programmable speakers in hearing play (speakers.lua, `/f3d-perf speakers`), for a client whose hello says `spks`. `l`: `[[unit, state, x, y, surface index, mode, most, reach x 100, volume x 100, file], ...]` for each heard for the first time (or again after a `resync`, moved, set to another mode, polyphony, or first heard since the view came to its surface), `[unit, state, volume x 100, file?]` when one the client was told of begins again or its volume (and note, `file`) changed: so the client keeps what it was told, those of another surface till a `surface` (universe ones till a `welcome`), `[unit, state]` for each that fell silent. `state` 1 on, 0 off, 2 more when what it plays now is cut short ("Stop playing sounds", the speaker is gone, moved or left behind on another surface) rather than left to ring out; `mode` 0 local (heard within 40 tiles times `reach`), 1 surface, 2 universe; `most` how many of its notes may sound at once (its `max_polyphony`, 1 without "Allow polyphony"); `volume` its setting or signal times the note's own; `file` the note's sound in the player's install (`base/sound/programmable-speaker/piano1-08.ogg`; the runtime API has only the notes' names, so the data stage lists the files in the mod-data `zenith-speakers`, speaker_notes.lua). `on`: the unit numbers of all that are on after this message; any other is off (the first message, one after a `resync`, and every 300 ticks); a long one comes in parts, `p` of `ps`, to be judged together. A message stays under 40 KB. While one is on the client starts its note again whenever fewer than `most` sound: a constant signal goes on and on, a pulse of one tick is one note. Said in the tick the bridge sees the change |
| `alov` | | `l`: `[[kind, surface index, count, x, y, unit, [[name, count], ...]], ...]`, `m`: the lines of Factorio's Alert overview, answering the client's `alov` once gathered (300 alerts a tick, alerts.lua): the kinds of `al` that Factorio's bar has, of every surface, those of a kind in the same chunk or in chunks that touch as one line; `x`, `y` one of them, `unit` its unit number (0 when they are several), the names by how many (6 at most). A `custom` line has two more values, the message and the icon (`al`'s). The 12 biggest lines of a kind on a surface, 160 in all; `m` counts the alerts that are in none |
| `pidx` | R | `part`, `parts`, `l`: `[[kind, name, group, subgroup, order], ...]`, `g` (first part): `[[group, order], ...]`: Factoriopedia's index, on request |
| `sigx` | R | `part`, `parts`, `l`: `[[type, name, group, subgroup, order], ...]`, `g` (first part): `[[group, order], ...]`: the signal chooser's index, on request |
| `pedia` | | `kind`, `name`, `found` (0/1), `d`: one Factoriopedia page, on request. To `live` instead of `d`: `ev`, the evolution factor on that planet in 1/10000 (`LuaForce.get_evolution_factor`), -1 where there is no surface yet |
| `plock` | R | `part`, `parts`, `hide` (0/1), `all?` (1), `l`: `[[kind, name], ...]` (QOL E5): the answer to `pedia_locked`: whether the save hides unresearched things in Factoriopedia, and while it does (or when `all` is 1) the index entries (`pidx`) still locked for the character's force: a recipe not enabled, a technology not researched, a planet, space location, space connection or quality not unlocked, an item or fluid that recipes (not recycling) make while none of them is enabled (raw things, entities and tiles are always shown; Factorio's own rule isn't published). `l` is empty while `hide` is 0 unless `all` is 1 |
| `lnets` | | `l`: `[[id, surface index, surface name, [logistic available, all], [construction available, all], cells, storages, providers, requesters, x, y, name], ...]` on request |
| `lnet` | | `id`, `found` (0/1), and when found `log`, `con` (`[available, all]`), `items` (`[[item, count, quality?], ...]`, most first, at most 400), `members`? (`[[proto, count], ...]`), `req`? (`[[item, requested, missing, quality?], ...]`), `transit`? (`[[item, count, quality?], ...]`), `ch`? (`[charging, to_charge]`), on request |
| `lnet_locs` | | `id`, `si`, `l`: `[[x, y, proto, count], ...]` (positions in 1/256 tiles, capped at 64), answering `lnet_find` |
| `gui` | | The open machine screen, every 30 ticks and right after a command: `u`, `p` (proto id), `gh`? (1 when an `entity-ghost`), `kind`, `inv`, `slots` (role -> slot list, as in `slots`), `bl`? (`[lane1, lane2]` of `{name, count, quality?}` for `transport-belt`), `status`, `fb`, `pw` (the electric buffer's fill in thousandths; the client draws nothing from it yet), and for crafters and furnaces `recipe` (absent when none) and `pr` (crafting progress in thousandths), with `ps` while it has a recipe (thousandths of a craft one second of game time makes at 60 UPS: its crafting speed with modules and beacons over the recipe's time; the client draws the bar on from it between messages, I26); crafters also get `rl` with the first message and every 10th (plus optional `ru`: recipes in `rl` the machine can't make here, and `rnq`: recipes in `rl` that don't take non-normal quality); damaged entities and captive biter spawners carry `hp` (`[hp, max_hp]`) for preview health pips; logistic group screens carry `lgd` (`{group: [member_count, [preview_item, ...]]}`); tanks and cars with logistics carry `lc` and `trash` (via `car_requester` / `car_trash`); asteroid collectors carry `bar`; entities with module slots and requested modules `mrq` (each module slot's requested module, "" for none; `modreq`); a screen opened from the remote view out of reach `far` = 1 (items can't move; modules are asked for); combinators `cb`, entities on a circuit network `sig` (see "Circuit network"); rolling stock `tr`, train stops `stop` (see "Trains"). Or `u`, `closed: true` when the mod closed it. A character's corpse has `kind` `container` with the role `chest` only, and for want of a unit number the window's `u` (in `gui`, `take`, `move`, `xfer`...) is 2^41 + (x * 40503 + y) mod 2^31, x and y its place in 1/256 tiles; things are only taken out of it, and with the last one the corpse goes (`del`) and the window closes |

An **entity record** is `[unit or 0, proto id, x, y, direction, extra?]`. `extra` is an object:
`{"s": "s"|"l"|"r"}` belt shape (straight, left or right curve), `{"u": "i"|"o"}` underground
belt input/output, `{"a": amount}` ore remaining, and `"q"`: the entity's quality when it isn't
normal (`{"q": "rare"}`, added to any of these), and wires: `"w"` (copper), `"r"`, `"g"` (circuit),
each a list of the unit numbers at the other ends (a wire may be listed by one end only). Wires
Factorio itself hides (`defines.wire_origin` `script` and `radars`) aren't sent.
`"wn"`: only on arithmetic, decider and selector combinators and power switches, which have two connectors for a
kind of wire: `[n, ...]`, a number for each wire that doesn't go from a first to a first connector,
`n = at * 12 + kind * 4 + far * 2 + own`: `at` the wire's place in this record's list of that kind, from 0;
`kind` 0 `w`, 1 `r`, 2 `g`; `own` and `far` 1 when this and the other end is on its entity's second connector (a
combinator's output, a power switch's right copper one; the first is the input, the left, or the only one).
Left out without any. A decider whose green output feeds its own input: `"g": [u, u], "wn": [10, 21]`. `"wf"`: only on
poles whose prototype reaches over 9 tiles: `[n, dx, dy, proto id, ...]`, for each wire over 9 tiles long into another
chunk, `n = at * 3 + kind`, the way to its other end (1/256 tile) and what stands there, so the client can draw it while
that end isn't loaded (not for another team's pole out of the force's sight). Both optional, ignored by old clients; the lists' order counts, so nothing may sort them.
`"gh"`: on an entity ghost, the prototype id of the entity it stands for (a ghost of an
underground belt also has `"u"`); `"tg"`: on a tile ghost, the tile id it stands for; `"d": 1` marked for
deconstruction; `"up"`: marked for upgrade, the target's prototype id; `"upq"`: the upgrade target's quality name when it isn't normal (optional, ignored by old clients). `"pc"`: on pipes,
infinity pipes and pipes-to-ground, the sides they connect on as a bitmask (1 north, 2 east,
4 south, 8 west; ordinary connections to something, not a pipe-to-ground's underground side).
`"col"`: on locomotives, wagons, train stops and characters' corpses, the colour the player gave it, `[r, g, b]` 0-255 (a train stop nobody painted has its prototype's). A repaint sends `upd`.
`"n"`: a train stop's name. `"dpm"`: a display panel's message, what it shows over itself (display_panel.lua): `[icon type, icon name, text, show]`, the type and name `""` with no icon, the text at most 200 bytes, `show` 1 with "Always show in Alt-mode"; left out when it shows nothing. With a red or green wire and messages, the first whose condition holds (none holding: nothing); otherwise the panel's own icon and text. Changes come in `aiu` `dpm`. Old clients ignore it. `"co"`: a cliff's `cliff_orientation` (`"west-to-east"`, `"north-to-west"`,
`"none-to-south"`, ...): the edges of its 4x4-tile cell it runs between, the high ground on its left;
the client picks and turns the matching cliff piece. Old clients ignore it.
`"wk": 1`: on an entity ghost left by something destroyed whose wreck still lies there (2.1's
`created_by_corpse`): the client shows the wreck with Factorio's rebuild mark instead of the ghost. Such a ghost also
comes as an `add` when the building dies (`on_post_entity_died`), after its remnants. Old clients draw the ghost.
`"mi": 1`: on a flipped (2.1's `mirroring`) inserter, mining drill, furnace (a recycler), assembling machine or
storage tank, or the ghost of one (B6); a flipped pumpjack, burner mining drill or recycler is drawn mirrored (Factorio
has mirrored pictures of these three), and any flipped one's pipe covers change sides. A storage tank's `fj`
connections are mirrored across its north-south axis before it is turned. On inserters and drills: where its drop lands
right between a belt's two lanes, the belt's left lane takes it instead of the right (2.1.24, a headless check of
`get_item_insert_specification`'s `mirrored` and of inserters dropping), and a drill's drop vector is mirrored across
its facing (a burner drill's). The client shifts the drop arrow to that lane. Old clients ignore it.
`"op"`: on arithmetic, decider and selector combinators, the symbol on its display: arithmetic 1 to 11 for `+ - * / % ^
<< >> AND OR XOR`; decider 1 to 6 for `= > < ≠ ≥ ≤` of its first condition; selector 1 to 8 for the most, the least,
count, random, stack size, rocket capacity, quality (any of its three), time. Nothing set is Factorio's default (`*`, `<`,
the most). Left out when it can't be read. A change of it sends `upd` to every client that watches it: `set_cb`, a paste, a player closing its window in
Factorio. `"lm"`: on a land mine, the ticks until it is armed (`LuaEntity.timeout`); on an enemy's (`is_enemy` for the
client's force) -1 - those ticks, so -1 once it is armed. Left out on an armed mine that isn't an enemy's. The client counts
down by itself; nothing is sent when a mine arms. Old clients ignore both, and an old bridge sends neither.
`"er"`: on a pump the game has joined to elevated rails (2.1's `pump_output_rail_targets` and `pump_input_rail_targets`),
1 its front, 2 its back, 3 both: the client then draws the arm to a fluid wagon standing up there (one on the ground it
works out itself). Sent again when an elevated rail is built beside it. Old clients ignore it.
A linked belt carries `"u"` like an underground belt (its `linked_belt_type`). `"rm"`: on
remnants (a `corpse` named "...remnants" that a building leaves when destroyed, and
`rail-remnants`), the prototype id of what left them (the entity of the same name, else the only
one listing it in `corpses`), 0 when several share them (`small-remnants`) and the dead building is the game's own; for a mod's own
building (by `prototypes.get_history`) its id is kept until those remnants go, and sent; the client draws that
entity's model broken. Remnants come in chunk snapshots and an `add` when a building dies
(`on_post_entity_died`); biters' and trees' corpses come in a message of their own (`crp`). A character's corpse
(`character-corpse`, unit 0, known by prototype and place like a rock) comes in chunk snapshots and as
an `add` when a character dies, and gets `del` when it goes (mined, emptied or expired:
`on_object_destroyed`); map setting `f3d-character-corpses` off: not sent. Old clients draw it as its
model or a box. They vanish in the game without
an event (after their time, or when something is built over them): the client drops those under
a newly added entity, and the chunk refresh catches the rest. Old clients draw them as boxes.
`"ai"`: Alt-mode's icon (issue #9), `[icon type, name]` or `[icon type, name, [more names]]` like an
`ai` row without its unit: an assembler's, furnace's or rocket silo's recipe, an inserter's or
loader's filters (`more`: the others after the first), a splitter's, storage chest's or mining
drill's filter, a requester or buffer chest's first four requested items (`more`: the three after
the first; the client draws them as a 2 x 2 grid of quarter-size icons), a constant combinator's first four signals
(the active sections' filters in their order; the type is the first one's SignalID type, any of `item`, `fluid`,
`virtual`, `entity`, `recipe`, `space-location`, `asteroid-chunk`, `quality`; the client draws them only with the setting "Show
combinator settings in Alt-mode", one from before that setting always); left out when it shows none. Every loaded machine has its icon with its record,
whether Alt-mode is on or not, so the client shows them all at once with no scanning. What
changes it without a new record comes in `aiu`. `"spr"`: a splitter's or lane splitter's priorities
for Alt-mode's priority arrows, two letters, its input's then its output's side (`l`, `n` none, `r`,
LuaEntity `splitter_input_priority` / `splitter_output_priority`); left out when both are none; the
filter icon is drawn on the output side. `"fa"`: on an assembling machine or furnace whose
recipe uses fluid, 1 it takes fluid, 2 it makes fluid, 3 both: Alt-mode's machine arrows show at
the prototype's `eprops` `fb` connections of that kind only (all inputs, all outputs), as Factorio
2.1.23 draws them; left out with none. 2.1 has no `LuaEntity.fluidbox`, so it comes from the recipe.
On a mining drill, `1` while it has a fluid box (its `fluids_count` above 0: Factorio gives the electric
drill one over uranium ore, for its sulfuric acid, and keeps it when the ore runs out or with one uranium
tile in an iron drill's area), as the game draws its fluid connectors; the client draws a pack's
`<drill>-wet` model over it (model_library.gd `wet_model`). A client before it ignores `fa` on a drill.
`"fc"` (with `fa`, L10): which fluid goes in or out where, `[[dx, dy, way, "i"|"o"|"b", fluid], ...]` for each
ordinary connection of the fluid storages the machine has now (2.1 makes them from the recipe, each filtered to its
fluid: `get_fluid_filter`, `get_fluid_box_pipe_connections`), `(dx, dy)` the connection's tile from the entity's centre
in tiles as it stands (turned and mirrored), `way` the direction its pipe leaves by (0, 4, 8, 12), the fluid's name (""
when nothing says); the client draws an arrow and the fluid's icon at each, hovered and in Alt-mode, as Factorio does.

Static entities (buildings, trees, ore) come in chunk snapshots and deltas. Moving ones
(units, characters, vehicles, rolling stock, robots, asteroids…) only come in `mv`.

Belt items are identified by the game's `unique_id` (DetailedItemOnLine). The client glides an
item with the same id from its last position to its new one, so ids that stay the same from belt
to belt give smooth motion; a new id just makes a new item appear.
Positions are where the game draws the item (`LuaTransportLine.get_line_item_position`), lane
included. Items inside an underground belt's tunnel aren't sent: an entrance's lines 3 and 4 (under the
ground from its middle to the exit's) aren't read at all, and an item last read on an entrance isn't
carried on (lane 0); the client carries an item that went in under the ground itself. Old clients ignore `iprotos`,
`bi`, `ih`, `ie`, `gi` and `sky`, so the protocol version stays 1.

Items on the ground have no unit number, so `gi` has no ids: each update replaces the last.
The character picks them up by mining them (`LuaControl::mine_entity` on the item-entity; it works
without a player for buildings, and `tools/live_check.py` checks it for items); with a full inventory it stops and says "Inventory full" once, until the
client stops sending `pickup` (or sends `pickup_stop`). Old mods ignore `pickup`.

Inserter hands are `held_stack_position`; the inserter itself (and so the arm's base) is the
static entity with that unit number. `st` includes lamps: a working lamp has power, and the
client lights it when `darkness` is high enough, or by day as well when `ao` says it is set to Always on (K20), in the colour `lc` gives it (K10). It includes rail and chain signals
(`signal_state`, and a chain signal's `chain_signal_state` for blue), accumulators (`status`
charging or discharging) and power switches (`power_switch_state`), whose values say more than
working or not; older clients ignore those types. The client lights the signal's lamp of that
colour, an accumulator's charge or discharge arcs, and slides the switch's contact in or out.

### Machine status and speed (`mst`)

For a client whose `hello` says `mst`, beside `st`, which stays as it is: `l` `[unit, value, ...]`, value = status + 256 *
second byte, 0 to 65535 (binary: two bytes). For a client whose `hello` also says `mt`, a beacon's number goes on above that:
bits 16-17 the tier of the module in slot 1, bits 18-19 of the one in slot 2, 1 to 3 (`LuaItemPrototype.tier`; a higher
tier is said as 3, the highest picture; quality doesn't change it), 0: not said or empty. A message holding a number past
65535 is JSON text, not kind 25. Without `mt` (an older Zenith) the number is the 16 bits alone. Sent for the types `st` follows, but for those whose state in `st` is not
"working or not": lamps, signals, train stops, accumulators, power switches, rocket silos, splitters. Also for roboports and
fluid turrets, which have no `st`. Within 64 tiles of the focus the
status is read every 30 ticks, further out every 120; the speed of each machine every 300 ticks near and every 480 further
out, and as it is first met (40 a round, the others wait for their turn). A machine goes out when its value changed, and
once when it comes into the focus square or a mod moved it (its `del` makes the client forget it). Nothing is repeated: a client that lost reliable messages gets them all again
when it asks for its chunks (`resync` with `full: 0`). An empty `l`: forget them all (the bridge's switch was turned off). No value heard: `st`'s 1 is status 0, its 0 is status 1, speed 16.

First byte, the status, from `LuaEntity.status` (`defines.entity_status`):

| Code | Meaning | `defines.entity_status` | Lamp colour |
|---:|---|---|---|
| 0 | working | `working`, `normal` | `working` |
| 1 | idle, nothing better to say | every status not named here; also `no_research_in_progress` | `idle` |
| 2 | nothing left to mine | `no_minable_resources` | `no_minable_resources` |
| 3 | full output | `full_output`, `waiting_for_space_in_destination`, `not_enough_space_in_output`, `full_burnt_result_output` | `full_output` |
| 4 | item missing | `item_ingredient_shortage`, `no_ingredients`, `missing_science_packs` | `insufficient_input` |
| 5 | switched off | `disabled`, `disabled_by_control_behavior`, `disabled_by_script` | `disabled` |
| 6 | no power | `no_power`, `not_plugged_in_electric_network` | none (`no_power`) |
| 7 | low power (still running, slower) | `low_power` | `low_power` |
| 8 | no fuel, nutrients or food | `no_fuel` | `idle` |
| 9 | frozen | `frozen` | `idle` |
| 10 | no recipe | `no_recipe`, `recipe_not_researched`, `recipe_is_parameter` | `idle` |
| 11 | marked for deconstruction | `marked_for_deconstruction` | `idle` |
| 12 | raised: a worm or turret with an enemy in its prepare range | not a status: below | |
| 13 | fluid missing | `fluid_ingredient_shortage`, `missing_required_fluid`, `no_input_fluid` (not `low_input_fluid`: there is still some) | `insufficient_input` |
| 14 | too cold, or fluid of the wrong temperature | `low_temperature`, `input_fluid_too_cold`, `input_fluid_too_hot` | `idle` |
| 15 | no modules to transmit | `no_modules_to_transmit` | `idle` |
| 16 | a roboport starting again after its energy ran out | `recharging_after_power_outage`; also a roboport's `low_power` while its energy is under the prototype's `recharge_minimum` and it was out of power, all but empty or not known before | `idle` |
| 17-254 | free: read as 1 | | |
| 255 | unknown | the machine has no status | |

Worms (type `turret`) are said for any enemy in their prepare range (`turret_prepare_range`), looked for every 30 ticks
within 64 tiles of the focus (enemies.lua, `/f3d-perf worm_rise`): 12 raised, 1 folded, each once as it comes near, then on
change. 255: not known any more (the switch was turned off); the client then raises them by its character's distance, as it
does where none was heard. Gun, laser and other turrets aren't said: they unfold for what is in their range.

The last column names the entry of a prototype's `status_colors` (StatusColors) a drill's lamp takes. Factorio doesn't
document which statuses it counts under which colour, so that grouping is inferred, not known; Factorio beside Zenith (list
2's card W8) has to answer it, above all for a missing fluid, waiting for space and marked for deconstruction. The client
draws the lamp in that colour (`signal_lights.gd`); a machine it has heard no status of has none.

The client draws Factorio's warning icons from 9 (over anything), 13 (over fluid turrets: the only ones Factorio's data
gives the icon to) and 16 (`alert_icons.gd` `STATUSES`). They are in no other message: `al` has the alerts, and the
statuses it already named before `mst`.

Second byte, by the entity's type:

| Type | Second byte |
|---|---|
| assembling machine, furnace, mining drill | how fast its animation runs, in sixteenths: 16 = 1.0x, 1 to 255. A crafting machine's `crafting_speed` within its prototype's `perceived_performance` (the bridge's data stage lists it), over the prototype's speed at normal quality; a drill's `1 + speed_bonus`. While its status is 7 (low power) that speed times the share of its network's demand that is met (`flow_last_tick` `secondary_demand_usage`), in eighths, another only when the share is well past the middle between two; read when its power falls short or is enough again (40 a round) and in its turn |
| generator | its load, in quarters: 4, 8, 12 or 16, another only when the load is well past the middle between two. A burner generator is always 16: its load can't be read |
| beacon | the colour of the module in slot 1 in the low and of the one in slot 2 in the high four bits, 0: that slot is empty (a mod's beacon with more slots says its first two). A colour is its place, from 1 to 14, in the list of the modules' different second beacon tints (black: not set), modules in the order of their names (byte by byte): the bridge makes it from `LuaItemPrototype.beacon_tint`, the client from the graphics list's `looks.bt`. 15: a module without a tint, or past the fourteenth. Read as often as a machine's speed, and when the status changes while the byte is 0 (as it is with status 15); the beacon is first said once it has been read. So a module moved, taken out or upgraded is told within 300 ticks near and 480 further out. The slots themselves are looked at only when `get_contents` doesn't say what is in them (not in an empty beacon or one full of one kind) |
| worm, ammo or electric turret | 0 (only worms are sent) |
| all others | 16 |

### Delta-coded lists

`bi`, `ih` and `mv` are most of the traffic on a busy base (`tools/net_cost.py` measures it). A
client whose `hello` has `z: 1` gets them delta-coded, marked `z: 1` on each part: in `bi` and
`ih` every number is the difference from the same field of the group before it in that part, and
in `mv` a record's first four numbers (unit, proto, x, y) are the differences from the record
before it, while the orientation stays as is. The first group or record of each part is as is,
so a lost part loses nothing else. Neighbours in these lists are neighbours in the world (items
lane by lane, inserters and movers chunk by chunk), so the differences are short. A client
without `z` gets the plain lists. Measured on the mock's busy base (`net_cost.py`), the steady
stream went from 272 to 131 KB/s; see COORDINATION.md (task 19) for the numbers.

## Combat

`shoot` sets the character's `shooting_state` (`shooting_enemies` for `m: 0`, `shooting_selected`
at the aim point for `m: 1`); the game aims, fires and uses ammo as it does for a player. `me.sh`
is 1 while the selected gun's ammo (magazines and rounds) went down in the last 20 ticks, so the
client only draws shots that happen. With no ammo the mod says "Out of ammo" once per press.

`hp` lists entities that took damage (`on_entity_damaged`) near the focus, while they are below
full health; the client draws health bars over them. `died` comes from `on_entity_died`; the
client shows a flash there and drops a dead mover at once. `died` and `afx` carry optional
attacker/cause position `cx`, `cy` (in 1/256 tiles, from `event.cause` or `event.source`),
damage type name `dt` (from `event.damage_type.name`, e.g. `"physical"`, `"explosion"`, `"fire"`),
damage amount `dmg` (in thousandths of `max_health`, >= 0), and weapon/projectile source name `src`
(from `event.source.name` or `event.cause.name`, e.g. `"grenade"`, `"shotgun-pellet"`, `"firearm-magazine"`).
`afx` additionally carries remaining health `hp` in thousandths (0..1000). On `died`, `dmg` and `src`
inherit from the lethal hit on the same tick when available. All optional fields are omitted when
unavailable. Old clients ignore `guns`, `hp`,
`tf`, `died` and the new `me` fields; old mods ignore `shoot` and `gun`. `tf` identifies the
turret from Factorio's damage cause and uses its current `shooting_target` when available; the
client (turrets.gd) takes only where the hit landed, as the turret's target for when `ts` gives
none (the tesla turret's), and draws its shots from `ts`. `w`, `sx` and `sy` are for clients
before `ts`, which drew a tracer or flame stream from them. The protocol version stays 1.

`atk` `{u, p, x, y}` is an enemy unit's own (melee) attack landing on anything near the focus, at most
once per 20 ticks per attacker, for its attack roar (Factorio's `attack_parameters.sound`, which a
headless server never plays). Spitters' and worms' acid comes from their streams in `pj`, whose start
the client hears (the stream's `begin_sound`, a worm's `starting_attack_sound`). Old clients ignore it.

### What weapons fire

`shot` `{u, g, a, x, y}` is one round from the character (`u`): its gun `g` and ammo `a`, sent
on the tick the selected gun's ammo went down (so at the gun's own cooldown). `x, y` is the target:
the selected enemy, else the enemy nearest the character within the gun's range
(`find_nearest_enemy`, as the game picks for `shooting_enemies`), else the aim point. Stream guns
(the flamethrower) send none: their streams are in `pj`.

`pj` `{p, b, x, e}` comes every other tick while anything flies near the focus (and once empty
after), from shots.lua. All four are flat lists:
- `p`: `[id, name, x, y, ...]` projectiles, artillery shells and streams (flamethrower and acid
  blobs) in flight. `id` is the entity's `register_on_object_destroyed` number (they have no unit
  number), the same for as long as it flies.
- `b`: `[id, name, sx, sy, tx, ty, ...]` beams (laser turrets, tesla chains) from their source to
  their target.
- `x`: `[name, x, y, ...]` explosion entities the game made, each reported once.
- `e`: `[id, x, y, ...]` projectiles and streams that ended (`on_object_destroyed`), where they were
  last seen.

A headless server with no player never creates explosions marked `only_when_visible` (checked in
2.1.23): the muzzle flash and bullet hits, a rocket's explosion, the railgun's beam. The client plays
those from the prototype data (`client/data/weapon_fx.json`) on `shot` and `pj.e`, and skips one
`pj.x` reports where it already played it.

`gf` `{l: [id, name, x, y, ticks to live, ...]}` lists the fires (`fire`) and clouds
(`smoke-with-trigger`: poison, slowdown) near the focus four times a second, as a full list; ticks
to live is `time_to_live` for clouds and -1 for fires. An empty list follows the last one. Names
are prototype names (these entities aren't in `protos`). Old clients ignore all three.

`gf` may also carry `m: [x, y, k, ...]` with `mn: [name, ...]`, optional: scorch marks near the focus, `k` the number of the
mark's name in `mn` (from 1). Looked for twice a second (once while nothing happens, less often at a higher rate level); only marks the client hasn't
been told of go, at most 100 a message. While there are more than 300 near each is told twice, half a second or more apart.
With `ma: [x, y, r]` (fixed) the list is whole, every mark in that square: one in there that isn't listed is gone. That comes
every 10 seconds while there are 1 to 300, twice once there are none any more, and twice when there are none one and a half
seconds after a projectile ended (on water the game makes no mark); never while the remote view or a team's fog hides some. A client puts a mark down itself as a projectile ends and takes that one for the game's when it is told of it, so
an older bridge without `m` still gets marks and a newer one none twice. Old clients
ignore both.

An artillery flare (the targeting remote's mark, `artillery-flare`, for up to a minute) near the focus is a
row of `gf.l` too, with -1: its time can't be read, so it goes when it is no longer listed. Other teams'
flares are never sent. While the client's force has any on the surface it is shown, however far, each `gf`
also has `fl` `[id, x, y, ...]` with `si`, that surface's index, and the client marks them on the map and
minimap; once they are gone `fl` comes empty (three times, as one can get lost). A flare alone doesn't
quicken the bridge's searches: `gf` then comes once a second. The bridge knows the flares its own `throw`
made, those of `on_player_used_capsule` and those it met near a focus; it never searches the surface.

## The character's gear

`eq` is Factorio's equipment grid: the character's armour (`LuaEntity::grid` of the character)
and the grid of the vehicle whose screen is open or that the character drives (tank, spidertron,
a car with equipment). `eq_put` places with `LuaEquipmentGrid::put{name, position, quality}` the
item's `place_as_equipment_result`; `eq_take` uses `take{equipment}` and puts what it returns in
the inventory (on the ground when it is full); `eq_move` uses `move{equipment, position}`. The
roboport switch is the owner's `allow_dispatching_robots`, the exoskeleton switch the grid's
`inhibit_movement_bonus`. Factorio has no switch for night vision: it turns on by itself in the
dark while it has power, so `nv` says it is on and the client brightens the night.

When the client's character dies (`on_entity_died`), `dead` counts down to the respawn. A
player's character respawns by the game's rules (`LuaPlayer::ticks_to_respawn`); the bridge's
own character (no player, or standing in for one who is away) waits the character prototype's
`respawn_time` (10 s) and comes back at the force's spawn on the planet it died on (Nauvis after a
death on a platform), with an empty inventory: what it carried is in its corpse, as in Factorio.

`pl` lists the game's players for Factorio's players window; the client puts each connected
player's name, in their colour, over their character (a mover), and `plp` says where the connected
ones are on the shown surface, however far, for the map and minimap. Old clients ignore these
messages, old mods the commands, so the protocol version stays 1.

## Vehicles

`enter` gets in with `LuaControl::driving` (the game picks the vehicle and seat) and out with
`LuaEntity::set_driver` / `set_passenger` (nil, which puts the character beside the vehicle). `drive` sets the character's `riding_state` every tick while it is repeated
and back to nothing/straight when it stops, so the game drives cars, tanks, spidertrons and trains
as it does for a player. With `rd: 1` (R4), the bridge creates an internal destructible-off character
seated in the target locomotive when in manual mode (removed whenever switching back to automatic so
`passenger_present` wait conditions stay clean, and skipped in `mv`), sending `rd` to sync state.
With `hd` (R5), the bridge converts desired world heading (0–999 thousandths of a turn) into
`riding_state` acceleration/steering each tick (`cos` projection for locomotives). Driving a locomotive
first switches its train to manual mode, as a player starting to drive does. A burner vehicle with
nothing to burn says "No fuel" once per press. The vehicle itself is a mover (`mv`); the client hides
the character and follows `me`. Old clients ignore `v`, `vs` and `rd`, old mods ignore `enter`, `drive`,
`rd` and `hd`, so the protocol version stays 1.

## Factorio's windows

The inventory, quickbar, crafting and research data are for a client UI drawn like Factorio's.
Names are internal (`iron-gear-wheel`): a headless server has no player to translate for, so the
client reads the player's own Factorio locale files for display names (`locale_names.gd`).
The quickbar is kept in the mod's storage for the bridge's character (it has no player and so no
quickbar of its own), so it survives client restarts. `move` uses `LuaItemStack::transfer_stack`
(with an amount, in 2.x) and `swap_stack`, so items keep their own data. Old clients ignore all of
these messages and `gui.slots`; old mods ignore the commands. The protocol version stays 1.

## Building

`build` resolves the item's entity (`place_result`, or for a 2.x rail planner the straight rail in
`rails`), snaps it, and then: the same entity of the same quality at that spot is turned to `d`
(`upd`, no item used) or left alone; otherwise, if an entity of the same fast-replaceable group
stands there and `can_fast_replace` agrees, it is replaced (`create_entity{fast_replace = true,
character = ...}`; in 2.1 `can_place_entity` also says yes there, but a plain `create_entity` then
builds nothing); otherwise `can_place_entity` (manual check) builds it.
The game hands the character the old entity's item and everything the new one can't hold, and
raises no event for the old entity, so the mod sends its `del`. A ghost of the entity there is filled in
first (`revive`), keeping its settings; an item of another quality than the ghost's makes a building of the
item's own, with the ghost's settings, wires and requests. A car, tank or spidertron whose item holds something of
its own (equipment, a name, a colour, logistic requests) is made of the item itself and keeps that; it takes from the
ghost only what the item lacks, and with equipment in its grid not the equipment the ghost wished for.
Rolling stock is put on the nearest straight rail within 3 tiles, facing along it; with the cursor on that carriage's own ghost it fills the
ghost in where it stands, or is refused and the ghost stays. Equipment in the carriage's item (some mods give them a grid)
goes in with it, instead of the equipment the ghost wished for. A ghost asked for on that carriage's own ghost changes
nothing (refused with a `msg` when it is of another quality). No build takes a carriage's ghost away but another
carriage's ghost, nor do the rails of `rails`. Curved rails come from the rail planner (`rails`).
A building whose item another mod writes data onto when it is mined (an `item-with-tags`: Factorissimo's
factories) isn't mined (`mine`) nor built over by a character no connected player plays: the mod would hear nothing
and the item come out bare. The refusal (`msg`) says to let robots take it, which the mod does hear of. Placing
such an item hands its tags to its mod with the building, as `script_raised_revive`'s `tags`.
Old clients ignore the third `iprotos` value and `extra.q`; old mods ignore `q`. The protocol
version stays 1.

## Tiles, capsules and the rail planner

Items that aren't built as entities are described by `iuse`. Tiles: the client draws the brush at
the cursor (Numpad + / -: Factorio's larger / smaller tile area, up to 32), green where the tile can
go, red on the wrong ground or out of reach, blue as ghosts; holding the left button sends `tile`
as the brush moves, the right button `tile_mine`. Tile ghosts are entities of type `tile-ghost`
with `extra.tg`; robots laying the tile raise nothing the mod could use, so the client drops a tile
ghost when `tiles` brings its tile. Laying a tile over a mineable one hands that one's item back,
and doesn't keep it under the new one (`set_tiles` leaves the hidden tile alone between two
mineable tiles), so mining concrete laid over stone path shows the ground (checked in 2.1.23).

Capsules: the client draws the throw range round the character and the blast at the cursor, and
sends `throw` on a click and every half second while held.

The rail planner: the client plans the path itself with Factorio's own rail geometry,
`client/data/rail_extensions.json`, read from 2.1.23 (`LuaRailEnd.get_rail_extensions("rail")`
from every end direction, every rail piece's ends, signal locations and a ramp's ends; elevated rails
have the same geometry with `elevated-` names). A click by a free rail end anchors the planner; the
path to the cursor is an A* search over those extensions; a click (or the end of a drag from the
end) sends `rails` and the planner carries on from the path's end. Toggle rail layer (G) starts
the path with a ramp (cardinal ends only) and lists a support every 14 tiles of elevated track
first: an elevated rail can only be placed next to supported track (rail-support's range is 11).

Drag building is the client's: belts follow the cursor and turn corners; with Smart belt building
an obstacle or a crossing belt line is jumped by building the belt's underground over the last belt
before it (a fast-replace) and again past it, which `build` makes the entrance and the exit; pipes
the same with pipes-to-ground (the entrance facing back along the line, the exit forward); poles
at their wire reach from the last one; other entities one footprint apart along the line.

## Blueprints, ghosts and planners

Entity ghosts are static entities like any other (they used to be left out), with `extra.gh`.
`blueprint` uses `LuaItemStack::build_blueprint{surface, force, position, direction, build_mode =
forced, raise_built = true}`, so each ghost arrives as an `add`. Over a machine that stands there it
pastes the settings; what a new recipe doesn't take goes to the character, then on the ground at
the machine (`stacks.lua` `keep_contents`: the game deletes it when no player builds); a rocket silo's goes
to its trash slots first. (An assembling machine's trash slots only the game itself can fill.) Building an item over its own
ghost revives the ghost (`revive{raise_revive = true}`: the ghost's `del`, the entity's `add`).
Robots building a ghost raise no event the mod could use to remove it, so the client drops a
ghost when its entity is added on the same spot. The client draws a ghost as the entity it stands
for in a translucent ghost material (`ghosts.gd`), and `d` / `up` as Factorio's marks over the entity. `decon` without a planner calls
`LuaSurface::deconstruct_area` (like Factorio's shortcut), with one `deconstruct_area` on the
planner stack; `upgrade` calls `LuaSurface::upgrade_area{area, force, item = planner stack}`
(upgrade planners have no area methods of their own in 2.1); `cancel` the matching `cancel_*`. Marks raise
`on_marked_for_*` / `on_cancelled_*`, which send an `upd` with `extra.d` / `extra.up` (and `extra.upq` when target quality isn't normal). Old clients
draw ghosts as their prototype and ignore the extras; old mods ignore the commands. The protocol
version stays 1.

### Exchange strings, the library, undo

Blueprints, books and planners travel as Factorio's own exchange strings ("0" + base64 of zlib
JSON, what the game's Export / Import string use), so the client's editors work on exactly what
the game stores: `bp_get` exports a stack (`LuaItemStack.export_stack`), `bp_set` imports one
(`import_stack`: 0 fine, -1 with errors, said in a `msg`, 1 refused). Strings are split into
parts of 16000 characters going to the client (reliable `bp`) and 8000 coming from it (`bp_set`
with `id`, `part`, `parts`, `d`, at most 4096; the mod keeps the parts in `storage.f3d.bp_up` until all are
there). Factorio's socket holds 256 KB between two ticks and loses the rest, and nothing is read while the game
saves or is paused, so the client sends 8 parts ahead of what has arrived: with `a`: 1 the mod says so with `bp_up`
(every fourth part, and whenever one came twice or out of turn), and what is still missing after two seconds in
which the game was heard is sent again. The mod remembers what became of the last 8 uploads (`storage.f3d.bp_done`),
so one that comes twice is written once and answered again. A mod without `quals.up` is sent 120 parts a second, and
all of them again under the same `id` when no answer comes (a short string for the inventory only once: such a mod
doesn't answer one it refused). The client's other planner commands wait behind an upload in parts, and so does a
`blueprint`, `decon`, `upgrade` or `copy` with `to` that uses a stack something in that line is for. Until `bp_ok` the client keeps the edit; when it gives up, or the world is left, it goes into My blueprints
as a copy. A player-less character has no cursor stack, so slot -1 is a stack in a script inventory
(`storage.f3d.lib_cursor`): what the client takes from its library goes there and is placed or
used from there, as a library record in Factorio's cursor isn't in the inventory either. Slot -2
is the clipboard (`storage.f3d.clipboard[1]`), so `bp_get` can export a Ctrl+C selection into the
library or a book, or with `to` copy it straight into a main inventory slot (`set_stack`) as a
blueprint item without an exchange-string round trip.

A slot number doesn't name an item for long: sorting closes gaps while a book's window is open. So `bp` and
`bp_ok` carry the item's own number (`no`, `LuaItemStack.item_number`, which stays with an item wherever it
is moved), and the client sends it back with `bp_set`, `bp_del` and `copy` `to`: only that item is written
or destroyed. A stack written anew may get another number: the mod remembers the last written item's
earlier ones (`storage.f3d.bp_renumbered`) for a command sent before the client heard of it. When the item
is gone, the client keeps the edit as a copy in My blueprints. A page clicked in the window of a book in the
inventory is written into a free slot (`bp_set` `i: 0`) and held from there, and the book is written without
it once that is answered; with no free slot the page stays in the book and slot -1 gets a copy. Put into such a
book, a blueprint held from the inventory is destroyed (`bp_del` with `no`) once the book with it is written.

The client's own library ("My blueprints") lives in `user://blueprint-library.json`, which all Zeniths on the PC
share: each reads it again before a change when another has written it. The game's
"Game blueprints" tab (`game.blueprints`, kept in the save) and, when the bridge plays a save's own
player (takeover), that player's library (`LuaPlayer.blueprints`: a multiplayer save keeps each
player's library, and 2.1.23 reads and exports an offline player's records) are listed by
`bpl` and read with `bp_rec` (`LuaRecord.export_record`). The API can't write records, so edits
to those are saved as copies in My blueprints. In the JSON, a book's pages and a planner's
filters and mappers are numbered from 0, icons from 1.

`LuaPlayer.undo_redo_stack` belongs to a player too, so the mod keeps its own entries
(`scripts/history.lua`, the last 100): a blueprint or paste placed (the ghosts it made and the
trees and rocks it marked; undo removes the ghosts, marks what robots already built for
deconstruction, unmarks the trees; redo builds the same string again), deconstruction and upgrade
marks and their cancelling (exactly the entities that changed; undo of an upgrade remembers the
target), pasted settings (a one-entity blueprint of the entity before and after, built over it to
put them back) and rotations; and (QOL U1, `/f3d-perf undo_wires_tiles`) wires made and removed
(`wiring.lua`: undo takes the wire away or puts it back; an end rebuilt where it stood is found by
its name and position) and tiles laid and removed (`tiles.lua`, one entry a drag: undoing a placement
marks the tiles for deconstruction, or where they went over another placed tile, which
deconstructing wouldn't bring back, puts a ghost of that one over them, and takes the placement's
ghosts away; undoing a removal puts ghosts of the tiles and ghosts removed back; redo the other way
round, as Factorio undoes a player's building with deconstruction orders and a removal with ghosts).
Each sends `hist`; the client puts it in one undo list with its own building and mining and sends
`undo` / `redo` with its id. `LuaUndoRedoStack` (2.1) can read, tag and remove a player's undo items
but not add or apply one, so none of this reaches Factorio's own undo queue, even a real player's.

The deconstruction planner's depleted-drill filter (Factorio 2.1.25, QOL U2) has no Lua API in 2.1.24
or 2.1.25, and a settings key the game doesn't know is dropped on import (2.1.24: `import_stack`
succeeds, `export_stack` leaves it out). So the client writes `"zenith_depleted_drills": true` in the
planner's settings, the mod keeps it by the planner's `item_number` (`storage.f3d_depleted`, for the whole
save, also over an update of the bridge; moving the planner keeps it, `bp_get` with `to` copies it) and writes it back into the string
`bp_get` sends, and `decon` with that planner marks only the force's mining drills with nothing left
to mine (status `no_minable_resources`, or no resource of a category the drill mines in its
`mining_area`), through the planner's whitelist or blacklist; Trees/rocks only wins over it.

`build` with `sf: 1` (Ctrl+Shift+click) builds the held item's entity as a one-entity blueprint
with `build_mode = superforced`, which is what the game does: a ghost, and what stands in the way
marked for deconstruction. `quals` lists the qualities so the client can cycle the held item's
quality (Alt+mouse wheel) through those the force has; `build` carries it as `q`.

## Circuit network

Red and green wires are in the entity records (`extra.r`, `extra.g`, see "Fluids and power").
Arithmetic, decider, selector and constant combinators open as `kind: "combinator"`; their `gui`
has `cb`: for arithmetic, decider and selector combinators the control behavior's `parameters` as
the game gives them (2.x shapes: decider `conditions` with `compare_type` and
`first_signal_networks` / `second_signal_networks` `{red, green}`, `outputs` and `else_outputs` with
`copy_count_from_input`, `constant` and `networks`; selector `operation` and that mode's settings,
`quality_source_static` as `{name}`), for a constant combinator `{enabled, signals: [[type, name,
count, quality?], ...] (its first section), sections: [{g (logistic group, "" none), on (0/1), m
(multiplier), s (signals)}, ...]}`. `set_cb` takes the same shape back; with `sections` extra ones
are removed. Only signals that differ from the game's are written, and what a group's requests have
besides (maximum, planet, sources, smallest delivery, range of qualities) stays. A section without
`s` keeps its signals; one that joins a group takes the group's, and is sent without `s` until
`gui.cb` shows them. Any entity on a circuit network also has `sig`: `{r: [[type, name, count, quality? (left
out when normal)], ...], g: [...], ri?, gi? (network ids)}`, what it sees on each (`get_signals`, a combinator's input side); a
combinator's adds `out` in the same shape for its output side. Entities with no inventory but a
network (poles, belts) can be opened to see it. Old clients ignore these.

A signal on the wire is Factorio's SignalID, `{type, name, quality? (left out when normal)}`, its type one of `item`,
`fluid`, `virtual`, `entity`, `recipe`, `space-location` (planets too), `asteroid-chunk`, `quality`. `sigx` lists what
Factorio's chooser can offer of all eight, every mod's too, in the order it shows them (item group, subgroup, prototype
order); `g` has the groups, which are its tabs. Left out: `hidden` and `parameter` prototypes, recipes and asteroid chunks
with `hide_from_signal_gui`, and entities that can't be selected or that a shown item places (that item is their signal).
The four wildcards of train interrupts (`signal-item-parameter`...) are in it; the client offers them only there.

Every other entity with a control behaviour has `cc` (`scripts/circuit_settings.lua`, made with
`get_or_create_control_behavior` when the screen opens, as Factorio does): `{o (the behaviour's
`defines.control_behavior.type` name: inserter, transport_belt, assembling_machine, furnace, lamp,
mining_drill, pump, generic_on_off, train_stop, turret, container, logistic_container, roboport,
wall, accumulator, programmable_speaker, splitter, rail_signal, radar, lab, rocket_silo, ...), w
(0/1: on a circuit network), ln (0/1: inside a logistic network, for those that can connect to
one), nets: {r, g} (network ids, 0 none), f: {field: value}}`. `f` has the behaviour class's fields
as the API names them, those the game version has: booleans as 0/1, signals as `{type, name}` or
`{}`, conditions as `{first_signal?, comparator, constant | second_signal, ful (0/1: fulfilled)}`,
enums by name (`circuit_hand_read_mode`: `hold` / `pulse`; `read_contents_mode`: `pulse` / `hold`
/ `entire_belt_hold`; `color_mode`: `color_mapping` / `components` / `packed_rgb`;
`resource_read_mode`; `read_items_mode`; `read_mode`; `mode`; ...). `f` also has 2.1.7's
`input_networks` and `output_networks` (`LuaControlBehavior`'s: which wires the window's Input and
Output sections read from and send to, `{red, green}` as 0/1), on the behaviours that can choose them
(left out where the game reads nil). `set_cc` writes any of them back (`{}` clears a signal).
Combinators (`cb`), a train stop's own fields (`stop.cb`, see "Trains") and display panel messages
(`dp.msgs`) aren't in `cc`; a train stop has `cc` (`train_stop`) beside `stop.cb`, for its logistic
connection and its wires.

Wires are made and removed with `wire` and `wire_clear`; the mod sends both ends again as `upd`
with their new `extra.r` / `g` / `w`.

## Planets

Only what Space Age needs on top of the rest; on Nauvis without Space Age most of these never
come. Lists that can be empty are sent once more when they become empty, then not again until
something is in them.

- `planet`: the surface's planet (`surface.planet`, or `space` on a platform), every surface
  property (`get_property` for each of `prototypes.surface_property`), and the light: `ticks_per_day`,
  `always_day`, `min_brightness`, `solar_power_multiplier`, `dusk` / `evening` / `morning` /
  `dawn`. `sky` still gives the time of day and darkness. `heat`: every prototype with a
  `heating_radius` (heating towers, heat pipes), for drawing what keeps Aquilo's machines warm.
  `lut` (optional, not on a platform): the colour table the game draws the surface's days and nights with, `[[daytime in
  thousandths, "mod/path/file.png"], ...]` in the prototype's order, `""` for no change of colour. It is the planet's
  `day_night_cycle_color_lookup`, or the game's own `daytime_color_lookup`; the data stage lists them, as the runtime API can't. The
  client reads the pictures from the player's install or mods; without `lut` it uses its own list of Factorio's planets.
- Vulcanus: demolishers are `LuaSegmentedUnit`s (`surface.get_segmented_units()`), sent as `seg`
  with each segment's prototype, position and orientation. Lava is ordinary tiles (`lava`,
  `lava-hot`); nothing here models damage from it.
- Fulgora: 2.1 raises no event for lightning, so the mod looks for `lightning` entities near the
  focus every 3 ticks and sends each strike once (`lt`). A lightning entity stands where its bolt
  starts in the sky: the prototype's `source_offset` (0, -25) from where it strikes, give or take
  half its `source_variance` (30 x 6), and nothing in 2.1 says where it lands. So the ground point
  is the entity's position less the offset (within 15 tiles in x, 3 in y), and when a lightning
  attractor (rod, collector, or one of Fulgora's ruins) stands inside that window the strike is
  taken as caught and placed on the nearest one. Seen in 2.1.23. Attractors open (`gui`) with their
  charge (`pw`).
- Gleba: freshness is `1 - LuaItemStack.spoil_percent` for items whose prototype spoils
  (`get_spoil_ticks() > 0`), in slots and, with `/f3d-perf belt_fresh on`, on belts (`bf`). Plants' growth (`pg`) comes from
  `tick_grown` and the prototype's `growth_ticks`; an agricultural tower's screen has `ag`
  (`{plants, ready}` from `owned_plants`), and the plants it plants or harvests are added and
  removed like built entities (`on_tower_planted_seed`, `on_tower_pre_mined_plant`). Spawners
  (`sp`, with `/f3d-perf life_sp on`): how many units they have out (`units`). Feet: `legs`, from `get_spider_legs` for spidertrons; it throws on a spider unit (pentapod),
  whose legs are `spider-leg` entities standing on its feet with the unit numbers right after its
  own (seen in 2.1.23), one per leg of the prototype's `spider_engine`.
- Aquilo: `fz` lists frozen machines (`frozen`, read on prototypes with `heating_energy`);
  temperatures come in `ht`. Ammoniacal ocean is ordinary tiles.
- Travel: `rk` when a rocket launch is ordered (`on_rocket_launch_ordered`), `cp` for cargo
  pods near the focus (`cargo_pod_state`, `cargo_pod_destination`), `pst` when a platform's
  state changes (`on_space_platform_changed_state`). `land` takes the character down from a
  platform stopped at a planet the way a player goes: the hub makes a cargo pod
  (`create_cargo_pod`), its destination is the planet's surface, the character is its passenger
  and it leaves at once (`force_finish_ascending`). If that fails (a player-less character may not
  be allowed to ride), the character is moved down directly, as `plat_board 0` does, and the
  `msg` says which happened.

## Logistics

Logistic chests open as `kind: "container"`, roboports as `kind: "roboport"`, and spidertrons as `kind: "vehicle"`; each gets `lg`:
`{mode, requests?, filter?, filter_q?, cell?, net?}`. `mode` is the chest's `logistic_mode` (`requester`, `buffer`,
`storage`, `active-provider`, `passive-provider`), `roboport`, or `requester` on spidertrons. Requester/buffer chests and
roboports have `requests` from active sections:
`[[item, min, max (-1 for none), quality (when not normal or comparator set), comparator (when ~= "=")], ...]`;
`set_requests` writes them. Storage chests have `filter` (item name, `""` for none) and optional `filter_q`;
`set_storage_filter` calls `set_filter(1, {name, quality})` or clears it. Roboports also include `cell`
(`[avail_log, total_log, avail_con, total_con, charging, to_charge]`). `net` is the entity's
`logistic_network`: `{id, log: [available, all], con: [available, all], items: [[item, count, quality?], ...]}`.

The character's own requests (its requester point, `get_requester_point()`) come as `clog` at the
handshake and whenever they change, once the force has `character_logistic_requests` (researched;
before that there is no `clog` and `set_char_requests` answers with a `msg`) (checked twice a second, also for changes made in the game);
the client shows the character window's Logistics tab from the first `clog` on;
`set_char_requests` changes them, `enabled` (`on`) and `trash_not_requested` (`trash`). `ln`
names the network at the character's position (`force.find_logistic_network_by_position`) with
its robot counts. `rc` lists what robots near the focus carry (`robot_cargo` inventory, used for Alt-mode icons and, when `hello` sets `rci: 1`, 3D carried items); the
robots themselves move as movers (`mv` or `rb`).

## Trains

`tr` lists every train with a carriage within the focus radius, every 30 ticks: its id, state
(the name in `defines.train_state`: `on_the_path`, `wait_station`, `manual_control`...), manual
mode (1) or automatic (0), speed in thousandths of a tile per tick (negative going backwards),
the unit of the train stop it is standing at (0 if none), the name of the stop it is heading for
("" if none) and its carriages' units, front first. The carriages themselves move as movers
(`mv`).

Train stops are static entities whose record has their name in `extra.n`; it is updated (`upd`)
when the stop is renamed, by `set_stop` or in the game.

Opening any carriage gives `kind: "train"`: the carriage's own inventories (a locomotive's
`fuel` and `burnt`, a cargo wagon's `cargo`, an artillery wagon's `ammo`, a fluid wagon's `fb`)
and `tr`: `{id, state, manual, station (name of the stop it is at, or ""), dest, sched, name (the open carriage's backer name)}`.
`sched` is `{current, records, group}` from the train's 2.x `LuaSchedule` (`get_schedule()`):
`records` as `get_records()` gives them (`station`, `wait_conditions` `[{type, compare_type,
ticks, condition...}]`, `temporary`, `allows_unloading`...), except that a temporary stop's
`rail` is its position `[x, y]` (fixed) instead of an entity. `set_schedule` takes records in the
same shape (a `rail` position finds the rail there): the whole list, of which the bridge
(`schedule_edit.lua`) makes only what differs, with LuaSchedule's single calls (`add_record`, `remove_record`,
`drag_record`, `change_wait_condition`...). So the train stays manual or automatic, keeps its speed, its group, its
interrupts and the time it has waited, and heads for the stop it was heading for, also when that one moved or one
before it was removed; past a removed one it heads for the next. When the single calls fail or don't give exactly the
list sent, `set_records` sets it whole, and the train stops and waits again. A hub's `set_schedule` does the same. `train_go` calls `go_to_station`, `train_mode` sets `manual_mode`. `sched.interrupts` lists the schedule's interrupts
as `get_interrupts()` gives them (`{name, conditions, targets, inside_interrupt}`, targets as records
with rails as positions); `set_interrupts` {`u`, `interrupts`} replaces them (`set_interrupts`).
Interrupts are the force's, one per name (Factorio: "shared globally between all trains or space
platforms"; trains' and platforms' apart, each force's apart). The API keeps a copy in each schedule,
so the bridge (`interrupts.lua`) does what the game's windows do: an interrupt new to this train
whose name the force has already is added as the force has it (`{name}` alone adds it), and one
whose contents changed is changed for every train with it (`change_interrupt`). `tr.ints` lists the
force's train interrupt names (sorted, up to 400; read again every 5 s or after a change), for
"+ Add interrupt". `rename_interrupt` {`u`, `old`, `new`} renames one for every train
(`rename_interrupt`); an empty, over-200-character or used name is refused with the game's words
("Interrupt name cannot be empty.", "Interrupt name is too long.", "Interrupt names must be
unique."). Wildcards (S1): an interrupt's conditions and its targets' waits may name Factorio's
parameter signals (`{type: "virtual", name: "signal-item-parameter"}`, also `signal-fuel-parameter`,
`signal-fluid-parameter`, `signal-signal-parameter`), and a target's `station` their rich text icon
(`"[virtual-signal=signal-item-parameter] Unload"`); they pass through as the game stores them.
Wait conditions and interrupt conditions are the game's `WaitCondition`s: `type` (`time`,
`inactivity`, `full`, `empty`, `not_empty`, `item_count`, `fluid_count`, `circuit`,
`passenger_present`, `passenger_not_present`, `fuel_item_count_all`, `fuel_item_count_any`,
`fuel_full`, `destination_full_or_no_path`, `specific_destination_full`, `specific_destination_not_full`,
`at_station`, `not_at_station`, `damage_taken`...), `compare_type` (`and` / `or`), `ticks`,
`condition` (a `CircuitCondition`: `{first_signal, comparator, constant | second_signal}`), `station`,
`damage`. `train_temp` {`u`, `station` or `rail` [x, y]} is Factorio's "go to": a temporary record
after the current one, waiting Factorio's 5 s (`time`, the utility constant
`train_temporary_stop_wait_time`; `add_record` alone gives none), and the train goes there now. With
`r` (a radius, fixed) and `si`? (the map's surface) it is Factorio's add-temporary-station, a
Ctrl+click on the map or the locomotive window's camera at `rail`: the force's stop within `r` (its
name), else the nearest rail within `r`; "No rail nearby" when there is none, "No path to destination"
when `request_train_path` (any-goal-accessible) finds no way there. `train_add_stop` {`u`, `station`
| `x`, `y`, `r`, `si`?; `waits`} appends a record with the client's new-record waits, by name ("Add
station") or for the force's stop within `r` of a Shift+click (Factorio's add-station; nothing where
there is none). `train_station` {`u`, `i`, `station`} is "Change station": record `i` taken out and put
back with the new stop and the same waits, the train still heading for the record it was (a manual
one stays manual). `train_access` {`u`} asks, when "Add station" opens, which stops the train can get
to: one `request_train_path` (all-goals-accessible, at most 1000 stops on a rail, 200,000 steps;
queued as a request) answered with `tra` {`u`, `l`: `[[name, accessible, stops], ...]`} for the names
not all of whose stops it can reach (a stop on no rail counts as not reachable); a search the step cap
cut off sends nothing. `tr` also has `sx` (the schedule's stations no stop of the force has, for
Factorio's red "No stops with this name exist."; absent when none) and `sd` (`{name: [stops,
disabled]}` for the names with a stop disabled by the circuit network, `get_train_stops{is_disabled}`;
absent when none). `tr` also has `cargo` and `fuel` (`[[item,
count, quality?], ...]`, the whole train's cargo wagons and every locomotive's fuel), `fluids`
(`[[fluid, amount], ...]`), `stops` (the names of the force's stops on that surface, for new
records), `speed` (thousandths of a tile per tick) and `pos` (the front carriage, fixed), `groups`
(`[[group, trains], ...]`, the force's train groups, for "Change train group") and `gc` (how many
trains the train's own group has, Factorio's "[2]" after its name; absent outside a group).
`dist` is how many tiles the train still has to go on its path (its `LuaRailPath`'s `total_distance` less
`travelled_distance`, rounded: Factorio's "Heading to X [N m]"; absent without a path, as while it waits at
a stop). `wp` (only while the train waits at a station, state `wait_station`) is how far each wait condition
of the record it waits at has come, in the records' order, in thousandths (1000 fulfilled) or -1 where the
bridge can't tell: the schedule's green and partly fulfilled frames. The API gives no wait progress, so the
bridge works it out: `time` from `LuaSchedule.ticks_in_station`, `inactivity` from `tick_of_last_activity`,
both as a share of the condition's ticks; the rest are 0 or 1000: `full` / `empty` / `not_empty` from the
cargo wagons' inventories (`is_full`, `is_empty`) and the fluid wagons' fluid against their capacity (-1
with an artillery wagon or without wagons), `item_count` / `fluid_count` from the train's contents,
`circuit` from the red and green signals at the stop it waits at (`get_signal`; -1 at a rail), the fuel
waits from each locomotive's fuel inventory, the passenger waits from any carriage with a driver (a
character without a player counts, as in the game), `specific_destination_full` / `_not_full` from every
stop of that name being full (`TrainStopFilter.is_full`), `at_station` / `not_at_station` from the stop it is
at. A condition on a wildcard or an interrupt's parameter signal, `destination_full_or_no_path`,
`damage_taken`, `robots_inactive` and the platforms' request waits are -1.

Opening a train stop gives `kind: "stop"` and `stop`: `{name, limit (-1 for no limit; 2.1 reads
no limit as 4294967295), count (trains on their way, `trains_count`), pri (`train_stop_priority`,
0-255), train (id of the train stopped there, or 0), named (how many of the force's stops on that
surface have this name, this one too: the window's "[n]"), trs, cb}`. `trs` is the trains with the stop in
their schedule (`get_train_stop_trains`, at most 30): `[[train id, state, heading here 0/1, front
carriage unit, tiles left on its path (-1 none), the stop it is heading for or at ("" none)], ...]`, for
the window's "Trains on the way" and "Trains with this stop" tabs (older bridges sent the first four). `cb` is the stop's circuit settings:
`wired` (on a red or green network), `en` (enable/disable) with `cond` (`{first_signal,
comparator, constant | second_signal}`), `send` (send to train), `read` (read train contents),
`stopped` + `stopped_sig`, `limit` (set trains limit) + `limit_sig`, `count` (read trains count) +
`count_sig`, `pri` (set priority) + `pri_sig`; flags 0/1, signals `{type, name, quality?}` with
`quality` when it isn't normal. `set_stop`
changes the name (`all` 1: every stop of the force with the old name, Ctrl while submitting, and then, as in
Factorio, the force's train schedules and interrupts that name it, over some ticks when there are many trains; a stop
renamed alone changes no schedule), limit, `pri`, and any of `cb`'s keys (`{}` as a signal clears it).

`trains_list` asks for Factorio's trains overview: `trl` (in parts) lists every train of the
character's force on every surface: `[id, state, manual 0/1, the stop it is at or heading for,
group, carriages, front unit, x, y (fixed), surface index, speed, [[item, count] up to 3],
[[fluid, amount] up to 1], tiles left on its path (-1 none), [route's stop names], route's stops]` (older bridges sent the first thirteen or fourteen): the route is what Factorio's
Trains tab groups trains by ("Coal Base → Coal Mine [2]"): the schedule's station names in order,
temporary records and rails left out, at most 12 names or 400 bytes of them, then how many it has
(more than the names when cut short; 0 is Factorio's "[Empty]"). `train_mode_id` {`id`, `auto`}
switches any of them between automatic and manual (and sends `trl` again).

`stations_list` asks for the overview's Stations tab: `tsl` (in parts of 100, at most 400 names)
lists the force's train stops grouped by surface and name: `[surface index, name, stops, trains
(their `trains_count` added up), limit (their `trains_limit`s added up, -1 when none has one), stops
without a limit, stops whose limit the circuit network sets, stops the circuit network disables]`
(the last two from `get_train_stops`' `limit_set_by_control_behavior` and `is_disabled` filters):
Factorio's "Trains: 2 / 3", "(Note: Some stops do not have a train limit set)" and its two circuit
icons.

`train_path` asks for train paths to draw on the map, as Factorio draws the open locomotive's path
and, hovering a train stop, those of the trains heading there (FFF-403): `id` names a train of the
force, or `u` with `x`, `y` (fixed) and `si` a train stop (train stops can't be found by unit
number). `tpath` {`id`, `u` (as asked, the other 0), `si` (the surface), `l`} lists `[train id, x, y,
x, y, ...]` per train: the rails ahead of it (`LuaRailPath` from `current`, at most 400 rails, 1200
over at most 6 trains for a stop) as the joints between them (`get_rail_end`'s locations, a rail's
middle where there is none), fixed, straight runs merged into their two ends. A train without a
path is left out; nothing is sent for a train or stop of another force or none there.

## Space platforms

Space Age's platforms are surfaces like any other: their chunks hold `space-platform-foundation`
tiles in `empty-space` (the client draws space under that, not ground), the hub, collectors and
thrusters are ordinary entities, and asteroids move as movers. Asteroid chunks aren't entities;
`ach` lists them.

`plat` describes each platform of the character's force (`l`, at most 32, by index):
`{i, n (name), st, pa, hub, sp, w?, loc?, nx?, from?, to?, d?, len?, sch?}`. `st` is the state's name in
`defines.space_platform_state` (`waiting_at_station`, `on_the_path`, `paused`, `no_path`...),
`pa` 1 when paused, `hub` the hub's unit number (0 before the starter pack is applied), `sp` the
speed in km/s (one decimal), `w` its mass in kg (`LuaSpacePlatform.weight`, for the remote view's
platform panel). Stopped somewhere, `loc` names the space location, and `nx` where its schedule
takes it next (the current record when that is elsewhere, else the next record that isn't `loc`;
absent without one; the platform panel's "Next stop" while it waits); travelling,
`from` names where it left and `to` where it is heading (the connection's ends, turned round
when it travels the connection from its `to` end: Factorio's `distance` then counts down), `d` is
how far it has come from `from` in thousandths and `len` the connection's length in km. `sch` is the schedule as `{c (current record), l: [station names]}`, absent
without one.

A platform being deleted is in `dl` instead of `l` until its time is up, and leaves `surfs`. A client that gets
a `plat` without `dl` has an older bridge, which knows neither `plat_del` nor `plat_name`. Deleting is refused
while a player or a client's character is on the platform, in its hub or in a cargo pod flying there.

Foundation that breaks (damage of 50, or the way to the hub gone) becomes `empty-space` without any event. The
bridge counts the empty tiles of the platform's subscribed chunks in turn, one chunk every 4 ticks, and sends a
chunk again when they differ from what the client has; `ptd` says which tiles are damaged and still there.

A player reaches a platform by rocket and comes back down in a cargo pod. The bridge's character
has no player to ride them, so `plat_board` teleports it, but only along those routes: up to a
platform stopped at the character's planet (only for a player who may cheat; `ride` takes the rocket), down to the planet its platform is stopped at
(`LuaControl.teleport(position, surface)` moves a character across surfaces). It lands next to
the hub, or at the force's spawn point on the planet. For testing, the console command
`/f3d-platform` lists the platforms, builds one (`new [planet]`: `create_space_platform` and
`apply_starter_pack`, no rocket needed) and moves the character anywhere (`board <index or
name>`, `leave [planet]`).

After a surface change the mod sends `surface` (reliable) and forgets the client's
subscriptions; `plat` and the character's `me` follow at once. The client throws away its
chunks, entities and live layers, moves the avatar, and subscribes around the new position. The
map (`chart`, `tags`) is per surface too: a map open across the change should be asked for again.

## Space Age's screens

`scripts/space.lua`. Machine screens of Space Age's entities (`gui`, see "Machine screens"):

- **Space platform hub** (`kind` `hub`, inventories `chest` and `trash`): `hub` is
  `{i, n, st, pa, sp, w (weight, kg), th: [thrusters, working], fuel: [[fluid, amount, capacity]]
  (the thrusters' fuel and oxidizer), loc? | from?, to?, d?, len? (as in plat), sched, sec, prov
  (provides to other platforms, 0/1), dest (where it can go)}`. `sched` is the platform's
  LuaSchedule as `{current, records: [{station (a space location), wait_conditions, allows_unloading,
  temporary?, created_by_interrupt?}], group, interrupts: [{name, conditions, targets (as `records`),
  inside_interrupt}]}`, all of it sent back as it came but for what the player changed (a temporary stop that came or
  went since is left as the game has it); it is edited with the train
  commands `set_schedule`, `train_go`, `set_interrupts` and `rename_interrupt` on the hub's unit;
  `ints` lists the force's platform interrupt names, as `tr.ints` does the trains'. `sec` is its
  logistic sections, the requests from planets: `[{i, g (group), on, m (multiplier), man (1:
  editable), n (how many requests it holds, the signals and fluids of a group it shares with a
  combinator among them, which aren't in `f` and which `set_section` leaves as they are), f: [[item,
  quality ("" any), min, max (-1 none), import from ("" anywhere), minimum
  delivery count (-1 default)], ...]}]` (`LuaLogisticSection.filters`; the
  first 100 of each section, and more while all sections together show fewer than 400, less when the active ones
  hold more than 700), set with
  `set_section`.
- **Rocket silo** (`silo`, inventories `input`, `rocket` (the rocket's cargo) and `trash`): `rk`
  adds `st` (`defines.rocket_silo_status` name), `auto` (send to orbit automatically, 0/1), `tr`
  (automatic requests from space platforms, `use_transitional_requests`, 0/1), `sp`
  (1 when the rocket inventory carries a space platform starter pack, 0 otherwise), `pf` (1 when
  its rockets need a platform to go to, the prototype's `launch_to_space_platforms`; 0 when they
  just launch, as in the base game; an older mod leaves it out and launches none without one), `pl` (the same as `pf`, under the name
  the silo's window reads), `tl` (1 while travelling to platforms isn't researched, else left out) and
  `to`: `[[platform index, name, state], ...]`, the platforms orbiting this planet that
  `silo_launch` can send its rocket to (`launch_rocket{destination}`: the hub as a `station`, or
  the platform itself while it waits for its starter pack).
- **Cargo landing pad** (`pad`, inventories `chest` and `trash`): `pad` is `{sec, cb?: {read,
  req, empty}}`, its requests from orbit and its circuit settings (absent until it has a control
  behaviour; `set_pad` makes one). A cargo bay opens its hub's or pad's screen (its inventory is
  theirs); one on its own opens nothing.
- **Asteroid collector** (`collector`, inventory `output`): `col: {n, f: [chunk or ""] * n}`.
  Crushers are assembling machines (`crafter`).
- Machines with modules or beacons (`crafter`, `furnace`, `lab`, `silo`, `other`): `eff`, their
  effects in thousandths (`sp` speed, `pr` productivity, `co` consumption, `po` pollution, `q`
  quality), only those not zero. A crafter or furnace whose recipe has a quality has `rq`; crafters,
  hubs and pads list the force's unlocked qualities in `ql` (normal first) when there is more than
  normal. `set_recipe` takes `q`, the recipe's quality.

The space map asks for `smap` when it opens. `plat_new` makes a platform the way Factorio's
remote view does: it waits over the planet for its starter pack, which a silo then launches.
`ach` lists asteroid chunks (they aren't entities; asteroids are movers). `acol` is what the
client needs to draw asteroid collectors' arms reaching for chunks: 2.1.23 shows scripts nothing
of the arms themselves (no count, position or target), so the client picks each arm's chunk from
`ach` as Factorio does (one in the catch circle its filters take, the head flying straight at it
at the arm's speed) and `g` tells it which chunk was really caught. `bq` gives belt
items' quality. `planet` has `nb`: `[[entity proto id, property, min, max], ...]`, the buildable
entities this surface's conditions forbid (pressure, gravity, magnetic field...), and a refused
build says why ("Can't build here: gravity is 0 m/s², it needs at least 0.1 m/s²"). A lightning rod or collector
where the planet has no lightning is listed with the property `lightning` (1 to 1e9), which is no surface property and so
not in `props`.

Recipes have such conditions too (`rdet` `sc`, and a recipe's or entity's `pedia` page): a side without a bound is ±1e9.
`set_recipe` is judged by the machine's surface and `craft` by the character's, and both are refused with the reason.
A client judges with `planet` `props`: by hand with those of the last `planet` that came while the remote view showed no
other surface, in a machine with the latest; with `ic` nothing is forbidden. `/f3d-perf recipe_conditions off`, like an
older bridge: no `sc` and no refusal.

## Explored ground

What a client is sent follows its force's chart, with one team too (map_teams.lua `unknown`; `/f3d-perf chart_gate off`:
`sub` alone decides, as before). A chunk counts as explored when Factorio has charted it
for the force (or a friend that shares its chart), the bridge's own character has been near it, or the force saw it (a
player, a radar, a roboport, a spidertron or a cargo landing pad). Until then `chunk` is `none`, and the other messages about places (`add`, `mv`, `st`,
`hinfo`, `pol`, `terr`...) are about explored ground and the force's own things. Once it is explored the client gets the
chunk without asking again. Ground is generated round the characters, one chunk further than they explore, and round
radars, not for a `sub`. A demolisher partly on explored ground (`seg`) has its other parts at the last one that is. Ghosts,
blueprints and rails go on explored ground; the planners and the copy tool take only what the force sees now ("Planning on the
map" below). What a force explored without a Factorio player is shared by all its clients.

## Other teams

On a server with more than one team (a force besides the client's own, `neutral` and the biters' `enemy`, or a player on
`enemy`), what a client is sent of another team is what Factorio would show its force (map_teams.lua; `/f3d-perf
team_sight off`: all of every team, as before; with one team nothing here applies). A chunk is in sight when Factorio
says so (`is_chunk_visible`), within 2 chunks of the force's bridge characters, under a working radar or roboport of the
force, on its own platform, or in the sight of a friend that shares its chart. In sight another team's things are sent as
the force's own, but never its ghosts. Out of sight:
- `chunk` / `ents`: its buildings as the force last saw them, each `[0, proto id, x, y, dir, extra?]` with no unit number
  and `extra` only for the building's own form. Such a chunk, and one in sight with another team's ghost in it, comes
  without `rv` and `n`: the client keeps no copy to offer in `sub` `h` (one offered anyway gets a snapshot, never `same`),
  and `kept` leaves it out. It is sent again when it comes into sight, and on its turn in the refresh round.
- `add`, `upd`, `del` and every live message (`mv`, `st`, `ts`, `bi`, `bs`, `rc`, `ai`, `fl`, `died`...) say nothing of it, and
  a bolt (`lt`) that one of its rods caught ends where it was heading. Things that
  belong to nobody and would give it away (shots, fire, items on the ground, damage and death effects, sounds) are left
  out of dark chunks too, unless they are of the force's own things.
- `hinfo`, `rblk` and requests that name one of its entities answer as for an entity that isn't there; `pinp` doesn't say it
  (one that no longer exists is in `g`, whoever's it was).
- `chart`: painted from what was last seen, without `st`. `lod`: the same, its `rv` the tick the force last looked there (0
  never); `lodr` revisions don't rise for its changes the force can't see.
- `pl`: its players keep name, colour and online state, with surface and armour ""; `plp` leaves them out.
  A player with Factorio's `show_on_map` off is in no team's `plp`.
- When the client's force becomes another one, or forces are merged, its chunks are sent again and all `lodr` revisions rise.

With one team too, a nest or worm that is built where the client's force does not see it is in no message (nests.lua;
`/f3d-perf nests_seen off`: at once, as before). When the force sees its chunk, or Factorio charts it, it comes as `add`
and the chunk's and region's counts rise, as for something just built. A chunk's `n` counts it all along.

## Map

`map` asks for a low-resolution chart of an area, like Factorio's map: each pixel is the map colour
of the tile at its centre, overdrawn by what covers it, in order ore, then trees and rocks, then
buildings (by their bounding boxes, so a belt shows even when it covers part of a pixel). Colours
are the prototype's `friendly_map_color` / `enemy_map_color` / `map_color`, else Factorio's chart
defaults (utility constants: by type, rails, ghosts, trees, the default friendly and enemy
colours); prototypes flagged `not-on-map` and things that move are left out. The mod sends a
`chart` per chunk, nearest the request's centre first, as many a tick as the work budget allows
(see "Work budget": a busy chunk is read in strips over several ticks); a new `map` replaces a
request still being sent, and at most the 1024 chunks nearest the centre are sent.
`chart`: `n` pixels a side (32 / `res`), `pal` the colours used (`[[r, g, b], ...]`), `px` the
`n * n` pixels row by row from the north-west as 0-based indices into `pal`. `n` is 0 for a chunk
the force hasn't charted. Charts are immediate (not resent): ask again for any that went missing.

`st` (optional, a whole number up to 2^53) is the picture's stamp: what it was made from (the chunk's
change count and its entity count, `/f3d-perf chart_same`), decoupled from `res` so zooming out never
invalidates sharper cached tiles, and left out when the chunk changed while it was being read. A client that holds
pictures lists their stamps in its next `map` (`h`, for chunks in the request at matching or finer resolution),
and a chunk whose stamp is still the same is answered `{"t": "chart", cx, cy, si, same: stamp, pol?, ov?}`: no
picture, the live parts (pollution, signals, robots and the rest of `ov`) as they are now; the client keeps its
picture. A stamp means nothing outside the game and handshake it came from (though the disk map cache saves
stamps per save/surface to reconcile changes across sessions). A bridge before stamps sends neither and ignores
`h`.

`pol` (left out under 0.5) is the chunk's pollution (`LuaSurface.get_pollution`), for the map
view's pollution layer.

`ov` (left out when empty) carries what Factorio's map view switches draw over the chart, for the
character's force's entities whose position is in the chunk (at most 400): `[kind, x, y, ...]`
with `x`, `y` fixed. `["e", x, y, r]` an electric pole and its supply area (half the square's
side), `["w", x, y, x2, y2]` a copper wire from that pole to another (each wire once, from the pole
with the lower unit number), `["t", x, y, r]` a turret and its range (ammo, electric and fluid turrets), `["l", x, y,
logistic, construction]` a roboport's radii, `["s", x, y, name, state]` a train stop (state: 0, 1
disabled by its circuit condition, 2 full: as many trains on the way as its limit; read each time, as
the signals), `["g", x, y, state, chain?]` a rail or chain signal and its `defines.signal_state` (0
open, 1 closed, 2 reserved, 3 reserved by circuit), a chain signal's `defines.chain_signal_state`
after it (0 none, 1 all open, 2 partially open, 3 none open), `["c", x, y, recipe]` an assembler's or furnace's recipe, `["b", x, y]` a
construction or logistic robot, `["a", x, y, r]` an artillery turret and how far the targeting remote can aim it (its gun's
range times the turret's `manual_range_modifier`, with the force's `artillery_range_modifier` as it is when sent; the client
draws these while the remote is held). Radii are prototype values (normal quality). Old clients ignore it.

`rc` (left out when empty, sent on full charts) summarizes resource entities in the chunk in 8-tile cells
for disk-cached map resource labels and tooltips: `[[name, cell_x, cell_y, amount, count, search_radius, fx, fy, yield?], ...]`
where `cell_x`, `cell_y` are `floor(x / 8)`, `floor(y / 8)`, `fx`, `fy` are the cell resource centroid in
1/256 tiles, and `yield` (summed `amount / normal_resource_amount * 100`) is present for infinite resources.

A player charts the map around themselves; the bridge's player-less character doesn't, so while a
client is connected the bridge charts 96 tiles around it every 2 seconds (`force.chart`). In
single-player the player does that. A headless server with no player connected queues those
requests but never carries them out (`is_chunk_charted` stays false, seen in 2.1.23), so the mod
also keeps the chunks its character has been near in `storage` and counts them as charted.

Tags (`force.find_chart_tags`, `add_chart_tag`, `LuaCustomChartTag.destroy`) are sent as `tags`
after `map`, after `tag_add` / `tag_del`, and when they change in the game. A tag can only go
where the map is charted (otherwise a `msg`). Pings (chat GPS links) aren't covered. `tag_move` (M5,
Factorio's move-tag) puts a tag somewhere else: 2.0.68 made `LuaCustomChartTag.position` writable; where
writing it fails, the tag is made again there with its text, icon and last user and the old one destroyed.

The map search (M4, the remote view's Search: FFF-400, FFF-426; 2.0.0's "surface wide search for recipe
production, resources and train stations"): `msearch` names the text and the prototypes whose names in the
player's language hold it (the client's locale; the mod has no player to translate for). A recipe matches
when its name or a product's is among them, or the text with hyphens for spaces is in its name (a furnace's
last recipe when it has none now); a resource the same way by its name or what it is mined into; a train stop
when its name holds the text. One search runs at a time (a new `msearch` replaces it), a 128-tile square at a
time in rings out from the map's middle under the work budget (half of it; job `msearch`), as the radars'
scan does, until a whole ring holds nothing; only squares with a chunk the force has charted are looked in.
Machines and stops are read; resources are counted by the game per chunk and per 8-tile cell, never read one
by one. Items in chests and on belts aren't searched (Factorio leaves them out too: FFF-400).

Other surfaces (Factorio's surface switcher on the map): `surfs` (reliable, at the handshake and
whenever the list changes, checked every 5 s) lists what the map can show: `[[index, name, planet,
platform name, platform index], ...]`, the planets that have a surface (`planet` is its name,
`platform name` "") and the force's space platforms (`planet` "", `platform index` as in
`plat`). `map` takes an optional `si` (a surface index from that list): its charts and tags are
that surface's; without it, or with a surface that doesn't exist, the character's. `chart` and
`tags` carry the `si` they show. `tag_add` and `tag_del` take an optional `si` too. Only the
character's surface is charted around it; other surfaces show what the force charted there.

Planning on the map (Nauvis `map-planning`): `build`, `blueprint`, `decon`, `upgrade`, `copy`, `paste`, `tile` and
`rails` take an optional `si`, the index of the surface the 2D map shows. With it they act on that surface as from the
remote view, whatever the world streamed is (`view`): `build`, `tile` and `rails` place ghosts only, and nothing is
measured from the character. A surface the force can't look at is refused ("You can't build on that surface"). The
welcome's `psi` = 1 says the bridge takes `si`; to an older one the client sends none and plans on the character's
surface only.

Blueprints and ghosts go on any land the force has charted. `decon`, `upgrade` (and their cancelling) and `copy` take
only what the force sees now, chunk by chunk, with or without `si`, as Factorio's planners skip the fog of war: the
chunks charted round the character (hello `chr`, at least 5 x 5), 5 x 5 round every other Zenith character of the force,
those in reach of a working radar, landing pad or roboport, and those visible by the game's own word (map_teams.lua). Nothing in sight at all: "Cannot build in fog of war." (or "Cannot build in an uncharted area"), with `ls`.

More than 64 x 64 tiles (or a crowded smaller area) is marked, upgraded or copied in slices over the next ticks under the
work budget (queue `area_jobs` in `wb`; area_jobs.lua). A mark's `hist` comes at once with `n` 0 and again with its count
when it is done; `undo` meanwhile stops it, and what comes after it over the same ground of the same surface waits for it.
A big cut's comes when its copy begins. Undoing or redoing more than 300 parts goes the same way; every other undo is done
at once, except of marks where the undo of others is still running. A big copy sends an empty `clip` first. `/f3d-perf area_slices off`: in one tick, as
before. Ghosts placed by a plain click or drag (`build` `ghost: 1` with `st`, without `bm`) are one `hist` a drag
(`/f3d-perf ghost_undo off`: none, as before); without `st` they are not remembered.

Remote building: ghosts (`build` with `ghost`), `blueprint`, `paste`, `decon` and `upgrade` need
no reach, but only work where the force has charted the map, as in the game ("You can't build in
an uncharted area" otherwise). The client's remote view builds ghosts only.

### Distant Horizon

For exploration mist or distant terrain and silhouettes (`lod.lua`), a client sends `"lod": 1` in `hello`
(answered with `"lod": 1` in `welcome`) and queries over `lod_sub` without ever generating new
chunks (`request_to_generate_chunks` is never called).
- With `hello.fc = 1` and `hello.lod = 1`, the reliable `welcome` and local `surface` messages
  can include `fog`, a flat array of up to 496 sorted, non-overlapping integer triples
  `[cy, x, count, ...]`. A run covers `count` chunks starting at `(x, cy)` along positive X.
  The window extends at most 15 chunks from `floor(x / 8192), floor(y / 8192)` using the message's
  fixed-point character coordinates. The bridge checks generation and current chart access for
  every included chunk. Empty charts, remote views, platforms and older peers omit this field.
  This data only primes normal exploration fog. It cannot satisfy a full map request. The first
  complete `lodm` replaces it, even if empty.
- `lod_sub` `act: "map"` (`si`?, `q`?) streams paginated `lodm` row-runs of charted chunks (`[]`
  when empty) followed by `lodr` of non-zero 16x16-chunk region revisions.
  With distant terrain off, mist still asks for this overview. The client retries after 2.5 seconds
  of silence until the first complete chart arrives. A same-surface retry during the scan updates
  the reply ID without restarting the scan. Once the first page goes out, the remaining pages
  keep that ID. Busy ticks still scan up to 256 chunks and can send one chart page through a full queue.
- `lod_sub` `act: "revs"` (`si`?, `q`?, `rg`: up to 512 `[rx, ry, rev]` entries) immediately returns
  `lodr` listing only regions whose revision differs from `world.region_rev(si, rx, ry)`.
- `lod_sub` `act: "want"` (`si`?, `res`: 2/4/8/16/32, `c`: up to 256 `[cx, cy]` chunks) replaces the
  LOD queue and streams immediate `lod` messages (`none: 1` for uncharted/ungenerated chunks, else
  `rv`, row-major `n*n` tile RLE `tl`, and entity RLE `el`, strip-sliced under `budget.lua` for
  `res` 2 and 4). `act: "stop"` clears pending LOD work.

## Fluids and power

Fluid contents come from each entity's fluid storages (2.1 has no `LuaEntity.fluidbox`:
`fluids_count`, `get_fluid(i)`, `get_fluid_capacity(i)`); amounts and temperatures are rounded to whole numbers. Wires come from 2.x wire
connectors (`get_wire_connectors(false)`, each connector's `wire_type` and `connections`), read
when a record is made. 2.x raises no event when a wire is added or removed between two existing
entities, so every 30 ticks the mod compares the wires of poles, power switches and combinators
within the focus radius with its last look and sends an `upd` for each one that changed. Power:
`status` of `no_power`, `low_power` or `not_plugged_in_electric_network` (2). 2.1 gives a consumer
out of reach of every pole `no_power` too (`not_plugged_in_electric_network` is for generators), so
`no_power` with no `electric_network_id` is also 2. Heat: `temperature`
of entities with a heat buffer. Pipe connections (`extra.pc`) come from
`get_fluid_box_pipe_connections`; building, rotating or removing anything with fluid boxes sends an
`upd` for the pipes around it (a removal on the next tick, once it is gone). Machine screens also
carry `status` (the entity status name), `fb` (`[[fluid or "", amount, capacity, temperature],
...]` per fluid box), `pw` (how full the electric buffer is, in thousandths, for electric
machines) and `temp` (whole °C, for entities with a heat buffer or heat energy source). Old clients ignore all of these; the
protocol version stays 1. The client (`wires.gd`) draws a wire listed by both ends once, owned by the
end with the lower unit number, attached at the pole's `connection_points` (scaled to 3D).

## Factorio's world controls

A player's cursor, clipboard, undo history and statistics GUI belong to the player; the bridge's
character has none (`scripts/ui_actions.lua`). So the client keeps what is held (and the stack's
slot), the copied entity for settings and the undo history of its own building and mining (undo
marks what it built for deconstruction, or puts a ghost where it mined; redo the other way), and
the mod keeps the clipboard: a blueprint in a script inventory (`game.create_inventory(1)`, in
`storage`), filled by `create_blueprint` and built with `build_blueprint`. Copied settings use
`LuaEntity.copy_settings`; flipping `LuaEntity.flip` (`mirroring` before 2.1.7; the entity record carries it
only for inserters, drills and storage tanks, `mi`, so the client draws other flipped entities unflipped). The game's chat reaches the client through
`on_console_chat`; console commands can't be run by a mod for a player-less character, so the client
runs them over RCON when it started the server. Old mods ignore these commands; old clients ignore
`eprops`, `ai`, `clip`, `chat` and `stats`. The protocol version stays 1.

## Machine screens

The client sends `open` for an entity; while it is open the mod sends `gui` twice a second.
`kind` is `container` (chests), `crafter` (assembling machines), `furnace`, `lab`, `combinator`,
`train` (locomotives and wagons), `stop` (train stops), `roboport`, `inserter`, `splitter` (and lane
splitters), `switch` (power switches), `turret`, `vehicle` (cars, spidertrons), `pole`, `silo` (rocket
silos), `panel` (display panels) or `other` (anything else with a fuel,
burnt-result, output or module inventory, or on a circuit network; entities with none of these
can't be opened). `inv` is an object from inventory role to `[[item, count], ...]` (qualities
summed), with the roles the entity has: `chest`, `input`, `output`, `fuel`, `burnt`, `modules`,
`cargo` (cargo wagons), `ammo` (artillery wagons), `trash` (requester and buffer chests), `robots` and
`repair` (roboports), `turret_ammo` (turrets), `trunk` and `car_ammo` (vehicles); a space platform
hub's and cargo landing pad's main inventory is `chest`. Like other lists, an empty one (or an `inv` without roles) may arrive as `{}`. `rl` lists the recipes the machine can make for the character's force: enabled, not
hidden, in one of its crafting categories. It is resent every 10th message (5 s) in case one is
lost or research unlocked more.

Entity windows beyond inventories (`scripts/entity_ui.lua`): an inserter has `ins`: `{n (filter
slots), f ([item or ""] by slot), st (stack size override, 0 none), max (the most it can carry),
use (0/1) and m (whitelist / blacklist) when it has filter slots, q? and qc? (quality, `""` any, and
comparison by slot, only when a filter is more than a name of normal quality)}`; a splitter `spl`: `{i, o (left,
none, right), f (filter item or ""), q?, qc? (the filter's quality and comparison, when the quality isn't normal)}`; a loader (kind `loader`) `ldr`: `{n (filter slots), f ([item or
""] by slot), q? ([quality or ""] by slot, when one isn't normal), m (none: filters off, whitelist,
blacklist)}`; an infinity chest `inf`: `{f: [[slot, item, count, mode, quality], ...], rm (0/1: items without a
filter are removed)}`; an infinity pipe `ipf`: `[fluid, percent, mode, temperature]`, `{}` without a filter; a
linked chest `link` (its link's number); an electric energy interface `eei`: `{prod, use (joules a tick), buf
(joules)}` (these four set with `set_editor_entity`; `open` refuses an entity whose prototype's `gui_mode` is
`admins` on a server, unless the player who is played is an admin; a client that plays the bridge's own
character is none, unless it is the first client and `/f3d-player none` was given in Factorio or over RCON; an
admin picked with `/f3d-player` in Zenith's own console doesn't count, and a client of the relay (`rl`) never does); a chest whose inventory supports a bar `bar` (how many slots
machines may use; its size when unlimited); a power switch `sw` (0/1); a rocket silo `rk`:
`{parts, need, st, auto, to}`; a display panel `dp`: `{text, icon, show (always in Alt-mode), chart (show in
chart), msgs: [{text, icon, cond}, ...] (with a circuit network, the first message whose condition
holds is shown)}`. An inserter's `ins` also has `sp` (spoil priority) where the game has it and `h`
(`[item, count]`, what its hand holds, absent when empty). A cargo wagon has `bar` too (`set_bar` moves
it). A cargo wagon, car, tank or spidertron has `wfl`: the slot filters of its cargo or trunk, `[[slot, item], ...]`. Anything with a burner has `bu`: how much of the fuel item burning now is left, in thousandths
(Factorio's red bar beside the fuel slot). A car, tank or spidertron has `guns` (its gun items in slot
order, each over its ammo slot) and `veh`: `{grid (0/1: it has an equipment grid), lbl (a
spidertron's name), at ([without gunner, with gunner], 0/1: a spidertron's auto targeting)}`. An
artillery turret or wagon has `art` (auto targeting, 0/1). A storage tank, pipe or pipe-to-ground has
`pl`: `[fluid or "", amount, capacity]`, the fluid segment its fluid box is in (Factorio's "Pipeline
contents"). A combinator has `desc` (its description). Lamps, train stops,
locomotives and spidertrons have `col` (`[r, g, b]`, 0-255) and a lamp `ao` (always on, 0/1); a pump `pf` (its fluid filter, `""` none); a turret
`tgt`: `{l: [entity names], ign (0/1)}`; a programmable speaker `spk`: `{vol (0-1), mode (local,
surface, global), poly, vctl (volume controlled by signal), vsig, inst, note (from 0), pitch (signal
value is pitch), stop (stop playing sounds), al: {show, map, icon, msg} (its alert), il:
[[instrument, [note, ...]], ...]}`. Space Age's hub, landing pad and asteroid collector,
module effects and quality: see "Space Age's screens" (an asteroid collector's `col` is its
filters, a dictionary, not a colour). Accumulators, radars, tanks, pipes, heat pipes, land mines,
plain belts, beacons and the like open with their status, energy, fluids, signals and circuit
settings. What opens nothing in 2.1.23 opens nothing here either, silently: steam engines and
turbines, solar panels, walls, gates, underground belts, rails, rail ramps and supports, plants,
robots, fluid wagons, lightning rods and collectors, fusion generators, thrusters and a cargo bay
on its own (one against a hub or landing pad opens that); every buildable entity was opened in the
real game for this list (tools/ui_reference `--only rules_openable`). A pole's
electric network statistics come with `stats` (kind `electric`).

Production windows (`scripts/machine_info.lua`), what Factorio's windows show beyond inventories,
each field only where the entity has it: `rd` (crafters, furnaces and rocket silos with a recipe):
`{i: [[type, name, amount], ...], o: [...], e: seconds}`, the recipe's ingredients and products
(averaged over ranges and chances), with `od`, `[[chance, lowest, highest, extra?], ...]` of the products (as `rdet`'s `detail`), when one has
a chance or a range; `rp`, a furnace's previous recipe while it has none;
`fixed: 1`, an assembler whose recipe can't be changed (the captive biter spawner); `pb`, the
productivity bonus in thousandths (when above zero) with `bp`, the bonus progress (thousandths);
`bn`, the fuel left in the burning item (thousandths of its fuel value; 0 when nothing burns);
mining drills `mp` (progress, thousandths, from `mining_progress`, else `crafting_progress`), `mt` (the resource entity's
name) and for fluid resources `mr` (yield per second in hundredths); `tc` (temperature in
hundredths of a degree; `hinfo` sends the same `tc`? beside its whole-degree `temp`, an older bridge
doesn't and the client shows `temp`) with `tmax` (the heat buffer's maximum); labs `li`, the science packs they
take (with the recipe list's messages) and `ld`, `[[slot, thousandths], ...]`, what is left of the pack the lab has started
on for the slots holding it (`get_stored_durability`); `lgs`, the force's logistic group names
(`get_logistic_groups`) for entities with logistic sections, with the recipe list's messages; a
rocket silo's `rw`, `[grams in the rocket, grams it lifts]`; `lc` for requester and buffer chests,
landing pads, rocket silos, roboports and spidertrons: `{tu, rb?, on?, mv?, no_tu?, in_net?, del?, pick?, sec}`
(trash unrequested, requester's request from buffer chests, enabled, logistics while moving, network status, incoming/outgoing transfers, logistic sections as in the
hub's `sec`; `set_section` edits them on chests, roboports and spidertrons too). With `rl` comes `rg`: `[[group, group order,
subgroup order + " " + subgroup, order], ...]` by recipe, for the recipe chooser's item group tabs.
A rocket silo also has `recipe` and `pr` (its rocket parts). Old clients ignore all of these.

`set_recipe`, `take` and `put` act on the open screen only, and only if `u` matches it and the
character can still reach it (`LuaControl::can_reach_entity`, measured to the entity's edge). The mod closes the screen (`gui` with `closed: true`, and a `msg`
saying why if there is a reason to give) when the entity is gone or the character walked out of
reach; it forgets it when the client times out or restarts. The client also drops the screen
after 3 s without a `gui` message. Old clients never send `open`, so the protocol version stays 1.

## Information windows

Factorio's alerts, Factoriopedia, the logistic networks window (L) and the richer statistics.
Added in protocol 1: old clients ignore the new messages, and old mods don't answer the new
commands (the client then keeps its own guesses for alerts).

**Alerts.** `LuaPlayer.get_alerts` needs a player, so `alerts.lua` works them out for the force:
`destroyed` (`on_entity_died`, 30 s), `attack` (`on_entity_damaged` by another force, 5 s after the
last hit), `fire` (a turret of the force did the damage, 5 s), and from a pass over every surface
chunk by chunk (32 chunks / 40 entities a tick, at most every 10 s; one pass took 145 ms in one go
on a large save): `no_ammo` (an ammo turret's `turret_ammo` inventory is empty), `unplugged`
(status `no_power` with no electric network), `no_fuel` (subject: `no_fuel`, or its burner's usage when
that isn't `fuel`: `nutrients` for a biochamber, `food` for a captive biter spawner), `output_full`, `depleted` (machine statuses; no power
and low power aren't listed, as Factorio has no alert for them: the no-power icon comes from `pw`), `no_material` (a ghost inside a roboport's construction area,
`find_logistic_networks_by_construction_area`, whose networks lack its item; subject: the item),
`no_robots` (no construction robot free there), `launch` (a rocket silo waiting for space in its
destination or without a hub or pad) and `collector` (an asteroid collector that is full); every
40 ticks one of `no_repair` (a damaged building of the force in a construction area without repair
packs), `train_fuel` (a train, automatic or manual, with a locomotive whose fuel is empty), `train_dest_full` (an automatic train waiting because its destination stop is full: the `Zzz` alert), `train_path`
(`no_path`), `platform_path` (a platform with `no_path`) and `platform_storage` (a hub whose main
inventory is full). Each kind lists at most 40 entities, on the character's surface first and
nearest the camera first; `count` is the full number. A ghost's `name` is the entity it will
build. `pipeline` (L11, `/f3d-perf pipe_alerts`): a fluid segment whose pipes have the status `pipeline_overextended`
(its extent box wider or taller than UtilityConstants' default_pipeline_extent, 320 tiles), one entity a segment: the
segment's entity nearest the line 320 tiles in from its far (east or south) edge on each side over the limit, where a pump
would split it (as the icon stood in the owner's video); found by the pass (pipes, pipes to ground and storage tanks at a
quarter of a machine's cost) and, round the focus, the tick after a pipe-type entity or pump is built, removed or turned
on a pipe, and `no_storage` / `no_roboport_storage` from `force.logistic_networks` when active providers have items with all storage chests full or roboports lack free robot slots.
`unclaimed`, `platform_tiles`, `fluid_mixing` (`/f3d-perf owner_alerts`): from the owner's `get_alerts`, only where the
character is a player's. `expansion` (`/f3d-perf expansion_alerts`): biters built a base on a chunk the force has charted
(`on_biter_base_built`), one entity a chunk, kept 30 s; a client that doesn't know the kind leaves it out.
`no_network` (`/f3d-perf net_icons`): a logistic chest, infinity chest or rocket silo of the force whose status is
`out_of_logistic_network`, found by the pass (which reads logistic and infinity chests for it): Factorio's no-network
icon over it (its prototypes' `render_not_in_network_icon`); the client draws the icon (Interface → "Show missing
logistic network icon") and keeps it out of the alert bar. `custom` (only for a client whose hello says `spks`): a
programmable speaker of the force with "Show alert", on any surface, while its circuit condition holds, it is wired and
has power, and for 10 s after (speakers.lua). For a client whose hello says `calerts` also the custom alerts mods
raised for the client's own player (`LuaPlayer.get_alerts`, mod_alerts.lua, `/f3d-perf custom_alerts`), a
speaker's own left out: the same shape, the message a string or a LocalisedString, unit 0 without an entity, on the
map 1; none for a character no player has. Not covered:
`fluid_mixing`, `unclaimed_cargo`, `platform_tile_building_blocked`, `collector_path_blocked`
(no API shows them).
`unplugged` round the client's focus doesn't wait for the pass (J5): inside the square `pw` reads
(the focus square, once a second) the list is that read's machines of the force not connected to
any pole, and when a pole or an electric machine is built or removed there the machines within the
widest pole's supply area of it (plus 10 tiles) are read again the next tick. Either sends `al` at
once when the list changed (at most every 6 ticks). Outside the square the pass's results stand.
`no_ammo`, `no_fuel` and `depleted` (a mining drill with status `no_minable_resources`: Factorio draws its
resources-depleted icon over it, J27; the pass finds them too) work the same way round the focus (J22, J28):
the read that lists the unplugged machines reads every electric type's status, which gives the machines out of
fuel and the drills with nothing left to mine, and also reads the square's ammo turrets (`turret_ammo` empty),
boilers, burner generators and reactors (`no_fuel`). A turret or one of those burners built or removed is read
again the next tick; after a `take`, `put`, `move`, `xfer`, `fast` or `drop` the buildings within the
character's reach (and 3 tiles) are read again 2 and 20 ticks later (a burner takes fuel on its next update).
`/f3d-perf status_near` off: those three kinds from the pass alone, as before.

**Factoriopedia.** `pidx` lists what Factoriopedia's grid shows: items, fluids, entities that no
item builds (trees, rocks, enemies...), tiles no item places, recipes not named after an item or
fluid, technologies (group `technologies`), planets and other space locations, space connections, qualities; hidden
ones (`hidden`, `hidden_in_factoriopedia`, parameters) are left out. `pedia`'s `d` depends on the
kind (all fields optional): every page `group`, `sub`; items `type`, `stack`, `fuel` (J), `fcat`,
`facc`, `ftop`, `burnt`, `place`, `tile`, `equip`, `weight`, `spoil` (ticks), `spoil_to`, `module`
(effects), `mcat`, `tier`, `ammo`, `made` / `used` / `recycle` (recipe names), `mined` (entities),
`rocket` (launch products), `entity` (the page of the entity it builds); fluids `temp`, `max_temp`,
`heat` (J/°C), `fuel`, `made`, `used`, `mined`, `tiles`, `pumped`; entities `type`, `hp`, `res`
(`[[damage type, flat, percent], ...]`), `hres` (1: items' tooltips list the health and resistances, the
prototype's `hide_resistances` false, as walls, gates and turrets have it; by type where the runtime
doesn't give it; left out otherwise), `size`, `sc` (its surface conditions, `[[property, min, max], ...]`), `etype` (electric, burner, heat, fluid, void),
`drain` (W), `energy` (W, the maximum use), `power` (W), `poll` (`{pollutant: per minute}`), `craft`,
`mine_speed`, `belt` (items/s), `research`, `rot` (°/s), `modules`, `effects`, `cats`, `recipes`,
`mine` (`[[type, name, amount], ...]`), `mtime`, `fluid_req`, `items`, `next`, `wire` (poles),
`supply`, `range` (an artillery turret's from its attack), `under`, `inv`, `mradius`, `can_mine`, `packs`, `fuels`, `speed` (units),
`tur` (turrets' attack, `/f3d-perf pedia_turret`: `rate` shots a second, `minr` minimum range, `mrange` an artillery
turret's manual range, `cats` ammo categories of ammo/artillery turrets, `dmg` `[[damage type, amount], ...]` of an
electric or fluid turret's own shot before `dmod`, its damage modifier when not 1, `fluids` `[[fluid, damage modifier], ...]`);
an item's `dmg` also counts the damage of the projectile, beam or stream its delivery names (`/f3d-perf pedia_dmg_follow`);
recipes `ing`, `prod` (`[[type, name, amount], ...]`, amounts averaged over chances, ranges and
`extra_count_fraction`), `prod_detail` (`[[chance, lowest, highest, extra?], ...]` as `rdet`'s, one a product, when one has a chance or a
range; so `mine_detail` beside an entity's `mine` and `rocket_detail` beside an item's `rocket`), `time`,
`sc` (as an entity's), `cats`, `made_in`, `unlocked`, `enabled`, `poll_mult`, `max_prod`, `effects`; technologies `pre`,
`succ`, `cost`, `count`, `time`, `formula`, `level`, `max_level`, `effects`, `trigger`, `state`,
`saved`; tiles `walk`, `friction`, `absorb`, `items`, `mine`, `mtime`, `fluid`, `color`,
`foundation`; planets and space locations `props` (a planet's surface properties: what it names, the
rest at the property's `default_value`; raw values), `times` (those counted in ticks, `is_time`), `dist`, `solar`, `kind`,
`links` (`[[location, length], ...]`), `only_recipes` and `only_entities` (names: what no other planet's or platform's
surface conditions allow), `contains` (`[[kind, name], ...]`: the entities its map generator places, then its waters'
fluids), `asteroids` (`[[kind, name], ...]`), `unlocked` (technologies); space connections `from`, `to` (location names), `length` (km), `spawns` (`[[kind, name, [[distance, probability], ...]], ...]`); qualities `level`, `next`, `prob`, `color`, `mult`.

## Riding to a platform

As in Factorio 2.x, the character goes up in a rocket and lives in the platform's hub:

- `ride {u, to}` from an open silo with a rocket ready: `LuaEntity.launch_rocket(destination, character)`
  puts the character in the rocket's cargo pod (it works without a player in 2.1.23). `me` then
  carries `pod`, `ps`, `up`, `gx`, `gy` every 2 ticks. Seen in 2.1.23: about 8 s `awaiting_launch`
  (the rocket rises out of the silo, the pod's `y` hardly moves), then `ascending` for 20 s while
  `y` runs north of the silo (Factorio draws height as a shift up the screen: 7 tiles by 5 s, 200 by
  20 s), `surface_transition` for a moment, then `surface` (the platform) with the pod `descending`
  for about 5 s from 40 tiles out onto the hub, `parking` 1.5 s at the hub's hatch, and the
  character is inside the hub (`me.hub`, `x`, `y` the hub's).
- Inside the hub the character can't walk, mine, pick up or drop; `build`, `tile` and `rails`
  place ghosts, and screens on the platform open as from the remote view (`rv`: settings only,
  except the hub itself, which is in reach: its `gui` has no `far` though the `open` had `rv`, and
  items move between it and the character; any other platform's hub is `far`).
- `land` from the hub: 2.1.23 won't put a character that is inside a hub into a pod and won't
  teleport it on its own surface, so the mod hops it to the planet and back beside the hub in the
  same tick, then the hub's pod takes it. The pod waits 1.5 s, climbs 7 s (`up` 1, ground point the
  hub), changes surface (`surface`) and comes down for 10 s onto the landing pad or the spot beside
  the spawn (`up` 0, `gx`, `gy` that spot). Then `me` has no `pod` and the character stands there.
- While riding, the commands that act on the world are refused with a `msg` ("Not while flying").

## Mods' graphics

The runtime API gives no icon or sprite paths, so the bridge lists every prototype's graphics at the
data stage (`data-final-fixes.lua`, `scripts/gfx_extract.lua`) as file names and numbers, written as
JSON text in parts of about 30 KB into a `mod-data` prototype, `zenith-graphics` (read at runtime
through `prototypes.mod_data`). The client reads the pictures from the mods' own folders and zips
(`mod_files.gd`) and keeps the list per fingerprint (`user://mod-graphics/<gf>.json`), so the same
mods a second time send nothing. docs/MOD-GRAPHICS-PLAN.md has the plan.

| Message | Way | Fields |
|---|---|---|
| `gfx` | client → mod | `fp` (the welcome's `gf`), `need`? (part numbers; all when left out): send those parts. Asks for another fingerprint are ignored |
| `gfx` | mod → client, unreliable | `fp`, `part` (1-based), `parts`, `d`: that part's object. A few go out a tick under the work budget (queue `gfx` in `wb`); the client asks again (`need`) for parts still missing after 2.5 s |

`d` holds any of these sections; each name is in one part only:

- `icons`: `{kind: {name: layers}}`, kind one of `item` (every item type), `fluid`, `recipe` (only
  when its icon isn't its item's or fluid's; without an icon of its own its main product's),
  `technology`, `virtual-signal`, `entity` (only when no item has the name), `tile`, `equipment`,
  `item-group`, `quality`, `space-location`, `space-connection`, `asteroid-chunk`, `shortcut` (from list format 4). Layers are
  `[[file, icon_size, tint or null, scale or null, shift or null], ...]` as `client/data/icons.json`,
  the file as Factorio writes it (`__mod__/graphics/...`), the tint 0-1 `[r, g, b, a]`.
- `tiles`: `{name: {main?, mat?, layer, group, water, map?, fx?, tint?, liq?, bank?}}`: `main` the variants
  `[[file, count, size, x, y, line_length, probability, weights or null, scale], ...]`, `mat` a material
  background `[file, count, scale]` (scale as the prototype: 0.5 for the usual 64-pixel tiles), `layer` and `group` (layer group) as the prototype, `water` 1 when its
  collision mask has `water_tile` but not `empty_space`, `out_of_map` or `lava_tile` (Space Age's empty space,
  out-of-map and lava carry `water_tile` too), `map` the map colour 0-1, `fx` the picture of its effect when that
  is a wetland-water shader, `tint` the prototype's tint over its pictures `[r, g, b]` (0-1; absent: none), `liq` how the
  game's water shader colours the tile, `[r, g, b, a, dark]` (its `effect_color` 0-1 and the effect's first `dark_threshold`;
  water and wetland-water shaders only), `bank` the picture of a ground's transition to water and 1 when it slopes in like
  a beach, else 0: `[file, 0 or 1]`. Older bridges send none of the three: a mod's floor is then drawn untinted, its water in
  its picture's own colours, its shore without earth.
- `decor`: `{name: {layer, box, pics, more?}}` as `client/data/decoratives.json`, files as above: `pics` the first
  eight pictures `[[file, x, y, width, height, scale, shift x, shift y, tint?], ...]`, `more` the others the same way
  (always there, maybe empty, from a bridge that lists tints; without it the client takes tints and further pictures of
  Factorio's own decoratives from its index). `tint` is `[r, g, b, a, how]`, how 1 for a tint blended over the picture
  as an overlay, 0 multiplied; left out when it changes nothing. An older client ignores `tint` and `more`.
- `sprites`: `{name: [[file, x, y, width, height, scale, shift x, shift y], ...]}`: `sprite` prototypes' layers, bottom first (mods' GUI pictures: a button's SpritePath that names a sprite, `se-...`); from list format 2.
- `ents`: `{name: {n?, e?, s?, w?, kn?, ke?, ks?, kw?}}`: each direction's picture at rest as layers
  `[[file, x, y, width, height, scale, shift x, shift y, tint or null, anim?], ...]`, shadows, lights and
  glows left out, and `k*` what a machine adds while working (its working visualisations, without
  lights), for buildings Zenith has no model of. `anim`, on a layer whose frames run: `f` frame count,
  `l` frames a line (0: all on one), `s` frames a tick, `x`, `y` the sheet's corner, `o`? the first
  frame's index (a rotated animation's direction), `q`? the frame order (1-based), `m`? run mode, `r`?
  repeat count, `fs`? the files of a `filenames` sheet with `p` lines a file, `st`? stripes
  `[[file, frames across, frames down, x, y], ...]`. From list format 4 also, places in 1/64 tile on the picture (x to the
  right, y down, from the entity's middle), whole numbers:
  - `cp`?: where wires meet it, a row for each of its forms, one when all are the same: `[red x, y, green x, y]`, or with
    copper before them `[copper x, y, red x, y, green x, y]`; null for a colour (or a row) without a place. The rows are in
    Factorio's order: most entities the directions from north round (4, 8 or 16), a belt crossing, horizontal, vertical, SE, SW,
    NE, NW, a pipe or heat pipe by its connections as `pc`, a loader four out, then four in, a pole its four pictures. A signal's on elevated rails aren't in it.
    `cp2`?: the same for the second connector (`wn`): a combinator's output, a power switch's right side. `cpf`?: `cp`'s rows
    for a machine that stands flipped (`extra.mi`; `circuit_connector_flipped`), only where they are others: the recycler's.
  - `st`?: the lamp that shows a machine's status: `c` its eight colours `[r, g, b, a]` 0-1 or null for none, for idle, nothing
    left to mine, full output, input missing, disabled, no power, working, low power (which `mst` code takes which is
    in "Machine status and speed"); `n`, `e`?, `s`?, `w`? its picture as above, `p`? where its light is, x and y for north, east, south, west.
  - `sy`, `sp`?: a combinator's display: `sy` a picture for each `op`, `[file, x, y, width, height]`, or `[x, y]` when the rest is
    as in the one before, null for none; `sp` `[scale, x, y (north), x, y (east), x, y (south), x, y (west)]`, their middle.
- `looks` (from list format 4): `{kind: {name: value}}`, facts for drawing that are no pictures. A colour is
  `"rrggbbaa"`, four colours a list (primary, secondary, tertiary, quaternary) with null for one not set.
  - `rt` `{recipe: n}` and `tl` `{"n": four colours}`: the tints a machine shows while making it (most recipes share theirs).
  - `vt` `{entity: [[file, which of the four (1-4), 1 if drawn at rest too], ...]}`: the pictures that take a recipe's tint, every
    direction's and layer's file.
  - `rs` `{resource: [amount, ...]}`: its richness stages, richest first; not for one with a single stage (oil).
  - `bt` `{module: four colours}`: what it gives a beacon's lights; `bn` `{beacon: colour}` without a module.
  - `nw` `{entity: 1 copper, 2 circuit, 3 both}`: wires Factorio doesn't draw at it.

A mod that changes graphics in its own `data-final-fixes` after the bridge's is missed. When the data
stage couldn't make the list there is no `gf`, and the client uses its own indexes as with an old
bridge.

## Messages for add-ons and their mods

A Zenith add-on changes the game only through a Factorio mod of its own (docs/ADDONS.md, "Messages to
your Factorio mod"). `ext` carries their messages; the bridge (`scripts/link.lua`) never looks inside.

| Message | Way | Fields |
|---|---|---|
| `ext` | client → mod | `ch`, `d` (any JSON but null). Nothing else |
| `ext` | mod → client, unreliable | `k`, `ch`, `d` |
| `ext` | mod → client, unreliable | `k`, `ch`, `err` (no `d`): the channel's mod's handler failed on a message (its error's text, at most 1000 bytes), or "closed after repeated errors ..." |
| `welcome` | mod → client | `ext` 1: this bridge carries them |

- **Channels:** a Factorio mod's name (`[A-Za-z0-9_-]`, Factorio's rule for mod names), optionally `/`
  and a topic without control characters (`my-mod`, `my-mod/state`); at most 128 bytes.
  Not the bridge's own name (`factorio-3d-bridge`). The bridge drops a message whose mod isn't in
  `script.active_mods`, and one from a client whose handshake isn't done (before its welcome).
- **Caps:** a message's datagram (the whole JSON line) at most 4096 bytes, both ways. The bridge counts
  each client's messages each way apart, in that client's state in `storage` (the same on every peer):
  at most 60 messages and 32 KB per 60 ticks; past it, messages in are dropped and `send` answers
  false. The client holds each channel to 20 messages a second (`api.game.send` answers false).
- **Best-effort both ways.** Client to bridge is a datagram like every command; bridge to client goes out
  at once (`transport.send_text`), not through the reliable outbox, so it is neither delayed behind
  chunks nor resent. A lost message stays lost: send the state you want and repeat it while it holds.
- **Before a welcome with `ext`, or for a mod not in the game, nothing is queued:** the client sends
  nothing, the bridge drops it.
- **On the bridge's side** a message is raised, after the packet's handler returns, as the event
  `remote.call("zenith", "on_message")` names: `{client, channel, data, player_index, machine}` (`client`
  the client's id, its UDP port; `player_index` the player playing its character, nil for the bridge's
  own; `machine` the packet's `player_index`, 0 on a server). `on_client` names the event a client coming
  or going raises: `{client, joined, player_index}`. A mod answers with `send(client, channel, data)`
  (true, or false and "no such client", "bad channel", "bad data", "too big", "too many"); `clients()`
  lists `{client, player_index}`, the first client first; `character(client)`, `player(client)` and
  `name(client)` are that client's; `link()` is 1. The event ids aren't saved: a mod asks for them in
  `on_init` and `on_load`. Clients a new bridge version drops in `on_configuration_changed` leave on the
  first tick after it (their events wait in `storage.f3d_link_later`), once every mod has migrated.
- **A mod's error.** An `ext` is a client's packet, which must never stop the game: each event is
  raised in its own `pcall`, so an error in one mod's handler loses none of the others. The bridge logs
  it, naming the mod and the channel (the first 5 in full, then a count every 100), and sends
  `{t: "ext", k, ch, err}` back on that channel to the client the message came from. After 10 errors
  on a channel within 3600 ticks the channel is closed for that client's session (until it says hello
  as a new client): the bridge says so once, in the log and as an `err` ("closed after repeated
  errors ..."), and drops the channel's messages from then on. The counts are in the client's state in
  `storage`, so every peer closes it alike. An `on_client` handler's error is logged only.
