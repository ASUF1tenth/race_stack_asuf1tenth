#!/usr/bin/env python3
"""Holds the car still through /safety_stop (top-priority mux input) until killed. demo.sh runs it while it stops the
stack: the simulator keeps the last throttle it received, so without it the car drives into a wall."""
import rclpy
from ackermann_msgs.msg import AckermannDriveStamped

rclpy.init()
n = rclpy.create_node('demo_brake')
pub = n.create_publisher(AckermannDriveStamped, '/safety_stop', 5)


def stop():
    m = AckermannDriveStamped()
    m.header.stamp = n.get_clock().now().to_msg()
    pub.publish(m)


n.create_timer(0.02, stop)
try:
    rclpy.spin(n)
except BaseException:
    pass
