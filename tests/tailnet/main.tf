# Applies the module to a throwaway Tailscale test tailnet. run.sh drives it;
# see README.md in this directory. Never point it at a real tailnet: it
# replaces the whole policy file.
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    tailscale = {
      source  = "tailscale/tailscale"
      version = "~> 0.30.0"
    }
  }
}

# Credentials come from TAILSCALE_OAUTH_CLIENT_ID and
# TAILSCALE_OAUTH_CLIENT_SECRET.
provider "tailscale" {}

module "notte_tailscale" {
  source = "../../terraform"

  manage_policy = true
  # The test tailnet is disposable: replace whatever policy it has.
  overwrite_existing_policy = true
  base_policy               = file("${path.module}/base-policy.json")

  # The test's OAuth client carries tag:notte-e2e only (see README.md, step 3)
  # and creates the exit and session keys through ownership of both tags.
  tag_owners = ["autogroup:admin", "tag:notte-e2e"]

  # One exit device per run. A key left behind by a cancelled run cannot
  # enroll anything after an hour.
  exit_auth_key_reusable       = false
  exit_auth_key_expiry_seconds = 3600
}

output "exit_auth_key" {
  value     = module.notte_tailscale.exit_auth_key
  sensitive = true
}

output "exit_devices" {
  value = module.notte_tailscale.exit_devices
  # Lists every exit device in the tailnet, not only this run's. Keep it out
  # of the apply output: the workflow logs are public. run.sh reads it with
  # terraform output -json.
  sensitive = true
}

output "policy_json" {
  value = module.notte_tailscale.policy_json
}
