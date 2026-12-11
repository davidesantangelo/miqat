import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var readReceipts = true
    @State private var showWords = false

    var body: some View {
        Form {
            Section("Privacy") {
                Toggle("Send read receipts", isOn: $readReceipts)
                    .onChange(of: readReceipts) { model.setReadReceipts(readReceipts) }
                Text("When off, your contacts don't see when you've read their messages.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Identity") {
                if let account = model.account {
                    LabeledContent("Name", value: account.displayName)
                    LabeledContent("Fingerprint") {
                        Text(account.identity.fingerprint)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
                Button(showWords ? "Hide recovery key" : "Show recovery key") { showWords.toggle() }
                if showWords {
                    RecoveryWordsGrid(words: model.recoveryWords())
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .onAppear { readReceipts = model.readReceipts }
    }
}
