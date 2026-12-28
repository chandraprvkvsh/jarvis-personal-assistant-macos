import Foundation
import KitVoice

public extension SessionState {
    /// For the menu and the panel.
    var words: String {
        switch self {
        case .off: return "Push to talk"
        case .armed: return "Say \"Jarvis\""
        case .attending: return "Listening"
        case .dictating: return "Taking it down"
        case .thinking: return "Thinking"
        case .speaking: return "Speaking"
        case .followUp: return "Listening, no name needed"
        case .paused(let why): return "Not listening: \(why)"
        case .muted: return "Microphone off"
        case .error: return "Hands-free stopped working"
        }
    }
    /// One word for scripts.
    var key: String {
        switch self {
        case .off: return "off"
        case .armed: return "armed"
        case .attending: return "attending"
        case .dictating: return "dictating"
        case .thinking: return "thinking"
        case .speaking: return "speaking"
        case .followUp: return "followUp"
        case .paused: return "paused"
        case .muted: return "muted"
        case .error: return "error"
        }
    }
}

public struct SpokenTurn: Equatable, Sendable {
    public var text: String
    /// Capture-clock time of the first word that counts.
    public var startedAt: TimeInterval
    /// The least certain word, 0 to 1. nil = the recogniser gave none for these words: such a turn can approve nothing.
    public var confidence: Double?
    public var trigger: SubmitTrigger
    /// Many false wakes lately: an answer counts only with the name in front or the hotkey.
    public var noisy: Bool
    public init(text: String, startedAt: TimeInterval, confidence: Double?, trigger: SubmitTrigger, noisy: Bool = false) {
        self.text = text; self.startedAt = startedAt; self.confidence = confidence; self.trigger = trigger; self.noisy = noisy
    }
}

struct HeardWords {
    static let window: TimeInterval = 30
    private var words: [(bare: String, start: TimeInterval, confidence: Double?)] = []

    mutating func add(_ r: HeardResult) {
        guard r.isFinal else { return }
        for t in r.tokens { words += Self.split(t.text).map { ($0, t.start, t.confidence) } }
        forget(before: r.receivedAt - Self.window)
    }
    mutating func forget(before t: TimeInterval) { words.removeAll { $0.start < t } }

    /// nil unless the latest finished words since `start` end in exactly `text`, each with a confidence.
    func confidence(of text: String, since start: TimeInterval) -> Double? {
        let want = Self.split(text), have = words.filter { $0.start >= start - 0.001 }.suffix(want.count)
        guard !want.isEmpty, have.map(\.bare) == want else { return nil }
        let known = have.compactMap(\.confidence).filter { $0.isFinite && (0...1).contains($0) }
        return known.count == want.count ? known.min() : nil
    }

    private static func split(_ s: String) -> [String] { s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
}

public struct VoiceHost: Sendable {
    public var submit: @Sendable (SpokenTurn) -> Void
    public var cue: @Sendable (Cue) -> Void
    public var announce: @Sendable (FixedLine) -> Void
    public var state: @Sendable (SessionState) -> Void
    /// Hands-free cannot run (no permission, no model). It has been switched off.
    public var unavailable: @Sendable (VoiceError) -> Void
    public var say: @Sendable (String) -> Void
    /// The end of a timed "stop listening", to be kept across a restart. nil = none (any more).
    public var pausedUntil: @Sendable (Date?) -> Void
    /// "Stop", said before the answer to a request was spoken: that answer is not to be read out. The time is the capture clock's.
    public var hush: @Sendable (TimeInterval) -> Void
    /// A request was thrown away and nothing of it was submitted. With what was heard of it when that was surely meant for Jarvis: to be shown, not sent.
    public var lost: @Sendable (LostRequest, String) -> Void
    /// To be shown, not spoken.
    public var note: @Sendable (VoiceNote) -> Void
    /// Whether "stop" can be heard over Jarvis' own voice. Told at every start of the recogniser.
    public var spokenStop: @Sendable (Bool) -> Void
    /// Words that are never dropped as "not for me": a crisis or an emergency.
    public var isUrgent: @Sendable (String) -> Bool
    public init(isUrgent: @escaping @Sendable (String) -> Bool = { _ in false }, submit: @escaping @Sendable (SpokenTurn) -> Void, cue: @escaping @Sendable (Cue) -> Void, announce: @escaping @Sendable (FixedLine) -> Void,
                state: @escaping @Sendable (SessionState) -> Void, unavailable: @escaping @Sendable (VoiceError) -> Void,
                say: @escaping @Sendable (String) -> Void = { _ in }, pausedUntil: @escaping @Sendable (Date?) -> Void = { _ in },
                hush: @escaping @Sendable (TimeInterval) -> Void = { _ in }, lost: @escaping @Sendable (LostRequest, String) -> Void = { _, _ in }, note: @escaping @Sendable (VoiceNote) -> Void = { _ in }, spokenStop: @escaping @Sendable (Bool) -> Void = { _ in }) {
        self.spokenStop = spokenStop; self.lost = lost; self.note = note; self.isUrgent = isUrgent; self.say = say; self.pausedUntil = pausedUntil; self.hush = hush
        self.submit = submit; self.cue = cue; self.announce = announce; self.state = state; self.unavailable = unavailable
    }
}

/// Joins the pure session to the recogniser, the speech output and the app. All session work happens on one queue.
public final class VoiceController: @unchecked Sendable {
    /// For scripts and the probe. Holds state names and times, never what was heard.
    public struct Snapshot: Sendable {
        public var state: SessionState
        public var handsFree: Bool
        public var microphone: Bool
        public var restarts: Int
        public var now: TimeInterval
        /// Answers need the name in front.
        public var noisy: Bool
        public var pausedUntil: Date?
        public var log: [(at: TimeInterval, what: String)]
    }

