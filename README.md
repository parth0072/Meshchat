<p align="center">
  <img src="docs/brand/logo.png" width="440" alt="MeshChat">
</p>

<p align="center">
  <b>No account. No server.</b><br>
  Private peer-to-peer chat for iPhone, iPad and Mac.
</p>

<p align="center">
  <a href="https://github.com/parth0072/Meshchat/actions/workflows/build.yml"><img src="https://github.com/parth0072/Meshchat/actions/workflows/build.yml/badge.svg" alt="Build"></a>
  <a href="https://github.com/parth0072/Meshchat/releases/latest"><img src="https://img.shields.io/github/v/release/parth0072/Meshchat" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/platforms-iOS%2017%20%7C%20iPadOS%2017%20%7C%20macOS%2014-blue" alt="Platforms">
  <img src="https://img.shields.io/badge/Swift-SwiftUI-orange" alt="Swift and SwiftUI">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-all%20rights%20reserved-lightgrey" alt="License: all rights reserved"></a>
</p>

<p align="center">
  <a href="https://github.com/parth0072/Meshchat/releases/latest">Download for Mac</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#engineering-highlights">Engineering</a> ·
  <a href="MeshChat/README.md">Architecture</a>
</p>

---

MeshChat lets people message each other directly, device to device, with nothing in the middle. When there's internet, phones connect over a direct WebRTC link. When there isn't, they fall back to a Wi-Fi and Bluetooth mesh, where nearby devices relay sealed messages for each other so a group can reach beyond any single device's range. Every message is end-to-end encrypted, history stays on the device, and it expires after 24 hours.

A product I designed and built end to end: networking, cryptography, UI and release pipeline, in one SwiftUI codebase.

<p align="center">
  <img src="docs/screenshots/mac-chat.png" width="100%" alt="MeshChat on Mac: nearby devices in the sidebar, showing direct, relayed and internet routes, next to an end-to-end encrypted conversation">
</p>

## Highlights

<table>
  <tr>
    <td align="center" width="25%"><img src="docs/screenshots/iphone-nearby.png" alt="Nearby devices with route rings for direct, relayed and internet connections"><br><sub><b>Nearby devices</b><br>Direct, relayed or internet</sub></td>
    <td align="center" width="25%"><img src="docs/screenshots/iphone-chat.png" alt="A conversation with route and encryption status above the composer"><br><sub><b>Chat</b><br>Encrypted, gone in 24 hours</sub></td>
    <td align="center" width="25%"><img src="docs/screenshots/iphone-invite.png" alt="Internet invite shown as a QR code to scan"><br><sub><b>Internet invite</b><br>One QR code, no server</sub></td>
    <td align="center" width="25%"><img src="docs/screenshots/iphone-connected.png" alt="Connected over the internet, peer to peer"><br><sub><b>Connected</b><br>Peer to peer, end to end</sub></td>
  </tr>
</table>

- **Two transports, one chat.** Direct peer-to-peer over the internet (WebRTC data channels), with automatic fallback to a nearby Wi-Fi/Bluetooth mesh (MultipeerConnectivity) when there's no connection.
- **Multi-hop mesh relay.** Devices forward sealed messages for each other and gossip the network topology, so people out of direct range can still be reached. A live network map shows the mesh.
- **No server, no account.** Internet links are set up with a QR code or pasted code, automatically over the mesh, or (if you turn it on) by finding people you've already trusted through public Nostr relays. No sign-up, no phone number, no email.
- **End-to-end encrypted.** Messages are sealed with Curve25519 key agreement and AES-GCM on every route: direct, relayed or internet. Chat history is encrypted at rest and deleted after 24 hours.
- **You stay in control.** Switches for internet chat, relaying and usage stats, your own relay server if you want one, and "Forget everything" to erase everything MeshChat stored on the device.
- **iPhone, iPad and Mac** from one SwiftUI codebase, with tag-driven GitHub Actions builds and releases.

<details>
<summary><b>More screens:</b> dark mode, onboarding, privacy controls, Mac</summary>
<br>
<table>
  <tr>
    <td align="center" width="25%"><img src="docs/screenshots/iphone-nearby-dark.png" alt="Nearby devices in dark mode"><br><sub>Nearby, dark</sub></td>
    <td align="center" width="25%"><img src="docs/screenshots/iphone-chat-dark.png" alt="Chat in dark mode"><br><sub>Chat, dark</sub></td>
    <td align="center" width="25%"><img src="docs/screenshots/iphone-onboarding.png" alt="Onboarding: nearby first, internet when you need it"><br><sub>Onboarding</sub></td>
    <td align="center" width="25%"><img src="docs/screenshots/iphone-privacy.png" alt="Privacy and security settings"><br><sub>Privacy &amp; security</sub></td>
  </tr>
