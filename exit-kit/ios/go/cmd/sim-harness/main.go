// Command sim-harness tests the iOS sample app's exit node on the iOS
// Simulator without a real tailnet.
//
// It runs Tailscale's test coordination server, DERP relay and STUN server
// on 127.0.0.1 (the Simulator shares the Mac's network), so the sample app
// can join with a local auth key. It then:
//
//  1. waits for the app's node to advertise 0.0.0.0/0 and ::/0,
//  2. approves them, as an admin or autoApprovers rule would on a real tailnet,
//  3. starts its own node ("notte-harness") that selects the app's node as
//     its exit node and dials only through tsnet, and
//  4. fetches each -url through the exit node and prints the result.
//
// Usage:
//
//	go run ./cmd/sim-harness -exit-hostname notte-exit-sim
//
// then start the sample app with the control URL and auth key it prints.
package main

import (
	"context"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"os/signal"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"tailscale.com/ipn"
	"tailscale.com/ipn/store/mem"
	"tailscale.com/net/netns"
	"tailscale.com/net/tsaddr"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/logger"
)

func main() {
	listen := flag.String("listen", "127.0.0.1:8977", "address for the test coordination server")
	authKey := flag.String("authkey", "tskey-auth-local-simulator", "auth key the coordination server accepts")
	allowKeyless := flag.Bool("allow-keyless-restarts", false, "let previously enrolled test nodes reconnect without an auth key")
	exitHostname := flag.String("exit-hostname", "notte-exit-sim", "hostname of the app's node")
	urls := flag.String("url", "https://example.com/,https://www.cloudflare.com/cdn-cgi/trace", "comma-separated URLs to fetch through the exit node")
	repeat := flag.Duration("repeat", 0, "if set, fetch the URLs again at this interval until interrupted")
	resolve := flag.String("resolve", "exit", `where to resolve hostnames: "exit" (through the exit node, as Tailscale clients do) or "local"`)
	verbose := flag.Bool("v", false, "print Tailscale logs")
	flag.Parse()

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()

	logf := logger.Discard
	if *verbose {
		logf = log.Printf
	}

	// The coordination server and relay listen on loopback; don't bind
	// their sockets to the default interface.
	netns.SetEnabled(false)

	tb := &fakeTB{}
	defer tb.cleanup()
	derpMap := integration.RunDERPAndSTUN(tb, logf, "127.0.0.1")
	control := &testcontrol.Server{
		DERPMap: derpMap,
		// No global nameservers, like a tailnet with default DNS settings.
		// The exit node answers its peers' DNS queries with the device's
		// own resolver (ios/libtailscale/tailscale-patches).
		DNSConfig:      &tailcfg.DNSConfig{Proxied: true},
		MagicDNSDomain: "sim.ts.net",
		Logf:           logf,
	}
	// Test control otherwise checks the key on every registration, including
	// reconnects with a saved node key. The harness only uses test credentials.
	if !*allowKeyless {
		control.RequireAuthKey = *authKey
	}
	ln, err := net.Listen("tcp", *listen)
	if err != nil {
		log.Fatal(err)
	}
	control.HTTPTestServer = httptest.NewUnstartedServer(control)
	control.HTTPTestServer.Listener.Close()
	control.HTTPTestServer.Listener = ln
	control.HTTPTestServer.Start()
	defer control.HTTPTestServer.Close()
	controlURL := control.HTTPTestServer.URL

	fmt.Printf("control URL: %s\nauth key:    %s\n", controlURL, *authKey)
	fmt.Printf("waiting for %q to advertise exit routes...\n", *exitHostname)

	exitNode, err := waitForExitNode(ctx, control, *exitHostname)
	if err != nil {
		log.Fatal(err)
	}
	fmt.Printf("%s advertised %v (stable ID %s, tailnet IPs %v)\n",
		*exitHostname, exitNode.Hostinfo.RoutableIPs().AsSlice(), exitNode.StableID, exitNode.Addresses)
	control.SetSubnetRoutes(exitNode.Key, tsaddr.ExitRoutes())
	fmt.Println("approved the exit routes")

	dir, err := os.MkdirTemp("", "notte-harness")
	if err != nil {
		log.Fatal(err)
	}
	defer os.RemoveAll(dir)
	notte := &tsnet.Server{
		Dir:        filepath.Join(dir, "state"),
		ControlURL: controlURL,
		AuthKey:    *authKey,
		Hostname:   "notte-harness",
		Store:      new(mem.Store),
		Ephemeral:  true,
		Logf:       logf,
	}
	defer notte.Close()
	if _, err := notte.Up(ctx); err != nil {
		log.Fatal(err)
	}
	lc, err := notte.LocalClient()
	if err != nil {
		log.Fatal(err)
	}
	if _, err := lc.EditPrefs(ctx, &ipn.MaskedPrefs{
		Prefs:         ipn.Prefs{ExitNodeID: exitNode.StableID},
		ExitNodeIDSet: true,
	}); err != nil {
		log.Fatal(err)
	}
	// Wait until Tailscale reports the exit node as selected. (The test
	// coordination server does not report peers' online state, so this
	// checks the ID only.)
	for {
		st, err := lc.Status(ctx)
		if err != nil {
			log.Fatal(err)
		}
		if es := st.ExitNodeStatus; es != nil && es.ID == exitNode.StableID {
			break
		}
		select {
		case <-ctx.Done():
			log.Fatal(ctx.Err())
		case <-time.After(500 * time.Millisecond):
		}
	}
	fmt.Printf("notte-harness selected %s as its exit node\n", exitNode.StableID)

	client := &http.Client{
		Timeout: 30 * time.Second,
		Transport: &http.Transport{
			DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
				if *resolve == "local" {
					host, port, err := net.SplitHostPort(addr)
					if err != nil {
						return nil, err
					}
					ips, err := net.DefaultResolver.LookupNetIP(ctx, "ip4", host)
					if err != nil {
						return nil, err
					}
					addr = netip.AddrPortFrom(ips[0], mustPort(port)).String()
				}
				return notte.Dial(ctx, network, addr)
			},
		},
	}

	for {
		ok := true
		for _, u := range strings.Split(*urls, ",") {
			if err := fetch(ctx, client, u); err != nil {
				ok = false
				fmt.Printf("FAIL %s: %v\n", u, err)
			}
		}
		if *repeat == 0 {
			if !ok {
				os.Exit(1)
			}
			return
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(*repeat):
		}
	}
}

