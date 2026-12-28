import Foundation
import JarvisCore
import JarvisStore
import JarvisLLM

public struct RuntimeOptions: Sendable {
    public var dataDir: String
    public var testMode: Bool
    public var offline: Bool
    public var startClock: Date?
    public var timeZone: TimeZone
    /// The menu bar app has priority for the scheduler role: terminal and web processes hand it over when the app is running.
    public var priority: Bool
    public init(dataDir: String = Runtime.defaultDataDir, testMode: Bool = false, offline: Bool = false, startClock: Date? = nil, timeZone: TimeZone = .current, priority: Bool = false) {
        self.dataDir = dataDir; self.testMode = testMode; self.offline = offline; self.startClock = startClock; self.timeZone = timeZone; self.priority = priority
    }
}

public struct ReplyEvent: Sendable { public var utterance: String; public var reply: Reply; public var at = Date.distantPast }

extension Reply {
    /// The same reply with every line replaced by what `filter` returns for it.
    public func filtered(by filter: @Sendable (String) async -> String) async -> Reply {
        var out = self
        for i in out.outcomes.indices { out.outcomes[i].line = await filter(out.outcomes[i].line) }
        return out
    }
}

/// Everything the app and the local backend share: store, model, pipeline, scheduler loop, speech and banners.
public final class Runtime: @unchecked Sendable {
    public static var defaultDataDir: String { ("~/Library/Application Support/JarvisReminder" as NSString).expandingTildeInPath }

    public let options: RuntimeOptions
    public let store: SQLiteStore
    public let pipeline: Pipeline
    public let clock: Clock
    public let fakeClock: FakeClock?
    public let sink: NotificationSink
    public let speaker: Speaker
    public let recordingSink: RecordingSink?
    public let recordingSpeaker: RecordingSpeaker?
    public let usesModel: Bool
    public let hostWarning: String?
    /// Where the model of this runtime is; nil without one.
    public let modelURL: String?
    private var timer: DispatchSourceTimer?
    private let lock = NSLock()
    private var recentNags: [Nag] = []
    private var recentReplies: [ReplyEvent] = []
    public var onNag: (@Sendable (Nag) -> Void)?
    public var onReply: (@Sendable (ReplyEvent) -> Void)?
    public var speechEnabled = true
    /// Steps that see a sentence before the model. The first one that answers wins. Set once at start-up.
    public var routers: [UtteranceRouter] = []
    /// Whether the model may read a text: every step that builds a model request asks this for each text in it, titles and history included. Set by `TurnWiring.install`; until then the model gets nothing.
    public var mayRead: (@Sendable (String) -> Bool)? { get { reading.rule } set { reading.rule = newValue } }
    private let reading = Reading()
    /// The model has just failed to answer. It is not asked again in this turn; the next sentence tries it again. Only when that fails too,
    /// within half a minute, do the rules answer alone for some seconds.
    public func restModel(_ seconds: TimeInterval) { reading.failed(rest: seconds) }
    public var modelRests: Bool { reading.isResting }
    /// The sentence before this one got no answer from the model, so "that" may not mean what was last done.
    public var lastTurnFailed: Bool { reading.lastFailed }
    /// This sentence was withheld or not understood, and nothing came of it. The next "it" or "that" may mean what was never saved.
    public func turnWasLost() { reading.lost() }
    private final class Reading: @unchecked Sendable {
        private let lock = NSLock(); private var _rule: (@Sendable (String) -> Bool)?, until = Date.distantPast
        private var at = Date.distantPast, turn = 0, last = -2
    var lastFailed: Bool { lock.withLock { last == turn - 1 } }
    var isResting: Bool { lock.withLock { last == turn || until > Date() } }
    func lost() { lock.withLock { last = turn } }
    func newTurn() { lock.withLock { turn += 1 } }
    func failed(rest: TimeInterval) {
        lock.withLock {
            if turn != last, Date().timeIntervalSince(at) < 30 { until = Date().addingTimeInterval(rest) }
            at = Date(); last = turn
        }
    }
        var rule: (@Sendable (String) -> Bool)? { get { lock.withLock { _rule } } set { lock.withLock { _rule = newValue } } }
    }
    /// The output gate. Every line a model had a hand in passes through it before it is kept, shown or spoken. Set once at start-up.
    public var replyFilter: (@Sendable (String) async -> String)?

