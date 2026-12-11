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
