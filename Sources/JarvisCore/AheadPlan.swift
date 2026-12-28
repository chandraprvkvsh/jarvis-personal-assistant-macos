import Foundation

/// Reminders that macOS is given ahead of time, for when Jarvis is closed, crashed or held back at that moment.
///
/// Each comes a grace after its moment. A running Jarvis has said it by then, under the same identifier, which takes the waiting one's place:
/// so nothing is shown twice. Only the first call of a reminder is planned; the nagging needs a running Jarvis.
extension Pipeline {
    /// Longer than a few 15 second checks.
    public static let aheadGrace: TimeInterval = 90
    static let aheadLimit = 40

    /// `firedAt` is when macOS shows it. The wording never changes between two calls, so an unchanged plan is not handed over again.
    /// nil: the store could not be read, and what macOS has must stay.
    public func ahead() async -> [Nag]? {
        let now = clock.now()
        var plan: [Nag] = []
        do {
            let prefs = try await store.preferences()
            for t in try await store.openTasks() {
                guard let s = try await store.state(for: t.id), let next = s.nextFireAt, s.lastNagAt == nil || t.kind == .alarm else { continue }
                var from = max(next, t.snoozedUntil ?? next)
                if from < now, prefs.inQuietHours(now, calendar: resolver.calendar) { from = now }      // held back until the quiet ends
                let at = audible(t, from: from, prefs).addingTimeInterval(Self.aheadGrace)
                guard at > now else { continue }
                plan.append(Nag(taskId: t.id, title: t.title, level: 0, line: aheadLine(t), collapsedCount: 1, firedAt: at, rings: t.kind == .alarm))
            }
        } catch { return nil }
        return Array(plan.sorted { $0.firedAt < $1.firedAt }.prefix(Self.aheadLimit))
    }

    /// The first moment from `from` on at which `tick` would speak: the same rules for quiet hours, a pause and alarms.
    private func audible(_ t: TaskItem, from: Date, _ prefs: Preferences) -> Date {
        let cal = resolver.calendar
        var at = from
        for _ in 0..<3 where prefs.inQuietHours(at, calendar: cal) && !ringsNow(t, now: at) {
            if let p = prefs.pausedUntil, at < p { at = p; continue }
            at = cal.nextDate(after: at, matching: DateComponents(hour: prefs.quietEndHour, minute: prefs.quietEndMinute), matchingPolicy: .nextTime) ?? at
        }
        if at > from, let r = nextRing(t, after: from), r < at { return r }
        return at
    }

    /// It may be read late (the Mac slept), so it names its time and says nothing about now.
    private func aheadLine(_ t: TaskItem) -> String {
        guard let due = t.due else { return "Still on your list." }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz; f.dateFormat = "EEEE, h:mm a"
        return (t.kind == .alarm ? "Set for " : "Due ") + f.string(from: due) + "."
    }
}
