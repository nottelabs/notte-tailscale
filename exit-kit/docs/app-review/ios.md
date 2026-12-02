# App Store review: iOS apps that run an exit node

This guide is for an iOS app that runs a Tailscale exit node so that the user's own Notte browser sessions browse from the user's own connection, after the user turns it on.

It lists the App Store Review Guidelines that apply, how to describe the feature to App Review, a review-notes template, a demo checklist and an App Privacy mapping. It does not guarantee approval: App Review decides each submission, and the guidelines change. Read the linked sources before you submit.

Sources were checked on 2026-12-02. The App Review Guidelines page then showed "Last Updated: October 16, 2026". Items marked **Not confirmed** are our reading, with no Apple text that settles them.

## What the feature does, in review terms

- The app adds a VPN configuration with the Network Extension framework. The tunnel runs in a Packet Tunnel Provider app extension.
- While it is on, the device acts as a Tailscale exit node: web traffic from the user's own Notte browser sessions leaves the internet from this device's connection.
- It is off until the user reads a disclosure screen and turns it on. The user can turn it off in the app at any time, and iOS also lets them remove the VPN configuration in Settings (General > VPN & Device Management).

Before you describe the feature this way, check that each of these is true in your build:

- Only the signed-in user's own agent sessions can use this exit node. No other customer, user or service sends traffic through it.
- The user is not paid or rewarded for bandwidth, and the app does not sell access to the connection.
- The agent can reach the internet through the exit node, but not the device itself or other devices on the user's local network. In Tailscale access rules, grant `autogroup:internet` rather than the device. Test it from an agent session against an address on the user's network.
- Running the exit node does not change where the phone's own traffic goes.
- The app does not log the content or destinations of the traffic it forwards.

If one of these is not true, the framing below does not describe your app, and you should not use it.

## Guidelines that apply

### 5.4 VPN Apps

