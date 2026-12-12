import Foundation
import MiQatCore
import MiQatCrypto
import MiQatEngine
import MiQatStore
import Testing

@Suite(.serialized) struct AttachmentTests {
    func eventually(_ condition: () async throws -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if try await condition() { return true }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    @Test func fileArrivesInChunksAndMatchesTheOriginal() async throws {
        let alice = try AccountStore(secrets: InMemorySecretStore()).create(displayName: "Alice").account
        let bob = try AccountStore(secrets: InMemorySecretStore()).create(displayName: "Bob").account
        let aliceEngine = Engine(store: try SQLiteStore.inMemory())
        let bobEngine = Engine(store: try SQLiteStore.inMemory())
        defer { Task { await aliceEngine.stop(); await bobEngine.stop() } }
        let port = try await aliceEngine.start(account: alice, bonjour: false, portMapping: false)
        try await bobEngine.start(account: bob, bonjour: false, portMapping: false)
        let invite = try alice.invite(endpoints: [Endpoint(host: "127.0.0.1", port: port, kind: .lan)])
        try await bobEngine.addContact(from: Invite.parse(invite.link))

        // 1.5 MB of varied bytes: more than one window and many chunks.
        let original = Data((0..<(1_500_000)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 7) })
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("report-\(UUID()).bin")
        try original.write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }

        let attachment = try await bobEngine.importFile(at: source)
        #expect(attachment.size == UInt64(original.count))
        #expect(attachment.isComplete)
        let sent = try await bobEngine.send("Here is the report", to: alice.identity.publicKey, attachment: attachment)

        #expect(try await eventually { try await bobEngine.message(id: sent.id)?.status == .delivered })
        #expect(try await aliceEngine.message(id: sent.id)?.attachment?.received == 0)
        #expect(await aliceEngine.activeDownloads.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: aliceEngine.fileURL(for: attachment).path))
        try await aliceEngine.requestDownload(attachment.id)
        try await aliceEngine.requestDownload(attachment.id)
        let complete = try await eventually {
            let message = try await aliceEngine.message(id: sent.id)
            return message?.attachment?.isComplete == true
        }
        #expect(complete)
        let received = try Data(contentsOf: aliceEngine.fileURL(for: attachment))
        #expect(received == original)
        #expect(await aliceEngine.waitingDownloads.isEmpty)

        await aliceEngine.setDownloadsAutomatically(true)
        let another = try await bobEngine.importFile(at: source)
        let automatic = try await bobEngine.send("", to: alice.identity.publicKey, attachment: another)
        #expect(try await eventually {
            try await aliceEngine.message(id: automatic.id)?.attachment?.isComplete == true
        })
    }

    @Test func oversizedFilesAreRefused() async throws {
        let engine = Engine(store: InMemoryStore())
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("big-\(UUID()).bin")
        FileManager.default.createFile(atPath: source.path, contents: nil)
        let handle = try FileHandle(forWritingTo: source)
        try handle.truncate(atOffset: Attachment.maxSize + 1)
        try handle.close()
        defer { try? FileManager.default.removeItem(at: source) }
        await #expect(throws: FileError.tooLarge) { _ = try await engine.importFile(at: source) }
    }

    @Test func reconnectOnlyFetchesTheRequestedFile() async throws {
        let alice = try AccountStore(secrets: InMemorySecretStore()).create(displayName: "Alice").account
        let bob = try AccountStore(secrets: InMemorySecretStore()).create(displayName: "Bob").account
        let sender = Engine(store: try SQLiteStore.inMemory())
        let receiver = Engine(store: try SQLiteStore.inMemory())
        defer { Task { await sender.stop(); await receiver.stop() } }
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("file-\(UUID()).txt")
        try Data("small file".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let first = try await sender.importFile(at: source)
        let second = try await sender.importFile(at: source)
        let port = try await sender.start(account: alice, bonjour: false, portMapping: false)
        try await receiver.start(account: bob, bonjour: false, portMapping: false)
        let invite = try alice.invite(endpoints: [Endpoint(host: "127.0.0.1", port: port, kind: .lan)])
        try await receiver.addContact(from: invite)
        #expect(try await eventually { await sender.onlineContacts.contains(bob.identity.publicKey) })
        let a = try await sender.send("", to: bob.identity.publicKey, attachment: first)
        let b = try await sender.send("", to: bob.identity.publicKey, attachment: second)
        #expect(try await eventually { try await receiver.message(id: b.id) != nil })
        await sender.stop()
        #expect(try await eventually { await !receiver.onlineContacts.contains(alice.identity.publicKey) })
        try await receiver.requestDownload(first.id)
        #expect(await receiver.waitingDownloads == [first.id])
        try await sender.start(account: alice, port: port, bonjour: false, portMapping: false)
        #expect(try await eventually { try await receiver.message(id: a.id)?.attachment?.isComplete == true })
        #expect(try await receiver.message(id: b.id)?.attachment?.received == 0)
        #expect(!FileManager.default.fileExists(atPath: receiver.fileURL(for: second).path))
    }
}
