#!/usr/bin/env python3
"""Local tuning-experiment logger: one self-contained CSV per race run.

Not part of the competition submission image. Run inside the devkit
container alongside a race (via `docker cp` + a second `docker exec`
shell), in parallel with `ros2 bag record -a`. Subscribes to the
AutoDRIVE bridge's raw lap/collision topics and, at startup, queries the
current pure-pursuit/speed-scaling tunables live from the running
`/sector_tuner` and `/controller` nodes' parameter services (not from the
YAML files on disk) so every row in the output CSV reflects whatever was
actually driving the car during this run -- including any
`ros2 param set` live-tuning override made without touching the YAML.
Every row is a self-contained (config, result) sample; multiple runs'
CSVs can be concatenated for cross-run analysis.

Per the competition rules: lap 1 is the warm-up lap and any lap 12 is an
optional cool-down lap; only laps 2-11 (the 10 race laps) are scored,
collisions included. Collision penalty is a flat 10s per collision
(1 collision -> -10s, 2 -> -20s total), applied only to collisions that
happened during the scored laps.
"""
import argparse
import csv
import datetime
import os
import sys

import rclpy
from rclpy.node import Node
from std_msgs.msg import Int32, Float32
from rcl_interfaces.srv import GetParameters
from rcl_interfaces.msg import ParameterType

FIELDNAMES = [
    'run_id', 'row_type', 'lap_number', 'scored', 'lap_time_s',
    'collisions_this_lap', 'global_speed_limit', 'm_l1', 'q_l1',
    'start_scale_speed', 'downscale_factor', 'race_lap_times_s',
    'avg_race_lap_time_s', 'best_lap_time_s', 'total_race_time_s',
    'collision_count', 'collision_penalty_s', 'total_score_time_s',
    'disqualified',
]

FIRST_SCORED_LAP = 2
LAST_SCORED_LAP = 11
COLLISION_PENALTY_PER_HIT_S = 10
DISQUALIFY_AFTER_COLLISIONS = 10

WS = os.environ.get('WS', '/home/autodrive_devkit_ws')

_PARAM_VALUE_GETTERS = {
    ParameterType.PARAMETER_BOOL: lambda pv: pv.bool_value,
    ParameterType.PARAMETER_INTEGER: lambda pv: pv.integer_value,
    ParameterType.PARAMETER_DOUBLE: lambda pv: pv.double_value,
    ParameterType.PARAMETER_STRING: lambda pv: pv.string_value,
}


def _get_live_params(node: Node, remote_node: str, names: list, timeout_sec: float = 10.0) -> dict:
    """Fetch current parameter values directly from a running node's
    parameter service (not a YAML file) -- reflects any `ros2 param set`
    live-tuning override, since those don't touch the on-disk YAML."""
    client = node.create_client(GetParameters, f'{remote_node}/get_parameters')
    if not client.wait_for_service(timeout_sec=timeout_sec):
        raise RuntimeError(
            f'parameter service {remote_node}/get_parameters not available '
            f'-- is the race stack actually running?')
    req = GetParameters.Request()
    req.names = names
    future = client.call_async(req)
    rclpy.spin_until_future_complete(node, future, timeout_sec=timeout_sec)
    result = future.result()
    if result is None:
        raise RuntimeError(f'timed out fetching live parameters from {remote_node}')
    return {
        name: _PARAM_VALUE_GETTERS.get(pv.type, lambda _pv: None)(pv)
        for name, pv in zip(names, result.values)
    }


def load_live_tunables(node: Node) -> dict:
    sector_vals = _get_live_params(node, '/sector_tuner', ['global_limit'])
    ctrl_vals = _get_live_params(
        node, '/controller', ['m_l1', 'q_l1', 'start_scale_speed', 'downscale_factor'])
    return {
        'global_speed_limit': sector_vals['global_limit'],
        'm_l1': ctrl_vals['m_l1'],
        'q_l1': ctrl_vals['q_l1'],
        'start_scale_speed': ctrl_vals['start_scale_speed'],
        'downscale_factor': ctrl_vals['downscale_factor'],
    }


