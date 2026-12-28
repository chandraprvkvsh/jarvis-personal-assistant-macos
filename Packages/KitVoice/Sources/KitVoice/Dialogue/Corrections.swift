import Foundation

/// What a slot of an action holds, so that "Friday" lands in the day and "six" in the time.
public enum SlotKind: Equatable, Sendable { case day, time, amount, person, text }

/// A sentence that changes the last action: "no, I meant Friday", "actually six", "not Asha, Anita", "scratch that".
struct Correction: Equatable {
    enum Form: Equatable { case scratch, not, meant, weak }
    var form: Form
    /// The words after the opening, without punctuation around them. In `.not`, both the wrong and the right value.
    var value: [String]
    /// It began with "no", "sorry", "actually" or "scratch that".
    var hasLead: Bool

    /// Forms that cannot be anything but a correction are answered even when nothing fits.
    var isStrong: Bool { form == .scratch || form == .meant }

    private static let leads: Set<String> = ["no", "nope", "sorry", "wait", "actually", "oh"]

    static func parse(_ text: String) -> Correction? {
        let w = text.split(whereSeparator: \.isWhitespace).map { String($0).trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }
        let f = w.map(Words.fold)
        var i = 0, lead = false
        while i < f.count, leads.contains(f[i]) { i += 1; lead = true }
        func starts(_ p: [String]) -> Bool { f[i...].starts(with: p) }
        var form: Form?
        if starts(["scratch", "that"]) {
            i += 2; lead = true; form = .meant
            if i == f.count { return Correction(form: .scratch, value: [], hasLead: true) }
        }
        if starts(["i", "meant"]) || starts(["i", "mean"]) { i += 2; form = .meant }
        else if starts(["not"]) { i += 1; form = .not }
        else if starts(["make", "it"]) || starts(["make", "that"]) { i += 2; form = form ?? .weak }
        else if lead { form = form ?? .weak }
        guard let form, i < w.count else { return nil }
        return Correction(form: form, value: Array(w[i...]), hasLead: lead)
    }

    enum Change: Equatable { case set([String: String]), unclear, none }

    /// Which slots change, given those of the last action. `unclear` = a correction, but not of what.
    func change(slots: [String: SlotKind], values: [String: String]) -> Change {
        switch form {
        case .scratch: return .none
        case .not:
            // The wrong value must be one the action really has.
            let folded = value.map(Words.fold)
            let hits = slots.keys.filter { !Self.words(values[$0]).isEmpty && folded.starts(with: Self.words(values[$0])) }
            guard let slot = hits.max(by: { Self.words(values[$0]).count < Self.words(values[$1]).count }) else { return .none }
            if hits.filter({ Self.words(values[$0]) == Self.words(values[slot]) }).count > 1 { return .unclear }
            var right = Array(value.dropFirst(Self.words(values[slot]).count))
            if right.first.map(Words.fold) == "but" { right.removeFirst() }
            guard !right.isEmpty else { return .none }
            switch slots[slot]! {
            case .person, .text: return right.count <= 8 ? .set([slot: right.joined(separator: " ")]) : .none
            case .day, .time, .amount: return place(SpokenValue.read(right), slots) ?? .unclear
            }
        case .weak:
            return SpokenValue.read(value).flatMap { place($0, slots) } ?? .none
        case .meant:
            if let v = SpokenValue.read(value) { return place(v, slots) ?? .unclear }
            // "I meant to call the bank" is a sentence of its own.
            if Words.fold(value[0]) == "to" || value.count > (hasLead ? 8 : 2) { return .none }
            let names = slots.filter { $0.value == .text || ($0.value == .person && value.count <= 3) }
            guard names.count == 1, let slot = names.first else { return .unclear }
            return slot.value == .text && !hasLead ? .none : .set([slot.key: value.joined(separator: " ")])
        }
    }

    private static func words(_ s: String?) -> [String] { Words.split(s ?? "") }

    /// Nil when the action has no place for the value, `unclear` when it has several.
    private func place(_ v: SpokenValue?, _ slots: [String: SlotKind]) -> Change? {
        guard let v else { return nil }
        var out: [String: String] = [:]
        for part in v.parts {
            let fits = slots.filter { part.kinds.contains($0.value) }
            if fits.isEmpty { return nil }
            guard fits.count == 1 else { return .unclear }
            out[fits.first!.key] = part.text
        }
        return .set(out)
    }
}

