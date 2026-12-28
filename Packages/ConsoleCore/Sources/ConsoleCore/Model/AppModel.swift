import Foundation
import KitAdvice
#if canImport(Combine)
import Combine
#endif

@MainActor
public final class AppModel {
    // MARK: observable state
    public private(set) var voice = VoiceStateMachine() { willSet { changed() } }
    public private(set) var statusLine = "" { willSet { changed() } }
    public private(set) var partialTranscript = "" { willSet { changed() } }
    public private(set) var overview: Overview? { willSet { changed() } }
    public private(set) var overviewError: String? { willSet { changed() } }
    public private(set) var services: [ServiceRow] = [] { willSet { changed() } }
    public private(set) var servicesError: String? { willSet { changed() } }
    public private(set) var servicesBusy: Set<String> = [] { willSet { changed() } }
    public private(set) var pendingStop: ServiceRow? { willSet { changed() } }
    public private(set) var adviceStatus: AdviceStatus = .unknown { willSet { changed() } }
    public internal(set) var conversation: [ConversationTurn] = [] { willSet { changed() } }
    public private(set) var crisisCard: CrisisCard? { willSet { changed() } }
    public private(set) var pendingApprovals: [PendingApproval] = [] { willSet { changed() } }
    public private(set) var thinking = false { willSet { changed() } }
    public private(set) var connectionWarning: String? { willSet { changed() } }
    public var quickDraft = QuickDraft(kind: .task) { willSet { changed() } }
    public private(set) var quickStatus: String = "" { willSet { changed() } }
    public private(set) var quickFieldError: QuickFieldError? { willSet { changed() } }
    public private(set) var quickRequestID: String = RequestID.make() { willSet { changed() } }
    private var quickBoundFingerprint: String?
    public private(set) var quickBusy = false { willSet { changed() } }

    // MARK: dependencies
    public let settings: AppSettings
    let data: ConsoleDataSource
    let serviceControl: ServiceControlling?
    let backend: AssistantBackend?
    let crisis: CrisisDetecting
    let recognizer: SpeechRecognizing?
    let synthesizer: SpeechSynthesizing?
    let notifier: Notifying?
    public let approvals: VoiceApprovalManager
    let now: () -> Date
    let monotonic: () -> TimeInterval
    let calendar: Calendar
    /// Supplies screen-lock / call state for spoken approvals. nil values = unknown = no voice approval.
    public var systemState: () -> (screenLocked: Bool?, inCall: Bool?) = { (nil, nil) }
    public var killSwitchOn: () -> Bool = { false }
    public var routeIsHeadphones: () -> Bool? = { nil }
    public var repliesGatedByServer = true
    public var vitalis: VitalisSafetyChecking?
    private var cardShownAt: TimeInterval?
    /// The same for a medical emergency card that asked nothing: a stray yes or no must not reach the backend or an approval.
    private var emergencyShownAt: TimeInterval?
    /// The app's own check for medical emergencies, on top of the built-in one. It can add cards, never remove one.
    public var emergencyCheck: EmergencyDetecting?

    private var lastSpeech: RecognizedSpeech?
    /// What opened the capture that is running, and the one `lastSpeech` came from. nil = unknown (no class B approval).
    private var captureTrigger: VoiceTrigger?
    private var lastTrigger: VoiceTrigger?
    /// `listening` was opened by `wakeTriggered`: the hands-free stream holds the audio, `recognizer` was never started.
    private var streamListening = false
    private var nextSpeakChallengeID: String?
    private var challengeTokens: [Int: String] = [:]
    private var heldForDigest = 0
    /// The reply that is being written right now, and the one whose sentence is being handed to the voice (LiveReply.swift).
    var live: LiveReply?
    var speaking: LiveReply?
    /// For a door that shows or speaks a reply while it is written.
    public var onLiveReply: ((LiveReplyEvent) -> Void)?

