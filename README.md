# Notte sessions through your Tailscale exit nodes

Run [Notte](https://notte.cc) browser sessions whose public traffic leaves from devices you control, using [Tailscale exit nodes](https://tailscale.com/kb/1103/exit-nodes). Sites then see the exit device's IP address instead of Notte's network.

This repository has what you need to set that up:

| Path | What it is |
| --- | --- |
| [`policy/notte.hujson`](policy/notte.hujson) | The Tailscale policy sections Notte needs, with comments. |
| [`terraform/`](terraform/) | A Terraform module that applies the policy and creates an auth key for exit devices and, optionally, the OAuth clients Notte uses. |
| [`exit-node/`](exit-node/) | A Docker image and compose file for a server exit node with a fixed public IP. |

Notte's side is documented in [Proxies: Tailscale](https://docs.notte.cc/features/sessions/proxies#tailscale-tsnet-proxies).

## How it works

Each Notte session that uses Tailscale joins your tailnet as an ephemeral device tagged `tag:notte`. It joins with a Tailscale OAuth client that you connect once in the Notte console. With `exit_node` set, the session sends its public traffic through that one device.

There are two common setups:

- **One exit node per end user.** Each of your users runs Tailscale on their own computer or phone and turns on "Run as exit node". When you start a session for a user, you name that user's device. Sites see the user's own connection.
- **A server exit node with a fixed IP.** One machine with a fixed public IP runs the image in `exit-node/`. Every session that names it leaves from that IP, which helps with sites that allowlist your IP.

You can run both in the same tailnet. Both kinds of exit device get the tag `tag:notte-exit`.

## Setup

### 1. Apply the policy

The policy:

- defines `tag:notte` (sessions) and `tag:notte-exit` (exit devices),
- approves `tag:notte-exit` devices as exit nodes automatically,
- lets `tag:notte` reach the public internet only through `tag:notte-exit` devices,
- gives `tag:notte-exit` no access to anything, so exit devices cannot reach each other, sessions or the rest of your tailnet,
- adds tests that make Tailscale reject the policy if another rule opens a path between sessions and exit devices, between exit devices, or between sessions. You can add the same tests for your members (see the comments in the policy, or `isolation_test_members` in Terraform).

Apply it one of two ways:

- **By hand.** Open the [Access controls](https://login.tailscale.com/admin/acls/file) page and merge each section of [`policy/notte.hujson`](policy/notte.hujson) into the section of the same name in your policy.
- **With Terraform.** See [`terraform/README.md`](terraform/README.md).

Tailscale's default policy lets every device reach every other device (`"src": ["*"], "dst": ["*"]`). The tests reject the merged policy until you replace that rule with narrower ones, because it would let exit devices, which may be your users' personal devices, reach each other. Rules that name `autogroup:member` as the source do not cover tagged devices, but they do let your members reach exit devices; narrow them if that matters to you.

### 2. Create the Notte session OAuth client

In the Tailscale admin console, under **Settings > Trust credentials**, create an OAuth client:

- scope: `auth_keys`, with write access,
- tags: `tag:notte` only.

Any other tag on this client makes Notte sessions fail to join. Then open **[Settings > Integrations](https://console.notte.cc/settings/integrations)** in the Notte console and add the client ID and secret. You can also pass them per session instead (see the Notte docs).

This is not the client Terraform uses. Keep them separate: the session client only needs to create `tag:notte` keys.

The Terraform module can create this client for you (`create_session_oauth_client`), so one API access token sets up the policy, the exit auth key and the client. See [`terraform/README.md`](terraform/README.md).

### 3. Enroll exit devices

**Server with a fixed IP.** On the server, with Docker installed:

```sh
cd exit-node
cp .env.example .env   # set TS_AUTHKEY to an auth key that carries tag:notte-exit
docker compose up -d --build
```

Get the auth key from Terraform (`terraform output -raw exit_auth_key`) or create one in **Settings > Keys** with the tag `tag:notte-exit`. The node keeps its identity in a Docker volume, so it stays the same device across restarts. Publish UDP port 41641 on the server's firewall for direct connections; without it Tailscale still works through its relays, more slowly. See [`exit-node/README.md`](exit-node/README.md).

**End-user devices.** Each user installs Tailscale and joins your tailnet, then:

1. The device gets `tag:notte-exit`. On a computer, the user can join with the CLI and an auth key that carries the tag: `tailscale up --auth-key=<key> --advertise-exit-node`. Phones can join with an auth key too, in the Tailscale app for iOS or Android. Otherwise an admin can tag a signed-in device in the **Machines** page (**Edit ACL tags**). Tagging a device detaches it from the user's identity, and key expiry is off by default for tagged devices.
2. The user turns on **Run as exit node** in the Tailscale app (on Linux: `sudo tailscale set --advertise-exit-node`, with IP forwarding on).

Tag the device before step 2. Tailscale approves an exit node automatically only when it first sees the advertisement; a device advertised before it had the tag needs approval in **Machines > Edit route settings > Use as exit node**.

### 4. Store each user's stable node ID

Every Tailscale device has a stable node ID, such as `nAbCd1EfGh11CNTRL`, that does not change when the device is renamed. Record it for each user when they enroll their device, and use it as `exit_node`. Hostnames can collide; a name that matches more than one device makes the session fail to start.

Find the ID:

- in `terraform output exit_devices`,
- in the Tailscale API, as `nodeId` in [`GET /api/v2/tailnet/-/devices`](https://tailscale.com/api#tag/devices/get/tailnet/{tailnet}/devices),
- on the device itself, as `Self.ID` in `tailscale status --json`.

`exit_node` also accepts the device's hostname, MagicDNS name or Tailscale IP.

### 5. Start a session for a user

Python, with the [Notte SDK](https://github.com/nottelabs/notte) (`pip install notte-sdk`, and `NOTTE_API_KEY` set):

```python
from notte_sdk import NotteClient
from notte_sdk.types import ProxySettings, TailnetProxy

client = NotteClient()

# The stable node ID you stored for this user's device
exit_node = "nAbCd1EfGh11CNTRL"

# No credentials: uses the Tailscale OAuth client connected to your workspace
proxies: list[ProxySettings] = [TailnetProxy(exit_node=exit_node)]
with client.Session(proxies=proxies) as session:
    session.execute(type="goto", url="https://api.ipify.org")
    print(session.scrape())  # the exit device's public IP
```

REST:

```sh
curl -X POST https://api.notte.cc/sessions/start \
  -H "Authorization: Bearer $NOTTE_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{"proxies": [{"type": "tailnet", "exit_node": "nAbCd1EfGh11CNTRL"}]}'
```

The answer's `session_id` names the session. Stop it with `DELETE https://api.notte.cc/sessions/{session_id}/stop`.

## Enroll end-user devices

This needs the enrollment OAuth client (`create_enrollment_oauth_client` in the Terraform module): scopes `auth_keys`, `devices:core:read` and `devices:posture_attributes`, tag `tag:notte-exit`. It can create auth keys only with `tag:notte-exit`, so a key it creates cannot enroll anything else. It reads the device list but cannot authorize, rename, retag, expire or delete devices.

The flow, once per end user:

1. **A key for this user.** Your backend asks for a one-time auth key for the user: single use, pre-approved, tagged `tag:notte-exit`, with a short expiry. Whoever holds the enrollment client creates it, Notte or your own backend.
2. **The device joins.** The user's device joins your tailnet with the key (CLI, or the iOS or Android app) and turns on **Run as exit node**. It is tagged from the start, so `autoApprovers` approves it as an exit node without an admin.
3. **The device is found.** The new `tag:notte-exit` device shows up in the tailnet's device list. Record its stable node ID for the user and pass it as `exit_node`. The enrollment client can also store the user's ID on the device as a custom posture attribute, so the device can be matched to the user later.

Check the Notte docs for which of these steps Notte runs for you. Each step is also a plain Tailscale API call with the enrollment client: [create a key](https://tailscale.com/api#tag/keys/post/tailnet/{tailnet}/keys), [list devices](https://tailscale.com/api#tag/devices/get/tailnet/{tailnet}/devices), [set a posture attribute](https://tailscale.com/api#tag/devices/post/device/{deviceId}/attributes/{attributeKey}).

## Exit node in your own app

[`exit-kit/`](exit-kit) has sample code for running the exit node inside your own iOS or Android app, so sessions browse from your users' own connections, plus app review guides. The iOS kit has been tested on a real iPhone on cellular, with Notte sessions browsing through it, in the app and always-on; the Android sample has not run on a real phone yet.

## Limits

- **Devices on your Tailscale plan.** Each running session is one ephemeral device in your tailnet, on top of your exit devices. After a session ends, its device stays in the tailnet as an offline ephemeral `tag:notte` device for a while before Tailscale removes it, and it can still count against device limits. Check that your plan's device limit covers your exit devices, the sessions you run at once, and recently ended ones.
- **Cost.** Tailscale bills tagged devices beyond the 50 included in a plan per device per month, so exit devices count. Ephemeral session devices draw on a pool of device minutes instead. See [Tailscale pricing](https://tailscale.com/pricing).
- **An offline exit fails the start.** If the device is offline, not found, or not usable as an exit node, the session start fails with an error that says which, and the session is not created. Notte does not fall back to its own network. Retry later or pick another device.
- **No failover during a session.** If the exit device goes offline while the session runs, the session loses its connection. It does not move to another exit.
- **End-user devices must stay online.** A phone or laptop exit only works while the device is awake, connected, and running Tailscale with "Run as exit node" on. Phones may stop Tailscale in the background or on low battery.
- **Any session can use any exit device.** The policy lets every `tag:notte` session use every `tag:notte-exit` device. Your application picks the right device for each user by passing that user's node ID.
- **One exit per session.** A session uses a single exit node for its whole life.

## Troubleshooting

**"Not found on the tailnet" for a device that is online.** A session sees only the devices the policy lets it use, so a device it may not use as an exit node looks the same as a missing one. Common cause: a teammate's own laptop running `notte tunnel up`, signed in as themselves and untagged. Sessions can use only `tag:notte-exit` devices; tag the device (see step 3) or start the session on another device. Also check that the name or node ID matches exactly one device.

**An exit device was not approved.** It advertised itself as an exit node before it had `tag:notte-exit`. Approve it in **Machines > Edit route settings > Use as exit node**.

## Development

CI runs these checks on every pull request. To run them locally, install the tools at the versions pinned in [`.github/workflows/ci.yml`](.github/workflows/ci.yml) (plus Go and Python for the policy check), then from the repository root:

```sh
terraform fmt -check -recursive terraform tests/tailnet
terraform -chdir=terraform init -backend=false && terraform -chdir=terraform validate
terraform -chdir=terraform/examples/basic init -backend=false && terraform -chdir=terraform/examples/basic validate
terraform -chdir=tests/tailnet init -backend=false && terraform -chdir=tests/tailnet validate
./scripts/check-policy.sh
tflint --init --config "$PWD/.tflint.hcl"
tflint --chdir terraform --recursive --config "$PWD/.tflint.hcl"
tflint --chdir tests/tailnet --config "$PWD/.tflint.hcl"
git ls-files -z '*.sh' | xargs -0 shellcheck
actionlint
zizmor .
lychee --offline --include-fragments './**/README.md'
```

## License

[MIT](LICENSE)
