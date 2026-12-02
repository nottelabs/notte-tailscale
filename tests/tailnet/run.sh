#!/usr/bin/env bash
# End-to-end test of the Terraform module and the exit node image against a
# real, throwaway Tailscale tailnet. See README.md in this directory.
#
#   tests/tailnet/run.sh           apply, enroll an exit node, check, clean up
#   tests/tailnet/run.sh cleanup   only remove what earlier runs left behind
#
# Needs TAILSCALE_OAUTH_CLIENT_ID and TAILSCALE_OAUTH_CLIENT_SECRET (an OAuth
# client of the test tailnet), docker with /dev/net/tun and NET_ADMIN,
# terraform, curl and jq.
#
# It replaces the tailnet's whole policy file and deletes every device whose
# hostname starts with "notte-e2e-". Never point it at a real tailnet.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
mode="${1:-run}"
case "$mode" in
  run | cleanup) ;;
  *)
    echo "usage: $0 [run|cleanup]" >&2
    exit 2
    ;;
esac

api_url="${TAILSCALE_BASE_URL:-https://api.tailscale.com}"
# Every device this test creates has a hostname with this prefix, and every
# container carries this label. Cleanup removes all of them, including those
# of earlier runs that did not finish.
prefix="notte-e2e-"
label="notte-tailnet-e2e"
if [ -n "${GITHUB_RUN_ID:-}" ]; then
  run_id="${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT:-1}"
else
  run_id="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
fi
exit_host="${prefix}${run_id}-exit"
session_host="${prefix}${run_id}-session"
image="notte-tailscale-exit-node:e2e-$run_id"
exit_tag="tag:notte-exit"
session_tag="tag:notte"
# A public endpoint, reached by IP so the session needs no DNS, that answers
# with the caller's public address on an "ip=" line.
echo_ip="1.1.1.1"
echo_url="https://$echo_ip/cdn-cgi/trace"

work="$(mktemp -d)"
auth_header="$work/auth-header"
session_key_id=""

export TF_IN_AUTOMATION=1 TF_INPUT=0

pass() { echo "ok   $*"; }
fail() {
  echo "FAIL $*" >&2
  exit 1
}

# Hide a generated secret in GitHub Actions logs.
mask() {
  if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
    echo "::add-mask::$1"
  fi
}

tf() { terraform -chdir="$here" "$@"; }

# Exchanges the OAuth client for an API access token. The secret goes
# through stdin and the token into a file, so neither is on a command line.
get_token() {
  local body token
  body="$(printf 'client_id=%s&client_secret=%s' "$TAILSCALE_OAUTH_CLIENT_ID" "$TAILSCALE_OAUTH_CLIENT_SECRET" |
    curl -sS --fail-with-body --retry 3 --data-binary @- "$api_url/api/v2/oauth/token")" || {
    echo "${body:-}" >&2
    return 1
  }
  token="$(jq -er .access_token <<<"$body")" || return 1
  mask "$token"
  (umask 077 && printf 'Authorization: Bearer %s\n' "$token" >"$auth_header")
}

# api METHOD PATH [curl arguments]: a Tailscale API call, body on stdout.
api() {
  local method="$1" path="$2"
  shift 2
  curl -sS --fail-with-body --retry 3 -X "$method" -H @"$auth_header" "$api_url/api/v2$path" "$@"
}

# Node IDs of every device whose hostname starts with the prefix.
e2e_devices() {
  api GET "/tailnet/-/devices" |
    jq -r --arg p "$prefix" '.devices[] | select(.hostname | startswith($p)) | .nodeId'
}

delete_e2e_devices() {
  local ids id out failed=0
  ids="$(e2e_devices)" || return 1
  for id in $ids; do
    if out="$(api DELETE "/device/$id")"; then
      echo "deleted device $id"
    else
      echo "could not delete device $id: $out" >&2
      failed=1
    fi
  done
  return "$failed"
}

