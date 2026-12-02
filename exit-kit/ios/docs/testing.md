# Testing NotteExitKit for iOS

What was tested, on what, with what results; how to repeat it; and what is
still unproven. All runs below are from 2026-12-02.

| Where | Tailnet | Client | Modes |
| --- | --- | --- | --- |
| [iPhone 16 Pro, cellular](#real-iphone-on-cellular) | Tailscale's hosted control | production Notte sessions | A and B |
| [Simulator, real tailnet](#simulator-against-a-real-tailnet) | Tailscale's hosted control | production Notte sessions | A |
| [Simulator, local harness](#simulator-with-the-local-harness) | local test control server | a tsnet node on the Mac | A |
| [Go tests](#go-tests-ci) | in-process test control server | in-process tsnet nodes | forwarding logic |

## Setup shared by the real-tailnet runs

- A test tailnet on Tailscale's hosted coordination server, with this
  repository's policy and **no global nameservers**.
- Keys from the enrollment OAuth client: single use, pre-approved,
  `tag:notte-exit`, one hour expiry (ephemeral for the first Simulator runs,
  non-ephemeral afterwards).
- Notte sessions on production (`api.notte.cc`), started with the test
  tailnet's session OAuth client and the app's stable node ID as `exit_node`.
- Times are what `notte page goto` took, including Notte's own overhead.

## Real iPhone on cellular

iPhone 16 Pro, iOS 27.2, on a Swiss Sunrise SIM (cellular only), apps signed
with an organization team. The Notte sessions ran in Notte's cloud; the Mac
only built and installed the apps.

TailscaleKit for these runs was built with the DNS patch ([#21](https://github.com/nottelabs/notte-tailscale/pull/21)),
stable node identity ([#22](https://github.com/nottelabs/notte-tailscale/pull/22)),
and the first version of [#20](https://github.com/nottelabs/notte-tailscale/pull/20)
(dial inside the fallback handler). The merged #20 (route check, then dial
after accepting) ran on the Simulator, not yet on the iPhone.

### Mode A (in the app)

| Step | Result |
| --- | --- |
| App starts with a key from launch arguments | joined as `n9at4QcP3521CNTRL`, iOS, `tag:notte-exit` |
| Exit routes | approved by `autoApprovers`, no admin |
| Session opens `https://www.cloudflare.com/cdn-cgi/trace` | `ip=194.230.161.42`, `loc=CH`: the carrier's address (Sunrise, APN-MOBILE), not Notte's or the Mac's. 5 s |
| Session opens a Wikipedia article, then youtube.com | both load, 9 s and 10 s |

### Mode B (packet tunnel extension)

| Step | Result |
| --- | --- |
| App connects; iOS shows "Add VPN Configurations"; user taps Allow | extension joined as `n1miUVHQK611CNTRL`, routes approved |
| App process killed, extension still running | session: Cloudflare trace (same carrier IP) 5 s, Wikipedia 10 s, youtube.com 10 s; extension not killed |
| Phone locked | Cloudflare trace 2 s, Hacker News 7 s |
| Phone locked for 5 minutes | Cloudflare trace 4 s, Wikipedia 10 s; node still connected to control; extension still running |

The device build of the mode B template used no app group: Xcode could not
register one with an App Store Connect API key (see
[setup](setup.md#5-run-mode-b-always-on-on-an-iphone)), so Tailscale's state
lived in the extension's own container. Everything else was the template.

## Simulator against a real tailnet

iPhone 17 Pro Simulator, iOS 26.5, Xcode 27. The Simulator shares the Mac's
network, so sites see the Mac's public IP.

| Step | Result |
| --- | --- |
| App joins `controlplane.tailscale.com` | Running, tagged `tag:notte-exit` |
| Exit routes approved | by `autoApprovers.exitNode`, no admin |
| Session loads the Cloudflare trace, `https://api.ipify.org` and a Wikipedia article | all load; the sites see the Mac's IP |
| Before the DNS patch | every hostname failed with `ERR_TUNNEL_CONNECTION_FAILED`; `https://1.1.1.1/cdn-cgi/trace` worked; the app logged `no upstream resolvers set, returning SERVFAIL` for each query |
| After the DNS patch | names resolve; no SERVFAIL in the log |
| App to the background during a session | node goes offline; the session's next request times out (no failover) |
| Session start while the node is offline | HTTP 400, `exit node '<id>' was not found on the tailnet` |
| Back to the foreground, non-ephemeral node, spent single-use key | reconnects as the same node (`nr8aLwja7211CNTRL`), routes approved again, a new session browses through it |
| Same with the old ephemeral sample | failed: `tsnet.Up: backend: invalid key: API key ... not valid` |

## Simulator with the local harness

`go/cmd/sim-harness` runs Tailscale's test coordination server, a DERP relay
and STUN server on the Mac, plus a second node that selects the app as its
exit node and fetches URLs through it. No global nameservers, so names are
resolved by the app.

| Step | Result |
| --- | --- |
| App joins with the harness's auth key | Running, online, node ID `TESTCTRL00000001` |
| Exit routes advertised and approved | the harness receives `[0.0.0.0/0 ::/0]` and approves them |
| Harness fetches `https://example.com/` and the Cloudflare trace through the app | 200 OK both |
| On this Mac, which has no IPv6 route | the app answers AAAA records too; the harness's IPv6 attempts are reset (`failed 2`) and it falls back to IPv4. Before #20 both fetches failed with `connection reset by peer` |

Screenshots (from an earlier harness run): [stopped](screenshots/1-stopped.png),
[running](screenshots/2-running-forwarding.png),
[forwarded traffic](screenshots/3-forwarded-traffic.png),
[after the background with the old ephemeral sample](screenshots/4-after-background-new-node.png).

## Go tests (CI)

`cd exit-kit/ios/go && go test -race ./...` runs in CI
([`tests.yml`](../../../.github/workflows/tests.yml)). With two tsnet nodes and
Tailscale's test control server in one process:

- exit routes advertised on `Enable` (`TestEnableAdvertisesExitRoutes`);
- TCP forwarded to a public address (`TestForwardsTCPToInternet`);
- LAN addresses and the node's own tailnet address refused
  (`TestLANIsNotReachable`, `TestRefusesOwnTailnetAddress`);
- no forwarding after `Disable`, forwarding again after a second `Enable`;
- a restarted non-ephemeral node keeps its stable node ID without a key, and
  a peer that names the old ID is forwarded again (`TestRestartKeepsNodeIdentity`).

Without a tailnet, on the handler and the copy loop:

- destination policy (`TestAllowed`, `TestHandleRefusesNonPublicDestinations`);
- no route: reset, no dial, counted as failed (`TestHandleNoRouteResets`);
- dial failures close the peer's connection; a half-closed request still
  gets its answer; counters match the bytes moved.

The Go tests build against the unpatched `tailscale.com` module, so the DNS
patch is covered only by the Simulator and iPhone runs. The Swift tests in
`NotteExitKit` need `build/TailscaleKit.xcframework` and do not run in CI.

## Bugs these runs found

| Symptom | Cause | Fix |
| --- | --- | --- |
| Every hostname failed in a Notte session | Tailscale on iOS had no resolver for exit node DNS without global nameservers | [#21](https://github.com/nottelabs/notte-tailscale/pull/21): patch Tailscale to use the system resolver |
| IPv6 sites reset instead of falling back to IPv4 on networks without IPv6 | the handler accepted connections it could not complete | [#20](https://github.com/nottelabs/notte-tailscale/pull/20): reset when there is no route |
| The in-app sample could not resume after the background with a single-use key, and got a new node ID each time | ephemeral node, key reused on every start | [#22](https://github.com/nottelabs/notte-tailscale/pull/22): non-ephemeral node, same ID, no new key |

## How to repeat

- **Local harness:** see the quick start in the [README](../README.md#quick-start-simulator-no-tailscale-account).
- **Real tailnet:** follow [setup.md](setup.md) steps 1 to 6, then in the
  session open `https://www.cloudflare.com/cdn-cgi/trace` and compare `ip=`
  with the phone's network. Stop the session afterwards
  (`DELETE https://api.notte.cc/sessions/{id}/stop`).
- **Cleanup:** non-ephemeral test nodes stay in the tailnet; delete them
  with `DELETE https://api.tailscale.com/api/v2/device/{id}`. Turn off mode B
  in Settings > VPN before deleting its node, or the phone keeps trying to
  reconnect with a key that no longer works.

## What is not proven yet

- The merged #20 (route check) on a real iPhone; it ran on the Simulator.
- Wi-Fi on a device (only cellular was tested), and switching between Wi-Fi
  and cellular during a session.
- Throughput and latency, and whether the phone's connections were direct or
  relayed through DERP. The page times above are end to end and include
  Notte's own overhead.
- Memory under load. The mode B extension survived the pages above, but its
  memory was not measured against the roughly 50 MB limit.
- Long runs (hours) with the phone locked, reboots and on-demand restarts,
  low power mode, and coexistence with other VPN apps.
- Battery use.
- IPv6-only cellular networks (NAT64).
- App Review.
