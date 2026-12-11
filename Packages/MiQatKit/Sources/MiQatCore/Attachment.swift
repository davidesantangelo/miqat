import Foundation

/// A file sent with a message. The bytes travel separately, in chunks the receiver asks for,
/// so a transfer resumes where it stopped and never needs the whole file in memory.
public struct Attachment: Codable, Hashable, Sendable {
    public static let maxSize: UInt64 = 100 * 1024 * 1024

    public let id: UUID
    public let name: String
    public let size: UInt64
    /// SHA-256 of the whole file, checked by the receiver before the file is shown.
    public let sha256: Data
    /// Uniform type identifier, such as public.png.
    public let type: String
    /// Bytes stored on this Mac. Equal to `size` once the file is complete.
    public var received: UInt64

    public init(id: UUID = UUID(), name: String, size: UInt64, sha256: Data, type: String, received: UInt64) {
        self.id = id
        self.name = name
        self.size = size
        self.sha256 = sha256
        self.type = type
        self.received = received
    }

    public var isComplete: Bool { received >= size }
    public var progress: Double { size == 0 ? 1 : min(1, Double(received) / Double(size)) }

    /// The same attachment as a receiver first learns about it: nothing stored yet.
    public var announced: Attachment {
        var copy = self
        copy.received = 0
        return copy
    }
}

/// A preview of the first link in a message, made by the sender so receivers never fetch anything.
public struct LinkPreview: Codable, Hashable, Sendable {
    public let url: URL
    public let title: String
    public let summary: String?

    public init(url: URL, title: String, summary: String?) {
        self.url = url
        self.title = title
        self.summary = summary
    }

    /// The first http(s) link in a text.
    public static func firstURL(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        for match in detector.matches(in: text, range: range) {
            if let url = match.url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
                return url
            }
        }
        return nil
    }

    /// Reads Open Graph tags, falling back to the page title and description.
    public static func parse(html: String, url: URL) -> LinkPreview? {
        let title = meta("og:title", in: html) ?? tagText("title", in: html)
        guard let title, !title.isEmpty else { return nil }
        let summary = meta("og:description", in: html) ?? meta("description", in: html)
        return LinkPreview(url: url, title: String(title.prefix(200)), summary: summary.map { String($0.prefix(300)) })
    }

    static func meta(_ name: String, in html: String) -> String? {
        // <meta property="og:title" content="..."> or name=, in either attribute order.
        var search = html[...]
        while let start = search.range(of: "<meta", options: .caseInsensitive) {
            guard let end = search.range(of: ">", range: start.upperBound..<search.endIndex) else { break }
            let tag = String(search[start.upperBound..<end.lowerBound])
            search = search[end.upperBound...]
            let key = attribute("property", in: tag) ?? attribute("name", in: tag)
            if key?.lowercased() == name, let content = attribute("content", in: tag) {
                return decodeEntities(content).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    static func attribute(_ name: String, in tag: String) -> String? {
        for quote in ["\"", "'"] {
            if let start = tag.range(of: "\(name)=\(quote)", options: .caseInsensitive),
               let end = tag.range(of: quote, range: start.upperBound..<tag.endIndex) {
                return String(tag[start.upperBound..<end.lowerBound])
            }
        }
        return nil
    }

    static func tagText(_ name: String, in html: String) -> String? {
        guard let open = html.range(of: "<\(name)", options: .caseInsensitive),
              let openEnd = html.range(of: ">", range: open.upperBound..<html.endIndex),
              let close = html.range(of: "</\(name)>", options: .caseInsensitive,
                                     range: openEnd.upperBound..<html.endIndex)
        else { return nil }
        return decodeEntities(String(html[openEnd.upperBound..<close.lowerBound]))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
}

extension LinkPreview {
    /// A web link with short texts: safe to show and to open.
    public var isSafe: Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return false }
        return title.count <= 200 && (summary?.count ?? 0) <= 300 && url.absoluteString.utf8.count <= 2048
    }
}
