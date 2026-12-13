import Foundation

/// Splits a message into plain text and fenced code blocks.
public enum MessageMarkup {
    public enum Block: Equatable, Sendable {
        case text(String)
        case code(language: String?, code: String)
    }

    /// Source ranges let the editor style the actual draft without replacing text or moving the caret.
    public struct Fence: Sendable {
        public let range: Range<String.Index>
        public let body: Range<String.Index>
        public let language: String?
        public let isClosed: Bool
    }

    public static func fences(in text: String) -> [Fence] {
        guard text.contains("```") else { return [] }
        var result: [Fence] = []
        var opening: (start: String.Index, body: String.Index, language: String?)?

        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let trimmed = line.drop(while: \.isWhitespace)
            guard trimmed.hasPrefix("```") else { continue }
            if let start = opening {
                guard trimmed.dropFirst(3).allSatisfy(\.isWhitespace) else { continue }
                let end = line.startIndex > start.body ? text.index(before: line.startIndex) : start.body
                result.append(Fence(range: start.start..<line.endIndex, body: start.body..<end,
                                    language: start.language, isClosed: true))
                opening = nil
            } else {
                let suffix = trimmed.dropFirst(3)
                let tag = suffix.trimmingCharacters(in: .whitespaces)
                let hasNewline = line.endIndex < text.endIndex
                // Pasting source immediately after the third backtick must keep its first line.
                let hasTag = hasNewline && !tag.isEmpty && tag.allSatisfy {
                    $0.isLetter || $0.isNumber || "_+.#-".contains($0)
                }
                let nextLine = hasNewline ? text.index(after: line.endIndex) : text.endIndex
                let body = tag.isEmpty || hasTag ? nextLine : suffix.startIndex
                opening = (line.startIndex, body, hasTag ? tag.lowercased() : nil)
            }
        }
        if let start = opening {
            result.append(Fence(range: start.start..<text.endIndex, body: start.body..<text.endIndex,
                                language: start.language, isClosed: false))
        }
        return result
    }

    public static func blocks(_ message: String) -> [Block] {
        var blocks: [Block] = []
        var cursor = message.startIndex
        func appendText(until end: String.Index) {
            let text = message[cursor..<end].trimmingCharacters(in: .newlines)
            if !text.isEmpty { blocks.append(.text(text)) }
        }
        for fence in fences(in: message) {
            appendText(until: fence.range.lowerBound)
            blocks.append(.code(language: fence.language, code: String(message[fence.body])))
            cursor = fence.range.upperBound
        }
        appendText(until: message.endIndex)
        return blocks
    }

    /// Send standard fenced Markdown, including to older clients. Leave the editable draft untouched.
    public static func preparedForSending(_ draft: String) -> String {
        var result = ""
        var cursor = draft.startIndex
        for fence in fences(in: draft) {
            let start = fence.body.lowerBound
            if !fence.body.isEmpty, !draft[draft.index(before: start)].isNewline {
                result += draft[cursor..<start] + "\n"
                cursor = start
            }
            if !fence.isClosed {
                result += draft[cursor...]
                if result.last?.isNewline != true { result += "\n" }
                return result + "```"
            }
        }
        if result.isEmpty { return draft }
        result += draft[cursor...]
        return result
    }
}

extension MessageMarkup {
    /// Whether a Markdown link in a received message may be clicked: only http(s) and mailto,
    /// and not when its text names a different site than the one it opens ("[bank.com](evil.com)").
    public static func isSafeLink(_ url: URL, shownAs text: String) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "mailto" { return true }
        guard scheme == "https" || scheme == "http", let host = url.host?.lowercased() else { return false }
        let shown = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let shownHost = Self.host(in: shown) else { return true }
        return shownHost == host || host.hasSuffix("." + shownHost) || shownHost.hasSuffix("." + host)
    }

    /// The host a link text looks like, such as "bank.com" in "https://bank.com/login" or "www.bank.com".
    static func host(in text: String) -> String? {
        guard !text.contains(" ") else { return nil }
        let candidate = text.contains("://") ? text : "https://" + text
        guard let host = URL(string: candidate)?.host?.lowercased(), host.contains("."),
              host.split(separator: ".").last.map({ $0.count >= 2 && $0.allSatisfy(\.isLetter) }) == true
        else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
