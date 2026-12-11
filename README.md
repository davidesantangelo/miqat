# MiQat

A macOS app for end-to-end encrypted, peer-to-peer messaging with no servers in the middle.
Every Mac is both client and server; the first contact is made by exchanging an invite code.

## How it works

- **Pure peer-to-peer.** No relay, signaling, STUN or directory server. Each Mac listens on a port and connects directly to its contacts.
- **Works over the internet.** The port is opened on the home router with PCP, NAT-PMP or UPnP; IPv6 is used directly where available. Bonjour finds contacts on the same local network.
- **End-to-end encrypted.** Live connections use the Noise protocol (`Noise_IK_25519_ChaChaPoly_SHA256`) built on CryptoKit.
- **No accounts.** A user is their public key. At sign-up the app shows a 24-word recovery key; the same words restore the same identity on another Mac.
- **Honest limits.** If both peers are behind carrier-grade NAT with no IPv6 and no mutual contact, a direct connection is not possible, and the app says so.

## Project layout

| Path | Contents |
| --- | --- |
| `App/` | SwiftUI app (two-column window + menu bar extra) |
| `Packages/MiQatKit/` | Swift package with all the logic |
| `MiQatCore` | Models: contacts, messages, endpoints, Lamport clock |
| `MiQatCrypto` | Identity derived from the recovery key, device keys, fingerprints (Noise and HPKE coming) |
| `MiQatNet` | Listener, Bonjour, PCP/NAT-PMP/UPnP port mapping |
| `MiQatStore` | Persistence (in memory for now, GRDB in M3) |
| `MiQatEngine` | Delivery, retries, sync, address gossip |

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
| M0 | Foundations: package, app skeleton, CI |
| M1 | Identity and invites: 24-word recovery key, signed invite link and QR, onboarding |
| M2 | Encrypted LAN chat: TCP listener, Bonjour, Noise IK |
| M3 | Persistence and offline: GRDB, outbox, retries, acks and sync |
| M4 | Internet (MVP): PCP, NAT-PMP, UPnP, IPv6, signed address gossip |
| M5 | Later: store-and-forward through friends, hole punching, Double Ratchet, attachments |

## Status

Milestone M0. No networking or encryption feature is usable yet.
