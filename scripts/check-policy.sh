#!/usr/bin/env bash
# Parse policy/notte.hujson and check that it matches the policy the
# Terraform module renders with its default tags.
# Needs go, python3 and terraform (run `terraform init` in terraform/ first).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
hujsonfmt="github.com/tailscale/hujson/cmd/hujsonfmt@b80ff77dac4f"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# Fails on any HuJSON syntax error.
GOFLAGS=-mod=mod go run "$hujsonfmt" -s "$root/policy/notte.hujson" > "$tmp/policy.json"

echo 'jsonencode(local.notte_policy)' \
  | terraform -chdir="$root/terraform" console > "$tmp/terraform.out"

python3 - "$tmp/policy.json" "$tmp/terraform.out" <<'EOF'
import json, sys
policy = json.load(open(sys.argv[1]))
rendered = json.loads(json.loads(open(sys.argv[2]).read()))
if policy != rendered:
    print("policy/notte.hujson and the Terraform module differ:", file=sys.stderr)
    print("file:     ", json.dumps(policy, sort_keys=True), file=sys.stderr)
    print("terraform:", json.dumps(rendered, sort_keys=True), file=sys.stderr)
    sys.exit(1)
print("policy/notte.hujson parses and matches the Terraform module")
EOF
