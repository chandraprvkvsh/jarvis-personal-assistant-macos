import Foundation

enum HTMLEntities {
    struct Table {
        let named: [String: String]
        let invalidCharrefs: [Int: String]
        let invalidCodepoints: Set<Int>
    }

    static let table: Table = {
        guard let url = Bundle.module.url(forResource: "html_entities", withExtension: "json"),
              let data = try? Data(contentsOf: url), let j = try? JSON.parse(data),
              let named = j["html5"]?.object else { fatalError("KitAdvice: Resources/html_entities.json is missing or malformed") }
        var n: [String: String] = [:]
        for (k, v) in named { if let s = v.string { n[k] = s } }
        var inv: [Int: String] = [:]
        for (k, v) in j["invalid_charrefs"]?.object ?? [] { if let i = Int(k), let s = v.string { inv[i] = s } }
        let cps = Set((j["invalid_codepoints"]?.array ?? []).compactMap { $0.int })
        return Table(named: n, invalidCharrefs: inv, invalidCodepoints: cps)
    }()

    // &(#[0-9]+;?|#[xX][0-9a-fA-F]+;?|[^\t\n\f <&#;]{1,32};?)
    static let ref = Rx("&(#[0-9]+;?|#[xX][0-9a-fA-F]+;?|[^\\t\\n\\f <&#;]{1,32};?)")

    /// html.unescape(s)
    static func unescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        return ref.sub(s) { m in replace(m.group(1) ?? "") }
    }

    static func replace(_ g: String) -> String {
        let sc = Py.scalars(g)
        if sc[0] == "#" {
            let hex = sc.count > 1 && (sc[1] == "x" || sc[1] == "X")
            var digits = Py.string(sc[(hex ? 2 : 1)...])
            while digits.hasSuffix(";") { digits.removeLast() }
            guard let num = Int(digits, radix: hex ? 16 : 10) else { return "\u{FFFD}" }  // beyond Int: far above 0x10FFFF
            if let r = table.invalidCharrefs[num] { return r }
            if (0xD800...0xDFFF).contains(num) || num > 0x10FFFF { return "\u{FFFD}" }
            if table.invalidCodepoints.contains(num) { return "" }
            return String(Unicode.Scalar(UInt32(num))!)
        }
        if let v = table.named[g] { return v }
        var x = sc.count - 1
        while x > 1 {
            if let v = table.named[Py.string(sc[..<x])] { return v + Py.string(sc[x...]) }
            x -= 1
        }
        return "&" + g
    }
}

enum Segmenter {
    typealias D = RuleData.Segmenter
    static let link = Rx(D._LINK)
    static let url = Rx(D._URL)
    static let emphasis = Rx(D._EMPHASIS)
    static let lead = Rx(D._LEAD)
    static let rule = Rx(D._RULE)
    static let ws = Rx("\\s+")

    /// voice/segmenter.strip_inline: markdown syntax removed from one sentence or line; the words stay.
    static func stripInline(_ text0: String) -> String {
        var text = link.sub(text0) { $0.group(1) ?? "" }
        text = url.sub(text, with: "link")
        var out: [String] = []
        for line in Py.split(text, sep: "\n") {
            if rule.match(line) != nil { continue }
            out.append(lead.sub(line, with: "", count: 1))
        }
        text = out.joined(separator: " ")
        text = emphasis.sub(text, with: "")
        text = Py.replace(text, "|", " ")
        return Py.strip(ws.sub(text, with: " "))
    }
}