    /// A line about a part of the sentence that the answer passed over. nil: nothing was. Set once at start-up.
    public var leftOut: (@Sendable (String, Reply) -> String?)?

    /// Told about every reply before the next sentence can come. Set once at start-up.
    public var afterTurn: (@Sendable (Reply) -> Void)?

    /// Once a day, on a timed check: other files keep a promise about time too. Set once at start-up.
    public var daily: (@Sendable () async -> Void)?

    /// Asked on a timed check that fired no reminder: lines to say unasked, already checked for quiet hours and wording. Set by the app only.
    public var proactive: (@Sendable () async -> [String])?
    public var onProactive: (@Sendable (String) -> Void)?
    private var turnCount = 0
    /// How many sentences this process has taken. A router uses it to tell whether something else was said in between.
    public var turns: Int { lock.lock(); defer { lock.unlock() }; return turnCount }
    /// A door calls this for a sentence it answered itself (a safety card).
    public func noteTurn() { lock.lock(); turnCount += 1; lock.unlock(); reading.newTurn() }

    public init(_ o: RuntimeOptions, sink realSink: NotificationSink? = nil, speaker realSpeaker: Speaker? = nil, extractor override: IntentExtractor? = nil, model own: (config: LLMConfig, transport: ChatTransport)? = nil) throws {
        options = o
        store = try SQLiteStore(path: (o.dataDir as NSString).appendingPathComponent("jarvis.db"))
        // Not in a folder named by an argument: it may hold other things.
        if o.dataDir == Self.defaultDataDir { OwnerOnly.tighten(dataDir: o.dataDir) }
        if o.testMode {
            let fc = FakeClock(o.startClock ?? Date()); fakeClock = fc; clock = fc
            let rs = RecordingSink(), rsp = RecordingSpeaker(next: realSpeaker)
            recordingSink = rs; recordingSpeaker = rsp; sink = rs; speaker = rsp
        } else {
            fakeClock = nil; clock = SystemClock(); recordingSink = nil; recordingSpeaker = nil
            sink = realSink ?? RecordingSink(); speaker = realSpeaker ?? RecordingSpeaker()
        }
        var extractor: IntentExtractor = FallbackExtractor()
        var model = false; var warn: String?
        let loaded = own.map { ($0.config, nil) } ?? LLMConfig.loadChecked(testMode: o.testMode, offline: o.offline)
        warn = loaded.1
        modelURL = loaded.0?.baseURL.absoluteString
        if let cfg = loaded.0 {
            extractor = LLMIntentExtractor(client: ChatClient(transport: own?.transport ?? URLSessionTransport(config: cfg), config: cfg), timeout: cfg.intentTimeout, mayRead: { [reading] in !reading.isResting && reading.rule?($0) ?? false })
            model = true
        }
        if let override { extractor = override; model = true }     // tests and wrappers
        usesModel = model; hostWarning = warn
        pipeline = Pipeline(store: store, extractor: extractor, persona: TemplatePersona(), clock: clock, timeZone: o.timeZone)
        // At start, and from then on once a day (`tick`).
        Task { await backUpWhenDue(); await backUpModulesWhenDue(); await purgeWhenDue() }
    }

