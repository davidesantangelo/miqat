import MiQatCore
import SwiftUI

enum ChatSheet: Hashable, Identifiable {
    case invite, addContact, newGroup, search, identity
    case verify(IdentityKey)
    case groupInfo(UUID)

    var id: Self { self }

    @MainActor @ViewBuilder var content: some View {
        switch self {
        case .invite: InviteSheet()
        case .addContact: AddContactSheet()
        case .newGroup: NewGroupSheet()
        case .search: ChatSearch()
        case .identity: IdentitySheet()
        case .verify(let id): VerifyContactView(contactID: id)
        case .groupInfo(let id): GroupInfoSheet(groupID: id)
        }
    }
}

struct ChatToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Binding var sheet: ChatSheet?
    let compact: Bool

    var body: some ToolbarContent {
        if #available(macOS 26, *) {
            items.sharedBackgroundVisibility(.hidden)
        } else {
            items
        }
    }

    @ToolbarContentBuilder private var items: some ToolbarContent {
        let others = model.visibleContacts.filter { model.selection != .contact($0.id) }
        let limit = compact ? 2 : 5
        ToolbarItem(placement: .primaryAction) {
            ChatMenu(sheet: $sheet, compact: compact)
        }
        // A ForEach of toolbar items needs macOS 26, so the shortcuts share one group.
        ToolbarItemGroup(placement: .primaryAction) {
            ForEach(others.prefix(limit)) { contact in
                shortcut(for: contact).buttonStyle(.plain)
            }
        }
        if others.count > limit {
            ToolbarItem(placement: .primaryAction) {
                action("Show all chats", icon: "ellipsis", sheet: .search).buttonStyle(.plain)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            action("Invite someone", icon: "plus", sheet: .invite).buttonStyle(.plain)
        }
    }

    private func shortcut(for contact: Contact) -> some View {
        let words = contact.displayName.split(whereSeparator: \.isWhitespace)
        let initials = [words.first?.first, words.count > 1 ? words.last?.first : nil].compactMap { $0 }
        let hue = Double(contact.id.rawValue.first ?? 0) / 256
        let dark = colorScheme == .dark
        let unread = model.unread[contact.id] ?? 0
        let label = unread > 0 ? "\(contact.displayName) (\(unread) unread)" : contact.displayName
        return Button {
            model.selection = .contact(contact.id)
        } label: {
            Text(initials.isEmpty ? "?" : String(initials).uppercased())
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(Color(hue: hue, saturation: dark ? 0.28 : 0.66, brightness: dark ? 1 : 0.38))
                .frame(width: 28, height: 28)
                .background(Color(hue: hue, saturation: 0.56, brightness: 0.85).opacity(dark ? 0.28 : 0.18), in: .circle)
                .overlay(alignment: .topTrailing) {
                    if unread > 0 {
                        Circle().fill(.tint).frame(width: 7, height: 7)
                    }
                }
                .contentShape(.circle)
        }
        .accessibilityLabel(label)
        .help(label)
    }

    private func action(_ title: String, icon: String, sheet target: ChatSheet) -> some View {
        Button { sheet = target } label: {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 28, height: 28)
                .background(.primary.opacity(0.09), in: .circle)
                .contentShape(.circle)
        }
        .accessibilityLabel(title)
        .help(title)
    }
}

private struct ChatMenu: View {
    @Environment(AppModel.self) private var model
    @Binding var sheet: ChatSheet?
    let compact: Bool

