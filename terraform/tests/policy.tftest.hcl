# The Notte policy sections the module renders, and how it merges them into
# an existing policy. The provider is mocked: no Tailscale API is called.

mock_provider "tailscale" {
  mock_data "tailscale_devices" {
    defaults = {
      devices = []
    }
  }
}

run "default_tags" {
  command = plan

  assert {
    condition = output.notte_policy_json == jsonencode({
      tagOwners = {
        "tag:notte"      = ["autogroup:admin"]
        "tag:notte-exit" = ["autogroup:admin"]
      }
      autoApprovers = {
        exitNode = ["tag:notte-exit"]
      }
      grants = [
        {
          src = ["tag:notte"]
          dst = ["autogroup:internet"]
          via = ["tag:notte-exit"]
          ip  = ["*"]
        },
      ]
      tests = [
        { src = "tag:notte-exit", deny = ["tag:notte-exit:22", "tag:notte:22"] },
        { src = "tag:notte", deny = ["tag:notte-exit:22", "tag:notte:22"] },
      ]
    })
    error_message = "Rendered Notte policy with default tags: ${output.notte_policy_json}"
  }

  # With the default empty base policy, the full policy is the Notte policy.
  assert {
    condition     = jsondecode(output.policy_json) == jsondecode(output.notte_policy_json)
    error_message = "policy_json with an empty base_policy should equal notte_policy_json: ${output.policy_json}"
  }
}

run "custom_tags_and_owners" {
  command = plan

  variables {
    session_tag = "tag:browser"
    exit_tag    = "tag:egress"
    tag_owners  = ["group:ops", "alice@example.com"]
  }

  assert {
    condition = output.notte_policy_json == jsonencode({
      tagOwners = {
        "tag:browser" = ["group:ops", "alice@example.com"]
        "tag:egress"  = ["group:ops", "alice@example.com"]
      }
      autoApprovers = {
        exitNode = ["tag:egress"]
      }
      grants = [
        {
          src = ["tag:browser"]
          dst = ["autogroup:internet"]
          via = ["tag:egress"]
          ip  = ["*"]
        },
      ]
      tests = [
        { src = "tag:egress", deny = ["tag:egress:22", "tag:browser:22"] },
        { src = "tag:browser", deny = ["tag:egress:22", "tag:browser:22"] },
      ]
    })
    error_message = "Rendered Notte policy with custom tags: ${output.notte_policy_json}"
  }

  # No default tag leaks into the custom policy.
  assert {
    condition     = !strcontains(output.policy_json, "tag:notte")
    error_message = "policy_json still mentions tag:notte: ${output.policy_json}"
  }
}

run "merge_into_base_policy" {
  command = plan

  variables {
    manage_policy = true
    base_policy = jsonencode({
      groups = {
        "group:ops" = ["alice@example.com"]
      }
      tagOwners = {
        "tag:server"     = ["group:ops"]
        "tag:notte-exit" = ["alice@example.com"]
      }
      autoApprovers = {
        routes = {
          "10.0.0.0/8" = ["tag:server"]
        }
        exitNode = ["tag:server", "tag:notte-exit"]
      }
      acls = [
        { action = "accept", src = ["group:ops"], dst = ["tag:server:22"] },
      ]
      grants = [
        { src = ["group:ops"], dst = ["tag:server"], ip = ["443"] },
      ]
      tests = [
        { src = "alice@example.com", accept = ["tag:server:22"] },
      ]
      ssh = [
        { action = "check", src = ["group:ops"], dst = ["tag:server"], users = ["root"] },
      ]
    })
  }

  # Sections the module does not touch are kept as they are.
  assert {
    condition     = jsondecode(output.policy_json).groups == { "group:ops" = ["alice@example.com"] }
    error_message = "groups not kept: ${output.policy_json}"
  }
  assert {
    condition     = jsonencode(jsondecode(output.policy_json).acls) == jsonencode([{ action = "accept", src = ["group:ops"], dst = ["tag:server:22"] }])
    error_message = "acls not kept: ${output.policy_json}"
  }
  assert {
    condition     = length(jsondecode(output.policy_json).ssh) == 1
    error_message = "ssh not kept: ${output.policy_json}"
  }

  # Existing tag owners are kept; the Notte tag owners replace an existing
  # entry for the same tag.
  assert {
    condition = jsonencode(jsondecode(output.policy_json).tagOwners) == jsonencode({
      "tag:server"     = ["group:ops"]
      "tag:notte"      = ["autogroup:admin"]
      "tag:notte-exit" = ["autogroup:admin"]
    })
    error_message = "tagOwners: ${jsonencode(jsondecode(output.policy_json).tagOwners)}"
  }

  # Existing auto approvers are kept, and the exit tag is not added twice.
  assert {
    condition     = jsondecode(output.policy_json).autoApprovers.exitNode == ["tag:server", "tag:notte-exit"]
    error_message = "autoApprovers.exitNode: ${jsonencode(jsondecode(output.policy_json).autoApprovers.exitNode)}"
  }
  assert {
    condition     = jsondecode(output.policy_json).autoApprovers.routes == { "10.0.0.0/8" = ["tag:server"] }
    error_message = "autoApprovers.routes not kept: ${output.policy_json}"
  }

  # Grants and tests are appended after the existing ones.
  assert {
    condition = jsonencode(jsondecode(output.policy_json).grants) == jsonencode([
      { src = ["group:ops"], dst = ["tag:server"], ip = ["443"] },
      { src = ["tag:notte"], dst = ["autogroup:internet"], via = ["tag:notte-exit"], ip = ["*"] },
    ])
    error_message = "grants: ${jsonencode(jsondecode(output.policy_json).grants)}"
  }
  assert {
    condition = jsonencode(jsondecode(output.policy_json).tests) == jsonencode([
      { src = "alice@example.com", accept = ["tag:server:22"] },
      { src = "tag:notte-exit", deny = ["tag:notte-exit:22", "tag:notte:22"] },
      { src = "tag:notte", deny = ["tag:notte-exit:22", "tag:notte:22"] },
    ])
    error_message = "tests: ${jsonencode(jsondecode(output.policy_json).tests)}"
  }

  # The policy written to the tailnet is exactly policy_json.
  assert {
    condition     = length(tailscale_acl.this) == 1
    error_message = "manage_policy = true should create one tailscale_acl"
  }
  assert {
    condition     = jsondecode(tailscale_acl.this[0].acl) == jsondecode(output.policy_json)
    error_message = "tailscale_acl.acl differs from policy_json"
  }
  assert {
    condition     = tailscale_acl.this[0].overwrite_existing_content == false
    error_message = "overwrite_existing_content should default to false"
  }
}