    public init(settings: AppSettings, data: ConsoleDataSource, serviceControl: ServiceControlling?, backend: AssistantBackend?,
                crisis: CrisisDetecting, recognizer: SpeechRecognizing?, synthesizer: SpeechSynthesizing?, notifier: Notifying?,
                approvals: VoiceApprovalManager? = nil, now: @escaping () -> Date = { Date() },
                monotonic: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, calendar: Calendar = .current,
                connectionWarning: String? = nil) {
        self.settings = settings; self.data = data; self.serviceControl = serviceControl; self.backend = backend
        self.crisis = crisis; self.recognizer = recognizer; self.synthesizer = synthesizer; self.notifier = notifier
        self.approvals = approvals ?? VoiceApprovalManager(now: monotonic)
        self.now = now; self.monotonic = monotonic; self.calendar = calendar
        self.connectionWarning = connectionWarning
        voice = VoiceStateMachine(bargeInAllowed: false)
        if settings.muted { _ = voice.handle(.mute) }
        synthesizer?.onFinished = { [weak self] token, at in self?.utteranceFinished(token: token, at: at) }
        synthesizer?.onCancelled = { [weak self] in self?.readbacksCancelled(); self?.stopLiveReply(); self?.apply(self?.mutateVoice(.speechCancelled) ?? []) }
        recognizer?.onPartial = { [weak self] text in self?.partialTranscript = text }
    }

    private func changed() {
        #if canImport(Combine)
        objectWillChange.send()
        #endif
    }

    // MARK: voice

    public var phase: ListeningPhase { voice.phase }

    /// Talk key pressed (Carbon hotkey, the window button, or the menu item).
    public func talkDown() {
        voice.bargeInAllowed = BargeInPolicy.allowed(headphoneModeOn: settings.headphoneMode, routeIsHeadphones: routeIsHeadphones())
        apply(mutateVoice(.tick(monotonic())))
        if streamListening, phase == .listening { _ = mutateVoice(.reset) }   // the key takes over a wake turn
        openCapture(.triggerDown(.pushToTalk), trigger: .pushToTalk)
    }

    /// The trigger is recorded only when this event really opened the microphone: a key pressed during a barge-in capture does not
    /// turn that capture into a hotkey turn.
    private func openCapture(_ event: VoiceEvent, trigger: VoiceTrigger) {
        let before = phase
        let effects = mutateVoice(event)
        if before != .listening, phase == .listening { stopLiveReply(); captureTrigger = trigger; streamListening = false }
        apply(effects)
    }

    /// The hands-free session heard the wake word: show "Listening". Its stream already holds the audio, so `recognizer` is not
    /// started. End the turn with `submitVoice`, or with `resetVoice` when nothing followed. False = not now (muted, paused, busy).
    @discardableResult
    public func wakeTriggered() -> Bool {
        apply(mutateVoice(.tick(monotonic())))
        guard phase != .listening else { return false }
        let effects = mutateVoice(.triggerDown(.wakeWord))
        let opened = phase == .listening
        if opened { stopLiveReply(); streamListening = true; captureTrigger = nil; partialTranscript = "" }
        apply(effects.filter { $0 != .startCapture })
        return opened
    }

    /// One finished utterance from the hands-free session (wake word, follow-up window, or the talk key held on its stream). Runs the
    /// same ordered gates as every other turn. `speech.startedAt` must be on this model's monotonic clock (audio time of the first
    /// word), and an unknown confidence approves nothing. False = no turn was started (muted, paused, busy, or the key owns it).
    @discardableResult
    public func submitVoice(_ speech: RecognizedSpeech, trigger: VoiceTrigger) async -> Bool {
        apply(mutateVoice(.tick(monotonic())))
        let keyCapture = phase == .listening && !streamListening
        let before = phase
        let effects = keyCapture ? [] : mutateVoice(.heardTurn(trigger))
        guard before != .thinking, phase == .thinking else {
            // The words were heard, so they still get the crisis gate; nothing else happens to them.
            if phase != .muted, let card = safetyCard(for: TextClean.clean(speech.text)) { showCrisis(card, spoken: !keyCapture) }
            return false
        }
        streamListening = false
        apply(effects)
        await handleOwnerText(speech.text, source: .voice, speech: speech, trigger: trigger)
        return true
    }

    public func talkUp() { apply(mutateVoice(.triggerUp)) }

    public func setMuted(_ m: Bool) {
        settings.muted = m
        apply(mutateVoice(m ? .mute : .unmute))
    }

    /// Heard speech while Jarvis talks (only wired by the platform when headphone mode is on).
    public func heardBargeIn() {
        voice.bargeInAllowed = BargeInPolicy.allowed(headphoneModeOn: settings.headphoneMode, routeIsHeadphones: routeIsHeadphones())
        openCapture(.bargeIn, trigger: .followUp)
    }

