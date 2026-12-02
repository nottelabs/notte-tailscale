# Security

## Reporting a vulnerability

Do not open a public issue. Report it privately: in this repository's **Security** tab, click **Report a vulnerability**.

Say what you found, how to reproduce it, and which part it affects. We will answer there.

## Scope

- The policy in [`policy/notte.hujson`](policy/notte.hujson) and the policy the Terraform module writes: a rule or merge that lets sessions, exit devices or members reach each other beyond what the [README](README.md#1-apply-the-policy) describes.
- The Terraform module in [`terraform/`](terraform/): keys or OAuth clients it creates with more access than documented, or secrets that end up outside the Terraform state and its sensitive outputs.
- The exit node image in [`exit-node/`](exit-node/) and the published `ghcr.io/nottelabs/notte-tailscale-exit-node` images.
- The GitHub Actions workflows in [`.github/workflows/`](.github/workflows/).

Report vulnerabilities in Tailscale itself to Tailscale.

## Supported versions

Fixes go into the next release only. Update the exit node image to the newest `X.Y.Z` tag and the Terraform module to the newest commit or tag.
