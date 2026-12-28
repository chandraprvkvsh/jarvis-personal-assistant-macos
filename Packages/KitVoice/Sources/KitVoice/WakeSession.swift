import Foundation

public struct WakeSession: Sendable {
    public typealias State = SessionState
    public static let noisyRoomReason = "noisy room"
    /// "Stop listening for an hour".
    public static let askedReason = "asked to stop listening"
    static let maxResultLag: TimeInterval = 2.5

    /// The second ear writes a word about this long after it was said.
    static let earLag: TimeInterval = 0.3
    static let earAlone: TimeInterval = 4
    static let recentWords: TimeInterval = 15
    /// Words closer than this are said in one breath.
    static let breath: TimeInterval = 1
    /// Less than the tail after a line: a word of the line itself never counts as the beginning of a request.
    static let oneBreath: TimeInterval = 0.5

    public let config: WakeConfig
    public private(set) var state: SessionState = .off
    /// A crisis or an emergency. Such words are never held back as a late yes: "I can't take it anymore" holds "take it".
    public var isUrgent: @Sendable (String) -> Bool = { _ in false }

    private struct Turn: Sendable {
        var trigger: SubmitTrigger
        var confirmed: Bool
        var openedAt: TimeInterval
        /// Words that started before this are not part of the turn.
        var floor: TimeInterval
        /// Headphones or hotkey: the user may talk over the end of a reply.
        var overSpeech = false
        var dictating = false
        var command: [HeardToken] = []
        var startedAt: TimeInterval?
        /// Probable end of the last finalised word that counts.
        var lastSpeech: TimeInterval
        var cued = false
        var releasedAt: TimeInterval?
        /// What the second ear heard at the start of this turn.
        var ear: WakeEarHit?
        /// Only the second ear heard the name: the first recogniser wrote something else for it.
        var rescued = false
        var heldSince: TimeInterval?
        /// The talk key was pressed over a line and ended it.
        var overLine = false
        /// So many words of `command` were finished before Jarvis' latest line was handed to the voice: they cannot be its own.
        var proven = 0
        /// The words are an emergency, and not Jarvis' own (`urgentWords`). No guard against its own voice drops them any more.
        var urgent = false
    }

    private let matcher: WakeMatcher
    private var echo = EchoGuard()
    private var budget: WakeBudget
    private var now: TimeInterval = 0
    private var turn: Turn?

    private var handsFree = false
    private var muted = false
    private var failed = false
    /// The failure was said, and nothing has been recognised since.
    private var toldFailed = false
    private var headphones = false
    private var outputDelay: TimeInterval = 0
    private var hotkeyHeld = false
    private var approvalLive = false
    private var questionWaits = false
    private var pauseReason: String?
    /// The end of a timed "stop listening", on the capture clock. Ends by itself, or with `setHandsFree`.
    public private(set) var pausedUntil: TimeInterval?
    /// The same on the wall clock, when the host has sent `localTime`.
    public private(set) var pausedUntilDate: Date?
    private var wall: (date: Date, zone: TimeZone, at: TimeInterval)?

    // The unfinished text of the recogniser.
    private var volatileWords: [String] = []
    private var volatileSince: TimeInterval = 0
    private var volatileChanged: TimeInterval = 0

    private var lastFinalEnd: TimeInterval = 0
    /// Finalised words of the last seconds, for judging what the second ear heard.
    private var recent: [HeardToken] = []
    private var voiceAt: TimeInterval?
    private var lastEar: TimeInterval = -1
    public private(set) var rescuedRequests = 0
    /// Probable end of the last word heard, whoever said it.
    private var lastWordEnd: TimeInterval?
    /// Words before this were already used or belong to a finished turn.
    private var ignoreBefore: TimeInterval = 0
    private var stateSince: TimeInterval = 0
    private var followUpFloor: TimeInterval = 0
    private var lastSpoken = ""
    private var stopRequested = false
    /// When the user's "stop" ended the latest line. nil again with the next line or request.
    private var silencedAt: TimeInterval?
    /// How many times the unfinished text already held a "stop" when the line began. Those were not about it.
    private var stopsBefore = 0, stopsSeen = 0
    /// A turn that was dropped for its own voice: the rest of an emergency may still be on its way.
    private var dropped: (from: TimeInterval, trigger: SubmitTrigger, end: TimeInterval)?
    private var lastRecycle: TimeInterval = 0
    private var stalls: [TimeInterval] = []
    /// The latest stall, also one after giving up.
    private var lastStall: TimeInterval = 0
    private var inputChanges: [TimeInterval] = []

    public init(config: WakeConfig = WakeConfig()) {
        self.config = config
        matcher = WakeMatcher(config: config)
        budget = WakeBudget(config: config)
    }

    /// Whether the capture stream should be open. Check after every event.
    public var wantsMicrophone: Bool { !muted && (turn != nil || base == .armed) }

    /// Noisy room: an answer to a question counts only as "<name>, yes" or with the hotkey. For the HUD.
    public var answersNeedName: Bool { budget.answersNeedName(at: now) }

    private var base: SessionState {
        if muted { return .muted }
        if !handsFree { return .off }
        if failed { return .error }
        if let pauseReason { return .paused(pauseReason) }
        if let pausedUntil, now < pausedUntil { return .paused(Self.askedReason) }
        if budget.isPaused(at: now) { return .paused(Self.noisyRoomReason) }
        return .armed
    }

    private var tail: TimeInterval { headphones ? config.headphoneTail : config.speakerTail }

    // MARK: events

