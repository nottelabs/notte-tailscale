#!/usr/bin/env bash
# Smoke test for the exit node image. It never joins a tailnet: the
# container has no network (--network none), no auth key, and a control
# server address that refuses connections.
#
# It checks that tailscaled starts with kernel networking, the health
# endpoint answers 503 before login, forwarding is on inside the
# container, and the container stops cleanly on SIGTERM.
#
#   ./smoke-test.sh notte-tailscale-exit-node:local
set -euo pipefail

image=${1:?usage: smoke-test.sh IMAGE}
name="notte-exit-smoke-$$"

fail() {
  echo "FAIL: $*" >&2
  echo "--- container logs ---" >&2
  docker logs "$name" >&2 || true
  exit 1
}

cleanup() {
  docker rm -f -v "$name" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# Same runtime settings as compose.yaml, minus the network.
docker run -d --name "$name" \
  --network none \
  --device /dev/net/tun:/dev/net/tun \
  --cap-add NET_ADMIN \
  --security-opt no-new-privileges:true \
  --sysctl net.ipv4.ip_forward=1 \
  --sysctl net.ipv6.conf.all.forwarding=1 \
  -e TS_EXTRA_ARGS="--advertise-exit-node --advertise-tags=tag:notte-exit --login-server=http://127.0.0.1:9" \
  -e TS_TAILSCALED_EXTRA_ARGS="--port=41641 --no-logs-no-support" \
  -e TS_BOOT_TIMEOUT=5m \
  "$image" >/dev/null

# Wait for tailscaled to answer on its socket.
state=""
for _ in $(seq 1 30); do
  if [ "$(docker inspect -f '{{.State.Running}}' "$name")" != "true" ]; then
    fail "container exited during startup"
  fi
  if status=$(docker exec "$name" tailscale status --json 2>/dev/null); then
    state=$(printf '%s' "$status" | sed -n 's/.*"BackendState": *"\([^"]*\)".*/\1/p' | head -n1)
    [ -n "$state" ] && break
  fi
  sleep 1
done
[ -n "$state" ] || fail "tailscaled did not answer within 30s"
echo "ok: tailscaled is up, backend state $state"
case "$state" in
  Running | Starting) fail "node is logged in, but no tailnet was configured" ;;
esac

# Kernel networking: tailscaled created the TUN interface.
docker exec "$name" ip link show tailscale0 >/dev/null ||
  fail "tailscale0 interface missing (not running with kernel networking?)"
echo "ok: tailscale0 interface exists"

# Forwarding inside the container.
for key in net/ipv4/ip_forward net/ipv6/conf/all/forwarding; do
  value=$(docker exec "$name" cat "/proc/sys/$key")
  [ "$value" = "1" ] || fail "$key is $value, want 1"
  echo "ok: $key = 1"
done

# Health endpoint: 503 until the node has a tailnet address.
code=""
for _ in $(seq 1 10); do
  code=$(docker exec "$name" sh -c 'wget -S -q -O /dev/null http://127.0.0.1:9002/healthz 2>&1' |
    sed -n 's/^ *HTTP\/[0-9.]* \([0-9]*\).*/\1/p' | head -n1 || true)
  [ -n "$code" ] && break
  sleep 1
done
[ "$code" = "503" ] || fail "health endpoint returned '${code:-nothing}', want 503"
echo "ok: health endpoint answers 503 before login"

# The image's HEALTHCHECK command reports unhealthy (exit 1) before login.
mapfile -t check < <(docker inspect -f '{{range $i, $a := .Config.Healthcheck.Test}}{{if $i}}{{$a}}{{"\n"}}{{end}}{{end}}' "$name" | sed '/^$/d')
[ "${#check[@]}" -gt 0 ] || fail "image has no HEALTHCHECK"
rc=0
docker exec "$name" "${check[@]}" >/dev/null 2>&1 || rc=$?
[ "$rc" = "1" ] || fail "HEALTHCHECK command exited $rc before login, want 1"
echo "ok: HEALTHCHECK command reports unhealthy before login"

# Graceful stop: SIGTERM, exit code 0, well before docker's SIGKILL.
start=$(date +%s)
docker stop --time 30 "$name" >/dev/null
elapsed=$(($(date +%s) - start))
exit_code=$(docker inspect -f '{{.State.ExitCode}}' "$name")
[ "$exit_code" = "0" ] || fail "exit code $exit_code after SIGTERM, want 0"
[ "$elapsed" -lt 15 ] || fail "stop took ${elapsed}s"
echo "ok: stopped on SIGTERM in ${elapsed}s with exit code 0"

echo "smoke test passed"
