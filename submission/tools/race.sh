#!/bin/bash
# Local sim+devkit race test-rig controller.
#
# Manages the four pieces of a local baseline/tuning run: the devkit
# container (our submission image), the AutoDRIVE simulator container,
# the rosbag recording, and the lap/collision CSV logger. Each can be
# started/stopped/logged individually or all together.
#
# Usage:
#   ./race.sh up [devkit|sim|bag|logger|rviz|race|all] [--headless]  (default: race = devkit+sim only, matching the real submission)
#   ./race.sh down [devkit|sim|bag|logger|rviz|all]      (default: all)
#   ./race.sh restart [devkit|sim|bag|logger|rviz|race|all] [--headless]
#   ./race.sh logs [devkit|sim|bag|logger]          (default: devkit)
#   ./race.sh status
#
# `up` with no target (or `up race`) starts ONLY devkit+sim — bag/logger/
# rviz are opt-in (`up bag`, `up logger`, `up rviz`, or `up all` for
# everything) since they're not part of what the competition actually runs.
#
# `up rviz` opens RViz2 (X11, needs devkit already up) preloaded with
# stack_master's own SIM/sim.rviz config -- shows Cartographer's /map,
# TF, and the global raceline/trackbounds markers, i.e. exactly what the
# SLAM localization and planner are actually seeing.
#
# `--headless` (only affects the `sim`/`race`/`all` targets) skips the X11
# display and launches the simulator's own no-graphics batch entry point
# instead of the normal windowed build (see SIM_HEADLESS_CMD below). This
# is unverified against our actual SIM_IMAGE — if it doesn't work, check
# `./race.sh logs sim` and adjust SIM_HEADLESS_CMD.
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
SIM_IMAGE="${SIM_IMAGE:-autodriveecosystem/autodrive_roboracer_sim:2026-iros-compete}"
DEVKIT_NAME="asuf1tenth_api"
SIM_NAME="autodrive_roboracer_sim"

# Headless AutoDRIVE Simulator launch: per AutoDRIVE Ecosystem docs, HPC/CI
# deployments run the simulator binary's own no-graphics batch entry point
# directly instead of the normal windowed build, e.g. `autodrive_test_no_graphics`
# (see https://github.com/AutoDRIVE-Ecosystem/AutoDRIVE-Simulator-HPC). This
# is DISTINCT from the devkit/bridge's own `bringup_headless.launch.py`
# (which only skips RViz on the ROS side). Not yet verified against our
# actual SIM_IMAGE -- override SIM_HEADLESS_CMD if the real entry point
# inside the image has a different name/path. It's also unconfirmed whether
# headless mode auto-opens the bridge connection or still needs the same
# "press Connect" step as graphics mode -- treat that as unverified too.
SIM_HEADLESS_CMD="${SIM_HEADLESS_CMD:-autodrive_test_no_graphics}"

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
  log "stopping bag/logger/rviz inside devkit (if running)..."
  docker exec "${DEVKIT_NAME}" bash -c "pkill -INT -f 'ros2 bag record' 2>/dev/null; pkill -INT -f 'baseline_logger.py' 2>/dev/null; pkill -INT -f 'rviz2' 2>/dev/null" >/dev/null 2>&1
  sleep 2
  log "removing devkit container..."
  docker rm -f "${DEVKIT_NAME}" >/dev/null 2>&1
  log "devkit down."
}

