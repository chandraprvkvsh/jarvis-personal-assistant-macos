import Foundation
import JarvisCore
import JarvisAdvisor

public final class TurnLog: @unchecked Sendable {
    public struct Turn: Equatable, Sendable {
        /// What was taken in, and what Jarvis answered. Both nil for a private turn: its words are not kept.
        public let heard: String?, reply: String?
        /// The kinds of change the turn made or asked about.
        public let did: [String]
        public let spoken: Bool
        /// How sure the recogniser was. nil = typed or unknown.
        public let confidence: Double?
        public let at: Date
        public var isPrivate: Bool { heard == nil }
    }
    public static let fileName = "misheard.jsonl"
    static let keep = 5, maxBytes = 1_000_000
    public static let saved = "Saved what I heard and what I answered, on this Mac only."
    static let nothing = "There is no turn to report yet. Nothing was saved."
    static let privately = "That one was private, so I kept none of its words. Nothing was saved."
    static let failed = "I could not write the report file. Nothing was saved."

    public let path: String
    private let lock = NSLock()
    private var list: [Turn] = []
    public init(dataDir: String) { path = (dataDir as NSString).appendingPathComponent(Self.fileName) }

    /// Oldest first.
    public var turns: [Turn] { lock.withLock { list } }

    /// `private`: health, people close to the user, a secret, or anything else whose words are not to be kept.
    func add(heard: String, reply: String, did: [String], spoken: Bool, confidence: Double?, private hidden: Bool, at: Date) {
        let hide = hidden || Self.hidden(heard) || Self.hidden(reply)
        let t = Turn(heard: hide ? nil : String(heard.prefix(500)), reply: hide ? nil : String(reply.prefix(1000)), did: hide ? [] : did, spoken: spoken, confidence: confidence, at: at)
        lock.withLock { list = Array((list + [t]).suffix(Self.keep)) }
    }
    /// A safety card: nothing of it is kept, and "report that" after it must not take an older turn for this one.
    func addCard(at: Date) { lock.withLock { list = Array((list + [Turn(heard: nil, reply: nil, did: [], spoken: false, confidence: nil, at: at)]).suffix(Self.keep)) } }

    private static func hidden(_ text: String) -> Bool {
        MemoryPolicy.looksSecret(text) || MemoryPolicy.holdsSecret(text) || ["health", "relationship"].contains(Sensitivity.category(of: text, default: "general"))
    }

    private static let asks = Rx(#"^(?:(?:hey |ok |okay )?jarvis[,.]? +)?(?:please )?(?:report (?:that|this)(?: one)?|you (?:heard|got) (?:that|me|it) wrong)(?:,? please)?[.!]?$"#)
    private static let wrong = Rx(#"^(?:(?:hey |ok |okay )?jarvis[,.]? +)?(?:no[,.]? +)?that(?:'s| is| was) (?:wrong|not what i said)[.!]?$"#)
    /// Whole sentences only. `report that`: answered here. `that was wrong`: saved, and then read as before (it may take a note back).
    static func isReport(_ text: String) -> Bool { asks.matches(text.replacingOccurrences(of: "\u{2019}", with: "'")) }
    static func isComplaint(_ text: String) -> Bool { wrong.matches(text.replacingOccurrences(of: "\u{2019}", with: "'")) }

    /// For a complaint, which is answered as well. nil when nothing was kept: beside "Undone" that would read as if the undo had failed.
    func complaint(_ text: String) -> String? { Self.isComplaint(text) && report() == Self.saved ? Self.saved : nil }

    /// Appends the newest turn to the file. Returns what to say.
    func report() -> String {
        guard let t = turns.last else { return Self.nothing }
        guard let heard = t.heard, let reply = t.reply else { return Self.privately }
        var o: [String: Any] = ["at": ISO8601DateFormatter().string(from: t.at), "heard": heard, "reply": reply, "did": t.did, "spoken": t.spoken]
        if let c = t.confidence { o["confidence"] = c }
        guard var line = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return Self.failed }
        line.append(10)
        return lock.withLock { write(line) } ? Self.saved : Self.failed
    }

    /// Owner only, never through a link, and not without end.
    private func write(_ line: Data) -> Bool {
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_uid == getuid(), Int(s.st_size) + line.count <= Self.maxBytes, fchmod(fd, 0o600) == 0 else { return false }
        return line.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) } == line.count
    }
}
