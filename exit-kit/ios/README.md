# NotteExitKit for iOS

Run a Tailscale exit node inside your own iOS app, so Notte browser sessions
can browse through your user's connection: sites see the phone's IP address
(Wi-Fi or cellular), not Notte's.

Status: a working prototype, tested end to end on a real iPhone on cellular
with production Notte sessions, in both integration modes, and on the iOS
Simulator. Not yet tested: long runs, reboots, network changes during a
session, memory under heavy load, battery. See [docs/testing.md](docs/testing.md).

| Guide | What is in it |
| --- | --- |
| [docs/setup.md](docs/setup.md) | Requirements and step-by-step setup: tailnet, auth keys, building, running the samples on the Simulator and on an iPhone, starting a Notte session through the phone, troubleshooting. |
| [docs/design.md](docs/design.md) | How it works and why it is built this way. |
| [docs/testing.md](docs/testing.md) | What was tested, where, with what results, how to repeat it, and what is not proven yet. |
| [../docs/app-review/ios.md](../docs/app-review/ios.md) | Getting such an app through App Review. |

## How it fits together

```
Notte browser session ──(tailnet, WireGuard)──▶ iPhone app ──(Wi-Fi / cellular)──▶ website
  tag:notte, joins per session                  tag:notte-exit, NotteExitKit
  exit_node = the phone's stable node ID        forwards TCP, answers DNS
```

1. Your backend creates a one-time Tailscale auth key tagged `tag:notte-exit`
   and hands it to the app.
2. The app joins your tailnet with it, advertises itself as an exit node,
   and reports its **stable node ID** (for example `n1miUVHQK611CNTRL`).
   The tailnet policy approves the exit routes automatically.
3. Your backend stores that ID for the user and passes it as `exit_node`
   when it starts a Notte session. The session's public traffic then leaves
   from the phone.

The app embeds Tailscale through
[libtailscale](https://github.com/tailscale/libtailscale) (TailscaleKit),
which runs a userspace Tailscale node with no VPN permission. NotteExitKit
adds what TailscaleKit lacks for an exit node: advertising the exit routes,
forwarding the TCP connections peers send through it, and answering their
DNS queries with the phone's resolver. Details in [docs/design.md](docs/design.md).

## Two integration modes

| | Mode A: in the app | Mode B: packet tunnel extension |
| --- | --- | --- |
| Sample | [`Examples/InAppExitNode`](Examples/InAppExitNode) | [`Examples/PacketTunnelExitNode`](Examples/PacketTunnelExitNode) |
| Runs while | the app is in the foreground | always: app closed, phone locked, after a reboot (on-demand) |
| Permissions | none | "Add VPN Configurations" prompt once; VPN icon in the status bar |
| Apple account | any | organization account with the Network Extensions capability |
| Tested on a device | yes, iPhone 16 Pro on cellular | yes: app closed, and phone locked for 5 minutes |

Pick mode A for "keep the app open while the agent works" flows, mode B
when the phone should stay available as an exit without the user's
attention. The trade-offs are in [docs/design.md](docs/design.md#mode-a-or-mode-b).

## Quick start (Simulator, no Tailscale account)

Requirements: macOS with Xcode 16.1 or later, Go, git and
[XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
cd exit-kit/ios
./scripts/build-tailscalekit.sh        # build/TailscaleKit.xcframework, about 10 minutes
cd Examples/InAppExitNode && xcodegen generate && open InAppExitNode.xcodeproj
```

Start the local test tailnet first. It also runs a node that browses through
the app once the app joins:

```sh
cd exit-kit/ios/go && go run ./cmd/sim-harness -exit-hostname notte-exit-sim -repeat 20s
```

Then run the app on a Simulator with these launch arguments (Xcode: Product >
Scheme > Edit Scheme > Run > Arguments) and tap **Start exit node**:

```
-controlURL http://127.0.0.1:8977 -authKey tskey-auth-local-simulator -hostname notte-exit-sim
```

The harness prints `OK https://example.com/: 200 OK ... via the exit node`
and the app's counters move. For a real tailnet, a real iPhone and a Notte
session, follow [docs/setup.md](docs/setup.md).

## Use in your app

Add the Swift package from `exit-kit/ios/NotteExitKit` after building the
framework. It needs iOS 18.1 or later (TailscaleKit's minimum).

```swift
import NotteExitKit

let exitNode = NotteExitNode()

// 1. Your backend creates a one-time tag:notte-exit auth key and hands it to the app.
let key = try await myBackend.exitNodeKey()

// 2. Join the tailnet and turn on exit node mode.
let status = try await exitNode.start(authKey: key.authKey,
                                      hostname: key.hostname,
                                      ephemeral: false)

// 3. Tell your backend which node this is; it passes the ID to Notte as exit_node.
try await myBackend.register(nodeID: status.stableNodeID!)

// Status and counters, for your UI or diagnostics.
let s = try await exitNode.status()
// s.online, s.exitRoutesApproved, s.forwarding.accepted, s.forwarding.failed, s.forwarding.bytesOut, ...

try await exitNode.stop()
```

Never ship an auth key in the app. `AuthKeyProvider.swift` in the in-app
sample shows the app side of the backend flow with placeholder endpoints.

## Layout

```
ios/
  NotteExitKit/                    Swift package: NotteExitNode (start, status, stop)
  go/exitnode/                     Go: exit node forwarding on tsnet, with tests
  go/cmd/sim-harness/              Go: local test tailnet for the Simulator
  libtailscale/                    C and Go shim added to libtailscale
  libtailscale/tailscale-patches/  patch to Tailscale applied at build time (DNS)
  libtailscale/TailscaleKit.xcconfig  extra framework link flags (libresolv)
  scripts/build-tailscalekit.sh    builds build/TailscaleKit.xcframework
  Examples/InAppExitNode/          mode A sample app (SwiftUI)
  Examples/PacketTunnelExitNode/   mode B template: app + packet tunnel extension
  docs/                            setup, design, testing; Simulator screenshots
```

## Limits

- **TCP and DNS only.** UDP through the exit is dropped, so browsers fall
  back from HTTP/3 (QUIC) to TCP.
- **No local network.** Private, link-local, loopback, CGNAT and tailnet
  destinations are refused, so a session cannot reach the user's router or
  home devices.
- **No failover.** If the phone goes offline mid-session, the session loses
  its connection. A session started while the phone is offline fails with
  `exit node '<id>' was not found on the tailnet`.
- **Mode A stops in the background**: iOS suspends the app a few seconds
  after the user leaves it.
- **Mode B shares the phone's single VPN slot.** If the user turns on
  another VPN, it replaces this one. iOS kills a packet tunnel extension that
  uses more than about 50 MB of memory; not measured under load yet.