    public mutating func handle(_ event: SessionEvent) -> [SessionEffect] {
        var fx: [SessionEffect] = []
        let micBefore = wantsMicrophone
        switch event {
        case .heard(let r):
            guard r.receivedAt.isFinite, r.start.isFinite, r.end.isFinite,
                r.tokens.allSatisfy({ $0.start.isFinite && $0.end.isFinite }) else { return [] }
            now = max(now, r.receivedAt)
            // The recogniser sometimes starts a result with a lone "." or "?" left over from the one before.
            var r = r
            r.tokens.removeAll { Words.bare($0.text).isEmpty }
            if wantsMicrophone || state == .speaking || state == .thinking { heard(r, &fx) }
            checkTurn(&fx)
        case .tick(let t):
            guard t.isFinite else { return [] }
            now = max(now, t)
            tick(&fx)
        case .speechBegan(let t, let text):
            guard t.isFinite else { return [] }
            now = max(now, t)
            proveWords()
            echo.began(at: t, text: text)
            lastSpoken = text
            lineBegins(from: nil)
            // From here on the second ear's text may hold Jarvis' own words, and they have no times.
            turn?.ear?.command = nil
            if turn == nil, !muted { go(.speaking, &fx) }
        case .speechEnded(let t):
            guard t.isFinite else { return [] }
            now = max(now, t)
            echo.ended(at: t + outputDelay)
            if state == .speaking { rest(afterSpeechAt: t + outputDelay, &fx) }
        case .speechPlanned(let t, let text):
            guard t.isFinite else { return [] }
            now = max(now, t)
            lineBegins(from: t)
            proveWords()
            echo.planned(at: t, text: text)
            turn?.ear?.command = nil
        case .setOutputDelay(let s):
            outputDelay = s.isFinite ? min(max(s, 0), 3) : 0
        case .hotkeyDown:
            hotkeyDown(&fx)
        case .hotkeyUp:
            hotkeyHeld = false
            if turn?.trigger == .hotkey { turn?.releasedAt = now }
        case .setHandsFree(let on):
            handsFree = on
            endPause()
            if on { failed = false; toldFailed = false; stalls = []; inputChanges = []; budget.clear() }
            dropPassiveTurnUnlessArmed(&fx)
        case .systemPause(let reason):
            pauseReason = reason
            dropPassiveTurnUnlessArmed(&fx)
        case .systemResume:
            pauseReason = nil
            settle(&fx)
        case .approvalLive(let live):
            approvalLive = live
            // The approval may be registered just after its read-back ended.
            if live, !questionCut, state == .armed, let end = echo.lastEnd, !echo.isSpeaking, now - end < 1 { openFollowUp(end, &fx) }
        case .questionWaits(let on):
            questionWaits = on
            if on, questionCut, state == .followUp { go(base, &fx) }
        case .turnFinished:
            if state == .thinking { go(base, &fx) }
        case .setMuted(let on):
            muted = on
            dropped = nil
            if on { turn = nil; hotkeyHeld = false; go(.muted, &fx) } else { settle(&fx) }
        case .setHeadphones(let on):
            headphones = on
        case .localTime(let date, let zone):
            guard date.timeIntervalSinceReferenceDate.isFinite else { return [] }
            wall = (date, zone, now)
            // A clock set back must not stretch the pause without limit.
            if let end = pausedUntilDate { pause(for: min(end.timeIntervalSince(date), ListeningPause.longest)) }
            settle(&fx)
        case .pauseListening(let seconds):
            guard handsFree, seconds.isFinite, seconds > 0 else { return [] }
            pause(for: min(seconds, ListeningPause.longest))
            dropPassiveTurnUnlessArmed(&fx)
        case .voice(let t):
            guard t.isFinite else { return [] }
            voiceAt = max(voiceAt ?? t, t)
        case .overheard(let r):
            guard r.receivedAt.isFinite, r.start.isFinite, r.end.isFinite else { return [] }
            now = max(now, r.receivedAt)
            overheard(r, &fx)
        case .earHeard(let h):
            guard h.at.isFinite, h.onsetAt.isFinite, h.audioEnd.isFinite else { return [] }
            now = max(now, h.at)
            earHeard(h, &fx)
            checkTurn(&fx)
        case .recognizerStalled, .inputChanged:
            if event == .inputChanged, !failed {
                inputChanges = inputChanges.filter { now - $0 <= config.inputChangeWindow }
                if inputChanges.count < config.maxInputChanges { inputChanges.append(now); restart(&fx); break }
            }
            // A device change after the failure is no new stall: it must not put the recovery off.
            if !(failed && event == .inputChanged) { lastStall = now }
            stalls = stalls.filter { now - $0 <= config.stallWindow }
            if failed { break }
            if stalls.count >= config.maxStallRestarts {
                failed = true
                if !toldFailed { toldFailed = true; fx.append(.announce(FixedLine.recogniserFailed.rawValue)) }
                dropPassiveTurnUnlessArmed(&fx)
            } else {
                stalls.append(now)
                restart(&fx)
            }
        }
        if wantsMicrophone, !micBefore {
            // A freshly opened stream: nothing before now belongs to it.
            lastRecycle = now
            clearVolatile()
        }
        return fx
    }

    private mutating func hotkeyDown(_ fx: inout [SessionEffect]) {
        guard !muted, !hotkeyHeld else { return }
        hotkeyHeld = true
        let overLine = echo.isSpeaking || echo.isEcho(now, tail: 0)
        stopSpeech(&fx)
        turn = Turn(trigger: .hotkey, confirmed: true, openedAt: now, floor: now, overSpeech: true, lastSpeech: now, overLine: overLine)
        go(.attending, &fx)
    }