cleanup() {
  local status=$? c ids left
  trap - EXIT INT TERM
  set +e
  if [ "$status" -ne 0 ] && [ "$mode" = "run" ]; then
    for c in "$exit_host" "$session_host"; do
      if docker inspect "$c" >/dev/null 2>&1; then
        echo "--- $c: logs (last 80 lines)" >&2
        docker logs --tail 80 "$c" >&2 2>&1
        # Only this test's devices: the logs are public, and the tailnet may
        # hold other exit devices.
        echo "--- $c: tailscale status (devices named $prefix*)" >&2
        docker exec "$c" tailscale status --json |
          jq --arg p "$prefix" '{BackendState, Self: .Self.HostName,
            Peers: [(.Peer // {})[] | select(.HostName | startswith($p))
              | {HostName, ID, TailscaleIPs, Online, ExitNodeOption}]}' >&2 2>&1
      fi
    done
  fi

  echo "--- cleanup"
  ids="$(docker ps -aq --filter "label=$label")"
  if [ -n "$ids" ]; then
    # shellcheck disable=SC2086 # one container ID per word
    docker rm -f -v $ids >/dev/null || status=1
  fi
  docker image rm "$image" >/dev/null 2>&1

  if [ -s "$auth_header" ] || get_token; then
    if [ -n "$session_key_id" ]; then
      api DELETE "/tailnet/-/keys/$session_key_id" >/dev/null || status=1
    fi
    # The exit device's key is not ephemeral: it stays in the tailnet until
    # it is deleted.
    delete_e2e_devices || status=1
  else
    echo "could not get an API token: devices were not removed" >&2
    status=1
  fi

  if [ -s "$here/terraform.tfstate" ]; then
    local resources
    if ! tf init -input=false -no-color >/dev/null; then
      echo "terraform init failed: resources were not destroyed" >&2
      status=1
    elif ! resources="$(tf state list)"; then
      echo "terraform state list failed: resources were not destroyed" >&2
      status=1
    elif [ -n "$resources" ]; then
      tf destroy -auto-approve -no-color >/dev/null || {
        echo "terraform destroy failed" >&2
        status=1
      }
    fi
  fi

  if [ -s "$auth_header" ]; then
    left="$(e2e_devices)" || left="(device list failed)"
    if [ -n "$left" ]; then
      echo "cleanup left devices behind: $left" >&2
      status=1
    fi
  fi
  rm -rf "$work"
  if [ "$status" -eq 0 ]; then
    echo "--- cleanup done"
  fi
  exit "$status"
}

for cmd in docker terraform curl jq; do
  command -v "$cmd" >/dev/null || fail "missing command: $cmd"
done
for var in TAILSCALE_OAUTH_CLIENT_ID TAILSCALE_OAUTH_CLIENT_SECRET; do
  [ -n "${!var:-}" ] || fail "$var is not set. See tests/tailnet/README.md."
done

trap cleanup EXIT
trap 'exit 130' INT TERM

get_token || fail "could not exchange the OAuth client for an API token"

if [ "$mode" = "cleanup" ]; then
  exit 0
fi

# Waits until tailscaled in container $1 is logged in and running.
wait_running() {
  local c="$1" state=""
  for _ in $(seq 60); do
    [ "$(docker inspect -f '{{.State.Running}}' "$c")" = "true" ] || fail "$c exited before joining"
    state="$(docker exec "$c" tailscale status --json 2>/dev/null | jq -r '.BackendState // empty' 2>/dev/null || true)"
    [ "$state" = "Running" ] && return 0
    sleep 2
  done
  fail "$c did not reach the Running state (last: ${state:-none})"
}

# fetch CONTAINER: the public IP the echo endpoint sees from CONTAINER.
fetch_ip() {
  docker exec "$1" wget -q -T 10 -O - "$echo_url" | sed -n 's/^ip=//p'
}

