import Foundation
import UserNotifications
import os
import JarvisCore

/// A sink that knows whether the reminder could be shown.
public protocol ConfirmingSink: NotificationSink {
    /// False when it was refused and may well go through at the next try.
    func show(_ nag: Nag) async -> Bool
}

/// Banner notifications for nags. Needs a real app bundle; without one it quietly does nothing.
public final class UNNotificationSink: ConfirmingSink, @unchecked Sendable {
    private let usable: Bool
    /// Hands the banner to macOS. Throws when it is refused.
    private let add: @Sendable (UNNotificationRequest) async throws -> Void
    /// The user has switched banners off; `add` may still succeed then, and nothing is shown.
    private let denied: @Sendable () async -> Bool
    private let log: @Sendable (String) -> Void
    /// Identifiers macOS holds for later, and those it has shown from there in the last minutes.
    private let waiting: @Sendable () async -> [String], shownAhead: @Sendable () async -> [String]
    private let remove: @Sendable ([String]) -> Void

    public convenience init() {
        self.init(usable: Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app"),
                  add: { try await UNUserNotificationCenter.current().add($0) },
                  denied: { await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied },
                  log: { line in Logger(subsystem: "jarvis", category: "notifications").error("\(line, privacy: .public)") },
                  waiting: { await UNUserNotificationCenter.current().pendingNotificationRequests().map(\.identifier) },
                  remove: { UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: $0) },
                  shownAhead: { await UNUserNotificationCenter.current().deliveredNotifications().filter { $0.request.trigger != nil && $0.date.timeIntervalSinceNow > -300 }.map(\.request.identifier) })
        if usable { UNUserNotificationCenter.current().delegate = Foreground.shared }
    }
    init(usable: Bool, add: @escaping @Sendable (UNNotificationRequest) async throws -> Void,
         denied: @escaping @Sendable () async -> Bool, log: @escaping @Sendable (String) -> Void,
         waiting: @escaping @Sendable () async -> [String] = { [] }, remove: @escaping @Sendable ([String]) -> Void = { _ in },
         shownAhead: @escaping @Sendable () async -> [String] = { [] }) {
        self.usable = usable; self.add = add; self.denied = denied; self.log = log
        self.waiting = waiting; self.remove = remove; self.shownAhead = shownAhead
    }

    /// Without this macOS shows no banner while a Jarvis window is in front.
    private final class Foreground: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
        static let shared = Foreground()
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) { done([.banner, .list, .sound]) }
    }

    private static let prefix = "jr."
    private static func id(_ task: UUID) -> String { prefix + task.uuidString }
    /// What macOS was given for later. nil: this process has not looked yet.
    private var planned: [String: Nag]?
    private var planFailure: String?

    /// One call at a time (`Runtime.planAhead`).
    public func plan(_ nags: [Nag]) async {
        guard usable else { return }
        let want = Dictionary(nags.map { (Self.id($0.taskId), $0) }, uniquingKeysWith: { a, _ in a })
        let known = lock.withLock { planned.map { Array($0.keys) } }
        let old: [String]
        if let known { old = known } else { old = await waiting().filter { $0.hasPrefix(Self.prefix) } }     // left by an earlier run
        let gone = old.filter { want[$0] == nil }
        if !gone.isEmpty { remove(gone) }
        lock.withLock { planned = (planned ?? [:]).filter { want[$0.key] != nil } }
        var refused: String?
        for (id, nag) in want where lock.withLock({ planned?[id] != nag }) {
            let c = UNMutableNotificationContent()
            c.title = nag.title; c.body = nag.line; c.sound = nag.rings ? .default : nil
            var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
            var when = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: nag.firedAt); when.timeZone = cal.timeZone
            do {
                try await add(UNNotificationRequest(identifier: id, content: c, trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
                lock.withLock { planned?[id] = nag }
            } catch {
                // Only this one waits for the next check; the others are still handed over.
                let e = error as NSError; refused = "\(e.domain) \(e.code)"
            }
        }
        // Logged once, not at every check.
        if lock.withLock({ () -> Bool in defer { planFailure = refused }; return planFailure != refused }), let refused { log("banner not planned: \(refused)") }
    }

    /// The last banner that was not shown: when and why, never what it said. Nil after one that went through.
    public struct Failure: Sendable, Equatable {
        public let at: Date
        public let kind: String
    }
    private let lock = NSLock()
    private var failure: Failure?
    public var lastFailure: Failure? { lock.withLock { failure } }
    /// One readable line for a status view.
    public var status: String { lastFailure.map { "last banner was not shown (\($0.kind)) at \($0.at.formatted(.iso8601))" } ?? "ok" }
    private func record(_ kind: String?) {
        lock.withLock { failure = kind.map { Failure(at: Date(), kind: $0) } }
        if let kind { log("banner not shown: \(kind)") }
    }

    public static func authorizationStatus() async -> String {
        guard Bundle.main.bundlePath.hasSuffix(".app") else { return "no-bundle" }
        let s = await UNUserNotificationCenter.current().notificationSettings()
        switch s.authorizationStatus {
        case .authorized: return "authorized"; case .denied: return "denied"; case .provisional: return "provisional"
        case .ephemeral: return "ephemeral"; default: return "notDetermined"
        }
    }

    public static func requestAuthorization() async -> Bool {
        guard Bundle.main.bundlePath.hasSuffix(".app") else { return false }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// Several at once may all be due just now, so the banner does not call them late.
    static func title(_ nag: Nag) -> String { nag.collapsedCount > 1 ? "\(nag.collapsedCount) reminders" : nag.title }

    public func deliver(_ nag: Nag) async { _ = await show(nag) }
    /// Banners that are switched off, or impossible here, are not worth another try: the panel and the voice have the reminder.
    public func show(_ nag: Nag) async -> Bool {
        guard usable else { record("no app bundle"); return true }
        let c = UNMutableNotificationContent()
        c.title = Self.title(nag)
        c.body = nag.line
        c.sound = nag.rings || nag.level >= 2 ? .default : nil
        let id = Self.id(nag.taskId)
        // After sleep macOS may have been quicker. Then this one only takes its place, without a second alert.
        if await shownAhead().contains(id) { c.interruptionLevel = .passive; c.sound = nil }
        // The same identifier: it also takes the place of the one that waits.
        let req = UNNotificationRequest(identifier: id, content: c, trigger: nil)
        do {
            try await add(req)
            lock.withLock { _ = planned?.removeValue(forKey: id) }      // nothing waits under it any more
            record(await denied() ? "banners are switched off" : nil)
            return true
        } catch {
            // Only the domain and code: the text of an error may repeat what the banner said.
            let e = error as NSError
            record("\(e.domain) \(e.code)")
            return false
        }
    }

    public func clear(taskId: UUID) async {
        guard usable else { return }
        let id = Self.id(taskId)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
        remove([id]); lock.withLock { _ = planned?.removeValue(forKey: id) }
    }

    public static func pendingAndDelivered() async -> (pending: [String], delivered: [String]) {
        guard Bundle.main.bundlePath.hasSuffix(".app") else { return ([], []) }
        let c = UNUserNotificationCenter.current()
        let p = await c.pendingNotificationRequests().map(\.identifier)
        let d = await c.deliveredNotifications().map { $0.request.identifier }
        return (p, d)
    }
}

/// Test doubles: record instead of showing or speaking.
public final class RecordingSink: NotificationSink, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [Nag] = []
    private var cleared: [UUID] = []
    public init() {}
    private func record(_ nag: Nag) { lock.lock(); log.append(nag); lock.unlock() }
    private func recordClear(_ id: UUID) { lock.lock(); cleared.append(id); lock.unlock() }
    public func deliver(_ nag: Nag) async { record(nag) }
    public func clear(taskId: UUID) async { recordClear(taskId) }
    private var ahead: [Nag] = []
    private func record(plan: [Nag]) { lock.lock(); ahead = plan; lock.unlock() }
    public func plan(_ nags: [Nag]) async { record(plan: nags) }
    /// What would be shown if this process were gone.
    public var planned: [Nag] { lock.lock(); defer { lock.unlock() }; return ahead }
    public var delivered: [Nag] { lock.lock(); defer { lock.unlock() }; return log }
    public var clearedIds: [UUID] { lock.lock(); defer { lock.unlock() }; return cleared }
}

public final class RecordingSpeaker: Speaker, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private let next: Speaker?
    /// `next` also gets every line (the app's test mode uses it to exercise the real speech path without sound).
    public init(next: Speaker? = nil) { self.next = next }
    private func record(_ t: String) { lock.lock(); lines.append(t); lock.unlock() }
    public func say(_ text: String) async { record(text); await next?.say(text) }
    public func stop() async { await next?.stop() }
    public var spoken: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}
