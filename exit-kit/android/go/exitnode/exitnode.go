// Package exitnode runs a Tailscale exit node inside an Android app.
//
// It is bound to Java and Kotlin with gomobile (see ../build-aar.sh). The node
// is a userspace tsnet server: it needs no VpnService and no root. Traffic that
// Notte sessions send through it is forwarded by Tailscale's userspace network
// stack to the public internet from the phone's own connection.
//
// Only types gomobile can bind are exported: strings, bools, ints, errors,
// pointers to structs with such fields, and interfaces with such methods.
package exitnode

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net/netip"
	"os"
	"path/filepath"
	"sync"
	"time"

	"tailscale.com/client/local"
	"tailscale.com/ipn"
	"tailscale.com/net/tsaddr"
	"tailscale.com/tsnet"
)

// Backend states reported in Status.State.
const (
	StateStarting  = "Starting"
	StateRunning   = "Running"
	StateNeedsAuth = "NeedsAuth"
	StateStopped   = "Stopped"
	StateError     = "Error"
)

// startTimeout bounds how long Start waits for the node to join the tailnet.
const startTimeout = 90 * time.Second

// Status is what the node reports to the app after each change.
type Status struct {
	// State is one of the State* constants.
	State string
	// NodeID is the node's stable Tailscale node ID, such as
	// "nAbCd1EfGh11CNTRL". Notte sessions name it as their exit_node.
	// Empty until the node has joined.
	NodeID string
	// Hostname is the node's name in the tailnet.
	Hostname string
	// Online reports whether the coordination server sees the node online.
	Online bool
	// ExitApproved reports whether the tailnet approved the node's exit
	// routes. Sessions can only use the node once this is true.
	ExitApproved bool
	// Error describes the last failure, if any.
	Error string
}

// StatusListener receives status updates. Kotlin implements it.
// OnStatus is called from a Go goroutine, never from the Android main thread.
type StatusListener interface {
	OnStatus(s *Status)
}

// Node is one exit node. Create it with NewNode.
type Node struct {
	stateDir string
	hostname string

	mu         sync.Mutex
	controlURL string
	verbose    bool
	srv        *tsnet.Server
	cancel     context.CancelFunc
	watchDone  chan struct{}
	listener   StatusListener
	last       Status

	// allowDst decides which destinations the node forwards to. Tests
	// replace it; the app always uses allowPublicDestination.
	allowDst func(netip.Addr) bool
}

// NewNode returns a node that keeps its identity in stateDir (use the app's
// private files directory) and presents hostname to the tailnet.
func NewNode(stateDir, hostname string) *Node {
	return &Node{stateDir: stateDir, hostname: hostname, allowDst: allowPublicDestination}
}

// SetControlURL points the node at another coordination server, such as a
// headscale instance. Empty means Tailscale's.
func (n *Node) SetControlURL(url string) {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.controlURL = url
}

// SetVerbose sends Tailscale's backend logs to the Android log.
func (n *Node) SetVerbose(v bool) {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.verbose = v
}

// HasState reports whether the node has joined before, so it can start again
// without an auth key.
func (n *Node) HasState() bool {
	_, err := os.Stat(filepath.Join(n.stateDir, "tailscaled.state"))
	return err == nil
}

// Start joins the tailnet and advertises the node as an exit node.
//
// authKey is needed only the first time, when HasState is false. Pass the
// one-time, pre-approved key your backend obtained; once the node has joined,
// its identity lives in stateDir and the key is no longer used. Pass "" on
// later starts.
//
// Start blocks until the node runs or fails, so call it off the main thread.
// listener may be nil.
func (n *Node) Start(authKey string, listener StatusListener) error {
	n.mu.Lock()
	if n.srv != nil {
		n.mu.Unlock()
		return errors.New("exitnode: already started")
	}
	if authKey == "" && !n.HasState() {
		n.mu.Unlock()
		return errors.New("exitnode: the first start needs an auth key")
	}
	if err := os.MkdirAll(n.stateDir, 0o700); err != nil {
		n.mu.Unlock()
		return fmt.Errorf("exitnode: creating state directory: %w", err)
	}
	srv := &tsnet.Server{
		Dir:        n.stateDir,
		Hostname:   n.hostname,
		AuthKey:    authKey,
		ControlURL: n.controlURL,
		UserLogf:   log.Printf,
	}
	if n.verbose {
		srv.Logf = log.Printf
	}
	n.srv = srv
	n.listener = listener
	n.last = Status{State: StateStarting, Hostname: n.hostname}
	n.mu.Unlock()
	n.report(n.last)

	err := n.start(srv)
	if err != nil {
		n.mu.Lock()
		n.srv = nil
		n.mu.Unlock()
		srv.Close()
		n.report(Status{State: StateError, Hostname: n.hostname, Error: err.Error()})
		return err
	}
	return nil
}

func (n *Node) start(srv *tsnet.Server) error {
	if err := srv.Start(); err != nil {
		return fmt.Errorf("exitnode: starting: %w", err)
	}
	// Install forwarding right after Start, before Up. The connection to the
	// coordination server has only just begun, so no peer has the node's
	// keys yet and no flow reads the handlers while they change. tsnet has
	// no hook to set them before Start.
	if err := enableExitForwarding(srv, n.allowDst); err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), startTimeout)
	defer cancel()
	if _, err := srv.Up(ctx); err != nil {
		return fmt.Errorf("exitnode: joining the tailnet: %w", err)
	}
	lc, err := srv.LocalClient()
	if err != nil {
		return fmt.Errorf("exitnode: %w", err)
	}
	if err := advertiseExit(ctx, lc); err != nil {
		return err
	}
	watchCtx, watchCancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	n.mu.Lock()
	n.cancel = watchCancel
	n.watchDone = done
	n.mu.Unlock()
	go func() {
		defer close(done)
		n.watch(watchCtx, lc)
	}()
	return nil
}

