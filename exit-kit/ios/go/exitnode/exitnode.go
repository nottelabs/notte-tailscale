package exitnode

import (
	"context"
	"io"
	"net"
	"net/netip"
	"sync"
	"sync/atomic"
	"time"

	"tailscale.com/ipn"
	"tailscale.com/net/tsaddr"
	"tailscale.com/tsnet"
)

// DialFunc dials the real destination of a forwarded connection.
type DialFunc func(ctx context.Context, network, address string) (net.Conn, error)

// ExitNode forwards TCP traffic that tailnet peers route through a
// tsnet.Server. Create one with New, then call Enable.
type ExitNode struct {
	srv *tsnet.Server

	// Dial dials forwarded destinations. New sets a net.Dialer with a
	// 15 second timeout; tests replace it.
	Dial DialFunc

	// HasRoute reports whether the device has a route to dst. New sets
	// hasRoute; tests replace it. Nil skips the check.
	HasRoute func(dst netip.AddrPort) bool

	mu         sync.Mutex
	unregister func() // non-nil while the fallback handler is registered

	active   atomic.Int64
	accepted atomic.Int64
	refused  atomic.Int64
	failed   atomic.Int64
	bytesIn  atomic.Int64 // from peers to destinations
	bytesOut atomic.Int64 // from destinations back to peers
}

// Stats counts forwarded connections since New.
type Stats struct {
	Enabled  bool  `json:"enabled"`
	Active   int64 `json:"active"`   // connections open now
	Accepted int64 `json:"accepted"` // connections handed to Dial
	Refused  int64 `json:"refused"`  // destinations outside the policy
	Failed   int64 `json:"failed"`   // no route to the destination, or Dial errors
	BytesIn  int64 `json:"bytesIn"`  // peer to destination
	BytesOut int64 `json:"bytesOut"` // destination to peer
}

// New returns an ExitNode for srv. srv must be started (Start or Up)
// before Enable is called.
func New(srv *tsnet.Server) *ExitNode {
	d := &net.Dialer{Timeout: 15 * time.Second, KeepAlive: 30 * time.Second}
	return &ExitNode{srv: srv, Dial: d.DialContext, HasRoute: hasRoute}
}

// hasRoute reports whether the device has a route to dst, without sending
// anything: connecting a UDP socket only looks up the route. It fails at
// once for an IPv6 destination on a network without IPv6, or an IPv4 one
// on an IPv6-only network.
func hasRoute(dst netip.AddrPort) bool {
	c, err := net.DialUDP("udp", nil, net.UDPAddrFromAddrPort(dst))
	if err != nil {
		return false
	}
	c.Close()
	return true
}

// Enable starts forwarding and advertises the exit routes 0.0.0.0/0 and
// ::/0. The tailnet admin, or an autoApprovers rule in the tailnet policy,
// still has to approve the routes before peers can use the node.
func (e *ExitNode) Enable(ctx context.Context) error {
	e.mu.Lock()
	if e.unregister == nil {
		e.unregister = e.srv.RegisterFallbackTCPHandler(e.handle)
	}
	e.mu.Unlock()
	return e.advertise(ctx, tsaddr.ExitRoutes())
}

// Disable withdraws the exit routes, then stops forwarding new
// connections. Connections already forwarded run until either side
// closes them.
func (e *ExitNode) Disable(ctx context.Context) error {
	err := e.advertise(ctx, []netip.Prefix{})
	e.mu.Lock()
	if e.unregister != nil {
		e.unregister()
		e.unregister = nil
	}
	e.mu.Unlock()
	return err
}

// Stats returns the current counters.
func (e *ExitNode) Stats() Stats {
	e.mu.Lock()
	enabled := e.unregister != nil
	e.mu.Unlock()
	return Stats{
		Enabled:  enabled,
		Active:   e.active.Load(),
		Accepted: e.accepted.Load(),
		Refused:  e.refused.Load(),
		Failed:   e.failed.Load(),
		BytesIn:  e.bytesIn.Load(),
		BytesOut: e.bytesOut.Load(),
	}
}

func (e *ExitNode) advertise(ctx context.Context, routes []netip.Prefix) error {
	lc, err := e.srv.LocalClient()
	if err != nil {
		return err
	}
	_, err = lc.EditPrefs(ctx, &ipn.MaskedPrefs{
		Prefs:              ipn.Prefs{AdvertiseRoutes: routes},
		AdvertiseRoutesSet: true,
	})
	return err
}

// handle is the tsnet fallback TCP handler. tsnet calls it for every
// inbound TCP flow that no listener claims, so the destination check
// comes first.
func (e *ExitNode) handle(src, dst netip.AddrPort) (func(net.Conn), bool) {
	if !allowed(dst.Addr()) {
		e.refused.Add(1)
		return nil, true // reset
	}
	// The peer's handshake completes before forward dials, so a dial that
	// fails shows up to the peer as a reset after connecting, and it does
	// not try another address. Catch the common case here, no route for
	// the address family, and reset the attempt itself, so a peer that
	// tried IPv6 on a phone without IPv6 falls back to IPv4. This must stay
	// fast: tsnet calls the handler with its server lock held, so it must
	// not dial.
	if e.HasRoute != nil && !e.HasRoute(dst) {
		e.failed.Add(1)
		return nil, true // reset
	}
	e.accepted.Add(1)
	return func(client net.Conn) { e.forward(client, dst) }, true
}

func (e *ExitNode) forward(client net.Conn, dst netip.AddrPort) {
	e.active.Add(1)
	defer e.active.Add(-1)
	defer client.Close()

	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	upstream, err := e.Dial(ctx, "tcp", dst.String())
	cancel()
	if err != nil {
		e.failed.Add(1)
		return
	}
	defer upstream.Close()

	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		io.Copy(counter{upstream, &e.bytesIn}, client)
		closeWrite(upstream)
	}()
	go func() {
		defer wg.Done()
		io.Copy(counter{client, &e.bytesOut}, upstream)
		closeWrite(client)
	}()
	wg.Wait()
}

// counter counts bytes as they are written, so Stats moves while a
// long-lived connection is still open.
type counter struct {
	w io.Writer
	n *atomic.Int64
}

func (c counter) Write(p []byte) (int, error) {
	n, err := c.w.Write(p)
	c.n.Add(int64(n))
	return n, err
}

// closeWrite half-closes c so the other side sees EOF while replies can
// still flow back. Connections without half-close are left open; the
// deferred Close in forward ends them once both copies finish.
func closeWrite(c net.Conn) {
	if cw, ok := c.(interface{ CloseWrite() error }); ok {
		_ = cw.CloseWrite()
	}
}
