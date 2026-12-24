import Foundation
import UserNotifications

/// Handles local notification authorization and diagnostic test alerts.
@MainActor
final class NotificationManager {
    private let center = UNUserNotificationCenter.current()

    func currentAuthorizationStatus() async -> UNAuthorizationStatus {
        let settings = await center.notificationSettings()
        return settings.authorizationStatus
    }

    func requestAuthorization() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .sound, .badge])
    }

    func sendTestNotification(limitMinutes: Int) async throws {
        let content = UNMutableNotificationContent()
        let formatted = AppConstants.formatDuration(minutes: limitMinutes)
        content.title = "InstaPulse Test Alert"
        content.body = "Notifications are working. You'll be alerted after \(formatted) on Instagram."
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 2, repeats: false)
        let request = UNNotificationRequest(
            identifier: AppConstants.testNotificationID,
            content: content,
            trigger: trigger
        )
        try await center.add(request)
    }
}
