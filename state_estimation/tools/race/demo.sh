#!/bin/bash
# ---------------------------------------------------------------------------
#  demo.sh - live demo on the compete track: Cartographer SLAM, then SynPF racing on the map it just built
#
#    demo.sh              act 1 + act 2
#    demo.sh slam         act 1 only: Cartographer maps the track live, map saved + raceline generated
#    demo.sh race [MAP]   act 2 only: SynPF races on MAP (default: the demo map, else carto_live_compete)
#
#  Environment: LAPS  laps to map (default 3)     AUTO=1  no "press Enter" pauses
#
#  Act 1: the car needs something to drive with while the map does not exist yet, so it races on SynPF + the
#  reference map. Cartographer only gets /scan and /odom and starts from an empty map (TF on /carto/tf).
#  Ground truth is used once, to score the finished map. Ctrl+C stops everything; the simulator stays open.
#  Every run keeps its map in ~/ws/phase3/demo_compete_<time>/ (map, .pbstream, overlay.png).
# ---------------------------------------------------------------------------
HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd); TOOLS=$(dirname "$HERE"); MB=$TOOLS/map_building
WS=${RACE_WS:-$HOME/ws}; MAPS=$WS/src/race_stack/supervisor/stack_master/maps; LOGS=$WS/logs
REF=iros_2026_compete_gt; NAME=demo_compete; LAPS=${LAPS:-3}; MODE=${1:-all}
RLOG=$LOGS/demo_race.log; RACE_PID=""; BRAKE=""
mkdir -p "$LOGS"
source /opt/ros/jazzy/setup.bash; source "$WS/install/setup.bash"
say()   { echo -e "\n\e[1;35m[demo]\e[0m $*"; }
pause() { [ "$AUTO" = 1 ] || read -rp $'\n\e[1;35m[demo]\e[0m '"$1 - press Enter " _; }
rlog()  { tr '\r' '\n' < "$RLOG" 2>/dev/null; }
laps()  { rlog | grep -oE 'laps: [0-9]+' | tail -1 | grep -oE '[0-9]+'; }
stats() { rlog | grep 'laps:' | tail -1; }
wait_log() {  # PATTERN SECONDS
  for _ in $(seq "$2"); do
    rlog | grep -q "$1" && return 0
    kill -0 "$RACE_PID" 2>/dev/null || return 1
    sleep 1
  done; return 1
}
start_race() { : > "$RLOG"; setsid bash "$HERE/race.sh" "$@" > "$RLOG" 2>&1 < /dev/null & RACE_PID=$!; }
stop_race() {
  if [ -n "$RACE_PID" ] && kill -0 "$RACE_PID" 2>/dev/null; then
    # brake first: the simulator holds the last throttle once the stack is gone
    python3 "$HERE/demo_brake.py" > /dev/null 2>&1 & BRAKE=$!; disown
    sleep 4; kill -TERM "$RACE_PID"
    for _ in $(seq 40); do kill -0 "$RACE_PID" 2>/dev/null || break; sleep 1; done
  fi
  [ -n "$BRAKE" ] && kill -9 "$BRAKE" 2>/dev/null
  RACE_PID=""; BRAKE=""
}
fail() { say "\e[31m$*\e[0m"; say "log: $RLOG"; stop_race; exit 1; }
trap 'echo; say "stopping..."; stop_race; exit 0' INT TERM
wait_racing() {
  wait_log 'simulator connected' 20 || say "waiting for the simulator (not connected within a minute? IP $(hostname -I | awk '{print $1}'), port 4567, Connect)"
  wait_log 'simulator connected' 600 || fail "the simulator did not connect"
  wait_log 'car is racing' 180 || fail "the car did not start"
}