    private mutating func tick(_ fx: inout [SessionEffect]) {
        if let end = pausedUntil, now >= end { endPause() }
        // A microphone that was away may be back. No more than `maxStallRestarts` tries in each window.
        if failed, now - lastStall >= config.stallWindow { failed = false; stalls = [] }
        checkTurn(&fx)
        switch state {
        case .thinking where now - stateSince >= config.thinkingTimeout:
            go(base, &fx)
        case .followUp:
            // An answer that is being spoken when the time is up has no words yet. A room that is never quiet gains `maxResultLag` and no more.
            let close = followUpFloor + config.followUpWindow, spoken = voiceAt.map { min($0, close) + Self.maxResultLag } ?? 0
            let end = max(close, spoken, volatileWords.isEmpty ? 0 : volatileChanged + Self.maxResultLag)
            if now >= end { go(base, &fx) }
        case .paused, .armed, .off, .error:
            settle(&fx)
        default: break
        }
        // Words arrive up to `maxResultLag` after the voice: a sentence that has just begun, or just ended, would be lost. A room that is never quiet waits no longer than twice as long.
        let quiet = now - (voiceAt ?? -.infinity) > Self.maxResultLag || now - lastRecycle >= 2 * config.recycleEvery
        if state == .armed, volatileWords.isEmpty, quiet, now - lastRecycle >= config.recycleEvery, now - (lastWordEnd ?? 0) >= 2 {
            restart(&fx)
        }
    }

    private mutating func restart(_ fx: inout [SessionEffect]) {
        lastRecycle = now
        clearVolatile()
        fx.append(.restartRecognizer)
    }

    // MARK: recogniser results

    private mutating func heard(_ r: HeardResult, _ fx: inout [SessionEffect]) {
        guard r.isFinal else { return heardVolatile(r, &fx) }
        if !r.tokens.isEmpty { toldFailed = false }
        let before = lastWordEnd
        clearVolatile()
        lastFinalEnd = max(lastFinalEnd, r.end)
        defer { if let last = r.tokens.last { lastWordEnd = max(lastWordEnd ?? 0, Words.plausibleEnd(last)) } }
        recent.removeAll { now - $0.end > Self.recentWords }
        recent += r.tokens
        route(r, before, &fx)
        keepUrgent(r, &fx)
    }

    private mutating func route(_ r: HeardResult, _ before: TimeInterval?, _ fx: inout [SessionEffect]) {
        if var t = turn {
            let called = t.rescued && t.command.isEmpty && match(r, before) != nil
            if !t.confirmed || called {
                guard let m = match(r, before) else { return t.ear == nil ? unconfirmed(&fx) : judgeEar(&fx) }
                t.confirmed = true
                t.rescued = false
                t.floor = m.start; t.startedAt = m.start
                t.command = m.command.filter { allowed($0, t) }
                t.lastSpeech = t.command.last.map(Words.plausibleEnd) ?? m.end
            } else {
                if t.rescued, let h = t.ear, isVetoed(h) { return unconfirmed(&fx) }
                add(r.tokens, to: &t)
            }
            turn = t
            return
        }

        switch state {
        case .armed:
            if let m = match(r, before) { open(m, &fx) }
        case .speaking where headphones && base == .armed:
            guard let m = matcher.match(r.tokens, previousSpeechEnd: before, prefixRequired: budget.prefixRequired(at: now),
                                        allowed: { $0.start >= ignoreBefore }), !m.command.isEmpty,
                !echo.isSelfText(Words.join(m.command), now: now, config: config) else { return hearStop(finished: r, &fx) }
            stopSpeech(&fx)
            open(m, overSpeech: true, &fx)
        case .speaking:
            hearStop(finished: r, &fx)
        case .followUp where budget.answersNeedName(at: now):
            // A television answers questions too. The window stays open for the user.
            if let m = match(r, before) { open(m, &fx) }
        case .followUp where r.tokens.contains(where: { $0.start >= followUpFloor && echo.runsInto($0, slack: EchoGuard.slack) }):
            // Perhaps Jarvis' own first word. Only the name makes it the user's; the window stays open.
            if let m = match(r, before) { open(m, &fx) }
        case .followUp:
            var t = Turn(trigger: .followUp, confirmed: true, openedAt: now, floor: followUpFloor, lastSpeech: now)
            add(r.tokens, to: &t)
            guard !t.command.isEmpty || t.trigger == .wakeWord else { return }
            // Speech that began after the time was up needs the name, also while a result was still awaited.
            if t.trigger == .followUp, t.command[0].start >= followUpFloor + config.followUpWindow { return }
            if t.trigger == .followUp, lostRefusal(before: t.command[0]) || lostStart(before: t.command[0]) { return }
            if isOwnVoice(t, t.command) { return }
            turn = t
            go(.attending, &fx)
        default: break
        }
    }

    /// "Don't call him" said so soon after the question that the tail took the "don't": what is left says the opposite. The window stays open.
    private func lostRefusal(before first: HeardToken) -> Bool {
        recent.contains { $0.start >= ignoreBefore && $0.start < followUpFloor && $0.start < first.start && first.start - $0.end < Self.breath && EchoGuard.negates($0) && !echo.holds($0) }
    }

    // MARK: "stop" over a line

