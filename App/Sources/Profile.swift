import AppKit
import Foundation

/// Which MiQat this is on this Mac: the default one, or a named profile with its own identity, messages,
/// Keychain item, port and settings. A second profile lets one person try a conversation on a single Mac:
/// `open -n MiQat.app --args -profile Bob` (or `make two`).
enum Profile {
    /// From the `-profile` launch argument: letters, digits and dashes, up to 32 characters.
    static let name: String? = {
        guard let raw = UserDefaults.standard.string(forKey: "profile")?
                .trimmingCharacters(in: .whitespaces),
              !raw.isEmpty, raw.count <= 32,
              raw.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
        else { return nil }
        return raw
    }()

    static let keychainService = "com.miqat.MiQat" + (name.map { ".profile.\($0)" } ?? "")
    /// The folder under Application Support for the database and attachments.
    static let folderName = "MiQat" + (name.map { "-\($0)" } ?? "")

    nonisolated(unsafe) static let defaults: UserDefaults =
        name.flatMap { UserDefaults(suiteName: "com.miqat.MiQat.profile.\($0)") } ?? .standard

    /// The second Dock icon shows the profile's name, so the two windows are easy to tell apart.
    @MainActor static func markDockIcon() {
        if let name { NSApp.dockTile.badgeLabel = name }
    }
}