echo "--- run $run_id: exit node $exit_host, session $session_host"

echo "--- remove devices left by earlier runs"
delete_e2e_devices || fail "could not remove devices left by earlier runs"

echo "--- terraform apply"
tf init -input=false -no-color >/dev/null
tf apply -auto-approve -no-color
# Tailscale runs the policy's tests when the policy is saved, and the
# provider validates the policy at plan time, so a successful apply means
# Tailscale accepted the policy with its tests.
pass "terraform apply: Tailscale accepted the policy, its tests passed, the exit auth key exists"

api GET "/tailnet/-/acl" -H "Accept: application/json" | jq -S . >"$work/acl.json"
tf output -raw policy_json | jq -S . >"$work/policy.json"
diff -u "$work/policy.json" "$work/acl.json" >&2 ||
  fail "the tailnet's policy differs from the module's policy_json"
pass "the tailnet's policy is exactly the module's policy_json"

exit_key="$(tf output -raw exit_auth_key)"
mask "$exit_key"

echo "--- build the exit node image from exit-node/"
docker build -q -t "$image" "$root/exit-node" >/dev/null

echo "--- start the exit node"
# The image's defaults, plus nftables: Tailscale's default legacy iptables
# fails on hosts without the legacy kernel modules (GitHub's Ubuntu runners
# among them). No published port: the test needs no direct connections.
TS_AUTHKEY="$exit_key" docker run -d --name "$exit_host" --label "$label" \
  --hostname "$exit_host" \
  --device /dev/net/tun:/dev/net/tun --cap-add NET_ADMIN \
  --security-opt no-new-privileges:true \
  --sysctl net.ipv4.ip_forward=1 --sysctl net.ipv6.conf.all.forwarding=1 \
  -e TS_AUTHKEY -e TS_HOSTNAME="$exit_host" -e TS_DEBUG_FIREWALL_MODE=nftables \
  "$image" >/dev/null
wait_running "$exit_host"
node_id="$(docker exec "$exit_host" tailscale status --json | jq -er .Self.ID)"
pass "the exit node joined the tailnet as $node_id"

device="$(api GET "/device/$node_id")"
jq -e --arg h "$exit_host" '.hostname == $h' <<<"$device" >/dev/null ||
  fail "device $node_id has hostname $(jq -c .hostname <<<"$device"), want $exit_host"
jq -e --arg t "$exit_tag" '.tags == [$t]' <<<"$device" >/dev/null ||
  fail "device tags are $(jq -c .tags <<<"$device"), want [\"$exit_tag\"]"
jq -e '.authorized == true' <<<"$device" >/dev/null || fail "device is not authorized"
pass "the API shows the device with $exit_tag only, authorized"

# autoApprovers.exitNode approves the exit routes without an admin.
routes=""
for _ in $(seq 30); do
  routes="$(api GET "/device/$node_id/routes")"
  if jq -e '[.advertisedRoutes, .enabledRoutes] | map(index("0.0.0.0/0") != null and index("::/0") != null) | all' \
    <<<"$routes" >/dev/null; then
    break
  fi
  routes=""
  sleep 2
done
[ -n "$routes" ] || fail "exit routes were not approved: $(api GET "/device/$node_id/routes")"
pass "the device advertises 0.0.0.0/0 and ::/0 and both were approved automatically"

# The device list that terraform reads now includes the new device.
tf apply -refresh-only -auto-approve -no-color >/dev/null
tf output -json exit_devices >"$work/exit_devices.json"
jq -e --arg id "$node_id" --arg h "$exit_host" \
  '[.[] | select(.node_id == $id and .hostname == $h)] | length == 1' "$work/exit_devices.json" >/dev/null ||
  fail "exit_devices has no entry for $exit_host with node ID $node_id: $(jq -c --arg p "$prefix" \
    'with_entries(select(.value.hostname | startswith($p)))' "$work/exit_devices.json")"
