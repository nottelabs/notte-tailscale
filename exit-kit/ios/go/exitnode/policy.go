// Package exitnode turns a tsnet.Server into a Tailscale exit node.
//
// tsnet runs Tailscale on a userspace network stack. It can advertise exit
// routes (0.0.0.0/0 and ::/0) like any other node, but it does not forward
// the traffic peers then send through it: a TCP flow that no tsnet listener
// claims is answered with a reset. This package closes that gap with a
// fallback TCP handler that dials the real destination from the host
// network and copies bytes in both directions.
//
// Only TCP is forwarded. UDP flows through the node are still dropped by
// tsnet, which has no public hook for them; browsers fall back from QUIC
// (HTTP/3) to TCP when UDP does not work.
package exitnode

import (
	"net/netip"

	"tailscale.com/net/tsaddr"
)

// allowed reports whether the exit node may forward a connection to dst.
//
// Tailscale already leaves private, link-local, multicast and tailnet
// ranges out of what an exit node accepts (the "guest wifi" rule), so
// peers cannot reach the device's local network through it. This check
// repeats that rule for the flows tsnet hands to the fallback handler,
// which also include flows to this node's own tailnet address on ports
// nothing listens on: those must not become dials of the device itself.
//
// A destination in the well-known NAT64 prefix (64:ff9b::/96) is judged by
// the IPv4 address it embeds: on an IPv6-only network with a local NAT64
// gateway, 64:ff9b::c0a8:101 reaches 192.168.1.1, so it must be refused like
// that address, while a public IPv4 behind NAT64 stays reachable.
func allowed(dst netip.Addr) bool {
	dst = dst.Unmap()
	if dst.Is6() && nat64WellKnown.Contains(dst) {
		b := dst.As16()
		return allowed(netip.AddrFrom4([4]byte(b[12:16])))
	}
	for _, p := range blockedPrefixes {
		if p.Contains(dst) {
			return false
		}
	}
	switch {
	case !dst.IsValid(), dst.IsUnspecified(), dst.IsLoopback(), dst.IsMulticast(),
		dst.IsPrivate(), dst.IsLinkLocalUnicast(), dst.IsInterfaceLocalMulticast(),
		dst.IsLinkLocalMulticast():
		return false
	case tsaddr.IsTailscaleIP(dst), tsaddr.CGNATRange().Contains(dst),
		tsaddr.TailscaleULARange().Contains(dst):
		return false
	case dst.Is4() && thisNetwork.Contains(dst), dst == limitedBroadcast:
		return false
	}
	return dst.IsGlobalUnicast()
}

var (
	thisNetwork      = netip.MustParsePrefix("0.0.0.0/8")
	limitedBroadcast = netip.MustParseAddr("255.255.255.255")
	nat64WellKnown   = netip.MustParsePrefix("64:ff9b::/96")
)

// blockedPrefixes are ranges refused outright, matching the Android exit
// node: they are not covered by the netip helpers above and either reach
// networks other than the public internet or cannot be checked further.
var blockedPrefixes = []netip.Prefix{
	netip.MustParsePrefix("64:ff9b:1::/48"), // local-use NAT64 (RFC 8215), translation is site-defined
	netip.MustParsePrefix("192.0.0.0/24"),   // IETF protocol assignments
	netip.MustParsePrefix("198.18.0.0/15"),  // benchmarking
	netip.MustParsePrefix("240.0.0.0/4"),    // reserved
	netip.MustParsePrefix("2002::/16"),      // 6to4, embeds an arbitrary IPv4 address
}
