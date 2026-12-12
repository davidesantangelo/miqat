import MiQatCore
import MiQatCrypto
import SwiftUI

/// A round monogram in a color derived from the identity, so people are easy to tell apart at a glance.
/// Groups get a rounded square.
struct Avatar: View {
    let name: String
    let seed: Data
    var size: CGFloat = 28
    var isGroup = false

    private var initials: String {
        let words = name.split(whereSeparator: { $0.isWhitespace }).prefix(2)
        let letters = words.compactMap(\.first).map { String($0) }.joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }

    private var hue: Double {
        Double(seed.prefix(8).reduce(0) { ($0 &* 31 &+ Int($1)) & 0xffff } % 360) / 360
    }

    var body: some View {
        RoundedRectangle(cornerRadius: isGroup ? size * 0.3 : size / 2, style: .continuous)
            .fill(LinearGradient(colors: [Color(hue: hue, saturation: 0.45, brightness: 0.88),
                                          Color(hue: hue, saturation: 0.6, brightness: 0.68)],
                                 startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay {
                Text(initials)
                    .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

/// The full-width "New chat" button at the top of the sidebar.
struct NewChatButton: View {
    @Environment(AppModel.self) private var model
    let invite: () -> Void
    let addContact: () -> Void
    let newGroup: () -> Void

    var body: some View {
        Menu {
            Button("Invite someone…", systemImage: "qrcode", action: invite)
            Button("Add contact from invite…", systemImage: "person.badge.plus", action: addContact)
            Divider()
            Button("New group…", systemImage: "person.3", action: newGroup)
                .disabled(model.visibleContacts.isEmpty)
        } label: {
            Label("New chat", systemImage: "square.and.pencil")
                .font(.callout.weight(.medium))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }
}

/// Me, at the bottom of the sidebar: name, whether I'm reachable, and Settings.
struct SidebarFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            if let account = model.account {
                Avatar(name: account.displayName, seed: account.identity.publicKey.rawValue, size: 26)
                VStack(alignment: .leading, spacing: 0) {
                    Text(account.displayName).font(.callout.weight(.medium)).lineLimit(1)
                    Text(status).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            SettingsLink {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("Settings")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var status: String {
        let online = model.visibleContacts.filter { model.online.contains($0.id) }.count
        return online == 0 ? "No one online" : "\(online) online"
    }
}

struct SidebarSectionHeader: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .font(.caption2.weight(.semibold))
            .tracking(0.6)
            .foregroundStyle(.tertiary)
    }
}

struct UnreadBadge: View {
    let count: Int

    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(.caption2.weight(.bold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(.tint, in: .capsule)
    }
}
