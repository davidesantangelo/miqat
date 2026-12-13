import MiQatCore
import MiQatCrypto
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var sheet: ChatSheet?
    @State private var compactToolbar = false

    var body: some View {
        Group {
            if let contact = model.selectedContact {
                ChatView(chat: .contact(contact.id), title: contact.displayName,
                         subtitle: model.online.contains(contact.id) ? "Online" : "Offline")
            } else if let group = model.selectedGroup {
                ChatView(chat: .group(group.id), title: group.name, subtitle: groupSubtitle(group))
            } else {
                let empty = model.visibleContacts.isEmpty && model.groups.isEmpty
                VStack(spacing: 16) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.secondary)
                    Button(empty ? "Invite someone" : "Open a chat") {
                        sheet = empty ? .invite : .search
                    }
                    .controlSize(.large)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle("")
            }
        }
        .id(model.selection)
        .onGeometryChange(for: Bool.self) { $0.size.width < 720 } action: { compactToolbar = $0 }
        .toolbar {
            // Recreate the items at the breakpoint so macOS recalculates toolbar overflow.
            if compactToolbar {
                ChatToolbar(sheet: $sheet, compact: true)
            } else {
                ChatToolbar(sheet: $sheet, compact: false)
            }
        }
        .sheet(item: $sheet) { $0.content }
        .onChange(of: model.pendingInvite, initial: true) {
            if model.pendingInvite != nil { sheet = .addContact }
        }
        .task(id: model.selection) { await model.reload() }
    }

    private func groupSubtitle(_ group: GroupState) -> String {
        guard let me = model.myID, group.isMember(me) else { return "You're no longer a member" }
        let online = group.memberIDs.filter { $0 != me && model.online.contains($0) }.count
        return "\(group.members.count) members, \(online) online"
    }
}

