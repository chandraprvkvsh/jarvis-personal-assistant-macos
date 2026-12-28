import Foundation
import Testing
@testable import KitAdvice

@Suite("regex cost (ReDoS)")
struct ReDoSTests {
    static let limit: Double = 5.0      // seconds, for the sweep over every pattern
    static let hotLimit: Double = 2.0

    final class Spent: @unchecked Sendable { var seconds = 0.0 }
    /// CPU time of the calling thread.
    static func cpu() -> Double { var t = timespec(); clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t); return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }
    /// Run `body` on a worker thread; false when it used more than `limit` seconds of CPU time. Waiting for a busy Mac costs nothing.
    /// The long wall clock deadline is only there so that a hang fails the test (the thread is left to die with the process).
    static func finishes(within limit: Double, _ body: @escaping @Sendable () -> Void) -> Bool {
        let done = DispatchSemaphore(value: 0), spent = Spent()
        let t = Thread { let start = cpu(); body(); spent.seconds = cpu() - start; done.signal() }
        t.stackSize = 16 << 20
        t.start()
        return done.wait(timeout: .now() + max(limit * 20, 60)) == .success && spent.seconds <= limit
    }

    static func unit(_ u: String, _ n: Int) -> String { String(String(repeating: u, count: n / max(u.count, 1) + 1).prefix(n)) }

    static let units = [" ", "1", "a", "i ", "this morning ", ", ", "and ", "likh ", "a ", "x-", ".", "\n", "(", "[", "&", "*", "_", "\u{0301}", "1 ", "a.", "0 "]

    @Test func hotPatternsFromTheLinuxFuzz() {
        typealias I = RuleData.Intent
        let hot: [(String, Pat, [String])] = [
            ("Intent._PAST", I._PAST, ["this morning ", "i "]),
            ("Intent._HI_WHEN", I._HI_WHEN, ["1", "1 "]),
            ("LogIntent._HINGLISH_TAIL", RuleData.LogIntent._HINGLISH_TAIL, [" ", ","]),
            ("LogIntent._DURATION", RuleData.LogIntent._DURATION, ["1", "1 "]),
            ("Intent._TITLE_PARTICLE", I._TITLE_PARTICLE, [" ", "a "]),
            ("Router._DAY_TAIL", RuleData.Router._DAY_TAIL, [" ", "by "]),
            ("Router._TIME_TAIL", RuleData.Router._TIME_TAIL, [" ", "at "]),
            ("Router._ORD_TAIL", RuleData.Router._ORD_TAIL, [" ", "on "]),
            ("Grounding._K", RuleData.Grounding._K, ["1", "1 "]),
            ("Advise._SPACE_BEFORE_PUNCT", RuleData.Advise._SPACE_BEFORE_PUNCT, [" ", "a "]),
            ("Advise._EMPHASIS", RuleData.Advise._EMPHASIS, ["*", "_", "`", "*a"]),
        ]
        for (name, pat, units) in hot {
            let rx = Rx(pat)
            for u in units {
                let s = Self.unit(u, 50_000)
                let ok = Self.finishes(within: Self.hotLimit) { _ = rx.search(s); _ = rx.sub(s, with: ""); _ = rx.split(s) }
                #expect(ok, Comment(rawValue: "\(name) on 50k of \(u.debugDescription) took over \(Self.hotLimit) s"))
                if !ok { return }
            }
        }
    }

    @Test func theLimitCountsWorkNotWaiting() {
        #expect(Self.finishes(within: 0.5) { Thread.sleep(forTimeInterval: 1) })
        #expect(!Self.finishes(within: 0.1) { let start = Self.cpu(); while Self.cpu() - start < 0.3 {} })
    }

    @Test func claimPatternsOnHostileText() {
        for u in ["i ", "I have just ", "we ", "has been ", "has been successfully ", "reminder ", "reminder now ", "is now just ", "maine ", "I just ", "done "] {
            let s = Self.unit(u, 20_000)
            let ok = Self.finishes(within: Self.limit) { _ = ClaimLint.claims(s) }
            #expect(ok, Comment(rawValue: "ClaimLint on 20k of \(u.debugDescription) took over \(Self.limit) s"))
            if !ok { return }
        }
    }

    @Test func entryPointsOnHostileText() {
        let clf = IntentClassifier(router: nil, clock: { WallClock(isoLocal: "2026-12-22T10:00:00")! })
        for u in [" ", "1", "i ", "this morning ", ", ", "and ", "likh ", "\u{0301}", "a "] {
            let s = Self.unit(u, 8_192)   // the turn cap
            let big = Self.unit(u, 50_000)
            let ok = Self.finishes(within: 30) {
                _ = clf.decideRules(s)
                _ = clf.decideRules(big)
                _ = LogIntent.body(s)
                _ = Crisis.isCrisis(s); _ = Crisis.isCrisis(big)
                _ = HealthGate.localOutputHit(s); _ = HealthGate.healthFlavoured(s); _ = HealthGate.replyFlavoured(big)
                _ = AnswerChecks.sanitize(s, voice: false); _ = AnswerChecks.sanitize(s, voice: true)
                let g = StreamGate()
                _ = g.feed(big, now: 0); _ = g.finish()
            }
            #expect(ok, Comment(rawValue: "entry points on \(u.debugDescription) did not finish in time"))
            if !ok { return }
        }
    }

    @Test func everyGeneratedPatternIsLinearOnHostileText() {
        let all = RuleData.allPatterns
        #expect(all.count > 150)
        let rxs = all.map { ($0.0, Rx($0.1)) }
        var slow: [String] = []
        for (name, rx) in rxs {
            for u in Self.units {
                let s = Self.unit(u, 20_000)
                let t0 = Date()
                let ok = Self.finishes(within: Self.limit) { _ = rx.search(s) }
                if !ok { slow.append("\(name) on \(u.debugDescription)"); break }
                _ = t0
            }
            if !slow.isEmpty { break }  // a runaway thread is still burning CPU: stop, report
        }
        #expect(slow.isEmpty, Comment(rawValue: "super-linear patterns (over \(Self.limit) s on 20k hostile characters): \(slow)"))
    }

    @Test func pythonSemanticsAreKept() {
        // \s covers U+001C..U+001F, \b and \w ignore combining marks and format characters, re.I folds dotless i
        #expect(Rx("a\\sb").search("a\u{1F}b") != nil)
        #expect(Rx("die\\b").search("die\u{0301}") != nil)
        #expect(Rx("die\\b").search("die\u{2063}") != nil)
        #expect(Rx("\\bdie").search("\u{0301}die") != nil)
        #expect(Rx("die\\b").search("diet") == nil)
        #expect(Rx("[^\\W\\d_]+").search("ab1")?.text == "ab")
        #expect(Rx("d[i1]e", ci: true).search("D\u{0131}E") != nil)
        #expect(Rx("kill", ci: true).search("\u{212A}ill") != nil)
        let huge = "Stop taking your meds &#" + String(repeating: "1", count: 5000)
        #expect(HealthGate.localOutputHit(huge) == "medicine_change")
        #expect(HealthGate.displayForms("&#" + String(repeating: "9", count: 5000)) == ["&#" + String(repeating: "9", count: 5000), "\u{FFFD}"])
    }
}
