import Foundation

public enum Grounding {
    typealias D = RuleData.Grounding
    static let units: [String: Int] = Dictionary(D._UNITS, uniquingKeysWith: { a, _ in a })
    static let tens: [String: Int] = Dictionary(D._TENS, uniquingKeysWith: { a, _ in a })
    static let enUnits: [String: Int] = Dictionary(D._EN_UNITS, uniquingKeysWith: { a, _ in a })
    static let hour = Rx(D._HOUR)
    static let half = Rx(D._HALF)
    static let quarter = Rx(D._QUARTER)
    static let num = Rx(D._NUM)
    static let k = Rx(D._K)
    static let statedDigits = Rx(D._STATED_DIGITS)
    static let letters = Rx("[a-z]+")

    static func wordNumbers(_ text: String, _ table: [String: Int]) -> Set<Double> {
        var out: Set<Double> = []
        let toks = letters.findall(Py.lower(text))
        var i = 0
        while i < toks.count {
            let t = toks[i]
            var val: Double? = nil
            if let tv = tens[t] {
                var v = Double(tv)
                if i + 1 < toks.count, let u = table[toks[i + 1]], u > 0, u < 10 { v += Double(u); i += 1 }
                val = v
            } else if let u = table[t] {
                val = Double(u)
            }
            if var v = val {
                if i + 1 < toks.count && toks[i + 1] == "hundred" { v *= 100; i += 1 }
                out.insert(v)
            } else if t == "hundred" {
                out.insert(100)
            }
            i += 1
        }
        return out
    }

    public static func groundedNumbers(_ texts: [String]) -> Set<Double> {
        let text = texts.joined(separator: " ")
        var nums: Set<Double> = []
        for m in num.findall(text) { if let v = Double(Py.replace(m, ",", "")) { nums.insert(v) } }
        for m in k.findall(text) { if let v = Double(m) { nums.insert(v * 1000) } }
        nums.formUnion(wordNumbers(text, units))
        let hasHalf = half.search(text) != nil, hasQuarter = quarter.search(text) != nil
        if hour.search(text) != nil {
            nums.insert(60)
            for n in Array(nums) { nums.insert(n * 60); nums.insert((n + 0.5) * 60) }
            if hasHalf { nums.insert(30); nums.insert(90) }
            if hasQuarter { nums.insert(15); nums.insert(45) }
        }
        if hasHalf { nums.insert(30) }
        if hasQuarter { nums.insert(15) }
        return nums
    }

    /// Digits, and English number words from two up (no "one": it is a pronoun). No derived values.
    public static func statedNumbers(_ text: String) -> Set<Double> {
        var out: Set<Double> = []
        for m in statedDigits.findall(text) { if let v = Double(Py.replace(m, ",", "")) { out.insert(v) } }
        out.formUnion(wordNumbers(text, enUnits))
        return out
    }
}
