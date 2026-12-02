# Notes for agents and contributors

## Checks

- Repository checks (Terraform, policy, lint, links): the commands in the
  [README's Development section](README.md#development). Test suites:
  [tests/README.md](tests/README.md).
- iOS exit kit Go code: `cd exit-kit/ios/go && go vet ./... && go test -race ./...`
  (runs in CI, about 40 s).
- Shell scripts: `shellcheck`, as CI does.

## Tailnets

- Never point tests or samples at a tailnet anyone uses. `tests/tailnet`
  replaces the whole policy file and deletes `notte-e2e-*` devices. See
  [tests/tailnet/README.md](tests/tailnet/README.md).
- Non-ephemeral exit nodes stay in the tailnet when offline. Delete test
  nodes through the API when done; turn off a mode B VPN on the phone first.

## iOS exit kit (`exit-kit/ios`)

- `scripts/build-tailscalekit.sh` builds `build/TailscaleKit.xcframework` in
  about 10 minutes. Rebuild after any change under `go/` or `libtailscale/`;
  the Swift package and samples link the framework, not the Go sources.
- The build patches a copy of the `tailscale.com` module
  (`libtailscale/tailscale-patches/`) and links `-lresolv` through
  `libtailscale/TailscaleKit.xcconfig`. Building libtailscale with its own
  `make` skips both: names stop resolving through the exit node, and the link
  fails on `_res_9_nsearch`.
- The Go tests use the unpatched module; the DNS patch is only exercised on
  the Simulator or a device.
- tsnet calls the fallback TCP handler (`exitnode.handle`) with its server
  lock held. Never block there (no dials, no network I/O): it would stall
  every new forwarded connection. Dial in `forward`.
- Sample projects come from `project.yml` with XcodeGen; regenerate after
  editing it.
- Simulator runs without a Tailscale account: `go run ./cmd/sim-harness` in
  `go/`, then the app with `-controlURL http://127.0.0.1:8977 -authKey
  tskey-auth-local-simulator -hostname notte-exit-sim -autostart YES`.
- On a device: `xcrun devicectl device process launch ... <bundle> --
  -authKey ...` needs the `--`; the phone must be unlocked to install or
  launch. Xcode cannot register App Groups when signing with an App Store
  Connect API key (mode B needs one); create the group in the developer
  portal first.
- Mode B (packet tunnel) cannot run on the Simulator.

Setup, design and test results: [exit-kit/ios/docs](exit-kit/ios/docs).