act_slam() {
  OUT=$WS/phase3/${NAME}_$(date +%Y%m%d_%H%M%S); mkdir -p "$OUT"
  say "ACT 1 - Cartographer SLAM on the compete track, starting from an empty map"
  start_race --compete --map $REF
  wait_log 'bridge listening' 200 || fail "the bridge did not start"
  # everything below starts before the race: a new ROS process while racing stalls the bridge ~330 ms
  bash "$MB/carto_shadow_mapping.sh" > "$LOGS/demo_carto.log" 2>&1 &
  /opt/ros/jazzy/lib/cartographer_ros/cartographer_occupancy_grid_node -resolution 0.05 \
    --ros-args -r /map:=/carto/map > "$LOGS/demo_grid.log" 2>&1 &
  python3 "$HERE/demo_tf_relay.py" --ros-args -r __node:=demo_tf_relay > /dev/null 2>&1 &
  rviz2 -d "$HERE/demo_slam.rviz" --ros-args -r /tf:=/carto/tf > "$LOGS/demo_rviz_slam.log" 2>&1 &
  wait_racing
  for _ in $(seq 20); do L0=$(laps); [ -n "$L0" ] && break; sleep 1; done; L0=${L0:-0}
  say "car is driving, Cartographer is mapping (RViz: map growing, red = lidar, driven path; tick "Loop closures" to show the pose graph)"
  while :; do
    L=$(laps); D=$(( ${L:-$L0} - L0 ))
    printf '\r[demo] mapped laps: %d / %d   %s' $D "$LAPS" "$(stats)"
    [ $D -ge "$LAPS" ] && break
    kill -0 "$RACE_PID" 2>/dev/null || fail "the race stopped"
    sleep 1
  done
  pause "track mapped; next: final optimization and saving"
  say "saving: final global optimization, then export"
  bash "$MB/save_carto_map.sh" $NAME "$OUT" 2>&1 | grep -v '^next'
  [ -s "$OUT/$NAME.yaml" ] || fail "map not saved"
  stop_race
  say "map accuracy against the simulator's ground-truth map:"
  python3 "$MB/map_error.py" "$OUT/$NAME.yaml" "$MAPS/$REF/$REF.yaml" --quiet --png "$OUT/overlay.png"
  [ -d /mnt/c ] && (cd /mnt/c && explorer.exe "$(wslpath -w "$OUT/overlay.png")") > /dev/null 2>&1
  say "generating the raceline on the new map (about a minute)"
  MAPSRC=$OUT bash "$MB/gen_raceline_dir.sh" $NAME $REF 0.5
  [ -s "$MAPS/$NAME/global_waypoints.json" ] || fail "no raceline"
  python3 "$MB/fix_sectors.py" $NAME > /dev/null
  (cd "$WS" && colcon build --symlink-install --packages-select stack_master) > "$LOGS/demo_build.log" 2>&1 || fail "colcon build failed"
  say "\e[32mmap + raceline ready: $NAME\e[0m"
}

act_race() {
  M=$1
  if [ -z "$M" ]; then M=$NAME; [ -s "$MAPS/$M/global_waypoints.json" ] || M=carto_live_compete; fi
  say "ACT 2 - SynPF (particle filter) racing on the Cartographer map '$M'"
  # fit the whole track in the RViz window (the map frame depends on where the mapping run started)
  python3 - "$MAPS/$M" "$M" "$HERE/demo_race.rviz" "$LOGS/demo_race.rviz" <<'PY' || fail "cannot read map $M"
import sys, yaml
from PIL import Image
d, n, src, dst = sys.argv[1:]
m = yaml.safe_load(open(f'{d}/{n}.yaml')); w, h = Image.open(f"{d}/{m['image']}").size; r = m['resolution']
c = yaml.safe_load(open(src)); c['Panels'] = [p for p in c['Panels'] if p['Name'] != 'Views']
c['Visualization Manager']['Views']['Current'].update(
    {'Target Frame': 'map', 'X': m['origin'][0] + w * r / 2, 'Y': m['origin'][1] + h * r / 2, 'Scale': min(1030 / (w * r), 780 / (h * r))})
yaml.safe_dump(c, open(dst, 'w'), sort_keys=False)
PY
  start_race --compete --map "$M"
  wait_log 'bridge listening' 200 || fail "the bridge did not start"
  rviz2 -d "$LOGS/demo_race.rviz" --ros-args -r __node:=rviz2 > "$LOGS/demo_rviz_race.log" 2>&1 &
  wait_racing
  say "car is racing (RViz: green = particles, orange = SynPF pose, red = lidar on the map). Ctrl+C stops."
  T0=$SECONDS
  while kill -0 "$RACE_PID" 2>/dev/null; do
    printf '\r%s' "$(stats)"; sleep 1
    if [ -n "$RACE_SECS" ] && [ $((SECONDS - T0)) -ge "$RACE_SECS" ]; then echo; stop_race; return; fi
  done
}

case $MODE in
  slam) act_slam ;;
  race) act_race "$2" ;;
  all)  act_slam; pause "next: race on this map with SynPF"; act_race $NAME ;;
  *) sed -n '3,16p' "$0"; exit 1 ;;
esac