    private let queue = DispatchQueue(label: "jarvis.voice.session", qos: .userInitiated)
    private var session: WakeSession
    private let now: @Sendable () -> TimeInterval
    /// The time on the wall and its zone. "Until five" needs it.
    private let wall: @Sendable () -> (date: Date, zone: TimeZone)
    private let speech: SpeechOut
    private let host: VoiceHost
    private let retryDelay: TimeInterval
    private let automaticTicks: Bool
    private var recognizer: Recognizing?
    private var timer: DispatchSourceTimer?
    private var activity: NSObjectProtocol?
    private var microphone = false
    private var handsFree = false
    private var pauseReason: String?
    private var headphones = false, outputDelay: TimeInterval = 0
    private var restarts = 0
    private var heard = HeardWords()
    private var heyFirst = false
    /// When a "hey" in front of something was said, for the last two minutes. Times only.
    private var heys: [TimeInterval] = []
    /// The same from the second recogniser, which knows only when the speech began.
    private var earHeys: [TimeInterval] = []
    private var rescued = 0
    private var toldPausedUntil: Date?
    private var talk = ConversationWindow()
    /// The microphone listens after a reply that asked for nothing.
    private var windowOnly = false
    private var shown = SessionState.off
    /// A request was handed over and its answer is not over: when that was.
    private var answeringSince: TimeInterval?
    private var silenced = 0
    /// The talk key went down then and is held.
    private var heldSince: TimeInterval?
    /// The turn that is open came through the talk key, which went down then. Outlives the release, because the last words come after it.
    private var keyTurn: TimeInterval?
    /// What was heard of the open turn, finished and unfinished. Memory only.
    private var saying = (done: "", open: "")
    private typealias EarWord = (text: String, seen: TimeInterval)
    private var earSaid = (done: [EarWord](), open: [EarWord]())
    /// The last request that went out without being urgent: its words may still come from the second recogniser.
    private var mayBeUrgent: (from: TimeInterval, sentAt: TimeInterval, trigger: SubmitTrigger)?
    private static let earLag: TimeInterval = 3
    /// Stretches of sound that never arrived.
    private var holes: [(from: TimeInterval, to: TimeInterval)] = []
    /// Said after an answer, and the recogniser has not yet said how sure it is of the words.
    private var uncertain: (text: String, startedAt: TimeInterval, after: ConversationWindow.After, until: TimeInterval)?
    /// Certainty that comes later than this is not waited for.
    private static let certaintyWait: TimeInterval = 2
    /// When a request was thrown away because the key was held too long. Nothing said before counts any more.
    private var discardedAt = -TimeInterval.infinity
    /// The line spoken last ended with a question mark.
    private var askedAloud = false
    /// When a line was sounding last, on the capture clock. `lineEnd` is nil while one does.
    private var lineStart: TimeInterval?, lineEnd: TimeInterval?
    /// Jarvis asked something by itself. Nobody was talking to it, so only a plain answer counts.
    private var offered = false
    private var log: [(at: TimeInterval, what: String)] = []

