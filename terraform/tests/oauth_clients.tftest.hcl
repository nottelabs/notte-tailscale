# The session and enrollment OAuth clients. The provider is mocked: no
# Tailscale API is called.

mock_provider "tailscale" {
  mock_data "tailscale_devices" {
    defaults = {
      devices = []
    }
  }
}

run "off_by_default" {
  command = apply

  assert {
    condition     = length(tailscale_oauth_client.session) == 0 && length(tailscale_oauth_client.enrollment) == 0
    error_message = "no OAuth client should be created by default"
  }
  assert {
    condition = alltrue([
      output.session_oauth_client_id == null,
      output.session_oauth_client_secret == null,
      output.enrollment_oauth_client_id == null,
      output.enrollment_oauth_client_secret == null,
    ])
    error_message = "OAuth client outputs should be null when the clients are off"
  }
}

run "both_clients" {
  command = plan

  variables {
    create_session_oauth_client    = true
    create_enrollment_oauth_client = true
  }

  # The session client may only create keys with the session tag.
  assert {
    condition     = tailscale_oauth_client.session[0].scopes == toset(["auth_keys"])
    error_message = "session client scopes: ${jsonencode(tailscale_oauth_client.session[0].scopes)}"
  }
  assert {
    condition     = tailscale_oauth_client.session[0].tags == toset(["tag:notte"])
    error_message = "session client tags: ${jsonencode(tailscale_oauth_client.session[0].tags)}"
  }

  # The enrollment client may only create keys with the exit tag. It reads
  # devices but never changes them: devices:core is Tailscale's device write
  # scope (authorize, rename, retag, expire, delete).
  assert {
    condition     = tailscale_oauth_client.enrollment[0].scopes == toset(["auth_keys", "devices:core:read", "devices:posture_attributes"])
    error_message = "enrollment client scopes: ${jsonencode(tailscale_oauth_client.enrollment[0].scopes)}"
  }
  assert {
    condition     = !contains(tailscale_oauth_client.enrollment[0].scopes, "devices:core")
    error_message = "the enrollment client must not hold the devices:core write scope"
  }
  assert {
    condition     = tailscale_oauth_client.enrollment[0].tags == toset(["tag:notte-exit"])
    error_message = "enrollment client tags: ${jsonencode(tailscale_oauth_client.enrollment[0].tags)}"
  }
}

run "custom_tags" {
  command = plan

  variables {
    session_tag                    = "tag:browser"
    exit_tag                       = "tag:egress"
    create_session_oauth_client    = true
    create_enrollment_oauth_client = true
  }

  assert {
    condition     = tailscale_oauth_client.session[0].tags == toset(["tag:browser"])
    error_message = "session client tags: ${jsonencode(tailscale_oauth_client.session[0].tags)}"
  }
  assert {
    condition     = tailscale_oauth_client.enrollment[0].tags == toset(["tag:egress"])
    error_message = "enrollment client tags: ${jsonencode(tailscale_oauth_client.enrollment[0].tags)}"
  }
}
