import Foundation

/// Rows 11 to 16 and 19: how Jarvis sounds and listens. Restricting is free; loosening is asked first.
public struct SettingsCommands: RuleCommand {
    public init() {}
    var rules: [Rule] { Self.table }

    private static let table: [Rule] = [
        Rule(#"(?:mute|silence) (?:yourself|your voice|your replies)|(?:stop|no more) (?:speaking |spoken )(?:your |the )?(?:replies|answers)|(?:turn|switch) off (?:your voice|spoken replies)|answer on screen only"#) { _ in speech(false) },
        Rule(#"(?:you can )?(?:speak|talk)(?: to me)? again|unmute(?: yourself| your voice)?|speak (?:your |the )?(?:replies|answers)(?: again)?|(?:turn|switch) on (?:your voice|spoken replies)"#) { _ in speech(true) },
        Rule(#"change (?:your|the) voice|(?:use|try|pick|choose) (?:another|a different|a new) voice|(?:what|which) voices (?:do you have|are there)"#) { _ in VoiceTalk.offer() },
        Rule(#"(?:set |make |change )?(?:the |my )?quiet hours (?:to |from |between )?(.+?)(?: (?:to|until|till|and) | ?- ?)(.+)"#) { g in quiet(g[0], g[1]) },
        Rule(#"(?:keep listening|(?:you can )?listen|stay awake)(?: also)? on battery(?: too| as well| power)?"#) { _ in batteryOn() },
        Rule(#"save (?:the |my )?battery|(?:stop listening|(?:don't|do not) listen) on battery(?: power)?"#) { _ in batteryOff() },
        Rule(#"only (?:answer|listen|react) (?:to|when i say),? hey(?:,? jarvis)?|(?:answer|listen) only (?:to|when i say),? hey(?:,? jarvis)?"#) { _ in strict() },
        // "Plain" is heard as "playing".
        Rule(#"(?:plain|playing|plane|just|only) jarvis is (?:fine|enough|okay)|(?:just )?your name (?:alone )?is (?:fine|enough)|(?:you can )?drop the (?:hey|hay)|(?:you can )?answer to (?:plain|just)(?: jarvis)?(?: again)?"#) { _ in plainName() },
        Rule(#"(?:use|switch to|understand|listen for) (indian|british|uk|american|us|australian) english"#) { g in language(g[0]) },
        Rule(#"(?:download|get|install) (?:the |your )?speech (?:recognition )?model"#) { _ in download() },
    ]

    private static func speech(_ on: Bool) -> CommandPlan {
        CommandPlan(on ? "speech.on" : "speech.off") { h in
            let was = await h.speaksReplies()
            await h.setSpeaksReplies(on)
            return CommandResult(on ? "I will speak my replies again." : "I will answer on screen only. Say speak again when you want my voice back.",
                                 undo: .restore { h in await h.setSpeaksReplies(was); return was ? "I am speaking again." : "I am silent again." })
        }
    }

    // MARK: quiet hours

    private static let hours = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
    private enum Half { case am, pm }
    private static let minutes = ["fifteen": 15, "thirty": 30, "forty five": 45, "forty-five": 45]
    private static let withMinutes = try! NSRegularExpression(pattern: #"^(\w+)(?:[.:]| )([0-5]\d|fifteen|thirty|forty[- ]five)(?![\d:])"#)
    /// "ten", "10 pm", "10:00", "22", "midnight", "six thirty", "half past six", "6.30 am".
    private static func hour(_ raw: String) -> (hour: Int, minute: Int, half: Half?)? {
        var t = raw, minute = 0
        for (lead, m) in [("half past ", 30), ("quarter past ", 15), ("a quarter past ", 15)] where t.hasPrefix(lead) { t.removeFirst(lead.count); minute = m }
        if minute == 0, let m = withMinutes.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), let h = Range(m.range(at: 1), in: t), let x = Range(m.range(at: 2), in: t), let n = minutes[String(t[x])] ?? Int(t[x]) {
            minute = n; t = String(t[h]) + String(t[x.upperBound...])
        }
        return whole(t).map { ($0.hour, minute, $0.half) }
    }
    private static func whole(_ raw: String) -> (hour: Int, half: Half?)? {
        var t = raw.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: "o'clock", with: "").trimmingCharacters(in: .whitespaces)
        if t == "midnight" { return (0, .am) }
        if t == "noon" { return (12, .pm) }
        var half: Half?
        for (tail, x) in [("in the morning", Half.am), ("in the evening", .pm), ("at night", .pm), ("am", .am), ("a m", .am), ("pm", .pm), ("p m", .pm)] where t.hasSuffix(tail) {
            half = x; t = t.dropLast(tail.count).trimmingCharacters(in: .whitespaces); break
        }
        if t.hasSuffix(":00") { t.removeLast(3) }
        guard let n = hours.firstIndex(of: t).map({ $0 + 1 }) ?? Int(t), (0...23).contains(n) else { return nil }
        if n > 12 || n == 0 { return half == nil ? (n, n < 12 ? .am : .pm) : nil }
        switch half {
        case .am: return (n % 12, .am)
        case .pm: return (n % 12 + 12, .pm)
        case nil: return (n, nil)
        }
    }
    /// Without "am" or "pm", quiet hours start in the evening (six or later) or after midnight, and end in the morning.
    static func span(_ from: String, _ to: String) -> QuietSpan? {
        guard let a = hour(from), let b = hour(to) else { return nil }
        let start = a.half != nil ? a.hour : a.hour == 12 ? 0 : a.hour >= 6 ? a.hour + 12 : a.hour
        let end = b.half != nil ? b.hour : b.hour == 12 ? 0 : b.hour
        return QuietSpan(start: start, startMinute: a.minute, end: end, endMinute: b.minute)
    }
    private static func words(_ q: QuietSpan) -> String { q.isOff ? "Quiet hours are off" : "Quiet hours are from \(Say.time(q.start, q.startMinute)) to \(Say.time(q.end, q.endMinute))" }

    private static func quiet(_ from: String, _ to: String) -> CommandPlan {
        CommandPlan("quiet.times", amend: Amendment(slots: ["from": .time, "to": .time], values: ["from": from, "to": to]) { v in
            guard let a = v["from"], let b = v["to"], let q = span(a, b), !q.isOff else { return nil }
            return quiet(a, b)
        }) { h in
            guard let q = span(from, to) else { return CommandResult("I did not get those times. Say them like: quiet hours from ten to six thirty. Nothing was changed.") }
            guard !q.isOff else { return CommandResult("That would be no quiet hours at all. Say quiet hours off if you mean that. Nothing was changed.") }
            guard let was = await h.quietHours(), await h.setQuietHours(q) else { return CommandResult(Say.notKept) }
            return CommandResult(words(q) + " now.", undo: .restore { h in await h.setQuietHours(was) ? words(was) + " again." : Say.notKept })
        }
    }

    // MARK: listening

    private static func batteryOn() -> CommandPlan {
        CommandPlan("battery.on", prepare: { h in
            await h.listensOnBattery() ? .answer(CommandResult("I already listen on battery."))
                : .ask("I would keep the microphone open on battery too, which uses more power.")
        }, run: { h in
            guard await h.setListensOnBattery(true) else { return CommandResult(Say.notKept) }
            return CommandResult("I will keep listening on battery.", undo: .restore { h in await h.setListensOnBattery(false) ? "I will stop listening on battery again." : Say.notKept })
        })
    }
    private static func batteryOff() -> CommandPlan {
        CommandPlan("battery.off") { h in
            guard await h.listensOnBattery() else { return CommandResult("I already stop listening on battery.") }
            guard await h.setListensOnBattery(false) else { return CommandResult(Say.notKept) }
            return CommandResult("I will not listen on battery. The hotkey still works.",
                                 undo: .restore { h in await h.setListensOnBattery(true) ? "I will listen on battery again." : Say.notKept })
        }
    }
    private static func strict() -> CommandPlan {
        CommandPlan("wake.strict") { h in
            guard await !h.needsHeyFirst() else { return CommandResult("I already wait for hey in front of my name.") }
            guard await h.setNeedsHeyFirst(true) else { return CommandResult(Say.notKept) }
            return CommandResult("From now on I only answer when you say hey before my name.",
                                 undo: .restore { h in await h.setNeedsHeyFirst(false) ? "My name alone is enough again." : Say.notKept })
        }
    }
    private static func plainName() -> CommandPlan {
        CommandPlan("wake.plain", prepare: { h in
            await h.needsHeyFirst() ? .ask("I would answer to my name alone, so other talk may wake me more often.") : .answer(CommandResult("My name alone is already enough."))
        }, run: { h in
            guard await h.setNeedsHeyFirst(false) else { return CommandResult(Say.notKept) }
            return CommandResult("My name alone is enough now.", undo: .restore { h in await h.setNeedsHeyFirst(true) ? "I wait for hey first again." : Say.notKept })
        })
    }

    static let languages: [String: (locale: String, name: String)] = [
        "indian": ("en-IN", "Indian English"), "british": ("en-GB", "British English"), "uk": ("en-GB", "British English"),
        "american": ("en-US", "American English"), "us": ("en-US", "American English"), "australian": ("en-AU", "Australian English")]
    static func languageName(_ locale: String) -> String { languages.values.first { $0.locale == locale }?.name ?? "the language you had" }

    private static func language(_ word: String) -> CommandPlan? {
        guard let l = languages[word] else { return nil }
        return CommandPlan("language", prepare: { h in
            if await h.language() == l.locale { return .answer(CommandResult("I already listen for \(l.name).")) }
            return await h.speechModelInstalled(l.locale) ? .ask("I would listen for \(l.name) from now on.")
                : .ask("The speech model for \(l.name) is not on this Mac. I would download it from Apple and then switch.")
        }, amend: Amendment(slots: ["language": .text], values: ["language": word]) { v in
            language((v["language"] ?? "").lowercased().replacingOccurrences(of: " english", with: ""))
        }, run: { h in
            let was = await h.language()
            let back = CommandUndo.restore { h in await h.setLanguage(was) ? "I listen for \(languageName(was)) again." : Say.notKept }
            guard await h.speechModelInstalled(l.locale) else {
                await h.downloadSpeechModel(l.locale, use: true)
                return CommandResult("The download has started. I will switch to \(l.name) when it is done.", undo: back)
            }
            guard await h.setLanguage(l.locale) else { return CommandResult(Say.notKept) }
            return CommandResult("I listen for \(l.name) now.", undo: back)
        })
    }
    private static func download() -> CommandPlan {
        CommandPlan("speech_model.download", prepare: { h in
            await h.speechModelInstalled(h.language()) ? .answer(CommandResult("The speech model is already on this Mac."))
                : .ask("I would download the speech model from Apple.")
        }, run: { h in
            await h.downloadSpeechModel(h.language(), use: false)
            return CommandResult("The download has started. I will show when it is done.", undo: .never("A download cannot be taken back. It does no harm."))
        })
    }
}

/// "Change your voice", "the second one", "keep it".
enum VoiceTalk {
    static func offer() -> CommandPlan {
        CommandPlan("voice.change") { h in
            let v = await h.voices(), some = Array(v.others.prefix(3))
            guard !some.isEmpty else { return CommandResult("This is the only suitable voice on this Mac.") }
            let names = some.map(\.name)
            return CommandResult(some.count == 1 ? "I also have \(names[0]). Say the first one, or never mind." : "I have \(Say.list(names)). Which one?",
                                 follow: Choice(options: some, before: v.current, trying: false), asks: true)
        }
    }

    struct Choice: RuleCommand {
        let options: [VoiceOption], before: VoiceOption?
        /// One of them is being heard already.
        let trying: Bool
        private static let places = [["first", "1st", "one", "1"], ["second", "2nd", "two", "2"], ["third", "3rd", "three", "3"]]

        var rules: [Rule] {
            var r = [Rule(#"(?:use |try |take )?(?:the |number )?(\w+)(?: one| voice)?"#) { g in pick(g[0]).map(use) }]
            if trying {
                r.append(Rule("keep (?:it|this one|that one|this|that|this voice)|yes|i like it|that's (?:good|fine|the one)") { _ in
                    CommandPlan("voice.change") { _ in CommandResult("I will keep this voice.", undo: back) } })
                r.append(Rule("go back|no|the old one|(?:use )?the old voice|change it back|never mind") { _ in
                    CommandPlan("voice.change") { h in CommandResult(await restore(h)) } })
            } else {
                r.append(Rule("no|none(?: of them)?|neither|never mind|go back|keep (?:it|yours|this one)") { _ in CommandPlan("voice.change") { _ in CommandResult("Then I stay as I am.") } })
            }
            return r
        }
        private func pick(_ word: String) -> VoiceOption? {
            if word == "last" { return options.last }
            if let i = Self.places.firstIndex(where: { $0.contains(word) }), options.indices.contains(i) { return options[i] }
            return options.first { $0.name.lowercased().split(separator: " ").first.map(String.init) == word }
        }
        private func use(_ v: VoiceOption) -> CommandPlan {
            CommandPlan("voice.change") { h in
                guard await h.useVoice(v.id) else { return CommandResult(Say.notKept) }
                return CommandResult("This is \(v.name). Say keep it, or go back.", undo: back, follow: Choice(options: options, before: before, trying: true), asks: true)
            }
        }
        private var back: CommandUndo { before == nil ? .never("I do not know which voice I had before. Say change your voice.") : .restore(restore) }
        @Sendable private func restore(_ h: any CommandHost) async -> String {
            guard let before, await h.useVoice(before.id) else { return Say.notKept }
            return "I sound like before again."
        }
    }
}
