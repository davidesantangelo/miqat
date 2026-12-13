import AppKit
import MiQatCore
import SwiftUI

/// A plain-text composer. Only the local text storage gets syntax colors.
struct MessageEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let placeholder: String
    let send: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let view = scroll.documentView as! NSTextView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        view.drawsBackground = false
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.font = .systemFont(ofSize: 14)
        view.delegate = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let view = scroll.documentView as! NSTextView
        let coordinator = context.coordinator
        let themeChanged = coordinator.editor.colorScheme != colorScheme
        coordinator.editor = self
        view.setAccessibilityLabel(placeholder)
        if view.string != text {
            coordinator.undo.removeAllActions()
            view.string = text
            coordinator.highlight(view)
            view.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
            view.scrollRangeToVisible(view.selectedRange())
        } else if themeChanged {
            coordinator.highlight(view)
        }
        if focused, let window = view.window, window.firstResponder !== view {
            window.makeFirstResponder(view)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite,
              let view = scroll.documentView as? NSTextView, let layout = view.layoutManager,
              let container = view.textContainer else { return nil }
        container.containerSize = CGSize(width: max(1, width), height: CGFloat.greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let height = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
        return CGSize(width: width, height: min(170, max(18, ceil(height))))
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var editor: MessageEditor
        // Keep undo local to this conversation and discard it when the draft is sent.
        let undo = UndoManager()

        init(_ editor: MessageEditor) { self.editor = editor }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidBeginEditing(_ notification: Notification) { editor.focused = true }
        func textDidEndEditing(_ notification: Notification) { editor.focused = false }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            editor.text = view.string
            highlight(view)
        }

        // Typing a fence after a sentence or a line of code starts it on its own line.
        func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            guard replacementString == "`", range.length == 0, range.location >= 3,
                  !view.hasMarkedText(), !undo.isUndoing, !undo.isRedoing else { return true }
            let text = view.string as NSString
            let ticks = NSRange(location: range.location - 2, length: 2)
            guard text.substring(with: ticks) == "``" else { return true }
            let line = text.lineRange(for: ticks)
            let prefix = text.substring(with: NSRange(location: line.location, length: ticks.location - line.location))
            guard !prefix.trimmingCharacters(in: .whitespaces).isEmpty else { return true }
            view.insertText("\n```", replacementRange: ticks)
            return false
        }

        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)), !view.hasMarkedText() else { return false }
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            if !flags.contains(.command) {
                if !flags.isDisjoint(with: [.option, .shift]) { return false }
                let text = view.string
                let caret = view.selectedRange().location
                let inCode = MessageMarkup.fences(in: text).contains { fence in
                    let range = NSRange(fence.range, in: text)
                    return caret >= range.location && (!fence.isClosed || caret < NSMaxRange(range))
                }
                if inCode { return false }
            }
            editor.send()
            return true
        }

        func highlight(_ view: NSTextView) {
            guard !view.hasMarkedText(), let storage = view.textStorage else { return }
            let text = view.string
            let plain: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor
            ]
            storage.beginEditing()
            storage.setAttributes(plain, range: NSRange(location: 0, length: storage.length))
            for fence in MessageMarkup.fences(in: text) {
                storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
                                       .foregroundColor: NSColor.secondaryLabelColor],
                                      range: NSRange(fence.range, in: text))
                var offset = NSRange(fence.body, in: text).location
                for token in CodeHighlighter.highlight(String(text[fence.body]), language: fence.language) {
                    let length = token.text.utf16.count
                    let color = token.kind == .plain ? NSColor.labelColor : NSColor(token.kind.color(in: editor.colorScheme))
                    storage.addAttribute(.foregroundColor, value: color, range: NSRange(location: offset, length: length))
                    offset += length
                }
            }
            storage.endEditing()
            view.typingAttributes = plain
        }
    }
}
