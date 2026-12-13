import Testing
@testable import MiQatCore

@Suite struct MarkupTests {
    @Test func splitsTextAndCode() {
        let message = "Try this:\n```swift\nlet x = 1\n```\nThanks!"
        #expect(MessageMarkup.blocks(message) == [
            .text("Try this:"),
            .code(language: "swift", code: "let x = 1"),
            .text("Thanks!"),
        ])
    }

    @Test func unclosedFenceIsStillCode() {
        #expect(MessageMarkup.blocks("```\nprint(1)") == [.code(language: nil, code: "print(1)")])
    }

    @Test func plainMessageIsOneTextBlock() {
        #expect(MessageMarkup.blocks("**hello**") == [.text("**hello**")])
    }

    @Test func thirdBacktickStartsAnEmptyCodeBlock() throws {
        #expect(MessageMarkup.fences(in: "``").isEmpty)
        let draft = "```"
        let block = try #require(MessageMarkup.fences(in: draft).first)
        #expect(!block.isClosed)
        #expect(block.body.isEmpty)
        #expect(draft[block.range] == "```")
    }

    @Test func codePastedDirectlyAfterFenceKeepsFirstLine() {
        let draft = "Example\n```let x = 42\nprint(x)"
        let sent = MessageMarkup.preparedForSending(draft)
        #expect(sent == "Example\n```\nlet x = 42\nprint(x)\n```")
        #expect(MessageMarkup.blocks(sent) == [.text("Example"), .code(language: nil, code: "let x = 42\nprint(x)")])
        #expect(MessageMarkup.preparedForSending("Hello") == "Hello")
    }

    @Test func closedBlocksAndSurroundingProseArePreserved() {
        let draft = "Caffè\n  ```Swift\nlet x = 2\n  ```\nAgain\n```py\nprint(42)\n```\nDone"
        let fences = MessageMarkup.fences(in: draft)
        #expect(fences.map(\.language) == ["swift", "py"])
        #expect(fences.allSatisfy { $0.isClosed })
        #expect(fences.map { String(draft[$0.body]) } == ["let x = 2", "print(42)"])
        #expect(MessageMarkup.preparedForSending(draft) == draft)
    }

    @Test func unclosedWindowsPasteAndUnicode() {
        let draft = "Δ\r\n```js\r\nconst x = '🪐'\r\n"
        let sent = MessageMarkup.preparedForSending(draft)
        #expect(MessageMarkup.blocks(sent) == [.text("Δ"), .code(language: "js", code: "const x = '🪐'")])
    }
}

@Suite struct HighlighterTests {
    @Test func unicodeNumbersAndWindowsLineComments() {
        let code = "// note\r\nlet x = ٢"
        let parts = CodeHighlighter.highlight(code, language: "swift")
        #expect(parts.map(\.text).joined() == code)
        #expect(parts.contains(.init(text: "٢", kind: .number)))
    }

    @Test func segmentsReassembleToInput() {
        let code = "let name = \"MiQat\" // app\nfunc go() -> Int { return 42 }"
        let segments = CodeHighlighter.highlight(code, language: "swift")
        #expect(segments.map(\.text).joined() == code)
    }

    @Test func recognizesKinds() {
        let segments = CodeHighlighter.highlight("let x: Int = 42 // answer", language: "swift")
        #expect(segments.contains(.init(text: "let", kind: .keyword)))
        #expect(segments.contains(.init(text: "Int", kind: .type)))
        #expect(segments.contains(.init(text: "42", kind: .number)))
        #expect(segments.contains(.init(text: "// answer", kind: .comment)))
    }

    @Test func pythonCommentsAndStrings() {
        let segments = CodeHighlighter.highlight("def f():\n    return 'hi'  # done", language: "python")
        #expect(segments.contains(.init(text: "def", kind: .keyword)))
        #expect(segments.contains(.init(text: "'hi'", kind: .string)))
        #expect(segments.contains(.init(text: "# done", kind: .comment)))
    }

    @Test func escapedQuoteStaysInString() {
        let segments = CodeHighlighter.highlight(#"x = "a\"b" + 1"#, language: "js")
        #expect(segments.contains(.init(text: #""a\"b""#, kind: .string)))
    }
}
