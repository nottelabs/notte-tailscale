terraform {
  required_version = ">= 1.5.0"

  required_providers {
    tailscale = {
      source  = "tailscale/tailscale"
      version = "~> 0.30.0"
    }
  }
}

# Credentials come from the environment:
#   TAILSCALE_OAUTH_CLIENT_ID
#   TAILSCALE_OAUTH_CLIENT_SECRET
# This is a separate OAuth client from the one you connect in the Notte
# console. See terraform/README.md for the scopes it needs.
provider "tailscale" {}

variable "existing_policy_file" {
  description = "Path to your current tailnet policy as plain JSON. Leave null to only create the auth key and print the Notte policy sections."
  type        = string
  default     = null
}

module "notte_tailscale" {
  source = "../.."

  manage_policy = var.existing_policy_file != null
  base_policy   = var.existing_policy_file != null ? file(var.existing_policy_file) : "{}"
}

output "notte_policy_json" {
  value = module.notte_tailscale.notte_policy_json
}

output "exit_auth_key" {
  value     = module.notte_tailscale.exit_auth_key
  sensitive = true
}

output "exit_devices" {
  value = module.notte_tailscale.exit_devices
}
