/// What the user is told at start when something needs their hands, and after they set up permissions.
public enum StartupNotice {
    public static func line(usesModel: Bool, offline: Bool, hostWarning: String?, needsPermissions: Bool) -> String? {
        var out: [String] = []
        if let w = hostWarning { out.append("I am using plain-language rules only: \(w).") }
        else if !usesModel && !offline { out.append("The local model is not configured (~/.config/local-llm/local-llm.env), so I am using plain-language rules only.") }
        if needsPermissions { out.append("To talk to me, choose Set up permissions in my menu bar item.") }
        return out.isEmpty ? nil : out.joined(separator: " ")
    }
}

public enum PermissionReport {
    /// `speech` is the recognizer's own word; "authorized" is the only good one.
    public static func line(speech: String, microphone: Bool, notifications: Bool) -> String {
        let l = "Permissions: speech \(speech), microphone \(microphone ? "allowed" : "not allowed"), notifications \(notifications ? "allowed" : "not allowed")."
        if speech == "authorized" && microphone && notifications { return l }
        return l + " macOS does not ask twice: allow it in System Settings, Privacy & Security (notifications: System Settings, Notifications)."
    }
}
