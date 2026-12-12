import MiQatNet
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var readReceipts = true
    @State private var showKey = false
    @State private var notifications = true
    @State private var linkPreviews = false
    @State private var automaticFiles = false
    @State private var postino = false

    var body: some View {
        Form {
            Section("Privacy") {
                Toggle("Send read receipts", isOn: $readReceipts)
                    .onChange(of: readReceipts) { model.setReadReceipts(readReceipts) }
                Text("When off, your contacts don't see when you've read their messages.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Messages") {
                Toggle("Show notifications", isOn: $notifications)
                    .onChange(of: notifications) { model.setNotifications(notifications) }
                Toggle("Download attachments automatically", isOn: $automaticFiles)
                    .onChange(of: automaticFiles) { model.setDownloadsAutomatically(automaticFiles) }
                Text("Leave this off to download files only when you click them.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Send link previews", isOn: $linkPreviews)
                    .onChange(of: linkPreviews) { model.setLinkPreviews(linkPreviews) }
                Text("Your Mac fetches the page title when you send a link, so the people you write to never load it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Connectivity") {
                ReachabilityRow(reachability: model.reachability, port: model.listeningPort)
                Toggle("Hold messages for my contacts", isOn: $postino)
                    .onChange(of: postino) { model.setActsAsPostino(postino) }
                Text("While your Mac is on, it keeps sealed messages between your contacts who are offline (up to 50 MB, 7 days). You can't read them.")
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
                Button(showKey ? "Hide recovery key" : "Show recovery key") { showKey.toggle() }
                if showKey {
                    let key = model.recoveryKey()
                    RecoveryKeyBox(key: key)
                    RecoveryKeyActions(key: key)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .onAppear {
            readReceipts = model.readReceipts
            notifications = model.notificationsOn
            linkPreviews = model.linkPreviews
            automaticFiles = model.downloadsAutomatically
            postino = model.actsAsPostino
        }
    }
}

/// How contacts on other networks can reach this Mac, in plain words.
struct ReachabilityRow: View {
    let reachability: Reachability?
    let port: UInt16?

    var body: some View {
        if let port {
            LabeledContent("Listening port", value: String(port))
        }
        if let reachability {
            if let endpoint = reachability.publicEndpoint, let method = reachability.method {
                Label("Reachable from the internet", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                LabeledContent("Public address", value: "\(endpoint.host):\(endpoint.port)")
                LabeledContent("Opened with", value: method.rawValue)
            } else if reachability.behindCarrierNAT {
                Label("Your provider shares one public address among many customers (CGNAT)",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(reachability.hasGlobalIPv6
                     ? "Contacts with IPv6 can still reach you directly."
                     : "Contacts outside your network can reach you only if their own Mac is reachable.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if reachability.hasGlobalIPv6 {
                Label("Reachable over IPv6", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Your router didn't open an IPv4 port. Contacts without IPv6 can reach you only on the same network.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Label("Reachable on this network only", systemImage: "wifi")
                    .foregroundStyle(.secondary)
                Text("Turn on UPnP or NAT-PMP on your router so contacts elsewhere can reach you.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking your router…").foregroundStyle(.secondary)
            }
        }
    }
}