func waitForExitNode(ctx context.Context, c *testcontrol.Server, hostname string) (*tailcfg.Node, error) {
	for {
		for _, n := range c.AllNodes() {
			if !n.Hostinfo.Valid() || n.Hostinfo.Hostname() != hostname {
				continue
			}
			routes := n.Hostinfo.RoutableIPs().AsSlice()
			if slices.Contains(routes, tsaddr.AllIPv4()) && slices.Contains(routes, tsaddr.AllIPv6()) {
				return n, nil
			}
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(500 * time.Millisecond):
		}
	}
}

func fetch(ctx context.Context, client *http.Client, url string) error {
	start := time.Now()
	req, err := http.NewRequestWithContext(ctx, "GET", url, nil)
	if err != nil {
		return err
	}
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return err
	}
	fmt.Printf("OK   %s: %s, %d bytes in %v via the exit node\n", url, resp.Status, len(body), time.Since(start).Round(time.Millisecond))
	if strings.Contains(url, "/cdn-cgi/trace") {
		for _, line := range strings.Split(string(body), "\n") {
			if strings.HasPrefix(line, "ip=") || strings.HasPrefix(line, "loc=") {
				fmt.Printf("       %s\n", line)
			}
		}
	}
	return nil
}

func mustPort(s string) uint16 {
	var p uint16
	if _, err := fmt.Sscan(s, &p); err != nil {
		log.Fatalf("bad port %q", s)
	}
	return p
}

// fakeTB lets integration.RunDERPAndSTUN run outside a test.
type fakeTB struct {
	testing.TB
	cleanups []func()
}

func (t *fakeTB) Helper()                           {}
func (t *fakeTB) Cleanup(f func())                  { t.cleanups = append(t.cleanups, f) }
func (t *fakeTB) Logf(format string, args ...any)   { log.Printf(format, args...) }
func (t *fakeTB) Fatal(args ...any)                 { log.Fatal(args...) }
func (t *fakeTB) Fatalf(format string, args ...any) { log.Fatalf(format, args...) }
func (t *fakeTB) Errorf(format string, args ...any) { log.Printf(format, args...) }
func (t *fakeTB) Failed() bool                      { return false }
func (t *fakeTB) Name() string                      { return "sim-harness" }
func (t *fakeTB) TempDir() string {
	d, err := os.MkdirTemp("", "sim-harness")
	if err != nil {
		log.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(d) })
	return d
}

func (t *fakeTB) cleanup() {
	for i := len(t.cleanups) - 1; i >= 0; i-- {
		t.cleanups[i]()
	}
}
