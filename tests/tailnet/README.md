# End to end on a real tailnet

[`run.sh`](run.sh) applies the Terraform module to a real Tailscale tailnet, enrolls an exit node from the [`exit-node/`](../../exit-node/) image, checks the result through the Tailscale API and Terraform, and removes everything again. [`.github/workflows/tailnet-e2e.yml`](../../.github/workflows/tailnet-e2e.yml) runs it on pushes to `main`, every Monday, and on demand. It never runs on pull requests.

The other test suites never contact Tailscale. This one shows what they cannot: that Tailscale accepts the policy the module writes, including its `tests`, and that the provider's requests work against the real API.

> [!WARNING]
> Use a tailnet created only for this test. `tailscale_acl` replaces the tailnet's **whole policy file**, and cleanup deletes every device whose hostname starts with `notte-e2e-`. Never give this test credentials for a tailnet that anyone uses.

## What a run does

1. Deletes `notte-e2e-*` devices left by earlier runs.
2. `terraform apply` of [`main.tf`](main.tf): the module with `manage_policy = true`, `overwrite_existing_policy = true` and [`base-policy.json`](base-policy.json) (one grant, members to their own devices, and no allow-all rule). The provider validates the policy at plan time and Tailscale runs the policy's `tests` when it is saved, so a successful apply means Tailscale accepted the policy and its tests passed. The run then checks that the tailnet's policy is exactly the module's `policy_json`. The apply also creates a single-use exit auth key that expires after an hour.
3. Builds the image from `exit-node/` and starts it with that key and the hostname `notte-e2e-<run>-exit`.
4. Checks that the device:
   - joined, authorized, with `tag:notte-exit` and no other tag (Tailscale API),
   - advertises `0.0.0.0/0` and `::/0` and both were approved without an admin, by `autoApprovers.exitNode` (Tailscale API),
   - is listed in `terraform output exit_devices` with its stable node ID, after a `terraform apply -refresh-only`.
5. Creates an ephemeral, single-use `tag:notte` auth key through the API and starts a second container from the same image as a plain client, `notte-e2e-<run>-session`, standing in for a Notte session. Then:
   - the session sees the exit device as an exit node option,
   - the session selects it by its stable node ID (the `ExitNodeID` preference, which Notte sets),
   - the session reaches `https://1.1.1.1/cdn-cgi/trace` and the address it reports is the exit node's public IP.

   Both containers run on the same machine and share its public IP, so the matching IP alone proves nothing. Before selecting the exit node, the run adds a blackhole route for `1.1.1.1` to the session's routing table and checks that the request fails. With an exit node, Tailscale routes that traffic through `tailscale0` from its own routing table, so the request only succeeds through the exit node.
