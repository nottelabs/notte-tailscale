package exitnode

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"golang.org/x/net/dns/dnsmessage"
	"tailscale.com/ipn"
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

const testAuthKey = "tskey-auth-exitnode-test"

func startControl(t *testing.T) (string, *testcontrol.Server) {
	t.Helper()
	netns.SetEnabled(false)
	t.Cleanup(func() { netns.SetEnabled(true) })
	derpMap := integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1")
	control := &testcontrol.Server{
		DERPMap:        derpMap,
		DNSConfig:      &tailcfg.DNSConfig{Proxied: true},
		MagicDNSDomain: "tail-scale.ts.net",
		RequireAuthKey: testAuthKey,
		Logf:           logger.Discard,
	}
	control.HTTPTestServer = httptest.NewUnstartedServer(control)
	control.HTTPTestServer.Start()
	t.Cleanup(control.HTTPTestServer.Close)
	return control.HTTPTestServer.URL, control
}

type recorder struct {
	mu  sync.Mutex
	all []Status
}

func (r *recorder) OnStatus(s *Status) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.all = append(r.all, *s)
}

func (r *recorder) waitFor(t *testing.T, what string, ok func(Status) bool) Status {
	t.Helper()
	deadline := time.Now().Add(30 * time.Second)
	for time.Now().Before(deadline) {
		r.mu.Lock()
		for _, s := range r.all {
			if ok(s) {
				r.mu.Unlock()
				return s
			}
		}
		r.mu.Unlock()
		time.Sleep(50 * time.Millisecond)
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	t.Fatalf("no status with %s; got %+v", what, r.all)
	return Status{}
}

// Tailscale never lets an exit node's peers reach the exit host's own LAN or
// private ranges, so the test needs real public destinations. It uses
// Cloudflare's 1.1.1.1 over TCP (HTTP) and UDP (DNS) and skips when this
// machine cannot reach it directly.
var (
	publicTCP = netip.MustParseAddrPort("1.1.1.1:80")
	publicUDP = netip.MustParseAddrPort("1.1.1.1:53")
)

func requireInternet(t *testing.T) {
	t.Helper()
	if testing.Short() {
		t.Skip("needs the internet; skipped in -short mode")
	}
	c, err := net.DialTimeout("tcp", publicTCP.String(), 5*time.Second)
	if err != nil {
		t.Skipf("no direct internet access (%v)", err)
	}
	c.Close()
}

// httpHead sends an HTTP request over c and returns the status line.
func httpHead(c net.Conn) (string, error) {
	if _, err := io.WriteString(c, "HEAD / HTTP/1.1\r\nHost: one.one.one.one\r\nConnection: close\r\n\r\n"); err != nil {
		return "", err
	}
	line, err := bufio.NewReader(c).ReadString('\n')
	if err != nil {
		return "", err
	}
	if !strings.HasPrefix(line, "HTTP/1.1 ") {
		return "", fmt.Errorf("unexpected HTTP response %q", line)
	}
	return strings.TrimSpace(line), nil
}

// dnsQuery sends a DNS query for example.com over c and checks the answer
// matches it.
func dnsQuery(c net.Conn) error {
	const id = 0x4e6f
	q, err := (&dnsmessage.Message{
		Header: dnsmessage.Header{ID: id, RecursionDesired: true},
		Questions: []dnsmessage.Question{{
			Name:  dnsmessage.MustNewName("example.com."),
			Type:  dnsmessage.TypeA,
			Class: dnsmessage.ClassINET,
		}},
	}).Pack()
	if err != nil {
		return err
	}
	if _, err := c.Write(q); err != nil {
		return err
	}
	buf := make([]byte, 1500)
	n, err := c.Read(buf)
	if err != nil {
		return err
	}
	var m dnsmessage.Message
	if err := m.Unpack(buf[:n]); err != nil {
		return err
	}
	if m.ID != id || !m.Response {
		return fmt.Errorf("unexpected DNS answer %+v", m.Header)
	}
	return nil
}

// startSession starts a tsnet node that stands in for a Notte session and
// sends its traffic through exitID.
func startSession(t *testing.T, ctx context.Context, controlURL string, exitID tailcfg.StableNodeID) *tsnet.Server {
	t.Helper()
	s := &tsnet.Server{
		Dir:        t.TempDir(),
		ControlURL: controlURL,
		Hostname:   "session",
		Store:      new(mem.Store),
		Ephemeral:  true,
		AuthKey:    testAuthKey,
		UserLogf:   logger.Discard,
	}
	if os.Getenv("EXITNODE_TEST_VERBOSE") != "" {
		s.Logf = func(f string, a ...any) { t.Logf("session: "+f, a...) }
	}
	t.Cleanup(func() { s.Close() })
	if _, err := s.Up(ctx); err != nil {
		t.Fatal(err)
	}
	lc, err := s.LocalClient()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := lc.EditPrefs(ctx, &ipn.MaskedPrefs{
		Prefs:         ipn.Prefs{ExitNodeID: exitID},
		ExitNodeIDSet: true,
	}); err != nil {
		t.Fatal(err)
	}
	// Any dial that skips the exit node fails, so a working dial proves the
	// traffic went through it.
	s.Sys().Dialer.Get().SetSystemDialerForTest(func(ctx context.Context, network, addr string) (net.Conn, error) {
		return nil, fmt.Errorf("session dialed %s %s from the host, not through the exit node", network, addr)
	})
	return s
}

func viaSession(ctx context.Context, s *tsnet.Server, network string, dst netip.AddrPort, f func(net.Conn) error) error {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	c, err := s.Dial(ctx, network, dst.String())
	if err != nil {
		return err
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(4 * time.Second))
	return f(c)
}

// retry runs f until it succeeds: the session learns the exit node's routes
// a moment after the prefs change.
func retry(t *testing.T, what string, f func() error) {
	t.Helper()
	var err error
	for range 12 {
		if err = f(); err == nil {
			return
		}
		time.Sleep(250 * time.Millisecond)
	}
	t.Fatalf("%s: %v", what, err)
}

func TestExitNode(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	controlURL, control := startControl(t)
	requireInternet(t)

	stateDir := filepath.Join(t.TempDir(), "exit")
	node := NewNode(stateDir, "phone")
	node.SetControlURL(controlURL)
	node.SetVerbose(os.Getenv("EXITNODE_TEST_VERBOSE") != "")
	var allow atomic.Bool
	allow.Store(true)
	node.allowDst = func(a netip.Addr) bool { return allow.Load() && allowPublicDestination(a) }

	if err := node.Start("", nil); err == nil {
		t.Fatal("Start with no key and no state succeeded; want an error")
	}

	rec := &recorder{}
	if err := node.Start(testAuthKey, rec); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { node.Stop() })
	if !node.HasState() {
		t.Fatal("HasState is false after joining")
	}
	running := rec.waitFor(t, "state Running and a node ID", func(s Status) bool {
		return s.State == StateRunning && s.NodeID != ""
	})

	// The node advertised exit routes; approve them the way the tailnet
	// policy's autoApprovers would.
	nodeKey := selfKey(t, ctx, node)
	if got := control.Node(nodeKey).Hostinfo.RoutableIPs().AsSlice(); !hasExitRoutes(got) {
		t.Fatalf("node advertised %v; want both exit routes", got)
	}
	control.SetSubnetRoutes(nodeKey, tsaddr.ExitRoutes())
	rec.waitFor(t, "exit routes approved", func(s Status) bool { return s.ExitApproved })

	session := startSession(t, ctx, controlURL, tailcfg.StableNodeID(running.NodeID))

	retry(t, "TCP through the exit node", func() error {
		return viaSession(ctx, session, "tcp", publicTCP, func(c net.Conn) error {
			status, err := httpHead(c)
			t.Logf("HTTP through the exit node: %s", status)
			return err
		})
	})
	retry(t, "UDP through the exit node", func() error {
		return viaSession(ctx, session, "udp", publicUDP, dnsQuery)
	})

	allow.Store(false)
	if err := viaSession(ctx, session, "tcp", publicTCP, func(c net.Conn) error {
		_, err := httpHead(c)
		return err
	}); err == nil {
		t.Fatal("TCP to a refused destination succeeded")
	}
	allow.Store(true)

	// Stop keeps the identity: a restart needs no key and keeps the node ID.
	if err := node.Stop(); err != nil {
		t.Fatal(err)
	}
	if got := node.Current().State; got != StateStopped {
		t.Fatalf("state after Stop = %q; want %q", got, StateStopped)
	}
	// testcontrol asks for the auth key on every registration; Tailscale's
	// coordination server does not ask a node that already has a node key.
	control.RequireAuthKey = ""
	rec2 := &recorder{}
	if err := node.Start("", rec2); err != nil {
		t.Fatalf("restart without a key: %v", err)
	}
	again := rec2.waitFor(t, "state Running after restart", func(s Status) bool {
		return s.State == StateRunning && s.NodeID != ""
	})
	if again.NodeID != running.NodeID {
		t.Fatalf("node ID changed across restart: %q, then %q", running.NodeID, again.NodeID)
	}
	retry(t, "TCP after restart", func() error {
		return viaSession(ctx, session, "tcp", publicTCP, func(c net.Conn) error {
			_, err := httpHead(c)
			return err
		})
	})

	// Leave while stopped connects briefly, logs out and deletes the identity.
	if err := node.Stop(); err != nil {
		t.Fatal(err)
	}
	if err := node.Leave(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(stateDir); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("state directory still exists after Leave: %v", err)
	}
	if node.HasState() {
		t.Fatal("HasState is true after Leave")
	}
	if err := node.Start("", nil); err == nil {
		t.Fatal("Start without a key after Leave succeeded; want an error")
	}
}

func TestLeaveWhileRunning(t *testing.T) {
	controlURL, _ := startControl(t)
	stateDir := filepath.Join(t.TempDir(), "exit")
	node := NewNode(stateDir, "phone")
	node.SetControlURL(controlURL)
	if err := node.Start(testAuthKey, nil); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { node.Stop() })
	if err := node.Leave(); err != nil {
		t.Fatal(err)
	}
	if got := node.Current().State; got != StateStopped {
		t.Fatalf("state after Leave = %q; want %q", got, StateStopped)
	}
	if _, err := os.Stat(stateDir); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("state directory still exists after Leave: %v", err)
	}
}

func selfKey(t *testing.T, ctx context.Context, n *Node) key.NodePublic {
	t.Helper()
	n.mu.Lock()
	srv := n.srv
	n.mu.Unlock()
	lc, err := srv.LocalClient()
	if err != nil {
		t.Fatal(err)
	}
	st, err := lc.StatusWithoutPeers(ctx)
	if err != nil {
		t.Fatal(err)
	}
	return st.Self.PublicKey
}
