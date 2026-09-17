# Compete-Map-IROS-2026 — commit summary

<p align="center">
  <img src="https://img.shields.io/badge/status-10%2F11%20resolved-brightgreen" alt="status"/>
  <img src="https://img.shields.io/badge/last%20updated-Sep%202026-blue" alt="last updated"/>
</p>

---

## Overview

| # | Commit | Type | Summary | Status |
|---|--------|------|---------|--------|
| 1 | `fix(slam)` | 🐛 fix | Dual-parent TF conflict | ✅ Resolved |
| 2 | `fix(ekf)` | 🐛 fix | Dual absolute-yaw fusion | ✅ Resolved |
| 3 | `fix(lap_analyser)` | 🐛 fix | Spurious lap completions | ✅ Resolved |
| 4 | `fix(tools)` | 🐛 fix | Stale tunables in baseline_logger | ✅ Resolved |
| 5 | `feat(tuning)` | ✨ feat | Curvature-based speed sectors | ✅ Resolved |
| 6 | `feat(maps)` | ✨ feat | Add the real competition map | ✅ Resolved |
| 7 | `chore(submission)` | 🔧 chore | Default to competition map | ✅ Resolved |
| 8 | `feat(tools)` | ✨ feat | rviz + sim entrypoint fix | ✅ Resolved |
| 9 | `feat(state_estimation)` | ✨ feat | Auto-seed pose from ground truth | ✅ Resolved |
| 10 | `docs` | 📝 docs | Session write-up | ✅ Done |
| 11 | — | 🔴 open | Cartographer can't hold a pose | ⚠️ Unresolved |

---

## Resolved

- [x] **1. `fix(slam)` — dual-parent TF conflict**

<details>
<summary><b>Problem</b></summary>

Cartographer published `map→base_link` directly while `autodrive_adapter` also published `odom→base_link` — two owners for one frame. Any publish lag broke the TF tree ("unconnected trees"), causing 100 collisions/10 laps.
</details>

<details>
<summary><b>Fix</b></summary>

`published_frame="odom"` instead of `"base_link"`.
</details>

<details>
<summary><b>Why it works</b></summary>

Cartographer now only publishes `map→odom`; `odom→base_link` has exactly one owner.
</details>

---

- [x] **2. `fix(ekf)` — dual absolute-yaw fusion**

<details>
<summary><b>Problem</b></summary>

Both `odom0` and `imu0` fed absolute yaw into the EKF, which fought itself (confirmed via `/diagnostics`), feeding a noisy prior into scan matching.
</details>

<details>
<summary><b>Fix</b></summary>

Disabled `imu0`'s yaw fusion, kept its `vyaw`.
</details>

<details>
<summary><b>Why it works</b></summary>

One sensor owns pose, the other owns velocity — no more fighting. Verified: 0 collisions over 10 laps.
</details>

---

- [x] **3. `fix(lap_analyser)` — spurious lap completions**

<details>
<summary><b>Problem</b></summary>

Any >1m backward `s` jump counted as a lap, with no minimum-time guard — Cartographer's periodic pose-graph correction occasionally caused exactly that.
</details>

<details>
<summary><b>Fix</b></summary>

Reject lap completions under 5s.
</details>

<details>
<summary><b>Why it works</b></summary>

No real lap is that fast. Confirmed official scoring topics are unaffected (simulator ground truth, separate code path).
</details>

---

- [x] **4. `fix(tools)` — stale tunables in baseline_logger**

<details>
<summary><b>Problem</b></summary>

Logger read `m_l1`/`q_l1`/etc. from YAML at startup, so a live `ros2 param set` sweep silently logged the wrong values.
</details>

<details>
<summary><b>Fix</b></summary>

Query live values from the running nodes' parameter services instead.
</details>

<details>
<summary><b>Why it works</b></summary>

The CSV now reflects what actually drove the car, not the on-disk default.
</details>

---

- [x] **5. `feat(tuning)` — curvature-based speed sectors (practice map)**

<details>
<summary><b>Problem</b></summary>

One sector for the whole track meant corners and straights could only be scaled together.
</details>

<details>
<summary><b>Fix</b></summary>

Split into 5 sectors from the raceline's curvature profile; corners stay at `0.2`, straights raised to `0.35`.
</details>

<details>
<summary><b>Why it works</b></summary>

Speed now differs by track shape instead of one global number.
</details>

---

- [x] **6. `feat(maps)` — add the real competition map**

<details>
<summary><b>Problem</b></summary>