run "merge_adds_exit_tag_to_existing_exit_node_approvers" {
  command = plan

  variables {
    manage_policy = true
    base_policy = jsonencode({
      autoApprovers = {
        exitNode = ["tag:server"]
      }
    })
  }

  assert {
    condition     = jsondecode(output.policy_json).autoApprovers.exitNode == ["tag:server", "tag:notte-exit"]
    error_message = "autoApprovers.exitNode: ${jsonencode(jsondecode(output.policy_json).autoApprovers.exitNode)}"
  }
}

run "merge_into_base_policy_without_notte_sections" {
  command = plan

  variables {
    manage_policy = true
    base_policy = jsonencode({
      acls = [
        { action = "accept", src = ["autogroup:member"], dst = ["autogroup:self:*"] },
      ]
    })
  }

  assert {
    condition     = jsonencode(jsondecode(output.policy_json).acls) == jsonencode([{ action = "accept", src = ["autogroup:member"], dst = ["autogroup:self:*"] }])
    error_message = "acls not kept: ${output.policy_json}"
  }
  assert {
    condition = alltrue([
      for section in ["tagOwners", "autoApprovers", "grants", "tests"] :
      jsonencode(jsondecode(output.policy_json)[section]) == jsonencode(jsondecode(output.notte_policy_json)[section])
    ])
    error_message = "the Notte sections should be added as they are: ${output.policy_json}"
  }
}

run "overwrite_existing_policy" {
  command = plan

  variables {
    manage_policy             = true
    overwrite_existing_policy = true
  }

  assert {
    condition     = tailscale_acl.this[0].overwrite_existing_content == true
    error_message = "overwrite_existing_policy should set overwrite_existing_content"
  }
}

run "manage_policy_off_writes_no_policy" {
  command = apply

  variables {
    manage_policy = false
    base_policy   = jsonencode({ acls = [{ action = "accept", src = ["*"], dst = ["*:*"] }] })
  }

  assert {
    condition     = length(tailscale_acl.this) == 0
    error_message = "manage_policy = false must not create a tailscale_acl"
  }

  # The outputs still show what would be written.
  assert {
    condition     = length(jsondecode(output.policy_json).acls) == 1
    error_message = "policy_json should still include base_policy"
  }
}

run "isolation_test_members" {
  command = plan

  variables {
    isolation_test_members = ["alice@example.com"]
  }

  # Each member gets three deny tests, after the two Notte ones.
  assert {
    condition = jsonencode(jsondecode(output.notte_policy_json).tests) == jsonencode([
      { src = "tag:notte-exit", deny = ["tag:notte-exit:22", "tag:notte:22"] },
      { src = "tag:notte", deny = ["tag:notte-exit:22", "tag:notte:22"] },
      { src = "alice@example.com", deny = ["tag:notte-exit:22"] },
      { src = "tag:notte-exit", deny = ["alice@example.com:22"] },
      { src = "tag:notte", deny = ["alice@example.com:22"] },
    ])
    error_message = "tests: ${jsonencode(jsondecode(output.notte_policy_json).tests)}"
  }
}
