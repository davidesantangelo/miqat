import Foundation
import Testing
@testable import MiQatCore

@Suite struct LinkPreviewTests {
    let url = URL(string: "https://example.com/post")!

    @Test func findsTheFirstWebLink() {
        #expect(LinkPreview.firstURL(in: "see https://example.com/a and http://b.org") == URL(string: "https://example.com/a"))
        #expect(LinkPreview.firstURL(in: "no links here") == nil)
    }

    @Test func prefersOpenGraphTags() {
        let html = """
        <html><head><title>Fallback</title>
        <meta content="A &amp; B" property="og:title">
        <meta property='og:description' content='Short summary'>
        </head></html>
        """
        let preview = LinkPreview.parse(html: html, url: url)
        #expect(preview?.title == "A & B")
        #expect(preview?.summary == "Short summary")
    }

    @Test func fallsBackToTitleAndDescription() {
        let html = "<head><TITLE> Plain page </TITLE><meta name=\"description\" content=\"About it\"></head>"
        let preview = LinkPreview.parse(html: html, url: url)
        #expect(preview?.title == "Plain page")
        #expect(preview?.summary == "About it")
        #expect(LinkPreview.parse(html: "<p>nothing</p>", url: url) == nil)
    }

    @Test func attachmentProgress() {
        var attachment = Attachment(name: "a.txt", size: 200, sha256: Data(), type: "public.text", received: 50)
        #expect(attachment.progress == 0.25)
        #expect(!attachment.isComplete)
        attachment.received = 200
        #expect(attachment.isComplete)
        #expect(attachment.announced.received == 0)
    }
}
