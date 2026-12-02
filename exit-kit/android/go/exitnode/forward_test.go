package exitnode

import (
	"net"
	"net/netip"
	"testing"

	"tailscale.com/net/tsaddr"
)

func TestAllowPublicDestination(t *testing.T) {
	for addr, want := range map[string]bool{
		"1.1.1.1":              true,
		"93.184.215.14":        true,
		"2606:4700:4700::1111": true,
		"0.0.0.0":              false,
		"10.1.2.3":             false,
		"100.64.0.1":           false,
		"100.100.100.100":      false,
		"127.0.0.1":            false,
		"169.254.169.254":      false,
		"172.16.0.1":           false,
		"172.31.255.255":       false,
		"192.168.1.1":          false,
		"198.18.0.1":           false,
		"224.0.0.251":          false,
		"255.255.255.255":      false,
		"::":                   false,
		"::1":                  false,
		"::ffff:192.168.1.1":   false,
		"::ffff:1.1.1.1":       false,
		"64:ff9b::c0a8:101":    false,
		"fd7a:115c:a1e0::1":    false,
		"fd00::1":              false,
		"fe80::1":              false,
		"ff02::1":              false,
		"fd7a:115c:a1e0::53":   false,
		"2001:db8::1":          true, // documentation range; routable as far as the phone knows
		"172.15.255.255":       true,
		"172.32.0.1":           true,
		"100.63.255.255":       true,
		"100.128.0.1":          true,
	} {
		if got := allowPublicDestination(netip.MustParseAddr(addr)); got != want {
			t.Errorf("allowPublicDestination(%s) = %v; want %v", addr, got, want)
		}
	}
	if allowPublicDestination(netip.Addr{}) {
		t.Error("allowPublicDestination(zero) = true")
	}
}

func TestHasExitRoutes(t *testing.T) {
	if !hasExitRoutes(tsaddr.ExitRoutes()) {
		t.Error("ExitRoutes not recognized")
	}
	if hasExitRoutes([]netip.Prefix{tsaddr.AllIPv4()}) {
		t.Error("IPv4 alone counted as exit routes")
	}
	if hasExitRoutes(nil) {
		t.Error("nil counted as exit routes")
	}
}

func TestParseInterfaces(t *testing.T) {
	desc := `
wlan0 30 1500 up,broadcast,multicast 192.168.1.23/24 fe80::1c2b:3cff:fe4d:5e6f%wlan0/64
rmnet_data0 12 1430 up,pointtopoint 2a01:cb00:1:2::5/64
lo 1 65536 up,loopback 127.0.0.1/8 ::1/128
dummy0 5 1500 -
`
	got, err := parseInterfaces(desc)
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 4 {
		t.Fatalf("got %d interfaces; want 4", len(got))
	}
	w := got[0]
	if w.Name != "wlan0" || w.Index != 30 || w.MTU != 1500 {
		t.Errorf("wlan0 = %+v", w.Interface)
	}
	if !w.IsUp() || w.Flags&net.FlagBroadcast == 0 || w.Flags&net.FlagMulticast == 0 {
		t.Errorf("wlan0 flags = %v", w.Flags)
	}
	addrs, err := w.Addrs()
	if err != nil {
		t.Fatal(err)
	}
	if len(addrs) != 2 || addrs[0].String() != "192.168.1.23/24" || addrs[1].String() != "fe80::1c2b:3cff:fe4d:5e6f/64" {
		t.Errorf("wlan0 addrs = %v", addrs)
	}
	if !got[2].IsLoopback() {
		t.Error("lo is not loopback")
	}
	if got[3].IsUp() {
		t.Error("dummy0 is up")
	}
	if a, _ := got[3].Addrs(); len(a) != 0 {
		t.Errorf("dummy0 addrs = %v", a)
	}

	for _, bad := range []string{
		"wlan0 30 1500",
		"wlan0 x 1500 up",
		"wlan0 30 x up",
		"wlan0 30 1500 sideways",
		"wlan0 30 1500 up 192.168.1.23",
	} {
		if _, err := parseInterfaces(bad); err == nil {
			t.Errorf("parseInterfaces(%q) succeeded; want an error", bad)
		}
	}
}
