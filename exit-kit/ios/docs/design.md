# How NotteExitKit works, and why

## The pieces

```
Your app (Swift)
  NotteExitKit.NotteExitNode        start(authKey:hostname:ephemeral:), status(), stop()
    TailscaleKit.framework          libtailscale: Tailscale as a C library, built by scripts/build-tailscalekit.sh
      libtailscale (Go, c-archive)  tsnet: a Tailscale node on a userspace network stack
        exit node shim              tailscale_set_exit_node, tailscale_exit_node_stats_json (libtailscale/)
          go/exitnode               routes, forwarding, counters (tested in CI)
```

The Go package holds the logic and runs in CI with `-race`. The shim in
`libtailscale/` is a thin C API over it, and the Swift package is a thin
async wrapper over the C API.

## Why a node inside the app

The phone could also run Tailscale's own iOS app as an exit node, but that
asks the user to install a second app, sign in or tag the device, and turn
on "Run as exit node" by hand. Embedding Tailscale in your app lets your
app enroll the phone with a key from your backend, with no Tailscale UI.

libtailscale runs the node on a userspace network stack (tsnet). It needs no
VPN permission and does not touch the phone's own traffic. That is what makes
mode A possible: nothing but your app is involved.

## Turning tsnet into an exit node

tsnet is built to connect to other tailnet devices. An exit node needs two
more things.

