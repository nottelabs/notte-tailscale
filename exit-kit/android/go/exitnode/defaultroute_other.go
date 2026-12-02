//go:build !android

package exitnode

// setDefaultRouteInterface is a no-op off Android, where Tailscale finds the
// default route itself.
func setDefaultRouteInterface(string) {}
