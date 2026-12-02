#!/usr/bin/env bash
# End-to-end test of a Notte session using a tag:notte-exit exit node, with
# headscale as the control server. No real tailnet is involved and the test
# networks have no route to the internet. See tests/README.md.
#
# Needs docker (with compose v2, /dev/net/tun and NET_ADMIN), jq and python3.
# Every container, network, volume and the built image are removed on exit,
# including on failure or Ctrl-C.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"

for cmd in docker jq python3; do
  command -v "$cmd" >/dev/null || { echo "missing: $cmd" >&2; exit 1; }
done
docker compose version >/dev/null

# A unique compose project per run, so cleanup touches only this run.
project="notte-ts-it-$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
work="$(mktemp -d)"

export POLICY_DIR="$work/policy"
export EXIT_IMAGE="notte-tailscale-exit-node:$project"
# Random /27s of 198.51.100.0/24 and 203.0.113.0/24 (documentation space,
# never routed on the real internet) for the exit node's uplink and the
# stand-in internet, so parallel runs rarely collide.
block=$(((RANDOM % 8) * 32))
export UPLINK_SUBNET="198.51.100.$block/27"
export EXIT_UPLINK_IP="198.51.100.$((block + 2))"
export ROUTER_UPLINK_IP="198.51.100.$((block + 3))"
block=$(((RANDOM % 8) * 32))
export INTERNET_SUBNET="203.0.113.$block/27"
export ROUTER_INTERNET_IP="203.0.113.$((block + 2))"
export ECHO_IP="203.0.113.$((block + 10))"
export EXIT_AUTHKEY="" SESSION_AUTHKEY=""

compose() { docker compose -p "$project" -f "$here/compose.yaml" "$@"; }
hs() { compose exec -T headscale headscale "$@"; }
ts() {
  local service="$1"
  shift
  compose exec -T "$service" tailscale "$@"
}
fetch() {
  # fetch SERVICE URL: GET URL from inside SERVICE, 5 second timeout.
  compose exec -T "$1" wget -q -T 5 -O - "$2"
}

pass() { echo "ok   $*"; }
fail() {
  echo "FAIL $*" >&2
  exit 1
}

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  if [ "$status" -ne 0 ]; then
    echo "--- logs (last 80 lines per service)" >&2
    compose logs --no-color --tail=80 >&2 || true
    for service in exit-node exit-node-2 client; do
      echo "--- $service packet filter rules" >&2
      ts "$service" debug localapi debug-packet-filter-rules >&2 2>&1 || true
    done
  fi
  echo "--- cleanup: project $project"
  compose down --volumes --remove-orphans --timeout 5 >/dev/null 2>&1 || status=1
  docker image rm "$EXIT_IMAGE" >/dev/null 2>&1 || true
  rm -rf "$work"
  local left
  left="$(
    docker ps -aq --filter "label=com.docker.compose.project=$project"
    docker network ls -q --filter "label=com.docker.compose.project=$project"
    docker volume ls -q --filter "label=com.docker.compose.project=$project"
  )"
  if [ -n "$left" ]; then
    echo "cleanup left resources behind: $left" >&2
    status=1
  fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

wait_running() {
  local service="$1" state
  for _ in $(seq 90); do
    if [ -z "$(compose ps -q --status running "$service")" ]; then
      fail "$service stopped before joining headscale"
    fi
    state="$(ts "$service" status --json 2>/dev/null | jq -r '.BackendState // empty' 2>/dev/null || true)"
    [ "$state" = "Running" ] && return 0
    sleep 2
  done
  fail "$service did not reach the Running state (last: ${state:-none})"
}

# Waits until the client sees peer IP as an approved exit node.
wait_exit_option() {
  local ip="$1"
  for _ in $(seq 60); do
    if ts client status --json |
      jq -e --arg ip "$ip" '[.Peer[] | select(.TailscaleIPs | index($ip)) | .ExitNodeOption] == [true]' >/dev/null; then
      return 0
    fi
    sleep 2
  done
  ts client status --json | jq '.Peer' >&2 || true
  fail "the client never saw $ip as an exit node option"
}

echo "--- project $project, uplink $UPLINK_SUBNET (exit node $EXIT_UPLINK_IP), internet $INTERNET_SUBNET (echo $ECHO_IP)"

python3 -I "$here/make_policy.py" "$root/policy/notte.hujson" "$POLICY_DIR"
echo "--- headscale policy: policy/notte.hujson with tagOwners autogroup:admin -> admin@"
diff "$root/policy/notte.hujson" "$POLICY_DIR/notte.hujson" || true

echo "--- build the exit node image from exit-node/"
compose build --quiet exit-node

echo "--- start headscale"
compose up -d --wait headscale
pass "headscale loaded policy/notte.hujson (adapted tagOwners) and is healthy"

hs users create admin >/dev/null
EXIT_AUTHKEY="$(hs preauthkeys create --reusable --tags tag:notte-exit --expiration 1h -o json | jq -er .key)"
SESSION_AUTHKEY="$(hs preauthkeys create --ephemeral --tags tag:notte --expiration 1h -o json | jq -er .key)"
export EXIT_AUTHKEY SESSION_AUTHKEY