    public init(config: WakeConfig = WakeConfig(), speech: SpeechOut, host: VoiceHost, retryDelay: TimeInterval = 1, automaticTicks: Bool = true,
                wall: @escaping @Sendable () -> (date: Date, zone: TimeZone) = { (Date(), .current) }, now: @escaping @Sendable () -> TimeInterval) {
        self.wall = wall
        session = WakeSession(config: config)
        session.isUrgent = host.isUrgent
        self.speech = speech; self.host = host; self.retryDelay = retryDelay; self.automaticTicks = automaticTicks; self.now = now
        speech.onEvent { [weak self] e in
            guard let self else { return }
            let t = now()
            self.queue.async {
                switch e {
                case .planned(let text): self.recognizer?.expectEcho(true); self.process(.speechPlanned(at: t, text: text))
                case .began(let text):
                    self.askedAloud = text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
                    self.lineStart = t; self.lineEnd = nil
                    self.process(.speechBegan(at: t, text: text))
                case .ended:
                    self.recognizer?.expectEcho(false)
                    if self.lineStart != nil, self.lineEnd == nil { self.lineEnd = t }
                    self.process(.speechEnded(at: t))
                    // A line that never started (no voice) must not leave the turn open. Ignored in every other state.
                    self.process(.turnFinished)
                }
            }
        }
    }

    /// Set once, before hands-free is switched on.
    public func attach(_ r: Recognizing) { queue.sync { recognizer = r } }

    public func recognizer(_ e: RecognizerEvent) {
        queue.async { [self] in
            if case .heard(let r) = e, r.start >= discardedAt {
                let words = r.tokens.map(\.text).joined(separator: " ")
                // Until a turn opens only the latest words count: they are the ones that open it.
                if heldSince == nil, ![.attending, .dictating].contains(session.state) { saying = ("", "") }
                if r.isFinal { saying = (saying.done + " " + words, "") } else { saying.open = words }
            }
            dropHeldTooLong()
            switch e {
            case .heard(let r) where r.start < discardedAt, .overheard(let r) where r.start < discardedAt: break
            case .earHeard(let h) where h.onsetAt < discardedAt: break
            case .heard(let r):
                heard.add(r); noteHey(r)
                // "Pause Jarvis": the name comes last, so nothing woke up. Ending the listening is always safe.
                if r.isFinal, handsFree, [.armed, .attending, .followUp].contains(session.state), !speech.isBusy, ListeningOrder.isNamedPause(r.tokens.map(\.text).joined(separator: " ")) { return pauseByOrder() }
                hushable(r) { process(.heard(r)) }
                judgeUncertain()
            case .voice(let t): process(.voice(lastSpeechAt: t))
            case .earHeard(let h): if h.hasPrefix { earHeys.append(h.onsetAt) }; process(.earHeard(h))
            case .earWords(let r): hearEar(r)
            case .overheard(let r): hushable(r) { process(.overheard(r)) }
            case .secondEar(let on): note("second ear \(on ? "on" : "off")")
            case .spokenStop(let on): host.spokenStop(on)
            case .soundLost(let from, let to):
                note("sound missing")
                holes.removeAll { to - $0.to > 120 }
                holes.append((from, to))
            case .cut: note("sound missing, recogniser renewed"); breakTurn()
            case .stalled: breakTurn(); process(.recognizerStalled)
            case .failed(let why):
                note("recogniser failed")
                breakTurn()
                switch why {
                case .noPermission, .modelMissing, .unsupported:
                    handsFree = false
                    process(.setHandsFree(false))
                    host.unavailable(why)
                case .failed:
                    let event: SessionEvent = MicrophoneInput.isDeviceChange(why) ? .inputChanged : .recognizerStalled
                    queue.asyncAfter(deadline: .now() + retryDelay) { [self] in if microphone { process(event) } }
                }
            }
        }
    }

