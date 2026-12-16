# ROS 2 ForzaETH Race Stack at Center for Project Based Learning

<a href="https://arxiv.org/abs/2403.11784">
    <img src="https://img.shields.io/badge/arXiv.org-2403.11784-b31b1b" alt="arXiv e-print Badge">
</a>

ForzaETH Race Stack by the [D-ITET Center for Project Based Learning (PBL)](https://pbl.ee.ethz.ch/) at ETH Zurich. 

Accompanying this repository, a paper titled *ForzaETH Race Stack - Scaled Autonomous Head-to-Head Racing on Fully Commercial off-the-Shelf Hardware* is available on [Journal of Field Robotics](https://onlinelibrary.wiley.com/doi/pdf/10.1002/rob.22429), detailing the system's architecture, algorithms, and performance benchmarks.

**Note:** The results in the paper have been evaluated in the ROS1 version of the stack. As this is the ROS 2 version of the ForzaETH Race Stack, results may differ, as well as certain functionalities might be **missing** such as (might be added in the future):
- Baysian Optimization
- CPU Usage Measurements
- Car2Car Syncing
- ~~SynPF integration~~ (added in this fork, see [below](#asu-f1tenth-changes-in-this-fork))
- Scan Alignment
- System Identification

**Note:** In general the ROS 2 stack is significantly less tested and explored than the ROS 1 version!

## ASU F1TENTH changes in this fork

This fork adapts the stack to the [AutoDRIVE](https://autodrive-ecosystem.github.io) RoboRacer simulator for the IROS 2026 race (practice and compete tracks). The main changes are in state estimation; the full guide is in the [State Estimation README](./state_estimation/README.md).

| Change | What it does | More |
|---|---|---|
| **SynPF localization** | Particle filter ported from ForzaETH's ROS 1 stack, with relocalization over the whole track after simulator resets. Select it with `loc_algorithm:=synpf`; Cartographer stays the default. | [`synpf`](./state_estimation/synpf/README.md) |
| **Accurate maps** | Cartographer mapping config for the simulator (2.7–4.4 cm median wall error, was 10–11 cm on average), scripts to save and score maps, and race maps with racelines. | [mapping tools](./state_estimation/tools/README.md) |
| **Odometry and EKF** | Wheel odometry rebuilt from raw encoder travel; a separate simulator EKF config (`ekf_autodrive.yaml`). The car's `ekf.yaml` is unchanged. | [work summary](./state_estimation/docs/WORK_SUMMARY.md) |
| **Localization watchdog** | `carstate_node` stops the car through `/safety_stop` when the pose is missing or older than 0.5 s. Also active on the real car. | [State Estimation README](./state_estimation/README.md) |
| **Launcher and demo** | `race.sh` starts the stack and the Windows simulator and connects them; `demo.sh` maps the track live, then races on that map. | [`tools/race`](./state_estimation/tools/race) |

Changes outside state estimation, which can be rolled back separately:
- Simulator steering scale `max_steer_rad` 0.4189 → 0.5236 (`f110_autodrive/launch/autodrive_launch.xml`)
- Simulator-only controller settings in `stack_master/config/AUTODRIVE/`, with a shorter Pure Pursuit lookahead
- Laps shorter than 5 s are ignored (`lap_analyser`)

The `state_estimation` package now lives in `state_estimation/state_estimation/`; its package and launch file names are the same.

**Status:** in the simulator the car races both tracks on SynPF without collisions up to speed cap 0.5 (the team limit is 0.2), with a median position error of 3–6 cm. **Nothing has been tested on the real car yet**: follow the [real-car test plan](./state_estimation/docs/REAL_CAR_PLAN.md) first.

## Installation

We provide an installation guide [here](./.docker_utils/README.md). 

Or check out our [video playlist on Youtube](https://www.youtube.com/playlist?list=PLMzSGo5LtaW9cgdwHB_FnX3qlAYx7P6JI):  
<a href="https://www.youtube.com/watch?v=A9Clg1n6rII">
  <img src="./base_system/misc/install_thumbnail.png" alt="Install" style="width: 33%;"/>
</a>
<a href="https://www.youtube.com/watch?v=6PtFzrRz1GU">
  <img src="./base_system/misc/simulator_thumbnail.png" alt="Simulation" style="width: 33%;"/>
</a>
<a href="https://www.youtube.com/watch?v=ACQdLD27v-k">
  <img src="./base_system/misc/hardware_thumbnail.png" alt="Car" style="width: 33%;"/>
</a>

**Note:** Click on the thumbnails to watch the videos.

For the AutoDRIVE simulator on Windows with WSL, follow [this setup guide](./state_estimation/docs/SETUP.md) instead.

## Getting started

After installation, the car (or the simulation environment) is ready to be tested. For examples on how to run the different modules on the car, refer to the [`stack_master` README](./supervisor/stack_master/README.md).

### AutoDRIVE simulator

After the [setup](./state_estimation/docs/SETUP.md), one command starts the base system, the simulator and the time trials. `Ctrl+C` stops the stack.

```bash
~/ws/src/race_stack/state_estimation/tools/race/race.sh --compete   # SynPF on the compete track; without --compete: practice track
~/ws/src/race_stack/state_estimation/tools/race/race.sh --help      # other maps, localizers and controllers
```

To start the parts by hand, see [Run it](./state_estimation/README.md#run-it).

## Contributing

In case you find our package helpful and want to contribute, please either raise an issue or directly make a pull request. To create pull request please follow the guidelines in [CONTRIBUTING](./CONTRIBUTING.md).

## Acknowledgement
This project would not be possible without the use of multiple great open-sourced code bases as listed below:

- [f1tenth_system](https://github.com/f1tenth/f1tenth_system)
- [F1TENTH Racecar Simulator](https://github.com/f1tenth/f1tenth_simulator)
- [Veddar VESC Interface](https://github.com/f1tenth/vesc)
- [Cartographer](https://github.com/cartographer-project/cartographer)
- [Cartographer ROS Integration](https://github.com/cartographer-project/cartographer_ros)
- [global_racetrajectory_optimization](https://github.com/TUMFTM/global_racetrajectory_optimization)
- [RangeLibc](https://github.com/kctess5/range_libc)
- [BayesOpt4ROS](https://github.com/IntelligentControlSystems/bayesopt4ros)
- [cpu_monitor](https://github.com/alspitz/cpu_monitor)
- [SynPF](https://github.com/ForzaETH/particle_filter)
- [robot_localization](https://github.com/cra-ros-pkg/robot_localization)
- [AutoDRIVE RoboRacer Sim Racing](https://github.com/ASUF1tenth/AutoDRIVE-RoboRacer-Sim-Racing)

### Problems
If you are having problem with the SIM (no car/scans showing for example), try the setup once again:
```bash
source ~/ws/src/race_stack/.install_utils/f110_sim_setup.sh
```

If your joystick is not working, try the following while the controller is connected:
```bash
sudo chmod 666 /dev/input/js0
sudo chmod 666 /dev/input/event*
```

## Citing ForzaETH Race Stack

If you found our race stack helpful in your research, we would appreciate if you cite it as follows:
```
@article{baumann2024forzaeth,
  title={ForzaETH Race Stack—Scaled Autonomous Head-to-Head Racing on Fully Commercial Off-the-Shelf Hardware},
  author={Baumann, Nicolas and Ghignone, Edoardo and K{\"u}hne, Jonas and Bastuck, Niklas and Becker, Jonathan and Imholz, Nadine and Kr{\"a}nzlin, Tobias and Lim, Tian Yi and L{\"o}tscher, Michael and Schwarzenbach, Luca and others},
  journal={Journal of Field Robotics},
  year={2024},
  publisher={Wiley Online Library}
}
```
