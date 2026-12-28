import Foundation

/// The kind of thing a reply named. Open on purpose: a router may add its own.
public struct ReferentKind: RawRepresentable, Hashable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let task = ReferentKind(rawValue: "task"), person = ReferentKind(rawValue: "person"), note = ReferentKind(rawValue: "note")
    public static let service = ReferentKind(rawValue: "service"), voice = ReferentKind(rawValue: "voice"), proposal = ReferentKind(rawValue: "proposal")
}

/// Something a reply named. `name` is stored data: it is never parsed.
public struct Referent: Equatable, Sendable {
    public var kind: ReferentKind
    public var id: String
    public var name: String
    public init(_ kind: ReferentKind, id: String, name: String) { self.kind = kind; self.id = id; self.name = name }
}

/// How the user pointed at something. Rules on whole phrases, no guessing.
struct Reference: Equatable {
    enum Which: Equatable { case that, other, both, last, ordinal(Int) }
    var which: Which
    /// "that person", "the second task".
    var kind: ReferentKind?

    private static let anyNoun: Set<String> = ["one", "item"]
    private static let nouns: [String: ReferentKind] = [
        "task": .task, "reminder": .task, "person": .person, "note": .note, "service": .service, "voice": .voice,
        "proposal": .proposal,
    ]
    private static let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"]
    /// What may follow a bare "it", "that" or "the first" that stands for an item.
    private static let after: Set<String> = ["to", "for", "till", "until", "by", "at", "on", "off", "from", "again", "please", "now", "done", "instead", "back", "as", "before", "after"]
    /// "Remind me that ...", "I think that ...", "note that ...": a sentence follows, not an item.
    private static let opensSentence: Set<String> = [
        "me", "him", "her", "them", "us", "you", "note", "remember", "say", "said", "tell", "told", "think", "know", "hope", "log", "write", "so", "is", "was", "after", "before",
    ]
    private static let dates: Set<String> = ["on", "by", "until", "till", "from", "since", "for", "before", "after"]

    /// Every reference in the text, in order.
    static func all(in text: String) -> [Reference] {
        let w = Words.split(text)
        var found: [Reference] = [], i = 0
        while i < w.count {
            if let (r, n) = reference(w, i) { found.append(r); i += n } else { i += 1 }
        }
        return found
    }

    private static func isNoun(_ w: String) -> Bool { anyNoun.contains(w) || nouns[w] != nil }

    private static func ordinal(_ w: String) -> Which? {
        if w == "last" { return .last }
        if let i = ordinals.firstIndex(of: w) { return .ordinal(i + 1) }
        guard w.count > 2, ["st", "nd", "rd", "th"].contains(String(w.suffix(2))), let n = Int(w.dropLast(2)), n > 0 else { return nil }
        return .ordinal(n)
    }

    /// A reference that starts at word `i`, and its length.
    private static func reference(_ w: [String], _ i: Int) -> (Reference, Int)? {
        let previous = i > 0 ? w[i - 1] : nil
        func word(_ k: Int) -> String? { i + k < w.count ? w[i + k] : nil }
        /// The phrase of `n` words ends the sentence or is followed by a word that goes with an item.
        func closed(_ n: Int) -> Bool { word(n).map(after.contains) ?? true }
        let whole = i == 0

        switch w[i] {
        case "both":
            let n = (word(1) == "of" && ["them", "those", "these"].contains(word(2) ?? "")) ? 3 : 1
            return closed(n) ? (Reference(which: .both), n) : nil
        case "number":
            guard let n = word(1).flatMap({ SpokenNumbers.value([$0]) }), n > 0, closed(2) else { return nil }
            return (Reference(which: .ordinal(n)), 2)
        case "that", "this", "it":
            if w[i] != "it", let noun = word(1), isNoun(noun), closed(2) { return (Reference(which: .that, kind: nouns[noun]), 2) }
            if whole { return w.count == 1 ? (Reference(which: .that), 1) : nil }
            guard closed(1), !opensSentence.contains(previous!) || (word(1) == nil && w[i] != "it") else { return nil }
            return (Reference(which: .that), 1)
        default: break
        }

        // "the second one", "second one", "the other task", "the second" (alone, or before "to Friday").
        let k = w[i] == "the" ? 1 : 0
        guard let head = word(k) else { return nil }
        let which: Which
        if head == "other", k == 1 { which = .other } else if let o = ordinal(head) { which = o } else { return nil }
        if let noun = word(k + 1), isNoun(noun) { return closed(k + 2) ? (Reference(which: which, kind: nouns[noun]), k + 2) : nil }
        if whole, w.count == k + 1 { return (Reference(which: which), k + 1) }
        guard k == 1, !whole, closed(2), !dates.contains(previous!) else { return nil }
        return (Reference(which: which), 2)
    }
}
