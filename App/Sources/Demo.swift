#if DEBUG
import AppKit
import CryptoKit
import Foundation
import MiQatCore
import MiQatCrypto
import MiQatEngine
import MiQatStore

/// A sample conversation history for screenshots, kept in memory: `MiQat -demo YES -demoChat group`.
/// Debug builds only. It never touches the Keychain, the database or the network beyond a local listener.
/// `scripts/screenshots.sh` launches the app this way to capture the images in the README.
enum Demo {
    static let isOn = UserDefaults.standard.bool(forKey: "demo")
    /// Which chat opens: `code` (a direct chat with a code block) or `group`.
    static let chat = UserDefaults.standard.string(forKey: "demoChat") ?? "code"
    static let myName = "Alex Rivera"
    /// The window's content size, so every screenshot has the same proportions.
    static let windowSize = NSSize(width: 860, height: 640)

    struct Seeded {
        let selection: ChatID
        let online: Set<IdentityKey>
    }

    /// Fills the store with contacts, a group and messages, and returns the chat to open.
    static func seed(store: MessageStore, engine: Engine, me: LocalAccount) async -> Seeded {
        // The first byte sets the colour of each contact's initials in the toolbar.
        let sofia = person("Sofia Marino", hue: 0.93)
        let liam = person("Liam Chen", hue: 0.58)
        let priya = person("Priya Nair", hue: 0.08)
        let jonas = person("Jonas Weber", hue: 0.38)
        let emma = person("Emma Laurent", hue: 0.75)
        for contact in [sofia, liam, priya, jonas, emma] {
            try? await store.save(contact)
        }

        var clock: UInt64 = 1
        func at(_ hour: Int, _ minute: Int) -> Date {
            Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: .now) ?? .now
        }
        func save(_ text: String, with contact: Contact, group: UUID? = nil, outgoing: Bool = false,
                  at time: Date, replyTo: UUID? = nil, unread: Bool = false,
                  attachment: Attachment? = nil, edited: Bool = false) async -> UUID {
            clock += 1
            let message = Message(contact: outgoing && group != nil ? me.identity.publicKey : contact.id,
                                  group: group, direction: outgoing ? .outgoing : .incoming, text: text,
                                  sentAt: time, lamport: clock, status: outgoing ? .read : .delivered,
                                  replyTo: replyTo, editedAt: edited ? time : nil, isUnread: unread,
                                  attachment: attachment)
            try? await store.save(message)
            return message.id
        }

        // A direct chat about code.
        _ = await save("I pushed the sync fixes last night, the tests are green now ✅", with: sofia, outgoing: true,
                       at: at(8, 54))
        _ = await save("Morning! Great, I’ll review them after standup. Did you get the retry logic for the outbox "
                       + "working too?", with: sofia, at: at(9, 12))
        _ = await save("""
            Almost. The delay doubles up to five minutes, with some jitter so a whole group of Macs \
            doesn’t retry at the same moment:
            ```swift
            func nextDelay(after attempt: Int) -> Duration {
                // 1, 2, 4, 8 … seconds, capped at 5 minutes
                let base = min(pow(2.0, Double(attempt)), 300)
                let jitter = Double.random(in: 0...0.25) * base
                return .seconds(base + jitter)
            }
            ```
            """, with: sofia, outgoing: true, at: at(9, 15))
        _ = await save("Much cleaner 👌 Does the counter reset when the peer comes back online?",
                       with: sofia, at: at(9, 17))
        _ = await save("Yes, on every successful handshake. Messages queued in the meantime go out right away.",
                       with: sofia, outgoing: true, at: at(9, 18))

        // A group chat.
        var groupID: UUID?
        if let group = try? await engine.createGroup(name: "Launch Team", members: [sofia, liam, priya, jonas].map(\.id)) {
            groupID = group.id
            _ = await save("Release notes are drafted. @Alex can you check the Getting Started section?",
                           with: liam, group: group.id, at: at(10, 2))
            _ = await save("On it, comments before lunch.", with: liam, group: group.id, outgoing: true, at: at(10, 4))
            _ = await save("Here’s the final checklist for Thursday.", with: priya, group: group.id, at: at(10, 21),
                           attachment: Attachment(name: "Launch checklist.pdf", size: 2_480_000,
                                                  sha256: Data(count: 32), type: "com.adobe.pdf", received: 0))
            let tested = await save("Tested across two networks: messages sent while my laptop slept "
                                    + "arrived the moment it woke up.", with: jonas, group: group.id, at: at(10, 34))
            _ = await save("That’s the outbox doing its job 🎉", with: jonas, group: group.id, outgoing: true,
                           at: at(10, 36), replyTo: tested)
            _ = await save("Let’s ship it 🚀", with: sofia, group: group.id, at: at(10, 41))
        }

        // Unread chats show a dot on their toolbar shortcut.
        _ = await save("Are we still on for the demo at 3?", with: liam, at: at(10, 48), unread: true)
        _ = await save("Sent you the new icon sketches ✏️", with: emma, at: at(10, 52), unread: true)

        var selection = ChatID.contact(sofia.id)
        if chat == "group", let groupID { selection = .group(groupID) }
        return Seeded(selection: selection, online: [sofia.id, liam.id, jonas.id])
    }

    private static func person(_ name: String, hue: Double) -> Contact {
        var key = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        key[0] = UInt8(hue * 256)
        return Contact(id: IdentityKey(rawValue: key), displayName: name,
                       deviceKeys: [Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation],
                       isVerified: true)
    }

    /// Gives the chat window the same size and position on every run.
    @MainActor static func arrangeWindow() {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return }
        window.setContentSize(windowSize)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        // A file name: the image goes in the app's sandbox container, where `scripts/screenshots.sh` picks it up.
        if let name = UserDefaults.standard.string(forKey: "demoSnapshot") {
            Task {
                try? await Task.sleep(for: .seconds(3))
                snapshot(window, to: URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(name))
                NSApp.terminate(nil)
            }
        }
    }

    /// Draws the whole window, title bar included, at twice its size (sharp on Retina displays even when the
    /// Mac running this has a standard one), with rounded corners and a soft shadow, into a PNG file.
    @MainActor static func snapshot(_ window: NSWindow, to url: URL) {
        guard let frameView = window.contentView?.superview else { return }
        let scale: CGFloat = 2, radius: CGFloat = 16, margin: CGFloat = 40
        let size = frameView.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                         pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = size
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        guard let content = rep.cgImage else { return }

        let width = Int((size.width + 2 * margin) * scale), height = Int((size.height + 2 * margin) * scale)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.scaleBy(x: scale, y: scale)
        let rect = CGRect(x: margin, y: margin, width: size.width, height: size.height)
        let shape = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: CGColor(gray: 0, alpha: 0.35))
        context.addPath(shape)
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fillPath()
        context.restoreGState()
        context.addPath(shape)
        context.clip()
        context.draw(content, in: rect)
        context.resetClip()
        context.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), cornerWidth: radius, cornerHeight: radius,
                               transform: nil))
        context.setStrokeColor(CGColor(gray: 0.5, alpha: 0.35))
        context.setLineWidth(0.5)
        context.strokePath()
        guard let image = context.makeImage() else { return }
        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        try? png?.write(to: url)
    }
}
#endif
