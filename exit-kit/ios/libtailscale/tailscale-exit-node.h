
// Exit node support, added by exit-kit/ios/libtailscale.

// tailscale_set_exit_node turns exit node mode on (enable != 0) or off.
//
// On: forwards TCP connections that tailnet peers route through this node
// to their destination on the internet, then advertises the exit routes
// 0.0.0.0/0 and ::/0. Private, link-local, loopback and tailnet
// destinations are refused. UDP is not forwarded. The routes still need
// approval in the tailnet (admin console or an autoApprovers rule).
//
// Off: withdraws the routes, then stops forwarding new connections.
//
// The node must be started (tailscale_start or tailscale_up) first.
//
// Returns zero on success or -1 on error, call tailscale_errmsg for details.
extern int tailscale_set_exit_node(tailscale sd, int enable);

// tailscale_exit_node_stats_json writes the exit node counters as JSON to
// *json_out, a malloc'd NUL-terminated string the caller must free():
// {"enabled","active","accepted","refused","failed","bytesIn","bytesOut"}.
//
// Returns:
// 	0     - success, *json_out is set
// 	EBADF - sd is not a valid tailscale
// 	-1    - call tailscale_errmsg for details (*json_out is NULL)
extern int tailscale_exit_node_stats_json(tailscale sd, char** json_out);
