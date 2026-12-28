import Testing
import Foundation
import UserNotifications
@testable import VitalisCore
@testable import VitalisApp

/// A run with `--data` shares the installed app's identifier, so it must leave the user's notifications alone.
@Suite struct IsolatedRunTests {
    final class Spy: NotificationCentre, @unchecked Sendable {
        var calls: [String] = []
        func removeAllPendingNotificationRequests() { calls.append("remove all") }
        func add(_ request: UNNotificationRequest) { calls.append("add \(request.identifier)") }
        func allow() async -> Bool { calls.append("allow"); return true }
        func waiting() async -> Int { calls.append("count"); return 3 }
    }
    let plan = PlannedNotification(id: "med-1-0900", title: "Vitalis", body: "Due", daily: (9, 0), at: nil)

    @Test func aTestRunNeverTouchesTheSystem() async {
        let spy = Spy(), args = AppArgs(["--data", "/tmp/x", "--show"])
        let n = SystemNotifications(isolated: args.isolated, system: { spy })
        n.replaceAll([plan]); n.replaceAll([])
        #expect(await n.requestAuthorization() == false); #expect(await n.pendingCount() == 0)
        #expect(spy.calls.isEmpty, "\(spy.calls)")
    }
    @Test func aNormalRunSchedulesAsBefore() async {
        let spy = Spy(), args = AppArgs(["--show", "--no-model"])
        let n = SystemNotifications(isolated: args.isolated, system: { spy })
        n.replaceAll([plan])
        #expect(await n.requestAuthorization()); #expect(await n.pendingCount() == 3)
        #expect(spy.calls == ["remove all", "add med-1-0900", "allow", "count"])
    }
}
