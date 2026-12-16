# State Estimation

Everything that tells the car where it is: wheel odometry fusion, localization against a prebuilt map, and
the `car_state` aggregator that the planners and controllers read.

On the AutoDRIVE simulator (IROS 2026) the recommended setup is **Cartographer for mapping and SynPF for
localization**. With it the car races both IROS tracks without collisions at the team's speed cap (0.2) and up to
0.5, with a median localization error of 3–6 cm. Cartographer localization is still available and is the default
(`loc_algorithm:=slam`), also on the real car. Nothing here has been tested on the real car yet.

![State Estimation Architecture](./misc/state_estimation_arch.png)
*(The diagram above shows the original Cartographer pipeline. The current AutoDRIVE pipeline is drawn below.)*

## Folder layout

| Path | What |
|---|---|
| `state_estimation/` | ROS 2 package `state_estimation`: main launch file, EKF config, `carstate_node`, the Cartographer initial-pose bridge, and the ground-truth seeder (debug only). Original documentation of the EKF and Cartographer parameters: [`state_estimation/README.md`](state_estimation/README.md). |
| `synpf/` | ROS 2 package `synpf`: particle-filter localization (port of ForzaETH's SynPF plus relocalization). See [`synpf/README.md`](synpf/README.md). |
| `tools/` | Diagnostics and offline map tools (not built: `COLCON_IGNORE`). See [`tools/README.md`](tools/README.md). `tools/race/` has the launcher and the live demo. |
| `docs/` | [`SETUP.md`](docs/SETUP.md): new machine. [`WORK_SUMMARY.md`](docs/WORK_SUMMARY.md): problems found, fixes and what each gained. [`REAL_CAR_PLAN.md`](docs/REAL_CAR_PLAN.md): test plan for the car. [`results/`](docs/results/README.md): map scores and speed sweeps. |
| `misc/` | Architecture image. |

Related files outside this folder (they are state-estimation inputs or configs, kept where the repo expects them):

| Path | Role |
|---|---|
| `base_system/simulators/autodrive/f110_autodrive/` | AutoDRIVE adapter: publishes `/scan`, wheel odometry `/odom` and `odom→base_link` from encoders and the IMU heading, and the corrected IMU `/sensors/imu/raw`. Wheelbase, wheel radius and steering scale are set in `launch/autodrive_launch.xml`. |
| `supervisor/stack_master/maps/iros_2026_gt`, `iros_2026_compete_gt` | Accurate maps for SynPF (2–3 cm wall error), with racelines regenerated on them. |
| `supervisor/stack_master/maps/carto_live_compete`, `carto_practice` | Race maps built by Cartographer, without ground truth, with racelines. |
| `supervisor/stack_master/config/AUTODRIVE/f110_2d.lua` | Cartographer mapping config for the simulator. |
| `supervisor/stack_master/config/AUTODRIVE/f110_2d_loc.lua` | Cartographer localization config for the simulator (`map→odom`). |
| `supervisor/stack_master/config/NUC2/slam/f110_2d_loc.lua` | Cartographer localization config for the real car (upstream, unchanged). |
| `supervisor/stack_master/config/mux.yaml` | `safety_stop` mux input (priority 200), used by the localization watchdog and by SynPF while it relocalizes. |

## Current stack (AutoDRIVE, `loc_algorithm:=synpf`)

```
AutoDRIVE simulator ──Socket.IO──► autodrive_bridge ──► f110_autodrive adapter
                                                         ├─ /scan (laser frame)
                                                         ├─ /odom  + TF odom→base_link   (kinematic odometry
                                                         │                               from encoders + IMU heading)
                                                         ├─ /sensors/imu/raw (corrected for simulator time)
                                                         ▼
                        EKF (robot_localization, 50 Hz: vx + yaw rate from /odom, yaw + yaw rate from the IMU)
                        ──► /early_fusion/odom (car state speed, Cartographer; SynPF reads /odom)
                                                         │
          map_server (race map) ─► SynPF ──► TF map→odom, /localization/health, /localization/status,
                                     │        /safety_stop while relocalizing
                                     ▼
                        carstate_node ──► /car_state/odom, /car_state/pose, frenet state
                                     │        + watchdog: zero speed on /safety_stop if map→base_link
                                     │          is missing or older than 0.5 s
                                     ▼
                        planner / controller (Pure Pursuit) ──► ackermann_mux ──► bridge
```

- **Wheel odometry** (`autodrive_adapter.py`) integrates the raw cumulative encoder travel (radius 0.0588 m)
  (midpoint heading). It reads within 0.2–0.6% of the true distance. The heading comes from the IMU; the
  steering angle with a bicycle model (wheelbase 0.339 m) is the fallback (`use_imu_yaw:=false`).
- **IMU** (`imu_yaw.py`): the simulator's gyro is per simulated second but messages carry wall time, so the raw gyro
  overcounts the turn by up to 2×. The adapter uses the change of the IMU orientation instead, which does not depend
  on time. p90 error over 10 s in a live race at full simulator speed, before → after: `/odom` heading 4.7° → 0.03°
  and position 78 → 26 cm; EKF heading 6.3° → 0.5° and position 96 → 28 cm. SynPF's own error did not change.
  **The simulator's IMU orientation is exact** (equal to the true heading, no noise or drift). The IROS 2026 guide
  lists the IMU as an allowed input, but a real IMU drifts, so do not expect these numbers on the car.
- **SynPF** (2000 particles, 21 boxed beams, range_libc lookup table, TUM motion model):
  - publishes `map→odom`, so the adapter alone owns `odom→base_link`;
  - relocalizes over the whole track (about 97k candidate poses in about 60 ms), with priors: a window along
    the raceline (8 m behind the last pose after a reset, ±6 m around the start at startup) and headings along
    the race direction;
  - detects simulator checkpoint resets without ground truth: most beams change at once while odometry is
    still (skipped when odometry is stale);
  - learned checkpoints and online odometry-scale learning exist but are **off** (see `synpf_params.yaml` for
    the reasons).
- **EKF** (`ekf_autodrive.yaml`): the process noise for speed and turn rate is 100× the car's values. With the
  low values the EKF position slid sideways (19° p90 off its heading at full simulator speed, now 0.8°). SynPF lost
  track on that odometry, and Cartographer's median error was about twice as large. **The car's `ekf.yaml` still has
  the low values** and SynPF reads the EKF there, so check this on a car recording first.
- **Maps**: the `carto_*` maps come from Cartographer alone. The `_gt` maps were built offline from scans paired with simulator ground truth in practice sessions.
  Nothing reads ground truth at race time. **Check that the IROS rules allow maps made this way**; if not, race
  on the `carto_*` maps.

### Run it

```bash
# base system with SynPF on the accurate compete map
ros2 launch stack_master base_system_launch.xml sim:=true sim_type:=autodrive racecar_version:=NUC2 \
    map_name:=iros_2026_compete_gt loc_algorithm:=synpf
# then time trials as usual
ros2 launch stack_master time_trials_launch.xml racecar_version:=NUC2 ctrl_algo:=PP
```

`loc_algorithm` defaults to `slam` (Cartographer). Cartographer needs the original maps (`iros_2026`,
`iros_2026_compete`), because the other maps in the repo have no `.pbstream`.

Or start everything, including the Windows simulator, with one script:

```bash
state_estimation/tools/race/race.sh --compete                            # SynPF on the _gt compete map
state_estimation/tools/race/race.sh --compete --map carto_live_compete   # SynPF on the Cartographer map
state_estimation/tools/race/demo.sh                                      # live demo: map the track, then race on that map
```

### Map a new track

1. Start mapping: `ros2 launch stack_master mapping_launch.xml map_name:=NAME` (in the simulator add `sim:=true
   sim_type:=autodrive`), and drive 3–4 laps.
2. Stop the car, then save with `tools/map_building/save_carto_map.sh NAME`. It runs Cartographer's final
   optimization, which the `global_planner` save button skips.
3. Generate the raceline: `tools/map_building/gen_raceline_dir.sh NAME OLD_MAP 0.5`, where `OLD_MAP` is an existing
   map with the same driving direction. Run `fix_sectors.py NAME` (same folder), then
   rebuild `stack_master` so the new map is installed.

In the simulator, `demo.sh slam` does all of this by itself. Testing configs on recordings and scoring maps:
[`tools/README.md`](tools/README.md).

**Simulator vs real car.** `state_estimation_launch.xml` picks the configs from `sim` / `sim_type`:

| | AutoDRIVE (`sim:=true sim_type:=autodrive`) | Real car |
|---|---|---|
| EKF | `config/ekf_autodrive.yaml` (vx + yaw rate from `/odom`, yaw + yaw rate from the IMU, 50 Hz) | `config/ekf.yaml` (upstream: IMU on, 15 Hz); with SynPF: 50 Hz and `publish_tf: true` |
| Cartographer | `stack_master/config/AUTODRIVE/f110_2d_loc.lua` (publishes `map→odom`) | `NUC2/slam/f110_2d_loc.lua` (upstream, publishes `map→base_link`) |
| SynPF | `synpf/config/synpf_params.yaml` (odometry `/odom` from the adapter) | `synpf_params_car.yaml` (odometry `/early_fusion/odom`) |
| `odom→base_link` | AutoDRIVE adapter | EKF, only with `loc_algorithm:=synpf` |

**Shadow mode** (`synpf_shadow:=true` with `loc_algorithm:=slam`; `race.sh --loc slam --shadow` in the simulator):
SynPF runs next to Cartographer with its `/tf`, `/safety_stop` and `/localization/*` moved under `/synpf/`, so it
can't affect the car. Compare the two with [`tools/evaluation/loc_compare.py`](tools/evaluation/loc_compare.py).
**Bag replay** on a laptop: `synpf_replay_launch.xml` (steps in the file). Real-car test plan:
[`docs/REAL_CAR_PLAN.md`](docs/REAL_CAR_PLAN.md).

**Launcher and new machines:** [`tools/race/race.sh`](tools/race/race.sh) starts the base
system, the Windows simulator and time trials in one go (`~/ws/race.sh --compete`). Setting the stack up
on another laptop: [`docs/SETUP.md`](docs/SETUP.md).

**One-time setup per machine:** SynPF needs `range_libc`, which isn't packaged. Run
`state_estimation/synpf/scripts/build_range_libc.sh`. It clones into `~/ws/third_party/range_libc`, patches the
code for Python 3.12 / ROS 2 and installs into user site-packages.

**While racing, don't run `ros2` CLI commands** (`topic echo`, `param get`, …). Each new ROS process triggers
DDS discovery, which can block the bridge's `publish()` for about 330 ms. The bridge runs in lockstep with the
simulator, so the whole simulation stalls with it. Monitor with one long-lived node instead.

### Performance (AutoDRIVE, team speed limit 20%, error vs simulator ground truth)

| | Start (cloned stack, Cartographer) | Now (SynPF, `_gt` maps) |
|---|---|---|
| Practice collisions | ~0.7 per second | **0 in 180 s** |
| Compete collisions | ~1 per second (localization lost, error 4.2 m mean) | **0 in 300 s** |
| Error median / p90 / max, compete | – | **4.2 / 9.5 / 40 cm** |
| Error median / p90, practice | 0.45 m (Cartographer after Phase 1 fixes) | **3.2 / 7.2 cm** |
| Pose jitter beyond odometry, p99 | 20–23 cm | **3–5 cm** |
| Checkpoint resets relocalized correctly | rarely | **all** |

**Speed caps above 0.2** (SynPF on `carto_live_compete`, simulator at full real-time speed, 100 s per cap):
0 collisions from 0.2 to 0.5 and 2 at 0.6, with a median error of about 6 cm at every cap. The simulator sometimes
runs at about half real-time speed, where 0.6 was also collision-free, so check that before comparing runs.

**SynPF vs Cartographer localization** (same recorded compete race, caps 0.2–0.6, same odometry for both, one replay
per row):

| Odometry | Cartographer median / p90 | SynPF median / p90 |
|---|---|---|
| Wheel (`/odom`) | 8.6 / 44.8 cm | **5.7 / 12.6 cm** |
| EKF (`/early_fusion/odom`, current noise) | 6.4 / 19.1 cm | 6.6 / **14.5 cm** |

SynPF also finds the car again after a simulator reset; Cartographer did not in any of our recordings.

**Map accuracy** (wall error against the ground-truth map, compete track): Cartographer with the new config
2.7–4.4 cm median and 12–19 cm worst; slam_toolbox 3.3–3.6 cm and 13–76 cm; the upstream map 10 cm and 44 cm.

The full history is in [`docs/WORK_SUMMARY.md`](docs/WORK_SUMMARY.md).

## What can be improved

Ordered by expected value:

1. **Simulator time.** The bridge stamps every message with wall time, while the simulator runs at a variable
   real-time factor (0.5–1.0). The IMU heading and yaw rate are corrected for this in the adapter, but IMU
   accelerations are not, and speeds still change with the simulator's speed. Publishing sim time (`/clock` plus
   `use_sim_time`) would make everything consistent.
