# Global Planning & Slicing Documentation (Task 1)

> **Scope:** `planner/global_planner`, `base_system/utilities/nodes/sector_tuner`, `base_system/utilities/nodes/map_editor`, and `supervisor/stack_master` on `ASUF1tenth/race_stack_asuf1tenth` (`ros2-jazzy`), incorporating the `iros_2026` sector setup from `feat/iros2026-ot-sectors`, findings from `proof/SUMMARY.md`, and the slicer `-1` index fix on branch `fix/slicer-neg-index`.

---

## 1. Big Picture: What Global Planning & Slicing Produce

For any track `MAP_NAME`, all map artifacts live in:
`supervisor/stack_master/maps/<MAP_NAME>/`

The offline pipeline generates three core files used at runtime:

| File | Produced by | Consumed at runtime by | Purpose |
|---|---|---|---|
| `global_waypoints.json` (+ `<MAP_NAME>.png` / `.yaml`) | `global_planner` | `global_republisher` -> `/global_waypoints`, `/centerline_waypoints`, `/global_waypoints/shortest_path`, `/trackbounds/markers` | Stores the minimum-curvature raceline (`global_traj_wpnts_iqp`), centerline, shortest path, track bounds, and map info |
| `speed_scaling.yaml` | `sector_slicer` | `sector_tuner` -> `/global_waypoints_scaled` | Scales waypoint target speeds (`vx_mps`) per sector and caps them by `global_limit` |
| `ot_sectors.yaml` | `ot_sector_slicer` | `ot_interpolator` (ROS params) -> `state_machine` | Defines overtaking sector index ranges (`start`, `end`, `ot_flag`) |

> **Note:** At runtime, `state_machine` reads `n_sectors` and `Overtaking_sectorN.{start, end, ot_flag}` directly as ROS parameters from `/ot_interpolator`. The `/global_waypoints/overtaking` topic published by `ot_interpolator` currently has no downstream consumer, so `yeet_factor`, `spline_len`, and `ot_sector_begin` do not affect `state_machine` decisions.

---

## 2. Step-by-Step: Running the Global Planner for a New Map

There are two ways to generate `global_waypoints.json` depending on whether you are mapping live (car / AutoDRIVE) or post-processing an already-saved map offline.

### Option A — Offline from an Existing Map (Recommended after mapping / editing)

Use `map_editor_launch.xml` when you already have `<MAP_NAME>.yaml` and `<MAP_NAME>.png` inside `supervisor/stack_master/maps/<MAP_NAME>/`:

```bash
source /opt/ros/jazzy/setup.bash
source ~/ws/install/setup.bash

ros2 launch map_editor map_editor_launch.xml map_name:=<MAP_NAME> map_editor_mapping:=False
```

- If the driving-direction arrow on the raceline plot points the wrong way, re-run with:
  ```bash
  ros2 launch map_editor map_editor_launch.xml map_name:=<MAP_NAME> map_editor_mapping:=False reverse:=True
  ```
- Inspect the `global_planner` plot window and close it when satisfied — closing it triggers serialization of `global_waypoints.json`, after which `sector_slicer` and `ot_sector_slicer` automatically proceed once `/global_waypoints`, `/global_waypoints/shortest_path`, and `/trackbounds/markers` are published.

### Option B — Live Mapping (Physical Car or AutoDRIVE Sim)

Use `mapping_launch.xml` (launches bringup, Cartographer SLAM in mapping mode, `global_planner`, `sector_slicer`, `ot_sector_slicer`, and `global_republisher`):

```bash
# AutoDRIVE sim example (do NOT pass racecar_version:=SIM; SIM lacks slam/f110_2d_loc.lua)
ros2 launch stack_master mapping_launch.xml sim:=True sim_type:=autodrive map_name:=<MAP_NAME>

# Physical car example (e.g. NUC2)
ros2 launch stack_master mapping_launch.xml sim:=False racecar_version:=NUC2 map_name:=<MAP_NAME>
```

