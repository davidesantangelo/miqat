import Foundation

/// A small, dependency-free tokenizer for syntax highlighting in chat code blocks.
/// It recognizes comments, strings, numbers, keywords and capitalized type names.
public enum CodeHighlighter {
    public enum Kind: Sendable, Equatable {
        case plain, keyword, string, comment, number, type
    }

    public struct Segment: Sendable, Equatable {
        public let text: String
        public let kind: Kind
    }

    struct Language {
        var keywords: Set<String>
        var lineComments: [String]
        var blockComment: (open: String, close: String)?
        var stringDelimiters: Set<Character>
    }

    static let cLike: Set<Character> = ["\"", "'"]

    static func language(_ name: String?) -> Language {
        switch name?.lowercased() {
        case "swift":
            return Language(keywords: ["let", "var", "func", "if", "else", "guard", "return", "struct", "class",
                                       "enum", "case", "switch", "for", "in", "while", "import", "protocol",
                                       "extension", "public", "private", "internal", "static", "self", "Self",
                                       "true", "false", "nil", "try", "throw", "throws", "async", "await",
                                       "actor", "init", "where", "some", "any", "defer", "do", "catch",
                                       "mutating", "final", "override", "typealias", "break", "continue"],
                            lineComments: ["//"], blockComment: ("/*", "*/"), stringDelimiters: ["\""])
        case "python", "py":
            return Language(keywords: ["def", "class", "return", "if", "elif", "else", "for", "while", "in",
                                       "import", "from", "as", "with", "try", "except", "finally", "raise",
                                       "lambda", "yield", "async", "await", "None", "True", "False", "and",
                                       "or", "not", "is", "pass", "break", "continue", "global", "self"],
                            lineComments: ["#"], blockComment: nil, stringDelimiters: cLike)
        case "javascript", "js", "typescript", "ts", "jsx", "tsx":
            return Language(keywords: ["const", "let", "var", "function", "return", "if", "else", "for",
                                       "while", "of", "in", "class", "extends", "new", "this", "import",
                                       "export", "from", "default", "async", "await", "try", "catch",
                                       "throw", "null", "undefined", "true", "false", "typeof", "interface",
                                       "type", "enum", "switch", "case", "break", "continue"],
                            lineComments: ["//"], blockComment: ("/*", "*/"), stringDelimiters: ["\"", "'", "`"])
        case "go":
            return Language(keywords: ["func", "package", "import", "return", "if", "else", "for", "range",
                                       "var", "const", "type", "struct", "interface", "map", "chan", "go",
                                       "defer", "select", "switch", "case", "default", "nil", "true", "false",
                                       "break", "continue"],
                            lineComments: ["//"], blockComment: ("/*", "*/"), stringDelimiters: ["\"", "'", "`"])
        case "rust", "rs":
            return Language(keywords: ["fn", "let", "mut", "pub", "struct", "enum", "impl", "trait", "use",
                                       "mod", "return", "if", "else", "match", "for", "while", "loop", "in",
                                       "self", "Self", "true", "false", "async", "await", "move", "ref",
                                       "where", "const", "static", "crate", "dyn", "break", "continue"],
                            lineComments: ["//"], blockComment: ("/*", "*/"), stringDelimiters: ["\""])
        case "c", "cpp", "c++", "h", "java", "kotlin", "kt", "csharp", "cs", "objc":
            return Language(keywords: ["int", "char", "void", "float", "double", "long", "short", "unsigned",
                                       "struct", "class", "public", "private", "protected", "static", "const",
                                       "return", "if", "else", "for", "while", "do", "switch", "case",
                                       "break", "continue", "new", "delete", "this", "true", "false", "null",
                                       "nullptr", "import", "package", "fun", "val", "var", "namespace",
                                       "using", "include", "auto", "template", "typename", "override"],
                            lineComments: ["//"], blockComment: ("/*", "*/"), stringDelimiters: cLike)
        case "sh", "bash", "zsh", "shell":
            return Language(keywords: ["if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while",
                                       "case", "esac", "function", "return", "export", "local", "echo",
                                       "cd", "sudo"],
                            lineComments: ["#"], blockComment: nil, stringDelimiters: cLike)
        case "ruby", "rb":
            return Language(keywords: ["def", "end", "class", "module", "if", "elsif", "else", "unless",
                                       "while", "do", "return", "yield", "self", "nil", "true", "false",
                                       "require", "attr_accessor", "begin", "rescue"],
                            lineComments: ["#"], blockComment: nil, stringDelimiters: cLike)
        case "sql":
            return Language(keywords: ["select", "from", "where", "insert", "into", "values", "update", "set",
                                       "delete", "create", "table", "join", "left", "right", "inner", "on",
                                       "group", "by", "order", "limit", "and", "or", "not", "null", "as",
                                       "SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES", "UPDATE", "SET",
                                       "DELETE", "CREATE", "TABLE", "JOIN", "ON", "GROUP", "BY", "ORDER",
                                       "LIMIT", "AND", "OR", "NOT", "NULL", "AS"],
                            lineComments: ["--"], blockComment: ("/*", "*/"), stringDelimiters: ["'"])
        case "json":
            return Language(keywords: ["true", "false", "null"], lineComments: [], blockComment: nil,
                            stringDelimiters: ["\""])
        default:
            return Language(keywords: ["func", "function", "def", "fn", "let", "var", "const", "return", "if",
                                       "else", "for", "while", "class", "struct", "import", "true", "false",
                                       "null", "nil", "None"],
                            lineComments: ["//", "#"], blockComment: ("/*", "*/"), stringDelimiters: ["\"", "'", "`"])
        }
    }

