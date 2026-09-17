# Compete-Map-IROS-2026 — commit summary

## 1. `fix(slam)` — dual-parent TF conflict
**Problem:** Cartographer published `map→base_link` directly while `autodrive_adapter` also published `odom→base_link` — two owners for one frame. Any publish lag broke the TF tree ("unconnected trees"), causing 100 collisions/10 laps.
**Fix:** `published_frame="odom"` instead of `"base_link"`.
**Why it works:** Cartographer now only publishes `map→odom`; `odom→base_link` has exactly one owner.

## 2. `fix(ekf)` — dual absolute-yaw fusion
**Problem:** Both `odom0` and `imu0` fed absolute yaw into the EKF, which fought itself (confirmed via `/diagnostics`), feeding a noisy prior into scan matching.
**Fix:** Disabled `imu0`'s yaw fusion, kept its `vyaw`.
**Why it works:** One sensor owns pose, the other owns velocity — no more fighting. Verified: 0 collisions over 10 laps.

## 3. `fix(lap_analyser)` — spurious lap completions
**Problem:** Any >1m backward `s` jump counted as a lap, with no minimum-time guard — Cartographer's periodic pose-graph correction occasionally caused exactly that.
**Fix:** Reject lap completions under 5s.
**Why it works:** No real lap is that fast. Confirmed official scoring topics are unaffected (simulator ground truth, separate code path).

## 4. `fix(tools)` — stale tunables in baseline_logger
**Problem:** Logger read `m_l1`/`q_l1`/etc. from YAML at startup, so a live `ros2 param set` sweep silently logged the wrong values.
**Fix:** Query live values from the running nodes' parameter services instead.
**Why it works:** The CSV now reflects what actually drove the car, not the on-disk default.

## 5. `feat(tuning)` — curvature-based speed sectors (practice map)
**Problem:** One sector for the whole track meant corners and straights could only be scaled together.
**Fix:** Split into 5 sectors from the raceline's curvature profile; corners stay at `0.2`, straights raised to `0.35`.
**Why it works:** Speed now differs by track shape instead of one global number.

## 6. `feat(maps)` — add the real competition map
**Problem:** The real map arrived in a teammate's commit that also accidentally deleted our submission files.
**Fix:** Cherry-picked only the map directory + a legitimate `safety_width` tune from that commit; left the deletions behind.
**Why it works:** Gets the real map without importing the accidental damage.

## 7. `chore(submission)` — default to the competition map
**Problem:** The real entrypoint still defaulted to the practice map.
**Fix:** `MAP_NAME` default → `iros_2026_compete`.
**Why it works:** The actual submission now targets the actual race track by default.

## 8. `feat(tools)` — rviz + sim entrypoint fix
**Problem:** Local testing was running the wrong (practice) simulator image; the correct official image's entrypoint is bare `bash` with its launch script commented out, so it just exited immediately.
**Fix:** Switched to `autodrive_roboracer_sim:2026-iros-compete`; pass the launch command explicitly instead of relying on the entrypoint. Added an `rviz` target to see SLAM's map/TF/raceline live.
**Why it works:** Now boots the real track's simulator correctly, and localization is actually visible while testing.

## 9. `feat(state_estimation)` — auto-seed pose from ground truth
**Problem:** Cartographer's pose bridge is passive — nothing seeds it automatically. Measured a fixed ~6.46m offset from a cold start, and every collision-respawn hit the same blind spot, compounding the error.

![RViz's estimated car pose vs. AutoDRIVE's actual spawn point — same track shape, wrong position](docs/images/localization_Problem.png)
*RViz (top, red dot) vs. AutoDRIVE Simulator (bottom, blue dot): same track, car placed in the wrong spot — the ~6.46m cold-start offset.*

**Fix:** New node computes a one-time world→map calibration (ground truth vs. the raceline's own start waypoint — not Cartographer's own uncertain pose) and re-publishes the corrected pose to `/initialpose`, at boot and on every collision.
**Why it works:** Uses a trustworthy, non-circular reference for calibration, and re-anchors after every respawn, not just once. (A separate, deeper scan-matching issue on this map was found afterward — documented, not yet fixed.)

## 10. `docs` — session write-up
**Problem:** A long investigation needed a durable record for handoff.
**Fix:** Added `whatsgoingon.md`.
**Why it works:** N/A — documentation, not a code fix.

## 11. Still unresolved: Cartographer can't hold a pose on the new map
**Problem:** Even after commit 9's fix, Cartographer's own scan-matching drifts several meters within seconds — confirmed with the car completely stationary and its odometry input verified frozen at `(0,0,0)`. So it's not the seed, not bad motion input, not the car actually moving — Cartographer itself can't stay locked on `iros_2026_compete.pbstream`.

![Post-fix test: position now correct, but the pose looked wrong shortly after](docs/images/LP2.png)
*After the commit-9 fix: position matched AutoDRIVE's actual spawn point, but heading looked off — turned out to be this drift, not a calibration bug.*
**Status:** Not root-caused. Likely a map-quality issue (sparse/ambiguous features near the spawn point, or a lower-quality mapping run than the practice track's) rather than anything in this branch's fixes.
**Open options:**
- Inspect how well the live lidar scan lines up with the loaded map in RViz, sector by sector, to find where matching breaks down.
- Consider re-mapping `iros_2026_compete` if the map itself is the problem.
- Build a Follow-The-Gap (FTG) fallback for when localization can't be trusted — not a bolt-on for collision recovery alone, but a genuine reactive/map-independent mode. Note: the existing FTG trigger in `state_machine.py` only fires from `StateType.TRAILING` (opponent-trailing deadlock recovery), which is unreachable in this solo race — a collision- or confidence-triggered FTG mode would be new logic, not a reuse of something already wired up.


