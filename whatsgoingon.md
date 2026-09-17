# Status: IROS 2026 RoboRacer tuning session

Context: qualified but placed near last. Two days of practice before the final
(unseen-track) event. This documents everything found and fixed so far, in
order, including the current open problem.

---

## 1. Confirmed, verified fixes (practice map, `iros_2026`)

### 1.1 `map`/`base_link` dual-parent TF conflict — FIXED

`supervisor/stack_master/config/NUC2/slam/f110_2d_loc.lua` had
`published_frame = "base_link"` + `provide_odom_frame = false`, making
Cartographer publish `map->base_link` directly, while `autodrive_adapter.py`'s
kinematic odom mode *independently* published `odom->base_link` at the same
time. Two nodes competing to parent `base_link` — any momentary Cartographer
publish lag broke the whole `map->base_link` chain ("two or more unconnected
trees"), causing the qualifying-event collisions (isolation test: **100
collisions / 10 laps** on the untouched submission stack).

Fix: `published_frame = "odom"`, `provide_odom_frame = false`. Cartographer
now publishes exactly one edge, `map->odom`; `odom->base_link` is solely
owned by `autodrive_adapter`. Standard REP105 chain, no dual-parent conflict.

(A first attempt set `provide_odom_frame = true` with `odom_frame` also
`"odom"` — this made Cartographer try to publish `odom->odom`, an invalid
self-transform, silently dropped, breaking localization entirely — car
wouldn't move. Corrected by reverting to `provide_odom_frame = false`.)

### 1.2 EKF fusing two absolute-yaw sources — FIXED

`state_estimation/config/ekf.yaml` fused absolute yaw from both `odom0`
(`/odom`, yaw=true) and `imu0` (`/sensors/imu/raw`, yaw=true) simultaneously.
EKF's own `/diagnostics` self-reported: *"2 absolute pose inputs detected for
YAW. This may result in oscillations."* Since Cartographer's scan matcher
consumes this fused odometry as its motion prior
(`remap from="odom" to="early_fusion/odom"`), the fighting yaw estimate fed a
wobbly prior into scan matching, degrading localization mid-race (car ran
clean for ~3 laps then degraded).

Fix, per the file's own documented guidance ("let one sensor measure pose,
the other velocity"): disabled `imu0`'s yaw (pose) fusion, kept `vyaw`
(velocity) fusion. `odom0` remains the sole absolute-yaw source.

**Verification**: full 10-lap scored run, 0 collisions, mean lap 26.14s (std
0.13s), mean avg lateral error 0.081m (std 0.0025m).

### 1.3 `lap_analyser` debounce fix — FIXED (own instrumentation only)

Extended, unsupervised runs (30+ laps, far beyond real race length) showed a
recurring burst of impossible near-zero-duration "laps" (e.g. 0.17s), caused
by `check_for_finish_line_pass` treating *any* backward jump >1m in Frenet
`s` as a lap-boundary crossing, with no debounce. Root cause: Cartographer's
periodic pose-graph global optimization (throttled but not eliminated by
`POSE_GRAPH.optimize_every_n_nodes=5` / `global_sampling_ratio=0.05`)
occasionally produces a discrete correction jump.

Fix: `base_system/utilities/nodes/lap_analyser/lap_analyser/lap_analyser.py`
now rejects any lap completion under `MIN_LAP_TIME_S = 5.0` as noise.

**Confirmed NOT a competition-scoring risk**: the official
`/autodrive/roboracer_1/lap_count`/`last_lap_time` topics are a pure
pass-through republish of values computed inside the closed-source Unity
simulator from its own ground truth — no dependency on our localization
stack, no shared code path with `lap_analyser`'s bug.

### 1.4 Long-runtime resource growth — MITIGATED, not root-caused

Same extended-run testing showed devkit CPU climbing from ~450% to ~790%
over ~90 minutes of continuous operation, with real collisions (up to 327 in
one lap) starting around lap 27+. Likely Cartographer's pose graph
accumulating unbounded optimization cost over long continuous runtime in
pure-localization mode. Both successful validation runs had a perfectly
clean scored window (laps 1-10) — this only ever showed up far beyond the
competition's ~11-lap format.

**Mitigation adopted**: always start the devkit container fresh immediately
before an actual scored attempt; never reuse a container that's been running
through a long practice session.

---

## 2. Tuning work done (practice map only, not yet redone on the real map)

- `t_clip_min` (pure-pursuit lookahead floor) reduced from `1.5` (its own
  hard-coded max) toward `1.0` — root cause of "cuts corners early": at this
  track's low operating speeds, `m_l1`/`q_l1`/`downscale_factor` are all
  inert (the raw speed-scaled lookahead term never approaches the 1.5m
  floor), so the fixed 1.5m lookahead was the only thing actually driving
  cornering behavior, and was too long for this track's tighter corners.
- Discovered `global_limit` (`/sector_tuner`) is **not a speed multiplier** —
  it's only an upper clamp on each `SectorN.scaling` value. Setting it alone
  (tried 0.2 -> 0.3 -> 0.6 -> back down) never actually changed the car's
  real speed all night, since `Sector0.scaling` stayed at its YAML default
  (`0.2`) throughout. The real lever is `SectorN.scaling` itself.
- Built a 5-sector speed-scaling split for `iros_2026` from the raceline's
  `kappa_radpm` curvature profile (283 waypoints, ~28.2m track): 3 corner
  sectors kept at the safe `0.2`, 2 straight sectors bumped to `0.35`. Baked
  into `supervisor/stack_master/maps/iros_2026/speed_scaling.yaml`. **This
  is specific to the practice map and does not apply to the real map.**
- `baseline_logger.py` (`submission/tools/`) was fixed to query tunable
  values **live** from the running `/sector_tuner` and `/controller`
  parameter services, instead of reading static YAML off disk — otherwise a
  live `ros2 param set` sweep would silently log the wrong (stale) values in
  the CSV.

---

## 3. The real competition map arrived mid-session

### 3.1 New map pulled in from `origin/ros2-jazzy`

Commit `1fbd7ac` added `supervisor/stack_master/maps/iros_2026_compete/`
(428 waypoints, ~43m track — notably longer than the ~28m practice track).
The same commit also **deleted** `submission/Dockerfile`,
`submission/README.md`, `submission/autodrive_devkit.sh` (our actual
competition entrypoint) and dropped the `sensors/vesc` submodule reference —
almost certainly an accidental overwrite from a teammate's stale local
checkout, not intentional.

**Handled safely**: did *not* merge/rebase onto `origin/ros2-jazzy` directly.
Instead cherry-picked only the wanted paths (`git checkout origin/ros2-jazzy
-- <map dir> <global_planner_params.yaml>`) onto our branch, leaving
`submission/` and everything else untouched. Also pulled in a legitimate,
map-specific tune that came with the same commit:
`global_planner_params.yaml`'s `safety_width`/`safety_width_sp` `0.8 -> 0.5`.

`submission/autodrive_devkit.sh`'s default `MAP_NAME` updated to
`iros_2026_compete` (was `iros_2026`) — this is what the real submission now
targets by default.

The commit message also confirmed a config choice we'd already made
independently: *"when using use_kinematic_odom=true inside autodrive_adapter,
imu0_relative should be set to true"* — matches our existing `ekf.yaml`.

### 3.2 Local AutoDRIVE Simulator was still the OLD track

After switching the devkit to the new map, RViz's SLAM map didn't match what
the user saw in the AutoDRIVE Simulator GUI. Investigated and confirmed: the
Unity simulator *binary* (tracked in git at
`AutoDRIVE-RoboRacer-Sim-Racing/autodrive_simulator/`) was byte-identical
across our checkout and every recent upstream tag/branch (`2026-icra`,
`2026-iros`, `origin/main`) — the simulator itself had not been updated, and
(confirmed via `Data/level0` — only one level directory) this build is
single-track with no in-game selector. The map-side data (pbstream,
waypoints) had been distributed, but the matching simulator build had not.

**Fix**: found and pulled `autodriveecosystem/autodrive_roboracer_sim:2026-iros-compete`
from Docker Hub (pushed 2026-09-14) — the real competition track, matching
naming convention of the practice tag (`2026-iros-practice`).

**Follow-on bug**: the official image ships `autodrive_simulator.sh` with
every launch line commented out and `ENTRYPOINT=/bin/bash` (unlike our own
locally-patched `:local` build) — `docker run -d` with no command just
starts bash and exits immediately. Fixed in `submission/tools/race.sh`'s
`sim_up()` to pass the launch command explicitly as bash's `-c` argument
(not a second nested `bash -c`, which was a bug in the first attempted fix —
entrypoint is already `/bin/bash`, doubling it up made the outer bash try to
execute a script literally named "bash").

`race.sh`'s default `SIM_IMAGE` updated to
`autodriveecosystem/autodrive_roboracer_sim:2026-iros-compete`.

### 3.3 `race.sh`: added `rviz` target

`./race.sh up rviz` / `down rviz` / `logs rviz` — opens RViz2 (X11, needs
devkit already up) preloaded with `stack_master`'s own `config/SIM/sim.rviz`
(shows Cartographer's `/map`, TF, and the global raceline/trackbounds
markers). Wired into `all` target and `do_status`'s process check alongside
bag/logger.

---

## 4. Localization on the new map — the current, unresolved problem

### 4.1 Symptom: car doesn't even start from the correct pose

RViz showed the car's estimated pose nowhere near its actual position in the
AutoDRIVE sim (screenshot: `localization_Problem.png`) — track *shape*
matched exactly between RViz's occupancy grid and the sim's own view (rules
out a map-generation/orientation-convention bug), but the *position* was
off by roughly a third of the track.

### 4.2 Root cause: no automatic initial-pose alignment

`cartographer_initial_pose_bridge.py` is entirely passive — it only resets
Cartographer's pose when a human manually publishes `/initialpose` (RViz's
"2D Pose Estimate" tool). Nothing calls it automatically at boot.
Cartographer's live localization trajectory starts with no seed, and its own
global relocalization search is bounded and deliberately throttled
(`max_constraint_distance=15.0`, `global_sampling_ratio=0.05`) — it's
designed to refine an already-roughly-correct pose, not to blindly find the
car anywhere on the map. The whole system works today only by convention:
*physically placing the car at the mapped origin* (documented in
`stack_master/README.md`). That convention held for the practice map (by
coincidence of how it was mapped) and didn't hold for the new map.

