import MiQatCore
import MiQatCrypto
import SwiftUI

struct ChatSidebar: View {
    @Environment(AppModel.self) private var model
    let invite: () -> Void
    let addContact: () -> Void
    let newGroup: () -> Void

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack {
                Text("Chats")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Menu {
                    Button("Invite someone…", systemImage: "qrcode", action: invite)
                    Button("Add contact from invite…", systemImage: "person.badge.plus", action: addContact)
                    Divider()
                    Button("New group…", systemImage: "person.3", action: newGroup)
                        .disabled(model.visibleContacts.isEmpty)
                } label: {
                    Label("New chat", systemImage: "square.and.pencil")
                        .labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .font(.title3)
                .frame(width: 30, height: 30)
                .help("New chat")
            }
            .padding(.leading, 18)
            .padding(.trailing, 12)
            .padding(.vertical, 10)

            SidebarSearch(text: $model.searchText)
                .padding(.horizontal, 14)
                .padding(.bottom, 12)

            if model.searchText.isEmpty {
                ChatList()
            } else {
                SearchResultsList()
            }

            Divider().padding(.horizontal, 14)
            AccountMenu(invite: invite)
                .padding(8)
        }
        .sidebarBackground()
    }
}

extension View {
    func sidebarBackground() -> some View {
        background(Color.primary.opacity(0.035))
            .background(.windowBackground)
    }
}

private struct SidebarSearch: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Button("Search messages", systemImage: "magnifyingglass") { focused = true }
                .keyboardShortcut("f")
                .help("Search messages (⌘F)")
            TextField("Search messages", text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                .onExitCommand {
                    text = ""
                    focused = false
                }
            if !text.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") {
                    text = ""
                    focused = true
                }
            } else if !focused {
                Text("⌘F").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .font(.callout)
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.primary.opacity(focused ? 0.28 : 0.06))
                .allowsHitTesting(false)
        }
        .contentShape(.rect)
        .onTapGesture { focused = true }
    }
}

