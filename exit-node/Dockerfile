# Tailscale exit node for Notte browser sessions.
# The official image with defaults for an exit node: kernel networking,
# persistent state, and the exit tag. Configuration stays in environment
# variables, see https://tailscale.com/docs/features/containers/docker/docker-params
#
# The base image is pinned by tag and digest. To update it, see "Updating
# Tailscale" in README.md.
FROM tailscale/tailscale:v1.104.7@sha256:72c1e19e0aedca96b8533bbb0b4368564410ff20b17e53b804eb6c1f04a31be4

LABEL org.opencontainers.image.title="notte-tailscale-exit-node" \
      org.opencontainers.image.description="Tailscale exit node for Notte browser sessions" \
      org.opencontainers.image.source="https://github.com/nottelabs/notte-tailscale" \
      org.opencontainers.image.url="https://github.com/nottelabs/notte-tailscale/tree/main/exit-node" \
      org.opencontainers.image.licenses="MIT" \
      org.opencontainers.image.vendor="Notte"

# Kernel networking: an exit node forwards packets, which userspace mode
# cannot do for other devices. Needs /dev/net/tun and NET_ADMIN.
ENV TS_USERSPACE=false
# Keep the node identity across restarts, so the stable node ID you give
# Notte does not change. Mount a volume here.
ENV TS_STATE_DIR=/var/lib/tailscale
# Log in only when there is no saved state yet. Later starts run from the
# saved state and need no auth key.
ENV TS_AUTH_ONCE=true
# Fixed port for direct connections; publish it as UDP on the host.
ENV TS_TAILSCALED_EXTRA_ARGS=--port=41641
# Advertise as an exit node with the exit tag. The auth key must carry the
# same tag. Read only at the first login.
ENV TS_EXTRA_ARGS="--advertise-exit-node --advertise-tags=tag:notte-exit"
# Local health endpoint: 200 once the node has a tailnet address, 503
# before. Bound to loopback so it is not reachable from the tailnet or the
# host network.
ENV TS_ENABLE_HEALTH_CHECK=true
ENV TS_LOCAL_ADDR_PORT=127.0.0.1:9002

VOLUME /var/lib/tailscale
EXPOSE 41641/udp

# containerboot handles SIGTERM: it stops tailscaled and exits 0.
STOPSIGNAL SIGTERM

# busybox wget exits 1 on a non-2xx answer or no answer: unhealthy.
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
  CMD ["wget", "-q", "-O", "/dev/null", "http://127.0.0.1:9002/healthz"]