6. Cleanup, on success, failure or Ctrl-C: removes the containers and the image, deletes the session key, deletes every `notte-e2e-*` device through the API (the exit device's key is not ephemeral, so it would stay), runs `terraform destroy` (which deletes the exit auth key), and fails if any `notte-e2e-*` device is left. If the job is killed before `run.sh` can clean up, the workflow runs `run.sh cleanup`.

`terraform destroy` leaves the policy in place: the provider does not reset the policy file when `tailscale_acl` is destroyed. The next run overwrites it.

### What it does not prove

- Anything about Notte itself. The session is a plain Tailscale container.
- `exit-node/compose.yaml`. The run starts the image with `docker run` and the same settings, without the published UDP port, and with `TS_DEBUG_FIREWALL_MODE=nftables` because GitHub's Ubuntu runners do not load the legacy iptables modules Tailscale picks by default.
- Direct connections, NAT traversal and IPv6. The two devices may talk through a relay.
- The OAuth clients the module can create (`create_session_oauth_client`, `create_enrollment_oauth_client`). Creating OAuth clients needs broader credentials than this test should hold.
- `isolation_test_members`: it needs a member's email address.

## Setup

The repository owner does this once.

### 1. Create the test tailnet

Sign up for Tailscale with an identity that has no tailnet yet, for example a dedicated Google account, Microsoft account or GitHub organization. This creates a new tailnet. The free plan is enough.

Without an identity provider, use a passkey user instead. When someone accepts a Tailscale invite with a passkey, Tailscale creates a tailnet named `<username>@passkey` for them, and they are its owner. They don't have to join the inviting tailnet. See [The current test tailnet](#the-current-test-tailnet) for the steps.

The tailnet needs no devices. You can join one of your own devices to look at it, but give it a hostname that does not start with `notte-e2e-`.

### 2. Define the tags

An OAuth client can only carry tags that the policy defines. In the new tailnet's [Access controls](https://login.tailscale.com/admin/acls/file) page, add this section to the default policy and save:

```hujson
"tagOwners": {
  "tag:notte-e2e":  ["autogroup:admin"],
  "tag:notte":      ["autogroup:admin", "tag:notte-e2e"],
  "tag:notte-exit": ["autogroup:admin", "tag:notte-e2e"],
},
```

`tag:notte-e2e` is the OAuth client's own tag, and it owns the two Notte tags. Each run replaces the whole policy with `base-policy.json` (which defines `tag:notte-e2e`) plus the Notte sections, with `tag_owners` set in [`main.tf`](main.tf) to keep these owners.

### 3. Create the OAuth client

In **Settings > Trust credentials**, create an OAuth client with these scopes:

| Scope | Access | Used for |
| --- | --- | --- |
| `policy_file` | Write | Write the policy (`tailscale_acl`) and read it back. |
| `devices:core` | Write | List devices (`exit_devices`), read the exit device, and delete the test devices. Tailscale also requires read access to it with `policy_file`. |
| `devices:posture_attributes` | Write | Required by Tailscale with `policy_file` write. The test sets no attributes. |
| `devices:routes` | Read | Check that the exit routes were approved. |
| `auth_keys` | Write | Create the exit auth key (Terraform) and the ephemeral session key, and delete them. |

Tag: `tag:notte-e2e` only. A client can create auth keys with exactly its own set of tags, or with tags its tags own. A client tagged `tag:notte` and `tag:notte-exit` could only create keys carrying both, but the exit key must carry `tag:notte-exit` alone and the session key `tag:notte` alone. With `tag:notte-e2e` owning both, the client can create each key separately.

This client is broader than the Terraform client in [`terraform/README.md`](../../terraform/README.md) because it also deletes devices and creates the session key. See Tailscale's [trust credential scopes](https://tailscale.com/docs/reference/trust-credentials#scopes).

### 4. Add the GitHub environment

In the repository's **Settings > Environments**, create the environment `tailscale-test` with two secrets:

| Secret | Value |
| --- | --- |
| `TAILSCALE_OAUTH_CLIENT_ID` | The OAuth client's ID. |
| `TAILSCALE_OAUTH_CLIENT_SECRET` | The OAuth client's secret (`tskey-client-...`). |

Under **Deployment branches and tags**, allow `main` only, so a workflow on another branch cannot read the secrets.

If a secret is missing, the job fails with a message that names it.

### 5. Run it

Open **Actions > tailnet-e2e > Run workflow**. Runs share the tailnet, so the workflow runs one at a time: a new run waits for the current one and never cancels it.

To run it locally, with Docker (with `/dev/net/tun` and `NET_ADMIN`), terraform, curl and jq:

```sh
export TAILSCALE_OAUTH_CLIENT_ID=...
export TAILSCALE_OAUTH_CLIENT_SECRET=...
tests/tailnet/run.sh            # the whole test
tests/tailnet/run.sh cleanup    # only remove what an earlier run left
```

Do not run it while the workflow runs: each run deletes every `notte-e2e-*` device it finds. The Terraform state stays in `tests/tailnet/` (ignored by git) until `terraform destroy` empties it.

If a run is killed, an unused exit key expires after an hour and an unused session key after 15 minutes. Devices stay until the next run or `run.sh cleanup` removes them.

## The current test tailnet

The test tailnet the workflows use is `notte-tailscale-ci-1faac0@passkey` (DNS name `tailce0780.ts.net`), on the free plan. It was created on 2026-12-02. Its only user and owner is the passkey user `notte-tailscale-ci-1faac0`. Nothing else uses it.

### How it was created

Automated signups for a new Google, Microsoft or GitHub account were blocked as bot traffic, so the tailnet comes from a passkey user instead:

1. **An invite, from any tailnet you administer.** Create a member invite without an email address. Tailscale then returns the link and sends nothing:

   ```sh
   curl -u "$TAILSCALE_API_KEY:" -X POST https://api.tailscale.com/api/v2/tailnet/-/user-invites \
     -H 'Content-Type: application/json' -d '[{"role": "member"}]'
   ```

   The answer's `inviteUrl` is the link. The admin console's **Users > Invite users** works too.
2. **A passkey user.** Open the link, choose **Sign in with a passkey**, pick a username (unique across Tailscale, and it can never be reused), and create the passkey.
3. **Do not join.** The page then offers **Join tailnet**. Skip it: the user's own `<username>@passkey` tailnet already exists. Delete the invite in the inviting tailnet (`DELETE /api/v2/user-invites/{id}`). Nobody was added to that tailnet.
4. **An API access token.** Sign in as the passkey user at https://login.tailscale.com/admin, answer the welcome questions, then **Settings > Keys > Generate access token** (90 days at most).
5. **Tags and clients.** With that token, do steps 2 to 4 above, and create the policy validation client described in [`tests/README.md`](../README.md). The secrets were set with `gh secret set NAME -R nottelabs/notte-tailscale [--env tailscale-test | --app dependabot] < file`, so no value was printed.

The passkey was created by a script: Playwright drove Chromium, with a virtual authenticator from the Chrome DevTools Protocol (`WebAuthn.addVirtualAuthenticator`) in place of a real passkey manager. The credential was then exported with `WebAuthn.getCredentials`. Any real passkey manager works for these steps too.

### Credentials

| What | Where | Expires |
| --- | --- | --- |
| The passkey (the only way to sign in to the admin console) | Outside the repository, with the repository owner | Never |
| API access token | Outside the repository, with the repository owner | 90 days after 2026-12-02 |
| CI client (`tag:notte-e2e`, scopes in step 3) | `TAILSCALE_OAUTH_CLIENT_ID` and `TAILSCALE_OAUTH_CLIENT_SECRET` in the `tailscale-test` environment | Never |
| Policy validation client (read only) | `TS_POLICY_VALIDATE_CLIENT_ID` and `TS_POLICY_VALIDATE_CLIENT_SECRET`, for Actions and for Dependabot | Never |

The passkey user is the tailnet's only admin. If the passkey is lost, nobody can sign in to the admin console again. The OAuth clients keep working. Once the API access token has expired too, replacing a client means creating a new tailnet.
