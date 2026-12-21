import CloudCostCore
import Foundation
import UserNotifications

/// Posts spend alerts as macOS notifications, each key once.
@MainActor
final class Notifier {
    private let defaults: UserDefaults
    private let sentKey = "sentAlertKeys"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Notifications need a bundled app; `swift run` has no bundle identifier.
    var isAvailable: Bool { Bundle.main.bundleIdentifier != nil }

    func requestAuthorization() async -> Bool {
        guard isAvailable else { return false }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func send(_ alerts: [SpendAlert]) {
        var sent = defaults.stringArray(forKey: sentKey) ?? []
        let new = alerts.filter { !sent.contains($0.key) }
        guard isAvailable, !new.isEmpty else { return }
        for alert in new {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = alert.kind == .spike ? .default : nil
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: alert.key, content: content, trigger: nil))
        }
        sent += new.map(\.key)
        defaults.set(Array(sent.suffix(1000)), forKey: sentKey)
    }
}
