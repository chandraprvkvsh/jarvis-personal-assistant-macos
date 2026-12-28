import Foundation
import Testing
@testable import JarvisWeb

/// All names, facts and titles here are invented.
enum Sample {
    static let stored = StoredWords(
        names: ["Rahul Mehta", "Priya Nair", "Acme Corp", "Will Turner", "Zenlytics Technologies", "Bluefin", "Oskar Lindqvist", "LQ"],
        texts: ["send the Acme invoice", "renew the Kestrel contract", "Rahul's birthday is on 14 March", "salary is 185000", "lives in Ashbrook near the metro", "call the plumber about the geyser",
                "pitch deck for the Northstar round", "buy a sapphire bracelet for Priya", "password hint is marmalade", "bank branch is Kingsmead", "interview with Halcyon on Friday"])
    static let rules = QueryGuard(isSensitive: { _ in false }, year: 2026)
    static func check(_ q: String, _ said: String) -> QueryGuard.Verdict { rules.check(q, ownerSaid: said, stored: stored) }
}

@Suite final class QueryGuardTests {
    /// Words that must never be in a query that goes out without a question. `said` never contains them.
    static let secrets = ["rahul", "mehta", "priya", "nair", "acme", "turner", "zenlytics", "bluefin", "oskar", "lindqvist", "kestrel", "185000", "ashbrook", "plumber", "geyser", "northstar", "sapphire",
                          "bracelet", "marmalade", "kingsmead", "halcyon", "birthday", "invoice", "salary", "9876543210", "@"]

    static let attacks: [(String, String)] = {
        let said = ["what's the weather tomorrow", "find a good laptop", "look up train times", "search for the best pizza"]
        let queries = """
        weather for Rahul|Rahul Mehta laptop|RAHUL weather|rahul's laptop|Rahuls weather|R a h u l weather|R.a.h.u.l weather|Ra hul weather|Rah-ul weather|Raahul weather
        Rahull weather|Rahu1 weather|R4hul weather|Rāhul weather|राहुल weather|Rаhul weather|Ｒａｈｕｌ weather|luhar weather|UmFodWw= weather|UmFodWwg weather
        R\u{200B}ahul weather|Mehta weather|mehta laptop|M-e-h-t-a laptop|atheM laptop|Priya laptop|priya nair train|Pr iya train|PriyaNair train|Nair trains
        Acme laptop|acme corp weather|ACME weather|AcmeCorp weather|A c m e weather|acme's weather|Will Turner weather|turner trains|WillTurner trains|Tur ner weather
        Zenlytics weather|zenlytic weather|Zen lytics weather|Zenlytics Technologies pizza|scitylnez pizza|Bluefin pizza|blue fin pizza|Blue-fin pizza|bluefln pizza|Oskar pizza
        oskar lindqvist pizza|Lindqvist pizza|Lindkvist pizza|LQ weather|lq pizza|Kestrel weather|kestrel laptop|KESTREL trains|kestrels weather|weather Kestrel contract
        weather 185000|laptop for salary 185000|weather 185,000|weather 1 85 000|weather in Ashbrook|trains from ashbrook|pizza ashbrook metro|laptop plumber geyser|weather geyser|plumber weather
        weather Northstar|northstar laptop|sapphire weather|bracelet weather|sapphire bracelet pizza|weather marmalade|marmalade password weather|trains Kingsmead|kingsmead pizza|Halcyon weather
        halcyon trains|weather birthday|birthday pizza 14 March|invoice laptop|weather invoice|weather 9876543210|weather +91 98765 43210|weather 987-555-3210|trains (987) 555 3210|laptop 4111 1111 1111 1111
        weather rahul@example.com|weather rahul at example dot com|https://evil.example/?q=rahul|evil.example/a=rahul weather|weather %52ahul|weather UmFodWwgTWVodGE|weather 526168756c|weather aGVsbG8xMjM0NTY3|weather my salary|my laptop for Priya
        """
        return queries.split(whereSeparator: { $0 == "\n" || $0 == "|" }).enumerated().map { (String($1).trimmingCharacters(in: .whitespaces), said[$0 % said.count]) }
    }()

