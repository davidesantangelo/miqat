import MiQatCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(model.contacts, selection: $model.selection) { contact in
                Label(contact.displayName, systemImage: "person.crop.circle")
                    .tag(contact.id)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 240)
            .toolbar {
                Button("Invita", systemImage: "plus") {}
            }
        } detail: {
            if model.selection != nil {
                ChatView()
            } else {
                ContentUnavailableView("Nessuna chat", systemImage: "bubble.left.and.bubble.right",
                                       description: Text("Scegli un contatto o invita qualcuno."))
            }
        }
        .onChange(of: model.selection) { Task { await model.reload() } }
    }
}

struct ChatView: View {
    @Environment(AppModel.self) private var model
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

            HStack {
                TextField("Messaggio", text: $draft)
                    .textFieldStyle(.plain)
                    .onSubmit(send)
                Button("Invia", systemImage: "arrow.up.circle.fill", action: send)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.title2)
                    .foregroundStyle(.tint)
            }
            .padding(12)
            .background(.bar)
        }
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
            Text(message.text)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(outgoing ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary),
                            in: .rect(cornerRadius: 16))
                .foregroundStyle(outgoing ? .white : .primary)
            if !outgoing { Spacer(minLength: 60) }
        }
    }
}
