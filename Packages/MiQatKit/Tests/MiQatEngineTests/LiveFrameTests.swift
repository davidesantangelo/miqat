import Foundation
import MiQatCore
import MiQatStore
import Testing
@testable import MiQatEngine

@Suite struct LiveFrameTests {
    let message = WireMessage(id: UUID(), text: "Ciao 👋", sentAt: .now, lamport: 123,
                              replyTo: nil, attachment: nil, preview: nil)

    @Test func compactTextAndLegacyFallback() throws {
        let frame = WireFrame.message(message)
        let old = LiveFrame.encode(frame, compact: false)
        let compact = LiveFrame.encode(frame, compact: true)
        #expect(compact.count == 33 + message.text.utf8.count)
        #expect(compact.count < old.count)
        #expect(LiveFrame.decode(compact, compact: false) == nil)
        for data in [old, compact] {
            guard case .message(let restored) = LiveFrame.decode(data, compact: true) else {
                Issue.record("Missing direct message")
                continue
            }
            #expect(restored.id == message.id)
            #expect(restored.text == message.text)
            #expect(restored.lamport == message.lamport)
            #expect(abs(restored.sentAt.timeIntervalSince(message.sentAt)) < 0.001)
        }
        guard case .message = try JSONDecoder.wire.decode(WireFrame.self, from: old) else {
            Issue.record("Legacy receiver needs JSON")
            return
        }
        var reply = message
        reply.replyTo = UUID()
        let encoded = LiveFrame.encode(.message(reply), compact: true)
        guard case .message(let restored) = LiveFrame.decode(encoded, compact: true) else {
            Issue.record("Missing reply")
            return
        }
        #expect(restored.replyTo == reply.replyTo)
    }

    @Test func compressedGroupTextAndFileRoundTrip() throws {
        let op = UUID(), group = UUID()
        var long = message
        long.text = String(repeating: "a", count: WireMessage.maxText)
        let encoded = LiveFrame.encode(.groupMessage(op: op, group: group, message: long), compact: true)
        #expect(encoded.count < 1024)
        guard case .groupMessage(let operation, let id, let restored) = LiveFrame.decode(encoded, compact: true) else {
            Issue.record("Missing group message")
            return
        }
        #expect(operation == op && id == group && restored.id == long.id && restored.text == long.text)

        for size in [1, 250, Engine.chunkSize] {
            let bytes = Data(repeating: 123, count: size)
            let packet = LiveFrame.encode(.fileChunk(file: op, offset: 1234, data: bytes), compact: true)
            #expect(packet.count <= 25 + size)
            guard case .fileChunk(let id, let offset, let data) = LiveFrame.decode(packet, compact: true) else {
                Issue.record("Missing file chunk")
                continue
            }
            #expect(id == op && offset == 1234 && data == bytes)
        }
    }

    @Test func acknowledgementsAndReceipts() {
        let op = UUID()
        let ids = (0..<Engine.maxIDsPerFrame).map { _ in UUID() }
        let ack = LiveFrame.encode(.ack(ids), compact: true)
        #expect(ack.count == 1 + ids.count * 16)
        let receipt = LiveFrame.encode(.read(op: op, ids: ids), compact: true)
        guard case .ack(let received) = LiveFrame.decode(ack, compact: true),
              case .read(let readOp, let readIDs) = LiveFrame.decode(receipt, compact: true) else {
            Issue.record("Missing acknowledgement or read receipt")
            return
        }
        #expect(ids == received && op == readOp && ids == readIDs)
    }

    @Test func rejectsInvalidPackets() {
        let text = LiveFrame.encode(.message(message), compact: true)
        for length in 0..<33 {
            #expect(LiveFrame.decode(text.prefix(length), compact: true) == nil)
        }
        let partial = LiveFrame.encode(.ack([UUID()]), compact: true).dropLast()
        #expect(LiveFrame.decode(partial, compact: true) == nil)
        #expect(LiveFrame.decode(Data(count: Engine.maxFramePayload + 1), compact: true) == nil)
        var long = message
        long.text = String(repeating: "z", count: 2048)
        let compressed = LiveFrame.encode(.message(long), compact: true)
        #expect(LiveFrame.decode(compressed.prefix(4), compact: true) == nil)
    }

    @Test func previewsAreOffByDefault() async throws {
        let engine = Engine(store: InMemoryStore())
        #expect(await !engine.sendsLinkPreviews)
        #expect(await !engine.downloadsAutomatically)
    }
}