    /// `pausedUntil`: go on with a timed "stop listening" from before a restart. A time that has passed counts for nothing.
    public func setHandsFree(_ on: Bool, pausedUntil: Date? = nil) {
        queue.async { [self] in
            handsFree = on
            if on { process(.localTime(wall().date, wall().zone)) }
            let left = on ? pausedUntil?.timeIntervalSince(wall().date) ?? 0 : 0
            process(.setHandsFree(on), more: left > 0)      // the microphone must not open for a moment
            if left > 0 { process(.pauseListening(for: left)) }
            tellPause()
        }
    }
    /// The Mac woke up, or its clock or time zone changed.
    public func clockChanged() { queue.async { [self] in process(.localTime(wall().date, wall().zone)); tellPause() } }
    public func needsHeyFirst(_ on: Bool) { queue.async { [self] in heyFirst = on } }
    public func hotkeyDown() { queue.async { [self] in process(.hotkeyDown) } }
    /// The release of the key never came. Its turn is thrown away and the next press is a new one. Returns what was heard, to be shown.
    public func releaseLost() -> String {
        queue.sync {
            guard keyTurn != nil else { heldSince = nil; process(.hotkeyUp); return "" }
            let words = said
            forgetTurn(nil, reopen: true)
            return words
        }
    }
    public func hotkeyUp() { queue.async { [self] in process(.hotkeyUp) } }

    public func conditions(_ c: SystemConditions, wakeOnBattery: Bool) {
        queue.async { [self] in
            if c.headphones != headphones { headphones = c.headphones; process(.setHeadphones(headphones)) }
            if c.outputDelay != outputDelay { outputDelay = c.outputDelay; process(.setOutputDelay(outputDelay)) }
            let why = c.pauseReason(wakeOnBattery: wakeOnBattery)
            guard why != pauseReason else { return }
            pauseReason = why
            process(why.map(SessionEvent.systemPause) ?? .systemResume)
        }
    }

    /// After the Mac slept the audio engine may be dead.
    public func systemDidWake() { queue.async { [self] in process(.localTime(wall().date, wall().zone)); tellPause(); if microphone { breakTurn(); restart() } } }

    /// Opens the microphone anew, with other settings.
    public func renewMicrophone() { queue.async { [self] in if microphone { breakTurn(); restart() } } }

    /// The turn has been answered. `question` = Jarvis waits for a yes, no or choice. `goesOn` = the user may say the next thing without the
    /// name, once the answer has been spoken: only after a spoken turn that was no safety card, and not in a noisy room.
    public func turnFinished(question: Bool, goesOn: Bool = false) {
        queue.async { [self] in
            answeringSince = nil
            windowOnly = goesOn && !question && handsFree && !session.answersNeedName && talk.mayGoOn(at: now())
            offered = false
            // This order: after a "stop" no window opens for a question that was cut off.
            process(.questionWaits(question))
            process(.approvalLive(question || windowOnly))
            if !speech.isBusy { process(.turnFinished) }
            // Nothing was spoken, or too long ago: there is no window, and later lines open none.
            if windowOnly, session.state == .armed { windowOnly = false; process(.approvalLive(false)) }
        }
    }

    /// The question was answered on the screen: "cancel" over a line is about that line again.
    public func questionAnswered() { queue.async { [self] in process(.questionWaits(false)) } }

    /// A question that Jarvis asks unasked is about to be spoken.
    public func willOffer() { queue.async { [self] in offered = true } }

    public var snapshot: Snapshot {
        queue.sync { Snapshot(state: session.state, handsFree: handsFree, microphone: microphone, restarts: restarts, now: now(), noisy: session.answersNeedName, pausedUntil: session.pausedUntilDate, log: log) }
    }

    /// For tests: everything sent so far has been handled.
    func settle() { queue.sync {} }
    func tick() { queue.async { [self] in onTick() } }

    // MARK: on the queue

    private func onTick() {
        heard.forget(before: now() - HeardWords.window)
        process(.tick(now()))
        judgeUncertain()
        tellPause()
        if microphone { recognizer?.check() }
    }

    private func dropHeldTooLong() {
        guard let since = heldSince, now() - since >= session.config.dictationCap else { return }
        heldSince = nil
        guard session.state == .attending, !host.isUrgent(said) else { return }
        forgetTurn(.heldTooLong, reopen: true)
    }

    private var said: String { (saying.done + " " + saying.open).trimmingCharacters(in: .whitespaces) }

    /// Recognition broke off while something was being said. What comes after it must not stand for the whole.
    private func breakTurn() {
        guard [.attending, .dictating].contains(session.state) else { return }
        let words = said, key = keyTurn
        guard host.isUrgent(words) else { return forgetTurn(.soundMissing, reopen: false) }
        forgetTurn(nil, reopen: false)
        note("submit, broken off")
        host.submit(SpokenTurn(text: words, startedAt: key ?? now(), confidence: nil, trigger: key == nil ? .wakeWord : .hotkey, noisy: session.answersNeedName))
    }

