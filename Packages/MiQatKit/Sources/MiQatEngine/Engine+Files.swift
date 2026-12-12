import CryptoKit
import Foundation
import MiQatCore
import MiQatNet
import UniformTypeIdentifiers

/// A file this Mac is fetching: which message it belongs to, who has it, and how far it got.
struct Download: Sendable {
    let messageID: UUID
    let peer: IdentityKey
    var attachment: Attachment
    /// End of the window of bytes asked for; the next request goes out when it is reached.
    var windowEnd: UInt64
}

/// Attachments. The receiver asks for one window of bytes at a time and the sender streams
/// it in chunks, so memory stays flat whatever the file size and a transfer resumes from the
/// bytes already on disk. The file is shown only after its SHA-256 matches.
extension Engine {
    /// Fits a Noise transport message (64 KB) once base64-encoded in a JSON frame.
    static let chunkSize = 32 * 1024
    static let windowSize: UInt64 = 1024 * 1024

    // MARK: Public

    /// Where the file of an attachment is (or will be) on this Mac.
    public nonisolated func fileURL(for attachment: Attachment) -> URL {
        folder(for: attachment).appendingPathComponent(Self.safeName(attachment.name))
    }

    /// Copies a file into MiQat's storage and describes it, ready to send.
    public func importFile(at url: URL) async throws -> Attachment {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
        let size = UInt64(values.fileSize ?? 0)
        guard size <= Attachment.maxSize else { throw FileError.tooLarge }
        let draft = Attachment(name: url.lastPathComponent, size: size, sha256: Data(),
                               type: values.contentType?.identifier ?? UTType.data.identifier, received: size)
        let destination = fileURL(for: draft)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.copyItem(at: url, to: destination)
        // The copy is what gets sent: its size, not the one read before copying, goes in the announcement.
        let copied = UInt64(try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        guard copied <= Attachment.maxSize else {
            try? FileManager.default.removeItem(at: destination.deletingLastPathComponent())
            throw FileError.tooLarge
        }
        let hash = try Self.sha256(of: destination)
        return Attachment(id: draft.id, name: draft.name, size: copied, sha256: hash, type: draft.type,
                          received: copied)
    }

    // MARK: Receiving

    public func setDownloadsAutomatically(_ enabled: Bool) {
        downloadsAutomatically = enabled
    }

    public var activeDownloads: Set<UUID> { Set(downloads.keys) }
    public var waitingDownloads: Set<UUID> { Set(requestedDownloads.keys).subtracting(downloads.keys) }

    /// A click authorizes this file for this run, including reconnects, even
    /// when automatic downloads are disabled. A second click never restarts it.
    public func requestDownload(_ file: UUID) async throws {
        guard let message = try await store.message(withAttachment: file),
              message.direction == .incoming, !message.isDeleted, message.attachment?.isComplete == false,
              requestedDownloads[file] == nil, downloads[file] == nil else { return }
        let peer = message.contact
        requestedDownloads[file] = peer
        if channels[peer] == nil {
            Task { await self.connect(to: peer) }
        } else {
            await startDownload(of: message, from: peer)
        }
    }

    func downloadFailed(_ file: UUID) {
        requestedDownloads[file] = nil
        if let download = downloads.removeValue(forKey: file) {
            sink.yield(.downloadFailed(download.attachment.name))
        }
    }

    func startDownload(of message: Message, from peer: IdentityKey) async {
        guard message.direction == .incoming, !message.isDeleted,
              let attachment = message.attachment, !attachment.isComplete,
              downloadsAutomatically || requestedDownloads[attachment.id] == peer,
              peer != account?.identity.publicKey, downloads[attachment.id] == nil,
              let channel = channels[peer] else { return }
        let partial = partURL(for: attachment)
        // Partial files of earlier versions had a name a real file could have.
        let legacy = folder(for: attachment).appendingPathComponent("download.part")
        if !FileManager.default.fileExists(atPath: partial.path),
           FileManager.default.fileExists(atPath: legacy.path), Self.safeName(attachment.name) != "download.part" {
            try? FileManager.default.moveItem(at: legacy, to: partial)
        }
        let size: Int? = try? partial.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let onDisk = UInt64(size ?? 0)
        var download = Download(messageID: message.id, peer: peer, attachment: attachment, windowEnd: 0)
        download.attachment.received = min(onDisk, attachment.size)
        if download.attachment.received >= attachment.size {
            downloads[attachment.id] = download
            await finish(attachment.id)
            return
        }
        download.windowEnd = min(attachment.size, download.attachment.received + Self.windowSize)
        downloads[attachment.id] = download
        sink.yield(.messagesChanged(peer))
        try? await channel.send(Self.encode(.fileRequest(file: attachment.id, offset: download.attachment.received,
                                                         length: download.windowEnd - download.attachment.received)))
    }

    /// After a reconnect, picks up every unfinished file this peer can send.
    func resumeDownloads(from peer: IdentityKey) async {
        guard downloadsAutomatically || requestedDownloads.values.contains(peer),
              let pending = try? await store.pendingAttachments() else { return }
        for message in pending where message.contact == peer {
            await startDownload(of: message, from: peer)
        }
    }

    func receiveChunk(of file: UUID, offset: UInt64, data: Data, from peer: IdentityKey) async {
        guard var download = downloads[file], download.peer == peer, !data.isEmpty,
              offset == download.attachment.received,
              offset + UInt64(data.count) <= download.windowEnd else { return }
        let partial = partURL(for: download.attachment)
        do {
            try FileManager.default.createDirectory(at: partial.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: partial.path) {
                FileManager.default.createFile(atPath: partial.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: partial)
            defer { try? handle.close() }
            try handle.seek(toOffset: offset)
            try handle.write(contentsOf: data)
        } catch {
            downloadFailed(file)
            return
        }
        download.attachment.received = offset + UInt64(data.count)
        downloads[file] = download

        if download.attachment.isComplete {
            await finish(file)
        } else if download.attachment.received >= download.windowEnd {
            // One database write per window keeps progress across restarts without a write per chunk.
            guard let channel = channels[peer] else { downloads[file] = nil; return }
            await saveProgress(download)
            guard channels[peer] === channel, downloads[file] != nil else { return }
            download.windowEnd = min(download.attachment.size, download.attachment.received + Self.windowSize)
            downloads[file] = download
            try? await channel.send(Self.encode(.fileRequest(file: file, offset: download.attachment.received,
                                                             length: download.windowEnd - download.attachment.received)))
        }
    }

    private func finish(_ file: UUID) async {
        guard let download = downloads[file] else { return }
        let partial = partURL(for: download.attachment)
        let final = fileURL(for: download.attachment)
        guard let hash = try? Self.sha256(of: partial), hash == download.attachment.sha256 else {
            // Corrupt or forged: start over next time.
            try? FileManager.default.removeItem(at: partial)
            downloadFailed(file)
            var reset = download
            reset.attachment.received = 0
            await saveProgress(reset)
            return
        }
        try? FileManager.default.removeItem(at: final)
        do {
            try FileManager.default.moveItem(at: partial, to: final)
        } catch {
            downloadFailed(file)
            return
        }
        downloads[file] = nil
        requestedDownloads[file] = nil
        await saveProgress(download)
    }

    private func saveProgress(_ download: Download) async {
        do {
            try await store.updateProgress(download.attachment, for: download.messageID)
            sink.yield(.messagesChanged(download.peer))
        } catch {
            sink.yield(.downloadFailed(download.attachment.name))
        }
    }

    // MARK: Sending

    func serveFile(_ file: UUID, offset: UInt64, length: UInt64, over channel: SecureChannel) async {
        // Only to someone I sent the file to: a contact can't fetch files by guessing or reusing ids.
        guard let message = try? await store.message(withAttachment: file), message.direction == .outgoing,
              !message.isDeleted, recipients(of: message).contains(channel.remoteIdentity),
              let size = message.attachment?.size, offset < size, length > 0 else {
            try? await channel.send(Self.encode(.fileUnavailable(file: file)))
            return
        }
        let folder = attachmentsDirectory.appendingPathComponent(file.uuidString, isDirectory: true)
        // The file is the one entry whose name doesn't start with a dot: safeName never makes one,
        // and the partial download and Finder's files do.
        guard let name = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
                .first(where: { !$0.hasPrefix(".") }),
              let handle = try? FileHandle(forReadingFrom: folder.appendingPathComponent(name))
        else {
            try? await channel.send(Self.encode(.fileUnavailable(file: file)))
            return
        }
        defer { try? handle.close() }
        var position = offset
        let end = offset + min(length, Self.windowSize, size - offset)
        do {
            try handle.seek(toOffset: position)
            while position < end {
                let count = Int(min(UInt64(Self.chunkSize), end - position))
                guard let data = try handle.read(upToCount: count), !data.isEmpty else { break }
                try await channel.sendFrame(.fileChunk(file: file, offset: position, data: data))
                position += UInt64(data.count)
            }
        } catch {
            return
        }
    }

    // MARK: Helpers

    nonisolated func folder(for attachment: Attachment) -> URL {
        attachmentsDirectory.appendingPathComponent(attachment.id.uuidString, isDirectory: true)
    }

    /// Hidden, so it can never be the name of the file itself (see `safeName`).
    nonisolated func partURL(for attachment: Attachment) -> URL {
        folder(for: attachment).appendingPathComponent(".download.part")
    }

    /// A file name that can't climb out of its folder.
    static func safeName(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.hasPrefix(".") ? "file" + trimmed : String(trimmed.prefix(200))
    }

    static func sha256(of url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
            hasher.update(data: data)
        }
        return Data(hasher.finalize())
    }

    // MARK: Link previews

    /// Fetches a small preview of the first link, giving up after 3 seconds or 512 KB.
    func linkPreview(for text: String) async -> LinkPreview? {
        guard sendsLinkPreviews, let url = LinkPreview.firstURL(in: text) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              response.mimeType?.contains("html") ?? false else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count >= 512 * 1024 { break }
            }
        } catch {
            return nil
        }
        return LinkPreview.parse(html: String(decoding: data, as: UTF8.self), url: url)
    }

    public func setSendsLinkPreviews(_ value: Bool) { sendsLinkPreviews = value }
}

public enum FileError: Error, Equatable {
    case tooLarge
}
