package exitnode

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/netip"
	"os"
	"testing"
	"time"
)

// These tests drive the fallback handler and the forwarding loop directly,
// over loopback TCP, without a tailnet.

// tcpPair returns both ends of a loopback TCP connection: peer stands in for
// the tailnet peer, node for the conn tsnet hands to the handler.
func tcpPair(t *testing.T) (peer, node *net.TCPConn) {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	accepted := make(chan net.Conn, 1)
	go func() {
		c, _ := ln.Accept()
		accepted <- c
	}()
	p, err := net.Dial("tcp", ln.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	n := <-accepted
	if n == nil {
		t.Fatal("accept failed")
	}
	t.Cleanup(func() { p.Close(); n.Close() })
	return p.(*net.TCPConn), n.(*net.TCPConn)
}

func TestHandleRefusesNonPublicDestinations(t *testing.T) {
	e := &ExitNode{Dial: func(context.Context, string, string) (net.Conn, error) {
		t.Error("Dial called for a refused destination")
		return nil, errors.New("unexpected dial")
	}}
	src := netip.MustParseAddrPort("100.64.0.2:51000")
	for _, dst := range []string{"192.168.1.1:80", "100.64.0.1:22", "127.0.0.1:443", "[fe80::1]:80"} {
		h, intercept := e.handle(src, netip.MustParseAddrPort(dst))
		if h != nil || !intercept {
			t.Errorf("handle(%s) = (handler %v, intercept %v); want a reset", dst, h != nil, intercept)
		}
	}
	if st := e.Stats(); st.Refused != 4 || st.Accepted != 0 {
		t.Fatalf("stats = %+v; want 4 refused, 0 accepted", st)
	}
}

func TestHandleAcceptsPublicDestination(t *testing.T) {
	e := &ExitNode{}
	h, intercept := e.handle(netip.MustParseAddrPort("100.64.0.2:51000"), netip.MustParseAddrPort("93.184.215.14:443"))
	if h == nil || !intercept {
		t.Fatalf("handle(public) = (handler %v, intercept %v); want a handler", h != nil, intercept)
	}
	if st := e.Stats(); st.Accepted != 1 || st.Refused != 0 {
		t.Fatalf("stats = %+v; want 1 accepted", st)
	}
}

// With no route to the destination's address family, handle resets the
// connection attempt instead of accepting it, so the peer can try another
// address (IPv4 after IPv6, for example). It does not dial.
func TestHandleNoRouteResets(t *testing.T) {
	e := &ExitNode{
		Dial: func(context.Context, string, string) (net.Conn, error) {
			t.Error("Dial called without a route")
			return nil, errors.New("unexpected dial")
		},
		HasRoute: func(netip.AddrPort) bool { return false },
	}
	h, intercept := e.handle(netip.MustParseAddrPort("100.64.0.2:51000"), netip.MustParseAddrPort("[2606:4700:4700::1111]:443"))
	if h != nil || !intercept {
		t.Fatalf("handle = (handler %v, intercept %v); want a reset", h != nil, intercept)
	}
	if st := e.Stats(); st.Failed != 1 || st.Accepted != 0 {
		t.Fatalf("stats = %+v; want 1 failed, 0 accepted", st)
	}
}

func TestHasRouteLoopback(t *testing.T) {
	if !hasRoute(netip.MustParseAddrPort("127.0.0.1:443")) {
		t.Fatal("hasRoute(127.0.0.1) = false; want true")
	}
}

// A dial failure counts as Failed and closes the peer's connection instead
// of leaving it hanging.
func TestForwardDialFailureClosesPeer(t *testing.T) {
	e := &ExitNode{Dial: func(context.Context, string, string) (net.Conn, error) {
		return nil, errors.New("network unreachable")
	}}
	peer, node := tcpPair(t)
	e.forward(node, netip.MustParseAddrPort("203.0.113.42:443"))

	peer.SetReadDeadline(time.Now().Add(5 * time.Second))
	if n, err := peer.Read(make([]byte, 1)); err == nil {
		t.Fatalf("peer read %d bytes; want the connection closed", n)
	} else if errors.Is(err, os.ErrDeadlineExceeded) {
		t.Fatal("peer connection left open after the dial failed")
	}
	if st := e.Stats(); st.Failed != 1 || st.Active != 0 {
		t.Fatalf("stats = %+v; want 1 failed, 0 active", st)
	}
}

// The peer sends a request and half-closes; the destination answers only
// after it sees EOF. The answer must still reach the peer, and the counters
// must match the bytes moved in each direction.
func TestForwardHalfCloseAndCounters(t *testing.T) {
	up, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { up.Close() })
	go func() {
		c, err := up.Accept()
		if err != nil {
			return
		}
		defer c.Close()
		req, _ := io.ReadAll(c) // until the peer's half-close
		fmt.Fprintf(c, "reply to %s", req)
	}()

	dst := netip.MustParseAddrPort("[2606:4700:4700::1111]:443")
	dialed := make(chan string, 1)
	e := &ExitNode{Dial: func(ctx context.Context, network, addr string) (net.Conn, error) {
		dialed <- network + " " + addr
		var d net.Dialer
		return d.DialContext(ctx, "tcp", up.Addr().String())
	}}

	peer, node := tcpPair(t)
	done := make(chan struct{})
	go func() { defer close(done); e.forward(node, dst) }()

	if got, want := <-dialed, "tcp [2606:4700:4700::1111]:443"; got != want {
		t.Fatalf("dialed %q; want %q", got, want)
	}

	const req = "GET / HTTP/1.0\r\n\r\n"
	if _, err := io.WriteString(peer, req); err != nil {
		t.Fatal(err)
	}
	// Counters move while the connection is still open.
	waitFor(t, 5*time.Second, func() error {
		if st := e.Stats(); st.Active != 1 || st.BytesIn != int64(len(req)) {
			return fmt.Errorf("stats while open = %+v; want 1 active, %d bytes in", st, len(req))
		}
		return nil
	})

	if err := peer.CloseWrite(); err != nil {
		t.Fatal(err)
	}
	peer.SetReadDeadline(time.Now().Add(5 * time.Second))
	got, err := io.ReadAll(peer)
	if err != nil {
		t.Fatal(err)
	}
	if want := "reply to " + req; string(got) != want {
		t.Fatalf("peer got %q; want %q", got, want)
	}

	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("forward did not return after both sides closed")
	}
	st := e.Stats()
	if st.Active != 0 || st.BytesIn != int64(len(req)) || st.BytesOut != int64(len(got)) || st.Failed != 0 {
		t.Fatalf("stats after close = %+v; want 0 active, %d in, %d out", st, len(req), len(got))
	}
}
