import Foundation

public enum FirstRunStep: String, CaseIterable, Codable, Sendable, Identifiable {
    case environment, model, region, login, advice, services, voice, autostart, summary
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .environment: return "This Mac"
        case .model: return "Your model"
        case .region: return "Helpline region"
        case .login: return "Console connection"
        case .advice: return "Advice mode"
        case .services: return "Services"
        case .voice: return "Voice"
        case .autostart: return "Start at login"
        case .summary: return "Ready"
        }
    }

    /// What the step will do, shown before the user does anything.
    public var explanation: String {
        switch self {
        case .environment: return "Checks the support folder and what is installed. Changes nothing."
        case .model: return "You type the address of your model on another computer. Plain http on your network shows a clear-text warning and needs a yes. The key, if any, goes to the Keychain."
        case .region: return "Which helpline numbers to show if you ever need them. Asked once, never guessed."
        case .login: return "Local mode runs everything on this Mac. API mode connects to a running console; paste a one-time login token."
        case .advice: return "Default is NO: health and relationship notes are not shared with the model. You can change this only on the Advice setup sheet, by typing the model host."
        case .services: return "Shows which services are core and which are optional. Starts nothing."
        case .voice: return "Explains the microphone and speech permissions before macOS asks, then lets you pick a voice and the talk key."
        case .autostart: return "Shows the start-at-login file. It is written only if you press the button, and the command to load it is shown for you to run."
        case .summary: return "Try: \"Jarvis, what's on today?\", \"Jarvis, log that ...\", \"Jarvis, remind me ...\""
        }
    }

    public var required: Bool {
        switch self {
        case .model, .region: return true
        default: return false
        }
    }
}

public struct FirstRunItem: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case ok, warn, todo, fail }
    public var id: String
    public var title: String
    public var status: Status
    public var required: Bool
    public var detail: String
    public var fix: String
}

public struct FirstRunReport: Codable, Equatable, Sendable {
    public var schema = 1
    public var ready: Bool
    public var requiredMissing: [String]
    public var items: [FirstRunItem]
    enum CodingKeys: String, CodingKey { case schema, ready, items, requiredMissing = "required_missing" }
}

/// Facts gathered by the app (no prompts, no network, no microphone) and fed to the pure check.
public struct FirstRunFacts: Equatable, Sendable {
    public var supportFolderOK: Bool
    public var modelURL: String?
    public var modelDecision: EndpointDecision?
    public var modelLANAcknowledged: Bool
    public var modelKeyStored: Bool
    public var region: HelplineRegion?
    public var serviceMode: String
    public var consoleSessionStored: Bool
    public var adviceSeen: Bool
    public var microphone: PermissionStatus
    public var speech: PermissionStatus
    public var onDeviceSpeech: Bool?
    public var voiceChosen: Bool
    public var autostartFileExists: Bool

    public init(supportFolderOK: Bool = false, modelURL: String? = nil, modelDecision: EndpointDecision? = nil, modelLANAcknowledged: Bool = false,
                modelKeyStored: Bool = false, region: HelplineRegion? = nil, serviceMode: String = "local", consoleSessionStored: Bool = false,
                adviceSeen: Bool = false, microphone: PermissionStatus = .notDetermined, speech: PermissionStatus = .notDetermined,
                onDeviceSpeech: Bool? = nil, voiceChosen: Bool = false, autostartFileExists: Bool = false) {
        self.supportFolderOK = supportFolderOK; self.modelURL = modelURL; self.modelDecision = modelDecision
        self.modelLANAcknowledged = modelLANAcknowledged; self.modelKeyStored = modelKeyStored; self.region = region
        self.serviceMode = serviceMode; self.consoleSessionStored = consoleSessionStored; self.adviceSeen = adviceSeen
        self.microphone = microphone; self.speech = speech; self.onDeviceSpeech = onDeviceSpeech; self.voiceChosen = voiceChosen
        self.autostartFileExists = autostartFileExists
    }
}

