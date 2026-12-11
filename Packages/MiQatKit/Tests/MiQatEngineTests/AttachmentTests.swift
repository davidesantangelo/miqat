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

        let complete = try await eventually {
            let message = try await aliceEngine.message(id: sent.id)
            return message?.attachment?.isComplete == true
        }
        #expect(complete)
        let received = try Data(contentsOf: aliceEngine.fileURL(for: attachment))
        #expect(received == original)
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
}
