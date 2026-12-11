import Foundation
import Testing
@testable import MiQatCore

@Suite struct SafeLinkTests {
    func safe(_ url: String, _ text: String) -> Bool {
        MessageMarkup.isSafeLink(URL(string: url)!, shownAs: text)
    }

    @Test func onlyWebAndMailLinks() {
        #expect(safe("https://example.com/a", "docs"))
        #expect(safe("mailto:me@example.com", "write me"))
        #expect(!safe("file:///Applications/Calculator.app", "photo"))
        #expect(!safe("smb://10.0.0.5/share", "notes"))
        #expect(!safe("x-apple.systempreferences:com.apple.preference.security", "settings"))
    }

    @Test func linkTextMustNameTheSameSite() {
        #expect(safe("https://www.bank.com/login", "bank.com"))
        #expect(safe("https://login.bank.com", "https://bank.com"))
        #expect(!safe("https://evil.example/login", "https://bank.com/login"))
        #expect(!safe("https://bank.com.evil.example", "bank.com"))
    }

    @Test func previewsMustBeWebLinks() {
        #expect(LinkPreview(url: URL(string: "https://a.com")!, title: "A", summary: nil).isSafe)
        #expect(!LinkPreview(url: URL(string: "file:///etc/hosts")!, title: "A", summary: nil).isSafe)
    }
}
