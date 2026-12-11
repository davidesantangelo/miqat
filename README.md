# MiQat

A macOS app for end-to-end encrypted, peer-to-peer messaging with no servers in the middle.
Every Mac is both client and server; the first contact is made by exchanging an invite code.

## How it works

- **Pure peer-to-peer.** No relay, signaling, STUN or directory server. Each Mac listens on a port and connects directly to its contacts.
- **Works over the internet.** The port is opened on the home router with PCP, NAT-PMP or UPnP; IPv6 is used directly where available. Bonjour finds contacts on the same local network.
- **End-to-end encrypted.** Live connections use the Noise protocol (`Noise_IK_25519_ChaChaPoly_SHA256`) built on CryptoKit. Messages left with a friend for an offline contact are sealed with HPKE to the recipient's device and signed by the sender.
- **Offline delivery.** Messages to an offline contact wait in a persistent outbox and go out when either side reconnects. Optionally, a mutual friend (the *postino*) holds sealed copies, so a message can arrive even if the sender is offline by then.
- **No accounts.** A user is their public key. At sign-up the app shows a 24-word recovery key; the same words restore the same identity on another Mac.
- **Honest limits.** If both peers are behind carrier-grade NAT with no IPv6 and no mutual contact, a direct connection is not possible, and the app says so.

## Project layout

| Path | Contents |
| --- | --- |
| `App/` | SwiftUI app (two-column window, settings, menu bar extra, notifications) |
| `Packages/MiQatKit/` | Swift package with all the logic |
| `MiQatCore` | Models: contacts, messages, attachments, link previews, Lamport clock, Markdown and code highlighting |
| `MiQatCrypto` | Recovery key and identity, device keys, invites, Noise IK, signed address records, group chains, sealed envelopes |
| `MiQatNet` | Listener, Bonjour, PCP/NAT-PMP/UPnP port mapping |
| `MiQatStore` | SQLite persistence through GRDB, outbox, FTS5 search |
| `MiQatEngine` | Delivery, retries, groups, file transfer, multi-device sync, postino, address gossip |

## Development

Requirements: macOS 15+, Xcode 16+, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
xcodegen            # generates MiQat.xcodeproj from project.yml
open MiQat.xcodeproj

cd Packages/MiQatKit && swift test
```

The Xcode project is not checked in; regenerate it from `project.yml`.

## Roadmap

| Milestone | Goal |
| --- | --- |
| M0 ✅ | Foundations: package, app skeleton, CI |
| M1 ✅ | Identity and invites: 24-word recovery key, Keychain, signed invite link and QR, onboarding |
| M2 ✅ | Encrypted LAN chat: TCP listener, Bonjour, Noise IK; Markdown and syntax-highlighted code blocks |
| M3 ✅ | Persistence and offline: GRDB, outbox, retries, acks and sync; replies, reactions, edits, read receipts, full-text search |
| M4 ✅ | Internet (MVP): PCP, NAT-PMP, UPnP, IPv6, signed address gossip |
| M5 ✅ | Group chats (signed membership chain, fan-out delivery, mentions, up to 50 members) and multi-device sync |
| M6 ✅ | Attachments (chunked, resumable, up to 100 MB), sender-generated link previews, notifications with quick reply |
| M7 | Store-and-forward through friends ✅, forward secrecy for sealed envelopes with weekly signed prekeys ✅; still open: NAT hole punching, groups larger than 50 |

## Status

Everything up to M6 works, plus the postino from M7:

- Messages left with a friend are sealed to a signed prekey that each Mac rotates every week and deletes after three weeks, so a stolen Mac can't open older envelopes.

- One-to-one and group chats, on the same network or across the internet.
- Offline delivery, and the same account on several Macs kept in sync.
- Replies, reactions, edits, deletes, read receipts and search.
- Files up to 100 MB, link previews and notifications.

On launch, MiQat asks the router to open its port with PCP, NAT-PMP or UPnP and renews the mapping every 30 minutes. Settings shows whether the Mac is reachable and warns about carrier-grade NAT. Each Mac tells its contacts where it can be reached with a signed address record, so a contact whose address changes stays reachable.

## Performance

MiQat is meant to stay small and fast: native SwiftUI, CryptoKit and SQLite, and no web views or embedded JavaScript. A chat loads its newest 60 messages and older pages only as you scroll up. Parsed Markdown and highlighted code are cached in an `NSCache` that the system can empty under memory pressure. Search uses an FTS5 index that shares each message's rowid, so status, read and reaction updates never rewrite the index. With nothing to send, the app does no polling. CI fails if a page of a 5,000-message chat takes more than 50 ms, or a search more than 100 ms.
