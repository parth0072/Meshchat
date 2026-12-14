# MeshChat

Serverless, login-free P2P chat for iOS and macOS. No server, no account —
devices discover and message each other directly over Wi-Fi and Bluetooth
using Apple's MultipeerConnectivity, relaying through each other
automatically so a group's reach extends beyond any single device's range.
Messages are end-to-end encrypted. When the internet is available, devices
can also chat directly over WebRTC (still no server, nothing stored), with
the nearby mesh as the automatic fallback.

![Build MeshChat](https://github.com/parth0072/p2pchat/actions/workflows/build.yml/badge.svg)

## Highlights

A product I designed and built end to end: networking, cryptography, UI, release pipeline.

- **Two transports, one chat.** Direct peer-to-peer over the internet (WebRTC data channels), with automatic fallback to a nearby Wi-Fi/Bluetooth mesh (MultipeerConnectivity) when there's no connection.
- **Multi-hop mesh relay.** Devices forward sealed messages for each other and gossip the network topology, so people out of direct range can still be reached. A live network map shows it.
- **No server, no account.** Internet links are set up with QR codes or pasted codes, or automatically over the mesh. Nothing sits in the middle to read, store or shut it down.
- **End-to-end encrypted.** Curve25519 key agreement and AES-GCM on every route; chat history is encrypted at rest and expires after 24 hours.
- **User-controlled privacy.** Switches for internet chat and relaying, an optional own relay server, "Forget everything", and anonymous usage stats that can be turned off.
- **One SwiftUI codebase** for iPhone, iPad and Mac, with tag-driven GitHub Actions builds and releases.

**Stack:** Swift, SwiftUI, SwiftData, MultipeerConnectivity, WebRTC, CryptoKit, Network.framework, Firebase Analytics (anonymous install counts only), GitHub Actions.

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

Internet first, nearby mesh as the fallback. Messages are encrypted on your device before they leave it, so relaying devices only ever pass along sealed data, and nothing is stored anywhere but locally.

### Starting an internet chat: two codes, two scans, one direct link

No server stores or reads anything. Each phone shows a code and the other scans it, once each way; then the two phones find each other directly.

![Two codes, two scans, one direct link: you create and show an invite, your friend scans it and shows a reply, you scan the reply, both phones find a route and connect, encrypted and direct](docs/design/internet-link-flow.svg)

Devices that have already met on the nearby mesh skip this — they link automatically.

## Download & run (macOS)

GitHub Actions builds the Mac app whenever a version tag (like `v1.0.0`) is pushed and publishes it as a GitHub Release; the newest one is the [**latest release**](https://github.com/parth0072/p2pchat/releases/latest). Requires **macOS 14 or newer**; you need two devices running MeshChat to chat.

**Easiest — one command in Terminal:**

```
curl -fsSL https://raw.githubusercontent.com/parth0072/p2pchat/main/install.sh | bash
```

It downloads the latest build, installs it to `~/Applications/MeshChat.app`, and launches it. Run the same command again any time to update.

**Manual download:**

1. Download [`MeshChat-macOS.zip`](https://github.com/parth0072/p2pchat/releases/latest/download/MeshChat-macOS.zip) and unzip it.
2. In Terminal run `xattr -cr ~/Downloads/MeshChat.app` (adjust the path), then open the app. Or open it once, then go to System Settings > Privacy & Security > **Open Anyway**.

The app isn't notarized — that needs a paid Apple Developer account — so macOS shows an "unidentified developer" warning for browser-downloaded copies. The steps above are the workaround; the `curl` command avoids the warning entirely.

On first launch, allow **Local Network**, **Bluetooth** and **Notifications** when asked (and **Camera** if you want to scan QR codes). Without them, nearby discovery can't work.

Built a zip yourself from a specific [Actions run](https://github.com/parth0072/p2pchat/actions) instead? Put `run-macos.sh` next to it and run it there.

For iPhone/iPad, build from source in Xcode (below) — App Store/TestFlight distribution needs a paid account.

## Build from source (iOS or macOS)

1. Open `MeshChat.xcodeproj` in Xcode (it fetches the WebRTC and Firebase Swift packages on first open, so the first build needs internet and takes a while).
2. Copy `MeshChat/GoogleService-Info.plist.example` to `MeshChat/GoogleService-Info.plist`. The empty file is enough; the app then simply sends no analytics. (The real file for the released app is kept out of the repo.)
3. Set your own Team under Signing & Capabilities (only required to run on a physical device).
4. Pick a run destination and hit Run.

Two devices just need to be within Wi-Fi/Bluetooth range of each other — not on the same network, no prior pairing required. To chat over the internet instead, tap the globe button for an invite/reply code exchange, or meet once nearby and the devices link up automatically. The iOS Simulator can't do peer discovery, so at least one side needs real hardware.

## Project layout

- `MeshChat/` — app source. See [`MeshChat/README.md`](MeshChat/README.md) for the full architecture, a file-by-file breakdown, and the roadmap.
- `MeshChat.xcodeproj` — the Xcode project.
- `install.sh` / `run-macos.sh` — install/launch scripts for prebuilt macOS releases.
- `.github/workflows/build.yml` — CI: builds only when a `v*` tag is pushed (or run by hand), and publishes a versioned GitHub Release.
- `testflight.sh` + `ExportOptions-iOS.plist` — archive the iOS app and upload it to App Store Connect / TestFlight.

## License

Source-available under the [PolyForm Strict License 1.0.0](LICENSE). You are welcome to read the code, build it and run it for noncommercial purposes (personal use, study, evaluation). You may not distribute it, modify it, or use it commercially. For anything else, get in touch. The app bundles Google's WebRTC library (via [`stasel/WebRTC`](https://github.com/stasel/WebRTC)) and the Firebase SDK, which stay under their own licenses.

Found a security problem? See [SECURITY.md](SECURITY.md).

## Documentation

[`MeshChat/README.md`](MeshChat/README.md) covers how discovery, trust, multi-hop relay, and end-to-end encryption actually work, what each source file does, known simplifications, and what's planned next (Nostr as an internet transport, Android support).
