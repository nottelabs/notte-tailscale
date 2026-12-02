# Consent screen and privacy policy section

Copy for the in-app disclosure shown before the exit node starts, and a section to add to your privacy policy. Both are templates: replace the bracketed parts, remove lines that are not true for your app, and have them reviewed by whoever is responsible for your privacy policy. Using them does not guarantee App Store or Google Play approval.

They are written to meet the disclosure rules in [ios.md](ios.md) (App Store guideline 5.4 and 5.1) and [android.md](android.md) (Google Play VpnService and User Data policies).

Settings paths differ between iOS versions and Android devices. Check them on the devices you support.

## Where the screen goes

1. The user opens the feature in normal use, for example from a "Browse from my connection" row on the main screen. Do not hide it in settings.
2. The app shows the disclosure below, on its own screen, not combined with other permissions or terms.
3. The user taps the consent button. Nothing starts before this tap.
4. The app asks for the system VPN permission (the iOS "Add VPN Configurations" prompt, or the Android `VpnService.prepare` dialog).
5. The exit node starts, and the app shows that it is on (and on Android, a persistent notification with a stop action).

If the user taps "Not now", presses back, swipes the screen away or leaves the app, treat it as no. Show the disclosure again the next time they open the feature. Record each consent with the disclosure version and time, so you can show what the user agreed to.

Show the disclosure again if what passes through the device, who can see it, or how it is used changes.

## Disclosure screen copy

```text
Let your agent browse from your connection

When this is on, your [service name] browser agent visits websites through
this device's internet connection, so websites see your connection, as if
you were browsing yourself.

What passes through this device
- Web traffic from browser sessions you start from your [service name]
  account. Nobody else's traffic.
- It is encrypted between the agent and this device. Most websites also
  encrypt it (HTTPS).
- Your own apps and browsing are not affected and do not go through the
  agent.
- The agent cannot reach this device's files or other devices on your
  home network.

Who sees what
- Websites the agent visits see this connection's IP address and
  approximate location, as they would if you visited them.
- [Service name] runs the agent and sees the pages it visits, as it does
  for every session. It also sees this connection's IP address.
- [Coordination server, for example Tailscale] sees that this device is
  connected and its IP address, not the traffic.
- [App name] does not log, sell or share the traffic. [If true: Your
  internet provider sees the encrypted connection, not its contents.]

Battery and data
- While the agent browses, this device sends and receives the pages it
  loads. This uses battery and counts toward your data plan.
- [If offered: Run only on Wi-Fi. Run only while charging.]

Stop at any time
- Turn it off here, [Android: from the notification,] or in
  [iOS: Settings > General > VPN & Device Management]
  [Android: your device's VPN settings].
- Removing this device from your account stops it for good.

[Privacy policy]

[ Turn on ]          [ Not now ]
```

If your screen is too small for every line, keep these: what passes through the device and whose traffic it is, who sees what, battery and data, how to stop, and the link to the privacy policy. Store review rules require them on the screen itself, not only in the privacy policy.

## Status and notification copy

In-app status while the exit node is on:

```text
Your agent can browse from this connection. [Turn off]
```

Android persistent notification:

```text
Title: Agent browsing from this connection
Text:  Only your [service name] sessions use it. Tap to stop.
Action: Stop
```

When the user turns it off:

```text
Turned off. Your agent no longer browses from this connection.
```

## Privacy policy section template

```markdown
## [Feature name]

[Feature name] is an optional feature that lets your own [service name]
browser agent browse websites from your device's internet connection. It is
off by default and starts only after you turn it on in the app.

### How it works

When you turn it on, the app creates a VPN configuration on your device and
connects it to your private network as a Tailscale exit node. Web traffic
from browser sessions you start from your [service name] account leaves the
internet through your connection. The traffic is encrypted between the agent
and your device (WireGuard). The feature does not change where your
device's own traffic or other apps' traffic goes, and the agent cannot reach
your device or other devices on your local network.

### What we collect

- Your account identifier, to connect the device to your account.
- A device identifier and the device's IP addresses, kept by the
  coordination service ([Tailscale / your self-hosted control server]) so
  the agent can reach the device.
- [If true: The time the feature was turned on and off, and the amount of
  data forwarded, to show you usage in the app.]
- A record of your consent: the version of the disclosure you saw and when
  you agreed.

We do not log, store or inspect the content or destinations of the traffic
forwarded through your device.

### Who receives data

- Websites your agent visits see your connection's IP address and
  approximate location.
- [Service name] runs the browser agent. It sees the pages the agent visits
  and your connection's IP address, as described in [link to its privacy
  policy].
- [Coordination service] receives the device identifier and IP addresses
  listed above, as described in [link to its privacy policy].

We do not sell, use or disclose to third parties any data from this feature
for any other purpose, including advertising, analytics or profiling. We do
not share your connection with other users or companies, and we do not pay
or reward users for bandwidth.

### Battery and data use

While the agent browses, your device sends and receives the pages it loads.
This uses battery and counts toward your data plan. [If offered: You can
limit the feature to Wi-Fi or to when the device is charging.]

### How to stop

- Turn the feature off in the app at any time. [Android: You can also stop
  it from the notification.]
- Remove the VPN configuration in [iOS: Settings > General > VPN & Device
  Management] [Android: your device's VPN settings].
- Remove the device from your account in [where], which deletes its
  device identifier from the coordination service within [period].
- To delete your account and the data above, [how].

### Retention

[Account and device identifiers: how long, and what deletes them.]
[Consent records: how long.]
[Usage counts, if any: how long.]
```

## Checklist

- [ ] The screen is shown in normal use, before any system VPN prompt.
- [ ] It is a separate screen, not combined with other permissions or terms.
- [ ] Consent needs a tap on an explicit button. Back, swipe away and timeouts mean no.
- [ ] Nothing starts before consent, and "Not now" leaves the feature off.
- [ ] Every statement on the screen is true for your build (whose traffic, who sees what, local network, logging).
- [ ] The privacy policy link on the screen works and contains the section above.
- [ ] Consent records keep the disclosure version and time.
- [ ] The off switch works from every place the screen says it does.
