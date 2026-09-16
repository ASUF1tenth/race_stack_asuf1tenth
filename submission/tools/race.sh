#!/bin/bash
# Local sim+devkit race test-rig controller.
#
# Manages the four pieces of a local baseline/tuning run: the devkit
# container (our submission image), the AutoDRIVE simulator container,
# the rosbag recording, and the lap/collision CSV logger. Each can be
# started/stopped/logged individually or all together.
#
# Usage:
#   ./race.sh up [devkit|sim|bag|logger|race|all]   (default: race = devkit+sim only, matching the real submission)
#   ./race.sh down [devkit|sim|bag|logger|all]      (default: all)
#   ./race.sh restart [devkit|sim|bag|logger|race|all]
#   ./race.sh logs [devkit|sim|bag|logger]          (default: devkit)
#   ./race.sh status
#
# `up` with no target (or `up race`) starts ONLY devkit+sim — bag/logger
# are opt-in (`up bag`, `up logger`, or `up all` for everything) since
# they're not part of what the competition actually runs.
#
# The devkit container always runs with the exact same behavior as the
# real submitted image — no flags, no local-testing mode switches. A
# lighter local-test mode (ground-truth odom instead of SLAM) was
# prototyped and found to have a real bug (frame mismatch between the
# sim's ground-truth frame and the SLAM map frame, causing a persistent
# steering bias) and is NOT wired up here. Confirmed via live testing
# that the bare submission stack itself (no bag, no logger, nothing
# extra attached) can rack up collisions on its own — a real stack bug,
# not something this tooling causes.
#
# Not part of the competition submission image.
set -uo pipefail

DEVKIT_IMAGE="${DEVKIT_IMAGE:-belal0066/asuf1tenth_roboracer_api:2026-iros-practice}"
SIM_IMAGE="${SIM_IMAGE:-autodriveecosystem/autodrive_roboracer_sim:local}"
DEVKIT_NAME="asuf1tenth_api"
SIM_NAME="autodrive_roboracer_sim"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

BAG_TOPICS=(
  /car_state/pose /car_state/odom /car_state/frenet/odom /car_state/frenet/pose
  /odom /vesc/odom /tf /tf_static /drive /ackermann_cmd
  /autodrive/roboracer_1/lap_count /autodrive/roboracer_1/last_lap_time
  /autodrive/roboracer_1/best_lap_time /autodrive/roboracer_1/collision_count
  /autodrive/roboracer_1/steering /autodrive/roboracer_1/throttle
  /lap_data /state /diagnostics /rosout
)

SOURCE_ROS="source /opt/ros/humble/setup.bash && source /home/autodrive_devkit/install/setup.bash && source /home/autodrive_devkit_ws/install/setup.bash"

log()  { echo "[race.sh] $*"; }
warn() { echo "[race.sh] WARNING: $*" >&2; }

devkit_running() { docker ps --format '{{.Names}}' | grep -qx "${DEVKIT_NAME}"; }
sim_running()    { docker ps --format '{{.Names}}' | grep -qx "${SIM_NAME}"; }

devkit_up() {
  if devkit_running; then
    log "devkit already running."
    return 0
  fi
  docker rm -f "${DEVKIT_NAME}" >/dev/null 2>&1 || true
  log "starting devkit container (${DEVKIT_IMAGE}) — same behavior as the real submission, no local-test flags..."
  docker run --name "${DEVKIT_NAME}" -d \
    --network=host --ipc=host \
    -v /tmp/.X11-unix:/tmp/.X11-unix:rw --env DISPLAY \
    --privileged --gpus all \
    "${DEVKIT_IMAGE}" >/dev/null
  log "copying baseline_logger.py into the container..."
  docker cp "${SCRIPT_DIR}/baseline_logger.py" "${DEVKIT_NAME}:/home/autodrive_devkit/baseline_logger.py"
  log "devkit up. Tail startup with: $0 logs devkit"
}

devkit_down() {
  if ! devkit_running; then
    log "devkit not running."
    return 0
  fi
  log "stopping bag/logger inside devkit (if running)..."
  docker exec "${DEVKIT_NAME}" bash -c "pkill -INT -f 'ros2 bag record' 2>/dev/null; pkill -INT -f 'baseline_logger.py' 2>/dev/null" >/dev/null 2>&1
  sleep 2
  log "removing devkit container..."
  docker rm -f "${DEVKIT_NAME}" >/dev/null 2>&1
  log "devkit down."
}

sim_up() {
  if sim_running; then
    log "sim already running."
    return 0
  fi
  xhost local:root >/dev/null 2>&1
  docker rm -f "${SIM_NAME}" >/dev/null 2>&1 || true
  log "starting simulator container (${SIM_IMAGE})..."
  docker run --name "${SIM_NAME}" -d \
    --network=host --ipc=host \
    -v /tmp/.X11-unix:/tmp/.X11-unix:rw --env DISPLAY \
    --privileged --gpus all \
    "${SIM_IMAGE}" >/dev/null
  log "sim up. Set graphics quality + Autonomous mode, then press Connect when ready."
}

sim_down() {
  if ! sim_running; then
    log "sim not running."
    return 0
  fi
  log "removing sim container..."
  docker rm -f "${SIM_NAME}" >/dev/null 2>&1
  log "sim down."
}

# NOTE on `exec` usage below: `pgrep -f` excludes its own PID from
# matches, but NOT its parent's — a checking call like
# `bash -c "pgrep -f 'ros2 bag record'"` has that search string in its
# OWN argv too (via the wrapping bash -c), causing false "already
# running" positives. Prefixing the checked/started command with `exec`
# replaces the wrapper shell with the target process (no lingering argv
# to self-match) rather than leaving it as a child. Applied consistently
# to every start/check/stop call below.