**Advertise the exit routes.** `Enable` sets `AdvertiseRoutes` to
`0.0.0.0/0` and `::/0` through Tailscale's local API, as `tailscale set
--advertise-exit-node` does. The tailnet policy approves them
(`autoApprovers.exitNode` for `tag:notte-exit`); until then
`exitRoutesApproved` is false and peers cannot select the node.

**Forward what peers send.** tsnet accepts the routes but resets any TCP
connection no tsnet listener claims (see Tailscale's
`TestDialThroughExitNode` and
[tailscale/tailscale#8553](https://github.com/tailscale/tailscale/issues/8553)).
NotteExitKit registers a fallback TCP handler
(`tsnet.Server.RegisterFallbackTCPHandler`, a public API). For each new
connection a peer routes through the phone:

1. **Check the destination.** Private, link-local, loopback, multicast,
   CGNAT, tailnet and `0.0.0.0/8` addresses are refused (counted as
   `refused`). Tailscale already leaves private ranges out of an exit node's
   routes; this repeats the rule for the flows tsnet hands over, which also
   include flows to the node's own tailnet address.
2. **Check for a route.** Connecting a UDP socket to the destination looks
   up the route without sending anything. With no route (an IPv6 address on
   a network without IPv6, an IPv4 address on an IPv6-only network) the
   connection attempt is reset at once and counted as `failed`, so the peer
   tries its other address.
3. **Accept, then dial.** tsnet completes the peer's handshake, then the
   handler dials the destination from the phone's network (15 second
   timeout) and copies bytes both ways, with half-close, counting bytes as
   they move. A dial that fails closes the peer's connection (`failed`).

Why not dial before accepting, as Tailscale's own forwarding does? tsnet
calls fallback handlers while holding its server lock, so a dial there would
make every new connection wait behind the slowest one. The route check is a
single fast syscall and covers the common failure, an address family the
network lacks.

**UDP is not forwarded.** tsnet has no hook for forwarded UDP flows, so they
are dropped. Browsers fall back from HTTP/3 (QUIC) to TCP, and DNS goes over
HTTPS (next). WebRTC and other UDP traffic from the session does not work
through the phone.

## DNS

A Tailscale client that uses an exit node sends its DNS queries to that node,
over HTTPS to the node's peer API. Tailscale answers them on Android and
Windows with the system resolver. On iOS it has no resolv.conf to read, so it
forwards them only to the tailnet's global nameservers, and on a tailnet
without any (the default) every query got SERVFAIL. In a Notte session that
showed as `ERR_TUNNEL_CONNECTION_FAILED` on every hostname while IP
addresses worked.

NotteExitKit fixes this with a one-hunk patch to Tailscale
([`libtailscale/tailscale-patches/ios-exit-node-dns.patch`](../libtailscale/tailscale-patches/ios-exit-node-dns.patch))
that makes iOS use the system resolver like Android. Effects:

- No tailnet DNS settings are needed.
- Names resolve from the phone's network, as for any app on the phone, so
  answers (CDN edges, geo DNS) match the IP sites see.
- Go's system resolver calls `res_9_nsearch` from libresolv, so the framework
  links `-lresolv` ([`TailscaleKit.xcconfig`](../libtailscale/TailscaleKit.xcconfig)).

The patch is worth sending upstream to tailscale/tailscale. Until then the
build applies it to a copy of the module with `--fuzz=0` and stops if it no
longer applies.

## Building against Tailscale

`scripts/build-tailscalekit.sh` builds from a pinned libtailscale commit and
patches nothing in place:

- the shim adds files to libtailscale and appends declarations to its headers;
- the `tailscale.com` module libtailscale resolves is copied into `build/`,
  patched there, and wired in with a `go mod` replace;
- the extra link flag goes through `XCODE_XCCONFIG_FILE`, so libtailscale's
  Xcode project stays untouched.

Bumping the libtailscale commit is one line in the script; the build fails
loudly if the shim or the patch no longer fits.

## Stable node identity

The samples join as non-ephemeral nodes (`ephemeral: false`). Tailscale keeps
the node key in the state directory on the phone, so:

- a stopped node reconnects as the same node, with the same stable node ID,
  without an auth key;
- one single-use key per phone is enough, which keeps keys short-lived and
  useless once spent;
- the node ID your backend stored for the user stays valid across app
  launches, backgrounding and (mode B) reboots.

The cost: while the phone is off or the app is closed, the node stays listed
in the tailnet as an offline device and counts toward device limits. Remove it
through the API when a user leaves. With `ephemeral: true` Tailscale removes
it soon after it goes offline, but each start then needs a new key and gets a
new node ID that your backend must register again.

## Mode A or mode B

**Mode A** runs the node in the app process. iOS suspends an app a few
seconds after the user leaves it, and a suspended app forwards nothing, so
the sample stops the node when the app goes to the background (with a short
background task to withdraw the routes cleanly) and starts it again when the
user returns. Sessions see the phone go offline and back.

Background audio, location updates or other background modes used only to
stay alive are not used: App Review rejects them, and they would still not
guarantee uptime.

**Mode B** runs the node in a Network Extension packet tunnel, the one kind
of process iOS keeps running for a third-party app without the user in it:

- The tunnel routes none of the phone's traffic (`includedRoutes = []`). It
  exists only to keep the extension alive; the extension's own connections
  bypass the tunnel and leave through Wi-Fi or cellular.
- On-demand rules (`NEOnDemandRuleConnect`) make iOS start the extension
  whenever the phone has a network, including after a reboot, without the
  app.
- The auth key is passed as a start option, not saved in the VPN
  configuration; the extension needs it only for the first login and keeps
  its state in the app group.
- Costs: an organization developer account with the Network Extensions
  capability, the "Add VPN Configurations" prompt and the VPN icon, one VPN
  at a time (another VPN app replaces this one), and a memory limit of about
  50 MB for the extension.

## What the tailnet guarantees

The policy in [`policy/notte.hujson`](../../../policy/notte.hujson) does the
isolation, not the app: `tag:notte` sessions reach the internet only through
`tag:notte-exit` devices, exit devices reach nothing, and sessions cannot
reach each other. A phone running NotteExitKit is a `tag:notte-exit` device:
sessions can use it as an exit, and Tailscale lets them send it DNS queries,
but the policy grants them no services on it, and the handler's destination
check keeps them off the phone's local network.
