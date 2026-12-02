#!/usr/bin/env bash
# Run the Terraform module tests without any Tailscale credentials or network
# access to Tailscale:
#   1. terraform/tests/*.tftest.hcl with a mocked provider,
#   2. terraform/tests/api/*.tftest.hcl with the real provider reading from a
#      local fake API (fake_api.py), then a check that the fake API saw only
#      the device list request.
# During both, every proxy variable points at a closed local port, so any
# HTTP(S) request other than to 127.0.0.1 fails.
# Needs terraform and python3.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
here="$root/tests/terraform"
module="$root/terraform"
tmp="$(mktemp -d)"
fake_pid=""

cleanup() {
  if [ -n "$fake_pid" ]; then
    kill "$fake_pid" 2>/dev/null || true
    wait "$fake_pid" 2>/dev/null || true
  fi
  rm -rf "$tmp"
}
trap cleanup EXIT

export CHECKPOINT_DISABLE=1
export TF_IN_AUTOMATION=1

# Installing the provider needs the registry; nothing after this does.
terraform -chdir="$module" init -backend=false -input=false >/dev/null

# No credentials, and no route to the real API.
unset TAILSCALE_API_KEY TAILSCALE_OAUTH_CLIENT_ID TAILSCALE_OAUTH_CLIENT_SECRET \
  TAILSCALE_IDENTITY_TOKEN TAILSCALE_TAILNET
dead="http://127.0.0.1:9"
export TAILSCALE_BASE_URL="$dead"
export HTTPS_PROXY="$dead" HTTP_PROXY="$dead" ALL_PROXY="$dead"
export https_proxy="$dead" http_proxy="$dead" all_proxy="$dead"
unset NO_PROXY no_proxy

echo "== terraform test (mocked provider)"
terraform -chdir="$module" test

echo "== terraform test (fake Tailscale API)"
python3 -I "$here/fake_api.py" "$here/devices.json" "$tmp/port" "$tmp/requests.log" &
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
port="$(cat "$tmp/port")"

TAILSCALE_BASE_URL="http://127.0.0.1:$port" TAILSCALE_API_KEY="tskey-api-fake" \
  terraform -chdir="$module" test -test-directory=tests/api

echo "== requests the fake API received"
cat "$tmp/requests.log"
if grep -v -E '^GET /api/v2/tailnet/-/devices(\?.*)?$' "$tmp/requests.log"; then
  echo "unexpected request to the fake API (above)" >&2
  exit 1
fi
if ! grep -q . "$tmp/requests.log"; then
  echo "the fake API received no request" >&2
  exit 1
fi
echo "ok"
