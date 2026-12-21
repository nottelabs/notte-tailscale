locals {
  # The Notte sections of the policy. Keep in sync with policy/notte.hujson
  # (CI compares the two with the default tags).
  notte_policy = {
    tagOwners = {
      (var.session_tag) = var.tag_owners
      (var.exit_tag)    = var.tag_owners
    }
    autoApprovers = {
      exitNode = [var.exit_tag]
    }
    grants = [
      {
        src = [var.session_tag]
        dst = ["autogroup:internet"]
        via = [var.exit_tag]
        ip  = ["*"]
      },
    ]
    tests = concat([
      {
        src  = var.exit_tag
        deny = ["${var.exit_tag}:22", "${var.session_tag}:22"]
      },
      {
        src  = var.session_tag
        deny = ["${var.exit_tag}:22", "${var.session_tag}:22"]
      },
      ], flatten([
        for m in var.isolation_test_members : [
          {
            src  = m
            deny = ["${var.exit_tag}:22"]
          },
          {
            src  = var.exit_tag
            deny = ["${m}:22"]
          },
          {
            src  = var.session_tag
            deny = ["${m}:22"]
          },
        ]
    ]))
  }

  base_policy = jsondecode(var.base_policy)

  # base_policy with the Notte sections added. Existing tags, grants, ACLs and
  # tests are kept; the Notte tag owners replace any existing entry for the
  # same tags.
  policy = merge(local.base_policy, {
    tagOwners = merge(try(local.base_policy.tagOwners, {}), local.notte_policy.tagOwners)
    autoApprovers = merge(try(local.base_policy.autoApprovers, {}), {
      exitNode = distinct(concat(try(local.base_policy.autoApprovers.exitNode, []), [var.exit_tag]))
    })
    grants = concat(try(local.base_policy.grants, []), local.notte_policy.grants)
    tests  = concat(try(local.base_policy.tests, []), local.notte_policy.tests)
  })
}

resource "tailscale_acl" "this" {
  count = var.manage_policy ? 1 : 0

  acl                        = jsonencode(local.policy)
  overwrite_existing_content = var.overwrite_existing_policy
}

# Auth key for exit devices: the fixed-IP server in exit-node/, or end-user
# laptops enrolled from the command line. Devices that join with it get
# exit_tag, so autoApprovers approves them as exit nodes.
resource "tailscale_tailnet_key" "exit" {
  count = var.create_exit_auth_key ? 1 : 0

  description   = "Notte exit nodes"
  tags          = [var.exit_tag]
  reusable      = var.exit_auth_key_reusable
  ephemeral     = false
  preauthorized = true
  expiry        = var.exit_auth_key_expiry_seconds

  # The tag must exist in the policy before a key can carry it.
  depends_on = [tailscale_acl.this]
}

# OAuth client that Notte sessions join with. Connect its ID and secret in the
# Notte console. It can only create auth keys that carry session_tag.
resource "tailscale_oauth_client" "session" {
  count = var.create_session_oauth_client ? 1 : 0

  description = "Notte sessions"
  scopes      = ["auth_keys"]
  tags        = [var.session_tag]

  depends_on = [tailscale_acl.this]
}

# OAuth client for enrolling end-user devices: it creates one-time,
# pre-approved auth keys that carry exit_tag, and reads the devices list to
# find the device that joined with one. devices:posture_attributes lets it
# record which end user a device belongs to. It only reads devices
# (devices:core:read): devices:core would also let it authorize, rename,
# retag, expire and delete them.
resource "tailscale_oauth_client" "enrollment" {
  count = var.create_enrollment_oauth_client ? 1 : 0

  description = "Notte exit enrollment"
  scopes      = ["auth_keys", "devices:core:read", "devices:posture_attributes"]
  tags        = [var.exit_tag]

  depends_on = [tailscale_acl.this]
}

data "tailscale_devices" "all" {
  count = var.list_exit_devices ? 1 : 0
}
