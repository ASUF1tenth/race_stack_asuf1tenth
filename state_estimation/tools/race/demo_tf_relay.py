#!/usr/bin/env python3
"""Copies the adapter's odom->base_link from /tf to /carto/tf, so the SLAM window of demo.sh can show the car in
Cartographer's own map while SynPF keeps owning map->odom on /tf."""
import rclpy
from rclpy.executors import ExternalShutdownException
from rclpy.node import Node
from tf2_msgs.msg import TFMessage


class Relay(Node):
    def __init__(self):
        super().__init__('demo_tf_relay')
        self.pub = self.create_publisher(TFMessage, '/carto/tf', 50)
        self.create_subscription(TFMessage, '/tf', self.cb, 50)

    def cb(self, msg):
        t = [x for x in msg.transforms if x.header.frame_id == 'odom' and x.child_frame_id == 'base_link']
        if t:
            self.pub.publish(TFMessage(transforms=t))


rclpy.init()
try:
    rclpy.spin(Relay())
except (KeyboardInterrupt, ExternalShutdownException):
    pass