struct ChatView: View {
    @Environment(AppModel.self) private var model
    let chat: ChatID
    let title: String
    let subtitle: String
    @State private var showingImporter = false
    @State private var draft = ""
    @State private var composerFocused = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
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
                            contactName: author(of: message),
                            quotedAuthor: message.replyTo.flatMap { model.message(id: $0) }.map(author(of:)) ?? "",
                            showsSender: isGroup,
                            fileURL: model.fileURL(for:)
                        )
                        .contextMenu { menu(for: message) }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)

            if canWrite {
                composer.frame(maxWidth: 760)
            } else {
                Text("You’re no longer a member of this group.")
                    .font(.callout).foregroundStyle(.secondary).padding()
            }
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.item],
                      allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, model.selection == chat, canWrite else { return }
            let caption = MessageMarkup.preparedForSending(draft)
            draft = ""
            Task { await model.send(files: urls, to: chat, text: caption) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard canWrite, !files.isEmpty else { return false }
            Task { await model.send(files: files, to: chat) }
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
    }

    private var canSend: Bool {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != "```"
    }

    private var composer: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let editing = model.editing != nil
        let placeholder = editing ? "Edit message" : "Message"
        return VStack(spacing: 6) {
            composerBanner
            if let fence = MessageMarkup.fences(in: draft).last, !fence.isClosed {
                HStack {
                    Label(fence.language ?? "Code", systemImage: "chevron.left.forwardslash.chevron.right")
                        .font(.caption.monospaced()).lineLimit(1)
                    Spacer()
                    Text(editing ? "⌘↩ Save" : "⌘↩ Send").font(.caption)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.top, 4)
                Divider()
            }
            HStack(alignment: .bottom, spacing: 8) {
                Button { showingImporter = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(.circle)
                }
                .disabled(editing)
                .accessibilityLabel("Attach files")
                .help("Attach files")

                MessageEditor(text: $draft, focused: $composerFocused, placeholder: placeholder, send: send)
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .leading) {
                        if draft.isEmpty {
                            Text(placeholder).font(.system(size: 14)).foregroundStyle(.tertiary)
                                .allowsHitTesting(false)
                        }
                    }
                    .padding(.vertical, 7)
                    .frame(minHeight: 32)
                    .help("Return to send · Option-Return for a new line · ⌘Return to send code")

                Button(action: send) {
                    Image(systemName: editing ? "checkmark" : "arrow.up")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(nsColor: .textBackgroundColor))
                        .frame(width: 28, height: 28)
                        .background(.primary, in: .circle)
                        .frame(width: 32, height: 32)
                        .contentShape(.circle)
                }
                .disabled(!canSend)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel(editing ? "Save changes" : "Send")
                .help(editing ? "Save changes (⌘Return)" : "Send (⌘Return)")
            }
            .buttonStyle(.plain)
        }
        .padding(7)
        .background {
            shape.fill(Color(nsColor: .controlBackgroundColor).mix(with: .white, by: 0.06))
                .shadow(color: .black.opacity(0.06), radius: 5, y: 2)
                .onTapGesture { composerFocused = true }
        }
        .overlay {
            shape.strokeBorder(.primary.opacity(composerFocused ? 0.32 : 0.14))
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 18)
    }

    @ViewBuilder private var composerBanner: some View {
        if let replying = model.replyingTo {
            banner(icon: "arrowshape.turn.up.left", title: "Replying to \(replying.direction == .outgoing ? "yourself" : author(of: replying))",
                   text: replying.previewText) { model.replyingTo = nil }
        } else if let editing = model.editing {
            banner(icon: "pencil", title: "Editing", text: editing.previewText) {
                model.editing = nil
                draft = ""
            }
        }
    }

    private func banner(icon: String, title: String, text: String, cancel: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.bold()).lineLimit(1)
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
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 5))
        .padding(3)
    }

    @ViewBuilder private func menu(for message: Message) -> some View {
        if !message.isDeleted {
            Button("Reply", systemImage: "arrowshape.turn.up.left") {
                model.editing = nil
                model.replyingTo = message
                composerFocused = true
            }
            if !message.text.isEmpty {
                Button("Copy", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(message.text, forType: .string)
                }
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
        guard canWrite, canSend else { return }
        let text = draft
        draft = ""
        Task {
            // Not sent: the text comes back, unless something new was typed meanwhile.
            if !(await model.submit(MessageMarkup.preparedForSending(text), to: chat)), draft.isEmpty {
                draft = text
            }
        }
    }
}

struct MessageBubble: View {
    let message: Message
    var quoted: Message?
    /// The author's name: the contact, or the group member who wrote it.
    var contactName: String = ""
    var quotedAuthor: String = ""
    /// Group chats show who wrote each incoming message.
    var showsSender = false
    var fileURL: ((Attachment) -> URL)?

    var body: some View {
        let outgoing = message.direction == .outgoing
        HStack {
            if outgoing { Spacer(minLength: 60) }
            VStack(alignment: outgoing ? .trailing : .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 8) {
                    if showsSender && !outgoing {
                        Text(contactName).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    }
                    if let quoted {
                        QuoteView(message: quoted, author: quotedAuthor)
                    }
                    if message.isDeleted {
                        Text("Message deleted").italic().opacity(0.7)
                    } else {
                        if let attachment = message.attachment, let fileURL {
                            AttachmentView(attachment: attachment, url: fileURL(attachment), outgoing: outgoing)
                        }
                        ForEach(Array(RenderCache.blocks(message.text).enumerated()), id: \.offset) { _, block in
                            switch block {
                            case .text(let text):
                                Text(verbatim: text)
                                    .textSelection(.enabled)
                            case .code(let language, let code):
                                CodeBlockView(language: language, code: code)
                            }
                        }
                    }
                }
                .font(.system(size: 14))
                .padding(.horizontal, outgoing ? 13 : 0)
                .padding(.vertical, outgoing ? 9 : 0)
                .background(Color.primary.opacity(outgoing ? 0.08 : 0), in: .rect(cornerRadius: 16))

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
}

private extension Message {
    var previewText: String {
        if isDeleted { return "Message deleted" }
        return text.isEmpty ? attachment?.name ?? "" : text
    }
}

struct QuoteView: View {
    let message: Message
    let author: String

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.secondary.opacity(0.5))
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text(author).font(.caption.bold())
                Text(message.previewText)
                    .font(.caption)
                    .lineLimit(2)
                    .opacity(0.8)
            }
        }
        .padding(6)
        .background(.primary.opacity(0.04), in: .rect(cornerRadius: 8))
    }
}

struct CodeBlockView: View {
    let language: String?
    let code: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "code").font(.caption.monospaced()).lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                Button("Copy", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .font(.caption)
                .help("Copy code")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            Divider()
            ScrollView(.horizontal) {
                Text(highlighted)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
            }
        }
        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.12))
                .allowsHitTesting(false)
        }
    }

    private var highlighted: AttributedString {
        var result = AttributedString()
        for segment in RenderCache.highlight(code, language: language) {
            var part = AttributedString(segment.text)
            part.foregroundColor = segment.kind.color(in: colorScheme)
            result += part
        }
        return result
    }
}

extension CodeHighlighter.Kind {
    func color(in colorScheme: ColorScheme) -> Color {
        switch self {
        case .plain: .primary
        case .keyword: colorScheme == .dark ? Color(red: 0.96, green: 0.57, blue: 0.76) : .purple
        case .string: colorScheme == .dark ? .orange : Color(red: 0.64, green: 0.22, blue: 0.06)
        case .comment: .secondary
        case .number: colorScheme == .dark ? .mint : .indigo
        case .type: colorScheme == .dark ? .teal : Color(red: 0.0, green: 0.38, blue: 0.47)
        }
    }
}

/// The contact's safety number, to compare in person or over a call. Matching numbers mean
/// nobody swapped the invite on its way; then the contact can be marked as verified.
struct VerifyContactView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    let contactID: IdentityKey

    var body: some View {
        let contact = model.contacts.first { $0.id == contactID }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Safety number").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Compare it with the one \(contact?.displayName ?? "they") see in My identity.")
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
                Button("Mark as verified") {
                    Task { await model.markVerified(contactID) }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 400)
    }
}