    public static func highlight(_ code: String, language name: String?) -> [Segment] {
        let lang = language(name)
        let chars = Array(code)
        var segments: [Segment] = []
        var plain = ""
        var i = 0

        func emit(_ kind: Kind, _ range: Range<Int>) {
            if !plain.isEmpty { segments.append(Segment(text: plain, kind: .plain)); plain = "" }
            segments.append(Segment(text: String(chars[range]), kind: kind))
        }
        func starts(_ token: String, at index: Int) -> Bool {
            let t = Array(token)
            guard index + t.count <= chars.count else { return false }
            return Array(chars[index..<index + t.count]) == t
        }

        while i < chars.count {
            let c = chars[i]
            if lang.lineComments.contains(where: { starts($0, at: i) }) {
                var j = i
                while j < chars.count, !chars[j].isNewline { j += 1 }
                emit(.comment, i..<j); i = j
            } else if let block = lang.blockComment, starts(block.open, at: i) {
                var j = i + block.open.count
                while j < chars.count, !starts(block.close, at: j) { j += 1 }
                j = min(chars.count, j + block.close.count)
                emit(.comment, i..<j); i = j
            } else if lang.stringDelimiters.contains(c) {
                var j = i + 1
                while j < chars.count, chars[j] != c, !chars[j].isNewline || c == "`" {
                    j += chars[j] == "\\" ? 2 : 1
                }
                j = min(chars.count, j + 1)
                emit(.string, i..<j); i = j
            } else if c.isNumber, i == 0 || !(chars[i - 1].isLetter || chars[i - 1] == "_") {
                // A Unicode number need not be a hexadecimal digit. Always consume it.
                var j = i + 1
                while j < chars.count, chars[j].isHexDigit || chars[j] == "." || chars[j] == "_"
                    || chars[j] == "x" { j += 1 }
                emit(.number, i..<j); i = j
            } else if c.isLetter || c == "_" {
                var j = i
                while j < chars.count, chars[j].isLetter || chars[j].isNumber || chars[j] == "_" { j += 1 }
                let word = String(chars[i..<j])
                if lang.keywords.contains(word) {
                    emit(.keyword, i..<j)
                } else if word.first?.isUppercase == true {
                    emit(.type, i..<j)
                } else {
                    plain += word
                }
                i = j
            } else {
                plain.append(c); i += 1
            }
        }
        if !plain.isEmpty { segments.append(Segment(text: plain, kind: .plain)) }
        return segments
    }
}