    public func voicePermissionMissing(_ what: String) { apply(mutateVoice(.permissionMissing(what))) }
    public func resetVoice() { apply(mutateVoice(.reset)) }

    private func mutateVoice(_ e: VoiceEvent) -> [VoiceEffect] { voice.handle(e) }

    /// The voice was stopped: what was queued with it, read-backs too, is never heard to its end.
    private func readbacksCancelled() {
        for cid in challengeTokens.values { approvals.readbackCancelled(challengeID: cid) }
        challengeTokens = [:]
    }

    private func utteranceFinished(token: Int, at: TimeInterval) {
        voiceDone(token)
        if let cid = challengeTokens.removeValue(forKey: token) { approvals.readbackFinished(challengeID: cid, at: at) }
        // The listening state leaves "speaking" only when nothing else is queued (and then the echo tail starts).
        if synthesizer?.isSpeaking != true { apply(mutateVoice(.speechFinished(at: at))) }
    }

    func apply(_ effects: [VoiceEffect]) {
        for e in effects {
            switch e {
            case .startCapture:
                partialTranscript = ""
                do { try recognizer?.begin() } catch {
                    apply(mutateVoice(.permissionMissing(Self.recognizerMessage(error))))
                }
                if recognizer == nil { apply(mutateVoice(.permissionMissing("voice input is not set up"))) }
            case .stopCapture:
                guard let recognizer else { continue }
                let trigger = captureTrigger
                Task { @MainActor in
                    let heard = await recognizer.finish()
                    self.lastSpeech = heard; self.lastTrigger = trigger
                    self.partialTranscript = ""
                    self.apply(self.mutateVoice(.transcript(heard.text)))
                }
            case .cancelCapture:
                recognizer?.cancel(); partialTranscript = ""
            case .submit(let text):
                let heard = lastSpeech, trigger = lastTrigger
                Task { @MainActor in await self.handleOwnerText(text, source: .voice, speech: heard, trigger: trigger) }
            case .speak(let text):
                approvals.noteSpoken(text)
                let cid = nextSpeakChallengeID; nextSpeakChallengeID = nil
                if let synthesizer {
                    let token = synthesizer.speak(text)
                    speaking?.tokens.insert(token)
                    if let cid { challengeTokens[token] = cid }
                } else {
                    // No audio out: the read-back is "finished" now; the user reads it on screen.
                    if let cid { approvals.readbackFinished(challengeID: cid, at: monotonic()) }
                    apply(mutateVoice(.speechFinished(at: monotonic())))
                }
            case .stopSpeaking:
                stopLiveReply()
                synthesizer?.stop()
            case .announce(let text):
                statusLine = text
            }
        }
    }

    static func recognizerMessage(_ e: Error) -> String {
        switch e as? RecognizerError {
        case .notAuthorized(let what)?: return "\(what) permission is off"
        case .onDeviceUnavailable?: return "on-device recognition is not available for this language"
        case .unavailable?: return "speech recognition is unavailable right now"
        case .failed?: return "speech recognition failed"
        case nil: return "voice input failed"
        }
    }

    /// Speak a reply, honouring mute. Text always shows in the conversation too.
    func say(_ text: String, challengeID: String? = nil) {
        nextSpeakChallengeID = challengeID
        apply(mutateVoice(.replyReady(text)))
        // Muted or listening: nothing was spoken, so no voice window opens (the approval stays on screen).
        if let cid = nextSpeakChallengeID { approvals.readbackCancelled(challengeID: cid) }
        nextSpeakChallengeID = nil
    }

    // MARK: owner text (typed box or voice)

    public func submitTyped(_ text: String) async { await handleOwnerText(text, source: .typed, speech: nil, trigger: nil) }

