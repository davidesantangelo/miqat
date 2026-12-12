import MiQatCore
import MiQatCrypto
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var showingInvite = false
    @State private var showingAddContact = false
    @State private var showingNewGroup = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            VStack(spacing: 0) {
                NewChatButton(invite: { showingInvite = true }, addContact: { showingAddContact = true },
                              newGroup: { showingNewGroup = true })
                if model.searchText.isEmpty {
                    List(selection: $model.selection) {
                        if !model.groups.isEmpty {
                            Section {
                                ForEach(model.groups) { group in
                                    GroupRow(group: group, unread: model.groupUnread[group.id] ?? 0)
                                        .tag(ChatID.group(group.id))
                                }
                            } header: {
                                SidebarSectionHeader(title: "Groups")
                            }
                        }
                        Section {
                            ForEach(model.visibleContacts) { contact in
                                ContactRow(contact: contact, online: model.online.contains(contact.id),
                                           unread: model.unread[contact.id] ?? 0)
                                    .tag(ChatID.contact(contact.id))
                            }
                        } header: {
                            SidebarSectionHeader(title: "Chats")
                        }
                    }
                    .listStyle(.sidebar)
                    .overlay {
                        if model.visibleContacts.isEmpty && model.groups.isEmpty {
                            ContentUnavailableView {
                                Label("No chats yet", systemImage: "bubble.left.and.bubble.right")
                            } description: {
                                Text("Invite someone to start.")
                            }
                        }
                    }
                } else {
                    SearchResultsList()
                }
                Divider()
                SidebarFooter()
            }
            .searchable(text: $model.searchText, placement: .sidebar, prompt: "Search")
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            if let contact = model.selectedContact {
                ChatView(chat: .contact(contact.id), title: contact.displayName,
                         subtitle: model.online.contains(contact.id) ? "Connected" : "Offline")
            } else if let group = model.selectedGroup {
                ChatView(chat: .group(group.id), title: group.name, subtitle: groupSubtitle(group))
            } else {
                ContentUnavailableView {
                    Label("No chat selected", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text("Pick a contact, or invite someone to start.")
                } actions: {
                    Button("Invite someone") { showingInvite = true }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .sheet(isPresented: $showingInvite) { InviteSheet() }
        .sheet(isPresented: $showingAddContact) { AddContactSheet() }
        .sheet(isPresented: $showingNewGroup) { NewGroupSheet() }
        .onChange(of: model.pendingInvite) { if model.pendingInvite != nil { showingAddContact = true } }
        .onChange(of: model.selection) { Task { await model.reload() } }
        .task { await model.reload() }
    }

    private func groupSubtitle(_ group: GroupState) -> String {
        guard let me = model.myID, group.isMember(me) else { return "You're no longer a member" }
        let online = group.memberIDs.filter { $0 != me && model.online.contains($0) }.count
        return "\(group.members.count) members, \(online) online"
    }
}

struct SearchResultsList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List(model.searchResults) { message in
            Button {
                model.searchText = ""
                model.selection = message.group.map(ChatID.group) ?? .contact(message.contact)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(message.group.flatMap { id in model.groups.first { $0.id == id }?.name }
                             ?? model.contactName(message.contact)).font(.headline)
                        Spacer()
                        Text(message.sentAt, format: .dateTime.day().month().hour().minute())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text(message.text).lineLimit(2).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
        }
        .overlay {
            if model.searchResults.isEmpty {
                ContentUnavailableView.search(text: model.searchText)
            }
        }
    }
}

struct ContactRow: View {
    let contact: Contact
    let online: Bool
    var unread: Int = 0

    var body: some View {
        HStack(spacing: 9) {
            Avatar(name: contact.displayName, seed: contact.id.rawValue, size: 26)
                .overlay(alignment: .bottomTrailing) {
                    if online {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 8, height: 8)
                            .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                            .offset(x: 1, y: 1)
                    }
                }
            Text(contact.displayName)
                .fontWeight(unread > 0 ? .semibold : .regular)
                .lineLimit(1)
            if contact.isVerified {
                Image(systemName: "checkmark.seal.fill")
                    .font(.caption2)
                    .foregroundStyle(.tint)
                    .help("Verified")
            }
            Spacer(minLength: 4)
            if unread > 0 { UnreadBadge(count: unread) }
        }
        .padding(.vertical, 1)
        .help(online ? "Connected directly" : "Offline: messages will be sent when you both are online")
    }
}