</table>
<p align="center"><img src="docs/screenshots/mac-chat-dark.png" width="100%" alt="MeshChat on Mac in dark mode"></p>
<p align="center">
  <img src="docs/screenshots/mac-invite.png" width="59%" alt="Mac internet invite sheet with QR code and steps">
  <img src="docs/screenshots/mac-privacy.png" width="38%" alt="Mac privacy and security settings">
</p>
</details>

## How it works

```mermaid
flowchart LR
    subgraph A["Your device"]
        UI["Chat UI"] --> Enc["End-to-end encryption<br/>Curve25519 + AES-GCM"]
        Enc --> Router{"Internet available<br/>and peer link open?"}
        UI -.-> Store[("Local history<br/>encrypted, 24h expiry")]
    end
    Router -- yes --> RTC["WebRTC data channel<br/>peer-to-peer, no server"]
    Router -- no --> Mesh["Nearby mesh<br/>Wi-Fi + Bluetooth"]
    RTC <--> B["Their device"]
    Mesh <--> R["Nearby devices<br/>relay sealed messages"]
    R <--> B
    Setup["Link setup, no server:<br/>QR or pasted code, or over the mesh"] -.-> RTC
```

Internet first, nearby mesh as the fallback. Messages are encrypted on your device before they leave it, so relaying devices only ever pass along sealed data, and history is stored only on your device.

### Starting an internet chat: two codes, two scans, one direct link

No server stores or reads anything. Each phone shows a code and the other scans it, once each way; then the two phones find each other directly.

![Two codes, two scans, one direct link: you create and show an invite, your friend scans it and shows a reply, you scan the reply, both phones find a route and connect, encrypted and direct](docs/design/internet-link-flow.svg)

Devices that have already met on the nearby mesh skip this step and link automatically.

## Engineering highlights

- **WebRTC without a signaling server.** ICE gathering finishes before an offer or answer is shared, so a single code in each direction carries everything needed to connect. The session description is compressed into a short text code that fits in a QR code. Devices that meet on the mesh exchange offers and answers through the mesh itself as encrypted messages, with the lower device ID always making the offer so both sides never offer at once.
- **Finding contacts without codes (optional).** Two devices that have met share a secret, and from it a tag that changes every day. With "Find friends over the internet" on, a device listens on public Nostr relays for its trusted contacts' tags and publishes short-lived, sealed hello, offer and answer events under them, each signed with a throwaway key. Relays see ciphertext and random tags, never names or messages, and the chat itself still goes over the direct WebRTC link. The BIP-340 signer is a small self-contained file, checked against the official test vectors.
- **Relays that can't read what they carry.** Messages are sealed per recipient before they're handed to the network. Relay devices decide whether to forward from the envelope's routing fields alone and never try to decrypt content that isn't addressed to them.
- **Self-organizing mesh.** Each device periodically floods a report of its direct links. Every device merges these into a full map of the network, which drives the hop-count limit, the direct/relayed route indicator above the composer, and the live topology view. Peers known only through gossip still show up as reachable.
- **Resilient reconnects.** Known peers that drop are re-invited with per-peer exponential backoff (8 s up to 2 min), a tie-break avoids both sides inviting at once, and messages are deduplicated by ID so a reconnect never doubles history.
- **Easy on the battery.** Searching for nearby devices runs for a minute at a time (when the app opens, when a link drops, or when you tap "Search nearby"), then stops. Between searches the app stays visible, so others can still find and connect to it. On iPhone and iPad all nearby activity stops when the app leaves the screen.
- **Encryption at rest.** Stored messages, names and attachment paths are AES-GCM encrypted with a per-install key in the Keychain, kept separate from the end-to-end identity key, so a copy of the database is unreadable.
- **Release pipeline.** Pushing a `v*` tag builds the Mac app and publishes it as a GitHub Release. The Firebase config is injected from a repository secret and never committed. `testflight.sh` archives and uploads the iOS build to TestFlight.

The full design, with a file-by-file map and the known trade-offs, is in [`MeshChat/README.md`](MeshChat/README.md).

**Stack:** Swift, SwiftUI, SwiftData, MultipeerConnectivity, WebRTC, Nostr, CryptoKit, Network.framework, Firebase Analytics, GitHub Actions.

## Privacy

