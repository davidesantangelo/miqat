import Foundation
import MiQatCore
import MiQatEngine
import MiQatStore
import Observation

@MainActor
@Observable
final class AppModel {
    var contacts: [Contact] = []
    var selection: Contact.ID?
    var messages: [Message] = []

    private let engine: Engine

    init() {
        let demo = Contact(id: IdentityKey(rawValue: Data(repeating: 1, count: 32)), displayName: "Demo")
        engine = Engine(store: InMemoryStore(contacts: [demo]))
        Task { await reload() }
    }

    func reload() async {
        contacts = (try? await engine.contacts()) ?? []
        if let selection {
            messages = (try? await engine.messages(with: selection)) ?? []
        }
    }

    func send(_ text: String) async {
        guard let selection, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        _ = try? await engine.send(text, to: selection)
        await reload()
    }
}
