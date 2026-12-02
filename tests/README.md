# Tests

Two suites, both run by [`.github/workflows/tests.yml`](../.github/workflows/tests.yml) on pull requests and pushes to `main`. Neither one contacts a real tailnet or the Tailscale API, and neither needs credentials.

| Command | Needs | Time |
| --- | --- | --- |
| `tests/terraform/run.sh` | terraform >= 1.7, python3 | under a minute |
| `tests/integration/run.sh` | docker with compose v2, `/dev/net/tun` and `NET_ADMIN`; jq, python3 | 1 to 3 minutes |

## Terraform module

[`tests/terraform/run.sh`](terraform/run.sh) installs the provider, then runs two sets of `terraform test` files with no Tailscale credentials in the environment and every proxy variable pointing at a closed local port, so any HTTP request other than to `127.0.0.1` fails.

**[`terraform/tests/*.tftest.hcl`](../terraform/tests/)** use `mock_provider "tailscale"`: the provider is never configured and makes no request.

| File | Proves |
| --- | --- |
| `policy.tftest.hcl` | The rendered Notte policy with the default tags and with custom tags and owners. Merging into a base policy keeps its groups, ACLs, SSH rules, grants, tests, tag owners and `autoApprovers.routes`; appends the Notte grant and tests after the existing ones; adds the exit tag to an existing `autoApprovers.exitNode` once, without duplicating it. `manage_policy = true` writes exactly `policy_json` with `tailscale_acl`; `manage_policy = false` creates no `tailscale_acl`. `overwrite_existing_policy` reaches the resource. Each `isolation_test_members` entry adds its three deny tests after the Notte ones. |
| `auth_key.tftest.hcl` | The exit auth key carries only the exit tag, is reusable, not ephemeral, preauthorized, and expires after 90 days by default; the variables change tag, reusability and expiry; `create_exit_auth_key = false` creates no key and the key outputs are null. |
| `validation.tftest.hcl` | Plans fail on tags without the `tag:` prefix and on a `base_policy` that is HuJSON, not JSON, or JSON that is not an object. |
| `devices.tftest.hcl` | `list_exit_devices = false` reads no devices; an empty tailnet gives an empty `exit_devices`. |
| `oauth_clients.tftest.hcl` | No OAuth client by default, and their outputs are null. The session client has only the `auth_keys` scope and only the session tag; the enrollment client has `auth_keys`, `devices:core` and `devices:posture_attributes` and only the exit tag; both follow custom tags. |

**[`terraform/tests/api/devices.tftest.hcl`](../terraform/tests/api/devices.tftest.hcl)** tests the tag filter of `exit_devices`. Terraform mocks only fill computed attributes, and the provider returns devices in a nested block, so a mocked data source always has no devices. This file instead runs the real provider against [`fake_api.py`](terraform/fake_api.py), a local server that answers the device list request with [`devices.json`](terraform/devices.json): two exit devices (one with several tags), a session, a device with `"tags": []`, one without a `tags` field, and one whose tag only starts like the exit tag. `run.sh` then checks that the fake API received only the device list request.

What these tests do not prove:

- That Tailscale accepts the written policy, or that the provider's requests work against the real API. The fake API mimics one read-only endpoint.
- The module's handling of null tags. The provider turns missing tags into an empty set before the module sees them, so null never reaches it.
- That `policy/notte.hujson` matches the module; [`scripts/check-policy.sh`](../scripts/check-policy.sh) checks that in CI.

## Exit node end to end, with headscale

[`tests/integration/run.sh`](integration/run.sh) builds the image from [`exit-node/`](../exit-node/) and starts, in Docker ([`compose.yaml`](integration/compose.yaml)):

- **headscale** (the open-source Tailscale control server), with its embedded DERP server and the Notte policy,
- **exit-node**: the image from `exit-node/`, joining with a reusable preauth key that carries `tag:notte-exit`, advertising an exit node. It runs without `--advertise-tags`: headscale rejects any advertised tag from a device that joins with a preauth key, and takes the tag from the key instead,
- **exit-node-2**: a second exit device from the same image and key,
- **client**: the official Tailscale image, joining with an ephemeral `tag:notte` key, playing the Notte session,
- **echo**: a web server that answers with the request's source address,
- **router**: a plain IP router, without NAT, between the exit node and the echo server.