struct ChatView: View {
    @Environment(AppModel.self) private var model
    let chat: ChatID
    let title: String
    let subtitle: String
    @State private var showingInfo = false
    @State private var showingImporter = false
    @State private var draft = ""
    @FocusState private var composerFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if model.hasOlderMessages {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                            .onAppear { Task { await model.loadOlderMessages() } }
                    }
                    ForEach(model.messages) { message in
                        MessageBubble(
                            message: message,
                            quoted: message.replyTo.flatMap { model.message(id: $0) },
                            myID: model.myID,
                            contactName: author(of: message),
                            quotedAuthor: message.replyTo.flatMap { model.message(id: $0) }.map(author(of:)) ?? "",
                            showsSender: isGroup,
                            myName: model.account?.displayName,
                            fileURL: model.fileURL(for:)
                        )
                        .contextMenu { menu(for: message) }
                    }
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom)

            Divider()
            composerBanner
            composer
                .disabled(!canWrite)
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.item],
                      allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            let caption = draft
            draft = ""
            Task { await model.send(files: urls, text: caption) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard canWrite else { return false }
            Task { await model.send(files: urls.filter(\.isFileURL)) }
            return true
        }
        .alert("Couldn't send message", isPresented: Binding(get: { model.sendError != nil },
                                                             set: { if !$0 { model.sendError = nil } })) {
            Button("OK") { model.sendError = nil }
        } message: {
            Text(model.sendError ?? "")
        }
        .alert("File transfer failed", isPresented: Binding(get: { model.fileError != nil },
                                                          set: { if !$0 { model.fileError = nil } })) {
            Button("OK") { model.fileError = nil }
        } message: {
            Text(model.fileError ?? "")
        }
        .toolbar {
            switch chat {
            case .group(let id):
                Button("Group info", systemImage: "info.circle") { showingInfo = true }
                    .sheet(isPresented: $showingInfo) { GroupInfoSheet(groupID: id) }
            case .contact(let id):
                Button("Verify", systemImage: model.contacts.first { $0.id == id }?.isVerified == true
                       ? "checkmark.seal.fill" : "checkmark.seal") { showingInfo = true }
                    .popover(isPresented: $showingInfo) { VerifyContactView(contactID: id) }
            }
        }
        .onChange(of: chat) {
            model.replyingTo = nil
            model.editing = nil
            draft = ""
        }
    }

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// A rounded field that stands out from the chat, grows up to ten lines, with attach and send beside it.
    private var composer: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .bottom, spacing: 8) {
                Button("Attach file", systemImage: "plus") { showingImporter = true }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .background(Color.primary.opacity(0.07), in: .circle)
                    .disabled(model.editing != nil)
                    .help("Attach a file")
                TextField(model.editing == nil ? "Write a message…" : "Edit message", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .lineLimit(1...10)
                    .focused($composerFocused)
                    .onSubmit(send)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(minHeight: 32)
                    .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 16, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(composerFocused ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.15),
                                          lineWidth: composerFocused ? 1.5 : 1)
                    }
                    .shadow(color: .black.opacity(0.06), radius: 3, y: 1)
                Button("Send", systemImage: model.editing == nil ? "arrow.up" : "checkmark", action: send)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(canSend ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.secondary.opacity(0.35)),
                                in: .circle)
                    .disabled(!canSend)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Send (Return)")
            }
            if composerFocused {
                Text("Return to send · Option-Return for a new line")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 54)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(.bar)
        .animation(.snappy(duration: 0.15), value: composerFocused)
    }

    @ViewBuilder private var composerBanner: some View {
        if let replying = model.replyingTo {
            banner(icon: "arrowshape.turn.up.left", title: "Replying to \(replying.direction == .outgoing ? "yourself" : author(of: replying))",
                   text: replying.text) { model.replyingTo = nil }
        } else if let editing = model.editing {
            banner(icon: "pencil", title: "Editing", text: editing.text) {
                model.editing = nil
                draft = ""
            }
        }
    }

    private func banner(icon: String, title: String, text: String, cancel: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.bold())
                Text(text).font(.caption).lineLimit(1).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel", systemImage: "xmark.circle.fill", action: cancel)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    @ViewBuilder private func menu(for message: Message) -> some View {
        if !message.isDeleted {
            Button("Reply", systemImage: "arrowshape.turn.up.left") {
                model.editing = nil
                model.replyingTo = message
                composerFocused = true
            }
            Menu("React", systemImage: "face.smiling") {
                ForEach(["👍", "❤️", "😂", "😮", "😢", "🙏"], id: \.self) { emoji in
                    Button(emoji) { Task { await model.toggleReaction(emoji, on: message) } }
                }
            }
            Button("Copy", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(message.text, forType: .string)
            }
            if message.direction == .outgoing {
                Button("Edit", systemImage: "pencil") {
                    model.replyingTo = nil
                    model.editing = message
                    draft = message.text
                    composerFocused = true
                }
            }
            Divider()
            Button(message.direction == .outgoing ? "Delete for everyone" : "Delete for me",
                   systemImage: "trash", role: .destructive) {
                Task { await model.delete(message) }
            }
        }
    }

    private var isGroup: Bool {
        if case .group = chat { return true }
        return false
    }

    /// In a removed-from group the composer is disabled.
    private var canWrite: Bool {
        guard case .group = chat else { return true }
        guard let group = model.selectedGroup, let me = model.myID else { return false }
        return group.isMember(me)
    }

    private func author(of message: Message) -> String {
        if message.direction == .outgoing { return "You" }
        return model.contactName(message.contact)
    }

    private func send() {
        let text = draft
        draft = ""
        Task {
            // Not sent: the text comes back, unless something new was typed meanwhile.
            if !(await model.submit(text)), draft.isEmpty { draft = text }
        }
    }
}

