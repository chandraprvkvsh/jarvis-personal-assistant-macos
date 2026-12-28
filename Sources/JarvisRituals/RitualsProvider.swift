import Foundation
import JarvisAdvisor
import KitAdvice
import KitRituals

/// Personal dates for advice: how many, and that one is near. No name leaves this file. The category is relationship, so without consent for
/// the present model host even the count is withheld from a model.
public struct RitualsProvider: ComponentProvider {
    public let id = "rituals"
    public let category = "relationship"
    static let nearDays = 3
    let dataDir: String, timeZone: TimeZone
    public init(dataDir: String, timeZone: TimeZone) { self.dataDir = dataDir; self.timeZone = timeZone }

    private func dates() throws -> [RitualStore.PersonalDate]? {
        FileManager.default.fileExists(atPath: (dataDir as NSString).appendingPathComponent(RitualStore.fileName)) ? try RitualStore(dataDir: dataDir).dates() : nil
    }

    public func report(now: Date) async throws -> ComponentReport {
        guard let all = try dates() else { return ComponentReport(id: id, status: .off, asOf: now) }
        let today = CivilDate.local(now.timeIntervalSince1970, timeZone).date
        let near = all.compactMap { d in (try? Relationships.nextOccurrence(month: d.month, day: d.day, today: today)).map { (d.id, $0 - today) } }.filter { $0.1 <= Self.nearDays }.min { $0.1 < $1.1 }
        return ComponentReport(id: id, facts: near.map { id, days in
            [Fact(id: "date:\(id)", source: self.id, category: category, kind: .personalDate,
                  text: "A personal date is \(days == 0 ? "today" : "coming up \(days == 1 ? "tomorrow" : "in \(days) days")").", numbers: ["days": Double(days)])]
        } ?? [], asOf: now)
    }

    public func packJSON(query: String) async throws -> KitAdvice.JSON {
        guard let all = try dates(), !all.isEmpty else { return .null }
        return .array(all.map { .object([("id", .string("date:\($0.id)")), ("text", .string("a personal date")), ("category", .string(category))]) })
    }
}
