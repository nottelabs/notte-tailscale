# exit_devices with a mocked provider. Mocks cannot fill the data source's
# devices block (Terraform only mocks computed attributes, and devices is a
# nested block), so the mocked tailnet is always empty here. The filtering by
# tag is tested against a local fake API in tests/api/devices.tftest.hcl.

mock_provider "tailscale" {}

run "empty_tailnet" {
  command = plan

  assert {
    condition     = length(data.tailscale_devices.all) == 1
    error_message = "list_exit_devices defaults to true and should read devices"
  }
  assert {
    condition     = output.exit_devices == {}
    error_message = "exit_devices should be empty for an empty tailnet: ${jsonencode(output.exit_devices)}"
  }
}

run "list_exit_devices_off" {
  command = plan

  variables {
    list_exit_devices = false
  }

  assert {
    condition     = length(data.tailscale_devices.all) == 0
    error_message = "list_exit_devices = false must not read devices"
  }
  assert {
    condition     = output.exit_devices == {}
    error_message = "exit_devices should be empty when list_exit_devices = false"
  }
}
