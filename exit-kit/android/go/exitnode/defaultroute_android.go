//go:build android

package exitnode

import "tailscale.com/net/netmon"

func setDefaultRouteInterface(name string) {
	netmon.UpdateLastKnownDefaultRouteInterface(name)
}
