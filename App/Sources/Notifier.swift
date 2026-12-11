import AppKit
import Foundation
import MiQatCore
import UserNotifications

/// Banners for new messages, with a Reply field that answers without opening the window.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private static let category = "message"
    private static let replyAction = "reply"
    private weak var model: AppModel?
    private var isSetUp = false

    func setUp(model: AppModel) {
        self.model = model
        guard !isSetUp else { return }
        isSetUp = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let reply = UNTextInputNotificationAction(identifier: Self.replyAction, title: "Reply", options: [],
                                                  textInputButtonTitle: "Send", textInputPlaceholder: "Message")
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.category, actions: [reply], intentIdentifiers: []),
        ])
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func post(title: String, body: String, chat: ChatID, mentionsMe: Bool) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = String(body.prefix(240))
        content.sound = .default
        content.categoryIdentifier = Self.category
        content.threadIdentifier = Self.key(for: chat)
        content.userInfo = ["chat": Self.key(for: chat)]
        if mentionsMe { content.interruptionLevel = .timeSensitive }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    static func key(for chat: ChatID) -> String {
        switch chat {
        case .contact(let id): "c:" + id.rawValue.base64EncodedString()
        case .group(let id): "g:" + id.uuidString
        }
    }

    static func chat(from key: String) -> ChatID? {
        if key.hasPrefix("g:"), let id = UUID(uuidString: String(key.dropFirst(2))) { return .group(id) }
        if key.hasPrefix("c:"), let data = Data(base64Encoded: String(key.dropFirst(2))), data.count == 32 {
            return .contact(.init(rawValue: data))
        }
        return nil
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let key = response.notification.request.content.userInfo["chat"] as? String ?? ""
        let text = (response as? UNTextInputNotificationResponse)?.userText
        let action = response.actionIdentifier
        await MainActor.run {
            guard let model, let chat = Self.chat(from: key) else { return }
            if action == Self.replyAction, let text {
                Task { await model.reply(text, to: chat) }
            } else {
                model.selection = chat
                NSApplication.shared.activate()
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
