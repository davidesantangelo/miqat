<div align="center">

# MiQat

**Private messaging between Macs. No servers, no accounts, no middlemen.**

[![CI](https://github.com/davidesantangelo/miqat/actions/workflows/ci.yml/badge.svg)](https://github.com/davidesantangelo/miqat/actions/workflows/ci.yml)
![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![End-to-end encrypted](https://img.shields.io/badge/end--to--end-encrypted-2ea44f)

</div>

MiQat is a native macOS messenger where every Mac is both client and server. Messages go straight from one Mac to another, encrypted end to end, on the same Wi-Fi or across the internet. There is no company server to trust, breach or shut down.

You are your key. Create an identity, write down 24 words, and share an invite link or QR code. That's the whole sign-up.

## Features

| | |
| --- | --- |
| 💬 **Chats and groups** | One-to-one chats and groups of up to 50 people, with mentions. |
| ✍️ **Rich messages** | Markdown, syntax-highlighted code blocks, replies, reactions, edits and deletes. |
| 📎 **Files** | Up to 100 MB, sent in resumable chunks and checked against a SHA-256 hash. Link previews come from the sender. |
| 📴 **Offline delivery** | Messages wait in a persistent outbox until the contact is back. A trusted friend can hold sealed copies in the meantime. |
| 💻 **Several Macs** | Restore your 24 words on another Mac. Chats, contacts and groups stay in sync. |
| 🔎 **Search** | Full-text search over every chat, on your Mac only. |
| 🔔 **Notifications** | Native notifications with quick reply, plus read receipts that you can turn off. |
| 🪶 **Lightweight** | SwiftUI, CryptoKit and SQLite. No web views, no JavaScript, no polling when idle. |

## How it works

```mermaid
flowchart LR
    A["Alice's Mac"] -- "Noise IK, end-to-end encrypted" --> B["Bob's Mac"]
    A -. "sealed envelope" .-> P["Paul's Mac (postino)"]
    P -. "delivered when Bob is back" .-> B
```

1. **Find each other.**
   - On the same network, Bonjour finds contacts automatically.
   - Across the internet, MiQat asks the home router to open its port, using PCP, NAT-PMP or UPnP, and uses IPv6 directly where available.
   - Each Mac tells its contacts where it can be reached with a signed address record.
2. **Connect.** Every connection is a Noise IK session (`Noise_IK_25519_ChaChaPoly_SHA256`). Both sides prove who they are, and each session gets fresh keys.
3. **Deliver.** Messages are acknowledged end to end. Anything unacknowledged stays in the outbox and is retried with backoff.
4. **When someone is away.** If you both have a mutual friend who opted in as a *postino*, your Mac leaves a sealed copy with them. The postino can't read or change it, and passes it on when your contact reconnects.

If both Macs are behind carrier-grade NAT, with no IPv6 and no mutual friend online, they can't connect directly. MiQat tells you so instead of pretending otherwise.

## Security

| Layer | What protects it |
| --- | --- |
| **Identity** | An Ed25519 key derived from your 24 recovery words. Each Mac adds its own X25519 device key, certified by your identity. Keys live in the Keychain and never sync to iCloud. |
| **Live messages** | Noise IK with X25519, ChaCha20-Poly1305 and SHA-256. A stalled handshake is dropped after 10 seconds. |
| **Who can reach you** | Strangers need an introduction from one of your invites: a MAC bound to the invite's nonce and expiry. Without one, your Mac answers nothing, not even your name. |
| **Messages held by a friend** | HPKE envelopes signed by the sender and sealed to a prekey that rotates weekly and is deleted after three weeks. Old envelopes stay closed even if a Mac is later stolen. |
| **Groups** | A signed, hash-chained membership history that every member replays. A removed member can't fork their way back in. |
| **Verification** | Every chat shows a safety number. Compare it in person or on a call, then mark the contact as verified. |
| **Files and links** | Files are served only to their recipients and quarantined for Gatekeeper. Links are clickable only if they go where their text says. |
| **Recovery key** | Hidden from screenshots and screen sharing. A copy stays on this Mac, is skipped by clipboard managers and is cleared after a minute. |
| **Untrusted input** | Every field that arrives from the network is bounded and validated. The app runs in the macOS App Sandbox. |

Not covered yet: the local database relies on your macOS account and FileVault rather than its own encryption, and groups have no group ratchet.

## Performance

- Chats load 60 messages at a time; older pages load only as you scroll up.
- Parsed Markdown and highlighted code live in an `NSCache` that macOS can empty under memory pressure.
- SQLite runs in WAL mode, so the interface never waits behind a write.
- Search uses FTS5. Status, read and reaction changes never rewrite the search index.
- CI fails if a page of a 5,000-message chat takes more than 50 ms, or a search more than 100 ms.

## Getting started

You need macOS 15 or later and Xcode 16 or later. To chat, you need two Macs, or a friend with a Mac. Each Mac holds one identity.

### 1. Install Xcode

MiQat builds with the full Xcode. The Command Line Tools alone are not enough.

1. Install **Xcode** from the [App Store](https://apps.apple.com/app/xcode/id497799835) and open it once, so it finishes setting up.
2. Make it the active developer folder:
   ```sh
   sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
   ```
3. Install [Homebrew](https://brew.sh) if you don't have it. The build script uses it to install [XcodeGen](https://github.com/yonaskolb/XcodeGen).

### 2. Build and open the app

```sh
git clone https://github.com/davidesantangelo/miqat.git
cd miqat
make
```

`make` checks Xcode, installs XcodeGen if needed, and generates the Xcode project. It then builds MiQat, signed to run on this Mac only, so no Apple developer account is needed, and opens it. The first build takes a few minutes while it downloads dependencies. The app ends up in `build/Build/Products/Debug/MiQat.app`.

<details>
<summary>Prefer working in Xcode?</summary>

```sh
brew install xcodegen
xcodegen generate        # creates MiQat.xcodeproj from project.yml
open -a Xcode MiQat.xcodeproj
```

In Xcode, select the **MiQat** target and open **Signing & Capabilities**. Pick your team, or choose **Sign to Run Locally**. Then press **⌘R**.

If `open` shows a folder instead of Xcode, Xcode is not installed or not selected: go back to step 1.
</details>

### 3. Allow the network

On first launch, macOS asks two questions. Answer **Allow** to both:

- **Find devices on your local network?** This lets Bonjour find your contacts on the same Wi-Fi.
- **Accept incoming network connections?** This lets your contacts reach your Mac.

### 4. Create your identity

1. Click **Create a new identity** and choose the name your contacts will see.
2. MiQat shows your **24-word recovery key**. Write it down or store it in a password manager. Nobody can send it to you again if you lose it.
3. Click **I've saved them**. You can see the words again at any time in **Settings**.

### 5. Add your first contact

1. On the first Mac, click **+ › Invite someone…**. You get a QR code and a link, valid for 7 days.
2. Send the link to the second Mac, for example by AirDrop, Messages or email.
3. On the second Mac, click **+ › Add contact from invite…**, paste the link and click **Continue**. Opening the `miqat://` link directly also works.
4. Compare the fingerprint shown with the one on the first Mac, then click **Add contact**.

The second Mac connects, and both of you now appear in each other's **Chats** list. Say hi.

### 6. Try the rest

- **Verify the contact.** Click the seal icon in the chat toolbar, compare the safety number with your contact on a call, and mark them as verified.
- **Rich messages.** Send Markdown, or a code block such as ```` ```swift ````. Right-click a message to reply, react, edit or delete it.
- **Files.** Drop a file into a chat, or use the attach button.
- **Offline delivery.** Quit MiQat on one Mac and send it a message. The message is delivered when the app comes back.
- **A group.** With at least two contacts, use **+ › New group…**.
- **The same identity on another Mac.** On a third Mac, click **I already have a recovery key** and enter your 24 words.
- **Reachability.** Open **Settings** to see whether contacts can reach your Mac from outside your network. You can also turn on **Hold messages for my contacts** there to become a postino for your friends.

### Other commands

```sh
make build    # build without opening
make test     # run the package tests
make clean    # remove build/ and the generated project
```

## Project layout

```
App/                    SwiftUI app: chats, settings, menu bar extra, notifications
Packages/MiQatKit/
  MiQatCore             Models, Lamport clock, Markdown and code highlighting
  MiQatCrypto           Recovery key, identity, invites, Noise IK, groups, sealed envelopes, prekeys
  MiQatNet              TCP listener, Bonjour, PCP / NAT-PMP / UPnP port mapping
  MiQatStore            SQLite through GRDB, outbox, full-text search
  MiQatEngine           Delivery, retries, groups, files, multi-Mac sync, postino
project.yml             XcodeGen project (the .xcodeproj is generated, not committed)
scripts/run.sh          Build, run, test and clean (used by make and by CI)
```
