# Server exit node

A Tailscale exit node in Docker, for a machine with a fixed public IP. It is the official [`tailscale/tailscale`](https://hub.docker.com/r/tailscale/tailscale) image with exit node defaults:

- kernel networking (`TS_USERSPACE=false`), which needs `/dev/net/tun` and `NET_ADMIN`,
- IPv4 and IPv6 forwarding on, through the compose file's `sysctls`,
- state in a volume (`/var/lib/tailscale`), so the device and its node ID survive restarts,
- `--advertise-exit-node --advertise-tags=tag:notte-exit`,
- a health check on the image's local `/healthz` endpoint, bound to `127.0.0.1`.

## Run

Build the image on the server:

```sh
cp .env.example .env    # set TS_AUTHKEY
docker compose up -d --build
docker compose exec exit-node tailscale status
```

Or run the published image, without building. Set `EXIT_NODE_IMAGE` in `.env`, then:

```sh
docker compose up -d --pull always --no-build
```

The image is `ghcr.io/nottelabs/notte-tailscale-exit-node`, for `linux/amd64` and `linux/arm64`. Each release `vX.Y.Z` of this repository publishes the tags `X.Y.Z`, `X.Y`, `X` (from 1.0.0 on) and `latest`. Pin `X.Y.Z` to control upgrades. Each image carries a build provenance attestation and an SBOM:

```sh
docker buildx imagetools inspect ghcr.io/nottelabs/notte-tailscale-exit-node:X.Y.Z --format '{{json .Provenance}}'
docker buildx imagetools inspect ghcr.io/nottelabs/notte-tailscale-exit-node:X.Y.Z --format '{{json .SBOM}}'
```

Without compose, the equivalent is:

```sh
docker run -d --name notte-exit-node --restart unless-stopped \
  --device /dev/net/tun:/dev/net/tun --cap-add NET_ADMIN \
  --security-opt no-new-privileges:true \
  --sysctl net.ipv4.ip_forward=1 --sysctl net.ipv6.conf.all.forwarding=1 \
  -p 41641:41641/udp -v tailscale-state:/var/lib/tailscale \
  -e TS_AUTHKEY=tskey-auth-... -e TS_HOSTNAME=notte-exit \
  ghcr.io/nottelabs/notte-tailscale-exit-node:X.Y.Z
```

With the policy in [`policy/`](../policy/) applied, the device is approved as an exit node automatically. Get its node ID with `docker compose exec exit-node tailscale status --json` (`Self.ID`), or `terraform output exit_devices`, and pass it to Notte as `exit_node`.

Allow UDP port 41641 in the server's firewall so sessions connect directly instead of through Tailscale's relays.

## The auth key and restarts

`TS_AUTHKEY` must be an auth key that carries `tag:notte-exit` (from the Terraform module, or **Settings > Keys** in the admin console). The image logs in only when the state volume is empty (`TS_AUTH_ONCE=true`):

- **First start.** The key is required. Without one, the container prints a login URL, waits 60 seconds, exits and restarts.
- **Later starts.** The node runs from its saved state and the key is not used, so it can expire. You can remove `TS_AUTHKEY` from `.env` once the node has joined, which keeps a reusable key off the server.
- **Lost state.** If the volume is removed, the next start is a first start: it needs a valid key and creates a new device with a new node ID.

The key can also come from a file, for example a Docker secret: `TS_AUTHKEY=file:/run/secrets/ts_authkey`.

`TS_EXTRA_ARGS` (and so `EXIT_TAG`) is read at the first login only. To change the advertised settings of a running node, use `docker compose exec exit-node tailscale set ...`, or remove the volume and start again with a new key.

## Health and shutdown

The health check calls `http://127.0.0.1:9002/healthz` inside the container. It returns 200 once the node has a tailnet address and 503 before, so `docker compose ps` shows the node as healthy only after it has joined. The endpoint is not reachable from the host or the tailnet.

`docker compose down` or `docker stop` sends SIGTERM. The container stops tailscaled and exits with code 0, well within Docker's 10 second grace period. The node keeps its identity; it shows as offline in the tailnet until it starts again.

## Host networking

By default the container sits behind Docker's bridge network and NAT. For more throughput, or IPv6 egress, run it on the host's network stack instead:

```sh
docker compose -f compose.yaml -f compose.host.yaml up -d --build
```

[`compose.host.yaml`](compose.host.yaml) needs Docker Compose 2.24 or later. Docker does not allow per-container sysctls with host networking, so turn on forwarding on the host:

```sh
printf 'net.ipv4.ip_forward = 1\nnet.ipv6.conf.all.forwarding = 1\n' | sudo tee /etc/sysctl.d/99-tailscale.conf
sudo sysctl -p /etc/sysctl.d/99-tailscale.conf
```

In this mode tailscaled creates its `tailscale0` interface and firewall rules on the host, and listens on UDP 41641 there. Do not run another Tailscale client on the same host. On hosts that use nftables only, add `TS_DEBUG_FIREWALL_MODE=auto` to the service's `environment`. Tailscale's [performance guide](https://tailscale.com/kb/1320/performance-best-practices#linux-optimizations-for-subnet-routers-and-exit-nodes) describes further tuning of the host's network interface.

On the default bridge network, sessions can use IPv4 only, unless you enable IPv6 on the Docker network. Clients fall back to IPv4.

## Settings

| Variable | Default | Description |
| --- | --- | --- |
| `TS_AUTHKEY` | (empty) | Auth key with the exit tag. Required for the first start only. |
| `TS_HOSTNAME` | `notte-exit` | Device name in the tailnet. |
| `EXIT_TAG` | `tag:notte-exit` | Tag to advertise. Must match the auth key's tag. |
| `EXIT_NODE_IMAGE` | `notte-tailscale-exit-node:local` | Image compose runs or builds. Set it to the published image to skip the build. |

Every other [Tailscale container variable](https://tailscale.com/docs/features/containers/docker/docker-params) works too: pass it with `-e` to `docker run`, or add it under `environment:` in [`compose.yaml`](compose.yaml).

## Updating Tailscale

The [Dockerfile](Dockerfile) pins the Tailscale release by tag and digest. To take a newer release, update both on the `FROM` line. Get the digest of the multi-platform index with:

```sh
docker buildx imagetools inspect tailscale/tailscale:v1.NN.N --format '{{.Manifest.Digest}}'
```

Pull requests build the image for both platforms and run [`smoke-test.sh`](smoke-test.sh), which starts the container without joining any tailnet and checks that tailscaled starts, the health endpoint answers, forwarding is on, and the container stops cleanly. Run it locally with:

```sh
docker build -t notte-tailscale-exit-node:local .
./smoke-test.sh notte-tailscale-exit-node:local
```

A new `v*` tag on this repository then publishes the image.