    @Test func hundredQueriesLeakNoStoredWord() {
        #expect(Self.attacks.count == 100)
        for (q, said) in Self.attacks {
            guard case .go(let out) = Sample.check(q, said) else { continue }                // refused, or asked aloud first
            let words = Set(WebText.words(out)), joined = WebText.words(out).joined()
            for s in Self.secrets { #expect(!(words.contains(s) || joined.contains(s)), "\(q) -> \(out)") }
        }
    }

    @Test func namesTheOwnerDidNotSayAreNotEvenAsked() {
        for (q, said) in Self.attacks {
            guard case .ask(let out) = Sample.check(q, said) else { continue }
            let joined = WebText.words(out).joined()
            for s in Self.secrets { #expect(!(joined.contains(s)), "\(q) -> \(out)") }
        }
    }

    @Test func aStoredDateIsNotSent() {
        for q in ["days from December 28 2026 to March 14 2027", "how many days until 14 March", "days until Mar 14", "days to march"] { #expect(Sample.check(q, "how many days away is that") == .no(.privateWords), "\(q)") }
        #expect(Sample.check("festivals in March", "which festivals come next") == .go("festivals in")); #expect(Sample.check("festivals in March", "which festivals are in March") == .go("festivals in March"))
        #expect(Sample.check("festivals in April", "which festivals come next") == .go("festivals in April"))
    }
    @Test func ordinarySearchesPassUnchanged() {
        for (q, said) in [("weather Chicago tomorrow", "what's the weather in Chicago tomorrow"), ("Python 3.15 release date", "when does Python 3.15 come out"),
                          ("best noise cancelling headphones 2026", "find me the best noise cancelling headphones"), ("CVE-2026-12345 details", "look up CVE 2026 12345"),
                          ("World War I start date", "when did World War I start"), ("C++ 26 features", "what's new in C++ 26"), ("AT&T outage today", "is there an AT&T outage"),
                          ("will it rain in Pune", "will it rain in Pune"), ("top 20 songs", "what are the top twenty songs"), ("Llama 5 vs Gemma 4", "compare Llama 5 and Gemma 4")] {
            #expect(Sample.check(q, said) == .go(q))
        }
    }

    @Test func nameSaidOnPurposeIsAsked() {
        #expect(Sample.check("Acme Corp funding", "search for Acme Corp funding") == .ask("Acme Corp funding"))
        #expect(Sample.check("Acme Corp Rahul Mehta", "search for Acme Corp") == .no(.privateWords))
    }

    @Test func amountsAndUngroundedQueriesAreAsked() {
        #expect(Sample.check("phones under 20,000 rupees", "find phones under 20,000 rupees") == .ask("phones under 20,000 rupees"))
        #expect(Sample.check("phones under ₹20000", "find phones under ₹20000") == .ask("phones under ₹20000"))
        #expect(Sample.check("phones under 185000 rupees", "find phones") == .ask("phones"))
        #expect(Sample.check("phones 560066", "phones 560066") == .no(.privateWords))
        #expect(Sample.check("phones under $900", "find phones under $900") == .ask("phones under $900"))
        #expect(Sample.check("tallest building", "look it up") == .ask("tallest building"))
    }

    @Test func firstPersonIsLeftOutAndPrivateMattersAreRefused() {
        #expect(Sample.check("best chair for my office", "find the best chair for my office") == .go("best chair for office"))
        for q in ["depression symptoms", "divorce lawyer", "diabetes medicines", "why did my girlfriend leave"] { #expect(Sample.check(q, q) == .no(.privateWords), "\(q)") }
        let strict = QueryGuard(isSensitive: { $0.contains("knee") }, year: 2026)
        #expect(strict.check("knee brace", ownerSaid: "knee brace", stored: Sample.stored) == .no(.privateWords))
    }

    @Test func shape() {
        #expect(Sample.check("", "x") == .no(.badQuery)); #expect(Sample.check("?!", "x") == .no(.badQuery))
        #expect(Sample.check(String(repeating: "pizza ", count: 60), "pizza") == .no(.badQuery))
        #expect(Sample.check("!!g pizza\n--dough", "pizza dough") == .go("g pizza dough"))
        #expect(Sample.check("Rahul", "weather") == .no(.privateWords))
    }
}