    private var lastBackup = Date.distantPast, lastModuleBackup = Date.distantPast
    /// Also when the clock was set back: a day in the future is no reason to wait for it.
    private static func isDayOld(_ last: Date, _ now: Date) -> Bool { abs(now.timeIntervalSince(last)) > 86400 }
    /// The modules keep their own files (`WriteMark` lists them). Each is copied by itself: one that is damaged keeps its good copies and does not hold up the others.
    private func backUpModulesWhenDue() async {
        let now = clock.now()
        guard lock.withLock({ if !Self.isDayOld(lastModuleBackup, now) { return false }; lastModuleBackup = now; return true }) else { return }
        for (name, path) in [("crm", "crm.sqlite"), ("journal", "journal.sqlite"), ("rituals", "rituals.sqlite"), ("lifelog", "lifelog/lifelog.db")] {
            let file = (options.dataDir as NSString).appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: file) else { continue }
            do { try SQLiteStore.backUp(file: file, as: name, to: (options.dataDir as NSString).appendingPathComponent("backups"), now: now) } catch {
                lock.withLock { lastModuleBackup = now.addingTimeInterval(3600 - 86400) }
                FileHandle.standardError.write(Data("warning: the daily backup of \(path) failed; trying again in an hour\n".utf8))
            }
        }
    }
    /// What the last check of the database said. nil: not checked yet.
    private var sound: Bool?
    /// The daily backup. After a failure it is tried again an hour later. When the database is damaged or cannot be checked nothing is copied
    /// (the good copies stay), and `sound` keeps the trash from being emptied.
    private func backUpWhenDue() async {
        let now = clock.now()
        guard lock.withLock({ if !Self.isDayOld(lastBackup, now) { return false }; lastBackup = now; return true }) else { return }
        do { _ = try await store.backup(to: (options.dataDir as NSString).appendingPathComponent("backups"), now: now); lock.withLock { sound = true } } catch {
            lock.withLock { lastBackup = now.addingTimeInterval(3600 - 86400) }
            let sound = (try? await store.integrityOK()) == true
            lock.withLock { self.sound = sound }
            FileHandle.standardError.write(Data("warning: \(sound ? "the daily backup failed" : "database integrity check failed; backup skipped")\n".utf8))
        }
    }

    /// Whether the reminders and settings can be read right now. An empty list means "nothing there" only when they can.
    public func dataReadable() async -> Bool {
        do { _ = try await store.preferences(); _ = try await store.allTasks(); return true } catch { return false }
    }

    @discardableResult
    public func handle(_ text: String, speak: Bool = true) async -> Reply {
        noteTurn()
        var (reply, rest) = await answer(text)
        if let rest {
            // The health part is dealt with. Everything behind this line sees the rest of the sentence only, and only once.
            let note = reply.outcomes, said = await SplitTurn.$isRest.withValue(true) { await answer(rest).reply }
            afterTurn?(said)
            reply = Reply(outcomes: note + said.outcomes, source: said.source)
            reply.notes = note.count + said.notes; reply.privateInput = true
        } else { afterTurn?(reply) }
        for id in reply.clearedTaskIds { await sink.clear(taskId: id) }
        Task { await planAhead() }      // the answer does not wait for it
        // A private sentence (health, crisis) is not kept: the history shows a neutral stand-in.
        let ev = ReplyEvent(utterance: reply.privateInput ? "(private note)" : text, reply: reply, at: clock.now())
        keep(ev)
        if speak && speechEnabled { for l in reply.aloud { await speaker.say(l) } }
        onReply?(ev)
        return reply
    }

    /// One pass through the routers and, when none of them answers, the pipeline.
    private func answer(_ said: String) async -> (reply: Reply, rest: String?) {
        // Taking back and locking down are read once, here, whatever the wording.
        let text = SafeWords.canonical(said, last: replyHistory().last?.reply), proof = SuccessProof(dataDir: options.dataDir)
        var routed: RoutedReply?
        for r in routers { if let x = await r.route(text) { routed = x; break } }
        var reply: Reply
        if let routed {
            reply = Reply(outcomes: routed.outcomes.isEmpty ? routed.lines.map { Outcome(kind: .chat, task: nil, line: $0) } : routed.outcomes, source: routed.modelWritten ? .model : .fallback)
            if !reply.outcomes.isEmpty, routed.outcomes.isEmpty {
                reply.outcomes[0].listed = routed.listed
                // One text for all of them, and only while they are exactly these lines (`Outcome.line`).
                if let brief = routed.brief {
                    if routed.lines.count > 1 { reply.outcomes = [Outcome(kind: .chat, line: routed.lines.joined(separator: " "))]; reply.outcomes[0].listed = routed.listed }
                    reply.outcomes[0].brief = brief
                }
                if routed.about.count == 1 { reply.outcomes[0].task = routed.about[0] }
            }
            if routed.asksBack, routed.outcomes.isEmpty, !reply.outcomes.isEmpty { reply.outcomes[reply.outcomes.count - 1].kind = .askWhich }
            await pipeline.shown(in: routed.lines)
            if ![.askWhich, .clarify, .needsApproval].contains(reply.outcomes.last?.kind), reply.lines.last?.hasSuffix("?") != true { await pipeline.movedOn() }
        }
        else { reply = await pipeline.handle(utterance: text) }
        if let replyFilter, routed?.modelWritten ?? (reply.source == .model) { reply = await reply.filtered(by: replyFilter) }
        reply = await proof.check(reply, in: store, zone: options.timeZone, now: clock.now())
        reply.privateInput = routed?.privateInput ?? false
        // Said first, like the note about a health part, so what the answer itself says last (a question, perhaps) stays last.
        if routed?.rest == nil, let l = leftOut?(text, reply) { reply.outcomes.insert(Outcome(kind: .chat, line: l), at: 0); reply.notes = 1 }
        return (reply, routed?.rest)
    }

    @discardableResult
    public func tick() async -> [Nag] {
        // Only the process that holds the scheduler role fires reminders (timer, wake and :tick all come through here).
        let mine = options.testMode || maintainRole()
        guard mine || reaches?() == false else { return [] }
        // An app that runs for weeks also keeps the promise that a forgotten fact is destroyed after 30 days.
        if Self.isDayOld(lastDaily, clock.now()) { lastDaily = clock.now(); await daily?() }      // the other files, each its own
        await backUpWhenDue()
        await backUpModulesWhenDue()
        await purgeWhenDue()
        guard mine else { return [] }       // it reaches nobody: the data is looked after, the reminders stay due
        await sayWhenUnreadable()
        let nags = await pipeline.tick()
        // Before anything is spoken: several long lines could outlast the grace, and macOS would show the later ones a second time.
        if !nags.isEmpty { await planAhead() }
        let hides = nags.isEmpty ? false : await overheard?() ?? false
        for n in nags {
            let out = hides ? discreet(n) : n
            await give(out)
            if speechEnabled { await speaker.say(out.line) }
            keep(n)
            onNag?(out)
        }
        await showAgain(besides: nags)
        if nags.isEmpty, let proactive {
            let lines = await proactive()
            if !lines.isEmpty { onProactive?(lines.joined(separator: "\n")) }      // on screen first, whole
            for line in lines where speechEnabled { await speaker.say(line) }
        }
        await planAhead()
        return nags
    }

    // MARK: a reminder that could not be shown

    /// Whether anybody can see or hear a reminder of this process. nil: always. While it says no, this process fires none and leaves the role to others.
    /// Set before `startTimer`.
    public var reaches: (@Sendable () -> Bool)?
    /// Banners that were refused, by task. In memory only: the store has the next call of each, so a restart loses nothing.
    private var unshown: [UUID: Nag] = [:]
    private func give(_ out: Nag) async {
        guard let s = sink as? ConfirmingSink else { return await sink.deliver(out) }
        let shown = await s.show(out)
        lock.withLock { unshown[out.taskId] = shown ? nil : out }
    }
    /// The refused banners once more, without speaking again, until the reminder is called again, done, moved or snoozed.
    private func showAgain(besides fired: [Nag]) async {
        let list = lock.withLock { () -> [Nag] in let l = unshown.values.filter { n in !fired.contains { $0.taskId == n.taskId } }; for n in l { unshown[n.taskId] = nil }; return Array(l) }
        guard !list.isEmpty else { return }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = options.timeZone
        let now = clock.now(), quiet = (try? await store.preferences())?.inQuietHours(now, calendar: cal) ?? true, hides = await overheard?() ?? false
        for n in list {
            guard let t = try? await store.task(id: n.taskId), t.status == .open, t.snoozedUntil ?? now <= now, let last = try? await store.state(for: n.taskId)?.lastNagAt,
                  abs(last.timeIntervalSince(n.firedAt)) < 0.001 else { continue }
            if quiet, !n.rings { lock.withLock { unshown[n.taskId] = n }; continue }
            await give(hides ? discreet(n) : n)
        }
    }

    public static let remindersUnreadable = "I cannot read my own data right now, so reminders may not come. Please keep an eye on the time yourself until I am restarted."
    private var unreadable = 0
    /// Without the store every check finds nothing due, which looks like a quiet day. Shown once, at the second failure in a row; not spoken, for the quiet hours are unknown too.
    private func sayWhenUnreadable() async {
        var ok = true
        do { _ = try await store.preferences(); _ = try await store.openTasks() } catch { ok = false }
        let n = lock.withLock { () -> Int in unreadable = ok ? 0 : unreadable + 1; return unreadable }
        if n == 2 { onProactive?(Self.remindersUnreadable) }
    }

    /// Whether the title of a reminder may wait in macOS' store and be shown by macOS alone, perhaps on a locked screen. Set by `TurnWiring.install`; until then no title is.
    public var mayShowAhead: (@Sendable (String) -> Bool)?
    public static let aheadStandIn = "Reminder"
    /// Somebody else may see or hear this Mac now: its screen is locked, or a call is on. Asked when a reminder is due. Set by whoever shows and speaks reminders.
    public var overheard: (@Sendable () async -> Bool)?
    static let privateLine = "A private reminder is due."
    /// What is shown and said while `overheard`: a private title is left out. The history keeps the real one.
    private func discreet(_ n: Nag) -> Nag {
        if mayShowAhead?(n.title) ?? false { return n }
        var m = n
        m.title = Self.aheadStandIn; m.line = n.collapsedCount > 1 ? "\(n.collapsedCount) reminders are due. The first one is private." : Self.privateLine
        return m
    }
    private var shownTitles: [String: Bool] = [:]      // only read and written by the one `planAhead` that runs
    private func masked(_ plan: [Nag]) -> [Nag] {
        guard let rule = mayShowAhead else { return plan.map { var n = $0; n.title = Self.aheadStandIn; return n } }
        let known = shownTitles
        shownTitles = Dictionary(plan.map { ($0.title, known[$0.title] ?? rule($0.title)) }, uniquingKeysWith: { a, _ in a })
        return plan.map { var n = $0; if shownTitles[n.title] != true { n.title = Self.aheadStandIn }; return n }
    }
    private var planning = false, planAgain = false
    /// Gives macOS the reminders to come, for when this process is gone. One at a time, so an older plan never overwrites a newer one.
    /// The app only, and only for the user's own data: notifications belong to the app, not to a folder.
    func planAhead() async {
        guard options.testMode || options.priority && options.dataDir == Self.defaultDataDir && roleLock.withLock({ appFD >= 0 }) else { return }
        guard lock.withLock({ () -> Bool in if planning { planAgain = true; return false }; planning = true; return true }) else { return }
        repeat { if let p = await pipeline.ahead() { await sink.plan(masked(p)) } }
        while lock.withLock { () -> Bool in if planAgain { planAgain = false; return true }; planning = false; return false }
    }

    private var lastPurge = Date.distantPast, lastDaily = Date.distantPast
    /// Only once the database was found sound: a damaged one is not written to. "No backup is due" says nothing about that, because the check of
    /// the start and that of the first tick may run at the same time.
    private func purgeWhenDue() async {
        let now = clock.now()
        guard lock.withLock({ if sound != true || !Self.isDayOld(lastPurge, now) { return false }; lastPurge = now; return true }) else { return }
        do { try await store.purgeTrash(now: now) } catch {
            lock.withLock { lastPurge = now.addingTimeInterval(3600 - 86400) }      // tried again in an hour, not tomorrow
            FileHandle.standardError.write(Data("warning: old deleted facts could not be destroyed; trying again in an hour\n".utf8))
        }
    }

    // MARK: scheduler role
    //
    // One process per data directory fires reminders. The role is a file lock, re-checked on every tick, so it moves when the
    // holder exits. The menu bar app has priority: a terminal or web process that sees the app running releases the role.

    private var schedFD: Int32 = -1
    private var appFD: Int32 = -1
    private let roleLock = NSLock()

    public var holdsScheduler: Bool { roleLock.lock(); defer { roleLock.unlock() }; return schedFD >= 0 || appFD >= 0 }

    private func openLock(_ name: String) -> Int32 { open((options.dataDir as NSString).appendingPathComponent(name), O_CREAT | O_RDWR | O_CLOEXEC, 0o600) }

    /// True while some other process holds app.lock, that is, the menu bar app is running.
    private func otherAppRunning() -> Bool {
        let fd = openLock("app.lock")
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { flock(fd, LOCK_UN); return false }
        return true
    }

    /// Acquires, keeps or gives up the scheduler role. Returns whether this process may fire reminders right now.
    @discardableResult
    public func maintainRole() -> Bool {
        if options.testMode { return true }
        roleLock.lock(); defer { roleLock.unlock() }
        var mayHold = true
        if options.priority {
            if appFD < 0 {
                let fd = openLock("app.lock")
                if fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 { appFD = fd } else { if fd >= 0 { close(fd) }; mayHold = false }   // a second app instance is a client
            }
            // The running app owns the role outright. It does not wait for a client's scheduler lock (a client that is stopped or hung
            // could hold it forever); two writers at once are harmless because every nag is a compare-and-set in the database.
            if appFD >= 0 { return true }
        } else if reaches?() == false || otherAppRunning() { mayHold = false }
        if !mayHold {
            if schedFD >= 0 { flock(schedFD, LOCK_UN); close(schedFD); schedFD = -1 }
            return false
        }
        if schedFD < 0 {
            let fd = openLock("scheduler.lock")
            guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { if fd >= 0 { close(fd) }; return false }
            schedFD = fd
        }
        return true
    }

    public func releaseRole() {
        roleLock.lock(); defer { roleLock.unlock() }
        if schedFD >= 0 { flock(schedFD, LOCK_UN); close(schedFD); schedFD = -1 }
        if appFD >= 0 { flock(appFD, LOCK_UN); close(appFD); appFD = -1 }
    }

    /// Starts the periodic check. The timer always runs, so a client takes the role over when the holder exits.
    /// Returns whether this process holds the role right now.
    @discardableResult
    public func startTimer(every seconds: TimeInterval = 15) -> Bool {
        timer?.cancel(); timer = nil
        let holds = maintainRole()
        // A menu bar app without a window is a candidate for App Nap, which slows its timers. The Mac may still sleep.
        if options.priority, awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "reminders") }
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: DispatchQueue.global(qos: .userInitiated))
        t.schedule(deadline: .now() + 2, repeating: seconds, leeway: .seconds(1))
        t.setEventHandler { [weak self] in Task { await self?.tick() } }
        t.resume(); timer = t
        return holds
    }
    public func stopTimer() {
        timer?.cancel(); timer = nil; releaseRole()
        if let awake { ProcessInfo.processInfo.endActivity(awake) }; awake = nil
    }
    private var awake: NSObjectProtocol?

    private func keep(_ ev: ReplyEvent) { lock.lock(); recentReplies.append(ev); if recentReplies.count > 50 { recentReplies.removeFirst() }; lock.unlock() }
    private var nagCounter = 0
    private func keep(_ n: Nag) { lock.lock(); recentNags.append(n); nagCounter += 1; if recentNags.count > 100 { recentNags.removeFirst() }; lock.unlock() }
    /// How many reminders this process has fired since it started; lets a page tell which ones it has already shown.
    public var nagTotal: Int { lock.lock(); defer { lock.unlock() }; return nagCounter }
    /// The recent nags and the running total read under one lock, so ids cannot shift between the two reads.
    public func nagSnapshot() -> (nags: [Nag], total: Int) { lock.lock(); defer { lock.unlock() }; return (recentNags, nagCounter) }

    public func nagHistory() -> [Nag] { lock.lock(); defer { lock.unlock() }; return recentNags }
    public func replyHistory() -> [ReplyEvent] { lock.lock(); defer { lock.unlock() }; return recentReplies }

    public func memorySnapshot() async -> [String] {
        ((try? await store.memories()) ?? []).map(\.text)
    }

    /// Plain data for the UI and the control channel.
    /// The day as the "my day" window shows it: overdue, today, later, no time, and what is done today.
    public func daySummary() async -> DaySummary {
        let all = (try? await store.allTasks()) ?? []
        var levels: [UUID: Int] = [:]
        for t in all where t.status == .open { if let st = try? await store.state(for: t.id) { levels[t.id] = st.level } }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = options.timeZone
        return DaySummary.build(tasks: all, levels: levels, now: clock.now(), calendar: cal)
    }

    public func taskSnapshot() async -> [[String: String]] {
        let f = ISO8601DateFormatter(); f.timeZone = options.timeZone
        let all = (try? await store.allTasks()) ?? []
        let states = await withTaskGroup(of: (UUID, ReminderState?).self) { g -> [UUID: ReminderState] in
            for t in all where t.status == .open { g.addTask { (t.id, try? await self.store.state(for: t.id)) } }
            var m: [UUID: ReminderState] = [:]; for await (id, s) in g { if let s { m[id] = s } }; return m
        }
        return all.map { t in
            ["id": t.id.uuidString, "title": t.title, "status": t.status.rawValue, "due": t.due.map(f.string) ?? "", "expected": t.effectiveDue.map(f.string) ?? "",
             "level": String(states[t.id]?.level ?? 0), "next_nag": states[t.id]?.nextFireAt.map(f.string) ?? "",
             "slips": String(t.slipCount), "evidence": t.evidence ?? ""]
        }
    }
}
