#!/usr/bin/env bash
# Send the policy to Tailscale's policy validate API, which parses a policy
# and runs its tests block without saving anything to the tailnet:
#   1. policy/notte.hujson as written must pass;
#   2. the same policy plus an allow-all grant, and plus an allow-all ACL,
#      must each be rejected by the policy's own tests;
#   3. the policy the Terraform module renders from a sample base_policy
#      (tests/policy/base_policy.json) must pass.
#
# Needs an OAuth client with only the policy_file:read scope, in
# TS_POLICY_VALIDATE_CLIENT_ID and TS_POLICY_VALIDATE_CLIENT_SECRET.
# See tests/README.md. Needs curl, go, python3 and terraform (run
# `terraform init` in terraform/ first).
#
# TS_API_BASE_URL overrides https://api.tailscale.com, for tests against a
# local fake API.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
base_url="${TS_API_BASE_URL:-https://api.tailscale.com}"
hujsonfmt="github.com/tailscale/hujson/cmd/hujsonfmt@b80ff77dac4f"

missing=()
[ -n "${TS_POLICY_VALIDATE_CLIENT_ID:-}" ] || missing+=(TS_POLICY_VALIDATE_CLIENT_ID)
[ -n "${TS_POLICY_VALIDATE_CLIENT_SECRET:-}" ] || missing+=(TS_POLICY_VALIDATE_CLIENT_SECRET)
if [ "${#missing[@]}" -gt 0 ]; then
  echo "error: ${missing[*]} not set." >&2
  echo "Set them to an OAuth client with only the policy_file:read scope (see tests/README.md)." >&2
  exit 1
fi

umask 077
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# Build the policies to send before asking for a token.
GOFLAGS=-mod=mod go run "$hujsonfmt" -s "$root/policy/notte.hujson" > "$tmp/policy.json"

python3 -I - "$tmp/policy.json" "$tmp" <<'EOF'
import copy, json, os, sys
policy = json.load(open(sys.argv[1]))
out = sys.argv[2]

grants = copy.deepcopy(policy)
grants.setdefault("grants", []).append({"src": ["*"], "dst": ["*"], "ip": ["*"]})
json.dump(grants, open(os.path.join(out, "allow-all-grant.json"), "w"))

acls = copy.deepcopy(policy)
acls.setdefault("acls", []).append({"action": "accept", "src": ["*"], "dst": ["*:*"]})
json.dump(acls, open(os.path.join(out, "allow-all-acl.json"), "w"))
EOF

# The module's merged policy, from a sample base policy.
python3 -I - "$root/tests/policy/base_policy.json" "$tmp/module.tfvars.json" <<'EOF'
import json, sys
base = json.load(open(sys.argv[1]))
json.dump({"manage_policy": True, "base_policy": json.dumps(base)}, open(sys.argv[2], "w"))
EOF
echo 'jsonencode(local.policy)' \
  | terraform -chdir="$root/terraform" console -var-file="$tmp/module.tfvars.json" > "$tmp/module.out"
python3 -I -c 'import json, sys; json.dump(json.loads(json.loads(open(sys.argv[1]).read())), open(sys.argv[2], "w"))' \
  "$tmp/module.out" "$tmp/module-policy.json"

# OAuth client credentials grant. The secret goes through a file, not argv.
python3 -I -c '
import os, sys, urllib.parse
sys.stdout.write(urllib.parse.urlencode({
    "grant_type": "client_credentials",
    "client_id": os.environ["TS_POLICY_VALIDATE_CLIENT_ID"],
    "client_secret": os.environ["TS_POLICY_VALIDATE_CLIENT_SECRET"],
}))' > "$tmp/token-request"

status="$(curl -sS --max-time 30 -o "$tmp/token.json" -w '%{http_code}' \
  -H 'Content-Type: application/x-www-form-urlencoded' \
  --data-binary @"$tmp/token-request" \
  "$base_url/api/v2/oauth/token")"
rm -f "$tmp/token-request"
if [ "$status" != 200 ]; then
  echo "error: the OAuth token request answered HTTP $status:" >&2
  head -c 2000 "$tmp/token.json" >&2 || true
  echo >&2
  exit 1
fi
python3 -I -c '
import json, sys
token = json.load(open(sys.argv[1])).get("access_token")
if not token:
    sys.exit("error: the OAuth token response has no access_token")
open(sys.argv[2], "w").write("Authorization: Bearer " + token + "\n")' \
  "$tmp/token.json" "$tmp/auth-header"
rm -f "$tmp/token.json"

failed=0

# validate NAME FILE CONTENT_TYPE EXPECT
# EXPECT is "pass" (valid and every test passes) or "reject" (the policy's
# Notte tests fail). The API can answer HTTP 200 with test failures in the
# body, so the body decides, not only the status.
validate() {
  local name="$1" file="$2" content_type="$3" expect="$4" code
  echo "== $name (expect: $expect)"
  code="$(curl -sS --max-time 60 -o "$tmp/response" -w '%{http_code}' \
    -H @"$tmp/auth-header" \
    -H "Content-Type: $content_type" \
    --data-binary @"$file" \
    "$base_url/api/v2/tailnet/-/acl/validate")"
  if ! python3 -I - "$code" "$tmp/response" "$expect" <<'EOF'
import json, sys

code, path, expect = int(sys.argv[1]), sys.argv[2], sys.argv[3]
raw = open(path, "rb").read().decode("utf-8", "replace").strip()
try:
    body = json.loads(raw) if raw else {}
except ValueError:
    print(f"HTTP {code}, body is not JSON: {raw[:2000]}")
    sys.exit(1)
if not isinstance(body, dict):
    print(f"HTTP {code}, unexpected body: {raw[:2000]}")
    sys.exit(1)

message = body.get("message") or ""
data = body.get("data") or []
errors = [d for d in data if isinstance(d, dict) and d.get("errors")]
warnings = [d for d in data if isinstance(d, dict) and d.get("warnings")]
for d in errors:
    for e in d["errors"]:
        print(f"  error   {d.get('user', '?')}: {e}")
for d in warnings:
    for w in d["warnings"]:
        print(f"  warning {d.get('user', '?')}: {w}")

if expect == "pass":
    if code == 200 and not errors and (not message or warnings):
        print("ok: valid, tests pass")
        sys.exit(0)
    print(f"FAIL: HTTP {code}, message: {message or '(none)'}")
    sys.exit(1)

# expect == "reject": rejected by the Notte isolation tests, not by a parse
# error or an auth failure.
notte = [d for d in errors if str(d.get("user", "")).startswith("tag:notte")]
if code in (200, 400) and notte:
    print(f"ok: rejected by the policy tests (HTTP {code}, message: {message})")
    sys.exit(0)
if code == 200 and not message and not errors:
    print("FAIL: Tailscale accepted a policy with an allow-all rule")
else:
    print(f"FAIL: not rejected by the Notte tests (HTTP {code}, message: {message or '(none)'})")
sys.exit(1)
EOF
  then
    failed=1
  fi
}

validate "policy/notte.hujson as written" "$root/policy/notte.hujson" application/hujson pass
validate "policy plus an allow-all grant" "$tmp/allow-all-grant.json" application/json reject
validate "policy plus an allow-all ACL" "$tmp/allow-all-acl.json" application/json reject
validate "Terraform module policy_json with tests/policy/base_policy.json" "$tmp/module-policy.json" application/json pass

if [ "$failed" != 0 ]; then
  echo "policy validation failed" >&2
  exit 1
fi
echo "all policy checks passed"