pass "terraform output exit_devices lists $exit_host with node ID $node_id"

echo "--- start a session device ($session_tag, ephemeral) that uses the exit node"
session_key_json="$(jq -n --arg t "$session_tag" '{
    description: "notte e2e session",
    expirySeconds: 900,
    capabilities: {devices: {create: {reusable: false, ephemeral: true, preauthorized: true, tags: [$t]}}}
  }' | api POST "/tailnet/-/keys" -H "Content-Type: application/json" --data-binary @-)"
session_key="$(jq -er .key <<<"$session_key_json")"
mask "$session_key"
session_key_id="$(jq -er .id <<<"$session_key_json")"

# Same image, as a plain client: in-memory state, the session tag, no exit
# node advertisement.
TS_AUTHKEY="$session_key" docker run -d --name "$session_host" --label "$label" \
  --hostname "$session_host" \
  --device /dev/net/tun:/dev/net/tun --cap-add NET_ADMIN \
  --security-opt no-new-privileges:true \
  -e TS_AUTHKEY -e TS_HOSTNAME="$session_host" -e TS_STATE_DIR= \
  -e TS_EXTRA_ARGS="--advertise-tags=$session_tag" -e TS_DEBUG_FIREWALL_MODE=nftables \
  "$image" >/dev/null
wait_running "$session_host"
docker exec "$session_host" tailscale status --json |
  jq -e --arg t "$session_tag" '.Self.Tags == [$t]' >/dev/null || fail "the session device does not have only $session_tag"
pass "the session device joined with $session_tag"

option=""
for _ in $(seq 30); do
  option="$(docker exec "$session_host" tailscale status --json |
    jq -r --arg id "$node_id" '[.Peer[] | select(.ID == $id) | .ExitNodeOption] | first // empty' || true)"
  [ "$option" = "true" ] && break
  sleep 2
done
[ "$option" = "true" ] || fail "the session never saw $node_id as an exit node option (last: ${option:-not a peer})"
pass "the session sees $node_id as an exit node"

exit_ip="$(fetch_ip "$exit_host" || true)"
[ -n "$exit_ip" ] || fail "the exit node could not reach $echo_url"
pass "the exit node's public IP is $exit_ip"

# Both containers run on the same host, so they share a public IP. To show
# that the session's request goes through the exit node, drop the echo
# endpoint from the session's own routing table: with an exit node,
# Tailscale routes it through tailscale0 from its own table instead.
docker exec "$session_host" ip route add blackhole "$echo_ip/32"
if docker exec "$session_host" wget -q -T 5 -O /dev/null "$echo_url" 2>/dev/null; then
  fail "the session reached $echo_ip without an exit node despite the blackhole route"
fi
pass "without an exit node the session cannot reach $echo_ip"

# Select the exit node by its stable node ID, as Notte does with exit_node.
# The CLI's --exit-node takes only an IP or a name.
docker exec "$session_host" tailscale debug localapi PATCH prefs \
  "{\"ExitNodeIDSet\":true,\"ExitNodeID\":\"$node_id\"}" >/dev/null
docker exec "$session_host" tailscale status --json |
  jq -e --arg id "$node_id" '.ExitNodeStatus.ID == $id' >/dev/null ||
  fail "the session did not select $node_id as its exit node"
pass "the session selected the exit node by stable node ID"

session_ip=""
for _ in $(seq 15); do
  session_ip="$(fetch_ip "$session_host" 2>/dev/null || true)"
  [ -n "$session_ip" ] && break
  sleep 2
done
[ -n "$session_ip" ] || fail "the session could not reach $echo_url through the exit node"
[ "$session_ip" = "$exit_ip" ] || fail "the echo endpoint saw $session_ip, want the exit node's $exit_ip"
pass "the session reached $echo_ip through the exit node, from $session_ip"

echo "--- all checks passed"
