import MiQatNet
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Page = .messages

    private enum Page: String, CaseIterable {
        case messages = "Messages"
        case connectivity = "Connectivity"
        case identity = "Identity"

        var icon: String {
            switch self {
            case .messages: "bubble.left.and.bubble.right"
            case .connectivity: "network"
            case .identity: "person.crop.circle"
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 3) {
                ForEach(Page.allCases, id: \.self) { page in
                    Button {
                        selection = page
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: page.icon).frame(width: 18)
                            Text(page.rawValue).fontWeight(selection == page ? .medium : .regular)
                        }
                    }
                    .buttonStyle(SidebarItemStyle(selected: selection == page))
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 22)
            .frame(width: 184)
            .sidebarBackground()

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(selection.rawValue)
                        .font(.title.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    switch selection {
                    case .messages: messageSettings
                    case .connectivity: connectivitySettings
                    case .identity: IdentitySettings()
                    }
                }
                .frame(maxWidth: 600, alignment: .leading)
                .padding(28)
            }
            .id(selection)
        }
        .frame(minWidth: 700, idealWidth: 760, minHeight: 420, idealHeight: 480)
    }

    @ViewBuilder private var messageSettings: some View {
        SettingsGroup {
            SettingsToggle("Show notifications", detail: "Get notified when a new message arrives.",
                           isOn: model.notificationsOn, update: model.setNotifications)
            Divider()
            SettingsToggle("Download attachments automatically",
                           detail: "When off, click a file to download it.",
                           isOn: model.downloadsAutomatically, update: model.setDownloadsAutomatically)
        }
        SettingsGroup("Privacy") {
            SettingsToggle("Send read receipts", detail: "Let contacts see when you’ve read their messages.",
                           isOn: model.readReceipts, update: model.setReadReceipts)
            Divider()
            SettingsToggle("Send link previews",
                           detail: "Your Mac fetches the page title when you send a link, so recipients don’t have to load the page.",
                           isOn: model.linkPreviews, update: model.setLinkPreviews)
        }
    }

    @ViewBuilder private var connectivitySettings: some View {
        SettingsGroup {
            ReachabilityRow(reachability: model.reachability, port: model.listeningPort)
                .padding(.vertical, 16)
        }
        SettingsGroup("Offline delivery") {
            SettingsToggle("Hold messages for my contacts",
                           detail: "While your Mac is on, it can hold up to 50 MB of sealed messages for offline contacts for up to 7 days. You can’t read them.",
                           isOn: model.actsAsPostino, update: model.setActsAsPostino)
        }
    }
}

private struct SettingsGroup<Content: View>: View {
    let title: String?
    let content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .background(Color.primary.opacity(0.025), in: .rect(cornerRadius: 14))
                .overlay {
                    RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.11))
                        .allowsHitTesting(false)
                }
        }
    }
}

private struct SettingsToggle: View {
    let title: String
    let detail: String
    @State private var isOn: Bool
    let update: (Bool) -> Void

    init(_ title: String, detail: String, isOn: Bool, update: @escaping (Bool) -> Void) {
        self.title = title
        self.detail = detail
        _isOn = State(initialValue: isOn)
        self.update = update
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 16)
        }
        .toggleStyle(.switch)
        .onChange(of: isOn) { update(isOn) }
        .padding(.vertical, 15)
    }
}

private struct IdentitySettings: View {
    @Environment(AppModel.self) private var model
    @State private var showKey = false

    var body: some View {
        if let account = model.account {
            SettingsGroup {
                HStack(spacing: 12) {
                    Avatar(name: account.displayName, seed: account.identity.publicKey.rawValue, size: 40)
                    Text(account.displayName).font(.headline).textSelection(.enabled)
                }
                .padding(.vertical, 16)
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Fingerprint").fontWeight(.medium)
                    Text(account.identity.fingerprint)
                        .font(.body.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .padding(.vertical, 16)
            }
            SettingsGroup("Recovery key") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Keep your key private. Anyone with it can read and send messages as you.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button(showKey ? "Hide recovery key" : "Show recovery key",
                           systemImage: showKey ? "eye.slash" : "eye") { showKey.toggle() }
                    if showKey {
                        let key = model.recoveryKey()
                        RecoveryKeyBox(key: key)
                        RecoveryKeyActions(key: key)
                    }
                }
                .padding(.vertical, 16)
            }
            .onDisappear { showKey = false }
        } else {
            Text("Create or restore an identity to see your fingerprint and recovery key.")
                .foregroundStyle(.secondary)
        }
    }
}

/// How contacts on other networks can reach this Mac, in plain words.
struct ReachabilityRow: View {
    let reachability: Reachability?
    let port: UInt16?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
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
                        .font(.callout).foregroundStyle(.secondary)
                } else if reachability.hasGlobalIPv6 {
                    Label("Reachable over IPv6", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("Your router didn’t open an IPv4 port. Contacts without IPv6 can reach you only on the same network.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Label("Reachable on this network only", systemImage: "wifi")
                    Text("Turn on UPnP or NAT-PMP on your router so contacts elsewhere can reach you.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking your router…").foregroundStyle(.secondary)
                }
            }
            if let port {
                Divider()
                LabeledContent("Listening port", value: String(port))
            }
        }
    }
}
