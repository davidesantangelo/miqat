import Foundation
import MiQatCore

/// Parsed Markdown and highlighted code, kept so scrolling never parses the same message twice.
/// NSCache drops entries on its own under memory pressure, so the cache never grows the app's footprint for long.
@MainActor
enum RenderCache {
    private final class Box<Value>: NSObject {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private static let blockCache: NSCache<NSString, Box<[MessageMarkup.Block]>> = {
        let cache = NSCache<NSString, Box<[MessageMarkup.Block]>>()
        cache.countLimit = 400
        return cache
    }()

    private static let markdownCache: NSCache<NSString, Box<AttributedString>> = {
        let cache = NSCache<NSString, Box<AttributedString>>()
        cache.countLimit = 400
        return cache
    }()

    private static let codeCache: NSCache<NSString, Box<[CodeHighlighter.Segment]>> = {
        let cache = NSCache<NSString, Box<[CodeHighlighter.Segment]>>()
        cache.countLimit = 100
        return cache
    }()

    static func blocks(_ text: String) -> [MessageMarkup.Block] {
        let key = text as NSString
        if let hit = blockCache.object(forKey: key) { return hit.value }
        let value = MessageMarkup.blocks(text)
        blockCache.setObject(Box(value), forKey: key)
        return value
    }

    static func markdown(_ text: String) -> AttributedString {
        let key = text as NSString
        if let hit = markdownCache.object(forKey: key) { return hit.value }
        var value = (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
        // Links from other people stay clickable only if they are web or mail links that go where they say.
        let unsafe = value.runs.compactMap { run -> Range<AttributedString.Index>? in
            guard let url = run.link else { return nil }
            return MessageMarkup.isSafeLink(url, shownAs: String(value[run.range].characters)) ? nil : run.range
        }
        for range in unsafe { value[range].link = nil }
        markdownCache.setObject(Box(value), forKey: key)
        return value
    }

    static func highlight(_ code: String, language: String?) -> [CodeHighlighter.Segment] {
        let key = "\(language ?? "")\u{0}\(code)" as NSString
        if let hit = codeCache.object(forKey: key) { return hit.value }
        let value = CodeHighlighter.highlight(code, language: language)
        codeCache.setObject(Box(value), forKey: key)
        return value
    }
}
