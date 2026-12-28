import Foundation

public enum DigestDelivery {
    public static let kind = ProactiveData.Delivery.KIND
    public static let replacedKinds = ProactiveData.Delivery.REPLACED_KINDS

    /// One announcement row per local day: this key is what makes delivery idempotent across restarts.
    public static func key(now: Double, tz: TimeZone) -> String { "\(kind):\(Policy.localDay(now, tz))" }

    /// Is the local time at or after `digestTime` ("HH:MM")? nil where Python raises ValueError.
    public static func isDue(now: Double, tz: TimeZone, digestTime: String) -> Bool? {
        guard let t = Quiet.minutes(digestTime, minutesOptional: false) else { return nil }  // is_due has no `or 0`: "08" raises
        let p = LocalTime.parts(now, tz)
        return p.hour * 60 + p.minute >= t
    }

    /// Next local midnight: after that the digest is stale and is never spoken.
    public static func endOfDay(now: Double, tz: TimeZone) -> Double { LocalTime.nextMidnight(now, tz) }

    /// The announcer payload of the digest's candidate: the day, the word count and the ritual prompt ids to mark as shown once delivered.
    public static func payload(_ d: Digest) -> JSON {
        .object([("day", .string(d.day)), ("words", .int(d.wordCount)), ("rituals", .array(d.ritualIds.map { .string($0) }))])
    }
}
