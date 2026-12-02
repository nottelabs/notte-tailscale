package exitnode

import (
	"context"
	"fmt"
	"io"
	"net"
	"net/http/httptest"
	"net/netip"
	"path/filepath"
	"slices"
	"sync"
	"testing"
	"time"

	"tailscale.com/ipn"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/ipn/store/mem"
	"tailscale.com/net/netns"
	"tailscale.com/net/tsaddr"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/key"
	"tailscale.com/types/logger"
)

// These tests run two tsnet nodes against Tailscale's in-process test
// control server and DERP relay: "phone" runs the exit node, "notte" uses
// it as its exit node, the way a Notte browser session would.

func startControl(t *testing.T) *testcontrol.Server {
	netns.SetEnabled(false)
	t.Cleanup(func() { netns.SetEnabled(true) })
	derpMap := integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1")
	c := &testcontrol.Server{
		DERPMap:        derpMap,
		DNSConfig:      &tailcfg.DNSConfig{Proxied: true},
		MagicDNSDomain: "tail-scale.ts.net",
		Logf:           logger.Discard,
	}
	c.HTTPTestServer = httptest.NewUnstartedServer(c)
	c.HTTPTestServer.Start()
	t.Cleanup(c.HTTPTestServer.Close)
	return c
}

func startNode(t *testing.T, ctx context.Context, controlURL, hostname string) (*tsnet.Server, netip.Addr, key.NodePublic) {
	t.Helper()
	s := &tsnet.Server{
		Dir:        filepath.Join(t.TempDir(), hostname),
		ControlURL: controlURL,
		Hostname:   hostname,
		Store:      new(mem.Store),
		Ephemeral:  true,
		Logf:       logger.Discard,
	}
	t.Cleanup(func() { s.Close() })
	st, err := s.Up(ctx)
	if err != nil {
		t.Fatal(err)
	}
	return s, st.TailscaleIPs[0], st.Self.PublicKey
}

// fakeUpstream records the addresses the exit node dials and connects
// them to a local echo server instead of the internet.
type fakeUpstream struct {
	echo  net.Listener
	mu    sync.Mutex
	dials []string
}

func newFakeUpstream(t *testing.T) *fakeUpstream {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go func() { defer c.Close(); io.Copy(c, c) }()
		}
	}()
	return &fakeUpstream{echo: ln}
}

func (f *fakeUpstream) dial(ctx context.Context, network, addr string) (net.Conn, error) {
	f.mu.Lock()
	f.dials = append(f.dials, addr)
	f.mu.Unlock()
	var d net.Dialer
	return d.DialContext(ctx, network, f.echo.Addr().String())
}

func (f *fakeUpstream) dialed() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return slices.Clone(f.dials)
}

type pair struct {
	control *testcontrol.Server
	phone   *tsnet.Server
	exit    *ExitNode
	notte   *tsnet.Server
	notteIP netip.Addr
	up      *fakeUpstream
}

// setup starts the exit node on "phone", approves its routes the way a
// tailnet admin or autoApprovers rule would, then points "notte" at it.
func setup(t *testing.T, ctx context.Context) *pair {
	c := startControl(t)
	url := c.HTTPTestServer.URL
	phone, phoneIP, phoneKey := startNode(t, ctx, url, "phone")

	up := newFakeUpstream(t)
	e := New(phone)
	e.Dial = up.dial
	if err := e.Enable(ctx); err != nil {
		t.Fatal(err)
	}
	c.SetSubnetRoutes(phoneKey, tsaddr.ExitRoutes())

	notte, notteIP, _ := startNode(t, ctx, url, "notte")
	lc, err := notte.LocalClient()
	if err != nil {
		t.Fatal(err)
	}
	waitFor(t, 30*time.Second, func() error {
		pctx, cancel := context.WithTimeout(ctx, 2*time.Second)
		defer cancel()
		_, err := lc.Ping(pctx, phoneIP, tailcfg.PingTSMP)
		return err
	})
	if _, err := lc.EditPrefs(ctx, &ipn.MaskedPrefs{
		Prefs:         ipn.Prefs{ExitNodeID: c.Node(phoneKey).StableID},
		ExitNodeIDSet: true,
	}); err != nil {
		t.Fatal(err)
	}
	return &pair{control: c, phone: phone, exit: e, notte: notte, notteIP: notteIP, up: up}
}

func waitFor(t *testing.T, d time.Duration, f func() error) {
	t.Helper()
	deadline := time.Now().Add(d)
	for {
		err := f()
		if err == nil {
			return
		}
		if time.Now().After(deadline) {
			t.Fatal(err)
		}
		time.Sleep(200 * time.Millisecond)
	}
}