// advertiseExit advertises 0.0.0.0/0 and ::/0. The tailnet approves them
// automatically when its policy lists the node's tag in autoApprovers.exitNode.
func advertiseExit(ctx context.Context, lc *local.Client) error {
	_, err := lc.EditPrefs(ctx, &ipn.MaskedPrefs{
		Prefs:              ipn.Prefs{AdvertiseRoutes: tsaddr.ExitRoutes()},
		AdvertiseRoutesSet: true,
	})
	if err != nil {
		return fmt.Errorf("exitnode: advertising exit routes: %w", err)
	}
	return nil
}

// watch reports a status after every backend change until ctx ends.
func (n *Node) watch(ctx context.Context, lc *local.Client) {
	for ctx.Err() == nil {
		w, err := lc.WatchIPNBus(ctx, ipn.NotifyInitialState)
		if err != nil {
			if ctx.Err() == nil {
				n.report(n.withError(err))
			}
			select {
			case <-ctx.Done():
			case <-time.After(5 * time.Second):
			}
			continue
		}
		for {
			if _, err := w.Next(); err != nil {
				w.Close()
				break
			}
			n.refresh(ctx, lc)
		}
	}
}

func (n *Node) refresh(ctx context.Context, lc *local.Client) {
	st, err := lc.StatusWithoutPeers(ctx)
	if err != nil {
		if ctx.Err() == nil {
			n.report(n.withError(err))
		}
		return
	}
	s := Status{State: StateStarting, Hostname: n.hostname}
	switch st.BackendState {
	case ipn.Running.String():
		s.State = StateRunning
	case ipn.NeedsLogin.String(), ipn.NeedsMachineAuth.String():
		s.State = StateNeedsAuth
	case ipn.Stopped.String():
		s.State = StateStopped
	}
	if st.Self != nil {
		s.NodeID = string(st.Self.ID)
		s.Online = st.Self.Online
		if st.Self.HostName != "" {
			s.Hostname = st.Self.HostName
		}
		if st.Self.PrimaryRoutes != nil {
			s.ExitApproved = hasExitRoutes(st.Self.PrimaryRoutes.AsSlice())
		}
	}
	n.reportIfChanged(s)
}

func (n *Node) withError(err error) Status {
	n.mu.Lock()
	s := n.last
	n.mu.Unlock()
	s.Error = err.Error()
	return s
}

func (n *Node) report(s Status) {
	n.mu.Lock()
	n.last = s
	l := n.listener
	n.mu.Unlock()
	if l != nil {
		c := s
		l.OnStatus(&c)
	}
}

// reportIfChanged reports s unless it equals the last status. Every peer that
// joins or leaves changes the network map, so most notifications change
// nothing the app shows.
func (n *Node) reportIfChanged(s Status) {
	n.mu.Lock()
	same := n.last == s
	n.mu.Unlock()
	if !same {
		n.report(s)
	}
}

// Current returns the last reported status.
func (n *Node) Current() *Status {
	n.mu.Lock()
	defer n.mu.Unlock()
	c := n.last
	return &c
}

// Stop disconnects the node and keeps its identity, so a later Start needs
// no auth key and keeps the same node ID.
func (n *Node) Stop() error {
	n.mu.Lock()
	srv, cancel, done := n.srv, n.cancel, n.watchDone
	n.srv, n.cancel, n.watchDone = nil, nil, nil
	n.mu.Unlock()
	if srv == nil {
		return nil
	}
	if cancel != nil {
		cancel()
	}
	err := srv.Close()
	if done != nil {
		<-done
	}
	n.report(Status{State: StateStopped, Hostname: n.hostname, NodeID: n.Current().NodeID})
	return err
}

// leaveTimeout bounds how long Leave waits to reach the coordination server.
const leaveTimeout = 30 * time.Second

// Leave logs the node out of the tailnet and deletes its identity. Call it
// when the user withdraws consent. A later Start needs a new auth key and
// gets a new node ID.
//
// When the node is stopped, Leave connects briefly to log out, without
// forwarding any traffic. If the phone is offline, the logout fails, the
// identity is still deleted, and the device stays listed in the tailnet until
// your backend deletes it through the Tailscale API.
func (n *Node) Leave() error {
	n.mu.Lock()
	srv := n.srv
	n.mu.Unlock()

	ctx, cancel := context.WithTimeout(context.Background(), leaveTimeout)
	defer cancel()
	var logoutErr error
	switch {
	case srv != nil:
		logoutErr = logout(ctx, srv)
	case n.HasState():
		n.mu.Lock()
		tmp := &tsnet.Server{
			Dir:        n.stateDir,
			Hostname:   n.hostname,
			ControlURL: n.controlURL,
			UserLogf:   log.Printf,
		}
		n.mu.Unlock()
		if _, err := tmp.Up(ctx); err != nil {
			logoutErr = fmt.Errorf("exitnode: connecting to log out: %w", err)
		} else {
			logoutErr = logout(ctx, tmp)
		}
		tmp.Close()
	}
	stopErr := n.Stop()
	rmErr := os.RemoveAll(n.stateDir)
	n.report(Status{State: StateStopped, Hostname: n.hostname})
	return errors.Join(logoutErr, stopErr, rmErr)
}

func logout(ctx context.Context, srv *tsnet.Server) error {
	lc, err := srv.LocalClient()
	if err != nil {
		return fmt.Errorf("exitnode: %w", err)
	}
	if err := lc.Logout(ctx); err != nil {
		return fmt.Errorf("exitnode: logging out: %w", err)
	}
	return nil
}