> **Warning:** Do not pass `racecar_version:=SIM` when launching Cartographer-based flows: `supervisor/stack_master/config/SIM/` is missing `slam/f110_2d_loc.lua`, causing Cartographer to exit with a `FATAL` error (`SUMMARY.md` Bug #7).

### Key Global Planner Parameters (`supervisor/stack_master/config/global_planner/global_planner_params.yaml`)

- `safety_width` (`0.5` m in YAML; README recommends `0.3` m on narrow tracks <= `0.50` m): car width + safety margin for IQP raceline optimization.
- `safety_width_sp` (`0.5` m): same for shortest-path calculation.
- `occupancy_grid_threshold` (`25`): occupancy threshold (`20-30` recommended for small/noisy tracks).
- `filter_kernel_size` (`5`; README recommends `3` for narrow tracks): morphological opening kernel size.
- `required_laps` (`0` in YAML): laps required before generating waypoints (`0` skips the +/-15% driven-distance check in `extract_centerline`).
- `reverse_mapping` (`False`): reverses raceline direction.

---

## 3. Step-by-Step: Slicing Speed & Overtaking Sectors (`sector_slicer` & `ot_sector_slicer`)

Both slicers wait for `/global_waypoints`, `/global_waypoints/shortest_path`, and `/trackbounds/markers`, then open a Matplotlib GUI:

1. **Speed Slicer (`sector_slicer`)** runs first/alongside and writes `speed_scaling.yaml` (`sector_tuner` params).
2. **Overtaking Sector Slicer (`ot_sector_slicer`)** writes `ot_sectors.yaml` (`ot_interpolator` params).
3. In the GUI:
   - Drag the slider (`Wpnt idx`) to choose each sector boundary.
   - Click **`Select S`** / **`Select Overtaking S`** to record a boundary.
   - Click **`Done`** when finished.
4. Both slicers call `ros2 run sector_tuner finish_sector.sh`, which runs:
   ```bash
   colcon build --packages-select stack_master
   ```
   **Important:** Re-source your workspace (`source ~/ws/install/setup.bash`) after `finish_sector.sh` finishes so runtime launch files pick up the newly installed YAML files from `stack_master`'s share directory.

If you only need to re-slice an existing map without re-running `global_planner`, run `global_republisher` (pointing `map_path` to the map folder) alongside `ot_sector_slicer` / `sector_slicer`.

---

## 4. Slicer `-1` Index Bug (Fixed) & Other Important Constraints

### Bug 1 (FIXED on `fix/slicer-neg-index`): Slicer `-1` Index & Misleading Slider Label
- **Where:**
  - `base_system/utilities/nodes/sector_tuner/sector_tuner/ot_sector_slicer.py` (lines `127` and `162`)
  - `base_system/utilities/nodes/sector_tuner/sector_tuner/sector_slicer.py` (lines `128` and `162`)
- **What the bug was:**
  1. The slider was created with `Slider(axslider, 'S [m]', 0, len(s), valinit=0, valfmt='%d')` — labeled `'S [m]'` even though `len(s)` is a **waypoint index count** (at `0.1 m` spacing), not meters, and `len(s)` is 1 past the valid array index range `0..len(s)-1`.
  2. `update_s(val)` computed `idx = int(slider.val) - 1`. When the slider was at `0` (`valinit=0`), `idx` evaluated to **`-1`**, so clicking **Select** appended `-1` to `self.sector_pnts` (`[-1, 0, ...]`), writing an invalid first sector:
     ```yaml
     Overtaking_sector0:
       start: -1
       end: 0
       ot_flag: false
     ```
     This exact failure occurred in `proof/container_tmp/slicer.log` (`Selected Overtaking Sector IDXs: [-1, 0, 27, ...]`, producing `n_sectors: 10`).
- **Fix applied in this task (4 lines across both files):**
  1. In `update_s(val)` (`ot_sector_slicer.py:127` and `sector_slicer.py:128`):
     ```python
     # Before:
     idx = int(slider.val) - 1
     # After:
     idx = max(0, min(len(s) - 1, int(slider.val)))
     ```
  2. In `Slider(...)` (`ot_sector_slicer.py:162` and `sector_slicer.py:162`):
     ```python
     # Before:
     slider = Slider(axslider, 'S [m]', 0, len(s), valinit=0, valfmt='%d')
     # After:
     slider = Slider(axslider, 'Wpnt idx', 0, len(s) - 1, valinit=0, valfmt='%d')
     ```
  This clamps the selected waypoint index strictly to `[0, len(s) - 1]` (never `-1` and never out-of-bounds in `update_map`) while keeping `self.sector_pnts.append(len(s))` in `finish()` unchanged so the final sector `end` still matches the total waypoint count.
- **Note if running an unmerged branch without this fix:** Move the slider to `>= 1` before clicking **Select** and check the generated YAML for any `start: -1` entry before rebuilding `stack_master`.

### Other Important Constraints on `ot_sectors.yaml`
1. **Keep `n_sectors < 10` (indices `0..8` max):** `state_machine.py` (`ot_flag_cb`) parses the sector index from the **last character** of the parameter name — 10 or more sectors (`Overtaking_sector10+`) silently breaks live parameter updates.
2. **Keep the last sector `ot_flag: false`:** `ot_interpolator.py:179` writes `schedule[start + j]` up to `spline_len - 1` without a bounds check, which can index past the end of the waypoint array if the final sector is enabled.
3. **Do not change waypoint spacing (`0.1 m`) casually:** `state_machine` (`waypoints_dist = 0.1`) and `spline_planner` (`int(cur_s * 10)`) hard-code `0.1 m` waypoint spacing.

---

## 5. Reference Example: How `iros_2026` Was Sliced (`feat/iros2026-ot-sectors`)

`iros_2026` has **283 waypoints** (`28.17 m` lap length, `0.1 m` spacing). On branch `feat/iros2026-ot-sectors` (`1aa387f`), the single whole-lap sector was replaced with **9 sectors** (`Overtaking_sector0`..`Overtaking_sector8`) placed at corner apexes (local maxima of smoothed `|kappa|`) and curvature zero-crossings using `kappa_radpm` and `d_left + d_right` from `global_waypoints.json`:

| Sector | Waypoint Range (`start`-`end`) | `ot_flag` | Engineering Reason |
|---|---|---|---|
| `0`-`5` | `0`-`149` (breaks at `0, 28, 50, 79, 104, 136`) | `false` | Corners / short segments (`sector2` `50-78` is only `2.89 m`, shorter than a `3.0 m` `spline_len: 30` ramp; hairpins are wide up to `2.29 m` but have `|kappa|` up to `1.04`) |
| **`6`** | **`150`-`217`** (`6.77 m` main straight) | **`true`** | Low curvature (`|kappa| <= 0.17`, `R >= 5.8 m`), fastest section (`5.9-8.9 m/s`), and long enough to fit overtaking maneuvers |
| `7` | `218`-`257` | `false` | Corner section |
| `8` | `258`-`283` | `false` | Final sector before wrap-around; must remain `false` due to `ot_interpolator.py:179` bounds |

### Checklist When Preparing Any New Real-Car Map
1. Confirm the exact `map_name` the physical car will use and verify `global_waypoints.json` has `0.1 m` waypoint spacing.
2. Slice into `< 10` sectors aligned to straights vs. corners (do not enable `ot_flag` on tight corners just because they are wide, and keep the last sector `false`).
3. Verify `ot_sectors.yaml` has **no `start: -1`** entry.
4. Rebuild `stack_master` (`colcon build --packages-select stack_master`) and re-source `install/setup.bash`.
5. Verify at runtime that `state_machine` sees the updated parameters:
   ```bash
   ros2 param get /ot_interpolator n_sectors
   ros2 param get /ot_interpolator Overtaking_sector6.ot_flag
   ```