echo "--- start the exit nodes, the session client, the listeners, the router and the echo server"
compose up -d exit-node exit-node-2 client exit-node-listener client-listener router echo-net echo
for service in exit-node exit-node-2 client; do
  wait_running "$service"
done
pass "exit-node, exit-node-2 and client joined headscale"

# exit-node reaches the stand-in internet through router. Only that subnet:
# a default route would let Tailscale try its public bootstrap DNS servers.
compose exec -T exit-node ip route replace "$INTERNET_SUBNET" via "$ROUTER_UPLINK_IP"

exit1_id="$(ts exit-node status --json | jq -er .Self.ID)"
exit1_ip="$(ts exit-node ip -4 | tr -d '\r')"
exit2_ip="$(ts exit-node-2 ip -4 | tr -d '\r')"
client_ip="$(ts client ip -4 | tr -d '\r')"
echo "--- exit-node $exit1_ip (stable node ID $exit1_id), exit-node-2 $exit2_ip, client $client_ip"

echo "--- headscale nodes"
hs nodes list

# Tags come from the auth keys.
status="$(ts client status --json)"
jq -e '.Self.Tags == ["tag:notte"]' <<<"$status" >/dev/null ||
  fail "client tags: $(jq -c .Self.Tags <<<"$status")"
for ip in "$exit1_ip" "$exit2_ip"; do
  jq -e --arg ip "$ip" '[.Peer[] | select(.TailscaleIPs | index($ip)) | .Tags] == [["tag:notte-exit"]]' <<<"$status" >/dev/null ||
    fail "exit device $ip tags as seen by the client: $(jq -c --arg ip "$ip" '[.Peer[] | select(.TailscaleIPs | index($ip)) | .Tags]' <<<"$status")"
done
pass "client has tag:notte, both exit devices have tag:notte-exit"

# autoApprovers.exitNode approves both exit devices without an admin.
wait_exit_option "$exit1_ip"
wait_exit_option "$exit2_ip"
pass "both exit devices were approved as exit nodes automatically"

# The policy's own tests pass with real devices of both tags, and a policy
# with a broad allow rule is rejected by them.
hs policy check -f /etc/headscale/policy/notte.hujson >/dev/null ||
  fail "headscale rejected the policy's tests"
pass "headscale ran the policy's tests against the live devices: they pass"
if out="$(hs policy check -f /etc/headscale/policy/broad.hujson 2>&1)"; then
  fail "headscale accepted a policy with \"src\": [\"*\"], \"dst\": [\"*:*\"]"
fi
grep -q 'tag:notte-exit' <<<"$out" || fail "unexpected error for the broad policy: $out"
pass "the policy's tests reject an added \"*\" -> \"*:*\" rule"

# Without an exit node the client has no route to the stand-in internet.
if fetch client "http://$ECHO_IP/" >/dev/null 2>&1; then
  fail "the client reached the echo server without an exit node"
fi
pass "without an exit node the client cannot reach $ECHO_IP"

# Select the exit node by its stable node ID, as Notte does with exit_node.
# The CLI's --exit-node takes only an IP or a name, so set the preference
# through the local API.
ts client debug localapi PATCH prefs "{\"ExitNodeIDSet\":true,\"ExitNodeID\":\"$exit1_id\"}" >/dev/null
jq -e --arg id "$exit1_id" '.ExitNodeStatus.ID == $id' <<<"$(ts client status --json)" >/dev/null ||
  fail "client exit node status: $(ts client status --json | jq -c .ExitNodeStatus)"
pass "client selected exit-node by stable node ID $exit1_id"

remote=""
for _ in $(seq 15); do
  if body="$(fetch client "http://$ECHO_IP/" 2>/dev/null)"; then
    remote="$(awk '/^RemoteAddr:/ {print $2}' <<<"$body" | tr -d '\r')"
    break
  fi
  sleep 2
done
[ -n "$remote" ] || fail "the client could not reach the echo server through the exit node"
[ "${remote%:*}" = "$EXIT_UPLINK_IP" ] ||
  fail "the echo server saw $remote, expected the exit node's address $EXIT_UPLINK_IP"
pass "the echo server saw the request from the exit node's address ($remote)"

# Tailnet isolation. The listeners answer locally, and the client and the
# exit node are connected peers, so a failed connection below is the packet
# filter from the policy.
fetch exit-node "http://$exit1_ip:8080/" >/dev/null || fail "listener on exit-node:8080 is not up"
fetch client "http://$client_ip:8080/" >/dev/null || fail "listener on client:8080 is not up"
ts client ping --until-direct=false -c 5 "$exit1_ip" >/dev/null || fail "client and exit-node are not connected peers"
pass "listeners are up and the client reaches exit-node at the tailnet layer (tailscale ping)"

if fetch client "http://$exit1_ip:8080/" >/dev/null 2>&1; then
  fail "the client opened a connection to the exit node's tailnet address"
fi
pass "the client cannot connect to the exit node's tailnet address $exit1_ip"

if fetch exit-node-2 "http://$exit1_ip:8080/" >/dev/null 2>&1; then
  fail "exit-node-2 opened a connection to exit-node"
fi
pass "exit-node-2 cannot connect to exit-node"

if fetch exit-node "http://$client_ip:8080/" >/dev/null 2>&1; then
  fail "exit-node opened a connection to the client"
fi
pass "exit-node cannot connect to the client"

echo "--- all checks passed"
