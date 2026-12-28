import Foundation

public enum Quiet {
    /// "HH:MM" -> minutes since midnight, exactly like Python (`partition(":")`, int() on each side, minutes default 0).
    /// nil where Python raises ValueError.
    public static func minutes(_ t: String, minutesOptional: Bool = true) -> Int? {
        let (h, m) = Py.partitionColon(t)
        guard let hh = Py.int(h) else { return nil }
        var mm = 0
        if m.isEmpty && !minutesOptional { return nil }
        if !m.isEmpty { guard let v = Py.int(m) else { return nil }; mm = v }
        return hh * 60 + mm
    }

    /// Is `minutes` (minutes since local midnight) inside [start, end)? A window with start > end crosses midnight;
    /// start == end is the empty window (never quiet). nil when start or end cannot be parsed (Python raises ValueError).
    public static func inQuiet(minutes m: Int, start: String, end: String) -> Bool? {
        guard let a = minutes(start), let b = minutes(end) else { return nil }
        return a <= b ? (a <= m && m < b) : (m >= a || m < b)
    }
}
