// C entry points for the exit node functions in exitnode_shim.go.
// scripts/build-tailscalekit.sh appends this file to libtailscale's tailscale.c.

#include "tailscale.h"

extern int TsnetSetExitNode(int sd, int enable);
extern int TsnetExitNodeStatsJSON(int sd, char** json_out);

int tailscale_set_exit_node(tailscale sd, int enable) {
	return TsnetSetExitNode(sd, enable);
}

int tailscale_exit_node_stats_json(tailscale sd, char** json_out) {
	return TsnetExitNodeStatsJSON(sd, json_out);
}