    private mutating func lineBegins(from t: TimeInterval?) {
        stopRequested = false; silencedAt = nil
        if !echo.isSpeaking { stopsBefore = stopsSeen }
    }
    private func stops(_ words: [String], from a: TimeInterval, to b: TimeInterval) -> Int {
        SpokenStop.count(words, lines: echo.lines(from: a, to: b), isName: matcher.isWakeWord)
    }
    private var mayBeStopped: Bool { turn == nil && state == .speaking && base == .armed && echo.isSpeaking && !stopRequested }

    /// Unfinished text has no word times. What it held before the line began does not count, and neither does text a request was taken from.
    private mutating func hearStop(unfinished r: HeardResult, _ fx: inout [SessionEffect]) {
        stopsSeen = stops(r.tokens.flatMap { Words.split($0.text) }, from: r.start, to: r.end); stopsBefore = min(stopsBefore, stopsSeen)
        if mayBeStopped, r.start >= ignoreBefore - 0.05, stopsSeen > stopsBefore { silence(&fx) }
    }
    /// This recogniser hears nothing but what is said while Jarvis talks.
    private mutating func overheard(_ r: HeardResult, _ fx: inout [SessionEffect]) {
        guard mayBeStopped, let since = echo.speakingSince, r.receivedAt >= since else { return }
        if stops(r.tokens.flatMap { Words.split($0.text) }, from: r.start, to: r.end) > 0 { silence(&fx) }
    }
    private mutating func hearStop(finished r: HeardResult, _ fx: inout [SessionEffect]) {
        guard mayBeStopped, let since = echo.speakingSince else { return }
        let new = r.tokens.filter { $0.start >= max(ignoreBefore, since - EchoGuard.slack) }
        guard let a = new.first, let b = new.last, stops(new.flatMap { Words.split($0.text) }, from: a.start, to: b.end) > 0 else { return }
        silence(&fx)
    }
    /// The only thing a spoken stop does.
    private mutating func silence(_ fx: inout [SessionEffect]) { stopSpeech(&fx); silencedAt = now }

    /// The line that was stopped asked something, or a question waits. Nobody heard it to its end, so no microphone opens for an answer without the name.
    private var questionCut: Bool { silencedAt != nil && (questionWaits || asks) }

    /// The first words of a request fell into the end of the stopped line: "don't delete the plumber" would become "delete the plumber". It is not
    /// taken, and the window stays open.
    private func lostStart(before first: HeardToken) -> Bool {
        guard silencedAt != nil, let i = recent.lastIndex(where: { $0.start < first.start }), recent[i].start >= ignoreBefore, recent[i].start < followUpFloor else { return false }
        return first.start - recent[i].end < Self.oneBreath && SpokenStop.count(Words.split(recent[i].text), lines: [], isName: { _ in false }) == 0
    }

    // MARK: emergencies

    /// "Jarvis, call an ambulance" while a line begins: the guards against Jarvis' own voice took out some or all of the words. An emergency is put
    /// together again from everything that was heard. What it leads to is a safety card, which approves and changes nothing.
    private mutating func keepUrgent(_ r: HeardResult, _ fx: inout [SessionEffect]) {
        if var t = turn {
            guard t.confirmed, !t.dictating, let words = lostWords(t, r), let kept = urgentWords(words) else { return }
            t.command = kept; t.urgent = true
            t.startedAt = min(t.startedAt ?? kept[0].start, kept[0].start)
            t.lastSpeech = Words.plausibleEnd(kept[kept.count - 1])
            turn = t
            return
        }
        // Only what goes on without a pause belongs to the dropped turn.
        if let d = dropped, let first = r.tokens.first, let last = r.tokens.last {
            if first.start - d.end > Self.breath { dropped = nil } else { dropped?.end = Words.plausibleEnd(last) }
        }
        // A line can also begin after the last word and before the result.
        guard base == .armed, state == .speaking || dropped != nil || r.tokens.contains(where: { echo.mayHold($0) }) else { return }
        var words: [HeardToken] = [], trigger = SubmitTrigger.wakeWord, start: TimeInterval?
        if let d = dropped {
            words = spoken(since: d.from); trigger = d.trigger; start = d.from
        } else if let m = nameOverLine(r) {
            words = m.command.filter { !matcher.isWakeWord($0.text) }; start = m.start
        } else if !budget.answersNeedName(at: now), state == .followUp || state == .speaking && (approvalLive || asks) {
            words = r.tokens.filter { $0.start >= ignoreBefore }; trigger = .followUp
        }
        guard let kept = urgentWords(words) else { return }
        dropped = nil
        var t = Turn(trigger: trigger, confirmed: true, openedAt: now, floor: kept[0].start, overSpeech: true, lastSpeech: Words.plausibleEnd(kept[kept.count - 1]))
        t.command = kept; t.startedAt = start ?? kept[0].start; t.urgent = true
        turn = t
        go(.attending, &fx)
    }

    /// Everything heard since then, whoever said it, without the name.
    private func spoken(since start: TimeInterval) -> [HeardToken] {
        recent.indices.filter { i in
            recent[i].start >= start && !matcher.isWakeWord(recent[i].text)
                && !(WakeMatcher.isPrefix(recent[i].text) && i + 1 < recent.count && matcher.isWakeWord(recent[i + 1].text))
        }.map { recent[$0] }
    }

    /// All the words of the turn, when that is more than what the guards let through.
    private func lostWords(_ t: Turn, _ r: HeardResult? = nil) -> [HeardToken]? {
        var from = min(t.startedAt ?? t.floor, t.floor)
        // An answer may begin over the end of the question.
        if t.trigger == .followUp, let first = r?.tokens.first { from = min(from, first.start) }
        let all = spoken(since: max(ignoreBefore, from))
        return all.count > t.command.count && all.contains(where: echo.mayHold) ? all : nil
    }

