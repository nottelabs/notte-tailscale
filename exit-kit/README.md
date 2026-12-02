# Exit kit

Sample code for running a Tailscale exit node inside your own app, so Notte browser sessions can browse from your users' own connections.

The app joins your tailnet with a one-time auth key that your backend creates, advertises itself as an exit node, and reports its stable node ID. Use that ID as the `exit_node` of a Tailscale proxy in Notte. The tailnet side (tags, auto-approval and isolation for `tag:notte-exit`) is in this repository's [policy](../policy/notte.hujson) and [Terraform module](../terraform).

The iOS kit has run end to end on a real iPhone on cellular, in both modes, with production Notte sessions. The Android sample has not run on a real phone yet. Each README lists what is tested and what is not.

## iOS

[`ios/`](ios) has `NotteExitKit`, a Swift package that runs a Tailscale exit node in your app on top of Tailscale's TailscaleKit (libtailscale), plus two samples: in the app while it is in the foreground, and in a packet tunnel extension for always-on use (app closed, phone locked). Both were tested on an iPhone on cellular with Notte sessions browsing through it. Start with [ios/README.md](ios/README.md); setup, design and test results are in [ios/docs](ios/docs).

## Android

[`android/`](android) is a sample Android app that runs the exit node in a foreground service, with Tailscale's userspace node (tsnet) built into an Android library with gomobile. It needs no VPN permission. It shows a consent screen first, joins your tailnet with a one-time auth key from your backend, advertises itself as an exit node and reports its stable node ID. See [android/README.md](android/README.md) for setup, limits and what still needs testing on a real phone.

## App review

Guides for getting such an app through review: [iOS](docs/app-review/ios.md), [Android](docs/app-review/android.md), [consent screen and privacy policy](docs/app-review/consent-screen.md). They do not guarantee approval.