    private func safetyCard(for full: String) -> CrisisCard? {
        let scalars = full.unicodeScalars
        let parts = TurnCap.exceeds(full) ? [String(String.UnicodeScalarView(scalars.prefix(TurnCap.maxBytes))),
                                             String(String.UnicodeScalarView(scalars.suffix(TurnCap.maxBytes)))] : [full]
        return safetyCard(anyOf: parts)
    }
    private func safetyCard(anyOf parts: [String]) -> CrisisCard? {
        let region = settings.region
        let hits = parts.filter(crisis.isCrisis)
        let selfHarm = hits.contains { AdviceCrisis.family($0) != "medical" }
        let plugged = parts.lazy.compactMap { self.emergencyCheck?.emergencyCard(for: $0, region: region) }.first
        if var card = plugged ?? (hits.contains { AdviceCrisis.family($0) == "medical" } ? EmergencyCopy.card(region: region) : nil) {
            card.emergency = true
            return selfHarm ? EmergencyCopy.withSupport(card, region: region) : card
        }
        return hits.isEmpty ? nil : CrisisCopy.card(region: region)
    }

    /// Typed turns never touch the voice state machine; voice turns end in `say`, which moves thinking -> speaking -> idle.
    func handleOwnerText(_ raw: String, source: TurnSource, speech: RecognizedSpeech?, trigger: VoiceTrigger?) async {
        // The crisis gate sees the whole turn; only then is the text cut to 4000 characters, and a turn over 8 KiB gets a fixed reply
        // with no backend call.
        let full = TextClean.clean(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        let tooLong = TurnCap.exceeds(full)
        let card = safetyCard(for: full)
        let text = String(full.prefix(4000))
        guard !text.isEmpty else {
            if source == .voice { apply(mutateVoice(.reset)) }
            return
        }

        // 0. a medical emergency does not wait for an approval answer; the approval stays on screen, so a later "yes" approves nothing
        if let card, card.emergency == true {
            if let id = approvals.liveApprovalID { approvals.decidedElsewhere(approvalID: id) }
            showCrisis(card, spoken: source == .voice)
            return
        }

        // 1. spoken approval answers
        if source == .voice, approvals.hasLiveChallenge {
            let r = approvals.heard(text, startedAt: speech?.startedAt ?? monotonic(), confidence: speech?.confidence,
                                    conditions: conditions(trigger: trigger))
            switch r {
            case .notForUs: break
            case .swallowed:
                apply(mutateVoice(.reset)); statusLine = "Waiting for the approval answer."
                return
            case .say(let line, _):
                appendJarvis(line, excluded: true); say(line); return
            case .approved(let id, let digest):
                await approveNow(id: id, digest: digest, spoken: true); return
            case .rejected(let id):
                await rejectNow(id: id, spoken: true); return
            case .cancelled:
                appendJarvis(VoiceApprovalManager.leftOnScreen, excluded: true); say(VoiceApprovalManager.leftOnScreen); return
            }
        }

        // 2. crisis gate: nothing stored, nothing sent
        let afterCard = cardShownAt, afterEmergency = emergencyShownAt
        cardShownAt = nil; emergencyShownAt = nil
        if let card {
            showCrisis(card, spoken: source == .voice)
            return
        }

        // 2b. the answer to the card's offer to stay: a fixed reply, no model, kept out of every model context
        func justAfter(_ at: TimeInterval?) -> Bool { at.map { monotonic() - $0 <= TimeInterval(Crisis.stayWindowSeconds) } ?? false }
        if justAfter(afterCard) || justAfter(afterEmergency), let answer = CrisisCopy.stayReply(text) {
            let stay = justAfter(afterCard) ? answer : EmergencyCopy.followUp(region: settings.region)
            conversation.append(ConversationTurn(role: .owner, text: text, at: now(), excludedFromModel: true))
            appendJarvis(stay, excluded: true)
            if source == .voice { say(stay) }
            return
        }

        // 3. the assistant
        conversation.append(ConversationTurn(role: .owner, text: text, at: now()))
        if tooLong {
            appendJarvis(TurnCap.tooLong); if source == .voice { say(TurnCap.tooLong) }
            return
        }
        guard let backend else {
            let line = "I can't answer yet: the assistant is not connected. Finish setup first."
            appendJarvis(line); if source == .voice { say(line) }
            return
        }
        thinking = true
        defer { thinking = false }
        if source == .voice, isAdviceTurn(text) { say(AdviceVoice.ackPhrase) }
        do {
            let history = conversation.filter { !$0.excludedFromModel }
            let writing = LiveReply(source: source)
            live = writing
            defer { if live === writing { live = nil }; if writing.state == .open { writing.state = .over }; writing.wake() }
            let reply = try await backend.reply(to: text, source: source, history: Array(history.suffix(20)), release: ReplyRelease { [weak self] s in await self?.release(s, writing) ?? false })
            if let card = reply.crisis {
                // The backend's gate fired after ours: drop the user's turn from the visible history too.
                conversation.removeAll { $0.role == .owner && $0.text == text || $0.id == writing.turnID }
                showCrisis(card, spoken: source == .voice)
                return
            }
            if writing.turnID != nil || reply.blocked {
                await finish(writing, reply)
                for p in reply.proposals { propose(p, fromVoice: source == .voice, trigger: trigger) }
                return
            }
            let first = ReplyGate.local(reply.text, serverGated: repliesGatedByServer)
            let shown = first.needsVitalis ? await ReplyGate.gate(reply.text, serverGated: false, vitalis: vitalis) : first.text
            appendJarvis(shown, messageID: reply.messageID)
            if source == .voice { say(shown) }
            for p in reply.proposals { propose(p, fromVoice: source == .voice, trigger: trigger) }
        } catch {
            let line = "That didn't work: \(Self.plain(error))."
            appendJarvis(line); if source == .voice { say(line) }
        }
    }

    private func appendJarvis(_ text: String, messageID: Int? = nil, excluded: Bool = false) {
        conversation.append(ConversationTurn(role: .jarvis, text: text, at: now(), messageID: messageID, excludedFromModel: excluded))
    }

    private func showCrisis(_ card: CrisisCard, spoken: Bool) {
        if live?.turnID != nil { stopLiveReply(); if live?.source == .voice { synthesizer?.stop() } }     // an answer that is still being said makes way
        crisisCard = card
        cardShownAt = card.offersToStay ? monotonic() : nil
        emergencyShownAt = card.offersToStay ? nil : monotonic()
        guard spoken else { return }
        if phase == .listening { resetVoice() }      // `say` is silent while the microphone is open, and this must be heard
        say(card.emergency == true ? EmergencyCopy.spoken(card, region: settings.region) : CrisisCopy.spokenCard(region: settings.region).joined(separator: " "))
    }

    /// The rules-only intent of a turn (no model, no router): ADVISE gets the spoken acknowledgement.
    private func isAdviceTurn(_ text: String) -> Bool {
        let tz = calendar.timeZone, t = now()
        let clf = IntentClassifier(router: nil, clock: { WallClock(date: t, timeZone: tz) })
        return clf.decideRules(text).kind == .ADVISE
    }
    public func dismissCrisis() { crisisCard = nil }

    @discardableResult
    public func answerCrisisOffer(yes: Bool) -> String? {
        guard let at = cardShownAt, monotonic() - at <= TimeInterval(Crisis.stayWindowSeconds) else { return nil }
        cardShownAt = nil
        let stay = yes ? Crisis.stayYes : Crisis.stayNo
        appendJarvis(stay, excluded: true)
        return stay
    }

    /// "What I used" disclosure for one reply.
    public func loadContext(for turnID: UUID) async {
        guard let i = conversation.firstIndex(where: { $0.id == turnID }), let mid = conversation[i].messageID else { return }
        do {
            let ctx = try await data.messageContext(mid)
            if let j = conversation.firstIndex(where: { $0.id == turnID }) { conversation[j].context = ctx }
        } catch {
            statusLine = "What I used is not available: \(Self.plain(error))."
        }
    }

    // MARK: approvals

    func conditions(trigger: VoiceTrigger?) -> ApprovalConditions {
        let s = systemState()
        return ApprovalConditions(killSwitchOn: killSwitchOn(), screenLocked: s.screenLocked, inCall: s.inCall, halfDuplex: !voice.bargeInAllowed,
                                  headphonesVerified: routeIsHeadphones() == true && settings.headphoneMode,
                                  voiceApprovalsEnabled: settings.voiceApprovals, trigger: trigger)
    }

    func propose(_ p: ProposedAction, fromVoice: Bool, trigger: VoiceTrigger?) {
        var pending = PendingApproval(action: p, voiceClass: .physical, readback: nil, challengeID: nil)
        if fromVoice, case .spoken(let cid, let readback, let cls) = approvals.offer(p, conditions: conditions(trigger: trigger)) {
            pending.voiceClass = cls; pending.readback = readback; pending.challengeID = cid
            pendingApprovals.append(pending)
            appendJarvis(readback, excluded: true)
            say(readback, challengeID: cid)
        } else {
            pendingApprovals.append(pending)
            appendJarvis("I've left it for you on screen: \(VoiceApprovalManager.safePreview(p.preview)).", excluded: true)
        }
    }

    /// The Approve BUTTON (physical). The only path for health, desktop and console actions.
    public func approveTapped(_ id: String) async {
        guard let p = pendingApprovals.first(where: { $0.id == id }) else { return }
        approvals.decidedElsewhere(approvalID: id)
        await approveNow(id: id, digest: p.action.argsDigest, spoken: false)
    }

    public func rejectTapped(_ id: String) async {
        approvals.decidedElsewhere(approvalID: id)
        await rejectNow(id: id, spoken: false)
    }

    private func approveNow(id: String, digest: String, spoken: Bool) async {
        guard let p = pendingApprovals.first(where: { $0.id == id }) else { return }
        // A spoken approval can never approve a physical-only action, even if a bug produced a challenge for one.
        if spoken && VoiceApprovalPolicy.voiceClass(tool: p.action.tool, dataClass: p.action.dataClass, origin: p.action.origin) == .physical {
            say(VoiceApprovalManager.leftOnScreen); return
        }
        guard digest == p.action.argsDigest else { say(VoiceApprovalManager.leftOnScreen); return }
        pendingApprovals.removeAll { $0.id == id }
        guard let backend else { return }
        do {
            let line = try await backend.approve(approvalID: id, argsDigest: digest)
            appendJarvis(line); if spoken { say(line) }
        } catch {
            let line = "It was approved but did not run: \(Self.plain(error))."
            appendJarvis(line); if spoken { say(line) }
        }
    }

    private func rejectNow(id: String, spoken: Bool) async {
        guard let at = pendingApprovals.firstIndex(where: { $0.id == id }) else { if spoken { resetVoice() }; return }
        var card = pendingApprovals.remove(at: at)
        var line = "Okay, rejected."
        do { try await backend?.reject(approvalID: id) } catch is ApprovalGone {
            line = "That was no longer waiting, so nothing ran."
        } catch {
            // It may still be waiting there: keep the card, for a click only, and never say it was rejected.
            card.voiceClass = .physical; card.readback = nil; card.challengeID = nil
            pendingApprovals.insert(card, at: min(at, pendingApprovals.count))
            line = "I couldn't reject it: \(Self.plain(error)). It is still on screen."
        }
        appendJarvis(line); if spoken { say(line) }
    }

    // MARK: Today + advice

    public func refreshToday() async {
        do { overview = try await data.overview(); overviewError = nil }
        catch { overviewError = Self.plain(error) }
        if let s = try? await data.adviceStatus() { adviceStatus = s }   // on failure the badge keeps "unknown" (health withheld)
    }

    // MARK: quick add

    public func setQuickKind(_ k: QuickKind) {
        quickDraft = QuickDraft(kind: k); quickFieldError = nil; quickStatus = ""; quickRequestID = RequestID.make(); quickBoundFingerprint = nil
    }

    /// The quick-add BUTTON. Physical owner action; never reachable from voice or the model.
    public func submitQuick() async {
        guard !quickBusy else { return }
        let draft = quickDraft
        let kind = draft.kind
        quickFieldError = nil
        defer {
            if kind == .health { quickDraft.text = "" }        // health text never stays on screen after a submit, whatever happened
        }
        // Crisis first, on the raw text of every field, before validation can reject it.
        let raw = [draft.title, draft.text, draft.note, draft.org, draft.category].filter { !$0.isEmpty }
        let all = raw.count > 1 ? raw + [raw.joined(separator: " ")] : raw
        if let card = safetyCard(anyOf: all) {
            showCrisis(card, spoken: false)
            if kind == .relationship { quickDraft.text = "" }
            quickStatus = ""; return
        }
        var action: QuickAction
        do { action = try QuickValidator.validate(draft, requestID: quickRequestID) }
        catch let e as QuickFieldError { quickFieldError = e; quickStatus = e.message; return }
        catch { quickStatus = "Something went wrong. Nothing was changed."; return }
        if let bound = quickBoundFingerprint, bound != action.fingerprint {
            quickRequestID = RequestID.make()          // the draft changed since the last send: a new action, a new id
            action.requestID = quickRequestID
        }
        quickBoundFingerprint = action.fingerprint

        quickBusy = true
        defer { quickBusy = false }
        do {
            let r = try await data.quick(action)
            if r.crisis == true { showCrisis(r.card ?? CrisisCopy.card(region: settings.region), spoken: false); quickStatus = ""; return }
            if r.error == "request_id_reused" {            // should not happen (see quickBoundFingerprint); never shown as success
                quickRequestID = RequestID.make(); quickBoundFingerprint = nil
                quickStatus = "Not sent: that request id was already used for something else. Press again to send it."
                return
            }
            quickStatus = r.ownerLine
            if r.ok == true {
                let keepKind = kind
                quickDraft = QuickDraft(kind: keepKind)
                quickRequestID = RequestID.make()          // a new action gets a new id; a retry of a failed one keeps it (idempotency)
                quickBoundFingerprint = nil
            } else if let f = r.field {
                quickFieldError = QuickFieldError(field: f, message: r.ownerLine)
            }
        } catch {
            quickStatus = "Not sent: \(Self.plain(error)). Press again to retry; it will not be added twice."
        }
    }

    // MARK: services

    public func refreshServices() async {
        guard let serviceControl else { servicesError = "Service control is not set up."; return }
        do { services = try await serviceControl.list(); servicesError = nil } catch { servicesError = Self.plain(error) }
    }

    public func startService(_ id: String) async {
        guard let serviceControl, !servicesBusy.contains(id) else { return }
        servicesBusy.insert(id); defer { servicesBusy.remove(id) }
        do {
            let r = try await serviceControl.start(id)
            statusLine = r.message
        } catch { statusLine = "Could not start \(id): \(Self.plain(error))." }
        await refreshServices()
    }

    /// Stop is CONFIRM tier: this only opens the confirmation dialog (default button Cancel).
    public func requestStop(_ row: ServiceRow) { pendingStop = row }
    public func cancelStop() { pendingStop = nil }

    public func confirmStop() async {
        guard let row = pendingStop, let serviceControl else { pendingStop = nil; return }
        pendingStop = nil
        servicesBusy.insert(row.id); defer { servicesBusy.remove(row.id) }
        do { statusLine = try await serviceControl.stop(row.id).message }
        catch { statusLine = "Could not stop \(row.title): \(Self.plain(error))." }
        await refreshServices()
    }

    // MARK: nudges and notifications

    /// Deliver a reminder or update through quiet hours and the interruption budget. Returns the decision for the caller's log.
    @discardableResult
    public func deliver(_ nudge: Nudge, title: String, body: String) async -> NudgeDecision {
        var budget = settings.budget
        let d = NudgePolicy.decide(nudge, now: now(), calendar: calendar, quiet: settings.quietHours, budget: budget,
                                   reminderQuietMode: settings.reminderQuietMode)
        switch d {
        case .deliver, .deliverSilently:
            let silent: Bool
            if case .deliverSilently = d { silent = true } else { silent = false }
            let level: LocalNotification.Level = nudge.isOwnerReminder ? .timeSensitive : (nudge.priority == .p3 ? .passive : .active)
            try? await notifier?.schedule(LocalNotification(id: nudge.key, title: title, body: body, fireDate: nil, level: level, silent: silent))
            if NudgePolicy.counts(nudge, d) { budget.spend(key: nudge.key, now: now(), calendar: calendar); settings.budget = budget }
        case .hold: heldForDigest += 1
        case .drop: break
        }
        return d
    }

    /// The ONE daily digest (spoken if not muted and not in quiet hours; always as a notification).
    public func digestText() -> String {
        let tasks = overview?.tasks?.data?.tasks?.compactMap(\.title) ?? []
        let rems = overview?.reminders?.data?.reminders?.compactMap(\.title) ?? []
        return Digest.build(DigestInput(taskTitles: tasks, reminderTitles: rems, heldNudgeCount: heldForDigest))
    }

    // MARK: helpers

    static func plain(_ e: Error) -> String {
        switch e as? ConsoleClientError {
        case .urlRefused(let why)?: return "the address was refused (\(why))"
        case .notLoggedIn?: return "not logged in to the console"
        case .http(_, let m)?: return m
        case .decode?: return "the answer could not be read"
        case .transport(let m)?: return m
        case nil: return "unexpected error"
        }
    }
}

#if canImport(Combine)
extension AppModel: ObservableObject {}
#endif