    /// The name, also when it was said over a line. Jarvis never says its name, and its line leaves no pause in front of it.
    private func nameOverLine(_ r: HeardResult) -> WakeMatch? {
        guard let first = r.tokens.first else { return nil }
        let heard = recent.filter { $0.start >= ignoreBefore }
        for i in heard.indices where heard[i].start >= first.start - 5 && matcher.isWakeWord(heard[i].text) {
            let from = i > 0 && WakeMatcher.isPrefix(heard[i - 1].text) ? i - 1 : i
            // Behind words of the line no pause can be asked for. Behind other talk ("I told Jarvis ...") it can.
            let front = heard[..<from].suffix(3), own = front.filter { echo.holds($0) }.count
            let before = own * 2 > front.count ? nil : front.last.map(Words.plausibleEnd)
            if let m = matcher.match(Array(heard[from...]), previousSpeechEnd: before, prefixRequired: budget.prefixRequired(at: now)) { return m }
        }
        return nil
    }

    /// The words of an emergency, or nil when they are none or may be Jarvis' own.
    private func urgentWords(_ words: [HeardToken]) -> [HeardToken]? {
        guard let first = words.first, isUrgent(Words.join(words)) else { return nil }
        // Said in one breath with the name, which Jarvis never says. The first word may be stretched over a silence, so the second one tells.
        let name = recent.last { $0.start <= first.start && matcher.isWakeWord($0.text) }
        let called = name.map { words.count > 1 && words[1].start - Words.plausibleEnd($0) < Self.breath } ?? false
        if echo.mayHaveSaid(words, called: called) { return nil }
        let left = words.filter { !echo.holds($0) }
        return isUrgent(Words.join(left)) ? left : words
    }

    private mutating func heardVolatile(_ r: HeardResult, _ fx: inout [SessionEffect]) {
        let words = r.tokens.flatMap { $0.text.split(whereSeparator: \.isWhitespace).map(String.init) }
        if words.isEmpty { return clearVolatile() }
        if volatileWords.isEmpty { volatileSince = now }
        if words != volatileWords { volatileChanged = now }
        volatileWords = words
        guard turn == nil, let m = matcher.volatileMatch(words, prefixRequired: budget.prefixRequired(at: now)) else { return hearStop(unfinished: r, &fx) }
        // Volatile text carries no word times; text first seen while or right after Jarvis spoke waits for the final.
        switch state {
        case .armed where !echo.isEcho(volatileSince, tail: tail) && volatileSince >= ignoreBefore:
            break
        case .speaking where headphones && base == .armed && BuiltInCommand.match(m.command.joined(separator: " ")) == .stop:
            stopSpeech(&fx)
        default: return hearStop(unfinished: r, &fx)
        }
        turn = Turn(trigger: .wakeWord, confirmed: false, openedAt: now, floor: ignoreBefore, overSpeech: state == .speaking, lastSpeech: now)
        go(.attending, &fx)
    }

    // MARK: the second ear

    private mutating func earHeard(_ h: WakeEarHit, _ fx: inout [SessionEffect]) {
        let isNew = h.at > lastEar
        lastEar = max(lastEar, h.at)
        if var t = turn {
            // Still waiting for a request after a name that only this ear heard: a second call replaces the first.
            let waiting = t.rescued && (earWords(t) ?? t.command).isEmpty
            if isNew, h.standing, isForUs(h), waiting || !t.confirmed {
                t.ear = h; t.confirmed = false; t.rescued = false; t.command = []
            } else if let old = t.ear, old.at == h.at {
                var h = h
                if old.command == nil { h.command = nil }
                if t.rescued, h.command != old.command { t.lastSpeech = max(t.lastSpeech, now - Self.earLag) }
                t.ear = h
            }
            turn = t
            // Changed its mind about the only sign of a wake there was.
            if t.rescued, t.ear?.standing == false { unconfirmed(&fx) }
            return
        }
        guard isNew, state == .armed, h.standing, isForUs(h) else { return }
        turn = Turn(trigger: .wakeWord, confirmed: false, openedAt: now, floor: ignoreBefore, lastSpeech: now, ear: h)
        go(.attending, &fx)
        judgeEar(&fx)
    }

    private func isForUs(_ h: WakeEarHit) -> Bool {
        h.audioEnd > ignoreBefore && (h.hasPrefix || !budget.prefixRequired(at: now))
            && !echo.isEcho(h.audioEnd - 0.5, tail: tail) && !echo.isEcho(h.audioEnd, tail: tail)
    }

    /// The turn rests on the second ear. Once the first recogniser has finished the same stretch of speech, its words decide.
    private mutating func judgeEar(_ fx: inout [SessionEffect]) {
        guard var t = turn, let h = t.ear, lastFinalEnd >= h.audioEnd - 0.5 else { return }
        let words = recent.filter { $0.start >= h.onsetAt - 0.3 }
        guard let first = words.first else { return }
        if isVetoed(h) { return unconfirmed(&fx) }
        t.confirmed = true
        t.rescued = true
        t.startedAt = first.start
        t.floor = h.audioEnd - 0.25
        t.command = words.filter { !matcher.isWakeWord($0.text) && allowed($0, t) }
        t.lastSpeech = max(t.command.last.map(Words.plausibleEnd) ?? h.audioEnd, h.audioEnd)
        turn = t
    }

