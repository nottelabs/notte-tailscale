package exitnode

import (
	"fmt"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"sync"

	"tailscale.com/net/netmon"
)

// Android does not let apps read the interface list through netlink, so Go's
// net.Interfaces fails there. The app lists interfaces with Java's
// NetworkInterface and hands them over with SetInterfaces, the way Tailscale's
// own Android app does.

var (
	ifMu       sync.Mutex
	ifList     []netmon.Interface
	ifGetterOn bool
)

// SetInterfaces replaces the interface list Tailscale sees. Call it before
// Start and again whenever the network changes.
//
// desc has one interface per line, fields separated by spaces:
//
//	<name> <index> <mtu> <flags> [<address>/<prefix length> ...]
//
// flags is a comma-separated subset of up, loopback, pointtopoint, multicast
// and broadcast, or "-" for none. Example:
//
//	wlan0 30 1500 up,broadcast,multicast 192.168.1.23/24 fe80::1c2b:3cff:fe4d:5e6f/64
func SetInterfaces(desc string) error {
	list, err := parseInterfaces(desc)
	if err != nil {
		return err
	}
	ifMu.Lock()
	defer ifMu.Unlock()
	ifList = list
	if !ifGetterOn {
		netmon.RegisterInterfaceGetter(currentInterfaces)
		ifGetterOn = true
	}
	return nil
}

func currentInterfaces() ([]netmon.Interface, error) {
	ifMu.Lock()
	defer ifMu.Unlock()
	return append([]netmon.Interface(nil), ifList...), nil
}

func parseInterfaces(desc string) ([]netmon.Interface, error) {
	var out []netmon.Interface
	for lineNo, line := range strings.Split(desc, "\n") {
		f := strings.Fields(line)
		if len(f) == 0 {
			continue
		}
		if len(f) < 4 {
			return nil, fmt.Errorf("exitnode: interface line %d: want at least 4 fields, got %d", lineNo+1, len(f))
		}
		index, err := strconv.Atoi(f[1])
		if err != nil {
			return nil, fmt.Errorf("exitnode: interface line %d: index: %w", lineNo+1, err)
		}
		mtu, err := strconv.Atoi(f[2])
		if err != nil {
			return nil, fmt.Errorf("exitnode: interface line %d: mtu: %w", lineNo+1, err)
		}
		var flags net.Flags
		if f[3] != "-" {
			for _, name := range strings.Split(f[3], ",") {
				switch name {
				case "up":
					flags |= net.FlagUp | net.FlagRunning
				case "loopback":
					flags |= net.FlagLoopback
				case "pointtopoint":
					flags |= net.FlagPointToPoint
				case "multicast":
					flags |= net.FlagMulticast
				case "broadcast":
					flags |= net.FlagBroadcast
				default:
					return nil, fmt.Errorf("exitnode: interface line %d: unknown flag %q", lineNo+1, name)
				}
			}
		}
		addrs := []net.Addr{}
		for _, s := range f[4:] {
			// Java prints scoped IPv6 addresses as fe80::1%wlan0/64.
			if i := strings.IndexByte(s, '%'); i >= 0 {
				if j := strings.IndexByte(s[i:], '/'); j >= 0 {
					s = s[:i] + s[i+j:]
				}
			}
			p, err := netip.ParsePrefix(s)
			if err != nil {
				return nil, fmt.Errorf("exitnode: interface line %d: address %q: %w", lineNo+1, s, err)
			}
			addrs = append(addrs, &net.IPNet{
				IP:   p.Addr().AsSlice(),
				Mask: net.CIDRMask(p.Bits(), p.Addr().BitLen()),
			})
		}
		out = append(out, netmon.Interface{
			Interface: &net.Interface{Index: index, MTU: mtu, Name: f[0], Flags: flags},
			AltAddrs:  addrs,
		})
	}
	return out, nil
}

// NetworkChanged tells the node that the phone's network changed, such as
// moving from Wi-Fi to cellular. defaultInterface is the name of the
// interface that now carries the default route, or "" when the phone has no
// network. Call SetInterfaces first.
//
// Android does not let the node watch the network itself, so without these
// calls it notices a change only after its next periodic check (every 10
// minutes on Android).
func (n *Node) NetworkChanged(defaultInterface string) {
	setDefaultRouteInterface(defaultInterface)
	n.mu.Lock()
	srv := n.srv
	n.mu.Unlock()
	if srv == nil {
		return
	}
	if mon, ok := srv.Sys().NetMon.GetOK(); ok && mon != nil {
		mon.InjectEvent()
	}
}