2. **Real-car trial.** The configs are split and TF ownership is handled (see "Simulator vs real car"),
   but nothing has run on hardware yet. Follow [`docs/REAL_CAR_PLAN.md`](docs/REAL_CAR_PLAN.md): bag replay, shadow mode,
   slow laps, speed ramp. Check the `vesc.yaml` wheelbase (0.25 m) against the chassis first, and the EKF process
   noise (see **EKF** above).
3. **Along-track observability on long straights.** On the compete bottom straight the 10 m lidar sees mostly
   parallel walls, and the estimate can sit up to ±0.28 m off along the track (cross-track stays at 2–3 cm).
   More beams, extra weight on far-wall beams (`lidar_aspect_ratio`), or a health-based speed cap would help.
4. **Kidnap detector at speed (fixed, keep an eye on it).** `check_teleport` used to fire 16–35 times per 100 s
   at `global_limit` 0.5–0.6: one scan interval stays under its absolute "no motion" limits while a fast turn
   shifts many beams. It now also needs the scan to stop fitting the map at the odometry-predicted pose
   (`teleport_max_health` 0.45; real resets score 0.00–0.18, false alarms 0.66–0.97). Result at 0.5: 0 losses,
   15.2 s laps (38 s at 0.2). Above 0.5 the limit is the controller (collisions at 0.6–0.7), not localization.
5. **Make the bridge robust.** Publish from a separate thread or queue, so DDS discovery can't block the
   simulator lockstep.
6. **Map provenance.** If ground-truth-built maps aren't allowed, race on the Cartographer maps (`carto_*`). Position
   error is about 2 cm higher on the compete one.
7. **Online odometry scale.** `odom_scale_online` reads about 1% high (signed travel along the heading over one
   lap). Fix that bias before relying on it to track a load-dependent wheel radius.
8. **Packaging.** Add the `range_libc` build to `.install_utils` and the Dockerfiles.
9. **Tests.** There are no automated tests. The `tools/` scripts give repeatable measurements but need the
   simulator and ground truth.
10. **Startup assumption.** The startup search assumes the car is on the start line, which holds in a race.
    After a mid-track stack restart, the first fix can be wrong until the global comparison or a later reset
    corrects it.