struct MessageBubble: View {
    let message: Message
    var quoted: Message?
    var myID: IdentityKey?
    /// The author's name: the contact, or the group member who wrote it.
    var contactName: String = ""
    var quotedAuthor: String = ""
    /// Group chats show who wrote each incoming message.
    var showsSender = false
    var myName: String?
    var fileURL: ((Attachment) -> URL)?

    private var mentionsMe: Bool {
        guard let myName, message.direction == .incoming, !myName.isEmpty else { return false }
        return message.text.localizedCaseInsensitiveContains("@\(myName)")
    }

    var body: some View {
        let outgoing = message.direction == .outgoing
        HStack {
            if outgoing { Spacer(minLength: 60) }
            VStack(alignment: outgoing ? .trailing : .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 8) {
                    if showsSender && !outgoing {
                        Text(contactName).font(.caption.bold()).foregroundStyle(.tint)
                    }
                    if let quoted {
                        QuoteView(message: quoted, author: quotedAuthor,
                                  onTint: outgoing)
                    }
                    if message.isDeleted {
                        Text("Message deleted").italic().opacity(0.7)
                    } else {
                        if let attachment = message.attachment, let fileURL {
                            AttachmentView(attachment: attachment, url: fileURL(attachment), onTint: outgoing)
                        }
                        ForEach(Array(RenderCache.blocks(message.text).enumerated()), id: \.offset) { _, block in
                            switch block {
                            case .text(let text):
                                Text(Self.markdown(text))
                                    .textSelection(.enabled)
                            case .code(let language, let code):
                                CodeBlockView(language: language, code: code)
                            }
                        }
                        if let preview = message.linkPreview {
                            LinkPreviewCard(preview: preview, onTint: outgoing)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(outgoing ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary),
                            in: .rect(cornerRadius: 16))
                .overlay {
                    if mentionsMe {
                        RoundedRectangle(cornerRadius: 16).strokeBorder(.tint, lineWidth: 1.5)
                    }
                }
                .foregroundStyle(outgoing ? .white : .primary)

                if !message.reactions.isEmpty {
                    ReactionsRow(reactions: message.reactions, myID: myID)
                }

                HStack(spacing: 6) {
                    if message.editedAt != nil && !message.isDeleted {
                        Text("Edited")
                    }
                    Text(message.sentAt, format: .dateTime.hour().minute())
                    if outgoing && !message.isDeleted {
                        Image(systemName: statusIcon)
                            .help(statusHelp)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            if !outgoing { Spacer(minLength: 60) }
        }
    }

    private var statusIcon: String {
        switch message.status {
        case .pending: "clock"
        case .delivered: "checkmark"
        case .read: "checkmark.circle.fill"
        case .viaRelay: "arrow.triangle.branch"
        }
    }

    private var statusHelp: String {
        switch message.status {
        case .pending: "Waiting to be delivered"
        case .delivered: "Delivered"
        case .read: "Read"
        case .viaRelay: "Held by a mutual contact"
        }
    }

    static func markdown(_ text: String) -> AttributedString {
        RenderCache.markdown(text)
    }
}

struct QuoteView: View {
    let message: Message
    let author: String
    let onTint: Bool

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(onTint ? Color.white.opacity(0.7) : Color.accentColor)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text(author).font(.caption.bold())
                Text(message.isDeleted ? "Message deleted" : message.text)
                    .font(.caption)
                    .lineLimit(2)
                    .opacity(0.8)
            }
        }
        .padding(6)
        .background(.black.opacity(0.08), in: .rect(cornerRadius: 8))
    }
}

struct ReactionsRow: View {
    let reactions: [Reaction]
    let myID: IdentityKey?

