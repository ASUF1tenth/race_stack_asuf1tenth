####################################################
#
#   ASUF1tenth Competition Submission Container
#
#   Built FROM the official AutoDRIVE Devkit image
#   per competition rules §3.1 — we only add our own
#   ROS 2 packages on top, we never modify anything
#   that already exists inside the base image.
#
####################################################

FROM autodriveecosystem/autodrive_roboracer_api:2026-iros-practice

# Overlay workspace for the ASUF1tenth race stack, mirroring the team's
# own dev convention (.docker_utils/main_dock.sh mounts this repo at
# ~/ws/src/race_stack) but baked into the image instead of a dev volume.
ENV WS=/home/autodrive_devkit_ws
COPY . ${WS}/src/race_stack/

# linux_req.txt hardcodes ros-jazzy-* package names for the team's own
# Jazzy dev container (e.g. robot_localization, tf_transformations - used
# directly by nodes but not declared in any package.xml, so rosdep won't
# catch them). This base image is Humble, so substitute the distro name
# at build time instead of duplicating/rewriting the checked-in file.
# cartographer-ros alone drags in ~1GB of transitive deps (PCL, VTK,
# protobuf, even a JRE) - isolate it into its own layer instead of one
# ~1.1GB monster layer. On a constrained uplink, a single giant layer can
# take long enough to push that Docker Hub's short-lived auth token
# expires mid-upload; smaller layers reduce that risk and reduce what a
# failed retry has to redo.
RUN /bin/bash -c "sed \"s/ros-jazzy-/ros-\$ROS_DISTRO-/g\" ${WS}/src/race_stack/.install_utils/linux_req/linux_req.txt > /tmp/linux_req_resolved.txt && \
    grep cartographer /tmp/linux_req_resolved.txt > /tmp/linux_req_cartographer.txt && \
    grep -v cartographer /tmp/linux_req_resolved.txt > /tmp/linux_req_rest.txt && \
    apt-get update && xargs apt-get install -y --no-install-recommends < /tmp/linux_req_rest.txt && \
    apt-get clean && rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb"

RUN /bin/bash -c "apt-get update && xargs apt-get install -y --no-install-recommends < /tmp/linux_req_cartographer.txt && \
    apt-get clean && rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb /tmp/linux_req_resolved.txt /tmp/linux_req_cartographer.txt /tmp/linux_req_rest.txt"

# Note: apt lists are only cleaned up at the very end (see final RUN below) -
# rosdep install below still needs `apt-get install` to work.
RUN /bin/bash -c "source /opt/ros/\$ROS_DISTRO/setup.bash && \
    source /home/autodrive_devkit/install/setup.bash && \
    rosdep update && \
    apt-get update && \
    rosdep install --from-paths ${WS}/src --ignore-src -r -y && \
    sed -i 's/ --break-system-packages//' ${WS}/src/race_stack/.install_utils/gb_opt_setup.sh && \
    bash ${WS}/src/race_stack/.install_utils/gb_opt_setup.sh && \
    cd ${WS} && colcon build --symlink-install --packages-ignore f110_gym && \
    apt-get clean && rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb /tmp/linux_req_resolved.txt"

# python_req.txt is what .devcontainer/Dockerfile installs for local dev
# (scipy, numba, pandas, matplotlib, casadi, opencv-python-headless,
# gymnasium, transforms3d, ...) - controller_manager.py and
# state_machine.py both `import scipy` at runtime, but this wasn't being
# installed here, so those nodes crashed with ModuleNotFoundError even
# though the image built and launched fine. Mirrors .devcontainer's same
# kiwisolver-removal + separate-quadprog-install pattern, minus the
# unsupported --break-system-packages flag on this base image's pip.
RUN /bin/bash -c "apt-get remove -y python3-kiwisolver || true && \
    pip3 install --no-cache-dir -r ${WS}/src/race_stack/.install_utils/python_req.txt && \
    pip3 install --no-cache-dir quadprog~=0.1.11"

COPY submission/autodrive_devkit.sh /home/autodrive_devkit.sh
RUN chmod +x /home/autodrive_devkit.sh

WORKDIR /home/autodrive_devkit

# All launch logic lives in the entrypoint script below, never ~/.bashrc,
# so that `docker exec -it <container> bash` (used by organizers to record
# rosbags / inspect rqtgraph per §2.3) opens a plain shell without
# re-triggering the stack.
ENTRYPOINT ["/home/autodrive_devkit.sh"]
