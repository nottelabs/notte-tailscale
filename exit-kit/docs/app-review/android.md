# Google Play review: Android apps that run an exit node

This guide is for an Android app that runs a Tailscale exit node so that the user's own Notte browser sessions browse from the user's own connection, after the user turns it on.

It lists the Google Play policies that apply, how to answer the VpnService and foreground service declarations, a Data safety mapping and a declaration template. It does not guarantee approval: Google Play decides each submission, and its policies change. Read the linked sources before you submit.

Sources were checked on 2026-12-02. Items marked **Not confirmed** are our reading, with no Google text that settles them.

## What the feature does, in review terms

- The app extends [`VpnService`](https://developer.android.com/reference/android/net/VpnService). While it is on, the device acts as a Tailscale exit node: web traffic from the user's own Notte browser sessions leaves the internet from this device's connection.
- It is off until the user reads a disclosure screen, agrees, and accepts the Android VPN prompt. The user can turn it off in the app, from the notification, or in Android's VPN settings.

Before you describe the feature this way, check that each of these is true in your build:

- Only the signed-in user's own agent sessions can use this exit node. No other customer, user or service sends traffic through it.
- The user is not paid or rewarded for bandwidth, and the app does not sell access to the connection.
- The agent can reach the internet through the exit node, but not the device itself or other devices on the user's local network. In Tailscale access rules, grant `autogroup:internet` rather than the device. Test it from an agent session against an address on the user's network.
- Running the exit node does not change where the phone's own traffic goes.
- The app does not log the content or destinations of the traffic it forwards, and does not touch other apps' traffic.
- The app contains no SDK that routes third-party traffic through the device. Check every SDK you ship.

If one of these is not true, the framing below does not describe your app, and you should not use it.

## Policies that apply

### Proxy services and the 2026 residential proxy enforcement

The [Device and Network Abuse policy](https://support.google.com/googleplay/android-developer/answer/16559646) prohibits apps that "interfere with, disrupt, damage, or access in an unauthorized manner" the user's device, other devices, networks or services. It lists this as a common violation:

> Apps that facilitate proxy services to third parties may only do so in apps where that is the primary, user-facing core purpose of the app.

Google acted against residential proxy networks in 2026. On January 28, 2026, Google's Threat Intelligence Group [described the disruption of the IPIDEA network](https://cloud.google.com/blog/topics/threat-intelligence/disrupting-largest-residential-proxy-network): Play Protect "automatically warns users and removes applications known to incorporate IPIDEA SDKs, and blocks any future install attempts." The post explains what Google objected to: SDKs that "surreptitiously enroll user devices", VPN apps that joined devices to the network "without clear disclosures to the end user, nor is it the primary function of the application", and claims of consent that were not backed by "transparent, auditable proof of user consent". It also warns users about apps "that offer payment in exchange for 'unused bandwidth' or 'sharing your internet.'"

What this means for this app:

- Make the exit node a visible, named, user-facing feature, described in the Play listing, with its own screen and an on/off control. Never run it silently or inside an unrelated app as a side feature.
- Route only the user's own agent sessions. Do not offer the connection to anyone else.
- Keep a record that the user agreed (the disclosure version and time), so you can show consent if Google asks.

**Not confirmed:** whether Google Play treats the agent service as a "third party" under the proxy rule. The traffic belongs to the user's own agent, but it runs on another company's servers. If the exit node is not the primary purpose of your app, a reviewer may read it as a proxy service for a third party. Plan for that: describe it as a remote-access feature the user controls (below), and be ready to explain it in the declaration.

### VpnService

The [VpnService policy](https://support.google.com/googleplay/android-developer/answer/16558241) (in "Permissions and APIs that Access Sensitive Information") says: "Only apps that use the VpnService and have VPN as their core functionality can create a secure device-level tunnel to a remote server." It lists exceptions for apps that need a remote server for core functionality, including "Network related tools (for example, remote access)".

All apps that use VpnService must:

- "Document use of the VpnService in the Google Play listing"
- "encrypt the data from the device to VPN tunnel end point" (Tailscale uses WireGuard)
- follow all Developer Program Policies, including Ad Fraud, Permissions and Malware.

VpnService must not be used to "Collect personal and sensitive user data without prominent disclosure and consent", or to "Redirect or manipulate user traffic from other apps on a device for monetization purposes".

Every app that uses VpnService must also submit the VpnService declaration in Play Console. The [declaration guide](https://support.google.com/googleplay/android-developer/answer/12564964) lists its questions and asks for two videos of 90 seconds or less: one showing the app opened and the VPN in use, and one showing the prominent disclosure, the consent flow, and the decline flow. "If you change how your app uses this API, you must submit the form again with updated and accurate information." A template is below.

### Organization account

The [Play Console Requirements](https://support.google.com/googleplay/android-developer/answer/10788890) say: "When creating your Play Console account, developers providing the following services must register as an Organization:" and list "Apps approved to use the VpnService class." Publish from an organization account with a D-U-N-S number.

### Prominent disclosure and consent

The [User Data policy](https://support.google.com/googleplay/android-developer/answer/10144311) and the VpnService declaration guide set the same rules for the in-app disclosure. It must:

- be inside the app, not only in the store listing, on a website, in a privacy policy or in terms of service
- be shown during normal use, without the user going through menus or settings
- describe the data accessed or collected and explain how it is used and shared
- be a separate disclosure for the VpnService, not bundled with other data disclosures
- require an affirmative action to consent (for example, tap to accept or tick a box)
- come immediately before the consent request and the VPN permission prompt

The User Data policy also says that leaving the disclosure, including "tapping away or pressing the back or home button", is not consent, and consent cannot come from messages that dismiss or expire on their own. Copy for this screen is in [consent-screen.md](consent-screen.md).

### Foreground service type

Since Android 14, every foreground service must declare a type in the manifest and hold the matching permission ([foreground service types](https://developer.android.com/develop/background-work/services/fgs/service-types)).

The sample in [`../../android`](../../android) runs Tailscale's userspace node in a plain foreground service, without `VpnService`, so it declares `specialUse` with a subtype that says what the service does:

```xml
<uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_SPECIAL_USE" />

<service
    android:name=".ExitNodeService"
    android:exported="false"
    android:foregroundServiceType="specialUse">
    <property
        android:name="android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE"
        android:value="Shares this device's internet connection with the user's own browser agent, which the user turned on and can stop from the notification." />
</service>
```

`systemExempted` is documented for "VPN apps (configured using **Settings > Network & Internet > VPN**)". It fits only if your app builds the exit node on `VpnService`, as the open source Tailscale Android app does; the sample does not.

The [Device and Network Abuse policy](https://support.google.com/googleplay/android-developer/answer/16559646) lists the conditions for using a foreground service: it "provides a feature that is beneficial to the user and relevant to the core functionality of the app", "is initiated by the user or is user perceptible", "can be terminated or stopped by the user", "can't be interrupted or deferred by the system without causing a negative user experience", and "runs only for as long as necessary to complete the task". Only "foreground service types systemExempted or shortService" are exempt from those criteria, so a `specialUse` service must meet them.

The [foreground service declaration](https://support.google.com/googleplay/android-developer/answer/13392821) applies to apps that target Android 14 and above, and asks for each declared type: a description of the feature, the user impact if the system defers or interrupts it, a video of the feature, and a use case. A template is below.

**Not confirmed:**

- How Play reviews this `specialUse` subtype in practice.
- Whether other services in your app (for example a WorkManager foreground worker) need their own type. Declare a type for each foreground service you run.

### Battery

The Device and Network Abuse policy lists "Apps that are not eligible for allowlisting and attempt to bypass system power management" as a violation. Do not ask the user to exempt the app from battery optimization unless you have checked that your app is eligible. Show the battery and data cost on the disclosure screen and let the user limit when the exit node runs (for example, only on Wi-Fi or only while charging). The limits are suggestions, not a Google requirement.

## How to describe the feature

Describe what the user gets: their own browser agent can browse from their own connection, with their consent, for example to see the same prices, language and site behavior they see at home. It is a remote-access and automation feature for the user's own agent. In the VpnService declaration, this matches "Network-related tools (including remote access)".

Do not describe it as bandwidth sharing, earning from an unused connection or a residential proxy. Those describe the proxyware Google acted against in 2026.

| Use | Avoid |
| --- | --- |
| "Let your agent browse from your connection" | "Share your bandwidth" |
| "Only your own agent sessions use it" | "Earn rewards for your connection" |
| "Turn it off at any time" | "Residential IP", "proxy network", "peer network" |
| "Your agent sees websites as you do" | "Unblock", "bypass", "avoid detection" |

## Play listing text

The VpnService policy requires the listing to document the VPN use. Add a paragraph like this to the full description:

```text
[Feature name] (optional): when you turn it on, this app uses Android's
VpnService to run a private, encrypted connection (Tailscale, WireGuard)
so that your own [service name] browser agent can browse websites from your
internet connection. Only agent sessions you start from your account use it.
The app does not log, sell or share this traffic, does not change where your
phone's own traffic goes, and you can turn it off at any time.
```

## Play Console declaration template

### VpnService declaration

Questions follow the [declaration guide](https://support.google.com/googleplay/android-developer/answer/12564964). Check the live form before you submit: its wording can differ.

| Question | Answer |
| --- | --- |
| Is providing a VPN the core functionality of your application? | No, unless the exit node is your app's main purpose. |
| Which permitted functionality does your app provide? | Network-related tools (including remote access). |
| Explanation (if asked) | See the text below. |
| Video of the app and the VPN in use (90 seconds or less) | Open the app, turn the feature on, start an agent session that opens an IP lookup page and shows the device's public IP, turn it off. |
| What data does your VPN service collect or share? | Answer from your Data safety mapping below. If the app does not store or send anything from the forwarded traffic, say so. |
| Video of the prominent disclosure (90 seconds or less) | Open the app, go to the disclosure in normal use, scroll slowly so all text is readable, tap the consent button, accept the Android VPN prompt. Then show the decline path and how the disclosure appears again. |
| Does your application redirect or manipulate user traffic from other apps on a device for monetization purposes? | No. |

Explanation text:

```text
[App name] offers an optional remote-access feature, "[feature name]". When
the user turns it on, the app uses VpnService to run a Tailscale exit node
(WireGuard, encrypted from the remote peer to this device). The user's own
browser agent, which they start from their [service name] account, then
browses websites from the user's own internet connection.

- Only agent sessions started by the signed-in user can use this device.
  No other user, customer or service sends traffic through it.
- The feature does not route the device's own traffic or other apps'
  traffic, and the agent cannot reach the user's local network.
- The app does not log, store, sell or share the forwarded traffic, and does
  not modify ads or any app's traffic. Users are not paid for bandwidth.
- The feature is off by default. It starts only after a separate in-app
  disclosure and an affirmative consent, followed by the Android VPN prompt.
  The user can stop it in the app, from the persistent notification, or in
  Android VPN settings.
```

### Foreground service declaration

Use this when Play Console asks you to declare the exit node service's foreground service type.

| Field | Answer |
| --- | --- |
| Foreground service type | `specialUse`, subtype as in the manifest above (`systemExempted` only if your service is a `VpnService`) |
| Description of the feature | Keeps the user-enabled exit node connection running so the user's own browser agent can browse from the user's connection. A persistent notification shows while it runs and has a stop action. |
| Impact if the system defers the task | The user's agent sessions cannot start from the user's connection. They fail or run from another network, which is what the user turned the feature on to avoid. |
| Impact if the system interrupts the task | Agent sessions in progress lose their connection and the pages they were loading. |
| Video | Turn the feature on in the app, show the notification, start an agent session, stop the feature from the notification. |

## Data safety form mapping

Google's [Data safety guide](https://support.google.com/googleplay/android-developer/answer/10787469) defines "collect" as transmitting data from your app off the user's device, including through SDKs. Exceptions include data that is processed only on the device, and data processed ephemerally: "only stored in memory and retained for no longer than necessary to service the specific request in real-time". Ephemeral data is still entered in the form but not shown to users. Transfers to a service provider that processes data on your behalf, or that the user initiates and expects, are not "sharing".

Map your own build. This table is a starting point, not an answer:

| Data type | Typical answer | Why |
| --- | --- | --- |
| Traffic forwarded for the agent (page contents, destinations) | Not collected or shared, if the app and your servers do not keep it | It is forwarded in real time and not stored. If you log destinations or byte counts per site, re-evaluate. |
| Personal info: User IDs | Collected, required, App functionality | The app signs the user in to tie the device to their account. |
| Device or other IDs | Likely collected, required, App functionality | The coordination server keeps a node identity for the device. Check what your tailnet's admin console stores per device. |
| Location: Approximate location | Only if you use the IP address for location | Google: "Approximate location that is inferred, such as via IP address or Access Point Name, must be disclosed here." |
| App info and performance: Crash logs, Diagnostics | Only if you send them | Declare if an SDK sends crash or performance reports. |
| App activity: App interactions | Only if you send analytics | For example, events for turning the exit node on and off. |
| Web browsing history | **Not confirmed** | Google defines it as "Information about the websites a user has visited". The sites the agent visits are kept by the agent service, not sent from this app. If the app shows or syncs the agent's history, declare it. |

Also answer:

- **Is all of the user data collected by your app encrypted in transit?** Yes, if every connection (tunnel, API, coordination server) uses encryption.
- **Do you provide a way for users to request that their data is deleted?** Describe how a user removes the device and deletes the account.

## Video and submission checklist

- [ ] Organization developer account.
- [ ] VpnService declaration submitted, with both videos (90 seconds or less each).
- [ ] Foreground service type declared in the manifest; Play Console declaration filled if asked.
- [ ] Play listing describes the VPN use.
- [ ] Disclosure screen meets every rule above, and the decline path works.
- [ ] Data safety form matches what the app and its SDKs send.
- [ ] Every SDK checked: none routes traffic for anyone else.
- [ ] Demo account with an agent session the reviewer can start, and backends running during review (App access section in Play Console).
- [ ] Privacy policy includes the section from [consent-screen.md](consent-screen.md).

## Sources

- [Device and Network Abuse](https://support.google.com/googleplay/android-developer/answer/16559646) (proxy services, foreground services, power management)
- [Permissions and APIs that Access Sensitive Information](https://support.google.com/googleplay/android-developer/answer/16558241) (VpnService)
- [Understanding Google Play's VpnService policy](https://support.google.com/googleplay/android-developer/answer/12564964) (declaration form and videos)
- [Play Console Requirements](https://support.google.com/googleplay/android-developer/answer/10788890) (organization accounts)
- [User Data](https://support.google.com/googleplay/android-developer/answer/10144311) (prominent disclosure and consent)
- [Understanding foreground service and full-screen intent requirements](https://support.google.com/googleplay/android-developer/answer/13392821)
- [Provide information for Google Play's Data safety section](https://support.google.com/googleplay/android-developer/answer/10787469)
- [Foreground service types](https://developer.android.com/develop/background-work/services/fgs/service-types) (Android Developers)
- [No Place Like Home Network: Disrupting the World's Largest Residential Proxy Network](https://cloud.google.com/blog/topics/threat-intelligence/disrupting-largest-residential-proxy-network) (Google Threat Intelligence Group, January 28, 2026)
- [Tailscale Android app manifest](https://github.com/tailscale/tailscale-android/blob/main/android/src/main/AndroidManifest.xml) (`systemExempted` VpnService)
