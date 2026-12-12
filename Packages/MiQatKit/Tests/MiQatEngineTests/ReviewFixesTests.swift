import Foundation
import MiQatCore
import MiQatCrypto
@testable import MiQatEngine
import MiQatStore
import Testing

/// Regressions found in the code review: frames that could never fit, files a contact could
/// replace, chats that stayed hidden and a long history that never synced.
@Suite(.serialized) struct ReviewFixesTests {
    func account(_ name: String) throws -> LocalAccount {
        try AccountStore(secrets: InMemorySecretStore()).create(displayName: name).account
    }

    func eventually(_ condition: () async throws -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < deadline {
            if try await condition() { return true }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    @Test func textThatCannotFitInAFrameIsRefused() async throws {
        let engine = Engine(store: try SQLiteStore.inMemory())
        let bob = try account("Bob").identity.publicKey
        // Every newline doubles on the wire ("\n" in JSON), so this can never be sent.
        let tooLong = String(repeating: "\n", count: 40_000)
        await #expect(throws: EngineError.messageTooLong) { _ = try await engine.send("a" + tooLong, to: bob) }
        #expect(try await engine.messages(with: bob).isEmpty)
        // Plain text up to the limit still goes out.
        let fits = try await engine.send(String(repeating: "a", count: 60_000), to: bob)
        #expect(fits.text.count == 60_000)
        #expect(Engine.encode(.message(WireMessage(fits))).count <= Engine.maxFramePayload)
    }

    @Test func aContactCannotReuseTheIdOfMyFile() async throws {
        let engine = Engine(store: try SQLiteStore.inMemory())
        let bob = try account("Bob").identity.publicKey
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("review-\(UUID()).txt")
        try Data("mine".utf8).write(to: source)
        let mine = try await engine.importFile(at: source)
        _ = try await engine.send("", to: bob, attachment: mine)

        // Bob announces a file with the same id, then deletes his message.
        let wire = WireMessage(id: UUID(), text: "look", sentAt: .now, lamport: 1, replyTo: nil,
                               attachment: mine, preview: nil)
        await engine.handle(Engine.encode(.message(wire)), from: bob, channel: nil)
        let received = try #require(try await engine.message(id: wire.id))
        #expect(received.attachment == nil)
        await engine.handle(Engine.encode(.delete(op: UUID(), message: wire.id)), from: bob, channel: nil)
        #expect(FileManager.default.fileExists(atPath: engine.fileURL(for: mine).path))
    }

    @Test func aDirectMessageFromAGroupMateShowsTheChat() async throws {
        let store = try SQLiteStore.inMemory()
        let engine = Engine(store: store)
        let carol = try account("Carol").identity.publicKey
        try await store.save(Contact(id: carol, displayName: "Carol", isGroupOnly: true))
        let wire = WireMessage(id: UUID(), text: "hi", sentAt: .now, lamport: 1, replyTo: nil,
                               attachment: nil, preview: nil)
        await engine.handle(Engine.encode(.message(wire)), from: carol, channel: nil)
        #expect(try await store.contacts().first { $0.id == carol }?.isGroupOnly == false)
    }

    @Test func partialDownloadsCanNotCollideWithTheFile() throws {
        let engine = Engine(store: try SQLiteStore.inMemory())
        let attachment = Attachment(name: "download.part", size: 1, sha256: Data(count: 32), type: "public.data", received: 0)
        #expect(engine.partURL(for: attachment) != engine.fileURL(for: attachment))
        #expect(engine.partURL(for: attachment).lastPathComponent.hasPrefix("."))
        #expect(!Engine.safeName(".hidden").hasPrefix("."))
    }

    @Test(.timeLimit(.minutes(2))) func aLongHistorySyncsToMyOtherMac() async throws {
        let (alice1, key) = try AccountStore(secrets: InMemorySecretStore()).create(displayName: "Alice")
        let alice2 = try AccountStore(secrets: InMemorySecretStore()).restore(recoveryKey: key, displayName: "Alice")
        let bob = try account("Bob")
        let mac1 = Engine(store: try SQLiteStore.inMemory())
        let mac2 = Engine(store: try SQLiteStore.inMemory())
        defer { Task { await mac1.stop(); await mac2.stop() } }
        let port1 = try await mac1.start(account: alice1, bonjour: false, portMapping: false)

        // Bob is offline: 300 messages wait for him on the first Mac, far more than one frame holds.
        let bobInvite = try bob.invite(endpoints: [Endpoint(host: "127.0.0.1", port: 9, kind: .lan)])
        try await mac1.addContact(from: Invite.parse(bobInvite.link))
        await mac1.setSendsLinkPreviews(false)
        let line = String(repeating: "x", count: 300)
        for n in 0..<300 { _ = try await mac1.send("\(n) \(line)", to: bob.identity.publicKey) }

        try await mac2.start(account: alice2, bonjour: false, portMapping: false)
        await mac2.rememberSiblings([alice1.device.agreementKey.publicKey.rawRepresentation],
                                    endpoints: [Endpoint(host: "127.0.0.1", port: port1, kind: .lan)])
        #expect(try await eventually {
            try await mac2.messages(with: bob.identity.publicKey).count == 300
        })
    }
}
