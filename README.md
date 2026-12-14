# MiQat

[![CI](https://github.com/davidesantangelo/miqat/actions/workflows/ci.yml/badge.svg)](https://github.com/davidesantangelo/miqat/actions/workflows/ci.yml)

MiQat is a native macOS messenger. Each Mac keeps its own identity and chat history and can connect directly to another Mac over a local network or the internet. You add people through an invite link or QR code. Messages are encrypted end to end, and delivery works without a central server.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/code-dark.png">
    <img src="docs/screenshots/code-light.png" alt="A MiQat chat with a highlighted Swift code block" width="820">
  </picture>
</p>

<table>
  <tr>
    <td><img src="docs/screenshots/group-light.png" alt="A MiQat group chat with a file and a reply, in light mode"></td>
    <td><img src="docs/screenshots/group-dark.png" alt="The same group chat in dark mode"></td>
  </tr>
  <tr>
    <td align="center">Group chats with files, replies and mentions</td>
    <td align="center">Light and dark appearance</td>
  </tr>
</table>

## Build and run

You need macOS 15 or later and the full Xcode installation. Use Xcode 16.3 or later to build with GRDB 7.12.1. Open Xcode once to finish setup. If `xcode-select -p` points to `CommandLineTools`, select Xcode in **Xcode › Settings › Locations › Command Line Tools**.

Install [XcodeGen](https://github.com/yonaskolb/XcodeGen) or have [Homebrew](https://brew.sh) available so the build script can install it for you.

```sh
git clone https://github.com/davidesantangelo/miqat.git
cd miqat
make
```

The first build downloads GRDB, generates the Xcode project and opens `build/Build/Products/Debug/MiQat.app`. Allow local network access and incoming connections if macOS prompts you.

MiQat keeps your identity in the Keychain. If macOS asks for your login password to let MiQat use it, click **Always Allow**. The build script signs the app with your Apple Development certificate when Xcode has one, so macOS remembers that choice across builds. To get a free certificate, add your Apple ID in **Xcode › Settings › Accounts** and click **Manage Certificates › +**. Without a certificate the app is signed to run locally, and macOS asks once after each build.

## Try it on one Mac

You can chat between two people on the same Mac, each with a separate identity:

```sh
make two
```

This opens MiQat twice. The second copy has its own identity, messages, Keychain item and port, and its Dock icon is labeled **Second**.

1. In each window, choose **Create a new identity** and pick a different name, such as Alice and Bob.
2. In Alice's window, click **+** in the top right and choose **Copy invite link**.
3. In Bob's window, choose **New chat › Add contact from invite…**, paste the link, click **Continue**, then **Add contact**.
4. Send a message from either window. The two copies find each other on the local network, as two Macs would.

To use another name for the second copy, run `MIQAT_PROFILE=Bob make two`. Its data stays in place for the next run. Without `make`, start another copy with `open -n build/Build/Products/Debug/MiQat.app --args -profile Bob`.

## Share it with others

```sh
make dmg
```

This builds a universal Release app for Apple silicon and Intel Macs and writes `build/MiQat-1.0.dmg`. Send that file. The recipient opens it and drags MiQat into **Applications**.

Without an Apple Developer Program membership, the app is signed ad hoc and macOS blocks it the first time. The recipient opens MiQat once, then goes to **System Settings › Privacy & Security** and clicks **Open Anyway**. Only one approval is needed.

With a membership, the image opens on any Mac without warnings:

1. In **Xcode › Settings › Accounts › Manage Certificates**, add a **Developer ID Application** certificate. `make dmg` finds and uses it.
2. Save your notarization credentials once with an [app-specific password](https://support.apple.com/102654):
   ```sh
   xcrun notarytool store-credentials miqat --apple-id you@example.com --team-id TEAMID
   ```
3. Run `MIQAT_NOTARY_PROFILE=miqat make dmg`. Apple notarizes the image and the ticket is stapled to it.

## Send your first message

Start with two Macs on the same network, each running MiQat.

1. On each Mac, choose **Create a new identity** and enter a display name. MiQat shows your recovery key, a single 64-character string. Click **Copy** or **Save to File…** to keep it, then **Continue**. To see the key again, click your name in the toolbar and choose **My identity › Show recovery key**.
2. On the first Mac, click **+** in the top right and share the link with your contact. It contains connection details and expires after seven days.
3. On the second Mac, open the link or paste it into **New chat › Add contact from invite…**. Compare the displayed fingerprint with the one on the first Mac through a channel you trust, then click **Add contact**.
4. Click your name in the toolbar, select the conversation and send a message. A clock beside it means delivery is pending. A checkmark means the recipient's Mac acknowledged it.

To add a second Mac of your **own**, choose **I already have a recovery key** and paste the key or click **Open File…** to load the file you saved. The 24 words from earlier versions still work. This restores your identity and creates a device key for that Mac. Contacts, messages and group membership sync when your Macs connect. Recovering chat history requires a Mac that still holds a copy.

## Messaging

Click a contact’s initials in the toolbar to switch chats. Hover over the initials to see the full name. Click **…** for more chats or **+** to invite someone. Your name opens the menu for conversations, identity and settings. In narrow windows, the profile icon replaces your name.

| Feature | How to use it |
| --- | --- |
| Direct and group chats | Choose **New chat › New group…** to start a group of up to 50 people. Mention a member with `@name`. |
| Messages | Press Return to send or Option-Return for a new line. Right-click to copy, reply, edit or delete. |
| Code | Type three backticks to start live highlighting. Optionally type a language name such as `swift` and press Return. Inside the block, Return adds a line. Press ⌘Return or click the arrow to send. The block closes automatically when sent, or you can type three more backticks to finish it yourself. |
| Files | Drop a file into the chat or click **+** inside the message box. Click **Download** on a received file to fetch it. Files up to 100 MiB transfer in resumable chunks and are checked against a SHA-256 digest. |
| Search | Press ⌘F to find a contact, group or message. Press Return to open the first match or Esc to dismiss. |
| Appearance | Open **Settings** (⌘,) and choose **System**, **Light** or **Dark**. Each profile remembers its choice. **System** follows macOS by default. |
| Diagnostics | Open **Settings** to see the listening port, router mapping and IPv6 availability. |

## How delivery works

```mermaid
flowchart LR
    A["Alice's Mac"] -- "Direct Noise IK session" --> B["Bob's Mac"]
    A -. "Sealed envelope" .-> P["Mutual contact acting as postino"]
    P -. "Forward when Bob connects" .-> B
```

**Data usage.** By default, MiQat receives only a file’s details until you click **Download**. A requested transfer resumes when the sender reconnects. After restarting MiQat, click the file again to continue from the partial copy. MiQat keeps previous choices for automatic downloads, notifications and read receipts. The app displays links as plain text and does not fetch web previews.

**Direct delivery.** Bonjour discovers nearby peers. Across networks, MiQat advertises IPv6 addresses and asks the router for an IPv4 port mapping using PCP, NAT-PMP or UPnP. Contacts exchange signed address records when they connect. Open **Settings** and check **Network diagnostics** to see what the router reported.

**Wire format.** Updated Macs advertise compact frames inside the Noise handshake. They exchange plain messages, file chunks and receipts in binary, group acknowledgements in short batches, and compress eligible large frames independently when that saves bytes. Older Macs still receive JSON. Stored outbox entries and sealed envelopes use the original format.

**Offline delivery.** Your Mac retains pending messages locally and retries with backoff. If neither Mac can accept a connection, for example when both are behind carrier-grade NAT without reachable IPv6, direct delivery waits until connectivity changes.

**Delivery through a friend.** A mutual contact who previously enabled offline forwarding can still act as a *postino*. Their Mac can hold a signed, sealed envelope for up to seven days and forward it when the recipient connects. The branch icon means a postino has acknowledged holding a copy. Attachment bytes transfer separately from the sender.

## Identity and local storage

- The recovery key encodes a 256-bit seed and a 64-bit checksum in Crockford Base32, so a mistyped character is caught. The seed derives the Ed25519 identity that signs each Mac's X25519 device key. A saved key file is readable only by your user account. The recovery seed and this Mac's device key are stored in the local Keychain.
- Direct sessions use `Noise_IK_25519_ChaChaPoly_SHA256`. In a chat, choose **Verify contact** and compare the safety number with the fingerprint your contact sees under **My identity**.
- A postino envelope is sealed with HPKE to a signed device prekey when one is available, with the recipient's device key as a fallback. Groups keep a signed membership history and deliver messages to members over individual channels.
- The app stores `miqat.sqlite` and the `Attachments/` directory under `Application Support/MiQat` in its sandbox container. SQLite holds message text and the full-text search index. At-rest protection relies on macOS account permissions and disk encryption.

## Development

| Command | Result |
| --- | --- |
| `make` | Generate the Xcode project, build the Debug app and open it. |
| `make build` | Generate the project and build the app. |
| `make two` | Build and open the app twice, as two separate people, to try a chat on one Mac. |
| `make test` | Run all Swift package tests, including peer-to-peer delivery over loopback. |
| `make dmg` | Build a universal Release app and package it as a disk image in `build/`. |
| `make screenshots` | Open the app with sample chats and save the README images in `docs/screenshots/`. |
| `make clean` | Remove `build/` and the generated `MiQat.xcodeproj`. |

To work in Xcode, run `xcodegen generate`, open `MiQat.xcodeproj`, select the **MiQat** scheme and choose **Sign to Run Locally** in the target's signing settings. Edit [project.yml](project.yml) for changes that must survive regeneration.

The [SwiftUI app](App/Sources) handles onboarding, chat windows, settings and notifications. The reusable [MiQatKit package](Packages/MiQatKit/Sources) is split into five modules.

| Module | Responsibility |
| --- | --- |
| MiQatCore | Shared models, message ordering, Markdown and code highlighting |
| MiQatCrypto | Identities, invites, Noise sessions, group membership and sealed envelopes |
| MiQatNet | TCP framing, Bonjour discovery and router port mapping |
| MiQatStore | SQLite persistence, the outbox, paged history and FTS5 search |
| MiQatEngine | Message delivery, retries, attachments, postino forwarding and multi-Mac sync |

The [package tests](Packages/MiQatKit/Tests) include protocol vectors, SQLite migrations, conversation tests and paging budgets for a 5,000-message history. To run just the store's paging tests from the repository root, use `swift test --package-path Packages/MiQatKit --filter PagingTests`.
