#!/usr/bin/env bash
# Test scripts/validate-policy.sh against a local fake of the Tailscale API
# (fake_api.py), with fake credentials: it passes when the fake answers like
# Tailscale does, and fails when credentials are missing or wrong, when the
# allow-all policies are accepted, on a server error, and so on.
# Needs curl, go, python3 and terraform.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
here="$root/tests/policy"
script="$root/scripts/validate-policy.sh"
tmp="$(mktemp -d)"
fake_pid=""

stop_fake() {
  if [ -n "$fake_pid" ]; then
    kill "$fake_pid" 2>/dev/null || true
    wait "$fake_pid" 2>/dev/null || true
    fake_pid=""
  fi
}
cleanup() {
  stop_fake
  rm -rf "$tmp"
}
trap cleanup EXIT

export CHECKPOINT_DISABLE=1
export TF_IN_AUTOMATION=1
terraform -chdir="$root/terraform" init -backend=false -input=false >/dev/null

start_fake() {
  rm -f "$tmp/port" "$tmp/requests.log"
  python3 -I "$here/fake_api.py" "$1" "$tmp/port" "$tmp/requests.log" &
  fake_pid=$!
  for _ in $(seq 50); do
    [ -s "$tmp/port" ] && break
    if ! kill -0 "$fake_pid" 2>/dev/null; then
      echo "fake API exited early" >&2
      exit 1
    fi
    sleep 0.1
  done
  if [ ! -s "$tmp/port" ]; then
    echo "fake API did not start" >&2
    exit 1
  fi
}

failures=0

# check NAME MODE EXPECTED_EXIT EXPECTED_OUTPUT [ENV...]
# Runs the script against the fake in MODE with the given environment and
# checks its exit status and that its output contains EXPECTED_OUTPUT.
check() {
  local name="$1" mode="$2" want_exit="$3" want_output="$4" got_exit=0
  shift 4
  echo "== $name"
  start_fake "$mode"
  env -u TS_POLICY_VALIDATE_CLIENT_ID -u TS_POLICY_VALIDATE_CLIENT_SECRET \
    TS_API_BASE_URL="http://127.0.0.1:$(cat "$tmp/port")" "$@" \
    "$script" > "$tmp/output" 2>&1 || got_exit=$?
  stop_fake
  if { [ "$want_exit" = 0 ] && [ "$got_exit" != 0 ]; } \
    || { [ "$want_exit" != 0 ] && [ "$got_exit" = 0 ]; }; then
    echo "FAIL: exit status $got_exit, want $([ "$want_exit" = 0 ] && echo 0 || echo nonzero)"
    cat "$tmp/output"
    failures=$((failures + 1))
  elif ! grep -qF -- "$want_output" "$tmp/output"; then
    echo "FAIL: output does not contain: $want_output"
    cat "$tmp/output"
    failures=$((failures + 1))
  else
    echo "ok"
  fi
}

id="TS_POLICY_VALIDATE_CLIENT_ID=fake-client-id"
secret="TS_POLICY_VALIDATE_CLIENT_SECRET=tskey-client-fake-secret"

check "passes when Tailscale answers as expected" ok 0 "all policy checks passed" "$id" "$secret"
printf '%s\n' \
  "POST /api/v2/oauth/token application/x-www-form-urlencoded" \
  "POST /api/v2/tailnet/-/acl/validate application/hujson" \
  "POST /api/v2/tailnet/-/acl/validate application/json" \
  "POST /api/v2/tailnet/-/acl/validate application/json" \
  "POST /api/v2/tailnet/-/acl/validate application/json" > "$tmp/want.log"
if ! diff -u "$tmp/want.log" "$tmp/requests.log"; then
  echo "FAIL: unexpected requests to the fake API (diff above)"
  failures=$((failures + 1))
fi

check "passes with warnings" warnings 0 "warning group:example: a fake warning" "$id" "$secret"
check "fails without a client ID" ok 1 "error: TS_POLICY_VALIDATE_CLIENT_ID not set." "$secret"
check "fails without a client secret" ok 1 "error: TS_POLICY_VALIDATE_CLIENT_SECRET not set." "$id"
check "fails without both" ok 1 \
  "error: TS_POLICY_VALIDATE_CLIENT_ID TS_POLICY_VALIDATE_CLIENT_SECRET not set."
check "fails with a wrong secret" ok 1 "the OAuth token request answered HTTP 401" \
  "$id" "TS_POLICY_VALIDATE_CLIENT_SECRET=wrong"
check "fails when the token request is refused" bad-token 1 \
  "the OAuth token request answered HTTP 401" "$id" "$secret"
check "fails when an allow-all policy is accepted" accept-all 1 \
  "FAIL: Tailscale accepted a policy with an allow-all rule" "$id" "$secret"
check "fails on a server error" server-error 1 "FAIL: HTTP 500" "$id" "$secret"

if [ "$failures" != 0 ]; then
  echo "$failures check(s) failed" >&2
  exit 1
fi
echo "all checks passed"
