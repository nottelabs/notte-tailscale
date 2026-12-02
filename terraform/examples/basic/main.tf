terraform {
  required_version = ">= 1.5.0"

  required_providers {
    tailscale = {
      source  = "tailscale/tailscale"
      version = "~> 0.30.0"
    }
  }
}

# Credentials come from the environment, either an API access token:
#   TAILSCALE_API_KEY
# or an OAuth client:
#   TAILSCALE_OAUTH_CLIENT_ID
#   TAILSCALE_OAUTH_CLIENT_SECRET
# Creating the OAuth clients below needs the API access token. See
# terraform/README.md.
provider "tailscale" {}

variable "existing_policy_file" {
  description = "Path to your current tailnet policy as plain JSON. Leave null to only create the auth key and print the Notte policy sections."
  type        = string
  default     = null
}

variable "create_oauth_clients" {
  description = "Also create the Notte session OAuth client and the enrollment OAuth client."
  type        = bool
  default     = false
}

module "notte_tailscale" {
  source = "../.."

  manage_policy = var.existing_policy_file != null
  base_policy   = var.existing_policy_file != null ? file(var.existing_policy_file) : "{}"

  create_session_oauth_client    = var.create_oauth_clients
  create_enrollment_oauth_client = var.create_oauth_clients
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

output "session_oauth_client_id" {
  value     = module.notte_tailscale.session_oauth_client_id
  sensitive = true
}

output "session_oauth_client_secret" {
  value     = module.notte_tailscale.session_oauth_client_secret
  sensitive = true
}

output "enrollment_oauth_client_id" {
  value     = module.notte_tailscale.enrollment_oauth_client_id
  sensitive = true
}

output "enrollment_oauth_client_secret" {
  value     = module.notte_tailscale.enrollment_oauth_client_secret
  sensitive = true
}
