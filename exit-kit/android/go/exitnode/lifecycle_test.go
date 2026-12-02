package exitnode

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"tailscale.com/net/tsaddr"
	"tailscale.com/tailcfg"
)

// These tests cover how Node starts, fails and reports status. They use the
// in-process control server only and need no internet.

// A wrong auth key fails Start with an error, reports StateError, and leaves
// the node free to start again with the right key.
func TestStartWithWrongKeyFailsAndCanRetry(t *testing.T) {
	controlURL, _ := startControl(t)
	node := NewNode(filepath.Join(t.TempDir(), "exit"), "phone")
	node.SetControlURL(controlURL)

	rec := &recorder{}
	err := node.Start("tskey-auth-wrong", rec)
	if err == nil {
		node.Stop()
		t.Fatal("Start with a wrong key succeeded")
	}
	if !strings.Contains(err.Error(), "joining the tailnet") {
		t.Errorf("error = %q; want it to say joining the tailnet failed", err)
	}
	cur := node.Current()
	if cur.State != StateError || cur.Error == "" {
		t.Fatalf("status after a failed start = %+v; want StateError with a message", cur)
	}
	rec.waitFor(t, "StateError reported to the listener", func(s Status) bool { return s.State == StateError })

	if err := node.Start(testAuthKey, nil); err != nil {
		t.Fatalf("Start with the right key after a failed start: %v", err)
	}
	t.Cleanup(func() { node.Stop() })
}

func TestStartTwiceIsRefused(t *testing.T) {
	controlURL, _ := startControl(t)
	node := NewNode(filepath.Join(t.TempDir(), "exit"), "phone")
	node.SetControlURL(controlURL)
	if err := node.Start(testAuthKey, nil); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { node.Stop() })
	if err := node.Start(testAuthKey, nil); err == nil || !strings.Contains(err.Error(), "already started") {
		t.Fatalf("second Start = %v; want an already started error", err)
	}
}

func TestStopBeforeStartIsANoOp(t *testing.T) {
	node := NewNode(t.TempDir(), "phone")
	if err := node.Stop(); err != nil {
		t.Fatalf("Stop before Start = %v", err)
	}
	if got := node.Current(); *got != (Status{}) {
		t.Fatalf("status after Stop before Start = %+v; want none", got)
	}
}

func TestCancelPendingStart(t *testing.T) {
	requested := make(chan struct{})
	var once sync.Once
	control := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		once.Do(func() { close(requested) })
		select {
		case <-r.Context().Done():
		case <-t.Context().Done():
		}
	}))
	t.Cleanup(control.Close)

	node := NewNode(filepath.Join(t.TempDir(), "exit"), "phone")
	node.SetControlURL(control.URL)
	finished := make(chan error, 1)
	go func() { finished <- node.Start(testAuthKey, nil) }()
	t.Cleanup(node.CancelStart)

	select {
	case <-requested:
	case <-time.After(5 * time.Second):
		node.CancelStart()
		t.Fatal("node did not contact the coordination server")
	}
	node.CancelStart()
	select {
	case err := <-finished:
		if !errors.Is(err, context.Canceled) {
			t.Fatalf("Start returned %v after cancellation, want context.Canceled", err)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("Start did not return after cancellation")
	}
	if status := node.Current(); status.State != StateStopped || status.Error != "" {
		t.Fatalf("status after canceling Start = %+v, want Stopped with no error", status)
	}
	if node.HasState() {
		t.Fatal("an enrollment canceled before login must still require an auth key")
	}
}

// A running node is not reported as usable until the tailnet approves its
// exit routes, and Stop keeps its node ID in the last status.
func TestExitApprovedOnlyAfterApproval(t *testing.T) {
	controlURL, control := startControl(t)
	node := NewNode(filepath.Join(t.TempDir(), "exit"), "phone")
	node.SetControlURL(controlURL)
	rec := &recorder{}
	if err := node.Start(testAuthKey, rec); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { node.Stop() })
	running := rec.waitFor(t, "state Running and a node ID", func(s Status) bool {
		return s.State == StateRunning && s.NodeID != "" && s.Online
	})
	if running.ExitApproved {
		t.Fatal("ExitApproved before the routes were approved")
	}
	// Give the control server a moment: the routes are advertised, not approved.
	time.Sleep(time.Second)
	if node.Current().ExitApproved {
		t.Fatal("ExitApproved without approval")
	}

	// Hosted Tailscale supplies approved default routes in AllowedIPs
	// without marking the node as a primary subnet router.
	nodeKey := selfKey(t, t.Context(), node)
	update, err := control.MapResponse(&tailcfg.MapRequest{NodeKey: nodeKey})
	if err != nil {
		t.Fatal(err)
	}
	if update == nil || update.Node == nil {
		t.Fatal("control server returned no self node")
	}
	update.Node.AllowedIPs = append(update.Node.AllowedIPs, tsaddr.ExitRoutes()...)
	if !control.AddRawMapResponse(nodeKey, update) {
		t.Fatal("could not deliver exit route approval")
	}
	rec.waitFor(t, "exit routes approved", func(s Status) bool { return s.ExitApproved && s.NodeID == running.NodeID })

	if err := node.Stop(); err != nil {
		t.Fatal(err)
	}
	if cur := node.Current(); cur.State != StateStopped || cur.NodeID != running.NodeID {
		t.Fatalf("status after Stop = %+v; want Stopped with node ID %s", cur, running.NodeID)
	}
}

// Most network map updates change nothing the app shows; the listener must
// not hear about them.
func TestReportIfChangedSkipsDuplicates(t *testing.T) {
	node := NewNode(t.TempDir(), "phone")
	rec := &recorder{}
	node.listener = rec
	running := Status{State: StateRunning, NodeID: "n1", Hostname: "phone", Online: true}
	node.reportIfChanged(running)
	node.reportIfChanged(running)
	node.reportIfChanged(running)
	approved := running
	approved.ExitApproved = true
	node.reportIfChanged(approved)
	node.reportIfChanged(approved)

	rec.mu.Lock()
	defer rec.mu.Unlock()
	if len(rec.all) != 2 || rec.all[0] != running || rec.all[1] != approved {
		t.Fatalf("listener got %+v; want running, then approved", rec.all)
	}
}
