import Foundation
import UserNotifications
import VitalisCore

/// The part of the system notification centre Vitalis uses; tests record the calls instead.
protocol NotificationCentre {
    func removeAllPendingNotificationRequests()
    func add(_ request: UNNotificationRequest)
    func allow() async -> Bool
    func waiting() async -> Int
}

extension UNUserNotificationCenter: NotificationCentre {
    func add(_ request: UNNotificationRequest) { add(request, withCompletionHandler: nil) }
    func allow() async -> Bool { (try? await requestAuthorization(options: [.alert, .sound])) ?? false }
    func waiting() async -> Int { await pendingNotificationRequests().count }
}

/// Reminders go to the system scheduler, so they still fire while Vitalis is closed.
final class SystemNotifications: NotificationScheduling, @unchecked Sendable {
    static var available: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }

    private let system: () -> NotificationCentre?
    init(isolated: Bool, system: @escaping () -> NotificationCentre? = { SystemNotifications.available ? UNUserNotificationCenter.current() : nil }) {
        self.system = isolated ? { nil } : system
    }

    func replaceAll(_ plans: [PlannedNotification]) {
        guard let c = system() else { return }
        c.removeAllPendingNotificationRequests()
        for p in plans {
            let content = UNMutableNotificationContent()
            content.title = p.title; content.body = p.body; content.sound = .default
            let trigger: UNNotificationTrigger
            if let d = p.daily { trigger = UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: d.hour, minute: d.minute), repeats: true) }
            else if let at = p.at { trigger = UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: at), repeats: false) }
            else { continue }
            c.add(UNNotificationRequest(identifier: p.id, content: content, trigger: trigger))
        }
    }

    func requestAuthorization() async -> Bool { await system()?.allow() ?? false }
    func pendingCount() async -> Int { await system()?.waiting() ?? 0 }
}
