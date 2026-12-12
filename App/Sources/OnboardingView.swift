import MiQatCrypto
import SwiftUI

struct OnboardingView: View {
    @Environment(AppModel.self) private var model

    enum Step: Equatable {
        case welcome
        case name
        case key(String)
        case restore
    }

    @State private var step: Step = .welcome
    @State private var name = ""
    @State private var error: String?

    var body: some View {
        VStack(spacing: 24) {
            switch step {
            case .welcome: welcome
            case .name: nameStep
            case .key(let key): keyStep(key)
            case .restore: RestoreView(back: { step = .welcome })
            }
            if let error {
                Text(error).foregroundStyle(.red).font(.callout)
            }
        }
        .padding(40)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.snappy, value: step)
    }

    private var welcome: some View {
        VStack(spacing: 20) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("Welcome to MiQat").font(.largeTitle.bold())
            Text("Private messages that travel directly from your Mac to your friends' Macs. No accounts, no servers.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            VStack(spacing: 10) {
                Button("Create a new identity") { step = .name }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                Button("I already have a recovery key") { step = .restore }
                    .buttonStyle(.link)
            }
        }
    }

    private var nameStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("What should your contacts call you?").font(.title2.bold())
            TextField("Your name", text: $name)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .onSubmit(create)
            HStack {
                Button("Back") { step = .welcome }
                Spacer()
                Button("Continue", action: create)
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func keyStep(_ key: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Your recovery key").font(.title2.bold())
            Text("This key **is** your identity. Save it to a file or keep it in a password manager. You need it to use MiQat on another Mac, and nobody can send it to you again if you lose it.")
                .foregroundStyle(.secondary)
            RecoveryKeyBox(key: key)
            RecoveryKeyActions(key: key)
            HStack {
                Spacer()
                Button("Continue") { model.finishOnboarding() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        }
    }

    private func create() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        do {
            step = .key(try model.createAccount(displayName: trimmed))
            error = nil
        } catch {
            self.error = AppModel.describe(error)
        }
    }
}

struct RestoreView: View {
    @Environment(AppModel.self) private var model
    let back: () -> Void

    @State private var phrase = ""
    @State private var name = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Use your identity on this Mac").font(.title2.bold())
            Text("Paste your recovery key or open the file you saved. Your contacts will recognize you; this Mac gets its own device key.")
                .foregroundStyle(.secondary)
            HStack(alignment: .top) {
                TextField("Recovery key", text: $phrase, axis: .vertical)
                    .font(.body.monospaced())
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .background(HiddenFromCapture())
                Button("Open File…", systemImage: "doc") {
                    do {
                        if let key = try RecoveryKeyFile.open() {
                            phrase = key
                            error = nil
                        }
                    } catch {
                        self.error = "This file doesn't contain a MiQat recovery key."
                    }
                }
            }
            TextField("Name for this Mac's contacts", text: $name)
                .textFieldStyle(.roundedBorder)
            if let error {
                Text(error).foregroundStyle(.red).font(.callout)
            }
            HStack {
                Button("Back", action: back)
                Spacer()
                Button("Restore") {
                    do {
                        try model.restoreAccount(phrase: phrase, displayName: name.trimmingCharacters(in: .whitespaces))
                    } catch {
                        self.error = AppModel.describe(error)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(phrase.isEmpty || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}
