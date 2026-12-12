import MiQatCrypto
import SwiftUI

struct OnboardingView: View {
    @Environment(AppModel.self) private var model

    enum Step: Equatable {
        case welcome
        case name
        case words([String])
        case confirm([String], indices: [Int])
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
            case .words(let words): wordsStep(words)
            case .confirm(let words, let indices): ConfirmWordsView(words: words, indices: indices) {
                model.finishOnboarding()
            } back: {
                step = .words(words)
            }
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

    private func wordsStep(_ words: [String]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Your recovery key").font(.title2.bold())
            Text("These 24 words **are** your identity. Write them down or keep them in a password manager. You need them to use MiQat on another Mac, and nobody can send them to you again if you lose them.")
                .foregroundStyle(.secondary)
            RecoveryWordsGrid(words: words)
            HStack {
                Button("Copy", systemImage: "doc.on.doc") {
                    SensitivePasteboard.copy(words.joined(separator: " "))
                }
                Spacer()
                Button("I've saved them") {
                    let indices = Array((0..<words.count).shuffled().prefix(3)).sorted()
                    step = .confirm(words, indices: indices)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func create() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        do {
            step = .words(try model.createAccount(displayName: trimmed))
            error = nil
        } catch {
            self.error = AppModel.describe(error)
        }
    }
}

struct RecoveryWordsGrid: View {
    let words: [String]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 4), spacing: 10) {
            ForEach(Array(words.enumerated()), id: \.offset) { index, word in
                HStack(spacing: 6) {
                    Text("\(index + 1)").foregroundStyle(.tertiary).monospacedDigit()
                        .frame(width: 20, alignment: .trailing)
                    Text(word).fontDesign(.monospaced)
                }
            }
        }
        .padding(16)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
        .textSelection(.enabled)
        // Screenshots, screen recordings and screen sharing show the window without the words.
        .background(HiddenFromCapture())
    }
}

struct ConfirmWordsView: View {
    let words: [String]
    let indices: [Int]
    let done: () -> Void
    let back: () -> Void

    @State private var answers: [String] = ["", "", ""]

    private var allCorrect: Bool {
        zip(indices, answers).allSatisfy { index, answer in
            answer.trimmingCharacters(in: .whitespaces).lowercased() == words[index]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Check your recovery key").font(.title2.bold())
            Text("Type these words from your copy.").foregroundStyle(.secondary)
            ForEach(Array(indices.enumerated()), id: \.offset) { slot, index in
                LabeledContent("Word \(index + 1)") {
                    TextField("", text: $answers[slot])
                        .textFieldStyle(.roundedBorder)
                        .fontDesign(.monospaced)
                }
            }
            HStack {
                Button("Show the words again", action: back)
                Spacer()
                Button("Finish", action: done)
                    .buttonStyle(.borderedProminent)
                    .disabled(!allCorrect)
            }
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
            Text("Enter your 24-word recovery key. Your contacts will recognize you; this Mac gets its own device key.")
                .foregroundStyle(.secondary)
            TextEditor(text: $phrase)
                .font(.body.monospaced())
                .frame(height: 110)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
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