The real map arrived in a teammate's commit that also accidentally deleted our submission files.
</details>

<details>
<summary><b>Fix</b></summary>

Cherry-picked only the map directory + a legitimate `safety_width` tune from that commit; left the deletions behind.
</details>

<details>
<summary><b>Why it works</b></summary>

Gets the real map without importing the accidental damage.
</details>

---

- [x] **7. `chore(submission)` — default to the competition map**

<details>
<summary><b>Problem</b></summary>

The real entrypoint still defaulted to the practice map.
</details>

<details>
<summary><b>Fix</b></summary>

`MAP_NAME` default → `iros_2026_compete`.
</details>

<details>
<summary><b>Why it works</b></summary>

The actual submission now targets the actual race track by default.
</details>

---

- [x] **8. `feat(tools)` — rviz + sim entrypoint fix**

<details>
<summary><b>Problem</b></summary>

Local testing was running the wrong (practice) simulator image; the correct official image's entrypoint is bare `bash` with its launch script commented out, so it just exited immediately.
</details>

<details>
<summary><b>Fix</b></summary>

Switched to `autodrive_roboracer_sim:2026-iros-compete`; pass the launch command explicitly instead of relying on the entrypoint. Added an `rviz` target to see SLAM's map/TF/raceline live.
</details>

<details>
<summary><b>Why it works</b></summary>

Now boots the real track's simulator correctly, and localization is actually visible while testing.
</details>

---

- [x] **9. `feat(state_estimation)` — auto-seed pose from ground truth**

<details>
<summary><b>Problem</b></summary>

Cartographer's pose bridge is passive — nothing seeds it automatically. Measured a fixed ~6.46m offset from a cold start, and every collision-respawn hit the same blind spot, compounding the error.
</details>

<div align="center">
  <img src="docs/images/localization_Problem.png" alt="RViz's estimated car pose vs. AutoDRIVE's actual spawn point — same track shape, wrong position" width="600"/>
  <br/>
  <em>RViz (top, red dot) vs. AutoDRIVE Simulator (bottom, blue dot): same track, car placed in the wrong spot — the ~6.46m cold-start offset.</em>
</div>

<details>
<summary><b>Fix</b></summary>

New node computes a one-time world→map calibration (ground truth vs. the raceline's own start waypoint — not Cartographer's own uncertain pose) and re-publishes the corrected pose to `/initialpose`, at boot and on every collision.
</details>

<details>
<summary><b>Why it works</b></summary>

Uses a trustworthy, non-circular reference for calibration, and re-anchors after every respawn, not just once. (A separate, deeper scan-matching issue on this map was found afterward — documented, not yet fixed.)
</details>

---

- [x] **10. `docs` — session write-up**

> [!NOTE]
> Documentation, not a code fix. Added `whatsgoingon.md` for durable handoff record.

---

## Unresolved

> [!WARNING]
> The following issue is **not yet root-caused** and blocks reliable autonomous driving on the competition map.

- [ ] **11. Cartographer can't hold a pose on the new map**

Even after commit 9's fix, Cartographer's own scan-matching drifts several meters within seconds — confirmed with the car completely stationary and its odometry input verified frozen at `(0,0,0)`. So it's not the seed, not bad motion input, not the car actually moving — Cartographer itself can't stay locked on `iros_2026_compete.pbstream`.

<div align="center">
  <img src="docs/images/LP2.png" alt="Post-fix test: position now correct, but the pose looked wrong shortly after" width="600"/>
  <br/>
  <em>After the commit-9 fix: position matched AutoDRIVE's actual spawn point, but heading looked off — turned out to be this drift, not a calibration bug.</em>
</div>

**Status:** Not root-caused. Likely a map-quality issue (sparse/ambiguous features near the spawn point, or a lower-quality mapping run than the practice track's) rather than anything in this branch's fixes.

**Open options:**

- [ ] Inspect how well the live lidar scan lines up with the loaded map in RViz, sector by sector, to find where matching breaks down.
- [ ] Consider re-mapping `iros_2026_compete` if the map itself is the problem.
- [ ] Build a Follow-The-Gap (FTG) fallback for when localization can't be trusted — not a bolt-on for collision recovery alone, but a genuine reactive/map-independent mode. Note: the existing FTG trigger in `state_machine.py` only fires from `StateType.TRAILING` (opponent-trailing deadlock recovery), which is unreachable in this solo race — a collision- or confidence-triggered FTG mode would be new logic, not a reuse of something already wired up.
