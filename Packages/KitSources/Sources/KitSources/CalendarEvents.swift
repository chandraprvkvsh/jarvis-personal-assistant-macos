import Foundation

public struct ICSFile {
    public var name: String
    public var category: String
    public var data: Data
    public init(name: String, category: String = "general", data: Data) { self.name = name; self.category = category; self.data = data }
}

public struct CalendarEvent: Equatable {
    public var uid: String
    public var title: String
    /// seconds since 1970-01-01T00:00:00Z of the start (int(start.timestamp()))
    public var startTimestamp: Int
    /// the start's wall clock in the event's own zone, "YYYY-MM-DDTHH:MM:SS"
    public var startWall: String
    public var durationSeconds: Int
    public var allDay: Bool
    public var category: String
    public var calendar: String
    public var text: String
}

/// The context-pack item shape: {id, text, category, ts}.
public struct CalendarItem: Equatable {
    public var id: String
    public var text: String
    public var category: String
    public var ts: Int
}

public struct CalendarResult {
    public var events: [CalendarEvent]
    public var errors: [String]
    public var skippedEvents: Int
    public var files: Int
    public var items: [CalendarItem] { events.map(CalendarSources.item) }
}

public enum Zones {
    static func zone(named raw: String) throws -> Zone? {
        if raw.unicodeScalars.contains("\u{0}") || raw.isEmpty { return nil }
        // zoneinfo refuses a key that is absolute or not already normalised (os.path.normpath(key) != key): ValueError
        if Py.split(raw, sep: "/").contains(where: { $0 == "" || $0 == "." || $0 == ".." }) { return nil }
        if raw.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.utf8.count > 255 }) { throw PythonCrash(kind: "OSError") }
        guard ZoneNames.valid.contains(raw), let tz = TimeZone(identifier: raw) else { return nil }
        return Zone(key: "tz:" + raw, tz: tz)
    }

    static func owner(_ tz: TimeZone) -> Zone { Zone(key: "tz:" + tz.identifier, tz: tz) }
}

public enum CalendarSources {
    static let tzidPrefix = Rx("^/(?:[^/]+/[^/]+/)?")

