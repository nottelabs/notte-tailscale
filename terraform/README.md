# Terraform module

Applies the Notte sections of the Tailscale policy and creates an auth key for exit devices, using the official [`tailscale/tailscale`](https://registry.terraform.io/providers/tailscale/tailscale/latest/docs) provider.

## Credentials

The simplest credential is an API access token from a tailnet admin (**Settings > Keys > Generate access token**). With it the module can do everything, including creating the two OAuth clients below, so the whole setup comes from one token:

```sh
export TAILSCALE_API_KEY=tskey-api-...
```

An API access token expires after at most 90 days; keep it only as long as you run Terraform.

You can also use a Tailscale OAuth client created for Terraform, separate from the ones Notte uses. Give it:

| Scope | Access | Why |
| --- | --- | --- |
| `auth_keys` | write | Create the exit device auth key. Give the client the tag `tag:notte-exit`. |
| `devices:core` | read | List exit devices and their node IDs (`list_exit_devices`). |
| `policy_file` | write | Write the policy (`manage_policy = true` only). Tailscale's own policy calls also need `devices:core` and `devices:posture_attributes` read. |

```sh
export TAILSCALE_OAUTH_CLIENT_ID=...
export TAILSCALE_OAUTH_CLIENT_SECRET=...
```

To create the OAuth clients (`create_session_oauth_client`, `create_enrollment_oauth_client`), use the API access token.

## Use

```hcl
module "notte_tailscale" {
  source = "github.com/nottelabs/notte-tailscale//terraform"

  # Optional: write the policy file. base_policy is your current policy as
  # plain JSON; the module adds the Notte sections to it.
  manage_policy = true
  base_policy   = file("${path.module}/existing-policy.json")

  # Optional: create the OAuth client Notte sessions join with, and the
  # client that enrolls end-user devices.
  create_session_oauth_client    = true
  create_enrollment_oauth_client = true
}
```

[`examples/basic`](examples/basic) is a complete configuration.

### Writing the policy

A tailnet has one policy file, and `tailscale_acl` replaces all of it. With `manage_policy = true` the module writes `base_policy` with the Notte tag owners, auto approver, grant and tests added (plus tests for each member in `isolation_test_members`). Put your whole current policy in `base_policy`, or you will lose the rest of it.

Convert a HuJSON policy (comments, trailing commas) to plain JSON first, for example with [`hujsonfmt -s`](https://github.com/tailscale/hujson). Comments are not kept.

The first apply refuses to overwrite a policy it has not imported. Import it:

```sh
terraform import 'module.notte_tailscale.tailscale_acl.this[0]' acl
```

or set `overwrite_existing_policy = true` once you have checked `terraform plan`.

### OAuth clients

| Client | Scopes | Tag | Used for |
| --- | --- | --- | --- |
| Session (`create_session_oauth_client`) | `auth_keys` | `tag:notte` | Notte sessions join your tailnet with it. Add its ID and secret in the Notte console. |
| Enrollment (`create_enrollment_oauth_client`) | `auth_keys`, `devices:core`, `devices:posture_attributes` | `tag:notte-exit` | Creating one-time, pre-approved auth keys for end-user exit devices, and finding the device that joined with one. See [Enroll end-user devices](../README.md#enroll-end-user-devices). |

Each client can only create auth keys that carry its own tag. Read the secrets with `terraform output -raw session_oauth_client_secret` (and the same for the other outputs). The policy must define both tags first, so apply the policy before or together with the clients.

If you keep the policy by hand, leave `manage_policy` off and paste the `notte_policy_json` output (or [`policy/notte.hujson`](../policy/notte.hujson)) into it.

## Variables

| Name | Default | Description |
| --- | --- | --- |
| `session_tag` | `tag:notte` | Tag of Notte sessions. Must match the Notte session OAuth client's tag. |
| `exit_tag` | `tag:notte-exit` | Tag of exit devices. |
| `tag_owners` | `["autogroup:admin"]` | Who may apply both tags. |
| `manage_policy` | `false` | Write the tailnet policy file. |
| `base_policy` | `"{}"` | Your existing policy as plain JSON. |
| `overwrite_existing_policy` | `false` | Replace a policy Terraform has not imported. |
| `create_exit_auth_key` | `true` | Create an auth key with the exit tag. |
| `exit_auth_key_reusable` | `true` | Let the key enroll more than one device. |
| `exit_auth_key_expiry_seconds` | `7776000` | Key lifetime (90 days at most). Enrolled devices stay after it expires. |
| `list_exit_devices` | `true` | Output the node IDs of exit devices. |
| `create_session_oauth_client` | `false` | Create the Notte session OAuth client. |
| `create_enrollment_oauth_client` | `false` | Create the enrollment OAuth client. |
| `isolation_test_members` | `[]` | Member emails to add policy tests for: they cannot reach exit devices, and exit devices and sessions cannot reach them. |

## Outputs

| Name | Description |
| --- | --- |
| `exit_auth_key` | Auth key for exit devices (sensitive). `terraform output -raw exit_auth_key`. |
| `exit_auth_key_expires_at` | When the key stops enrolling new devices. |
| `exit_devices` | Exit devices by name, with `node_id` to pass to Notte as `exit_node`. |
| `session_oauth_client_id`, `session_oauth_client_secret` | The Notte session OAuth client (sensitive). |
| `enrollment_oauth_client_id`, `enrollment_oauth_client_secret` | The enrollment OAuth client (sensitive). |
| `notte_policy_json` | The Notte policy sections as JSON. |
| `policy_json` | The full policy the module writes with `manage_policy`. |

The auth key and the OAuth client secrets are stored in the Terraform state. Keep the state somewhere private.
