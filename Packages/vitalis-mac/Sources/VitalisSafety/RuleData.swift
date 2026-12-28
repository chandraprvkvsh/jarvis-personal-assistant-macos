import Foundation

enum SafetyResources {
    static func url(_ name: String, ext: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Resources")
            ?? Bundle.module.url(forResource: name, withExtension: ext)
    }

    static func text(_ file: String) -> String {
        let parts = file.split(separator: ".", omittingEmptySubsequences: false)
        let ext = String(parts.last ?? "")
        let name = parts.dropLast().joined(separator: ".")
        guard let u = url(name, ext: ext), let s = try? String(contentsOf: u, encoding: .utf8) else {
            fatalError("VitalisSafety: missing resource \(file)")
        }
        return s
    }

    static func json(_ name: String) -> JObject {
        guard let u = url("\(name).v1", ext: "json"), let d = try? Data(contentsOf: u),
              let any = try? JSONSerialization.jsonObject(with: d), let obj = any as? JObject else {
            fatalError("VitalisSafety: cannot read rule file \(name).v1.json")
        }
        validate(name, obj)
        return obj
    }

    static func validate(_ name: String, _ data: JObject) {
        guard data["version"] != nil, data["checked_on"] != nil else {
            fatalError("VitalisSafety: \(name): needs top-level version and checked_on")
        }
        var seen = Set<String>()
        for section in ["rules", "lists", "categories", "resources"] {
            for entry in (data[section] as? [JObject]) ?? [] {
                for key in ["id", "version", "source_url", "checked_on"] where entry[key] == nil {
                    fatalError("VitalisSafety: \(name): entry lacks \(key)")
                }
                if let words = entry["words"] as? [Any], !words.allSatisfy({ $0 is String }) {
                    fatalError("VitalisSafety: \(name): non-string word")
                }
                let id = entry["id"] as! String  // swiftlint:disable:this force_cast
                if !seen.insert(id).inserted { fatalError("VitalisSafety: \(name): duplicate id \(id)") }
            }
        }
    }

    static func wordLists(_ data: JObject) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for entry in (data["lists"] as? [JObject]) ?? [] {
            let id = entry["id"] as! String  // swiftlint:disable:this force_cast
            out[String(id.split(separator: ".").last ?? "")] = entry["words"] as? [String] ?? []
        }
        return out
    }
}

typealias JObject = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String { (self[key] as? String) ?? "" }
    func int(_ key: String, default d: Int) -> Int { (self[key] as? NSNumber)?.intValue ?? d }
    func bool(_ key: String) -> Bool { (self[key] as? NSNumber)?.boolValue ?? false }
    func strings(_ key: String) -> [String] { (self[key] as? [String]) ?? [] }
    func objects(_ key: String) -> [JObject] { (self[key] as? [JObject]) ?? [] }
}
