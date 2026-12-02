// Exit node support for libtailscale.
//
// scripts/build-tailscalekit.sh copies this file into a
// pinned libtailscale checkout, next to tailscale.go, and appends
// exitnode_shim.c to tailscale.c, so both build into the
// same c-archive. They add two C functions; see tailscale-exit-node.h.

package main

//#include "errno.h"
import "C"

import (
	"context"
	"encoding/json"
	"errors"
	"sync"
	"time"

	"github.com/nottelabs/notte-tailscale/exit-kit/ios/go/exitnode"
)

var exitNodes struct {
	mu sync.Mutex
	m  map[C.int]*exitnode.ExitNode
}

//export TsnetSetExitNode
func TsnetSetExitNode(sd C.int, enable C.int) C.int {
	s := getServer(sd)
	if s == nil {
		return C.EBADF
	}
	if !s.started {
		return s.recErr(errors.New("libtailscale: start the node before enabling the exit node"))
	}

	exitNodes.mu.Lock()
	if exitNodes.m == nil {
		exitNodes.m = map[C.int]*exitnode.ExitNode{}
	}
	e := exitNodes.m[sd]
	if e == nil {
		e = exitnode.New(s.s)
		exitNodes.m[sd] = e
	}
	exitNodes.mu.Unlock()

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if enable != 0 {
		return s.recErr(e.Enable(ctx))
	}
	return s.recErr(e.Disable(ctx))
}

//export TsnetExitNodeStatsJSON
func TsnetExitNodeStatsJSON(sd C.int, jsonOut **C.char) C.int {
	if jsonOut == nil {
		panic("exit_node_stats_json passed nil json_out")
	}
	*jsonOut = nil
	s := getServer(sd)

	exitNodes.mu.Lock()
	e := exitNodes.m[sd]
	if s == nil && e != nil {
		// tailscale_close dropped the server; forget its exit node too.
		delete(exitNodes.m, sd)
	}
	exitNodes.mu.Unlock()

	if s == nil {
		return C.EBADF
	}
	var st exitnode.Stats
	if e != nil {
		st = e.Stats()
	}
	b, err := json.Marshal(st)
	if err != nil {
		return s.recErr(err)
	}
	*jsonOut = C.CString(string(b))
	return 0
}