    /// `reopen`: also closes and opens the microphone, so that nothing of the old words comes back. nil: the user is not told.
    private func forgetTurn(_ why: LostRequest?, reopen: Bool) {
        // Words after the name can be a film's; those of the talk key and of a dictation are the user's.
        let words = keyTurn != nil || session.state == .dictating ? said : ""
        note("turn thrown away")
        heldSince = nil; discardedAt = now(); saying = ("", "")
        process(.setMuted(true), more: !reopen); process(.setMuted(false))
        if let why { host.lost(why, words) }
    }

    /// Whether sound went missing within a request, or so close to it that its first or last word may be gone.
    private func hasHole(_ e: SessionEffect) -> Bool {
        guard case .submit(let text, let startedAt, let trigger) = e, !host.isUrgent(text) else { return false }
        // The start of words that were never finished is known two seconds too late.
        let from = max(startedAt - 2.5, trigger == .hotkey ? keyTurn ?? 0 : 0)
        return holes.contains { $0.to >= from }
    }

    /// The recogniser has finished the words now, or it is too late for that. The bar is the same as for words that were certain at once; what is
    /// taken this way still counts as uncertain, so it can approve nothing.
    private func judgeUncertain() {
        guard let u = uncertain else { return }
        // Unfinished words are first seen about a second after they were said.
        let sure = heard.confidence(of: u.text, since: u.startedAt - Self.certaintyWait)
        guard sure != nil || now() >= u.until else { return }
        uncertain = nil
        guard session.state == .thinking, ConversationWindow.judge(u.text, confidence: sure, after: u.after) == .take else {
            talk.over(); drop(sure == nil ? .unsure : .notForMe)
            return
        }
        if talk.isOn { talk.tookOne() } else { talk.named(at: now()) }
        note("submit followUp, certain now")
        answeringSince = now()
        host.state(.thinking); host.cue(.accepted)
        host.submit(SpokenTurn(text: u.text, startedAt: u.startedAt, confidence: nil, trigger: .followUp, noisy: session.answersNeedName))
        process(.approvalLive(false)); process(.questionWaits(false))
    }

    /// Ends the turn of a request that is not taken, and leaves a visible sign.
    private func drop(_ why: VoiceNote?) {
        queue.async { [self] in process(.approvalLive(false)); process(.turnFinished) }
        if let why { host.note(why) }
    }

    private func process(_ event: SessionEvent, more: Bool = false) {
        dropHeldTooLong()
        let at = now()
        switch event {
        case .hotkeyDown, .hotkeyUp, .setHandsFree, .systemPause, .systemResume, .recognizerStalled, .inputChanged, .localTime, .pauseListening: perform(session.handle(.tick(now())))
        default: break
        }
        perform(session.handle(event))
        if event == .hotkeyUp { heldSince = nil }
        if event == .hotkeyDown, heldSince == nil, session.state == .attending { heldSince = at; keyTurn = at; saying = ("", "") }
        guard !more else { return }
        let want = session.wantsMicrophone
        if want != microphone {
            microphone = want
            if want {
                activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "listening")
                recognizer?.open()
            } else {
                recognizer?.close()
                if let activity { ProcessInfo.processInfo.endActivity(activity) }
                activity = nil
            }
        }
        updateTimer()
    }

    /// What was said in the open microphone, when it was not meant for Jarvis or ends the talk. Such words go nowhere.
    private func isDropped(_ e: SessionEffect) -> Bool {
        guard case .submit(let text, let startedAt, let trigger) = e else { return false }
        var verdict = ConversationWindow.Verdict.take
        if trigger == .followUp, windowOnly || offered {
            let after: ConversationWindow.After = offered ? .offer : askedAloud ? .question : .statement
            let sure = heard.confidence(of: text, since: startedAt)
            verdict = ConversationWindow.judge(text, confidence: sure, after: after)
            // Would it count if it were certain? Then the finished words are waited for.
            if verdict == .ignore, sure == nil, !host.isUrgent(text), ConversationWindow.judge(text, confidence: 1, after: after) == .take {
                note("not certain yet")
                uncertain = (text, startedAt, after, now() + Self.certaintyWait)
                windowOnly = false; offered = false
                return true
            }
        } else if windowOnly, [.stop, .neverMind].contains(BuiltInCommand.match(text)), !ConversationWindow.takesBack(text) || overLine(startedAt) {
            verdict = .close
        }
        if verdict != .take, host.isUrgent(text) { verdict = .take }
        if verdict == .take, trigger == .followUp, talk.isOn { talk.tookOne() } else if verdict == .take { talk.named(at: now()) }
        windowOnly = false; offered = false
        guard verdict != .take else { return false }
        note(verdict == .close ? "talk over" : "not for me")
        talk.over()
        drop(verdict == .close ? nil : .notForMe)
        return true
    }

