# Docker Push Troubleshooting (2026-09-13/14)

**Status: RESOLVED.** The push succeeded on 2026-09-14 after serializing
uploads (see [Resolution](#resolution) at the bottom). The image is live:
`belal0066/asuf1tenth_roboracer_api:2026-iros-practice`,
digest `sha256:1c66d9cf48d50d5b00f8e4d251c64814e64662bc24fc4988c5f777f6287015ed`.

## Symptom

`docker push belal0066/asuf1tenth_roboracer_api:2026-iros-practice` fails
repeatedly, always with:

```
dial tcp: lookup auth.docker.io: no such host
```

Small/already-uploaded layers show `Layer already exists`, but large
layers fail either mid-transfer or when the client tries to refresh its
Docker Hub auth token. The household WiFi also becomes unusable for
other devices while the push is running.

## Root cause

**Home uplink bandwidth saturation (bufferbloat), not a DNS
misconfiguration.**

1. This image is large (~4.3GB) with two genuinely big layers:
   - `46b1220171a2` (~1.16GB) and `b47b3f95a5eb` (~516MB) — these are
     **part of the official base image**
     (`autodriveecosystem/autodrive_roboracer_api:2026-iros-practice`),
     not anything built by this repo's Dockerfile. Docker Hub can
     normally copy base-image layers server-side ("cross-repo mount")
     with no upload at all, and this worked for most other inherited
     layers — but for these two the mount kept failing and Docker fell
     back to fully re-uploading them from local disk.
   - `linux_req.txt`'s `ros-*-cartographer-ros` package alone pulls in
     ~975MB of transitive deps (PCL, VTK, protobuf, even a JRE) in the
     packages this repo's `submission/Dockerfile` installs on top of the
     base image.
2. Docker Hub issues a short-lived bearer token per push session. On a
   slow/constrained home uplink, uploading a 500MB-1GB+ layer can take
   long enough that the token expires mid-upload.
3. When that happens, Docker silently tries to re-authenticate, which
   means a fresh DNS lookup to `auth.docker.io`.
4. Because the upload itself is saturating the uplink (confirmed:
   starting the push blocked the rest of the house's WiFi), that DNS
   query — and effectively all other traffic — gets queued behind
   gigabytes of TCP upload data and times out. This surfaces as
   `lookup auth.docker.io: no such host`, which looks like a DNS
   problem but is actually congestion.

### Secondary issue found along the way (real, but not the main cause)

This machine has **no functioning IPv6 default route**
(`ip -6 route show default` returns nothing), yet `auth.docker.io`
resolves to IPv6-only addresses via some lookup paths, and glibc's
default address-selection order still prefers IPv6 over IPv4 even when
there is no route. This can independently cause `no such host` errors.
Fixed with the standard one-line workaround:

```
echo "precedence ::ffff:0:0/96  100" | sudo tee -a /etc/gai.conf
sudo systemctl restart docker
```

This is a legitimate fix and worth keeping, but it did **not** fully
resolve the problem on its own — the failures continued afterward,
which is what led to correctly diagnosing bandwidth saturation as the
primary cause (confirmed directly by the user: "the whole wifi in our
house is blocked" when the push starts).

## What was tried

| Attempt | Result |
|---|---|
| Fix duplicate `vesc` package (`sensors/` vs `base_system/drivers/vesc`) breaking `rosdep`/`colcon` | Fixed a real, separate build bug (excluded `sensors/` via `.dockerignore`) — necessary, but unrelated to the push failure |
| Fix `rm -rf /var/lib/apt/lists/*` deleted before a later `rosdep`/`apt-get install` step needed it | Fixed a real, separate build bug — necessary, but unrelated to the push failure |
| Fix `--break-system-packages` pip flag unsupported on this (Jammy/Humble) base image | Fixed a real, separate build bug — necessary, but unrelated to the push failure |
| `apt-get clean && rm -rf /var/cache/apt/archives/*.deb` in the same layer as `apt-get install` | Shrank the big apt layer only ~50MB — most of its size is genuinely installed package content, not cache |
| Split `linux_req.txt` install into 2 layers by line count | Uneven split (1.04GB / 68.6MB) — cartographer's dependency tree landed entirely in one half |
| Isolate `cartographer`/`cartographer-ros` into its own layer | Better: "everything else" dropped to 135MB, but cartographer alone is still 975MB (PCL/VTK/protobuf/JRE closure can't be split further without fragile package-level surgery) |
| `precedence ::ffff:0:0/96 100` in `/etc/gai.conf` + `docker restart` | Real fix for a real secondary IPv6-routing bug, but push still failed afterward — confirms bandwidth saturation is the primary cause, not IPv6 |
| Multiple plain retries | Each retry makes some progress (`Layer already exists` grows), but the largest 1-2 layers keep failing at the same point every time |

**Net effect of all the Dockerfile-level layer-splitting work: total
bytes to push is roughly unchanged (~1.28GB across the split layers vs.
~1.25GB before). The real, structural bottleneck (the two ~1.16GB/516MB
base-image layers whose cross-repo mount keeps failing) is outside this
repo's control.**

## Remaining options (not yet exhausted at time of writing)

1. **Rate-limit the push locally** so it can't saturate the household
   uplink and starve DNS/other traffic:
   ```
   sudo tc qdisc add dev wlp2s0 root tbf rate 3mbit burst 32kbit latency 400ms
   docker push belal0066/asuf1tenth_roboracer_api:2026-iros-practice
   # afterward:
   sudo tc qdisc del dev wlp2s0 root
   ```
   Slower, but should stop the congestion-induced DNS failures. Tune
   `3mbit` to ~50-60% of actual measured upload speed.

2. **Push from a different network** (mobile hotspot, campus/library
   WiFi, etc.) — the image is already built locally; this only requires
   a better uplink for the `docker push` step itself.

3. **Push from a cloud machine** — `docker save` the image to a
   tarball, transfer/upload it to a cloud VM or Codespace with fast
   symmetric bandwidth, `docker load` and push from there. More setup
   but fully sidesteps the home network.

## Current state of `submission/Dockerfile`

- Built `FROM autodriveecosystem/autodrive_roboracer_api:2026-iros-practice`
  (per competition rules §3.1).
- `sensors/` excluded via `.dockerignore` (duplicate of
  `base_system/drivers/vesc`).
- `linux_req.txt` installed with `ros-jazzy-` substituted to
  `ros-$ROS_DISTRO-` at build time (base image is Humble; this repo's
  own dev environment is Jazzy) — split into a `cartographer`-only layer
  and an "everything else" layer.
- `rosdep install` + `gb_opt_setup.sh` (with `--break-system-packages`
  stripped) + `colcon build --symlink-install --packages-ignore f110_gym`.
- `ENTRYPOINT ["/home/autodrive_devkit.sh"]`, which launches
  `base_system_launch.xml` + `time_trials_launch.xml` concurrently and
  blocks on `wait -n`, so the stack auto-launches on `docker run` and a
  separate `docker exec -it <container> bash` does not re-trigger it.

The image **builds successfully** end-to-end (colcon: 34 packages, no
errors).

## Resolution

The fix that actually worked: **serialize layer uploads instead of
pushing several large layers in parallel.**

Docker's default `max-concurrent-uploads` is 5, so during a push it was
uploading the ~1.16GB and ~516MB layers **simultaneously** — roughly
doubling peak bandwidth demand at the exact moment the household uplink
was already saturated, making the DNS-starvation failure (see
[Root cause](#root-cause) above) far more likely to hit. Forcing uploads
to happen one at a time removes that self-inflicted spike:

```
sudo python3 -c "
import json
p = '/etc/docker/daemon.json'
d = json.load(open(p))
d['max-concurrent-uploads'] = 1
json.dump(d, open(p, 'w'), indent=4)
"
sudo systemctl restart docker
```

With that in place, `docker push belal0066/asuf1tenth_roboracer_api:2026-iros-practice`
succeeded on the very first retry — no `tc` throttling, different
network, or cloud machine needed. The already-cached layers from prior
attempts (`Layer already exists`) meant the retry only had to push what
was genuinely still missing.

Verified live on the registry afterward (not just locally) with:

```
docker manifest inspect belal0066/asuf1tenth_roboracer_api:2026-iros-practice
```

which returned the manifest directly from Docker Hub, confirming the
push actually landed.

### Why this specific fix, and not the others

- The `/etc/gai.conf` IPv6-precedence fix (see
  [Secondary issue](#secondary-issue-found-along-the-way-real-but-not-the-main-cause)
  above) was real and worth keeping, but pushes still failed after
  applying it — it wasn't sufficient on its own because the actual
  bottleneck was concurrent large-layer bandwidth contention, not
  address selection.
- The Dockerfile-level layer-splitting work (cartographer isolation,
  apt cache cleanup) reduced the *maximum single layer size* a little,
  but did not reduce *total concurrent upload demand*, which is what
  `max-concurrent-uploads: 1` directly targets. That work is still
  worth keeping (smaller individual layers rebuild/transfer faster in
  general), but it wasn't the decisive fix here.
- The `tc` bandwidth cap and alternate-network options documented above
  were never needed once concurrency was capped — kept in this doc for
  future reference in case a future, even-larger image hits the same
  wall again despite serialized uploads.
