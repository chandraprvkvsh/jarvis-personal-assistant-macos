import Foundation
import enum VitalisSafety.SafetyCopy

/// The numbers added to a fixed crisis text that names none. They come from Vitalis' resource file, and only entries it marks verified.
public enum Helplines {
    public static func region(setting: String?, locale: Locale = .current) -> String {
        let chosen = (setting ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if SafetyCopy.regions.contains(chosen) { return chosen }
        let country = locale.region?.identifier ?? ""
        return SafetyCopy.normalizeRegion(country == "GB" ? "UK" : country)
    }

    public static func lines(region: String) -> [String] {
        let number = SafetyCopy.emergencyNumber(region: region)
        return SafetyCopy.helplineLines(region: region, kind: "crisis") + (number == SafetyCopy.localNumber ? [] : ["Emergency: \(number)"])
    }
}
