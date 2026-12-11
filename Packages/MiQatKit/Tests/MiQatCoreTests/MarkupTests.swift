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
}

@Suite struct HighlighterTests {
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
