# Variable validation rejects bad input before anything reaches Tailscale.

mock_provider "tailscale" {
  mock_data "tailscale_devices" {
    defaults = {
      devices = []
    }
  }
}

run "session_tag_without_prefix" {
  command = plan

  variables {
    session_tag = "notte"
  }

  expect_failures = [var.session_tag]
}

run "exit_tag_without_prefix" {
  command = plan

  variables {
    exit_tag = "notte-exit"
  }

  expect_failures = [var.exit_tag]
}

run "base_policy_hujson" {
  command = plan

  variables {
    manage_policy = true
    base_policy   = <<-EOT
      {
        // HuJSON comments are not plain JSON.
        "acls": [],
      }
    EOT
  }

  expect_failures = [var.base_policy]
}

run "base_policy_not_json" {
  command = plan

  variables {
    base_policy = "acls = []"
  }

  expect_failures = [var.base_policy]
}

run "base_policy_not_an_object" {
  command = plan

  variables {
    manage_policy = true
    base_policy   = "[]"
  }

  expect_failures = [var.base_policy]
}
