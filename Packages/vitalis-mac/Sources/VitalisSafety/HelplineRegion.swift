import Foundation

/// Which region's numbers a fixed card shows. Not part of the Python port: the detectors never see a region.
extension SafetyCopy {
    public static func chosenRegion(setting: String?, locale: Locale = .current) -> String {
        let chosen = (setting ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if regions.contains(chosen) { return chosen }
        let country = locale.region?.identifier ?? ""
        return normalizeRegion(country == "GB" ? "UK" : country)
    }

    /// The verified crisis helplines and emergency number of a region, one per line, worded as on the crisis card. Empty when none is verified.
    public static func crisisNumbers(region: String?) -> [String] {
        let number = emergencyNumber(region: region)
        return helplineLines(region: region, kind: "crisis") + (number == localNumber ? [] : ["Emergency: \(number)"])
    }
}