    var body: some View {
        let name = model.account?.displayName ?? "MiQat"
        let unread = model.unread.values.reduce(0, +) + model.groupUnread.values.reduce(0, +)
        Menu {
            Button("Find a chat or message…", systemImage: "magnifyingglass") { sheet = .search }
                .keyboardShortcut("f")
            Menu("New chat", systemImage: "square.and.pencil") {
                Button("Invite someone…", systemImage: "qrcode") { sheet = .invite }
                Button("Add contact from invite…", systemImage: "person.badge.plus") { sheet = .addContact }
                Button("New group…", systemImage: "person.3") { sheet = .newGroup }
                    .disabled(model.visibleContacts.isEmpty)
            }

            if model.visibleContacts.count + model.groups.count > 5 {
                Menu("Chats", systemImage: "bubble.left.and.bubble.right") { conversations }
            } else if !model.visibleContacts.isEmpty || !model.groups.isEmpty {
                Divider()
                conversations
            }

            Divider()
            if let contact = model.selectedContact {
                Button("Verify contact…", systemImage: contact.isVerified ? "checkmark.seal.fill" : "checkmark.seal") {
                    sheet = .verify(contact.id)
                }
            } else if let group = model.selectedGroup {
                Button("Group info…", systemImage: "info.circle") { sheet = .groupInfo(group.id) }
            }
            Button("My identity…", systemImage: "person.crop.circle") { sheet = .identity }
            SettingsLink { Label("Settings…", systemImage: "slider.horizontal.3") }
        } label: {
            HStack(spacing: 6) {
                if compact {
                    Image(systemName: "person.crop.circle")
                        .font(.system(size: 18))
                        .accessibilityLabel(name)
                } else {
                    Text(name)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .frame(maxWidth: 120)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if unread > 0 {
                    Text(unread > 99 ? "99+" : "\(unread)")
                        .font(.caption2.bold().monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(.tint, in: .capsule)
                        .accessibilityLabel("\(unread) unread")
                }
                Image(systemName: "chevron.down").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, compact ? 2 : 6)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .menuOrder(.fixed)
        .menuIndicator(.hidden)
        .help("Chats and account · \(name)")
    }

    @ViewBuilder private var conversations: some View {
        ForEach(model.visibleContacts) { contact in
            chat(.contact(contact.id), name: contact.displayName, unread: model.unread[contact.id],
                 icon: model.online.contains(contact.id) ? "circle.fill" : "circle")
        }
        ForEach(model.groups) { group in
            chat(.group(group.id), name: group.name, unread: model.groupUnread[group.id], icon: "person.2")
        }
    }

    private func chat(_ id: ChatID, name: String, unread: Int?, icon: String) -> some View {
        let count = unread ?? 0
        let title = count > 0 ? "\(name) (\(count))" : name
        return Button(title, systemImage: model.selection == id ? "checkmark" : icon) {
            model.selection = id
        }
    }
}

private struct ChatSearch: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var model = model
        let contacts = model.visibleContacts.filter { matches($0.displayName) }
        let groups = model.groups.filter { matches($0.name) }
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a chat or message", text: $model.searchText)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit {
                        if let contact = contacts.first {
                            open(.contact(contact.id))
                        } else if let group = groups.first {
                            open(.group(group.id))
                        } else if let message = model.searchResults.first {
                            open(message.group.map(ChatID.group) ?? .contact(message.contact))
                        }
                    }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(16)
            Divider()
            List {
                ForEach(contacts) { contact in
                    result(.contact(contact.id), title: contact.displayName)
                }
                ForEach(groups) { group in
                    result(.group(group.id), title: group.name)
                }
                if !model.searchText.isEmpty {
                    ForEach(model.searchResults) { message in
                        let title = message.group.flatMap { id in model.groups.first { $0.id == id }?.name }
                            ?? model.contactName(message.contact)
                        result(message.group.map(ChatID.group) ?? .contact(message.contact), title: title, message: message)
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if model.searchResults.isEmpty && contacts.isEmpty && groups.isEmpty {
                    Text("No matches").foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 400, height: 320)
        .onAppear { focused = true }
        .onDisappear { model.searchText = "" }
    }

    private func matches(_ title: String) -> Bool {
        model.searchText.isEmpty || title.localizedCaseInsensitiveContains(model.searchText)
    }

    private func open(_ chat: ChatID) {
        model.selection = chat
        dismiss()
    }

    private func result(_ chat: ChatID, title: String, message: Message? = nil) -> some View {
        Button { open(chat) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    if message == nil {
                        switch chat {
                        case .contact(let id):
                            Circle().fill(model.online.contains(id) ? Color.green : .secondary.opacity(0.4))
                                .frame(width: 7, height: 7).frame(width: 18)
                        case .group:
                            Image(systemName: "person.2").font(.caption).frame(width: 18)
                        }
                    }
                    Text(title).fontWeight(.medium).lineLimit(1)
                    Spacer()
                    if let message {
                        Text(message.sentAt, format: .dateTime.day().month().hour().minute())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let message {
                    Text(message.text).lineLimit(2).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 5)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