bag_up() {
  if ! devkit_running; then
    warn "devkit not running, start it first (\`$0 up devkit\`)."
    return 1
  fi
  if docker exec "${DEVKIT_NAME}" bash -c "exec pgrep -f 'ros2 bag record' >/dev/null 2>&1"; then
    log "bag recording already running."
    return 0
  fi
  local bag_name="baseline_run_bag_$(date +%Y%m%d_%H%M%S)"
  log "starting lean rosbag recording -> ${bag_name} (topics: ${#BAG_TOPICS[@]}, camera/lidar/markers excluded)..."
  docker exec -d "${DEVKIT_NAME}" bash -c \
    "${SOURCE_ROS} && cd /home/autodrive_devkit && exec ros2 bag record -o ${bag_name} ${BAG_TOPICS[*]} > /home/autodrive_devkit/rosbag.log 2>&1"
  sleep 2
  log "bag up. Tail with: $0 logs bag"
}

bag_down() {
  if ! devkit_running; then
    log "devkit not running, nothing to stop."
    return 0
  fi
  log "stopping rosbag recording (SIGINT, flushing to disk)..."
  docker exec "${DEVKIT_NAME}" bash -c "exec pkill -INT -f 'ros2 bag record'" >/dev/null 2>&1
  sleep 2
  log "bag down."
}

logger_up() {
  if ! devkit_running; then
    warn "devkit not running, start it first (\`$0 up devkit\`)."
    return 1
  fi
  if docker exec "${DEVKIT_NAME}" bash -c "exec pgrep -f 'baseline_logger.py' >/dev/null 2>&1"; then
    log "logger already running."
    return 0
  fi
  log "starting lap/collision CSV logger..."
  docker exec -d "${DEVKIT_NAME}" bash -c \
    "${SOURCE_ROS} && cd /home/autodrive_devkit && exec python3 baseline_logger.py > /home/autodrive_devkit/logger.log 2>&1"
  sleep 2
  log "logger up. Tail with: $0 logs logger"
}

logger_down() {
  if ! devkit_running; then
    log "devkit not running, nothing to stop."
    return 0
  fi
  log "stopping logger (SIGINT, writing summary row)..."
  docker exec "${DEVKIT_NAME}" bash -c "exec pkill -INT -f 'baseline_logger.py'" >/dev/null 2>&1
  sleep 2
  log "logger down. Check submission/tools/runs/ for the CSV."
}

do_up() {
  case "${1:-race}" in
    devkit) devkit_up ;;
    sim) sim_up ;;
    bag) bag_up ;;
    logger) logger_up ;;
    race) devkit_up && sim_up ;;
    all) devkit_up && sim_up && bag_up && logger_up ;;
    *) echo "unknown target: $1" >&2; exit 1 ;;
  esac
}

do_down() {
  case "${1:-all}" in
    devkit) devkit_down ;;
    sim) sim_down ;;
    bag) bag_down ;;
    logger) logger_down ;;
    all) bag_down; logger_down; devkit_down; sim_down ;;
    *) echo "unknown target: $1" >&2; exit 1 ;;
  esac
}

do_logs() {
  case "${1:-devkit}" in
    devkit) docker logs -f --tail 80 "${DEVKIT_NAME}" ;;
    sim) docker logs -f --tail 80 "${SIM_NAME}" ;;
    bag) docker exec "${DEVKIT_NAME}" bash -c "tail -f -n 50 /home/autodrive_devkit/rosbag.log" ;;
    logger) docker exec "${DEVKIT_NAME}" bash -c "tail -f -n 50 /home/autodrive_devkit/logger.log" ;;
    *) echo "unknown target: $1" >&2; exit 1 ;;
  esac
}

do_status() {
  echo "=== containers ==="
  docker ps -a --filter "name=${DEVKIT_NAME}" --filter "name=${SIM_NAME}" \
    --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}'
  if devkit_running; then
    echo ""
    echo "=== bag/logger processes inside devkit ==="
    docker exec "${DEVKIT_NAME}" bash -c "exec pgrep -af 'ros2 bag record|baseline_logger.py'" 2>&1 || echo "(none running)"
    echo ""
    echo "=== host load ==="
    uptime
    local running_names=()
    devkit_running && running_names+=("${DEVKIT_NAME}")
    sim_running && running_names+=("${SIM_NAME}")
    if [ "${#running_names[@]}" -gt 0 ]; then
      docker stats --no-stream "${running_names[@]}" 2>/dev/null
    fi
  fi
}

main() {
  local cmd="${1:-}"
  shift || true
  case "${cmd}" in
    up) do_up "${1:-race}" ;;
    down) do_down "${1:-all}" ;;
    restart) do_down "${1:-all}"; do_up "${1:-race}" ;;
    logs) do_logs "${1:-devkit}" ;;
    status) do_status ;;
    *)
      cat <<EOF
Usage: $0 <command> [target]

Commands:
  up [devkit|sim|bag|logger|race|all]       Start component(s) (default: race = devkit+sim only)
  down [devkit|sim|bag|logger|all]          Stop component(s) cleanly (default: all)
  restart [devkit|sim|bag|logger|race|all]  Stop then start
  logs [devkit|sim|bag|logger]              Tail logs for one component (default: devkit)
  status                                    Show what's running + host load
EOF
      exit 1
      ;;
  esac
}

main "$@"
