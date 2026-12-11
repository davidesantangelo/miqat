import Foundation

/// Splits a message into Markdown text and fenced code blocks.
public enum MessageMarkup {
    public enum Block: Equatable, Sendable {
        case text(String)
        case code(language: String?, code: String)
    }

    public static func blocks(_ message: String) -> [Block] {
        var blocks: [Block] = []
        var text: [Substring] = []
        var code: [Substring] = []
        var language: String?
        var inCode = false

        func flushText() {
            let joined = text.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.isEmpty { blocks.append(.text(joined)) }
            text.removeAll()
        }

        for line in message.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    blocks.append(.code(language: language, code: code.joined(separator: "\n")))
                    code.removeAll()
                    language = nil
                    inCode = false
                } else {
                    flushText()
                    let tag = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
                    language = tag.isEmpty ? nil : tag
                    inCode = true
                }
            } else if inCode {
                code.append(line)
            } else {
                text.append(line)
            }
        }
        if inCode {
            // Unclosed fence: still show it as code.
            blocks.append(.code(language: language, code: code.joined(separator: "\n")))
        }
        flushText()
        return blocks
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