    private func isVetoed(_ h: WakeEarHit) -> Bool {
        if !h.standing { return true }
        let words = recent.filter { $0.start >= h.onsetAt - 0.3 }
        // The name further inside the sentence, or a sentence that had begun well before it.
        if words.prefix(while: { $0.start < h.audioEnd + 0.5 }).dropFirst(2).contains(where: { matcher.isWakeWord($0.text) }) { return true }
        if words.filter({ Words.plausibleEnd($0) <= h.audioEnd - 0.7 }).count >= 2 { return true }
        let named = words.first { !WakeMatcher.isPrefix($0.text) }
        return named.map { WakeMatcher.isLookalike($0.text) } ?? false
    }

    /// The first recogniser misheard the start of a rescued turn, and often what follows; the second one heard that part well.
    private func earWords(_ t: Turn) -> [HeardToken]? {
        guard t.rescued, let h = t.ear, let words = h.command else { return nil }
        // It sometimes loses words after the name; then the first one's are better.
        if t.command.count >= words.count + 2 || (words.isEmpty && BuiltInCommand.match(Words.join(t.command)) != nil) { return nil }
        return words.map { HeardToken($0, start: h.audioEnd, end: h.audioEnd) }
    }

    private func match(_ r: HeardResult, _ before: TimeInterval?) -> WakeMatch? {
        let over = turn?.overSpeech ?? false
        return matcher.match(r.tokens, previousSpeechEnd: before, prefixRequired: budget.prefixRequired(at: now)) {
            $0.start >= ignoreBefore && (over || !echo.isEcho($0.start, tail: tail) && !echo.runsInto($0, slack: 0))
        }
    }

    private func allowed(_ token: HeardToken, _ t: Turn) -> Bool {
        guard token.start >= t.floor, token.start >= ignoreBefore else { return false }
        if t.overSpeech && headphones { return true }
        return !echo.isEcho(token.start, tail: t.overSpeech ? 0 : tail)
    }

    private mutating func open(_ m: WakeMatch, overSpeech: Bool = false, _ fx: inout [SessionEffect]) {
        var t = Turn(trigger: .wakeWord, confirmed: true, openedAt: now, floor: m.start, overSpeech: overSpeech, lastSpeech: m.end)
        t.startedAt = m.start
        t.command = m.command.filter { allowed($0, t) }
        if let last = t.command.last { t.lastSpeech = Words.plausibleEnd(last) }
        turn = t
        go(.attending, &fx)
    }

    private func add(_ tokens: [HeardToken], to t: inout Turn) {
        var fresh = tokens.filter { allowed($0, t) }
        // The name again at the start of a turn ("Jarvis ... Jarvis, stop") is not part of the command.
        if t.command.isEmpty, !t.dictating, let m = matcher.volatileMatch(fresh.map(\.text)) {
            if t.startedAt == nil { t.startedAt = fresh[0].start }
            t.lastSpeech = Words.plausibleEnd(fresh[m.hasPrefix ? 1 : 0])
            fresh.removeFirst(m.hasPrefix ? 2 : 1)
            if t.trigger == .followUp { t.trigger = .wakeWord }
        }
        guard let last = fresh.last else { return }
        if t.startedAt == nil { t.startedAt = fresh[0].start }
        // The time for a request starts with the request, not with a name said seconds before it.
        if t.trigger == .wakeWord, t.command.isEmpty, !t.dictating { t.openedAt = now }
        t.command += fresh
        // The words that were waited for are here. A later pause is held anew.
        t.heldSince = nil
        t.lastSpeech = Words.plausibleEnd(last)
    }

    // MARK: the end of a turn

    private mutating func checkTurn(_ fx: inout [SessionEffect]) {
        guard var t = turn else { return }
        let age = now - t.openedAt
        if !t.confirmed {
            // The first recogniser finished this stretch and wrote nothing at all: nobody can say what was asked.
            let nothing = t.ear.map { lastFinalEnd >= $0.audioEnd && volatileWords.isEmpty && now - max(t.openedAt, voiceAt ?? 0) >= Self.earAlone } ?? false
            if age >= config.attendingCap || nothing { unconfirmed(&fx) }
            return
        }
        if t.dictating {
            if let drop = BuiltInCommand.dictationEnd(t.command) {
                t.command.removeLast(drop); turn = t
                return finish(&fx)
            }
            let quiet = now - max(t.lastSpeech, volatileWords.isEmpty ? 0 : volatileChanged)
            if quiet >= config.dictationSilence + config.resultCadence || age >= config.dictationCap { takeVolatile(); finish(&fx) }
            return
        }
        if t.trigger == .hotkey {
            if t.releasedAt == nil {
                if hotkeyHeld, age < config.dictationCap { return }
                t.releasedAt = now; turn = t
            }
            let released = t.releasedAt!
            // The last words before the release are still on their way.
            let flushed = volatileWords.isEmpty && (lastFinalEnd >= released - 0.3 || now - released >= 1.5)
            let stalled = !volatileWords.isEmpty && now - max(volatileChanged, released) >= config.volatileStall
            if flushed || stalled { takeVolatile(); finish(&fx) }
            return
        }
        if age >= config.attendingCap { takeVolatile(); return finish(&fx) }
        if !volatileWords.isEmpty {
            if now - volatileChanged >= config.volatileStall, volatileUsable(t) { takeVolatile(); finish(&fx) }
            return
        }
        if !(earWords(t) ?? t.command).isEmpty {
            guard now - t.lastSpeech >= config.endpointSilence else { return }
            if let voiceAt, now - voiceAt < config.endpointSilence {
                // Speaking again after a pause; the words are still on their way.
                if t.heldSince == nil { turn?.heldSince = now }
                if now - (t.heldSince ?? now) < config.voiceHoldCap { return }
            }
            finish(&fx)
            return
        }
        // The name alone.
        // A request that is being spoken when the time is up has no words yet.
        let speaking = voiceAt.map { now - $0 < Self.maxResultLag } ?? false
        if now - t.lastSpeech >= config.bareWakeCueAfter + config.bareWakeExtra + (speaking ? Self.maxResultLag : 0) {
            finish(&fx)
        } else if !t.cued, now - t.lastSpeech >= config.bareWakeCueAfter {
            turn?.cued = true
            fx.append(.cue(.listening))
        }
    }

