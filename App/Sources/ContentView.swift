import MiQatCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var showingInvite = false
    @State private var showingAddContact = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(model.contacts, selection: $model.selection) { contact in
                ContactRow(contact: contact, online: model.online.contains(contact.id))
                    .tag(contact.id)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 240)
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

struct ContactRow: View {
    let contact: Contact
    let online: Bool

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
        }
        .help(online ? "Connected directly" : "Offline: messages will be sent when you both are online")
    }
}

struct ChatView: View {
    @Environment(AppModel.self) private var model
    let contact: Contact
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(model.messages) { message in
                        MessageBubble(message: message)
                    }
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom)

            HStack(alignment: .bottom) {
                TextField("Message", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .onSubmit(send)
                Button("Send", systemImage: "arrow.up.circle.fill", action: send)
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
    }

    private func send() {
        let text = draft
        draft = ""
        Task { await model.send(text) }
    }
}

struct MessageBubble: View {
    let message: Message

    var body: some View {
        let outgoing = message.direction == .outgoing
        HStack {
            if outgoing { Spacer(minLength: 60) }
            VStack(alignment: outgoing ? .trailing : .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(MessageMarkup.blocks(message.text).enumerated()), id: \.offset) { _, block in
                        switch block {
                        case .text(let text):
                            Text(Self.markdown(text))
                                .textSelection(.enabled)
                        case .code(let language, let code):
                            CodeBlockView(language: language, code: code)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(outgoing ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary),
                            in: .rect(cornerRadius: 16))
                .foregroundStyle(outgoing ? .white : .primary)

                if outgoing {
                    Label(message.status == .pending ? "Waiting" : "Delivered",
                          systemImage: message.status == .pending ? "clock" : "checkmark")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if !outgoing { Spacer(minLength: 60) }
        }
    }

    static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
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
        for segment in CodeHighlighter.highlight(code, language: language) {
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
