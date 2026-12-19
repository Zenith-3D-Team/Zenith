#!/usr/bin/env bash
# Runs Factorio as a headless server with the Zenith bridge mod and Lua UDP enabled.
# The 3D client then connects to it over localhost.
#
#   server/download-headless.sh            # once: fetch the free Linux headless build
#   server/run-headless.sh                 # new map at server/saves/world.zip, or load it
#   server/run-headless.sh my-base.zip     # load an existing save (the mod is added to it)
#
# Environment overrides:
#   FACTORIO        path to the factorio binary (default: server/factorio/bin/x64/factorio)
#   F3D_UDP_PORT    port Factorio listens on for the 3D client (default 34200)
#   F3D_GAME_PORT   multiplayer port for normal Factorio clients (default 34197)
#   F3D_RCON_PORT   RCON port for tools/rcon.py and tools/live_check.py (default 34198)
#   MAP_GEN         map-gen-settings.json to use when creating a new map
#   MAP_SEED        the map seed when creating a new map (CI pins one, so every run tests the same land)
#   F3D_KEEP_MOD_COPY=1  keep a copy of the bridge found in data/mods instead of moving it to data/mods-replaced
#   F3D_CORE_SPLIT=off   on a hybrid CPU (cores of different top speeds) leave Factorio wherever Linux puts it,
#                        as before; by default it runs on the fastest cores (taskset), Zenith keeps every core
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(dirname "$here")"
factorio="${FACTORIO:-$here/factorio/bin/x64/factorio}"
save="${1:-$here/saves/world.zip}"
udp_port="${F3D_UDP_PORT:-34200}"
game_port="${F3D_GAME_PORT:-34197}"
rcon_port="${F3D_RCON_PORT:-34198}"
data="$here/data"
mods="$data/mods"

if [[ ! -x "$factorio" ]]; then
  echo "Factorio not found at $factorio" >&2
  echo "Run server/download-headless.sh, or set FACTORIO=/path/to/factorio/bin/x64/factorio" >&2
  exit 1
fi

# Keep the server's settings, logs and mods apart from any normal Factorio install,
# so it can run next to the game without "another instance is running" errors.
# data/saves too: /server-save writes there, and Factorio stops the game if it's missing.
mkdir -p "$mods" "$data/saves" "$(dirname "$save")"
read_data="$(cd "$(dirname "$factorio")/../.." && pwd)/data"
cat > "$data/config.ini" <<EOF
[path]
read-data=$read_data
write-data=$data
EOF

# Link the mod from the repo, so edits apply on the next restart. A real folder there (a copy, as test
# tools made before) would stay the bridge this server runs whatever the repo has (and ln -sfn would put
# the link inside it): it is moved to data/mods-replaced (nothing deleted) unless F3D_KEEP_MOD_COPY=1.
bridge="$mods/factorio-3d-bridge"
if [[ -d "$bridge" && ! -L "$bridge" ]]; then
  if [[ "${F3D_KEEP_MOD_COPY:-0}" == "1" ]]; then
    echo "Keeping the bridge copy in $bridge (F3D_KEEP_MOD_COPY=1): this server runs it, not $repo/mod"
  else
    n=1
    while [[ -e "$data/mods-replaced/factorio-3d-bridge-$n" ]]; do n=$((n + 1)); done
    mkdir -p "$data/mods-replaced"
    mv "$bridge" "$data/mods-replaced/factorio-3d-bridge-$n"
    echo "The server's mods folder had a copy of the bridge, not a link to $repo/mod: moved it to $data/mods-replaced/factorio-3d-bridge-$n"
  fi
fi
if [[ ! -d "$bridge" || -L "$bridge" ]]; then
  ln -sfn "$repo/mod/factorio-3d-bridge" "$bridge"
fi

# RCON lets tools/rcon.py send console commands; the password stays in the untracked data folder.
if [[ ! -f "$data/rcon-password.txt" ]]; then
  # od reads exactly 12 bytes; `tr </dev/urandom | head` would die of SIGPIPE under pipefail.
  od -An -N12 -tx1 /dev/urandom | tr -d ' \n' > "$data/rcon-password.txt"
fi

common=(--config "$data/config.ini" --mod-directory "$mods")

if [[ ! -f "$save" ]]; then
  echo "Creating a new map at $save"
  "$factorio" "${common[@]}" --create "$save" ${MAP_GEN:+--map-gen-settings "$MAP_GEN"} ${MAP_SEED:+--map-gen-seed "$MAP_SEED"}
fi

# On a hybrid CPU, Factorio on the fastest cores (cpufreq's top speed per CPU): its main thread on a small core
# beside Zenith's load costs it UPS (the client's core_split.gd, the same rule: the fastest class's CPUs, at least
# two, only when some CPU's top speed is under 85% of the fastest's).
split=()
if [[ "${F3D_CORE_SPLIT:-auto}" != "off" ]] && command -v taskset >/dev/null; then
  top=0; big=(); small=0
  declare -A freq=()
  for f in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/cpuinfo_max_freq; do
    [[ -r "$f" ]] || continue
    n="${f#/sys/devices/system/cpu/cpu}"; n="${n%%/*}"
    freq[$n]="$(cat "$f")"
    (( freq[$n] > top )) && top="${freq[$n]}"
  done
  for n in "${!freq[@]}"; do
    if (( freq[$n] * 100 >= top * 85 )); then big+=("$n"); else small=$((small + 1)); fi
  done
  if (( small > 0 && ${#big[@]} >= 2 )); then
    list="$(IFS=,; echo "${big[*]}")"
    split=(taskset -c "$list")
    echo "[core-split] applied: Factorio on CPUs $list (F3D_CORE_SPLIT=off: as before)"
  else
    echo "[core-split] skipped: not a hybrid CPU"
  fi
fi

echo "Starting headless Factorio: 3D client UDP on 127.0.0.1:$udp_port, game port $game_port, RCON $rcon_port"
exec ${split[@]+"${split[@]}"} "$factorio" "${common[@]}" \
  --start-server "$save" \
  --server-settings "$here/server-settings.json" \
  --enable-lua-udp "$udp_port" \
  --port "$game_port" \
  --bind 127.0.0.1 \
  --rcon-bind "127.0.0.1:$rcon_port" \
  --rcon-password "$(cat "$data/rcon-password.txt")"