public enum FirstRunCheck {
    public static func report(_ f: FirstRunFacts) -> FirstRunReport {
        var items: [FirstRunItem] = []
        func add(_ s: FirstRunStep, _ st: FirstRunItem.Status, _ detail: String, _ fix: String = "") {
            items.append(FirstRunItem(id: s.rawValue, title: s.title, status: st, required: s.required, detail: detail, fix: fix))
        }
        add(.environment, f.supportFolderOK ? .ok : .fail,
            f.supportFolderOK ? "Support folder is private (0700)." : "Support folder is missing or not private.",
            f.supportFolderOK ? "" : "Open setup again; it creates ~/Library/Application Support/JarvisConsole with mode 0700.")

        switch (f.modelURL, f.modelDecision) {
        case (nil, _): add(.model, .todo, "No model address yet.", "Type your model's address in the Model step.")
        case (_, .some(.deny(let why))): add(.model, .fail, "The model address was refused (\(why)).", "Use https, or plain http only to this Mac or a private LAN address.")
        case (_, .some(.allow(.lan))) where !f.modelLANAcknowledged:
            add(.model, .todo, "Plain http on your network needs your yes (clear text).", "Read the warning and press Yes in the Model step.")
        case (_, .some(.allow(.lan))): add(.model, .warn, "Model on your network over plain http (clear text).", "Use https on a shared network.")
        case (_, .some(.allow)): add(.model, .ok, "Model address accepted\(f.modelKeyStored ? "; key in the Keychain" : "").")
        case (_, nil): add(.model, .todo, "Model address not checked yet.", "Press Check in the Model step.")
        }

        add(.region, f.region == nil ? .todo : .ok, f.region.map { "Helplines for \($0.title)." } ?? "Not chosen. Until you choose, both US and India numbers are shown.",
            f.region == nil ? "Pick your region in the Region step." : "")

        if f.serviceMode == "api" {
            add(.login, f.consoleSessionStored ? .ok : .todo, f.consoleSessionStored ? "Connected to the console API." : "Not connected.",
                f.consoleSessionStored ? "" : "Paste a one-time login token in the Console connection step.")
        } else {
            add(.login, .ok, "Local mode: services are managed on this Mac.")
        }
        add(.advice, f.adviceSeen ? .ok : .todo, "Health and relationship stay private unless you change it on the Advice setup sheet.",
            f.adviceSeen ? "" : "Open the Advice step to read what the model can see.")
        add(.services, .ok, "Nothing is started by setup.")

        let voiceStatus: FirstRunItem.Status
        var voiceDetail: String
        if f.microphone == .denied || f.speech == .denied { voiceStatus = .warn; voiceDetail = "Voice is off (permission denied). Typing works." }
        else if f.microphone == .granted && f.speech == .granted && f.onDeviceSpeech == false { voiceStatus = .warn; voiceDetail = "On-device recognition is not available for this language, so voice input stays off." }
        else if f.microphone == .granted && f.speech == .granted { voiceStatus = .ok; voiceDetail = "Voice input ready." }
        else { voiceStatus = .todo; voiceDetail = "Voice permissions not asked yet." }
        if !f.voiceChosen { voiceDetail += " Using the best installed female voice." }
        add(.voice, voiceStatus, voiceDetail, voiceStatus == .ok ? "" : "Open the Voice step.")

        add(.autostart, f.autostartFileExists ? .ok : .todo, f.autostartFileExists ? "Start-at-login file written; load it with the command shown." : "Not set up (optional).")

        let missing = items.filter { $0.required && $0.status != .ok && $0.status != .warn }.map(\.id)
        add(.summary, missing.isEmpty ? .ok : .todo, missing.isEmpty ? "Ready." : "Still needed: \(missing.joined(separator: ", ")).")
        return FirstRunReport(ready: missing.isEmpty, requiredMissing: missing, items: items)
    }
}
