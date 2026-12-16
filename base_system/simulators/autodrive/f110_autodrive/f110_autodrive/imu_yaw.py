"""Heading changes from the AutoDRIVE IMU that do not depend on message time stamps."""
import math


class ImuYaw:
    """The simulator's gyro is in rad per *simulated* second, but the bridge stamps wall time and the simulator
    runs at 0.5-1.0x real time, so gyro x dt overcounts the turn (up to 2x). The IMU orientation is integrated
    inside the simulator: its change between two messages is right at any simulator speed.

    Only changes are used, never the absolute heading. A change the gyro does not support is a simulator reset
    (the car is put back on the track) and is rejected, so the odometry stays continuous like the encoders."""

    def __init__(self, max_step=0.1, margin=0.03):
        self.max_step = max_step      # s; extra simulated time one message may cover (bridge delivers in bursts)
        self.margin = margin          # rad
        self.last = None              # (stamp, yaw, gyro z)

    def update(self, stamp, yaw, rate):
        """Returns (heading change since the previous message, accepted). stamp in s, yaw in rad, rate in rad/s."""
        last, self.last = self.last, (stamp, yaw, rate)
        if last is None:
            return 0.0, True
        d = math.atan2(math.sin(yaw - last[1]), math.cos(yaw - last[1]))
        mean_rate = 0.5 * (rate + last[2])
        limit = abs(mean_rate) * (max(stamp - last[0], 0.0) + self.max_step) + self.margin
        along = d if mean_rate >= 0.0 else -d          # turning against the gyro is a reset as well
        return (d, True) if -self.margin <= along <= limit else (0.0, False)
