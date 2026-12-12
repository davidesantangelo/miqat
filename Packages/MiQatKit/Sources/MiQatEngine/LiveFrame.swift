import Compression
import Foundation
import MiQatNet

/// Only for negotiated, authenticated live channels. Outbox entries, sealed envelopes
/// and connections to older Macs retain the original JSON representation.
enum LiveFrame {
    // Disjoint from the opening brace of a JSON object.
    private enum Tag: UInt8 {
        case text = 1, groupText, ack, read, chunk, compressed
    }

    static func encode(_ frame: WireFrame, compact: Bool, json: Data? = nil) -> Data {
        guard compact else { return json ?? Engine.encode(frame) }
        var data = Data()
        switch frame {
        case .message(let m) where m.isPlainText:
            data.append(Tag.text.rawValue)
            appendText(m, to: &data)
        case .groupMessage(let op, let group, let m) where m.isPlainText:
            data.append(Tag.groupText.rawValue)
            data.appendID(op)
            data.appendID(group)
            appendText(m, to: &data)
        case .ack(let ids):
            data.append(Tag.ack.rawValue)
            for id in ids { data.appendID(id) }
            return data
        case .read(let op, let ids):
            data.append(Tag.read.rawValue)
            data.appendID(op)
            for id in ids { data.appendID(id) }
            return data
        case .fileChunk(let id, let offset, let bytes):
            data.append(Tag.chunk.rawValue)
            data.appendID(id)
            data.appendNumber(offset)
            data.append(bytes)
        case .syncBatch(let items, _, _):
            data = json ?? Engine.encode(frame)
            // Don't compress invitation credentials together with other people's content.
            for item in items {
                if case .contact = item { return data }
            }
        case .groupChain:
            data = json ?? Engine.encode(frame)
        default:
            return json ?? Engine.encode(frame)
        }
        return compressIfSmaller(data)
    }

    // UUID, IEEE 754 seconds since Apple's reference date, Lamport clock, remaining UTF-8 bytes.
    private static func appendText(_ message: WireMessage, to data: inout Data) {
        data.appendID(message.id)
        data.appendNumber(message.sentAt.timeIntervalSinceReferenceDate.bitPattern)
        data.appendNumber(message.lamport)
        data.append(contentsOf: message.text.utf8)
    }

    static func decode(_ bytes: Data, compact: Bool) -> WireFrame? {
        guard !bytes.isEmpty, bytes.count <= Engine.maxFramePayload else { return nil }
        var data = bytes
        if compact, data.first == Tag.compressed.rawValue {
            guard let decoded = decompress(data.dropFirst()) else { return nil }
            data = decoded
        }
        guard compact, let first = data.first, let tag = Tag(rawValue: first) else {
            return try? JSONDecoder.wire.decode(WireFrame.self, from: data)
        }
        data.removeFirst()
        switch tag {
        case .compressed: return nil // Only one level is allowed.
        case .ack, .read:
            let op = tag == .read ? data.takeID() : nil
            guard (tag == .ack || op != nil), data.count.isMultiple(of: 16), data.count <= 1000 * 16 else {
                return nil
            }
            var ids: [UUID] = []
            while let id = data.takeID() { ids.append(id) }
            if let op { return .read(op: op, ids: ids) }
            return .ack(ids)
        case .chunk:
            guard let file = data.takeID(), let offset = data.takeNumber(),
                  !data.isEmpty, data.count <= Engine.chunkSize else { return nil }
            return .fileChunk(file: file, offset: offset, data: data)
        case .text, .groupText:
            let op = tag == .groupText ? data.takeID() : nil
            let group = tag == .groupText ? data.takeID() : nil
            guard let id = data.takeID(), let bits = data.takeNumber(), let lamport = data.takeNumber(),
                  data.count <= WireMessage.maxText, let text = String(data: data, encoding: .utf8) else { return nil }
            let seconds = Double(bitPattern: bits)
            guard seconds.isFinite else { return nil }
            let message = WireMessage(id: id, text: text, sentAt: Date(timeIntervalSinceReferenceDate: seconds),
                                      lamport: lamport, replyTo: nil, attachment: nil, preview: nil)
            if let op, let group { return .groupMessage(op: op, group: group, message: message) }
            return .message(message)
        }
    }

    /// Independent frames keep random access for file resumption. Never expand a frame
    /// or use compression to evade the existing transport size limit.
    private static func compressIfSmaller(_ data: Data) -> Data {
        guard data.count >= 512, data.count <= Engine.maxFramePayload else { return data }
        var out = Data(count: data.count - 1)
        let size = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, dst.count,
                                          src.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_LZFSE)
            }
        }
        guard size > 0, size + 1 < data.count else { return data }
        return Data([Tag.compressed.rawValue]) + out.prefix(size)
    }

    private static func decompress(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        // One extra byte distinguishes an exact fit from a truncated decode.
        var out = Data(count: Engine.maxFramePayload + 1)
        let size = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, dst.count,
                                          src.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_LZFSE)
            }
        }
        guard size > 0, size <= Engine.maxFramePayload else { return nil }
        out.count = size
        return out
    }
}

private extension WireMessage {
    var isPlainText: Bool { replyTo == nil && attachment == nil && preview == nil }
}

private extension Data {
    mutating func appendID(_ id: UUID) {
        Swift.withUnsafeBytes(of: id.uuid) { append(contentsOf: $0) }
    }

    mutating func appendNumber(_ number: UInt64) {
        Swift.withUnsafeBytes(of: number.bigEndian) { append(contentsOf: $0) }
    }

    mutating func takeID() -> UUID? {
        guard count >= 16 else { return nil }
        defer { removeFirst(16) }
        return UUID(uuid: withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) })
    }

    mutating func takeNumber() -> UInt64? {
        guard count >= 8 else { return nil }
        defer { removeFirst(8) }
        return UInt64(bigEndian: withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) })
    }
}

extension SecureChannel {
    func sendFrame(_ frame: WireFrame, json: Data? = nil) throws {
        try send(LiveFrame.encode(frame, compact: supportsCompactV1, json: json))
    }
}