Three internal Docker networks, none with a route to the real internet:

- `tailnet` holds headscale and the Tailscale devices.
- `uplink` (part of `198.51.100.0/24`) holds exit-node and router.
- `internet` (part of `203.0.113.0/24`) holds router and echo.

Both stand-in ranges are documentation address space. headscale, like Tailscale, leaves private ranges out of `autogroup:internet`, so a private Docker subnet would not stand in for the internet. The echo server is one hop away because a Tailscale exit node does not forward to networks it is directly attached to. Once exit-node has joined, `run.sh` gives it a route to the `internet` subnet only, not a default route.

All Tailscale containers run with `TS_DEBUG_FIREWALL_MODE=nftables`. By default Tailscale picks legacy iptables, which fails on hosts that do not load the legacy kernel modules (GitHub's Ubuntu runners among them), and then installs no forwarding or NAT rules.

The checks, in order:

1. headscale loads the policy and the devices get their tags from the auth keys.
2. Both exit devices are approved as exit nodes without an admin (`autoApprovers.exitNode`).
3. `headscale policy check` runs the policy's `tests` block against the live devices and it passes. The same policy plus a `"src": ["*"], "dst": ["*:*"]` rule is rejected by those tests.
4. Without an exit node, the client cannot reach the echo server.
5. The client selects exit-node by its **stable node ID** (`Self.ID` from `tailscale status --json`), by setting the `ExitNodeID` preference through the local API, which is the preference Notte sets. The CLI's `--exit-node` only takes an IP or a name.
6. The client's request reaches the echo server, which sees the exit node's own address on `uplink`.
7. With listeners on port 8080 inside exit-node and client, and `tailscale ping` showing client and exit-node are connected: the client cannot connect to the exit node's tailnet address, exit-node-2 cannot connect to exit-node, and exit-node cannot connect to the client.

On exit, including failure or Ctrl-C, `run.sh` prints the logs if a check failed, removes the compose project's containers, networks and volumes and the built image, and fails if any of them are left. Each run uses its own compose project name, so it does not touch other containers.

### The policy headscale runs

headscale v0.29 accepts `policy/notte.hujson` except for one value: it has no `autogroup:admin`, so `tagOwners` cannot name it. [`make_policy.py`](integration/make_policy.py) copies the real file and replaces the two `["autogroup:admin"]` owners with a test user, `["admin@"]`. Nothing else changes: the grant with `via` and `autogroup:internet`, `autoApprovers.exitNode` and the `tests` block are the real ones. The script fails if the file no longer has exactly those two owners.

### What this does not prove

headscale is not Tailscale's control plane. It reimplements the policy language, and this test shows only how headscale reads the policy. It does not prove:

- How Tailscale evaluates grants with `via`, `autogroup:internet` and `autoApprovers.exitNode`, or that Tailscale's own policy tests reject the same broad rule.
- That `autogroup:admin` works as the tag owner in a real tailnet (headscale runs with a test user instead).
- Anything about Notte itself: the session OAuth client, how a session joins and selects `exit_node`, or the errors it returns when the exit is offline. The client here is a plain Tailscale container.
- The Terraform module against a real tailnet (keys, `tailscale_acl`, the device list).
- Tailscale's stable node ID format. headscale's IDs are plain numbers, not the `n...CNTRL` form.
- That a device joining with `--advertise-tags=tag:notte-exit` and a key carrying the same tag is accepted, as the image does by default. Tailscale accepts that; headscale rejects it, so the test leaves the flag out.
- `exit-node/compose.yaml` itself. The test builds the image from `exit-node/` but runs it with its own compose file and environment, pointed at headscale; the published UDP port and the image's health check are not exercised.
- IPv6, NAT traversal and relays. The devices sit on one Docker network.
- The image's default firewall mode. The test sets nftables, so it does not show whether the image's default works on a given host.

Those parts were checked separately against a real tailnet.