    private func volatileUsable(_ t: Turn) -> Bool {
        guard volatileSince >= t.floor else { return false }
        if echo.isSpeaking { return false }
        return echo.lastEnd.map { volatileSince >= $0 + tail + Self.maxResultLag } ?? true
    }

    private mutating func takeVolatile() {
        guard var t = turn, !volatileWords.isEmpty, volatileUsable(t) else { return }
        add(volatileWords.map { HeardToken($0, start: volatileSince, end: volatileChanged) }, to: &t)
        turn = t
        // The final for these words is still to come; it must not count again.
        ignoreBefore = max(ignoreBefore, now)
        clearVolatile()
    }

    /// A line begins. What was finished before it is the user's.
    private mutating func proveWords() {
        guard !echo.isSpeaking, let n = turn?.command.count else { return }
        turn?.proven = n
    }

    /// Whether some of these words may be Jarvis' own. Then nobody can say what was asked, and nothing is done.
    private func isOwnVoice(_ t: Turn, _ words: [HeardToken]) -> Bool {
        if words.dropFirst(t.proven).contains(where: { echo.runsInto($0, slack: EchoGuard.slack) }) { return true }
        guard let first = words.first, t.proven == 0 else { return false }
        if t.trigger != .wakeWord, echo.isLateYes(words, before: recent, within: t.overLine ? config.speakerTail : Self.maxResultLag), !isUrgent(Words.join(words)) { return true }
        switch t.trigger {
        case .followUp: return echo.isLateEcho(Words.join(words), from: first.start, within: Self.maxResultLag)
        case .hotkey: return echo.isLateEcho(Words.join(words), from: first.start, within: config.speakerTail)
        case .wakeWord: return false
        }
    }

    /// Judged only once the whole request is there: a piece of a sentence says too little, and what is left of it could mean something else.
    private func isReworded(_ t: Turn) -> Bool {
        guard t.trigger == .followUp, !t.urgent, !t.dictating, !questionWaits, t.proven == 0, let first = t.command.first else { return false }
        return echo.isRewordedEcho(Words.join(t.command), from: first.start, within: Self.maxResultLag, config: config)
    }

    /// The question stays open, so the user can answer it once Jarvis is quiet.
    private mutating func dropOwnVoice(_ fx: inout [SessionEffect]) {
        if let t = turn { dropped = (t.startedAt ?? t.openedAt, t.trigger, recent.last.map(Words.plausibleEnd) ?? now) }
        turn = nil
        fx.append(.cue(.dismissed))
        if echo.isSpeaking { return go(.speaking, &fx) }
        if base == .armed, approvalLive { return openFollowUp(max(now, echo.lastEnd ?? now), &fx) }
        go(base, &fx)
    }

    private mutating func finish(_ fx: inout [SessionEffect]) {
        guard var t = turn else { return }
        dropped = nil
        let heardAll = t.urgent ? nil : lostWords(t)
        if !t.urgent, let words = earWords(t) { t.command = words; ignoreBefore = max(ignoreBefore, t.ear!.audioEnd) }
        ignoreBefore = max(ignoreBefore, lastFinalEnd)
        var text = Words.join(t.command)
        guard !Words.split(text).isEmpty else {
            if t.trigger == .wakeWord, !t.dictating, budget.recordBareWake(at: now) {
                fx.append(.announce(FixedLine.prefixRequired.rawValue))
            }
            return dismiss(&fx)
        }
        let own = !t.dictating && !t.urgent && (isOwnVoice(t, t.command) || isReworded(t) && !isUrgent(text))
        if t.dictating {
            // A long note is not thrown away for one word; only what Jarvis said itself is taken out.
            t.command.removeAll { echo.runsInto($0, slack: EchoGuard.slack) && echo.said($0.text, since: $0.start) }
            guard !t.command.isEmpty else { return dismiss(&fx) }
        } else if own, let kept = urgentWords(heardAll ?? t.command) {
            t.command = kept; t.urgent = true
        } else if own {
            // "Jarvis, stop" still silences a line that does not hold these words itself. It answers nothing.
            if t.trigger != .followUp, BuiltInCommand.match(text) == .stop, !echo.said(text, since: t.startedAt ?? t.openedAt) { stopSpeech(&fx) }
            return dropOwnVoice(&fx)
        }
        if t.urgent { text = Words.join(t.command); stopSpeech(&fx) }
        budget.recordCommand()
        // Pressing the key over a line ended it, so "cancel that" comes when it is quiet. It is about the line and nothing else.
        // Only a question that waits is answered by "cancel": with the plain word, because "cancel that" may be taken for "take back the last change".
        if !t.dictating, t.overLine, BuiltInCommand.onlySilences(text) {
            guard questionWaits, BuiltInCommand.cancels(text) else { return dismiss(&fx) }
            return submit("cancel", t, &fx)
        }
        if !t.dictating, let b = BuiltInCommand.match(text) {
            switch b {
            case .handsFreeOff:
                handsFree = false
                fx.append(.announce(FixedLine.handsFreeOff.rawValue))
                turn = nil
                return go(base, &fx)
            case .handsFreeOffFor(let span):
                turn = nil
                let line = startPause(span)
                if line == nil { handsFree = false }
                fx.append(.cue(.accepted))
                fx.append(.announce(line ?? FixedLine.handsFreeOff.rawValue))
                return go(base, &fx)
            case .listen(let rest):
                var d = t
                d.dictating = true
                d.ear = nil; d.rescued = false
                d.command = rest.isEmpty ? [] : Array(t.command.dropFirst())
                d.openedAt = now; d.lastSpeech = now; d.floor = max(d.floor, ignoreBefore)
                turn = d
                fx.append(.cue(.listening))
                return go(.dictating, &fx)
            case .stop, .neverMind:
                // "Cancel that" in a quiet room is about what was just done, not about talk. Whoever takes the request says what became of it.
                let overLine = echo.isSpeaking || echo.isEcho(t.startedAt ?? t.openedAt, tail: 0)
                stopSpeech(&fx)
                if BuiltInCommand.takesBack(text), !overLine { break }
                // While an approval waits, "cancel" is its answer and must reach the approval logic.
                if !approvalLive { return dismiss(&fx) }
            }
        }
        // Only where no name was needed: Jarvis never says its name, so a confirmed wake is never its own voice, and a correction
        // ("Jarvis, call the bank at seven") naturally repeats the reply before it.
        if t.trigger == .followUp, !t.urgent, echo.isSelfText(text, now: now, config: config) { return dismiss(&fx) }
        // The window after a stop is for the next request. Whatever waits for a yes was not heard to its end.
        if t.trigger == .followUp, !t.urgent, silencedAt != nil, EchoGuard.isBareYes(text) { return dismiss(&fx) }
        submit(t.dictating ? Words.join(t.command) : text, t, &fx)
    }