func echoThrough(ctx context.Context, s *tsnet.Server, addr, msg string) error {
	dctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	c, err := s.Dial(dctx, "tcp", addr)
	if err != nil {
		return err
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err := io.WriteString(c, msg); err != nil {
		return err
	}
	buf := make([]byte, len(msg))
	if _, err := io.ReadFull(c, buf); err != nil {
		return err
	}
	if string(buf) != msg {
		return fmt.Errorf("echo: got %q, want %q", buf, msg)
	}
	return nil
}

func TestEnableAdvertisesExitRoutes(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	c := startControl(t)
	phone, _, _ := startNode(t, ctx, c.HTTPTestServer.URL, "phone")
	e := New(phone)
	if err := e.Enable(ctx); err != nil {
		t.Fatal(err)
	}
	lc, _ := phone.LocalClient()
	prefs, err := lc.GetPrefs(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(prefs.AdvertiseRoutes, tsaddr.ExitRoutes()) {
		t.Fatalf("AdvertiseRoutes = %v, want %v", prefs.AdvertiseRoutes, tsaddr.ExitRoutes())
	}
	if !e.Stats().Enabled {
		t.Fatal("Stats().Enabled = false after Enable")
	}

	if err := e.Disable(ctx); err != nil {
		t.Fatal(err)
	}
	prefs, err = lc.GetPrefs(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if len(prefs.AdvertiseRoutes) != 0 {
		t.Fatalf("AdvertiseRoutes after Disable = %v, want none", prefs.AdvertiseRoutes)
	}
	if e.Stats().Enabled {
		t.Fatal("Stats().Enabled = true after Disable")
	}
}

func TestForwardsTCPToInternet(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()
	p := setup(t, ctx)

	// 203.0.113.42 (TEST-NET-3) stands in for a host on the internet.
	const dst = "203.0.113.42:443"
	waitFor(t, 30*time.Second, func() error { return echoThrough(ctx, p.notte, dst, "hello via the phone") })

	if got := p.up.dialed(); len(got) == 0 || got[len(got)-1] != dst {
		t.Fatalf("exit node dialed %v, want %s", got, dst)
	}
	waitFor(t, 5*time.Second, func() error {
		st := p.exit.Stats()
		if st.Accepted == 0 || st.BytesIn == 0 || st.BytesOut == 0 {
			return fmt.Errorf("stats after a forwarded connection: %+v", st)
		}
		return nil
	})
}

func TestLANIsNotReachable(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()
	p := setup(t, ctx)

	// Wait until the exit route is in use, proven by a public destination.
	waitFor(t, 30*time.Second, func() error { return echoThrough(ctx, p.notte, "203.0.113.42:80", "ok") })
	before := len(p.up.dialed())

	// Tailscale leaves private ranges out of an exit node's default route,
	// so these never reach the phone; the fallback handler refuses them too.
	for _, dst := range []string{"192.168.1.1:80", "10.0.0.1:80", "169.254.169.254:80"} {
		if err := echoThrough(ctx, p.notte, dst, "lan"); err == nil {
			t.Errorf("connection to %s through the exit node succeeded", dst)
		}
	}
	if got := p.up.dialed(); len(got) != before {
		t.Fatalf("exit node dialed a LAN address: %v", got[before:])
	}
}

func TestRefusesOwnTailnetAddress(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()
	p := setup(t, ctx)
	st, err := p.phone.Up(ctx)
	if err != nil {
		t.Fatal(err)
	}
	phoneIP := st.TailscaleIPs[0]
	// No listener on the phone's own address: tsnet hands the flow to the
	// fallback handler, which must not turn it into a dial of localhost.
	if err := echoThrough(ctx, p.notte, netip.AddrPortFrom(phoneIP, 22).String(), "ssh?"); err == nil {
		t.Fatal("connection to the phone's tailnet address was forwarded")
	}
	if got := p.up.dialed(); len(got) != 0 {
		t.Fatalf("exit node dialed %v", got)
	}
	if p.exit.Stats().Refused == 0 {
		t.Fatal("Refused counter did not move")
	}
}

func TestDisableStopsForwarding(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()
	p := setup(t, ctx)
	waitFor(t, 30*time.Second, func() error { return echoThrough(ctx, p.notte, "203.0.113.42:80", "ok") })
	before := len(p.up.dialed())

	if err := p.exit.Disable(ctx); err != nil {
		t.Fatal(err)
	}
	if err := echoThrough(ctx, p.notte, "203.0.113.42:80", "after disable"); err == nil {
		t.Fatal("connection succeeded after Disable")
	}
	if got := p.up.dialed(); len(got) != before {
		t.Fatalf("exit node dialed after Disable: %v", got[before:])
	}
}

// Enable twice must register one fallback handler, so a single Disable
// removes forwarding. A later Enable resumes it.
func TestReEnableResumesForwarding(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 120*time.Second)
	defer cancel()
	p := setup(t, ctx)
	if err := p.exit.Enable(ctx); err != nil {
		t.Fatal(err)
	}
	waitFor(t, 30*time.Second, func() error { return echoThrough(ctx, p.notte, "203.0.113.42:80", "first") })

	if err := p.exit.Disable(ctx); err != nil {
		t.Fatal(err)
	}
	// Advertise the routes again without Enable: traffic reaches the phone,
	// and with no handler left tsnet must reset it rather than forward it.
	lc, err := p.phone.LocalClient()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := lc.EditPrefs(ctx, &ipn.MaskedPrefs{
		Prefs:              ipn.Prefs{AdvertiseRoutes: tsaddr.ExitRoutes()},
		AdvertiseRoutesSet: true,
	}); err != nil {
		t.Fatal(err)
	}
	before := len(p.up.dialed())
	for deadline := time.Now().Add(8 * time.Second); time.Now().Before(deadline); {
		if err := echoThrough(ctx, p.notte, "203.0.113.42:80", "after disable"); err == nil {
			t.Fatal("forwarded after one Disable following two Enables")
		}
		time.Sleep(250 * time.Millisecond)
	}
	if got := p.up.dialed(); len(got) != before {
		t.Fatalf("exit node dialed after Disable: %v", got[before:])
	}

	if err := p.exit.Enable(ctx); err != nil {
		t.Fatal(err)
	}
	if !p.exit.Stats().Enabled {
		t.Fatal("Stats().Enabled = false after re-Enable")
	}
	waitFor(t, 30*time.Second, func() error { return echoThrough(ctx, p.notte, "203.0.113.42:80", "again") })
}

// The in-app sample stops the node in the background and starts it again
// in the foreground with the same state directory. A non-ephemeral node
// must come back as the same node: same stable node ID, no new auth key,
// no new device in the tailnet, and peers that picked it by that ID are
// forwarded again. With Ephemeral set, the restarted server registers as a
// new node with a new ID and this test fails. testcontrol accepts any auth
// key, so the other half of that failure, Tailscale refusing the spent
// single-use key, only shows on a real tailnet.
func TestRestartKeepsNodeIdentity(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 120*time.Second)
	defer cancel()
	c := startControl(t)
	url := c.HTTPTestServer.URL
	dir := filepath.Join(t.TempDir(), "phone")
	up := newFakeUpstream(t)

	// start mirrors NotteExitNode.start with ephemeral: false. No Store:
	// state lives in dir, as it does in the app's stateDirectory.
	start := func(authKey string) (*tsnet.Server, *ExitNode, *ipnstate.Status) {
		t.Helper()
		s := &tsnet.Server{
			Dir:        dir,
			ControlURL: url,
			Hostname:   "phone",
			AuthKey:    authKey,
			Logf:       logger.Discard,
		}
		t.Cleanup(func() { s.Close() })
		st, err := s.Up(ctx)
		if err != nil {
			t.Fatal(err)
		}
		e := New(s)
		e.Dial = up.dial
		if err := e.Enable(ctx); err != nil {
			t.Fatal(err)
		}
		c.SetSubnetRoutes(st.Self.PublicKey, tsaddr.ExitRoutes())
		return s, e, st
	}

	phone, exit, first := start("tskey-auth-single-use")
	notte, _, _ := startNode(t, ctx, url, "notte")
	lc, err := notte.LocalClient()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := lc.EditPrefs(ctx, &ipn.MaskedPrefs{
		Prefs:         ipn.Prefs{ExitNodeID: first.Self.ID},
		ExitNodeIDSet: true,
	}); err != nil {
		t.Fatal(err)
	}
	waitFor(t, 30*time.Second, func() error { return echoThrough(ctx, notte, "203.0.113.42:443", "before") })

	// Background: NotteExitNode.stop withdraws the routes, then closes.
	if err := exit.Disable(ctx); err != nil {
		t.Fatal(err)
	}
	if err := phone.Close(); err != nil {
		t.Fatal(err)
	}
	nodes := c.NumNodes()

	// Foreground: a fresh server on the same directory, without a key.
	_, _, second := start("")
	if second.Self.ID != first.Self.ID {
		t.Fatalf("stable node ID after restart = %q, want %q", second.Self.ID, first.Self.ID)
	}
	if n := c.NumNodes(); n != nodes {
		t.Fatalf("control has %d nodes after restart, want %d", n, nodes)
	}
	// notte still names the old ID as its exit node and is forwarded again.
	waitFor(t, 30*time.Second, func() error { return echoThrough(ctx, notte, "203.0.113.42:443", "after") })
}
