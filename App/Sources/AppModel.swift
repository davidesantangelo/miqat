import AppKit
import Security
import Foundation
import MiQatCore
import MiQatCrypto
import MiQatEngine
import MiQatNet
import MiQatStore
import Observation

/// What the chat pane shows: a one-to-one chat or a group.
enum ChatID: Hashable {
    case contact(IdentityKey)
    case group(UUID)
}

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
    /// Every known person, including members of my groups I have no direct chat with.
    var contacts: [Contact] = []
    /// People shown in the chat list.
    var visibleContacts: [Contact] { contacts.filter { !$0.isGroupOnly && $0.id != myID } }
    var groups: [GroupState] = []
    var groupUnread: [UUID: Int] = [:]
    var selection: ChatID? {
        didSet {
            guard selection != oldValue else { return }
            // Clear the previous conversation before the next page arrives.
            messages = []
            hasOlderMessages = false
            replyingTo = nil
            editing = nil
        }
    }
    /// The loaded part of the open chat, oldest first: the newest page, plus older pages as the user scrolls up.
    var messages: [Message] = [] {
        didSet { messageIndex = Dictionary(messages.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { $1 }) }
    }
    private var messageIndex: [UUID: Int] = [:]
    private(set) var hasOlderMessages = false
    private var loadingOlder = false
    static let pageSize = 60
    var online: Set<IdentityKey> = []
    var unread: [IdentityKey: Int] = [:]
    /// The message being answered, shown above the composer.
    var replyingTo: Message?
    /// My message being edited in the composer.
    var editing: Message?
    var searchText = "" {
        didSet {
            guard oldValue != searchText else { return }
            searchResults = []
            if !searchText.isEmpty { Task { await runSearch() } }
        }
    }
    var searchResults: [Message] = []
    /// True while the chat window is key, so incoming messages in the open chat count as read.
    var isChatVisible = true
    /// What the router said about reaching this Mac from the internet, once the port mapping has run.
    private(set) var reachability: Reachability?
    private(set) var listeningPort: UInt16?
    private var engineStarted = false

    /// An invite opened from a link, waiting for the user to confirm.
    var pendingInvite: Invite?
    var inviteError: String?
    var fileError: String?
    private(set) var activeDownloads: Set<UUID> = []
    private(set) var waitingDownloads: Set<UUID> = []
    /// Why the last message couldn't be sent; the composer gets its text back.
    var sendError: String?

    private let accounts: AccountStore
    private let engine: Engine

    /// The Keychain is read once, into memory: at most one macOS permission prompt per launch.
    nonisolated static func keychain() -> SecretStore {
        BundledSecretStore(items: KeychainSecretStore(service: Profile.keychainService),
                           legacyAccounts: AccountStore.secretAccounts)
    }

    init(secrets: SecretStore = AppModel.keychain()) {
        #if DEBUG
        if Demo.isOn {
            accounts = AccountStore(secrets: InMemorySecretStore())
            let store = InMemoryStore()
            engine = Engine(store: store, attachmentsDirectory: FileManager.default.temporaryDirectory
                .appendingPathComponent("MiQat-Demo", isDirectory: true))
            Task { await startDemo(store: store) }
            return
        }
        #endif
        accounts = AccountStore(secrets: secrets)
        let store: MessageStore
        var storeError: Error?
        do {
            store = try Self.makeStore()
        } catch {
            // Never carry on with an empty in-memory store: messages would seem lost and new ones would be.
            store = InMemoryStore()
            storeError = error
        }
        engine = Engine(store: store, attachmentsDirectory: Self.supportFolder?
            .appendingPathComponent("Attachments", isDirectory: true))
        if let storeError {
            phase = .failed("The message database could not be opened (\(storeError.localizedDescription)).")
            return
        }
        // Off the main thread: macOS may ask for permission first, and the window must stay responsive meanwhile.
        let accounts = self.accounts
        Task {
            let loaded = await Task.detached(priority: .userInitiated) { Result { try accounts.load() } }.value
            switch loaded {
            case .success(let account):
                self.account = account
                phase = account == nil ? .onboarding : .ready
                if account != nil { startEngine() }
            case .failure(let error as KeychainError)
                where error.status == errSecUserCanceled || error.status == errSecAuthFailed:
                phase = .failed("MiQat needs its Keychain item to load your identity. "
                    + "Quit MiQat, open it again and click Always Allow.")
            case .failure(let error):
                phase = .failed("The Keychain could not be read (\(error)).")
            }
        }
    }

    /// The SQLite database in Application Support (inside the app's sandbox container).
    private static var supportFolder: URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                     appropriateFor: nil, create: true)
            .appendingPathComponent(Profile.folderName, isDirectory: true)
    }

    private static func makeStore() throws -> MessageStore {
        let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
            .appendingPathComponent(Profile.folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try SQLiteStore(path: folder.appendingPathComponent("miqat.sqlite").path)
    }

    // MARK: Engine

    private static let portKey = "listeningPort"

    /// Starts listening on a stable port (picked once) and follows engine events.
    func startEngine() {
        guard let account, !engineStarted else { return }
        engineStarted = true
        let engine = self.engine
        let defaults = Profile.defaults
        var port = UInt16(truncatingIfNeeded: defaults.integer(forKey: Self.portKey))
        if !MiQatNet.portRange.contains(port) {
            port = UInt16.random(in: MiQatNet.portRange)
            defaults.set(Int(port), forKey: Self.portKey)
        }
        let chosenPort = port
        let receipts = readReceipts
        let automaticFiles = downloadsAutomatically
        let postino = actsAsPostino
        Notifier.shared.setUp(model: self)
        Task {
            await engine.setSendsReadReceipts(receipts)
            await engine.setDownloadsAutomatically(automaticFiles)
            await engine.setActsAsPostino(postino)
            do {
                try await engine.start(account: account, port: chosenPort)
            } catch {
                // The saved port is taken: fall back to any free port for this session.
                _ = try? await engine.start(account: account, port: nil)
            }
            listeningPort = await engine.listeningPort
            await reload()
        }
        Task {
            for await event in engine.events {
                switch event {
                case .reachabilityChanged(let result):
                    reachability = result
                    continue
                case .messageReceived(let message):
                    notify(message)
                    continue
                case .downloadFailed(let name):
                    fileError = "Couldn’t download \(name). Click the file to try again."
                    scheduleReload()
                default:
                    scheduleReload()
                }
            }
        }
    }

    #if DEBUG
    /// Contacts shown as online in demo mode, where nobody really connects.
    private var demoOnline: Set<IdentityKey> = []

    /// Sample chats for screenshots: a fresh in-memory identity, contacts, a group and messages.
    private func startDemo(store: MessageStore) async {
        guard let created = try? accounts.create(displayName: Demo.myName).account else { return }
        account = created
        engineStarted = true
        _ = try? await engine.start(account: created, port: nil, bonjour: false, portMapping: false)
        let seeded = await Demo.seed(store: store, engine: engine, me: created)
        demoOnline = seeded.online
        selection = seeded.selection
        phase = .ready
        await reload()
        try? await Task.sleep(for: .milliseconds(300))
        Demo.arrangeWindow()
    }
    #endif

    // MARK: Onboarding

    /// Creates a new identity and returns the recovery key to show once.
    func createAccount(displayName: String) throws -> String {
        let (created, key) = try accounts.create(displayName: displayName)
        account = created
        return key
    }

    /// Called once the recovery key has been shown.
    func finishOnboarding() {
        phase = .ready
        startEngine()
    }

    func restoreAccount(phrase: String, displayName: String) throws {
        account = try accounts.restore(recoveryKey: phrase, displayName: displayName)
        phase = .ready
        startEngine()
    }

    func recoveryKey() -> String {
        (try? accounts.recoveryKey()) ?? ""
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
            selection = .contact(contact.id)
        }
    }

    // MARK: Chat

    private var reloadTask: Task<Void, Never>?

    /// Bursts of engine events (a sync batch, a file arriving) become one reload, not one each.
    private func scheduleReload() {
        guard reloadTask == nil else { return }
        reloadTask = Task {
            try? await Task.sleep(for: .milliseconds(60))
            reloadTask = nil
            await reload()
        }
    }

    func reload() async {
        contacts = (try? await engine.contacts()) ?? []
        groups = await engine.groups()
        online = await engine.onlineContacts
        #if DEBUG
        online.formUnion(demoOnline)
        #endif
        activeDownloads = await engine.activeDownloads
        waitingDownloads = await engine.waitingDownloads
        if let selection {
            if isChatVisible {
                switch selection {
                case .contact(let id): try? await engine.markRead(id)
                case .group(let id): try? await engine.markRead(group: id)
                }
            }
            // Keep as many messages as are already on screen, so new events don't drop scrolled-back pages.
            let limit = max(Self.pageSize, messages.count)
            let page = await self.page(of: selection, limit: limit, before: nil)
            guard self.selection == selection else { return }
            messages = page
            hasOlderMessages = page.count == limit
        }
        unread = (try? await engine.unreadCounts()) ?? [:]
        groupUnread = (try? await engine.groupUnreadCounts()) ?? [:]
    }

    private func page(of chat: ChatID, limit: Int, before: Message?) async -> [Message] {
        switch chat {
        case .contact(let id): (try? await engine.messages(with: id, limit: limit, before: before)) ?? []
        case .group(let id): (try? await engine.messages(inGroup: id, limit: limit, before: before)) ?? []
        }
    }

    var selectedContact: Contact? {
        guard case .contact(let id) = selection else { return nil }
        return contacts.first { $0.id == id }
    }

    var selectedGroup: GroupState? {
        guard case .group(let id) = selection else { return nil }
        return groups.first { $0.id == id }
    }

    var myID: IdentityKey? { account?.identity.publicKey }

    // MARK: Groups

    func createGroup(name: String, members: Set<IdentityKey>) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let group = try? await engine.createGroup(name: trimmed, members: Array(members)) else { return }
        await reload()
        selection = .group(group.id)
    }

    func addMembers(_ ids: Set<IdentityKey>, to group: UUID) async {
        try? await engine.addMembers(Array(ids), to: group)
        await reload()
    }

    func removeMember(_ id: IdentityKey, from group: UUID) async {
        try? await engine.removeMember(id, from: group)
        await reload()
    }

    func renameGroup(_ group: UUID, to name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try? await engine.renameGroup(group, to: trimmed)
        await reload()
    }

    func leaveGroup(_ group: UUID) async {
        try? await engine.leaveGroup(group)
        await reload()
    }

    /// Sends the composer text: a new message, a reply, or an edit of my message.
    /// Returns false if it couldn't be sent, so the composer keeps the text.
    @discardableResult
    func submit(_ text: String, to chat: ChatID) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard selection == chat, !trimmed.isEmpty else { return true }
        do {
            if let editing {
                try await engine.edit(editing.id, text: trimmed)
                if self.editing?.id == editing.id { self.editing = nil }
            } else {
                let reply = replyingTo?.id
                switch chat {
                case .contact(let id): _ = try await engine.send(trimmed, to: id, replyTo: reply)
                case .group(let id): _ = try await engine.send(trimmed, toGroup: id, replyTo: reply)
                }
                if replyingTo?.id == reply { replyingTo = nil }
            }
        } catch EngineError.messageTooLong {
            sendError = "This message is too long. Send long text or code as a file instead."
            return false
        } catch {
            sendError = "The message couldn't be sent (\(error.localizedDescription))."
            return false
        }
        await reload()
        return true
    }

    func delete(_ message: Message) async {
        try? await engine.delete(message.id)
        await reload()
    }

    func message(id: UUID) -> Message? {
        messageIndex[id].map { messages[$0] }
    }

    /// Prepends the previous page of the open chat.
    func loadOlderMessages() async {
        guard let selection, let oldest = messages.first, hasOlderMessages, !loadingOlder else { return }
        loadingOlder = true
        defer { loadingOlder = false }
        let page = await self.page(of: selection, limit: Self.pageSize, before: oldest)
        guard selection == self.selection else { return }
        messages.insert(contentsOf: page, at: 0)
        hasOlderMessages = page.count == Self.pageSize
    }

    // Retain profile choices from earlier releases. Web previews stay off.
    private var readReceipts: Bool { !Profile.defaults.bool(forKey: "readReceiptsOff") }
    private var downloadsAutomatically: Bool { Profile.defaults.bool(forKey: "downloadsAutomatically") }
    private var actsAsPostino: Bool { Profile.defaults.bool(forKey: "actsAsPostino") }
    private var notificationsOn: Bool { !Profile.defaults.bool(forKey: "notificationsOff") }

    // MARK: Attachments

    nonisolated func fileURL(for attachment: Attachment) -> URL { engine.fileURL(for: attachment) }

    func download(_ attachment: Attachment) async {
        do {
            try await engine.requestDownload(attachment.id)
            activeDownloads = await engine.activeDownloads
            waitingDownloads = await engine.waitingDownloads
        } catch {
            fileError = "Couldn’t start downloading \(attachment.name)."
        }
    }

    /// Keep the original destination even if the user switches chats during the import.
    func send(files: [URL], to chat: ChatID, text: String = "") async {
        guard selection == chat else { return }
        var caption = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for url in files {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let attachment = try await engine.importFile(at: url)
                switch chat {
                case .contact(let id): _ = try await engine.send(caption, to: id, attachment: attachment)
                case .group(let id): _ = try await engine.send(caption, toGroup: id, attachment: attachment)
                }
                caption = ""
            } catch FileError.tooLarge {
                fileError = "\(url.lastPathComponent) is larger than 100 MB."
            } catch {
                fileError = "\(url.lastPathComponent) couldn't be sent."
            }
        }
        await reload()
    }

    // MARK: Notifications

    private func notify(_ message: Message) {
        guard notificationsOn else { return }
        let chat: ChatID = message.group.map(ChatID.group) ?? .contact(message.contact)
        // No banner for the chat on screen.
        if NSApp.isActive && isChatVisible && selection == chat { return }
        let sender = contactName(message.contact)
        let title = message.group.flatMap { id in groups.first { $0.id == id }?.name }.map { "\(sender) in \($0)" }
            ?? sender
        let body = message.text.isEmpty ? (message.attachment?.name ?? "") : message.text
        Notifier.shared.post(title: title, body: body, chat: chat, mentionsMe: mentionsMe(message))
    }

    private func mentionsMe(_ message: Message) -> Bool {
        guard let name = account?.displayName, !name.isEmpty else { return false }
        return message.text.localizedCaseInsensitiveContains("@\(name)")
    }

    /// Quick reply from a notification.
    func reply(_ text: String, to chat: ChatID) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        switch chat {
        case .contact(let id): _ = try? await engine.send(trimmed, to: id)
        case .group(let id): _ = try? await engine.send(trimmed, toGroup: id)
        }
        await reload()
    }

    private func runSearch() async {
        let query = searchText
        let results = (try? await engine.search(query)) ?? []
        if query == searchText { searchResults = results }
    }

    func markVerified(_ id: IdentityKey) async {
        try? await engine.markVerified(id)
    }

    func contactName(_ id: IdentityKey) -> String {
        contacts.first { $0.id == id }?.displayName ?? "Unknown"
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case InviteError.expired: "This invite has expired. Ask for a new one."
        case InviteError.badSignature, InviteError.badDeviceCertificate: "This invite has been tampered with."
        case InviteError.unsupportedVersion: "This invite comes from a newer version of MiQat."
        case InviteError.malformed: "This doesn't look like a MiQat invite."
        case RecoveryKeyError.wrongLength(let n): "The recovery key has 64 characters; you entered \(n)."
        case RecoveryKeyError.invalidCharacter(let c): "“\(c)” can't appear in a recovery key. Check the spelling."
        case RecoveryKeyError.badChecksum: "This recovery key has a typo. Check it character by character."
        case MnemonicError.wrongWordCount(let n): "An older recovery key has 24 words; you entered \(n)."
        case MnemonicError.unknownWord(let w): "“\(w)” is not a recovery key word. Check the spelling."
        case MnemonicError.badChecksum: "These words don't form a valid recovery key. Check their order."
        default: error.localizedDescription
        }
    }
}