    /// Said over a line: that silences the line and does nothing else.
    private func overLine(_ t: TimeInterval) -> Bool { lineStart.map { t >= $0 && t < lineEnd ?? .infinity } ?? false }

    /// Hands-free goes off until the talk key or the menu, as after "stop listening".
    private func pauseByOrder() {
        note("pause")
        windowOnly = false; offered = false; handsFree = false
        process(.approvalLive(false)); process(.questionWaits(false)); process(.setHandsFree(false)); process(.turnFinished)
        note("announce \(FixedLine.handsFreeOff)")
        host.announce(.handsFreeOff)
    }
    /// Without the name only what came through the talk key or after the name counts: a film can say "pause" too.
    private func isPause(_ e: SessionEffect) -> Bool {
        guard case .submit(let text, _, let trigger) = e else { return false }
        return trigger == .followUp ? ListeningOrder.isNamedPause(text) : ListeningOrder.isPause(text)
    }

    /// "Jar, move that to eight" in the open microphone after a statement: what follows is judged as if nothing stood before it. It wakes nothing, and
    /// it is still no request with the name.
    private func withoutMisheardName(_ e: SessionEffect) -> SessionEffect {
        guard windowOnly, !offered, !askedAloud, case .submit(let text, let startedAt, .followUp) = e else { return e }
        return .submit(text: ConversationWindow.withoutMisheardName(text), startedAt: startedAt, trigger: .followUp)
    }

    private func hearEar(_ r: HeardResult) {
        let words = r.tokens.enumerated().map { i, t -> EarWord in (t.text, i < earSaid.open.count ? earSaid.open[i].seen : r.end) }
        if r.isFinal { earSaid = (earSaid.done.filter { now() - $0.seen <= session.config.dictationCap } + words, []) } else { earSaid.open = words }
        guard let m = mayBeUrgent else { return }
        guard now() - m.sentAt <= Self.earLag else { mayBeUrgent = nil; return }
        guard let words = urgentByEar(from: m.from, to: m.sentAt) else { return }
        mayBeUrgent = nil
        note("urgent by the second ear, late")
        host.submit(SpokenTurn(text: words, startedAt: m.from, confidence: nil, trigger: m.trigger, noisy: session.answersNeedName))
    }

    /// The transcript garbles Hinglish that the second recogniser, which writes other words from the same sound, often has right ("Abajineka mon
    /// nahi" for "ab jeene ka mann nahi"). Its words count only when they ask for a safety card, and never those said while Jarvis was speaking.
    private func urgentByEar(from: TimeInterval, to: TimeInterval) -> String? {
        let tail = session.config.speakerTail
        let words = (earSaid.done + earSaid.open).filter { t in
            t.seen >= max(from, discardedAt) && t.seen <= to && !(lineStart.map { t.seen >= $0 && t.seen < (lineEnd ?? .infinity) + tail } ?? false)
        }.map(\.text).joined(separator: " ")
        return !words.isEmpty && host.isUrgent(words) ? words : nil
    }
    /// A request that is urgent only in the words of the second recogniser goes out in those words, so nothing after this drops it.
    private func heedingEar(_ e: SessionEffect) -> SessionEffect {
        guard case .submit(let text, let startedAt, let trigger) = e else { return e }
        mayBeUrgent = nil
        guard !host.isUrgent(text) else { return e }
        guard let words = urgentByEar(from: startedAt, to: now()) else { mayBeUrgent = (startedAt, now(), trigger); return e }
        note("urgent by the second ear")
        return .submit(text: words, startedAt: startedAt, trigger: trigger)
    }

