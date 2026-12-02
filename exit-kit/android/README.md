# Android exit node

A sample Android app that runs a [Tailscale exit node](https://tailscale.com/kb/1103/exit-nodes) inside your own app, so Notte browser sessions you start for a user browse from that user's phone connection. Sites then see the phone's IP address.

```
Notte session ──(your tailnet, WireGuard)──> this app on the user's phone ──> website
 tag:notte                                     tag:notte-exit                 sees the phone's IP
```

The app:

- shows a consent screen before anything is shared,
- joins your tailnet once with a one-time auth key that your backend provides,
- advertises itself as an exit node (`0.0.0.0/0` and `::/0`) without a VPN: no `VpnService`, no system VPN icon, the phone's own traffic is untouched,
- forwards the sessions' TCP and UDP traffic to public internet addresses from the phone, and refuses private and local addresses,
- reports its stable node ID, whether it is online and whether the tailnet approved its exit routes,
- runs in a foreground service with a persistent notification and a Stop button,
- can stop (keeps its identity) or leave the tailnet (deletes its identity).

| Path | What it is |
| --- | --- |
| [`go/exitnode/`](go/exitnode/) | The Tailscale node, in Go, bound to Kotlin with gomobile. |
| [`go/build-aar.sh`](go/build-aar.sh) | Builds `app/libs/exitnode.aar` from the Go package. |
| [`app/`](app/) | The Android app: consent screen, foreground service, status screen. |

## Why tsnet and gomobile

The node is Tailscale's [`tsnet`](https://pkg.go.dev/tailscale.com/tsnet) library, a full Tailscale node with its own userspace network stack, compiled into an Android library with [gomobile](https://pkg.go.dev/golang.org/x/mobile/cmd/gomobile).

- **Least custom code.** gomobile generates the Kotlin-callable classes (`exitnode.Node`, `exitnode.Status`) from a small Go API. Tailscale's own Android app is built the same way.
- **libtailscale was the alternative.** [libtailscale](https://github.com/tailscale/libtailscale) wraps tsnet in a C API. On Android that means building it with the NDK and writing JNI glue by hand, and its C API has no call to advertise exit routes or forward traffic, so it would need the same Go changes as here plus the C and JNI layers.
- **No VpnService.** An exit node receives traffic; it does not need to capture the phone's own traffic. Userspace networking needs no VPN permission and does not take the phone's single VPN slot.

One part is not stock tsnet: tsnet drops traffic that is not addressed to the node itself, so out of the box it cannot be an exit node. [`forward.go`](go/exitnode/forward.go) wraps tsnet's flow handlers so flows to allowed public addresses go to the network stack's own forwarding, the code `tailscaled` uses as an exit node in userspace mode. It reaches that stack through `tsnet.Server.Sys()`, which Tailscale documents as not a stable API. `go.mod` pins the Tailscale version, and the tests below fail if an upgrade stops forwarding.

## Setup

### 1. Tailnet policy

The tailnet needs:

- a tag for exit devices, `tag:notte-exit`, and one for Notte sessions, `tag:notte`,
- `autoApprovers.exitNode` listing `tag:notte-exit`, so a phone's exit routes are approved without an admin,
- a grant or ACL letting `tag:notte` reach `autogroup:internet`, and nothing letting anyone reach `tag:notte-exit` devices or their networks.

Notte's side, including the OAuth client that sessions join with, is in [Proxies: Tailscale](https://docs.notte.cc/features/sessions/proxies#tailscale-tsnet-proxies).

### 2. Give the app a one-time auth key

For each user who turns sharing on, your backend gets an auth key and passes it to your app over your own authenticated API. The key must be:

- **one-time** (not reusable), so a leaked key cannot add more devices,
- **pre-approved**, so the device joins without an admin,
- **tagged** `tag:notte-exit`, so the policy approves its exit routes and key expiry is off,
- **not ephemeral**, so the device and its node ID survive restarts.

With a Tailscale OAuth client that has the `auth_keys` scope and owns `tag:notte-exit`, that is [`POST /api/v2/tailnet/-/keys`](https://tailscale.com/api#tag/keys/post/tailnet/{tailnet}/keys) with `reusable: false`, `ephemeral: false`, `preauthorized: true` and `tags: ["tag:notte-exit"]`. Keep the expiry short (minutes); the app uses the key once, within seconds.

The app never stores the key. It passes it to `Node.start` on the first start; after that the node's identity lives in the app's private files and later starts pass `""`.

### 3. Build the Go library

Needs Go (the version in `go/go.mod`; with the default `GOTOOLCHAIN=auto`, any recent Go fetches it), the Android SDK and the NDK.

```sh
export ANDROID_HOME=~/Library/Android/sdk           # or your SDK path
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/<version>"
./go/build-aar.sh                                    # writes app/libs/exitnode.aar
```

### 4. Build the app

Open this `android/` directory in Android Studio, or:

```sh
./gradlew assembleDebug
```

The sample's main screen has a field for the auth key so you can try it by hand. In your app, replace it with a call to your backend.

### 5. Store the node ID and start sessions

Once a status has a node ID and `exitApproved` is true, send the node ID to your backend (see `StatusBus` in the app). Start Notte sessions for that user with it as the exit node:

```sh
curl -X POST https://api.notte.cc/sessions/start \
  -H "Authorization: Bearer $NOTTE_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{"proxies": [{"type": "tailnet", "exit_node": "nAbCd1EfGh11CNTRL"}]}'
```

The node ID stays the same across app restarts and network changes. It changes only after **Remove this phone** (Leave) or a reinstall.

## Run against a local test tailnet on the emulator

Build the AAR first. From the repository root, start the local coordination server, relay, and test peer:

```sh
(cd exit-kit/ios/go && go run ./cmd/sim-harness -exit-hostname android-exit \
  -allow-keyless-restarts -url https://example.com/ -repeat 5s)
```

With the Android emulator booted, forward the coordination server port and
the relay port printed as `DERP httpsrv listener`. Install a debug build
pointed at that server:

```sh
adb reverse tcp:8977 tcp:8977
relay_port=38349 # replace with the printed port
adb reverse "tcp:$relay_port" "tcp:$relay_port"
cd exit-kit/android
./gradlew -PexitKitControlUrl=http://127.0.0.1:8977 :app:installDebug
```

Open Exit Kit and enter the test key printed by the harness. After you turn
on sharing, the harness approves the routes and sends HTTPS requests through
the app. The coordination server override applies only to debug builds.

## Using the library in your app

```kotlin
// Once, before starting: the interface list (Android blocks the node from reading it).
exitnode.Exitnode.setInterfaces(NetworkReporter.describeInterfaces())

val node = exitnode.Exitnode.newNode(File(filesDir, "tailscale").path, "android-exit")
node.start(authKeyOrEmpty) { status ->   // blocks until joined; call off the main thread
    // status.state, status.nodeID, status.online, status.exitApproved, status.error
}
node.networkChanged("wlan0")            // on every default network change
node.stop()                             // keeps the identity
node.leave()                            // logs out and deletes the identity
```

To interrupt a pending join, call `node.cancelStart()` from another thread.
Wait for `start()` to return before calling `stop()` or `leave()`.

`ExitNodeService` in the sample wires all of this to a foreground service and a `ConnectivityManager` callback.

## Consent and Google Play

Google Play allows apps to share the device's connection only when that is a main, disclosed purpose of the app and the user agrees to it in the app. The sample:

- shows [`ConsentActivity`](app/src/main/java/com/example/exitkit/ConsentActivity.kt) before the node first starts, with what is shared, who uses it, what it costs in data and battery, that Tailscale receives logs, and how to stop. Keep every point when you adapt the wording. Bump `Consent.VERSION` when the meaning changes, so users accept again.
- keeps a notification visible while sharing runs, with a Stop action.
- offers **Remove this phone**, which stops sharing, logs the device out and withdraws consent.

Also expect to:

- declare the foreground service type `specialUse` in the Play Console with the same explanation as the manifest's `PROPERTY_SPECIAL_USE_FGS_SUBTYPE`. Other types do not fit: `dataSync` stops after 6 hours a day on Android 15, and `systemExempted` is for VPN apps.
- describe the sharing in your store listing and your Data safety form.

None of this has been through a Play review yet.

## Battery

Android pauses network access for apps it considers idle (Doze and App Standby), and some manufacturers stop background apps more aggressively. A foreground service helps, but sharing may still pause when the phone sits unused.

The sample shows whether the app is exempt from battery optimization and opens the system settings list where the user can exempt it (`Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS`, no extra permission). Asking directly with `ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` needs the `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` permission, which Google Play only accepts for some kinds of apps; check the current policy before adding it. For manufacturer-specific settings, [dontkillmyapp.com](https://dontkillmyapp.com) lists the steps per brand.

The node holds no wake lock. Whether the CPU sleeping between packets hurts sessions has not been measured.

## Limits

- **TCP and UDP only.** Sessions can reach public addresses over TCP and UDP. ICMP (ping) is not forwarded.
- **No private destinations.** Tailscale already keeps exit node traffic away from the phone's own LAN and private ranges; the app also refuses private, loopback, link-local, carrier-grade NAT, Tailscale, multicast and NAT64 addresses (`allowPublicDestination` in `forward.go`).
- **Mobile data.** Everything the agent downloads counts against the user's data plan when the phone is not on Wi-Fi. The sample has no Wi-Fi-only switch.
- **Throughput.** Traffic goes through a userspace network stack and, when a direct connection cannot be made, through Tailscale's relays. Expect less than the phone's full speed.
- **Logs.** tsnet uploads its logs to Tailscale, as Tailscale's own apps do. The consent text says so. Setting the environment variable `TS_NO_LOGS_NO_SUPPORT=true` (with `android.system.Os.setenv`, before the first call into the library) turns the upload off, at the cost of Tailscale support; then drop that point from the consent text.
- **Reboots.** Sharing does not restart after the phone reboots until the user opens the app. A boot receiver could restart it; check Android's limits on starting foreground services at boot first.
- **Starting while offline.** `start()` gives up after 90 seconds without a connection to Tailscale, and the sample's service then stops. Your app should start it again when the network returns.
- **Leaving while offline.** `leave()` deletes the identity on the phone even when it cannot reach Tailscale, but the device then stays listed in the tailnet. Delete it from your backend with the Tailscale API.
- **Unstable Tailscale API.** See [Why tsnet and gomobile](#why-tsnet-and-gomobile). Run the Go tests after every Tailscale upgrade.
- **Library size.** The AAR has the Go runtime and Tailscale for four ABIs. Use Android App Bundles so each phone downloads one.

## What is tested and what is not

Tested on a computer, by `go test ./...` in `go/`, also run in CI ([`tests.yml`](../../.github/workflows/tests.yml)):

- An in-process Tailscale control server, a relay server and a second tsnet node standing in for a Notte session. The session uses the node as its exit node, with direct dialing from its host blocked, and reaches `1.1.1.1` over TCP (HTTP) and UDP (DNS). (This part skips when the machine is offline.)
- A refused destination fails.
- The node advertises both exit routes, reports `Running`, its node ID and `exitApproved` once the routes are approved.
- Stop, then start without a key, keeps the node ID. Leave, running or stopped, logs out and deletes the identity.
- A wrong auth key fails `Start` with `Error` and the node can start again with the right key. A second `Start` is refused. `exitApproved` stays false until the routes are approved. The listener hears only status changes.
- Cancelling a stalled first join returns promptly and still requires a key for the next start.
- The destination policy, the route check and the parser for the interface list.

Build checks:

- `go/build-aar.sh` (gomobile bind, NDK r27c) produces the AAR for all four ABIs, about 35 MB.
- `./gradlew assembleDebug assembleRelease lintDebug` succeeds with Gradle 8.11.1, AGP 8.9.1, JDK 17 and SDK platform 35, including the minified release build. Lint reports only newer versions of the AndroidX dependencies, which need a newer `compileSdk`.

The debug app was tested on an Android 15 x86-64 emulator with 16 KB pages
and compatibility mode disabled. The local test peer forwarded HTTPS and UDP
DNS. Testing covered foreground and background sharing, both Stop controls,
a keyless restart with the same node ID, and removal during a stalled join.

Not yet verified on a real phone:

1. **Exit traffic.** A Notte session with the phone's node ID sees the phone's public IP (for example on `https://api.ipify.org`), on Wi-Fi and on mobile data. Name resolution in the session works through the phone.
2. **UDP and HTTP/3.** A site served over QUIC loads, either over UDP or after falling back to TCP.
3. **Background survival.** Sharing keeps working with the screen off for an hour, after the app is swiped away, in forced Doze (`adb shell dumpsys deviceidle force-idle`), and on brands with aggressive battery management. After the process is killed (`adb shell am kill com.example.exitkit`), Android restarts the service and the node rejoins without a key.
4. **Battery.** Drain per hour while sharing and idle, and while a session browses, compared with sharing off (`adb shell dumpsys batterystats`).
5. **Mobile throughput and latency.** Download speed and added latency through the phone on mobile data, and whether the session connects directly or through a Tailscale relay on carrier-grade NAT.
6. **Network changes.** Moving between Wi-Fi and mobile data: the node reconnects, keeps its node ID, and new session traffic leaves from the new network.
7. **Interface list.** On Android 11 and later the node sees the phone's interfaces from `NetworkReporter` (its log lists `wlan0` or `rmnet...`).
8. **Android versions.** The foreground service starts on Android 8 to 15; with notifications denied on Android 13+, sharing still runs and the in-app Stop works.
9. **Leave.** The device disappears from the Tailscale admin console after **Remove this phone**.
10. **Release build.** The minified release build (R8 with `proguard-rules.pro`) runs and can call into the Go library.
11. **Play review** of the consent flow and the `specialUse` declaration.
