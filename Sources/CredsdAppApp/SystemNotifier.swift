import Foundation
import UserNotifications

/// Posts a local system notification for events the user must see even when the menu-bar panel is
/// closed: a Personal time-box that elapsed, a deactivation write that failed and left a
/// session live, and a Personal sign-out that failed. Authorization is requested lazily on first use; if the user declined, or there
/// is no notification center (e.g. running outside an app bundle), posting is a silent no-op.
enum SystemNotifier {
    static func post(title: String, body: String) {
        guard let center = currentCenter() else { return }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    /// `UNUserNotificationCenter.current()` traps when there is no bundle proxy (unit/snapshot hosts),
    /// so guard on a bundle identifier before touching it.
    private static func currentCenter() -> UNUserNotificationCenter? {
        guard Bundle.main.bundleIdentifier != nil else { return nil }
        return UNUserNotificationCenter.current()
    }
}
