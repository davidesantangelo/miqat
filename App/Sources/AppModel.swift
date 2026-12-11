import Foundation
import MiQatCore
import MiQatCrypto
import MiQatEngine
import MiQatNet
import MiQatStore
import Observation

@MainActor
@Observable
final class AppModel {
    enum Phase {
        case loading
        case onboarding
        case ready
        case failed(String)
    }

    private(set) var phase: Phase = .loading
    private(set) var account: LocalAccount?
    var contacts: [Contact] = []
    var selection: Contact.ID?
    var messages: [Message] = []
    var online: Set<IdentityKey> = []
    private var engineStarted = false

    /// An invite opened from a link, waiting for the user to confirm.
    var pendingInvite: Invite?
    var inviteError: String?

    private let accounts: AccountStore
    private let engine: Engine

    init(secrets: SecretStore = KeychainSecretStore(service: "com.miqat.MiQat")) {
        accounts = AccountStore(secrets: secrets)
        engine = Engine(store: InMemoryStore())
        do {
            account = try accounts.load()
            phase = account == nil ? .onboarding : .ready
        } catch {
            phase = .failed("The Keychain could not be read (\(error)).")
        }
        if account != nil { startEngine() }
    }

    // MARK: Engine

    private static let portKey = "listeningPort"

    /// Starts listening on a stable port (picked once) and follows engine events.
    func startEngine() {
        guard let account, !engineStarted else { return }
        engineStarted = true
        let engine = self.engine
        let defaults = UserDefaults.standard
        var port = UInt16(truncatingIfNeeded: defaults.integer(forKey: Self.portKey))
        if !MiQatNet.portRange.contains(port) {
            port = UInt16.random(in: MiQatNet.portRange)
            defaults.set(Int(port), forKey: Self.portKey)
        }
        let chosenPort = port
        Task {
            do {
                try await engine.start(account: account, port: chosenPort)
            } catch {
                // The saved port is taken: fall back to any free port for this session.
                _ = try? await engine.start(account: account, port: nil)
            }
            await reload()
        }
        Task {
            for await _ in engine.events {
                await reload()
            }
        }
    }

    // MARK: Onboarding

    /// Creates a new identity and returns the 24 recovery words to show once.
    func createAccount(displayName: String) throws -> [String] {
        let (created, words) = try accounts.create(displayName: displayName)
        account = created
        return words
    }

    /// Called after the user has confirmed the recovery words.
    func finishOnboarding() {
        phase = .ready
        startEngine()
    }

    func restoreAccount(phrase: String, displayName: String) throws {
        let words = phrase.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
        account = try accounts.restore(words: words, displayName: displayName)
        phase = .ready
        startEngine()
    }

    func recoveryWords() -> [String] {
        (try? accounts.recoveryWords()) ?? []
    }

    // MARK: Invites and contacts

    func makeInvite() async throws -> Invite {
        guard let account else { throw InviteError.malformed }
        return try account.invite(endpoints: await engine.localEndpoints())
    }

    func handle(url: URL) {
        open(inviteText: url.absoluteString)
    }

    func open(inviteText: String) {
        do {
            let invite = try Invite.parse(inviteText)
            if invite.payload.identityKey == account?.identity.publicKey.rawValue {
                inviteError = "This is your own invite."
                return
            }
            pendingInvite = invite
            inviteError = nil
        } catch {
            inviteError = Self.describe(error)
        }
    }

    func acceptPendingInvite() async {
        guard let invite = pendingInvite else { return }
        pendingInvite = nil
        if let contact = try? await engine.addContact(from: invite) {
            await reload()
            selection = contact.id
        }
    }

    // MARK: Chat

    func reload() async {
        contacts = (try? await engine.contacts()) ?? []
        online = await engine.onlineContacts
        if let selection {
            messages = (try? await engine.messages(with: selection)) ?? []
        } else {
            messages = []
        }
    }

    func send(_ text: String) async {
        guard let selection, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        _ = try? await engine.send(text, to: selection)
        await reload()
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case InviteError.expired: "This invite has expired. Ask for a new one."
        case InviteError.badSignature, InviteError.badDeviceCertificate: "This invite has been tampered with."
        case InviteError.unsupportedVersion: "This invite comes from a newer version of MiQat."
        case InviteError.malformed: "This doesn't look like a MiQat invite."
        case MnemonicError.wrongWordCount(let n): "The recovery key has 24 words; you entered \(n)."
        case MnemonicError.unknownWord(let w): "“\(w)” is not a recovery key word. Check the spelling."
        case MnemonicError.badChecksum: "These words don't form a valid recovery key. Check their order."
        default: error.localizedDescription
        }
    }
}