The full text of [guideline 5.4](https://developer.apple.com/app-store/review/guidelines/#vpn-apps):

> Apps offering VPN services must utilize the NEVPNManager API and may only be offered by developers enrolled as an organization. You must make a clear declaration of what user data will be collected and how it will be used on an app screen prior to any user action to purchase or otherwise use the service. Apps offering VPN services may not sell, use, or disclose to third parties any data for any purpose, and must commit to this in their privacy policy. VPN apps must not violate local laws, and if you choose to make your VPN app available in a territory that requires a VPN license, you must provide your license information in the App Review Notes field. Parental control, content blocking, and security apps, among others, from approved providers may also use the NEVPNManager API. Apps that do not comply with this guideline will be removed from the App Store and blocked from installing via alternative distribution and you may be removed from the Apple Developer Program.

What it means for this app:

| Requirement | What to do |
| --- | --- |
| Organization developer account | Submit from an Apple Developer Program account enrolled as an organization, not as an individual. |
| Use the Network Extension VPN API | Manage the configuration with [`NETunnelProviderManager`](https://developer.apple.com/documentation/networkextension/netunnelprovidermanager), which Apple documents as a subclass of [`NEVPNManager`](https://developer.apple.com/documentation/networkextension/nevpnmanager) for custom VPN protocols. Implement the tunnel in a [`NEPacketTunnelProvider`](https://developer.apple.com/documentation/networkextension/nepackettunnelprovider) extension. Both need the [`com.apple.developer.networking.networkextension`](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.networking.networkextension) entitlement (Network Extensions capability in Xcode). |
| Disclosure screen before use | Show a screen that says what data is collected and how it is used before the user can turn the exit node on. Copy is in [consent-screen.md](consent-screen.md). |
| No selling, using or disclosing data to third parties | Do not log, analyse or share the forwarded traffic. Say so in your privacy policy, using the template in [consent-screen.md](consent-screen.md). |
| Local laws and VPN licenses | Check each territory where you list the app. If a territory requires a VPN license, put the license details in App Review Notes or leave that territory out. |

**Not confirmed:**

- Whether App Review treats an exit node as "offering VPN services". It uses the VPN APIs, shows as a VPN in Settings and needs the same entitlement, so plan as if 5.4 applies in full.
- The guideline names `NEVPNManager`. Apple's documentation describes `NETunnelProviderManager` as its subclass for custom protocols, but we found no Apple text that says which of the two App Review checks for.
- How App Review applies "may not ... disclose to third parties any data" when the remote peer is the agent service the user signed up for. That service sees the public IP address of the user's connection (websites see it too, which is the point of the feature). Name the service and say what it sees in the disclosure screen and in the privacy policy, so nothing is disclosed that the user was not told about.

### 2.5.4 Background services, and 2.4.2 power use

[Guideline 2.5.4](https://developer.apple.com/app-store/review/guidelines/#software-requirements):

> Apps may only use background services for their intended purposes: VoIP, audio playback, location, task completion, local notifications, etc.

[Guideline 2.4.2](https://developer.apple.com/app-store/review/guidelines/#hardware-compatibility) also says apps "should not rapidly drain battery, generate excessive heat, or put unnecessary strain on device resources" and "may not run unrelated background processes".

What to do:

- Keep the exit node in the Packet Tunnel Provider extension. Apple's [`NEPacketTunnelProvider`](https://developer.apple.com/documentation/networkextension/nepackettunnelprovider) documentation describes it as an app extension for the `com.apple.networkextension.packet-tunnel` extension point.
- Do not add audio, location or other `UIBackgroundModes` to keep the containing app running. That is the misuse 2.5.4 describes.
- Forwarding traffic uses battery and data. Say so on the disclosure screen, and consider giving the user limits such as "only on Wi-Fi" or "only while charging". These are suggestions, not Apple requirements.

### 2.5.1 Public APIs used for their intended purpose

[Guideline 2.5.1](https://developer.apple.com/app-store/review/guidelines/#software-requirements) says apps "should use APIs and frameworks for their intended purposes and indicate that integration in their app description". Mention the VPN configuration and what it is for in the App Store description, not only inside the app.

### 5.1 Privacy

From [guideline 5.1.1](https://developer.apple.com/app-store/review/guidelines/#data-collection-and-storage) and [5.1.2](https://developer.apple.com/app-store/review/guidelines/#data-use-and-sharing):

- **5.1.1(i) Privacy policy:** link it in App Store Connect and inside the app. It must say what data the app collects, how, and all its uses; that third parties who receive data give the same protection; and how long data is kept and how a user can revoke consent or ask for deletion.
- **5.1.1(ii) Permission:** "Apps must also provide the customer with an easily accessible and understandable way to withdraw consent." For this app, that is the off switch, plus a way to remove the device from the user's account.
- **5.1.1(iii) Data minimization:** collect only what the exit node needs to work.
- **5.1.2(i) Data use and sharing:** "You must clearly disclose where personal data will be shared with third parties, including with third-party AI, and obtain explicit permission before doing so." The browser agent is an AI agent. If the app sends any personal data to it (for example, the user's location to choose a session region), disclose that separately.
- **5.1.2(ii):** "Data collected for one purpose may not be repurposed without further consent". Do not reuse connection data for analytics, advertising or anything outside the feature.

### 2.1 and 2.3.1(a): completeness and review notes

[Guideline 2.1(a)](https://developer.apple.com/app-store/review/guidelines/#app-completeness) asks for demo account details if the app has a login, and for the backend to be on during review. [Guideline 2.3.1(a)](https://developer.apple.com/app-store/review/guidelines/#accurate-metadata) says new features "must be described with specificity in the Notes for Review section of App Store Connect (generic descriptions will be rejected)". The [Before You Submit](https://developer.apple.com/app-store/review/guidelines/#before-you-submit) section adds: "Include detailed explanations of non-obvious features ... in the App Review notes, including supporting documentation where appropriate."

## How to describe the feature

Describe what the user gets: their own browser agent can browse from their own connection, with their consent, for example to see the same prices, language and site behavior they see at home. It is a remote-access and automation feature for the user's own agent.

Do not describe it as bandwidth sharing, earning from an unused connection or a residential proxy. Those describe sharing a connection with other people, which this app must not do.

| Use | Avoid |
| --- | --- |
| "Let your agent browse from your connection" | "Share your bandwidth" |
| "Only your own agent sessions use it" | "Earn rewards for your connection" |
| "Turn it off at any time" | "Residential IP", "proxy network", "peer network" |
| "Your agent sees websites as you do" | "Unblock", "bypass", "avoid detection" |

## Review notes template

Fill in the brackets and remove what does not apply. Keep it factual.

```text
This app includes an optional feature, "[feature name]", that lets the
user's own browser agent (provided by [service name]) browse websites from
the user's own internet connection.

How it works
- When the user turns the feature on, the app adds a VPN configuration
  (Network Extension, packet tunnel provider) and the device joins the
  user's private network as a Tailscale exit node.
- Only the browser sessions that this user starts from their own
  [service name] account can send traffic through this device. Traffic is
  encrypted between the agent and the device (WireGuard).
- Running the exit node does not change where the device's own traffic
  goes. The agent cannot reach the device or other devices on the user's
  local network.
- The app does not log, store, sell or share the traffic it forwards. It is
  not a bandwidth-sharing or proxy service, and users are not paid for it.

Consent and control
- The feature is off by default. Before the iOS VPN prompt, the app shows a
  screen explaining what traffic passes through the device, who can see
  what, and the battery and data cost. The user must tap "[button label]".
- The user can turn it off on [screen name] at any time, or remove the VPN
  configuration in Settings > General > VPN & Device Management.

How to test
1. Sign in with the demo account below.
2. Open [screen name] and tap "[button label]". Accept the disclosure and the
   iOS VPN prompt.
3. Open [where the reviewer starts an agent session] and ask the agent to
   open [an IP lookup page]. It shows this device's public IP address.
4. Turn the feature off and repeat step 3. The page now shows a different
   address.

Demo account: [email] / [password]
Video of the flow: [link]
VPN licenses: [territories and license numbers, or "The app is not
offered in territories that require a VPN license."]
```

## Demo account and video checklist

Apple does not require a video for this feature, but a short one helps the reviewer follow the flow ("supporting documentation where appropriate").

- [ ] Demo account signed in to a workspace where the reviewer can start an agent session without payment or extra setup.
- [ ] Backend, agent service and coordination server running during review.
- [ ] The exit node works on a fresh install, on the reviewer's network, with no admin approval step that the reviewer cannot do.
- [ ] Video, under 2 minutes, recorded on a device: open the app, read the disclosure (scroll slowly), tap the consent button, accept the iOS VPN prompt, run an agent session that shows the device's IP address, turn the feature off, and show that the address changes.
- [ ] Video also shows the decline path: tap "Not now" and show that nothing starts.
- [ ] Privacy policy URL works and includes the section from [consent-screen.md](consent-screen.md).
- [ ] App Store description mentions the VPN configuration and what it is for.
- [ ] Territory list checked for VPN license requirements.

## App Privacy (privacy nutrition label) mapping

Apple's [App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/) define "collect" as "transmitting data off the device in a way that allows you and/or your third-party partners to access it for a period longer than what is necessary to service the transmitted request in real time." Data processed only on the device, or sent and not kept after the request, does not need to be declared. "Third-party partners" include third-party SDKs, so the Tailscale client and its coordination server count.

Map your own build. This table is a starting point, not an answer:

| Data | Typical answer | Why |
| --- | --- | --- |
| Traffic forwarded for the agent (page contents, destinations) | Not collected, if the app and your servers do not keep it | It is forwarded in real time and not stored. If you log destinations or byte counts per site, re-evaluate. |
| Identifiers: User ID | Collected, linked to the user, App Functionality | The app signs the user in to tie the device to their account. |
| Identifiers: Device ID | Likely collected, linked, App Functionality | The coordination server keeps a node identity for the device. Check what your tailnet's admin console stores per device. |
| Location: Coarse Location | Only if you use the IP address for location | Apple: "Declare the relevant data types based on how you use IP address, such as precise location, coarse location, device ID, or diagnostics." The coordination server and the agent service see the device's public IP. |
| Diagnostics | Only if you send crash or performance reports | Declare crash data and performance data if an SDK sends them. |
| Usage Data: Product Interaction | Only if you send analytics | For example, events for turning the exit node on and off. |
| Browsing History | **Not confirmed** | Apple defines it as "content the user has viewed that is not part of the app, such as websites". The sites the agent visits are kept by the agent service, not sent from this app. If the app shows or syncs the agent's history, declare it. |

No item should be marked "Used to Track You" or used for Third-Party Advertising: guideline 5.4 forbids using or disclosing VPN data for any purpose.

## Sources

- [App Store Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) (5.4, 2.1, 2.3.1, 2.4.2, 2.5.1, 2.5.4, 5.1.1, 5.1.2, Before You Submit)
- [App Privacy Details on the App Store](https://developer.apple.com/app-store/app-privacy-details/)
- [Network Extension framework](https://developer.apple.com/documentation/networkextension)
- [NEVPNManager](https://developer.apple.com/documentation/networkextension/nevpnmanager)
- [NETunnelProviderManager](https://developer.apple.com/documentation/networkextension/netunnelprovidermanager)
- [NEPacketTunnelProvider](https://developer.apple.com/documentation/networkextension/nepackettunnelprovider)
- [Network Extensions entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.networking.networkextension)
- [Tailscale: exit nodes quick guide](https://tailscale.com/kb/1408/quick-guide-exit-nodes) (iOS can run an exit node)
- [Tailscale: DERP relay servers](https://tailscale.com/kb/1232/derp-servers) (relayed traffic stays WireGuard-encrypted)
