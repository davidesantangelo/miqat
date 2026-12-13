import MiQatCore
import MiQatEngine
import SwiftUI

enum AppAppearance: String {
    case system, light, dark
}

@main
struct MiQatApp: App {
    @State private var model = AppModel()
    @AppStorage("appearance", store: Profile.defaults) private var appearance: AppAppearance = .system

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .onOpenURL { model.handle(url: $0) }
                .frame(minWidth: 520, minHeight: 420)
                .onAppear { Profile.markDockIcon() }
        }
        .defaultSize(width: 740, height: 540)
        .windowToolbarStyle(.unified)
        .onChange(of: appearance, initial: true) {
            NSApp.appearance = switch appearance {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }

        Settings {
            SettingsView(appearance: $appearance)
                .environment(model)
        }

        MenuBarExtra("MiQat", systemImage: "bubble.left.and.bubble.right") {
            Button("Open MiQat") { NSApp.activate() }
            Divider()
            Button("Quit") { NSApp.terminate(nil) }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.phase {
        case .loading:
            ProgressView()
        case .onboarding:
            OnboardingView()
        case .ready:
            ContentView()
        case .failed(let message):
            ContentUnavailableView("MiQat can't start", systemImage: "exclamationmark.triangle",
                                   description: Text(message))
        }
    }
}
