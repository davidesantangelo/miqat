import MiQatCore
import MiQatEngine
import SwiftUI

@main
struct MiQatApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
        }
        .windowToolbarStyle(.unified)

        MenuBarExtra("MiQat", systemImage: "bubble.left.and.bubble.right") {
            Button("Apri MiQat") { NSApp.activate() }
            Divider()
            Button("Esci") { NSApp.terminate(nil) }
        }
    }
}
