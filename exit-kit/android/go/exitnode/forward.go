package exitnode

import (
	"errors"
	"net"
	"net/netip"

	"tailscale.com/net/tsaddr"
	"tailscale.com/tsnet"
	"tailscale.com/types/nettype"
	"tailscale.com/wgengine/netstack"
)

// enableExitForwarding makes the tsnet server forward exit traffic.
//
// tsnet runs Tailscale's userspace network stack (netstack), which can forward
// flows to the host network the same way tailscaled does in userspace mode.
// tsnet turns that off: a flow with no tsnet listener is dropped. This hook
// wraps tsnet's flow handlers so that flows to allowed public addresses fall
// through to netstack's own TCP and UDP forwarding, and every other flow keeps
// tsnet's behavior.
//
// It goes through tsnet.Server.Sys, which Tailscale documents as not a stable
// API. go.mod pins the Tailscale version, and the tests in this package fail if
// a new version stops forwarding.
func enableExitForwarding(srv *tsnet.Server, allow func(netip.Addr) bool) error {
	impl, ok := srv.Sys().Netstack.GetOK()
	if !ok {
		return errors.New("exitnode: tsnet has no netstack")
	}
	ns, ok := impl.(*netstack.Impl)
	if !ok {
		return errors.New("exitnode: unexpected netstack type")
	}
	if !ns.ProcessSubnets {
		return errors.New("exitnode: netstack does not process non-local traffic")
	}
	isSelf := func(a netip.Addr) bool {
		v4, v6 := srv.TailscaleIPs()
		return a == v4 || a == v6
	}

	origTCP := ns.GetTCPHandlerForFlow
	ns.GetTCPHandlerForFlow = func(src, dst netip.AddrPort) (func(net.Conn), bool) {
		if !isSelf(dst.Addr()) {
			if allow(dst.Addr()) {
				return nil, false // netstack dials dst from the phone
			}
			return nil, true // refused
		}
		if origTCP == nil {
			return nil, true
		}
		return origTCP(src, dst)
	}

	origUDP := ns.GetUDPHandlerForFlow
	ns.GetUDPHandlerForFlow = func(src, dst netip.AddrPort) (func(nettype.ConnPacketConn), bool) {
		if !isSelf(dst.Addr()) {
			if allow(dst.Addr()) {
				return nil, false
			}
			return nil, true
		}
		if origUDP == nil {
			return nil, true
		}
		return origUDP(src, dst)
	}
	return nil
}

// blockedPrefixes are destinations a session must never reach through a
// user's phone: the user's local network, the carrier's internal addresses,
// the tailnet itself and addresses that are not routable on the internet.
// The tailnet policy (autogroup:internet) already excludes most of them; this
// is a second check on the device.
var blockedPrefixes = []netip.Prefix{
	netip.MustParsePrefix("0.0.0.0/8"),
	netip.MustParsePrefix("10.0.0.0/8"),
	netip.MustParsePrefix("100.64.0.0/10"), // carrier-grade NAT and Tailscale
	netip.MustParsePrefix("127.0.0.0/8"),
	netip.MustParsePrefix("169.254.0.0/16"),
	netip.MustParsePrefix("172.16.0.0/12"),
	netip.MustParsePrefix("192.0.0.0/24"),
	netip.MustParsePrefix("192.168.0.0/16"),
	netip.MustParsePrefix("198.18.0.0/15"),
	netip.MustParsePrefix("224.0.0.0/3"), // multicast and reserved
	netip.MustParsePrefix("::/128"),
	netip.MustParsePrefix("::1/128"),
	netip.MustParsePrefix("::ffff:0:0/96"), // IPv4-mapped, checked as IPv4 instead
	netip.MustParsePrefix("64:ff9b::/96"),  // NAT64, can reach private IPv4
	netip.MustParsePrefix("64:ff9b:1::/48"),
	netip.MustParsePrefix("fc00::/7"), // unique local, includes Tailscale's range
	netip.MustParsePrefix("fe80::/10"),
	netip.MustParsePrefix("ff00::/8"),
}

// allowPublicDestination reports whether the exit node may forward a flow to a.
func allowPublicDestination(a netip.Addr) bool {
	if !a.IsValid() {
		return false
	}
	if a.Is4In6() {
		return false
	}
	if tsaddr.IsTailscaleIP(a) || a == tsaddr.TailscaleServiceIP() || a == tsaddr.TailscaleServiceIPv6() {
		return false
	}
	for _, p := range blockedPrefixes {
		if p.Contains(a) {
			return false
		}
	}
	return true
}

// hasExitRoutes reports whether routes includes both default routes.
func hasExitRoutes(routes []netip.Prefix) bool {
	var v4, v6 bool
	for _, r := range routes {
		switch r {
		case tsaddr.AllIPv4():
			v4 = true
		case tsaddr.AllIPv6():
			v6 = true
		}
	}
	return v4 && v6
}