class BaselineLogger(Node):
    def __init__(self, csv_path: str, run_id: str):
        super().__init__('baseline_logger')
        self.csv_path = csv_path
        self.run_id = run_id

        self.get_logger().info('Fetching live tunable values from /sector_tuner and /controller...')
        self.tunables = load_live_tunables(self)

        os.makedirs(os.path.dirname(csv_path) or '.', exist_ok=True)
        self._csv_file = open(csv_path, 'w', newline='')
        self._writer = csv.DictWriter(self._csv_file, fieldnames=FIELDNAMES)
        self._writer.writeheader()

        self.lap_count = 0
        self.collision_count = 0
        self.latest_last_lap_time = None
        self._collisions_at_last_lap_boundary = 0
        self.lap_rows = []  # rows for scored laps, kept for the summary calc

        self.create_subscription(Int32, '/autodrive/roboracer_1/lap_count', self._on_lap_count, 10)
        self.create_subscription(Float32, '/autodrive/roboracer_1/last_lap_time', self._on_last_lap_time, 10)
        self.create_subscription(Int32, '/autodrive/roboracer_1/collision_count', self._on_collision_count, 10)

        self.get_logger().info(f'run_id={run_id} tunables={self.tunables}')
        self.get_logger().info(f'Logging to {csv_path} — Ctrl+C after the race to write the summary row.')

    def _on_last_lap_time(self, msg: Float32):
        # Published continuously (many times/sec) by the sim, not once per
        # lap — just cache the latest value; the actual "a lap finished"
        # event is a lap_count increment (see _on_lap_count).
        self.latest_last_lap_time = msg.data

    def _on_collision_count(self, msg: Int32):
        self.collision_count = msg.data

    def _on_lap_count(self, msg: Int32):
        if msg.data <= self.lap_count:
            self.lap_count = msg.data
            return
        completed_lap_number = self.lap_count
        self.lap_count = msg.data

        collisions_this_lap = self.collision_count - self._collisions_at_last_lap_boundary
        self._collisions_at_last_lap_boundary = self.collision_count
        scored = FIRST_SCORED_LAP <= completed_lap_number <= LAST_SCORED_LAP

        row = {
            'run_id': self.run_id,
            'row_type': 'lap',
            'lap_number': completed_lap_number,
            'scored': scored,
            'lap_time_s': self.latest_last_lap_time,
            'collisions_this_lap': collisions_this_lap,
            **self.tunables,
        }
        self._writer.writerow(row)
        self._csv_file.flush()
        if scored:
            self.lap_rows.append(row)

        lap_time_str = f'{self.latest_last_lap_time:.3f}s' if self.latest_last_lap_time is not None else 'n/a'
        self.get_logger().info(
            f'lap {completed_lap_number} (scored={scored}): {lap_time_str}, '
            f'{collisions_this_lap} collision(s) this lap'
        )

    def write_summary(self):
        lap_times = [r['lap_time_s'] for r in self.lap_rows]
        collision_count = sum(r['collisions_this_lap'] for r in self.lap_rows)
        total_race_time = sum(lap_times) if lap_times else ''
        avg_lap_time = (sum(lap_times) / len(lap_times)) if lap_times else ''
        best_lap_time = min(lap_times) if lap_times else ''
        collision_penalty = collision_count * COLLISION_PENALTY_PER_HIT_S
        total_score_time = (total_race_time + collision_penalty) if lap_times else ''
        disqualified = collision_count > DISQUALIFY_AFTER_COLLISIONS

        summary = {fn: '' for fn in FIELDNAMES}
        summary.update({
            'run_id': self.run_id,
            'row_type': 'summary',
            **self.tunables,
            'race_lap_times_s': ';'.join(f'{t:.3f}' for t in lap_times),
            'avg_race_lap_time_s': avg_lap_time,
            'best_lap_time_s': best_lap_time,
            'total_race_time_s': total_race_time,
            'collision_count': collision_count,
            'collision_penalty_s': collision_penalty,
            'total_score_time_s': total_score_time,
            'disqualified': disqualified,
        })
        self._writer.writerow(summary)
        self._csv_file.flush()

        print('\n=== Run summary ===')
        print(f'Scored laps logged: {len(lap_times)} (expected 10)')
        print(f'Avg / best lap time: {avg_lap_time} / {best_lap_time}')
        print(f'Collisions (scored laps only): {collision_count} '
              f'(penalty: -{collision_penalty}s, disqualified: {disqualified})')
        print(f'Total score time: {total_score_time}')
        print(f'CSV written to: {self.csv_path}')

    def close(self):
        self._csv_file.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--csv', default=None,
                         help='Output CSV path (default: submission/tools/runs/run_<run_id>.csv)')
    args = parser.parse_args()

    run_id = datetime.datetime.now().strftime('%Y%m%d_%H%M%S')
    csv_path = args.csv or os.path.join(
        WS, 'src', 'race_stack', 'submission', 'tools', 'runs', f'run_{run_id}.csv')

    rclpy.init()
    node = BaselineLogger(csv_path, run_id)
    try:
        rclpy.spin(node)
    except KeyboardInterrupt:
        pass
    finally:
        node.write_summary()
        node.close()
        node.destroy_node()
        rclpy.shutdown()


if __name__ == '__main__':
    sys.exit(main())
