import AppKit
import SwiftUI

/// Copies secrets so they don't linger: clipboard managers are told to skip them, Universal
/// Clipboard doesn't send them to other devices, and they are cleared after a minute.
@MainActor
enum SensitivePasteboard {
    static func copy(_ text: String, clearAfter seconds: Int = 60) {
        let pasteboard = NSPasteboard.general
        _ = pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.setString(text, forType: .string)
        // The nspasteboard.org markers that clipboard managers honour.
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let copied = pasteboard.changeCount
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if NSPasteboard.general.changeCount == copied { NSPasteboard.general.clearContents() }
        }
    }
}

/// Keeps the window that shows it out of screenshots and screen sharing while it is on screen.
struct HiddenFromCapture: NSViewRepresentable {
    final class Probe: NSView {
        private var previous: NSWindow.SharingType?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            previous = window.sharingType
            window.sharingType = .none
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil, let window, let previous { window.sharingType = previous }
            super.viewWillMove(toWindow: newWindow)
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ nsView: Probe, context: Context) {}
}
