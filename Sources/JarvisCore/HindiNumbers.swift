import Foundation

/// Hindi amounts in digits: "barah sau" is 1200, "dedh sau rupaye" is 150, "do hazaar paanch sau" is 2500. Only next to a hundred, a thousand,
/// a lakh or the word rupees: "do" alone is mostly "give", and "saath" is "with".
public enum HindiNumbers {
    private static let units: [String: Double] = ["ek": 1, "dedh": 1.5, "ded": 1.5, "do": 2, "dhai": 2.5, "dhaai": 2.5, "adhai": 2.5, "teen": 3, "tin": 3, "char": 4, "chaar": 4, "paanch": 5, "panch": 5, "che": 6, "chhe": 6, "chhah": 6, "chah": 6,
        "saat": 7, "aath": 8, "nau": 9, "das": 10, "dus": 10, "gyarah": 11, "gyaarah": 11, "barah": 12, "baarah": 12, "terah": 13, "chaudah": 14, "pandrah": 15, "pandreh": 15, "solah": 16, "satrah": 17,
        "atharah": 18, "athaarah": 18, "unnees": 19, "unnis": 19, "bees": 20, "ikkees": 21, "ikkis": 21, "bais": 22, "baees": 22, "teis": 23, "teyis": 23, "chaubees": 24, "chaubis": 24, "pachees": 25,
        "pachis": 25, "pacchis": 25, "chhabbees": 26, "chhabbis": 26, "chabbis": 26, "sattais": 27, "sattaees": 27, "atthais": 28, "atthaees": 28, "untees": 29, "untis": 29, "tees": 30, "ikattis": 31,
        "ikattees": 31, "battis": 32, "battees": 32, "taintis": 33, "taintees": 33, "chauntis": 34, "chauntees": 34, "paintees": 35, "paintis": 35, "chhattis": 36, "chhattees": 36, "chattis": 36,
        "saintis": 37, "saintees": 37, "adtis": 38, "adtees": 38, "untalis": 39, "untalees": 39, "chalis": 40, "chalees": 40, "chaalees": 40, "chaalis": 40, "iktalis": 41, "iktalees": 41, "bayalis": 42,
        "bayalees": 42, "taintalis": 43, "taintalees": 43, "chauvalis": 44, "chavalis": 44, "paintalis": 45, "paintalees": 45, "chhiyalis": 46, "chiyalis": 46, "saintalis": 47, "saintalees": 47,
        "adtalis": 48, "adtalees": 48, "unchaas": 49, "unchas": 49, "pachaas": 50, "pachas": 50, "ikyavan": 51, "ikyaavan": 51, "bavan": 52, "baavan": 52, "tirepan": 53, "tirpan": 53, "chauvan": 54,
        "chavvan": 54, "pachpan": 55, "chhappan": 56, "chappan": 56, "sattavan": 57, "atthavan": 58, "unsath": 59, "saath": 60, "iksath": 61, "basath": 62, "tirsath": 63, "tiresath": 63, "chausath": 64,
        "painsath": 65, "chhiyasath": 66, "sadsath": 67, "adsath": 68, "unhattar": 69, "sattar": 70, "ikhattar": 71, "bahattar": 72, "tihattar": 73, "chauhattar": 74, "pachhattar": 75, "pachattar": 75,
        "pichattar": 75, "chhihattar": 76, "satattar": 77, "athattar": 78, "unaasi": 79, "unasi": 79, "assi": 80, "ikyasi": 81, "bayasi": 82, "tirasi": 83, "chaurasi": 84, "pachasi": 85, "pachaasi": 85,
        "chhiyasi": 86, "sattasi": 87, "atthasi": 88, "navasi": 89, "nabbe": 90, "ikyanve": 91, "baanve": 92, "tiranve": 93, "chauranve": 94, "pachanve": 95, "pachaanve": 95, "chhiyanve": 96, "sattanve": 97,
        "atthanve": 98, "ninyanve": 99, "ninyaanve": 99]
    private static let sizes: [String: Double] = ["sau": 100, "hazaar": 1000, "hazar": 1000, "hajar": 1000, "hajaar": 1000, "lakh": 100_000]
    private static let unit = "(?:(?:sava|sawa|saadhe|sadhe|saade|sade|paune) )?(?:" + units.keys.sorted { $0.count > $1.count }.joined(separator: "|") + #"|\d{1,3})"#, size = "(?:sau|haza+r|haja+r|lakh)"
    private static let run = try! NSRegularExpression(pattern: #"(?<![\d.,])(?<!\d )\b(?:"# + unit + " )?" + size + "(?: " + unit + " " + size + ")*(?: " + unit + #")?\b|\b"# + unit + #"(?= (?:rupa?y[ae]*|rupees?|rs)\b)"#, options: [.caseInsensitive])

    public static func digits(_ t: String) -> String {
        var out = t
        for m in run.matches(in: t, range: NSRange(t.startIndex..., in: t)).reversed() {
            guard let r = Range(m.range, in: t), let n = value(t[r].lowercased()) else { continue }
            out.replaceSubrange(r, with: n == n.rounded() ? String(Int(n)) : String(n))
        }
        return out
    }
    private static let long = try! NSRegularExpression(pattern: #"\b("# + units.filter { $0.value >= 11 }.keys.sorted { $0.count > $1.count }.joined(separator: "|") + #") (?=(?:minutes?|mins?|ghant\w*)\b)"#, options: [.caseInsensitive])
    /// "Paintalis minute" is 45 minutes. The small numbers and the hours of the clock have rules of their own.
    public static func lengths(_ t: String) -> String {
        var out = t
        for m in long.matches(in: t, range: NSRange(t.startIndex..., in: t)).reversed() {
            if let r = Range(m.range(at: 1), in: t), let n = units[t[r].lowercased()] { out.replaceSubrange(r, with: String(Int(n))) }
        }
        return out
    }
    static func value(_ s: String) -> Double? {
        if s.first?.isNumber == true, s.contains("lakh") { return nil }        // "2 lakh": the amount reader knows it
        var total = 0.0, part: Double?, more = 0.0, last = Double.infinity
        for w in s.split(separator: " ").map(String.init) {
            if w == "sava" || w == "sawa" { more = 0.25 } else if ["saadhe", "sadhe", "saade", "sade"].contains(w) { more = 0.5 } else if w == "paune" { more = -0.25 }
            else if let size = sizes[w] { guard size < last else { return nil }; total += (part ?? 1) * size; part = nil; last = size }
            else if let n = units[w] ?? Double(w) { guard part == nil else { return nil }; part = n + more; more = 0 }
            else { return nil }
        }
        return total + (part ?? 0)
    }
}
