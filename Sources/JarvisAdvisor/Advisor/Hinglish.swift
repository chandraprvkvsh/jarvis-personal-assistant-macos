import Foundation

/// Whether the user spoke Hindi, also in Latin letters. Code decides the language of an answer: a model follows the facts it is given, and those
/// are in English.
public enum Hinglish {
    private static let words = try! NSRegularExpression(pattern: #"\b(?:hai|hain|ka|ki|ke|kya|kyu|kyun|kyon|kaun|kisne|kab|kahan|kaise|kitn[aei]|mein|batao|bataiye|karo|karoon|karun|karna|chahiye|mujhe|nahi|nahin|toh|pehle|dekho|dh?u?oo?ndh?o|aaj|kal ka|(?<=\b(?:internet|google|net|web) )pe|par (?:aaj|kya))\b"#, options: [.caseInsensitive])
    public static func isSaid(_ s: String) -> Bool {
        words.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil || s.unicodeScalars.contains { (0x0900...0x097F).contains($0.value) }
    }
}
