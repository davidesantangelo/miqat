import MiQatCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var showingInvite = false
    @State private var showingAddContact = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Group {
                if model.searchText.isEmpty {
                    List(model.contacts, selection: $model.selection) { contact in
                        ContactRow(contact: contact, online: model.online.contains(contact.id),
                                   unread: model.unread[contact.id] ?? 0)
                            .tag(contact.id)
                    }
                } else {
                    SearchResultsList()
                }
            }
            .searchable(text: $model.searchText, placement: .sidebar, prompt: "Search messages")
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
            .toolbar {
                Menu("New", systemImage: "plus") {
                    Button("Invite someone…", systemImage: "qrcode") { showingInvite = true }
                    Button("Add contact from invite…", systemImage: "person.badge.plus") { showingAddContact = true }
                }
            }
        } detail: {
            if let contact = model.contacts.first(where: { $0.id == model.selection }) {
                ChatView(contact: contact)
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
        .onChange(of: model.pendingInvite) { if model.pendingInvite != nil { showingAddContact = true } }
        .onChange(of: model.selection) { Task { await model.reload() } }
        .task { await model.reload() }
    }
}

struct SearchResultsList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List(model.searchResults) { message in
            Button {
                model.searchText = ""
                model.selection = message.contact
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(model.contactName(message.contact)).font(.headline)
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
        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Circle()
                    .fill(online ? Color.green : Color.gray.opacity(0.6))
                    .frame(width: 9, height: 9)
                    .overlay(Circle().stroke(.background, lineWidth: 1.5))
            }
            Text(contact.displayName)
                .fontWeight(unread > 0 ? .semibold : .regular)
            Spacer()
            if unread > 0 {
                Text("\(unread)")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.tint, in: .capsule)
            }
        }
        .help(online ? "Connected directly" : "Offline: messages will be sent when you both are online")
    }
}

struct ChatView: View {
    @Environment(AppModel.self) private var model
    let contact: Contact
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
                            myID: model.account?.identity.publicKey,
                            contactName: contact.displayName
                        )
                        .contextMenu { menu(for: message) }
                    }
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom)

            composerBanner
            HStack(alignment: .bottom) {
                TextField(model.editing == nil ? "Message" : "Edit message", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .focused($composerFocused)
                    .onSubmit(send)
                Button("Send", systemImage: model.editing == nil ? "arrow.up.circle.fill" : "checkmark.circle.fill",
                       action: send)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(12)
            .background(.bar)
        }
        .navigationTitle(contact.displayName)
        .navigationSubtitle(model.online.contains(contact.id) ? "Connected" : "Offline")
        .onChange(of: contact.id) {
            model.replyingTo = nil
            model.editing = nil
            draft = ""
        }
    }

    @ViewBuilder private var composerBanner: some View {
        if let replying = model.replyingTo {
            banner(icon: "arrowshape.turn.up.left", title: "Replying to \(replying.direction == .outgoing ? "yourself" : contact.displayName)",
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

    private func send() {
        let text = draft
        draft = ""
        Task { await model.submit(text) }
    }
}

struct MessageBubble: View {
    let message: Message
    var quoted: Message?
    var myID: IdentityKey?
    var contactName: String = ""

    var body: some View {
        let outgoing = message.direction == .outgoing
        HStack {
            if outgoing { Spacer(minLength: 60) }
            VStack(alignment: outgoing ? .trailing : .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 8) {
                    if let quoted {
                        QuoteView(message: quoted, author: quoted.direction == .outgoing ? "You" : contactName,
                                  onTint: outgoing)
                    }
                    if message.isDeleted {
                        Text("Message deleted").italic().opacity(0.7)
                    } else {
                        ForEach(Array(RenderCache.blocks(message.text).enumerated()), id: \.offset) { _, block in
                            switch block {
                            case .text(let text):
                                Text(Self.markdown(text))
                                    .textSelection(.enabled)
                            case .code(let language, let code):
                                CodeBlockView(language: language, code: code)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(outgoing ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary),
                            in: .rect(cornerRadius: 16))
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
        case .viaRelay: "Delivered through a friend"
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
