# exit_devices filtering, with the real provider reading devices from a local
# fake of the Tailscale API (tests/terraform/fake_api.py). Run it with
# tests/terraform/run.sh, which starts the fake API and points the provider
# at it with TAILSCALE_BASE_URL and a fake TAILSCALE_API_KEY.
# The devices it serves are in tests/terraform/devices.json.

run "exit_devices_by_tag" {
  command = plan

  variables {
    create_exit_auth_key = false
  }

  # Two devices carry the exit tag. A session, an untagged device, a device
  # with an empty tag list and a device whose tag only starts like the exit
  # tag are left out.
  assert {
    condition     = toset(keys(output.exit_devices)) == toset(["exit-1.example.ts.net", "laptop.example.ts.net"])
    error_message = "exit_devices: ${jsonencode(keys(output.exit_devices))}"
  }
  assert {
    condition = jsonencode(output.exit_devices["exit-1.example.ts.net"]) == jsonencode({
      node_id   = "nExit1CNTRL"
      hostname  = "exit-1"
      addresses = ["100.64.0.1", "fd7a:115c:a1e0::1"]
      last_seen = "2026-01-01T00:00:00Z"
    })
    error_message = "exit-1: ${jsonencode(output.exit_devices["exit-1.example.ts.net"])}"
  }
  assert {
    condition     = output.exit_devices["laptop.example.ts.net"].node_id == "nLaptopCNTRL"
    error_message = "laptop: ${jsonencode(output.exit_devices["laptop.example.ts.net"])}"
  }

  # The provider turns a device without tags into an empty set, never null.
  assert {
    condition = alltrue([
      for d in data.tailscale_devices.all[0].devices : d.tags != null
    ])
    error_message = "a device has null tags"
  }
  assert {
    condition     = length(data.tailscale_devices.all[0].devices) == 6
    error_message = "the fake API should return 6 devices, got ${length(data.tailscale_devices.all[0].devices)}"
  }
}

run "exit_devices_custom_tag" {
  command = plan

  variables {
    create_exit_auth_key = false
    exit_tag             = "tag:notte"
  }

  assert {
    condition     = jsonencode(keys(output.exit_devices)) == jsonencode(["session.example.ts.net"])
    error_message = "exit_devices with exit_tag = tag:notte: ${jsonencode(keys(output.exit_devices))}"
  }
}