- Chats never touch a server. Messages go directly between devices, or through nearby devices that relay them still encrypted. The one exception is a relay (TURN) server you choose to add yourself, and it only ever sees encrypted data.
- To set up internet chat, the app asks public STUN servers (Google, Cloudflare) for the device's public address, as video-call apps do. No messages go through them, and you can switch internet chat off.
- "Find friends over the internet" is off by default. When you turn it on, the app connects to public Nostr relays (you can edit the list) while it's open, only to find people you've trusted. A relay can see your IP address, when you're online and a random tag that changes daily; it can't see names or messages. Switch it off and the app stops contacting them.
- Messages are stored only on your device, encrypted, and deleted after 24 hours. Received photos and files are kept in the app's folder, protected by the device's own storage encryption rather than the app's, until you use "Forget everything".
- Photos and files travel only over a direct nearby link, encrypted by MultipeerConnectivity rather than by the app's own end-to-end layer.
- No account, phone number or email.
- Release builds send anonymous install and open counts (Firebase Analytics). They never include messages, names, groups or peers, and you can switch them off under Profile > Privacy & security.
- Known limits, such as no forward secrecy yet and nearby trust based on display names, are listed openly in [`MeshChat/README.md`](MeshChat/README.md#known-simplifications-flagged-not-hidden).

## Download (macOS)

The [**latest release**](https://github.com/parth0072/Meshchat/releases/latest) has a ready-to-run Mac build. It needs **macOS 14 or newer**, and you need two devices running MeshChat to chat.

**One command in Terminal:**

```
curl -fsSL https://raw.githubusercontent.com/parth0072/Meshchat/main/install.sh | bash
```

It downloads the latest build, installs it to `~/Applications/MeshChat.app` and opens it. Run it again any time to update.

**Or download manually:**

1. Download [`MeshChat-macOS.zip`](https://github.com/parth0072/Meshchat/releases/latest/download/MeshChat-macOS.zip) and unzip it.
2. In Terminal run `xattr -cr ~/Downloads/MeshChat.app` (adjust the path), then open the app. Or open it once, then go to System Settings > Privacy & Security > **Open Anyway**.

The GitHub build isn't notarized, so macOS warns about an unidentified developer for browser-downloaded copies. The steps above get around that; the `curl` command avoids the warning entirely.

On first launch, allow **Local Network** and **Bluetooth** (nearby discovery doesn't work without them), **Notifications** to hear about new messages, and **Camera** if you want to scan QR codes.

For iPhone and iPad, build from source in Xcode (below).

## Build from source (iOS or macOS)

1. Open `MeshChat.xcodeproj` in Xcode 26.2 or newer. It fetches the WebRTC and Firebase Swift packages on first open, so the first build needs internet and takes a while.
2. Copy `MeshChat/GoogleService-Info.plist.example` to `MeshChat/GoogleService-Info.plist`. The empty file is enough; the app then sends no analytics.
3. To run on a physical device, set your own Team under Signing & Capabilities and change the bundle ID (`com.sp.meshchat` belongs to the released app).
4. Pick a run destination and hit Run.

Two devices just need to be within Wi-Fi/Bluetooth range of each other: no shared network, no prior pairing. Searching runs for a minute after you open the app; tap "Search nearby" at the bottom of the list to search again. To chat over the internet instead, tap the globe button for the invite/reply code exchange, or meet once nearby and the devices link up automatically. The iOS Simulator can't do peer discovery, so at least one side needs real hardware.

## Project layout

- `MeshChat/` — app source. [`MeshChat/README.md`](MeshChat/README.md) has the architecture, a file-by-file breakdown and the roadmap.
- `MeshChat.xcodeproj` — the Xcode project (one multiplatform target).
- `.github/workflows/build.yml` — CI: builds when a `v*` tag is pushed and publishes a versioned GitHub Release.
- `install.sh` / `run-macos.sh` — install and launch scripts for prebuilt Mac releases.
- `testflight.sh` + `ExportOptions-iOS.plist` — archive the iOS app and upload it to TestFlight.
- `docs/` — logo, screenshots and diagrams used in this README.

## Roadmap

- **Files over the internet link:** today photos and files need a direct nearby connection.
- **Android:** swap MultipeerConnectivity for a cross-platform transport; the relay, gossip and encryption protocol is plain Swift and carries over.

## License

All rights reserved; see [LICENSE](LICENSE). You may read the source on GitHub, run the official release builds, and build and run the source yourself, all for personal, non-commercial use. Sharing your builds, modifying or reusing the code, or any commercial use needs written permission; get in touch through [GitHub](https://github.com/parth0072). The app bundles Google's WebRTC library (via [`stasel/WebRTC`](https://github.com/stasel/WebRTC)) and the Firebase SDK, which stay under their own licenses.

Found a security problem? See [SECURITY.md](SECURITY.md).