    var body: some View {
        let grouped = Dictionary(grouping: reactions, by: \.emoji).sorted { $0.key < $1.key }
        HStack(spacing: 4) {
            ForEach(grouped, id: \.key) { entry in
                let mine = entry.value.contains { $0.sender == myID }
                HStack(spacing: 3) {
                    Text(entry.key)
                    if entry.value.count > 1 { Text("\(entry.value.count)").font(.caption2.bold()) }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(mine ? AnyShapeStyle(.tint.opacity(0.25)) : AnyShapeStyle(.quaternary), in: .capsule)
            }
        }
    }
}

struct CodeBlockView: View {
    let language: String?
    let code: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "code").font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                Button("Copy", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .font(.caption)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            ScrollView(.horizontal) {
                Text(highlighted)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
            }
        }
        .background(colorScheme == .dark ? Color.black.opacity(0.35) : Color.white.opacity(0.9),
                    in: .rect(cornerRadius: 10))
        .foregroundStyle(.primary)
        .environment(\.colorScheme, colorScheme)
    }

    private var highlighted: AttributedString {
        var result = AttributedString()
        for segment in RenderCache.highlight(code, language: language) {
            var part = AttributedString(segment.text)
            part.foregroundColor = color(for: segment.kind)
            result += part
        }
        return result
    }

    private func color(for kind: CodeHighlighter.Kind) -> Color {
        switch kind {
        case .plain: .primary
        case .keyword: .pink
        case .string: colorScheme == .dark ? .orange : .red
        case .comment: .secondary
        case .number: .purple
        case .type: .teal
        }
    }
}

/// The contact's safety number, to compare in person or over a call. Matching numbers mean
/// nobody swapped the invite on its way; then the contact can be marked as verified.
struct VerifyContactView: View {
    @Environment(AppModel.self) private var model
    let contactID: IdentityKey

    var body: some View {
        let contact = model.contacts.first { $0.id == contactID }
        VStack(alignment: .leading, spacing: 12) {
            Text("Safety number").font(.headline)
            Text("Compare it with the one \(contact?.displayName ?? "they") see under Settings › Fingerprint.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(Fingerprint.format(contactID))
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
            if contact?.isVerified == true {
                Label("Verified", systemImage: "checkmark.seal.fill").foregroundStyle(.tint)
            } else {
                Button("They match: mark as verified") {
                    Task { await model.markVerified(contactID) }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 320)
    }
}
