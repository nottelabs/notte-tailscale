package exitnode

import (
	"net/netip"
	"testing"
)

func TestAllowed(t *testing.T) {
	cases := []struct {
		addr string
		want bool
	}{
		{"93.184.215.14", true},
		{"2606:4700:4700::1111", true},
		{"64:ff9b::5db8:d70e", true}, // NAT64, used on IPv6-only cellular networks
		{"192.168.1.1", false},
		{"10.0.0.1", false},
		{"172.16.5.4", false},
		{"169.254.169.254", false},
		{"fd12:3456::1", false},
		{"fe80::1", false},
		{"127.0.0.1", false},
		{"::1", false},
		{"::ffff:127.0.0.1", false},
		{"::ffff:192.168.1.1", false},
		{"100.64.0.1", false},
		{"100.100.100.100", false},
		{"fd7a:115c:a1e0::1", false},
		{"0.0.0.0", false},
		{"0.1.2.3", false},
		{"255.255.255.255", false},
		{"224.0.0.1", false},
		{"ff02::1", false},
		{"::", false},
		// NAT64 is judged by the embedded IPv4 address.
		{"64:ff9b::c0a8:101", false},  // 192.168.1.1
		{"64:ff9b::a00:1", false},     // 10.0.0.1
		{"64:ff9b::7f00:1", false},    // 127.0.0.1
		{"64:ff9b::a9fe:a9fe", false}, // 169.254.169.254
		{"64:ff9b::6440:1", false},    // 100.64.0.1
		{"64:ff9b:1::1", false},
		{"198.18.0.1", false},
		{"192.0.0.1", false},
		{"240.0.0.1", false},
		{"2002:c0a8:101::1", false},
	}
	for _, c := range cases {
		if got := allowed(netip.MustParseAddr(c.addr)); got != c.want {
			t.Errorf("allowed(%s) = %v, want %v", c.addr, got, c.want)
		}
	}
}