sim_up() {
  local mode="${1:-${SIM_MODE:-graphics}}"
  if sim_running; then
    log "sim already running."
    return 0
  fi
  docker rm -f "${SIM_NAME}" >/dev/null 2>&1 || true

  if [ "${mode}" = "--headless" ] || [ "${mode}" = "headless" ]; then
    log "starting simulator container (${SIM_IMAGE}) headless via '${SIM_HEADLESS_CMD}' (unverified against this image -- override SIM_HEADLESS_CMD if it fails)..."
    docker run --name "${SIM_NAME}" -d \
      --network=host --ipc=host \
      --privileged --gpus all \
      "${SIM_IMAGE}" ${SIM_HEADLESS_CMD} >/dev/null
    log "sim up (headless). No window/Connect step expected, but this hasn't been confirmed yet -- check \`$0 logs sim\` and \`$0 status\` to verify it actually bridged."
  else
    xhost local:root >/dev/null 2>&1
    log "starting simulator container (${SIM_IMAGE})..."
    # The official Docker Hub sim images ship autodrive_simulator.sh with
    # every launch line commented out and ENTRYPOINT=/bin/bash -- `docker
    # run -d` with no command just starts bash and exits immediately. Pass
    # the GUI launch command explicitly as bash's -c argument (NOT another
    # `bash -c`, since ENTRYPOINT already IS /bin/bash -- doubling it up
    # makes the outer bash try to execute a script literally named "bash").
    docker run --name "${SIM_NAME}" -d \
      --network=host --ipc=host \
      -v /tmp/.X11-unix:/tmp/.X11-unix:rw --env DISPLAY \
      --privileged --gpus all \
      "${SIM_IMAGE}" -c "cd /home/autodrive_simulator && exec ./'AutoDRIVE Simulator.x86_64'" >/dev/null
    log "sim up. Set graphics quality + Autonomous mode, then press Connect when ready."
  fi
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

RVIZ_CONFIG="/home/autodrive_devkit_ws/install/stack_master/share/stack_master/config/SIM/sim.rviz"

rviz_up() {
  if ! devkit_running; then
    warn "devkit not running, start it first (\`$0 up devkit\`)."
    return 1
  fi
  if docker exec "${DEVKIT_NAME}" bash -c "exec pgrep -f 'rviz2' >/dev/null 2>&1"; then
    log "rviz already running."
    return 0
  fi
  xhost local:root >/dev/null 2>&1
  log "starting rviz2 (SIM/sim.rviz -- shows /map, TF, global raceline/trackbounds)..."
  docker exec -d "${DEVKIT_NAME}" bash -c \
    "${SOURCE_ROS} && exec rviz2 -d ${RVIZ_CONFIG} > /home/autodrive_devkit/rviz.log 2>&1"
  sleep 2
  log "rviz up. Tail with: $0 logs rviz"
}

rviz_down() {
  if ! devkit_running; then
    log "devkit not running, nothing to stop."
    return 0
  fi
  log "stopping rviz2..."
  docker exec "${DEVKIT_NAME}" bash -c "exec pkill -INT -f 'rviz2'" >/dev/null 2>&1
  sleep 1
  log "rviz down."
}

do_up() {
  local target="${1:-race}"
  local sim_mode="${2:-}"
  case "${target}" in
    devkit) devkit_up ;;
    sim) sim_up "${sim_mode}" ;;
    bag) bag_up ;;
    logger) logger_up ;;
    rviz) rviz_up ;;
    race) devkit_up && sim_up "${sim_mode}" ;;
    all) devkit_up && sim_up "${sim_mode}" && bag_up && logger_up && rviz_up ;;
    *) echo "unknown target: $1" >&2; exit 1 ;;
  esac
}

do_down() {
  case "${1:-all}" in
    devkit) devkit_down ;;
    sim) sim_down ;;
    bag) bag_down ;;
    logger) logger_down ;;
    rviz) rviz_down ;;
    all) bag_down; logger_down; rviz_down; devkit_down; sim_down ;;
    *) echo "unknown target: $1" >&2; exit 1 ;;
  esac
}

do_logs() {
  case "${1:-devkit}" in
    devkit) docker logs -f --tail 80 "${DEVKIT_NAME}" ;;
    sim) docker logs -f --tail 80 "${SIM_NAME}" ;;
    bag) docker exec "${DEVKIT_NAME}" bash -c "tail -f -n 50 /home/autodrive_devkit/rosbag.log" ;;
    logger) docker exec "${DEVKIT_NAME}" bash -c "tail -f -n 50 /home/autodrive_devkit/logger.log" ;;
    rviz) docker exec "${DEVKIT_NAME}" bash -c "tail -f -n 50 /home/autodrive_devkit/rviz.log" ;;
    *) echo "unknown target: $1" >&2; exit 1 ;;
  esac
}

do_status() {
  echo "=== containers ==="
  docker ps -a --filter "name=${DEVKIT_NAME}" --filter "name=${SIM_NAME}" \
    --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}'
  if devkit_running; then
    echo ""
    echo "=== bag/logger/rviz processes inside devkit ==="
    docker exec "${DEVKIT_NAME}" bash -c "exec pgrep -af 'ros2 bag record|baseline_logger.py|rviz2'" 2>&1 || echo "(none running)"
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
    up) do_up "${1:-race}" "${2:-}" ;;
    down) do_down "${1:-all}" ;;
    restart) do_down "${1:-all}"; do_up "${1:-race}" "${2:-}" ;;
    logs) do_logs "${1:-devkit}" ;;
    status) do_status ;;
    *)
      cat <<EOF
Usage: $0 <command> [target] [--headless]

Commands:
  up [devkit|sim|bag|logger|rviz|race|all] [--headless]   Start component(s) (default: race = devkit+sim only)
                                                       --headless: sim runs windowless via SIM_HEADLESS_CMD, unverified
  down [devkit|sim|bag|logger|rviz|all]     Stop component(s) cleanly (default: all)
  restart [devkit|sim|bag|logger|rviz|race|all]  Stop then start
  logs [devkit|sim|bag|logger|rviz]         Tail logs for one component (default: devkit)
  status                                    Show what's running + host load
EOF
      exit 1
      ;;
  esac
}

main "$@"