/// Shared selection and hover treatment for chat and settings navigation.
struct SidebarItemStyle: ButtonStyle {
    var selected = false
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .contentShape(.rect)
            .background(Color.primary.opacity(configuration.isPressed ? 0.14 : selected ? 0.10 : hovered ? 0.05 : 0),
                        in: .rect(cornerRadius: 11))
            .onHover { hovered = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ChatList: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        let contacts = model.visibleContacts
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if !model.groups.isEmpty {
                        Text("Groups").sectionHeading()
                        ForEach(model.groups) { group in
                            row(.group(group.id), name: group.name, subtitle: "\(group.members.count) members",
                                unread: model.groupUnread[group.id] ?? 0)
                        }
                        if !contacts.isEmpty {
                            Text("Direct messages").sectionHeading().padding(.top, 10)
                        }
                    }
                    ForEach(contacts) { contact in
                        let online = model.online.contains(contact.id)
                        row(.contact(contact.id), name: contact.displayName, subtitle: online ? "Online" : "Offline",
                            online: online, verified: contact.isVerified, unread: model.unread[contact.id] ?? 0)
                            .help(online ? "Connected directly" : "Messages will be sent when you both are online")
                    }
                }
                .padding(.horizontal, 10)
            }
            .focusable()
            .focused($focused)
            .onMoveCommand { direction in
                guard direction == .up || direction == .down else { return }
                let chats = model.groups.map { ChatID.group($0.id) } + contacts.map { ChatID.contact($0.id) }
                if let selection = model.selection, let index = chats.firstIndex(of: selection) {
                    let next = index + (direction == .up ? -1 : 1)
                    if chats.indices.contains(next) { model.selection = chats[next] }
                } else {
                    model.selection = direction == .up ? chats.last : chats.first
                }
            }
            .onChange(of: model.selection, initial: true) {
                if let selection = model.selection { scroll.scrollTo(selection) }
            }
            .overlay {
                if contacts.isEmpty && model.groups.isEmpty {
                    ContentUnavailableView {
                        Label("No chats yet", systemImage: "bubble.left.and.bubble.right")
                    } description: {
                        Text("Invite someone to start.")
                    }
                }
            }
        }
    }

    private func row(_ id: ChatID, name: String, subtitle: String, online: Bool = false,
                     verified: Bool = false, unread: Int) -> some View {
        Button {
            model.selection = id
            focused = true
        } label: {
            HStack(spacing: 10) {
                switch id {
                case .contact(let key):
                    Avatar(name: name, seed: key.rawValue)
                case .group(let uuid):
                    Avatar(name: name, seed: withUnsafeBytes(of: uuid.uuid) { Data($0) }, isGroup: true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(name).fontWeight(unread > 0 ? .bold : .medium).lineLimit(1)
                        if verified {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.caption)
                                .foregroundStyle(.tint)
                                .accessibilityLabel("Verified")
                                .help("Verified")
                        }
                    }
                    HStack(spacing: 5) {
                        if online {
                            Circle().fill(.green).frame(width: 7, height: 7)
                        }
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if unread > 0 {
                    Text(unread > 99 ? "99+" : "\(unread)")
                        .font(.caption2.bold().monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(.tint, in: .capsule)
                        .accessibilityLabel("\(unread) unread")
                }
            }
        }
        .buttonStyle(SidebarItemStyle(selected: model.selection == id))
        .id(id)
    }
}

private extension Text {
    func sectionHeading() -> some View {
        font(.callout.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct SearchResultsList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 3) {
                ForEach(model.searchResults) { message in
                    Button {
                        model.searchText = ""
                        model.selection = message.group.map(ChatID.group) ?? .contact(message.contact)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(message.group.flatMap { id in model.groups.first { $0.id == id }?.name }
                                     ?? model.contactName(message.contact))
                                    .fontWeight(.medium).lineLimit(1)
                                Spacer(minLength: 0)
                                Text(message.sentAt, format: .dateTime.day().month().hour().minute())
                                    .font(.caption).foregroundStyle(.secondary).fixedSize()
                            }
                            Text(message.text).font(.callout).lineLimit(2).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(SidebarItemStyle())
                }
            }
            .padding(.horizontal, 10)
        }
        .overlay {
            if model.searchResults.isEmpty {
                ContentUnavailableView.search(text: model.searchText)
            }
        }
    }
}

private struct AccountMenu: View {
    @Environment(AppModel.self) private var model
    let invite: () -> Void

    var body: some View {
        Menu {
            SettingsLink {
                Label("Settings…", systemImage: "slider.horizontal.3")
            }
            Button("Invite someone…", systemImage: "qrcode", action: invite)
        } label: {
            HStack(spacing: 10) {
                if let account = model.account {
                    Avatar(name: account.displayName, seed: account.identity.publicKey.rawValue, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.displayName).fontWeight(.medium).lineLimit(1)
                        Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .menuOrder(.fixed)
        .buttonStyle(SidebarItemStyle())
        .help("Account menu")
    }

    private var status: String {
        let online = model.visibleContacts.filter { model.online.contains($0.id) }.count
        return online == 0 ? "No one online" : "\(online) online"
    }
}

/// A stable color for each identity. Groups use rounded squares.
struct Avatar: View {
    @Environment(\.colorScheme) private var colorScheme
    let name: String
    let seed: Data
    var size: CGFloat = 36
    var isGroup = false

    private var initials: String {
        let words = name.split(whereSeparator: { $0.isWhitespace }).prefix(2)
        let letters = words.compactMap(\.first).map { String($0) }.joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }

    var body: some View {
        let hue = Double(seed.prefix(8).reduce(0) { ($0 &* 31 &+ Int($1)) & 0xffff } % 360) / 360
        let dark = colorScheme == .dark
        Text(initials)
            .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
            .foregroundStyle(Color(hue: hue, saturation: dark ? 0.32 : 0.70, brightness: dark ? 1 : 0.40))
            .frame(width: size, height: size)
            .background(Color(hue: hue, saturation: 0.55, brightness: 0.84).opacity(dark ? 0.24 : 0.18),
                        in: .rect(cornerRadius: isGroup ? size * 0.3 : size / 2))
            .accessibilityHidden(true)
    }
}
