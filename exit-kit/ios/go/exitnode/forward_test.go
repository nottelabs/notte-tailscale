package exitnode

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/netip"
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
	dialed := make(chan string, 1)
	e := &ExitNode{Dial: func(_ context.Context, network, addr string) (net.Conn, error) {
		dialed <- network + " " + addr
		c, s := net.Pipe()
		t.Cleanup(func() { c.Close(); s.Close() })
		return c, nil
	}}
	h, intercept := e.handle(netip.MustParseAddrPort("100.64.0.2:51000"), netip.MustParseAddrPort("93.184.215.14:443"))
	if h == nil || !intercept {
		t.Fatalf("handle(public) = (handler %v, intercept %v); want a handler", h != nil, intercept)
	}
	if got, want := <-dialed, "tcp 93.184.215.14:443"; got != want {
		t.Fatalf("dialed %q; want %q", got, want)
	}
	if st := e.Stats(); st.Accepted != 1 || st.Refused != 0 || st.Failed != 0 {
		t.Fatalf("stats = %+v; want 1 accepted", st)
	}
}

// The destination is dialed before the peer's connection is accepted. If
// the dial fails, handle resets the peer's connection attempt, so the peer
// can try another address (IPv4 after IPv6, for example), instead of
// handing it a connection that only fails later.
func TestHandleDialFailureResets(t *testing.T) {
	e := &ExitNode{Dial: func(context.Context, string, string) (net.Conn, error) {
		return nil, errors.New("network unreachable")
	}}
	h, intercept := e.handle(netip.MustParseAddrPort("100.64.0.2:51000"), netip.MustParseAddrPort("[2606:4700:4700::1111]:443"))
	if h != nil || !intercept {
		t.Fatalf("handle = (handler %v, intercept %v); want a reset", h != nil, intercept)
	}
	if st := e.Stats(); st.Accepted != 1 || st.Failed != 1 || st.Active != 0 {
		t.Fatalf("stats = %+v; want 1 accepted, 1 failed, 0 active", st)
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

	h, _ := e.handle(netip.MustParseAddrPort("100.64.0.2:51000"), dst)
	if got, want := <-dialed, "tcp [2606:4700:4700::1111]:443"; got != want {
		t.Fatalf("dialed %q; want %q", got, want)
	}
	if h == nil {
		t.Fatal("handle returned no handler")
	}

	peer, node := tcpPair(t)
	done := make(chan struct{})
	go func() { defer close(done); h(node) }()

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
