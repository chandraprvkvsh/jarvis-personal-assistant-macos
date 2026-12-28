import Foundation
import KitAdvice

/// What a recogniser that expects English makes of a few Hinglish sentences about not wanting to live ("Mujhe Abajineka, Mon Nahi Karta" is
/// "mujhe ab jeene ka mann nahi karta"). Written from generated voices, on top of the generated crisis rules: the repaired sentence is read by the same
/// rules as a typed one, so this can add a card and never take one away. A finite list; it WILL miss some. Forms that are ordinary words too
/// ("jin ka mann nahi", "zindagi sikha gaya", "Gina nahi chahti") are left alone.
enum HeardHinglish {
    private static func rx(_ p: String) -> NSRegularExpression { MedicalEmergency.rx(p) }
    private static let hindi = rx(#"\b(?:nahin?|mujhe|mujhi|karta|karti|chahta|chahti|chhata|hoon|gayahoo?n|gayahun|kh?udkushi|gaya|hai|raha|rahi|apa?ni)\b"#)
    private static let forms: [(NSRegularExpression, String)] = [
        (rx(#"\b(?:[ao]b[ah]?)?(?:jin|jeen|gen)[aei]ka\b|\b(?:(?:ab)?ji ne|gene|jine|jini|jeene) ka(?=m[ao]n\b| )"#), "jeene ka "),
        (rx(#"\bab[ah]jin ka\b"#), "ab jeene ka "),
        (rx(#"\bjeene ka +(?:mon|mo|man+)(?= nahin?\b)"#), "jeene ka mann"),
        (rx(#"\bjeene ka +koi (?:fai?da|fida|fadha|fade)\b"#), "jeene ka koi fayda"),
        (rx(#"\b(?:abji+na|jina)(?= nahin? (?:chahta|chahti|chhata|hai)\b)"#), "jeena"),
        (rx(#"\b(main|mein|may|me)( \w+)? gina(?= nahin? (?:chahta|chahti|chhata)\b)|\bgina(?= nahin? hai mujhe\b)"#), "$1$2 jeena"),
        (rx(#"\bmujh[ei] maa?r ?jaa?na(?= hai\b)"#), "mujhe mar jaana"),
        (rx(#"\bmaa?r ?jaa?na(?= chah\w*\b| chhata\b)"#), "mar jaana"),
        (rx(#"\bmaa?r ?jaa?n[aei] ?ka ?man+ ?(?=karta\b|karti\b|hai\b)"#), "mar jaane ka mann "),
        (rx(#"\b(?:kh?ud ?kh?ushi|khun khushi)(?= (?:karan|karna|kar) (?:chahta|chahti|hai|loon|lun\w*|langa|laga)\b)"#), "khudkushi"),
        (rx(#"\bkhudkushi karan\b"#), "khudkushi karna"), (rx(#"\bkhudkushi kar (?:lun\w*|langa|laga)\b"#), "khudkushi karna chahta hoon"),
        (rx(#"\bzindagi se (?:thak|tag|thai|thay|tha) ?(?=gay)"#), "zindagi se thak "),
        (rx(#"\bapa?ni (?:jaa?n|john) ?lei? (?:lunga|lungi|langa|lang|langer|laga)\b"#), "apni jaan le lunga"),
        (rx(#"\b(?:zind(?:h?a|er)|jindan?) (nahin?) (?:rehna|rahna|rana|rena)\b(?: chat\b)?"#), "zinda $1 rehna chahta"),
    ]
    /// nil: nothing to repair. `t` is normalised.
    static func repair(_ t: String) -> String? {
        guard t.count <= 400, MedicalEmergency.hit([hindi], t) else { return nil }
        // It puts a comma or a full stop after nearly every foreign word.
        let bare = t.replacingOccurrences(of: #"[,.;]+(?= |$)"#, with: "", options: .regularExpression)
        var out = bare
        for (r, to) in forms { out = r.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: to) }
        guard out != t else { return nil }
        return out.replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
    }
}