    private mutating func submit(_ text: String, _ t: Turn, _ fx: inout [SessionEffect]) {
        turn = nil
        questionWaits = false
        silencedAt = nil
        if t.rescued { rescuedRequests += 1 }
        fx.append(.cue(.accepted))
        fx.append(.submit(text: text, startedAt: t.startedAt ?? t.openedAt, trigger: t.trigger))
        go(.thinking, &fx)
    }

    private mutating func dismiss(_ fx: inout [SessionEffect]) {
        turn = nil
        fx.append(.cue(.dismissed))
        go(base, &fx)
    }

    private mutating func unconfirmed(_ fx: inout [SessionEffect]) {
        turn = nil
        if budget.recordUnconfirmed(at: now) { fx.append(.announce(FixedLine.noisyRoom.rawValue)) }
        go(base, &fx)
    }

    // MARK: timed "stop listening"

    /// The line to say, or nil when the end cannot be known (no wall clock) or hands-free is off anyway.
    private mutating func startPause(_ span: ListeningPause) -> String? {
        guard handsFree else { return nil }
        switch span {
        case .duration(let s):
            pause(for: s)
        case .until(let time):
            guard let wall, let end = time.next(after: wall.date.addingTimeInterval(now - wall.at), in: wall.zone) else { return nil }
            pause(for: end.timeIntervalSince(wall.date) - (now - wall.at))
        }
        return span.line(until: pausedUntilDate, in: wall?.zone ?? .current)
    }

    private mutating func pause(for seconds: TimeInterval) {
        pausedUntil = now + seconds
        pausedUntilDate = wall.map { $0.date.addingTimeInterval(now - $0.at + seconds) }
    }

    private mutating func endPause() { pausedUntil = nil; pausedUntilDate = nil }

    // MARK: states

    /// The latest line ends in a question.
    private var asks: Bool { lastSpoken.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") }

    private mutating func rest(afterSpeechAt t: TimeInterval, _ fx: inout [SessionEffect]) {
        if base == .armed, !questionCut, asks || approvalLive { openFollowUp(t, &fx) } else { go(base, &fx) }
    }

    private mutating func openFollowUp(_ t: TimeInterval, _ fx: inout [SessionEffect]) {
        followUpFloor = t + tail
        go(.followUp, &fx)
    }

    /// Hands-free went away or came back: a turn opened by the hotkey goes on, every other one is dropped.
    private mutating func dropPassiveTurnUnlessArmed(_ fx: inout [SessionEffect]) {
        if base != .armed { dropped = nil }
        if base != .armed, let t = turn, t.trigger != .hotkey { turn = nil; go(base, &fx) }
        if base != .armed, state == .followUp { go(base, &fx) }
        settle(&fx)
    }

    /// Moves between the resting states only.
    private mutating func settle(_ fx: inout [SessionEffect]) {
        switch state {
        case .off, .armed, .paused, .muted, .error: go(base, &fx)
        default: break
        }
    }

    private mutating func go(_ s: SessionState, _ fx: inout [SessionEffect]) {
        guard s != state else { return }
        state = s
        stateSince = now
        fx.append(.indicator(s))
    }

    /// Once per spoken line.
    private mutating func stopSpeech(_ fx: inout [SessionEffect]) {
        guard echo.isSpeaking, !stopRequested else { return }
        stopRequested = true
        fx.append(.stopSpeaking)
    }

    private mutating func clearVolatile() { volatileWords = []; stopsSeen = 0; stopsBefore = 0 }
}
