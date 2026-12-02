output "notte_policy_json" {
  description = "The Notte sections of the policy, as JSON. Paste them into your policy by hand if you do not set manage_policy."
  value       = jsonencode(local.notte_policy)
}

output "policy_json" {
  description = "The full policy this module writes when manage_policy is true."
  value       = jsonencode(local.policy)
}

output "exit_auth_key" {
  description = "Auth key that enrolls a device with the exit tag. Pass it to the exit node image as TS_AUTHKEY."
  value       = try(tailscale_tailnet_key.exit[0].key, null)
  sensitive   = true
}

output "exit_auth_key_expires_at" {
  description = "When the exit auth key stops enrolling new devices."
  value       = try(tailscale_tailnet_key.exit[0].expires_at, null)
}

output "exit_devices" {
  description = "Devices with the exit tag, by name, with the stable node ID to pass to Notte as exit_node."
  value = var.list_exit_devices ? {
    for d in data.tailscale_devices.all[0].devices : d.name => {
      node_id   = d.node_id
      hostname  = d.hostname
      addresses = d.addresses
      last_seen = d.last_seen
    } if try(contains(d.tags, var.exit_tag), false)
  } : {}
}

output "session_oauth_client_id" {
  description = "ID of the Notte session OAuth client. Add it in the Notte console with the secret."
  value       = try(tailscale_oauth_client.session[0].id, null)
  sensitive   = true
}

output "session_oauth_client_secret" {
  description = "Secret of the Notte session OAuth client."
  value       = try(tailscale_oauth_client.session[0].key, null)
  sensitive   = true
}

output "enrollment_oauth_client_id" {
  description = "ID of the enrollment OAuth client."
  value       = try(tailscale_oauth_client.enrollment[0].id, null)
  sensitive   = true
}

output "enrollment_oauth_client_secret" {
  description = "Secret of the enrollment OAuth client."
  value       = try(tailscale_oauth_client.enrollment[0].key, null)
  sensitive   = true
}
