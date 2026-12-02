# Server exit node

A Tailscale exit node in Docker, for a machine with a fixed public IP. It is the official [`tailscale/tailscale`](https://hub.docker.com/r/tailscale/tailscale) image with exit node defaults:

- kernel networking (`TS_USERSPACE=false`), which needs `/dev/net/tun` and `NET_ADMIN`,
- IP forwarding on, through the compose file's `sysctls`,
- state in a volume (`/var/lib/tailscale`), so the device and its node ID survive restarts,
- `--advertise-exit-node --advertise-tags=tag:notte-exit`,
- a health check on the image's local `/healthz` endpoint.

## Run

```sh
cp .env.example .env    # set TS_AUTHKEY
docker compose up -d --build
docker compose exec exit-node tailscale status
```

`TS_AUTHKEY` must be an auth key that carries `tag:notte-exit` (from the Terraform module, or **Settings > Keys** in the admin console). It is used only for the first login; after that the node runs from its saved state, so the key can expire without affecting it.

With the policy in [`policy/`](../policy/) applied, the device is approved as an exit node automatically. Get its node ID with `docker compose exec exit-node tailscale status --json` (`Self.ID`), or `terraform output exit_devices`, and pass it to Notte as `exit_node`.

Allow UDP port 41641 in the server's firewall so sessions connect directly instead of through Tailscale's relays.

## Settings

| Variable | Default | Description |
| --- | --- | --- |
| `TS_AUTHKEY` | (required) | Auth key with the exit tag. |
| `TS_HOSTNAME` | `notte-exit` | Device name in the tailnet. |
| `EXIT_TAG` | `tag:notte-exit` | Tag to advertise. Must match the auth key's tag. |

Every other [Tailscale container variable](https://tailscale.com/docs/features/containers/docker/docker-params) works too.

The image is pinned to a Tailscale release by digest. Update the `FROM` line in the [Dockerfile](Dockerfile) to take a newer release.