/// A value made of day, time or amount words only. One unknown word and it is none: "six people are coming" is not a time.
struct SpokenValue: Equatable {
    struct Part: Equatable { var kinds: [SlotKind]; var text: String }
    var parts: [Part]

    private enum Label { case day, time, number, join }
    private static let days: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "today", "tomorrow", "tonight", "weekend", "week", "month", "next", "this",
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december", "day",
        "first", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth",
    ]
    private static let months: Set<String> = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
    ]
    private static let times: Set<String> = [
        "am", "pm", "a.m", "p.m", "o'clock", "oclock", "noon", "midday", "midnight", "half", "quarter", "past", "morning", "afternoon", "evening", "night",
        "hour", "hours", "minute", "minutes",
    ]
    private static let joins: Set<String> = ["at", "on", "by", "in", "the", "of", "and", "a", "an", "to", "for", "around", "after"]
    private static let money: Set<String> = ["rupee", "rupees", "rs", "dollar", "dollars", "euro", "euros", "pound", "pounds", "hundred", "thousand", "lakh"]

    static func read(_ raw: [String]) -> SpokenValue? {
        let w = raw.map(Words.fold)
        if let amount = amount(raw, w) { return amount }

        var labels = w.map(label)
        guard !labels.contains(where: { $0 == nil }) else { return nil }
        for i in w.indices where labels[i] == .number {
            if (i > 0 && months.contains(w[i - 1])) || (i + 1 < w.count && months.contains(w[i + 1])) { labels[i] = .day }
        }
        var runs: [(day: Bool, from: Int, to: Int)] = []
        for i in w.indices where labels[i] != .join {
            let day = labels[i] == .day
            if let last = runs.last, last.day == day { runs[runs.count - 1].to = i } else { runs.append((day, i, i)) }
        }
        guard !runs.isEmpty, runs.filter(\.day).count <= 1, runs.filter({ !$0.day }).count <= 1 else { return nil }

        var parts: [Part] = []
        for r in runs {
            var from = r.from
            let run = Array(w[r.from...r.to])
            if !r.day {
                // "in two hours", "in an hour"
                if run.contains(where: { ["hour", "hours", "minute", "minutes"].contains($0) }), let i = w[..<from].lastIndex(of: "in"),
                   labels[i..<from].allSatisfy({ $0 == .join }) { from = i }
                if labels[r.from...r.to].allSatisfy({ $0 == .number }) {
                    let isTime = ClockTime.parse(run) != nil, single = run.count == 1 || SpokenNumbers.value(run) != nil
                    let plain = single && !run[0].contains(":")
                    guard isTime || (plain && runs.count == 1) else { return nil }
                    // "six" can be a time or an amount.
                    parts.append(Part(kinds: (isTime ? [.time] : []) + (plain && runs.count == 1 ? [.amount] : []), text: raw[from...r.to].joined(separator: " ")))
                    continue
                }
            }
            parts.append(Part(kinds: [r.day ? .day : .time], text: raw[from...r.to].joined(separator: " ")))
        }
        return SpokenValue(parts: parts)
    }

    private static func label(_ w: String) -> Label? {
        if days.contains(w) { return .day }
        if times.contains(w) { return .time }
        if joins.contains(w) { return .join }
        if SpokenNumbers.isNumberWord(w) { return .number }
        if ["st", "nd", "rd", "th"].contains(String(w.suffix(2))), SpokenNumbers.isDigits(String(w.dropLast(2))) { return .day }
        guard ClockTime.parse([w]) != nil else { return nil }
        return w.contains(":") || w.hasSuffix("m") ? .time : .number
    }

    /// "₹450", "450 rupees", "four hundred".
    private static func amount(_ raw: [String], _ w: [String]) -> SpokenValue? {
        var number = false, currency = false
        for x in w {
            let digits = x.drop { "₹$€£".contains($0) }
            if digits.count < x.count { currency = true }
            if money.contains(x) { currency = true } else if SpokenNumbers.isNumberWord(digits.filter { $0 != "," && $0 != "." }) { number = true } else { return nil }
        }
        return number && currency ? SpokenValue(parts: [Part(kinds: [.amount], text: raw.joined(separator: " "))]) : nil
    }
}
