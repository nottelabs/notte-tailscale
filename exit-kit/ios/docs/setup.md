# Setting up NotteExitKit for iOS

From an empty Mac to a Notte session browsing through an iPhone. Paths are
relative to `exit-kit/ios` unless they start with `exit-kit/` or the
repository root.

## Requirements

| What | Needed for | Notes |
| --- | --- | --- |
| macOS with Xcode 16.1 or later, Go, git, [XcodeGen](https://github.com/yonaskolb/XcodeGen) | building | Go fetches the toolchain version libtailscale asks for by itself. |
| A Tailscale tailnet with this repository's [policy](../../../policy/notte.hujson) | real tailnet runs | Defines `tag:notte` (sessions) and `tag:notte-exit` (exit devices), approves `tag:notte-exit` exit nodes automatically, and lets sessions reach the internet only through them. No DNS settings are needed. |
| The **enrollment OAuth client** | your backend, to create a key per phone | Scopes `auth_keys`, `devices:core:read`, `devices:posture_attributes`; tag `tag:notte-exit`. The [Terraform module](../../../terraform) creates it with `create_enrollment_oauth_client = true`. |
| The **session OAuth client**, connected in the Notte console or passed per session | Notte sessions | Scope `auth_keys`, tag `tag:notte` only. See the [root README](../../../README.md#2-create-the-notte-session-oauth-client). |
| A Notte API key | starting sessions | |
| An Apple developer account | running on an iPhone | Mode A: any team that can sign for a device. Mode B: an organization account with the Network Extensions capability. |
| iOS 18.1 or later | the app | TailscaleKit's minimum. |

The Simulator needs no Apple account and, with the sim harness, no
Tailscale account either.

## 1. Prepare the tailnet

1. Apply the policy, by hand or with Terraform: [root README, step 1](../../../README.md#1-apply-the-policy).
2. Create the session OAuth client and connect it in the Notte console:
   [step 2](../../../README.md#2-create-the-notte-session-oauth-client).
3. Create the enrollment OAuth client (Terraform `create_enrollment_oauth_client`,
   or by hand in **Settings > Trust credentials** with the scopes and tag above).

Global nameservers are not needed: the phone answers its peers' DNS queries
with its own resolver ([why](design.md#dns)).

## 2. Create an auth key for a phone

This is your backend's job; the app never holds anything but a one-time key.
With the enrollment client:

```sh
TOKEN=$(curl -s -d "client_id=$ENROLL_ID" -d "client_secret=$ENROLL_SECRET" \
  https://api.tailscale.com/api/v2/oauth/token | jq -r .access_token)

curl -s -X POST https://api.tailscale.com/api/v2/tailnet/-/keys \
  -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{
    "capabilities": {"devices": {"create": {
      "reusable": false, "ephemeral": false, "preauthorized": true,
      "tags": ["tag:notte-exit"]}}},
    "expirySeconds": 3600,
    "description": "exit node for user 123"
  }' | jq -r .key
```

- **Single use** is enough. The node keeps its identity on the phone, so
  later starts reconnect without a key ([why](design.md#stable-node-identity)).
- **Not ephemeral**, so the node ID your backend stores stays valid while the
  app is closed.
- **Pre-approved and tagged** `tag:notte-exit`, so the phone joins without an
  admin and `autoApprovers` approves its exit routes.

## 3. Build TailscaleKit

```sh
./scripts/build-tailscalekit.sh
```

About 10 minutes. It clones libtailscale at a pinned commit, adds the shim in
`libtailscale/`, applies the patches in `libtailscale/tailscale-patches/` to
a copy of the `tailscale.com` module, and writes
`build/TailscaleKit.xcframework` (device and Simulator slices). Run it again
after changing anything under `go/` or `libtailscale/`. If a patch no longer
applies (after bumping the libtailscale commit), the script stops.

## 4. Run mode A (in the app)

Generate the project once: `cd Examples/InAppExitNode && xcodegen generate`.

The sample reads its settings from launch arguments, so it can run without
typing a key on the phone:

| Argument | Default |
| --- | --- |
| `-controlURL <url>` | `https://controlplane.tailscale.com` |
| `-authKey <key>` | empty; required |
| `-hostname <name>` | `notte-exit-<device name>` |
| `-autostart YES` | off; starts the node at launch |

### On the Simulator

Run the app from Xcode with `-authKey <key from step 2> -hostname my-sim-exit`
and tap **Start exit node**. Within a few seconds the screen shows State
Running, Online yes, the Node ID, and Exit routes "advertised, approved".
The Simulator uses the Mac's network, so sites see the Mac's IP.

### On an iPhone

The phone must be paired with the Mac, unlocked, and in Developer Mode
(Settings > Privacy & Security > Developer Mode).

```sh
cd Examples/InAppExitNode
xcodebuild -project InAppExitNode.xcodeproj -scheme InAppExitNode \
  -destination 'generic/platform=iOS' -derivedDataPath /tmp/inapp-device \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM=<your team ID> PRODUCT_BUNDLE_IDENTIFIER=<your.bundle.id> build

xcrun devicectl list devices      # the phone's identifier
xcrun devicectl device install app --device <id> \
  /tmp/inapp-device/Build/Products/Debug-iphoneos/InAppExitNode.app
xcrun devicectl device process launch --device <id> --terminate-existing \
  <your.bundle.id> -- -authKey <key> -hostname my-iphone-exit -autostart YES
```

- The `--` before the app's arguments is required; without it `devicectl`
  reads `-authKey` as one of its own options.
- Without an Apple ID signed in to Xcode, sign with an App Store Connect API
  key instead: add `-authenticationKeyPath <AuthKey_XXXX.p8>
  -authenticationKeyID <key ID> -authenticationKeyIssuerID <issuer ID>` to
  `xcodebuild`. Xcode then creates the development certificate, registers the
  phone and the App ID.

Keep the app in the foreground: in mode A the node goes offline when the user
leaves the app and comes back as the same node when they return.

## 5. Run mode B (always on) on an iPhone

The template in `Examples/PacketTunnelExitNode` has two targets: `TunnelApp`
(the UI) and `Tunnel` (the packet tunnel extension that runs the node). It
cannot run on the Simulator.

1. **Replace the identifiers.** They appear in more than one place:
   - `project.yml`: `bundleIdPrefix`, both `PRODUCT_BUNDLE_IDENTIFIER`s, the
     app group in both `entitlements` blocks, and `DEVELOPMENT_TEAM`;
   - `Shared/Shared.swift`: `SharedContainer.appGroup`;
   - `App/TunnelController.swift`: `extensionBundleID` (the extension's
     bundle ID).
2. **Capabilities.** Both App IDs need Network Extensions (packet tunnel
   provider) and App Groups with the same group. With an Apple ID signed in,
   Xcode's automatic signing can create them. With an App Store
   Connect API key, Xcode cannot register the app group (`Authentication
   failed` and "doesn't include the App Groups capability"): create the group
   and assign it to both App IDs in the developer portal first.
3. **Build and install** the `TunnelApp` scheme as in step 4
   (`xcodegen generate`, `xcodebuild ... -scheme TunnelApp ...`,
   `devicectl device install app ... TunnelApp.app`).
4. **Connect.** Open the app, enter the key and a hostname, tap **Connect
   (always on)**. iOS asks "*Exit Node Tunnel* Would Like to Add VPN
   Configurations"; tap Allow and enter the passcode. The VPN icon appears
   and the node joins the tailnet.
5. From now on the app can be closed and the phone locked. On-demand rules
   make iOS start the extension again whenever the phone has a network.
   **Disconnect** in the app, or Settings > VPN, turns it off; deleting the
   app removes the configuration.

The extension keeps Tailscale's state in the app group, so later starts (on
demand, after a reboot) log in without a key.

## 6. Start a Notte session through the phone

Use the phone's stable node ID as `exit_node`. REST:

```sh
curl -X POST https://api.notte.cc/sessions/start \
  -H "Authorization: Bearer $NOTTE_API_KEY" -H 'Content-Type: application/json' \
  -d '{"proxies": [{"type": "tailnet", "exit_node": "n1miUVHQK611CNTRL"}]}'
```

Python SDK: `client.Session(proxies=[TailnetProxy(exit_node="n1miUVHQK611CNTRL")])`.
CLI (versions with [notte-cli#249](https://github.com/nottelabs/notte-cli/pull/249)):
`notte sessions start --proxy-tailnet-exit-node n1miUVHQK611CNTRL`.

Without OAuth fields the session uses the client connected in the Notte
console; add `oauth_client_id` and `oauth_client_secret` (or the
`--proxy-tailnet-client-id/-secret` flags) to pass one per session.

To check, open `https://www.cloudflare.com/cdn-cgi/trace` in the session:
`ip=` is the phone's public IP (its carrier's on cellular), and the app's
connection counters move.

## 7. Check from the tailnet side

```sh
curl -s -H "Authorization: Bearer $TS_API_TOKEN" \
  "https://api.tailscale.com/api/v2/tailnet/-/devices?fields=all" |
  jq '.devices[] | select(.tags | index("tag:notte-exit")) |
      {hostname, nodeId, os, connectedToControl, enabledRoutes}'
```

A ready phone shows `connectedToControl: true` and `enabledRoutes`
`["0.0.0.0/0", "::/0"]`.

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| Session: `ERR_TUNNEL_CONNECTION_FAILED` for every hostname; IP addresses work | TailscaleKit built without the DNS patch | Rebuild with `scripts/build-tailscalekit.sh`. |
| Session start: HTTP 400 `exit node '<id>' was not found on the tailnet` | Phone offline (mode A app in the background, mode B VPN off), wrong ID, or the device is not tagged `tag:notte-exit` | Bring the phone online; check the device list (step 7). |
| App: Exit routes "advertised, waiting for approval" | Key not tagged `tag:notte-exit`, or no `autoApprovers.exitNode` rule | Use a tagged key; apply the policy. Approve by hand under Machines > Edit route settings. |
| App: `invalid key: API key ... not valid` | A spent single-use key for a node with no saved state (ephemeral node, app reinstalled) | Create a new key. Non-ephemeral nodes reconnect without one. |
| App: Refused / failed counters rise | Refused: the session tried a private or tailnet address. Failed: no route or an unreachable destination; on networks without IPv6, IPv6 attempts count here and the browser falls back to IPv4 | Expected. |
| Framework link error `_res_9_nsearch` | Framework built without `libtailscale/TailscaleKit.xcconfig` | Build with the script, not `make` in libtailscale. |
| Xcode: `Authentication failed ... bearer token` and missing App Groups capability | API key signing cannot register app groups | Create the app group in the developer portal, or sign in to Xcode. |
| `devicectl`: options error on `-authKey` | Arguments not separated | Put `--` before the app's arguments. |
| `devicectl`: "the device was still locked" | Phone locked | Unlock it and try again. |
