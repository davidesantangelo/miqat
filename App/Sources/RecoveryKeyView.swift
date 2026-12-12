import AppKit
import MiQatCrypto
import SwiftUI
import UniformTypeIdentifiers

/// The recovery key as one line, kept out of screenshots and screen sharing.
struct RecoveryKeyBox: View {
    let key: String

    var body: some View {
        Text(key)
            .font(.system(.title3, design: .monospaced))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .padding(.horizontal, 12)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
            .background(HiddenFromCapture())
            .accessibilityLabel("Recovery key")
    }
}

/// Copy and Save to File for the recovery key, with a short note on what happened.
struct RecoveryKeyActions: View {
    let key: String
    @State private var status: String?

    var body: some View {
        HStack(spacing: 12) {
            Button("Copy", systemImage: "doc.on.doc") {
                SensitivePasteboard.copy(key)
                status = "Copied. The clipboard clears in a minute."
            }
            Button("Save to File…", systemImage: "square.and.arrow.down") {
                do {
                    if let name = try RecoveryKeyFile.save(key) { status = "Saved to “\(name)”." }
                } catch {
                    status = "The file could not be saved (\(error.localizedDescription))."
                }
            }
            if let status {
                Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

@MainActor
enum RecoveryKeyFile {
    /// Asks where to save the key, writes it readable by this user only and returns the file name.
    static func save(_ key: String) throws -> String? {
        let panel = NSSavePanel()
        panel.title = "Save Recovery Key"
        panel.message = "Anyone who has this file can use your identity. Keep it somewhere private."
        panel.nameFieldStringValue = "MiQat Recovery Key.txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let text = """
            MiQat recovery key

            \(key)

            This key is your MiQat identity. To use MiQat on another Mac, choose
            "I already have a recovery key" and paste it, or open this file.
            Anyone who has it can read and send messages as you: keep it private.

            """
        try Data(text.utf8).write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path(percentEncoded: false))
        return url.lastPathComponent
    }

    /// Asks for a saved key file and returns the key in it.
    static func open() throws -> String? {
        let panel = NSOpenPanel()
        panel.title = "Open Recovery Key"
        panel.allowedContentTypes = [.plainText]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let size = (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= 64 * 1024 else { throw RecoveryKeyError.wrongLength(size) }
        let text = try String(contentsOf: url, encoding: .utf8)
        return RecoveryKey.string(for: try RecoveryKey.parse(text))
    }
}

struct IdentitySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var showKey = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let account = model.account {
                Text(account.displayName).font(.title2.weight(.semibold)).lineLimit(2)
                VStack(alignment: .leading, spacing: 6) {
                    Text("My fingerprint").font(.callout).foregroundStyle(.secondary)
                    Text(account.identity.fingerprint).font(.body.monospaced()).textSelection(.enabled)
                }
                Divider()
                if showKey {
                    let key = model.recoveryKey()
                    Text("Keep this key private. Anyone with it can read and send messages as you.")
                        .font(.callout).foregroundStyle(.secondary)
                    RecoveryKeyBox(key: key)
                    RecoveryKeyActions(key: key)
                }
            }
            HStack {
                Button(showKey ? "Hide recovery key" : "Show recovery key") { showKey.toggle() }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 500)
    }
}
