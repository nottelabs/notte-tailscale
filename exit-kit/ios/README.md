# NotteExitKit for iOS

Run a Tailscale exit node inside your own iOS app, so Notte browser sessions
can browse through your user's connection.

Status: a working prototype. It runs end to end on the iOS Simulator, against
a local test coordination server and against a real tailnet with a real
Notte session. It has not yet run on a real iPhone. See
[What is not proven yet](#what-is-not-proven-yet).

## How it works

The app embeds Tailscale through [libtailscale](https://github.com/tailscale/libtailscale)
(TailscaleKit, BSD-3-Clause), which runs a Tailscale node on a userspace
network stack (tsnet) with no VPN permission.

TailscaleKit is built to connect to other tailnet devices. Running it as an
exit node takes two steps:

1. **Advertise the exit routes.** `0.0.0.0/0` and `::/0` are set through
   Tailscale's local API (`AdvertiseRoutes`), as `tailscale set
   --advertise-exit-node` does. This works on tsnet as is.
2. **Forward the traffic.** tsnet accepts the routes but does not forward
   what peers then send: a TCP connection that no tsnet listener claims is
   reset (Tailscale's own test `TestDialThroughExitNode` notes this; see also
   [tailscale/tailscale#8553](https://github.com/tailscale/tailscale/issues/8553)).
   NotteExitKit registers a tsnet fallback TCP handler
   (`tsnet.Server.RegisterFallbackTCPHandler`, a public API) that dials the
   real destination from the device's network and copies bytes both ways.

That forwarding code is a small Go package, [`go/exitnode`](go/exitnode).
[`libtailscale/`](libtailscale) adds two C functions to libtailscale that
call it (`tailscale_set_exit_node`, `tailscale_exit_node_stats_json`), and
[`scripts/build-tailscalekit.sh`](scripts/build-tailscalekit.sh) builds
TailscaleKit.xcframework from a pinned libtailscale commit with them added.
The shim only adds files and header lines. One small patch to Tailscale
itself, in [`libtailscale/tailscale-patches`](libtailscale/tailscale-patches),
fixes DNS (below); the build stops if it no longer applies.

What the exit node forwards:

- **TCP** to public addresses. HTTP/1.1, HTTP/2 and WebSockets work.
- **DNS**: Tailscale clients resolve names through the exit node (DNS over
  HTTPS to the node). The node answers with the phone's own resolver, like
  any app on the phone. Unpatched Tailscale on iOS forwards these queries
  only to the tailnet's global nameservers, so on a tailnet without them
  every lookup failed (SERVFAIL; in a Notte session,
  `ERR_TUNNEL_CONNECTION_FAILED` for every hostname). The patch makes iOS
  use the system resolver, as Tailscale does on Android.
- **Not UDP.** tsnet has no hook for forwarded UDP, so it is dropped.
  Browsers fall back from HTTP/3 (QUIC) to TCP.
- **Not the local network.** Tailscale already leaves private, link-local
  and CGNAT ranges out of an exit node's default route ("guest Wi-Fi"
  rule). The handler refuses them too, along with loopback and tailnet
  addresses, so a session cannot reach the user's router or home devices.

## Layout

```
ios/
  NotteExitKit/            Swift package: NotteExitNode (start, status, stop)
  go/exitnode/             Go: exit node forwarding on tsnet, with tests
  go/cmd/sim-harness/      Go: local test tailnet for trying the sample on the Simulator
  libtailscale/            C and Go shim added to libtailscale
  scripts/build-tailscalekit.sh
  Examples/InAppExitNode/          mode A sample app (SwiftUI)
  Examples/PacketTunnelExitNode/   mode B template: app + packet tunnel extension
  docs/screenshots/        Simulator screenshots
```

## Build

Requirements: Xcode 16.1 or later, Go (the version libtailscale asks for is
downloaded automatically), git, and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
for the sample projects.

```sh
cd ios
./scripts/build-tailscalekit.sh          # writes build/TailscaleKit.xcframework (about 10 min)
cd Examples/InAppExitNode && xcodegen generate && open InAppExitNode.xcodeproj
```

Add the package to your own app from `ios/NotteExitKit` after building the
framework. It needs iOS 18.1 or later (TailscaleKit's minimum).

## Use

```swift
import NotteExitKit

let exitNode = NotteExitNode()

// 1. Your backend gets a Tailscale auth key from Notte and hands it to the app.
let key = try await myBackend.exitNodeKey()

// 2. Join the tailnet and turn on exit node mode.
let status = try await exitNode.start(authKey: key.authKey,
                                      hostname: key.hostname,
                                      ephemeral: false)

// 3. Tell your backend which node this is; Notte routes the user's
//    sessions through it.
try await myBackend.register(nodeID: status.stableNodeID!)

// Status and counters, for your UI or diagnostics.
let s = try await exitNode.status()
// s.online, s.exitRoutesApproved, s.forwarding.accepted, s.forwarding.bytesOut, ...

try await exitNode.stop()
```

### Auth keys

Never ship an auth key in the app. The flow is:

1. The app asks **your backend** for a key, with the user's session.
2. Your backend asks **Notte** for a key for that user and returns it.
3. The app starts the node and sends `stableNodeID` back to your backend,
   which passes it to Notte.

`AuthKeyProvider.swift` in the in-app sample shows the app side with
placeholder endpoints.

For this to work without a person in the loop, the tailnet the key belongs
to needs:

- **Tagged, pre-approved keys**, so the node joins without device approval.
- **An `autoApprovers` rule for exit nodes** on that tag, so the routes are
  approved as soon as they are advertised:
  ```json
  "autoApprovers": { "exitNode": ["tag:customer-exit"] }
  ```
  Until then `status.exitRoutesApproved` stays false and no traffic flows.

With `ephemeral: false`, as above and in the in-app sample, one single-use
key is enough: the node keeps its identity on the device, later starts
reconnect as the same node without a new key, and the node ID your backend
stored stays valid.

## Integration modes

### Mode A: in the app (no VPN permission)

The node runs in the app process. It works only while the app is in the
foreground: iOS suspends an app a few seconds after the user leaves it,
and a suspended app forwards nothing. Peers then see the node go silent
until Tailscale marks it offline.

The sample stops the node when the app goes to the background (with a short
background task so it can withdraw its routes and go offline cleanly) and
starts it again when the user returns. The node is not ephemeral, so **each
return reconnects as the same node, with the same stable node ID**, and
needs no new auth key. While the app is closed the node stays in the
tailnet as an offline device; a Notte session that names it then fails to
start with "not found on the tailnet". Seen on the Simulator against a real
tailnet: `nr8aLwja7211CNTRL` before going to the background and after,
joined with a single-use key.

With `ephemeral: true` instead, Tailscale removes the node soon after it
goes offline. Each return then needs a new auth key and is a new node with a
new stable node ID, which your backend must register again.

Good for: "keep the app open while the agent works" flows.

Background audio, location updates or other background modes used only to
stay alive are not used and not recommended: App Review rejects them.

### Mode B: packet tunnel extension (always on)

The node runs in a Network Extension packet tunnel, which iOS keeps running
in the background, across app launches and, with on-demand rules, after a
reboot. The template in `Examples/PacketTunnelExitNode` compiles for device
and Simulator; it has not run on a device yet (the Simulator cannot run
packet tunnels).

The tunnel routes none of the device's traffic. It exists to keep the
extension process alive; the extension's own connections bypass its tunnel
and leave through Wi-Fi or cellular. The node is not ephemeral and keeps its
state in the app group, so later starts (on-demand, reboot) log in without
an auth key.

What it takes:

- **An organization Apple developer account** with the Network Extensions
  capability (packet tunnel provider). Individual accounts cannot ship it.
- **The VPN permission prompt.** The first `saveToPreferences` shows the
  system "Add VPN Configurations" alert. The VPN icon shows in the status
  bar while connected, and the configuration appears in Settings > VPN.
- **About 50 MB of memory.** iOS kills a packet tunnel extension above
  roughly 50 MB. The whole in-app sample (SwiftUI plus Tailscale, idle)
  measured 58 MB on the Simulator. An extension has no UI and will use
  less, but this is unmeasured and is the main risk of this mode.
- **One VPN at a time.** If the user turns on another VPN app, it replaces
  this one and the exit node stops.
- App Review: see `docs/app-review/` at the repository root.

## Tested on the iOS Simulator

iPhone 17 Pro Simulator, iOS 26.5, Xcode 27. The Simulator shares the Mac's
network, so the test tailnet runs on the Mac (`go/cmd/sim-harness`:
Tailscale's test coordination server, DERP relay and STUN server, plus a
second node standing in for Notte).

| Step | Result |
| --- | --- |
| App joins with an auth key the coordination server accepts | yes, state Running, online |
| Stable node ID reported | yes (`TESTCTRL00000001`) |
| Exit routes advertised | yes, the coordination server received `[0.0.0.0/0 ::/0]` |
| Routes approved, status shows it | yes, "advertised, approved" |
| Second node selects the app as exit node and fetches `https://example.com/` and `https://www.cloudflare.com/cdn-cgi/trace` | 200 OK both, names resolved through the exit node |
| App counters move | 2 connections, 4 KB sent, 13 KB received |
| App sent to the background | node leaves; the other node's fetches time out |
| App back in the foreground | rejoins as a new node (this run used an ephemeral node; the sample now keeps the same node, see [Mode A](#mode-a-in-the-app-no-vpn-permission)) |

Screenshots: [stopped](docs/screenshots/1-stopped.png),
[running](docs/screenshots/2-running-forwarding.png),
[forwarded traffic](docs/screenshots/3-forwarded-traffic.png),
[after returning from the background](docs/screenshots/4-after-background-new-node.png).

The Go tests (`cd go && go test ./...`) cover the same forwarding with two
nodes in one process: TCP forwarded to a public address, LAN addresses not
reachable, the node's own tailnet address refused, no forwarding after
`Disable`, and forwarding again after a second `Enable`. Tests without a
tailnet cover the forwarding itself: a destination the device has no route
to (IPv6 on a network without IPv6) resets the connection attempt so the
peer can fall back to IPv4, dial failures close the peer's connection, a
half-closed request still gets its answer, and the counters match the bytes
moved. They pass with `-race` and run in CI
([`tests.yml`](../../.github/workflows/tests.yml)). The Swift tests in
`NotteExitKit` need `build/TailscaleKit.xcframework` and do not run in CI.

### Against a real tailnet and a Notte session

Same Simulator, on 2026-12-02. The app joined a test tailnet on Tailscale's
hosted coordination server, with this repository's policy and no global
nameservers, using a one-time `tag:notte-exit` key from the enrollment OAuth
client. A Notte session then started with the app's stable node ID as
`exit_node`.

| Step | Result |
| --- | --- |
| App joins `controlplane.tailscale.com` | yes, Running, tagged `tag:notte-exit` |
| Exit routes approved | yes, by `autoApprovers.exitNode`, no admin |
| Notte session loads `https://www.cloudflare.com/cdn-cgi/trace`, `https://api.ipify.org` and a Wikipedia article | all load; the sites see the Mac's public IP, which the Simulator shares |
| Names resolved by the phone's resolver | yes. Before the DNS patch every name failed (SERVFAIL) and the session got `ERR_TUNNEL_CONNECTION_FAILED` |
| App sent to the background during the session | the session's next request times out (no failover) |
| Session start while the node is offline | HTTP 400, `exit node '<id>' was not found on the tailnet` |

To repeat the Simulator run:

```sh
cd ios/go && go run ./cmd/sim-harness -exit-hostname notte-exit-sim -repeat 20s
# Launch InAppExitNode on the Simulator with
#   -controlURL http://127.0.0.1:8977 -authKey tskey-auth-local-simulator -hostname notte-exit-sim
# and tap Start exit node.
```

## What is not proven yet

These need a real iPhone:

- Throughput and latency on cellular and Wi-Fi, direct vs relayed (DERP)
  connections, and NAT traversal on carrier networks.
- Memory under load: many parallel connections from a browser session, in
  the app and, critically, in the packet tunnel extension (50 MB cap).
- Battery use.
- Behavior when the network changes (Wi-Fi to cellular) mid-session.
- Mode B on a device: the VPN prompt, on-demand reconnects, reboots, the
  extension being killed under memory pressure, and coexistence with other
  VPN apps.
- Mode A suspension timing on a device (how long forwarding continues after
  the user leaves the app).
- IPv6-only cellular networks (NAT64): allowed by the destination check,
  not exercised.