**Measured live** (car stationary, so no motion-timing ambiguity): ground
truth (`/autodrive/roboracer_1/ips`) at `(0.803, 3.158)` vs Cartographer's
estimate (`/car_state/pose`, map frame) at `(6.464, 0.056)` — **~6.46m
static offset**, present from a cold start with zero motion.

**Compounding factor**: the simulator's collision-triggered respawns (reset
to "last checkpoint") hit the exact same blind spot, repeatedly, throughout
the race — Cartographer has no visibility into the teleport, so each
collision compounds rather than resets the error. This directly explains
the observed pattern of respawns making things progressively worse, not
better.

### 4.3 Fix implemented: `ground_truth_pose_seeder`

New node: `state_estimation/state_estimation/ground_truth_pose_seeder.py`,
registered in `state_estimation/setup.py`, launched from
`supervisor/stack_master/launch/base_system_launch.xml` (gated by the same
`sim && sim_type==autodrive` condition as the AutoDRIVE bridge, since it
depends on AutoDRIVE-only ground-truth topics).

Design: ground truth (`/autodrive/roboracer_1/odom`) is in the simulator's
own **world frame**, not Cartographer's **map frame** — these only coincide
if the car spawns at exactly the pose the track was mapped from (confirmed
they don't, via the 6.46m measurement above). Rather than comparing ground
truth against Cartographer's own live (untrustworthy) pose estimate, which
would be circular, the node computes a one-time SE(2) calibration transform
(rotation + translation) using a **non-circular** reference: the very first
ground-truth pose received (position + heading), matched against the global
raceline's own `s=0` waypoint (`x_m`, `y_m`, `psi_rad`) — the
offline-optimized raceline's start point *is* the map frame's definition of
"the start line," independent of anything Cartographer currently believes.

The same fixed transform is then reapplied to convert live ground truth into
map-frame `/initialpose` publishes: once at boot, and again every time
`/autodrive/roboracer_1/collision_count` increments (detected respawn).
Reuses `cartographer_initial_pose_bridge`'s existing `/initialpose` handler
unchanged — no changes needed to Cartographer's lua configs.

**An earlier alternative design was considered and rejected**: doing a
"nearest waypoint" lookup by comparing raw ground-truth coordinates directly
against raw waypoint coordinates. Rejected because waypoints are in map
frame and ground truth is in world frame — comparing them directly (without
first correcting for the unknown offset between the two frames) is not a
valid nearest-neighbor search, and would not generalize to the
collision-reseed case (which needs to work correctly for a checkpoint
anywhere on the track, not just near `s=0`).

### 4.4 Testing found a new, distinct problem: orientation looked wrong

After the position fix, a follow-up screenshot (`LP2.png`) showed correct
*position* (matched the sim's actual spawn point) but what looked like a
very wrong *heading* (~150-180 degrees off) — and the car kept crashing
constantly (collision count climbing by 1 roughly every 1.7 seconds).

Investigated in order:

1. **Ground-truth quaternion checked against independently-measured
   displacement heading** (car briefly moving): quaternion-derived yaw
   (-70.8 deg) vs displacement-derived true heading (-78.2 deg) — within
   ~7 degrees, i.e. the quaternion is *not* meaningfully wrong (ruled out
   the initial "Unity left-handed vs ROS right-handed quaternion" theory,
   despite `autodrive_bridge.py` publishing the orientation quaternion
   completely raw/unconverted from Unity's wire format).
2. **`psi_rad`'s convention checked against pure map-frame geometry** (no
   cross-frame comparison needed): waypoint 0's `psi_rad` (-68.8 deg) vs the
   geometric heading from waypoint 0 to waypoint 1 via `atan2` (-65.9 deg) —
   within ~3 degrees, i.e. `psi_rad` uses the expected standard convention.
3. **End-to-end traced what the node actually computes vs. what Cartographer
   actually adopts**: using the logged calibration (`theta_offset=21.22
   deg`), predicted the map-frame yaw that should be published for a live
   ground-truth sample, then immediately read Cartographer's own
   `/tracked_pose` right after the next collision-triggered reseed —
   predicted ~-47.7 deg, actual ~-45.0 deg. **Match**, within normal timing
   noise. The seeding pipeline (calibration math, `/initialpose` publish,
   `cartographer_initial_pose_bridge`'s handling, Cartographer's adoption of
   the seed) is confirmed working correctly end-to-end.
4. **Possible red herring identified**: the "red arrow" in both screenshots
   sits right next to a text label "Start Sector 0" — this exactly matches
   `sector_tuner.py`'s `marker_callback()`, which publishes a **static**
   `Marker` (`marker_text.text = f"Start Sector {i}"`) at each sector
   boundary, fixed regardless of the car's actual live pose. It's possible
   both screenshots were read as "the car's pose" when they may actually
   show this unrelated, always-present UI marker. Not yet fully confirmed
   which RViz element is the actual car pose display in `sim.rviz`
   (candidates: the `RobotModel` display, or TF axes at `base_link`).

### 4.5 The actual, deeper finding: Cartographer can't hold a pose on this map, even stationary

Direct, decisive test: with the car verified stationary (ground truth
position exactly matched the calibration reference point, unchanged), and
the EKF-fused odometry Cartographer consumes (`/early_fusion/odom`) verified
completely stable at `(0, 0, 0)`, **`/tracked_pose` still drifted** — `(4.27,
1.12)` then `(5.04, 1.34)` moments later, i.e. actively continuing to move
away, not settling at a locked-but-wrong pose.

This rules out:
- The seeding logic (confirmed working correctly in 4.3/4.4.3).
- Bad odometry/motion-prior input (confirmed stable at origin).
- The car actually moving (confirmed stationary via ground truth).

**This points to a scan-matching/map-quality problem specific to
`iros_2026_compete.pbstream` itself** — Cartographer's own local
scan-matching and/or pose-graph optimization is unstable on this map,
independent of how well it's seeded. Not yet root-caused further (e.g.
whether the map has sparse/ambiguous features at the spawn location, or a
lower-quality mapping run than the practice track).

---

## 5. Open question / where we left off

No amount of correct seeding can fix a map Cartographer can't reliably
scan-match against. Two directions floated, not yet decided:

1. Investigate the map-quality theory directly — e.g. inspect how well the
   live lidar scan lines up with the loaded map in RViz, check for sparse
   or repetitive/ambiguous features near the spawn point, consider whether
   `iros_2026_compete.pbstream` needs to be regenerated.
2. Build a hybrid fallback using Follow-The-Gap (FTG) — a reactive,
   map-independent controller — for use when localization can't be trusted,
   not just as a post-collision recovery trigger. Note: the existing FTG
   trigger in `state_machine.py` only fires from `StateType.TRAILING`
   (opponent-trailing deadlock recovery) — since this is a solo race with no
   opponents, that path is effectively unreachable today. A collision- or
   localization-confidence-triggered FTG mode would be new state-machine
   logic, not a reuse of something already wired up.

Also still fully untested end-to-end on the new map: whether laps can
actually be completed at all once/if localization is stable, and the
5-sector speed-scaling / `t_clip_min` tuning done on the practice map has
not been redone for `iros_2026_compete` (different track length/geometry).