    // MARK: file -> parsed calendar
    /// CalendarSource._read after the bytes are in memory: size, UTF-8 (a leading BOM is dropped), then the strict parse.
    public static func decode(_ data: Data) throws -> ParsedCalendar {
        if data.count > ICSLimits.maxFileBytes { throw ICSError("is larger than 2 MB") }
        var bytes = [UInt8](data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        guard let text = String(validatingUTF8Bytes: bytes) else { throw ICSError("is not UTF-8 text") }
        return try ICS.parse(text)
    }

    public static func events(files: [ICSFile], now: Int, ownerTZ: TimeZone, days: Int = ICSLimits.windowDays, timeBudget: Double = ICSLimits.timeBudget,
                              clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) throws -> CalendarResult {
        let budget = Budget(deadline: clock() + timeBudget, budget: timeBudget, clock: clock)
        let window = min(max(1, days), ICSLimits.windowDays)
        let nowU = now + Naive.daysTo1970 * 86_400  // naive epoch
        let owner = Zones.owner(ownerTZ)
        var errors: [String] = []
        var skipped = 0, fileCount = 0
        var used = files
        if used.count > ICSLimits.maxFiles {
            errors.append("more than \(ICSLimits.maxFiles) calendar files: only the first \(ICSLimits.maxFiles) are read")
            used = Array(used.prefix(ICSLimits.maxFiles))
        }
        var out: [Wrapped] = []
        for f in used {
            let parsed: ParsedCalendar
            do { parsed = try decode(f.data) } catch let e as ICSError {
                errors.append("\(f.name): \(Py.prefix(Py.flat(e.message), 160))")
                continue
            }
            fileCount += 1
            budget.steps = 0
            do {
                out += try expandFile(parsed.events, fname: f.name, cat: f.category, now: nowU, windowSeconds: window * 86_400, owner: owner, skipped: &skipped, budget: budget)
            } catch let e as OverBudget {  // what was expanded so far is kept; the status says it is partial
                out += e.partial
                errors.append("\(f.name): \(e.reason): partial results")
                if e.reason.hasPrefix("took") { break }
            }
        }
        let sorted = Py.stableSorted(out) { a, b in
            if !ZDT.eq(a.start, b.start) { return ZDT.lt(a.start, b.start) }
            return Py.less(a.ev.title, b.ev.title)
        }
        return CalendarResult(events: sorted.prefix(ICSLimits.maxItems).map { $0.ev }, errors: errors, skippedEvents: skipped, files: fileCount)
    }

    // MARK: expansion
    fileprivate struct Wrapped { let ev: CalendarEvent; let start: ZDT }

    /// `_OverBudget`: the step cap or the time budget ran out; `partial` is what was expanded before.
    fileprivate struct OverBudget: Error { var partial: [Wrapped]; var reason: String }

    /// `_tick`: one recurrence step, bounded per file and by the per-call time budget.
    fileprivate final class Budget {
        var steps = 0
        let deadline: Double, budget: Double, clock: () -> Double
        init(deadline: Double, budget: Double, clock: @escaping () -> Double) { self.deadline = deadline; self.budget = budget; self.clock = clock }
        func tick() throws {
            steps += 1
            if steps > ICSLimits.maxFileSteps { throw OverBudget(partial: [], reason: "more than \(ICSLimits.maxFileSteps) recurrence steps") }
            if steps % 256 == 0 && clock() > deadline { throw OverBudget(partial: [], reason: "took longer than \(Py.formatG(budget)) s to expand") }
        }
    }

    private enum Key: Hashable { case day(Int), instant(Int) }

    private static func zone(_ kind: When.Kind, _ owner: Zone) throws -> Zone? {
        switch kind {
        case .utc: return .utc
        case .floating: return owner
        case let .tzid(raw):
            let name = Py.strip(raw)
            return try Zones.zone(named: tzidPrefix.sub(name, with: "", count: 1))
        }
    }

    /// (naive wall time, zone), or nil for an unknown zone. `all-day` values count as floating (the user's zone).
    private static func localize(_ w: When, _ owner: Zone) throws -> (Naive, Zone)? {
        switch w {
        case let .date(n): return (n, owner)
        case let .dateTime(n, k): return try zone(k, owner).map { (n, $0) }
        }
    }

    private static func instantKey(_ w: When, _ owner: Zone) throws -> Key? {
        guard let (n, z) = try localize(w, owner) else { return nil }
        if case .date = w { return .day(n.days) }
        return .instant(try ZDT(wall: n, zone: z).utcChecked())
    }

    private static func expandFile(_ vevents: [VEvent], fname: String, cat: String, now: Int, windowSeconds: Int, owner: Zone, skipped: inout Int, budget: Budget) throws -> [Wrapped] {
        var overrides: [String: Set<Key>] = [:]
        for ev in vevents {
            if let rid = ev.one("RECURRENCE-ID"), let uid = ev.one("UID") {
                let w = try ICS.parseWhen(rid.value, rid.params)
                if let k = try instantKey(w, owner) { overrides[uid.value, default: []].insert(k) }
            }
        }
        var out: [Wrapped] = []
        for ev in vevents {
            let got: [Wrapped]?
            do { got = try expandEvent(ev, fname: fname, cat: cat, now: now, end: now + windowSeconds, owner: owner, overrides: overrides, budget: budget) } catch let e as OverBudget {
                throw OverBudget(partial: out + e.partial, reason: e.reason)
            }
            guard let got else { skipped += 1; continue }
            out += got
        }
        return out
    }

    static func textOf(_ v: String, _ limit: Int) -> String {
        var s = v
        for (a, b) in [("\\n", " "), ("\\N", " "), ("\\,", ","), ("\\;", ";"), ("\\\\", "\\")] { s = Py.replace(s, a, b) }
        return Py.prefix(Py.flat(ICS.ctrl.sub(s, with: " ")), limit)
    }

    private static func expandEvent(_ ev: VEvent, fname: String, cat: String, now: Int, end: Int, owner: Zone, overrides: [String: Set<Key>], budget: Budget) throws -> [Wrapped]? {
        if Py.strip(ev.one("STATUS")?.value ?? "").uppercased() == "CANCELLED" { return [] }
        let ds = ev.one("DTSTART")!
        let w = try ICS.parseWhen(ds.value, ds.params)
        guard let (start, zone) = try localize(w, owner) else { return nil }
        var allDay = false
        if case .date = w { allDay = true }
        let startZ = ZDT(wall: start, zone: zone)
        var dur: Int
        if let d = ev.one("DURATION") {
            dur = try ICS.parseDuration(d.value)
        } else if let e = ev.one("DTEND") {
            let ew = try ICS.parseWhen(e.value, e.params)
            guard let (en, ez) = try localize(ew, owner) else { return nil }
            dur = ZDT.diff(ZDT(wall: en, zone: ez), startZ)
            if dur < 0 || dur > 366 * 86_400 { return nil }
        } else {
            dur = allDay ? 86_400 : 0
        }
        let uid = Py.strip(ev.one("UID")?.value ?? "")
        let title = { () -> String in let t = textOf(ev.one("SUMMARY")?.value ?? "(no title)", ICSLimits.titleChars); return t.isEmpty ? "(no title)" : t }()
        let isOverride = ev.one("RECURRENCE-ID") != nil
        var excluded: Set<Key> = isOverride ? [] : (overrides[uid] ?? [])
        for p in ev.props["EXDATE"] ?? [] {
            for x in Py.split(p.value, sep: ",") {
                if let k = try instantKey(try ICS.parseWhen(x, p.params), owner) { excluded.insert(k) }
            }
        }

        var rule: [String: String]?
        if let rr = ev.one("RRULE"), !isOverride { rule = try ICS.parseRRule(rr.value) }
        if let r = rule, ["SECONDLY", "MINUTELY", "HOURLY"].contains(r["FREQ"]!) || !Set(r.keys).isSubset(of: supported) { rule = nil }
        // skip_to = (now - dur - 1 day).astimezone(zone).replace(tzinfo=None)
        let skipTo = try ZDT.fromUTC(now - dur - 86_400, zone).wall
        var untilInstant: Int?
        var untilDay: Int?
        if let r = rule, let u = r["UNTIL"] {
            let uw = try ICS.parseWhen(u, [:])
            switch uw {
            case let .date(n): untilDay = n.days
            case .dateTime:
                let (un, uz) = try localize(uw, owner) ?? (uw.naive, zone)
                untilInstant = try ZDT(wall: un, zone: uz).utcChecked()
            }
        }
        let count: Int? = rule.flatMap { $0["COUNT"] }.flatMap { Py.intFromDigits($0.unicodeScalars) }
        let endZ = ZDT(wall: Naive(s: max(0, min(Naive.maxS, end))), zone: .utc)
        let nowZ = ZDT(wall: Naive(s: max(0, min(Naive.maxS, now))), zone: .utc)
        let durStep = max(dur, 1)

        var out: [Wrapped] = []
        var n = 0
        let body: (Naive) throws -> Bool = { c in
            n += 1
            if let count, n > count { return false }
            let at = ZDT(wall: c, zone: zone)
            if let ui = untilInstant, try at.utcChecked() > ui { return false }
            if let ud = untilDay, c.days > ud { return false }
            if !ZDT.lt(at, endZ) { return false }
            let key: Key = allDay ? .day(c.days) : .instant(try at.utcChecked())
            if excluded.contains(key) { return true }
            let after = try at.adding(durStep)
            if !ZDT.lt(nowZ, after) { return true }  // at + max(dur, 1 s) <= now
            out.append(Wrapped(ev: try makeEvent(uid: uid, title: title, at: at, dur: dur, allDay: allDay, cat: cat, fname: fname, owner: owner), start: at))
            return out.count < ICSLimits.maxPerEvent
        }
        do {
            if let r = rule { try candidates(start: start, rule: r, skipTo: skipTo, budget.tick, body) } else { _ = try body(start) }
        } catch let e as OverBudget { throw OverBudget(partial: out, reason: e.reason) }
        return out
    }

    static let supported: Set<String> = ["FREQ", "INTERVAL", "COUNT", "UNTIL", "BYDAY", "BYMONTHDAY", "BYMONTH", "WKST"]

    // MARK: _candidates
    private static func floorDiv(_ a: Int, _ b: Int) -> Int { a >= 0 ? a / b : -((-a + b - 1) / b) }

    private static func monthrangeLast(_ y: Int, _ m: Int) -> Int { Naive.daysIn(y, m) }

    private static func weekday(_ y: Int, _ m: Int, _ d: Int) -> Int { ((Naive.daysFromCivil(y, m, d) + 3) % 7 + 7) % 7 }

    private static func dateOK(_ y: Int) throws { if !(1...9999).contains(y) { throw PythonCrash(kind: "ValueError") } }

    /// Naive wall-clock instants of the rule in order, from `start`; `body` returns false to stop (the Python generator's consumer breaking).
    private static func candidates(start: Naive, rule: [String: String], skipTo: Naive, _ tick: () throws -> Void, _ body: (Naive) throws -> Bool) throws {
        let freq = rule["FREQ"]!
        let interval = Py.intFromDigits((rule["INTERVAL"] ?? "1").unicodeScalars) ?? 1
        let t = start.timeOfDay
        var days: [(n: String?, wd: Int)] = []
        let dayIndex = ["MO": 0, "TU": 1, "WE": 2, "TH": 3, "FR": 4, "SA": 5, "SU": 6]
        if let by = rule["BYDAY"] {
            for part in Py.split(by, sep: ",") {
                if let bm = ICS.bydayRe.match(part) { days.append((bm.group(1), dayIndex[bm.group(2)!]!)) }
            }
        }
        let mdays = rule["BYMONTHDAY"].map { Py.split($0, sep: ",").map { Py.int($0)! } } ?? []
        let months = rule["BYMONTH"].map { Py.split($0, sep: ",").map { Py.int($0)! } } ?? []
        let jump = rule["COUNT"] == nil && skipTo > start
        let wdSet = Set(days.map { $0.wd })

        if freq == "DAILY" {
            let k = jump ? max(0, floorDiv(floorDiv(skipTo.s - start.s, 86_400), interval) - 1) : 0
            for i in k..<(k + ICSLimits.maxSteps) {
                try tick()
                let d = try start.adding(i * interval * 86_400)
                if (months.isEmpty || months.contains(d.month)) && (days.isEmpty || wdSet.contains(d.weekday)) {
                    if !(try body(d)) { return }
                }
            }
        } else if freq == "WEEKLY" {
            let wds = wdSet.isEmpty ? [start.weekday] : wdSet.sorted()
            let week0 = try start.midnight.adding(-start.weekday * 86_400)
            let k = jump ? max(0, floorDiv(floorDiv(skipTo.s - start.s, 86_400), 7 * interval) - 1) : 0
            for i in k..<(k + ICSLimits.maxSteps) {
                try tick()
                let base = try week0.adding(i * interval * 7 * 86_400)
                for wd in wds {
                    let d = try base.adding(wd * 86_400).adding(t)
                    if d >= start && (months.isEmpty || months.contains(d.month)) {
                        if !(try body(d)) { return }
                    }
                }
            }
        } else if freq == "MONTHLY" || freq == "YEARLY" {
            let step = freq == "MONTHLY" ? interval : 12 * interval
            let span = (skipTo.year - start.year) * 12 + skipTo.month - start.month
            let k = jump ? max(0, floorDiv(span, step) - 1) : 0
            for i in k..<(k + ICSLimits.maxSteps) {
                try tick()
                let tot = start.year * 12 + (start.month - 1) + i * step
                let (y, m) = (floorDiv(tot, 12), tot - floorDiv(tot, 12) * 12 + 1)
                let monthList: [(Int, Int)] = (freq == "YEARLY" && !months.isEmpty) ? months.sorted().map { (y, $0) } : [(y, m)]
                for (yy, mm) in monthList {
                    if !months.isEmpty && !months.contains(mm) { continue }
                    let last = monthrangeLast(yy, mm)
                    var found = Set<Int>()
                    for md in mdays {
                        let dd = md > 0 ? md : last + 1 + md
                        if (1...last).contains(dd) { found.insert(dd) }
                    }
                    for (n, wd) in days {
                        if let n, !n.isEmpty {
                            try dateOK(yy)  // _nth_weekday builds every date of the month first
                            let all = (1...last).filter { weekday(yy, mm, $0) == wd }
                            let nn = Py.int(n)!
                            if nn != 0 {
                                let idx = nn > 0 ? nn - 1 : nn
                                if -all.count <= idx && idx < all.count { let v = all[idx < 0 ? all.count + idx : idx]; if v != 0 { found.insert(v) } }
                            }
                        } else {
                            try dateOK(yy)
                            for d in 1...last where weekday(yy, mm, d) == wd { found.insert(d) }
                        }
                    }
                    if mdays.isEmpty && days.isEmpty && start.day <= last { found.insert(start.day) }
                    for dd in found.sorted() {
                        let cand = try Naive.combine(yy, mm, dd, timeOfDay: t)
                        if cand >= start { if !(try body(cand)) { return } }
                    }
                }
            }
        }
    }

    // MARK: formatting
    static let dayNames = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    static let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func durWords(_ td: Int, _ allDay: Bool) -> String {
        if allDay {
            let n = max(1, td / 86_400)
            return n == 1 ? "all day" : "\(n) days"
        }
        let mins = td / 60
        if mins <= 0 { return "no set length" }
        let (h, m) = (mins / 60, mins % 60)
        if h >= 24 { return "\(h / 24) days" + (h % 24 != 0 ? " \(h % 24) h" : "") }
        return [h != 0 ? "\(h) h" : "", m != 0 ? "\(m) min" : ""].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }

    private static func makeEvent(uid: String, title: String, at: ZDT, dur: Int, allDay: Bool, cat: String, fname: String, owner: Zone) throws -> CalendarEvent {
        // Python: start.astimezone(tz) returns the datetime itself when tz is its own tzinfo (no round trip through UTC, so a
        // wall time inside a DST gap keeps its wall clock)
        let local = at.zone.key == owner.key ? at : try ZDT.fromUTC(try at.utcChecked(), owner)
        let d = local.wall.date
        var when = "\(dayNames[local.wall.weekday]) \(two(d.d)) \(monthNames[d.m - 1])"
        if !allDay { when += " \(two(local.wall.timeOfDay / 3600)):\(two(local.wall.timeOfDay / 60 % 60))" }
        let aw = at.wall.date
        let wall = "\(String(format: "%04d", aw.y))-\(two(aw.m))-\(two(aw.d))T\(two(at.wall.timeOfDay / 3600)):\(two(at.wall.timeOfDay / 60 % 60)):\(two(at.wall.timeOfDay % 60))"
        return CalendarEvent(uid: uid, title: title, startTimestamp: at.utcRaw - Naive.daysTo1970 * 86_400, startWall: wall, durationSeconds: dur, allDay: allDay,
                             category: cat, calendar: fname, text: "Calendar: \(title), \(when), \(durWords(dur, allDay))")
    }

    // MARK: items
    /// {"id": "cal:<10 hex of sha256(calendar|uid)>:<start ts>", "text", "category", "ts"}
    public static func item(_ e: CalendarEvent) -> CalendarItem {
        let ref = String(SHA256.hex("\(e.calendar)|\(e.uid)").prefix(10))
        return CalendarItem(id: "cal:\(ref):\(e.startTimestamp)", text: e.text, category: e.category, ts: e.startTimestamp)
    }
}