    private func perform(_ given: [SessionEffect]) {
        let all = given.map(heedingEar).map(withoutMisheardName)
        var effects = all
        if all.contains(where: isPause) {
            effects.removeAll { switch $0 { case .submit, .indicator(.thinking): return true; default: return false } }
            queue.async { [self] in pauseByOrder() }
        }
        if all.contains(where: isDropped) {
            effects.removeAll { switch $0 { case .submit, .cue, .indicator(.thinking): return true; default: return false } }
        } else if let e = all.first(where: hasHole), case .submit(let text, _, let trigger) = e {
            effects.removeAll { switch $0 { case .submit, .cue, .indicator(.thinking): return true; default: return false } }
            note("sound missing, dropped")
            drop(nil); host.lost(.soundMissing, trigger == .hotkey ? text : "")
        }
        for e in effects {
            switch e {
            case .submit(_, let startedAt, .wakeWord) where heyFirst && !saidHey(startedAt):
                note("no hey, dropped")
                drop(.needsHey)
            case .submit(let text, let startedAt, let trigger):
                if session.rescuedRequests > rescued { rescued = session.rescuedRequests; note("woken by the second ear") }
                note("submit \(trigger.rawValue)")
                answeringSince = now()
                host.submit(SpokenTurn(text: text, startedAt: startedAt, confidence: heard.confidence(of: text, since: startedAt), trigger: trigger, noisy: session.answersNeedName))
                // The last question is answered or passed over; `turnFinished` says whether a new one is waiting.
                queue.async { [self] in process(.approvalLive(false)); process(.questionWaits(false)) }
            case .stopSpeaking: silenced += 1; note("stop speaking"); speech.stopNow()
            case .cue(let c): note("cue \(c.rawValue)"); host.cue(c)
            case .indicator(.muted): break       // only for a moment, in `dropHeldTooLong`
            case .indicator(let s):
                note(s.key); host.state(s)
                if s != .attending, s != .dictating { keyTurn = nil }
                // The microphone closed and nobody answered: the app drops the question now.
                if s == .armed, shown == .followUp { queue.async { [self] in process(.questionWaits(false)) } }
                shown = s
                // Nobody went on: from now on the name is needed, and later lines open nothing.
                if s == .armed { offered = false }
                if windowOnly, s == .armed { windowOnly = false; queue.async { [self] in process(.approvalLive(false)) } }
            case .announce(let line):
                guard let fixed = FixedLine(rawValue: line) else { note("announce pause"); host.say(line); tellPause(); continue }
                note("announce \(fixed)")
                if fixed == .handsFreeOff { handsFree = false }
                host.announce(fixed)
            case .restartRecognizer: if microphone { restart() }
            }
        }
    }

    private func hushable(_ r: HeardResult, _ handle: () -> Void) {
        let before = silenced
        handle()
        guard handsFree, let since = answeringSince, r.start >= since else { return }
        let said = overLine(r.start) ? silenced > before && session.state != .attending
            : ListeningOrder.isHush(r.tokens.map(\.text).joined(separator: " "))
        guard said else { return }
        note("hush")
        host.hush(r.start)
    }

    private func tellPause() {
        guard session.pausedUntilDate != toldPausedUntil else { return }
        toldPausedUntil = session.pausedUntilDate
        host.pausedUntil(toldPausedUntil)
    }

    private func saidHey(_ start: TimeInterval) -> Bool {
        earHeys.removeAll { start - $0 > 120 }
        return heys.contains { abs($0 - start) < 0.001 } || earHeys.contains { $0 - 0.35 <= start && start <= $0 + 2 }
    }

    private func noteHey(_ r: HeardResult) {
        guard r.isFinal else { return }
        heys.removeAll { r.receivedAt - $0 > 120 }
        for t in r.tokens {
            guard let first = t.text.split(whereSeparator: \.isWhitespace).first else { continue }
            if WakeMatcher.prefixes.contains(first.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)) { heys.append(t.start) }
        }
    }

    private func restart() { restarts += 1; note("restart"); recognizer?.restart() }

    private func note(_ what: String) { log.append((now(), what)); if log.count > 300 { log.removeFirst(100) } }

    private func updateTimer() {
        let need: Bool
        // `.error` ends by itself after a while, and only a tick can tell it.
        switch session.state { case .off, .muted: need = false; default: need = automaticTicks }
        if need, timer == nil {
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.1, repeating: 0.1, leeway: .milliseconds(20))
            t.setEventHandler { [weak self] in self?.onTick() }
            timer = t
            t.resume()
        } else if !need, let t = timer { t.cancel(); timer = nil }
    }
}
