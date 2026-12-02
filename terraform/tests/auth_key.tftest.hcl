# The auth key for exit devices. The provider is mocked: no key is created in
# a real tailnet.

mock_provider "tailscale" {
  mock_resource "tailscale_tailnet_key" {
    defaults = {
      key        = "tskey-auth-mock"
      expires_at = "2030-01-01T00:00:00Z"
    }
  }

  mock_data "tailscale_devices" {
    defaults = {
      devices = []
    }
  }
}

run "default_key" {
  command = apply

  assert {
    condition     = length(tailscale_tailnet_key.exit) == 1
    error_message = "create_exit_auth_key defaults to true"
  }
  assert {
    condition     = tailscale_tailnet_key.exit[0].tags == toset(["tag:notte-exit"])
    error_message = "the key should carry only the exit tag: ${jsonencode(tailscale_tailnet_key.exit[0].tags)}"
  }
  assert {
    condition     = tailscale_tailnet_key.exit[0].reusable == true
    error_message = "the key should be reusable by default"
  }
  assert {
    condition     = tailscale_tailnet_key.exit[0].ephemeral == false
    error_message = "exit devices must not be ephemeral"
  }
  assert {
    condition     = tailscale_tailnet_key.exit[0].preauthorized == true
    error_message = "the key should be preauthorized"
  }
  assert {
    condition     = tailscale_tailnet_key.exit[0].expiry == 7776000
    error_message = "the key should expire after 90 days by default"
  }
  assert {
    condition     = tailscale_tailnet_key.exit[0].description == "Notte exit nodes"
    error_message = "unexpected key description"
  }
  assert {
    condition     = output.exit_auth_key == "tskey-auth-mock"
    error_message = "exit_auth_key should output the key"
  }
  assert {
    condition     = output.exit_auth_key_expires_at == "2030-01-01T00:00:00Z"
    error_message = "exit_auth_key_expires_at should output the key's expiry"
  }
}

run "custom_key" {
  command = apply

  variables {
    exit_tag                     = "tag:egress"
    exit_auth_key_reusable       = false
    exit_auth_key_expiry_seconds = 3600
  }

  assert {
    condition     = tailscale_tailnet_key.exit[0].tags == toset(["tag:egress"])
    error_message = "the key should carry the custom exit tag"
  }
  assert {
    condition     = tailscale_tailnet_key.exit[0].reusable == false
    error_message = "exit_auth_key_reusable = false should make a single-use key"
  }
  assert {
    condition     = tailscale_tailnet_key.exit[0].expiry == 3600
    error_message = "exit_auth_key_expiry_seconds not applied"
  }
  assert {
    condition     = tailscale_tailnet_key.exit[0].ephemeral == false && tailscale_tailnet_key.exit[0].preauthorized == true
    error_message = "ephemeral and preauthorized do not depend on the other variables"
  }
}

run "no_key" {
  command = apply

  variables {
    create_exit_auth_key = false
  }

  assert {
    condition     = length(tailscale_tailnet_key.exit) == 0
    error_message = "create_exit_auth_key = false must not create a key"
  }
  assert {
    condition     = output.exit_auth_key == null && output.exit_auth_key_expires_at == null
    error_message = "the key outputs should be null without a key"
  }
}
