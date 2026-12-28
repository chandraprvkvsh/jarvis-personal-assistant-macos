import Foundation

/// What a sentence with several requests may be made of (`JarvisPlan`). A list of what is allowed; everything new stays out until it is added here.
extension Catalog {
    /// Reminders, notes, follow-ups, reading aloud, and settings that are small or only restrict. No deletion, no consent, no lockdown, no window,
    /// nothing outside Jarvis.
    static let plannable: Set<String> = ["reminders.write", "log.write", "list.read", "day.brief", "speech.off", "speech.pace", "quiet.times", "battery.off", "wake.strict"]
    /// Never, whatever the list above says: these need their own sentence or the user's hands.
    static let neverPlanned = ["reminders.delete", "undo", "approve", "unlock", "lock.", "model.", "consent", "advice", "killswitch", "kill_switch", "data.", "app.", "login.", "listen.", "speech_model.", "permissions.",
                               "health", "services.", "launch.", "card.", "window."]

    public static func isPlannable(_ e: CatalogEntry) -> Bool {
        guard plannable.contains(e.id), e.tier <= .A, !neverPlanned.contains(where: { e.id.hasPrefix($0) }) else { return false }
        if case .planned = e.availability { return false }
        return true
    }
}
