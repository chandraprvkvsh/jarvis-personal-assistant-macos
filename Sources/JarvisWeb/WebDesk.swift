import Foundation

public struct WebOptions: Sendable {
    /// Jarvis' private folder for results and the search log. No default, so a test can never write into the real one by accident.
    public var folder: URL
    /// The harness checkout next to this one. `~/.local/bin/qh` links to an older copy without `lookup`.
    public var tool: URL
    public var searxng = URL(string: "http://127.0.0.1:8888")!
    /// Settings file for the model address, if not the usual one. Only its path is handed on.
    public var envFile: String?
    public var lookupLimit: TimeInterval = 15
    public var researchLimit: TimeInterval = 600
    public var keepFor: TimeInterval = 7 * 86_400
    /// May this program be started (`TrustedPath`)? Handed in, because this target imports nothing; no default, so that nobody forgets it.
    let trusted: @Sendable (String) -> Bool
    public init(folder: URL, trusted: @escaping @Sendable (String) -> Bool, tool: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/jarvis/qh/bin/qh")) { self.folder = folder; self.trusted = trusted; self.tool = tool }
}

public actor WebDesk: WebSearching {
    private let options: WebOptions
    private let rules: QueryGuard
    private let stored: @Sendable () async -> StoredWords?
    private let searchUp: @Sendable () async -> Bool
    private let onFinding: @Sendable (WebFinding) async -> Void
    private let onProgress: @Sendable (String) async -> Void
    private let think: ResearchThinker?
    var caps = Researcher.Caps()
    func set(caps c: Researcher.Caps) { caps = c }
    private let now: @Sendable () -> Date

    private var held: [UUID: Date] = [:]
    private var running: [UUID: ChildRun] = [:] { didSet { live.set(Array(running.values)) } }
    /// The same children for `endNow`, which cannot wait for the actor.
    private nonisolated let live = LiveChildren()
    /// The children of the research in the background.
    private var researchIDs: Set<UUID> = []
    private var researchTask: Task<Void, Never>?
    /// The model call of the research that is running now. The model answers one call at a time, so it gives way when the user is served.
    private var thinking: Task<String?, Never>?
    private var served = false, servedSince = Date.distantPast, waited: TimeInterval = 0, gaveWay = false
    /// Searches that were asked for and have no child yet: "stop" ends these too.
    private var starting = 0
    private var researching = false
    /// Research that was asked for while another one ran. It passed the guard, and was said, when it was asked for; every query of it is held against the stores again when it goes out.
    private struct Waiting { let query: String, turn: String, limits: ResearchLimits?, approved: Bool }
    private var queue: [Waiting] = [], current = ""
    private var stops = 0
    private var turnWithWebText: String?
    /// Pages of the last searches of research, in memory only: the same question is not put to the engines twice.
    private var seen: [String: (at: Date, pages: [WebPages.Page])] = [:]
    /// The engines refuse a Mac that asks too often. After a refusal nothing is asked for a while, longer each time.
    private var restUntil = Date.distantPast, refusals = 0, lastAsked = Date.distantPast
    var restFor: TimeInterval = 3, gap: TimeInterval = 0.3
    func set(restFor r: TimeInterval) { restFor = r }
    /// A finding that could not be written to disk, so that "what did you find" does not answer with an older one.
    private var unsaved: WebFinding?

    /// `stored` returns nil when the stores cannot be read: then nothing is searched. `onFinding` is called once for every research that ends by
    /// itself; the app decides when to say it (quiet hours) and puts the line through its usual reply checks. `think`: the local model, which leads the
    /// rounds of `Researcher`; without it `qh research` does the whole work. `onProgress`: at most one line for each research.
    public init(options: WebOptions, rules: QueryGuard, stored: @escaping @Sendable () async -> StoredWords?,
                searchUp: (@Sendable () async -> Bool)? = nil, now: @escaping @Sendable () -> Date = { Date() },
                think: ResearchThinker? = nil, onProgress: @escaping @Sendable (String) async -> Void = { _ in },
                onFinding: @escaping @Sendable (WebFinding) async -> Void) {
        self.options = options; self.rules = rules; self.stored = stored; self.onFinding = onFinding; self.now = now; self.think = think; self.onProgress = onProgress
        let base = options.searxng
        self.searchUp = searchUp ?? { await SearchService.isUp(base) }
    }

    // MARK: the calls

    public func call(_ r: WebRequest, say: @escaping @Sendable (String) async -> Void) async -> WebReply {
        if turnWithWebText == r.turn { return Self.no(.secondSearch) }
        guard let words = await stored() else { return Self.no(.noStoreCheck) }
        let limits = r.kind == .research && think != nil ? ResearchLimits.read(r.ownerSaid) : nil
        // A question that follows research is one more query of it, under the rules for those. What they do not let through is judged like any other.
        if r.kind == .lookup, let t = r.thread, let q = rules.further(r.query, asked: t.asked + ". " + r.ownerSaid, found: t.names, stored: words, limits: t.limits, approved: false) { return await search(q, .lookup, turn: r.turn, say: say) }
        switch rules.check(r.query, ownerSaid: r.ownerSaid, stored: words, limits: limits) {
        case .no(let code): return Self.no(code)
        case .go(let q): return await search(q, r.kind, turn: r.turn, limits: limits, say: say)
        case .ask(let q):
            let h = HeldSearch(question: "Shall I search the web for: \(q)?", id: UUID(), query: q, kind: r.kind, turn: r.turn, limits: limits)
            held = held.filter { now().timeIntervalSince($0.value) < 120 }
            held[h.id] = now()
            return .ask(h)
        }
    }

    public func confirmed(_ h: HeldSearch, say: @escaping @Sendable (String) async -> Void) async -> WebReply {
        guard let asked = held.removeValue(forKey: h.id), now().timeIntervalSince(asked) < 120 else { return Self.no(.expired) }
        return await search(h.query, h.kind, turn: h.turn, limits: h.limits, approved: true, say: say)
    }

    public func stop() async -> Bool {
        let any = await stopLookup() || !researchIDs.isEmpty || researchTask != nil
        queue = []
        researchTask?.cancel(); thinking?.cancel()
        for r in running.values { r.stop() }
        return any
    }
    public func stopLookup() async -> Bool {
        stops += 1; held = [:]
        let lookups = running.filter { !researchIDs.contains($0.key) }
        for r in lookups.values { r.stop() }
        return starting > 0 || !lookups.isEmpty
    }
    public nonisolated func endNow() { live.stop() }

    private func search(_ query: String, _ kind: WebKind, turn: String, limits: ResearchLimits? = nil, approved: Bool = false, say: @escaping @Sendable (String) async -> Void) async -> WebReply {
        let stopsBefore = stops
        if kind == .research, researching { return await wait(for: Waiting(query: query, turn: turn, limits: limits, approved: approved), say: say) }
        if kind == .research { researching = true; current = query }                                     // taken before the first wait, so two calls cannot both pass
        var handedOver = false
        defer { if kind == .research, !handedOver { researching = false } }
        var waiting = true; starting += 1
        defer { if waiting { starting -= 1 } }

        guard FileManager.default.isExecutableFile(atPath: options.tool.path) else { return Self.no(.toolMissing) }
        guard toolIsOurs else { return Self.no(.toolUnsafe) }
        guard await searchUp() else { return Self.no(.searchOff) }
        guard let job = makeJob() else { return Self.no(.noLog) }
        // Said before anything leaves. The further queries of the rounds are made of these words and of what the pages say, and are all in the log.
        await say(kind == .research && think != nil ? "Looking into it: \(query)." : "Searching the web for: \(query).")
        guard stops == stopsBefore else { try? FileManager.default.removeItem(at: job); return Self.no(.stopped) }
        guard log(LoggedSearch(at: now(), kind: kind, query: query)) else { try? FileManager.default.removeItem(at: job); return Self.no(.noLog) }

        waiting = false; starting -= 1
        if kind == .research, let think {
            handedOver = true; waited = 0
            let l = limits ?? ResearchLimits.read(query)
            researchTask = Task { await self.rounds(query, l, approved: approved, job: job, think: think) }
            return .started(say: "I'll tell you in a minute or so.")
        }
        let id = UUID(), child = ChildRun()
        if kind == .research { researchIDs = [id] }
        running[id] = child
        if kind == .research {
            handedOver = true
            Task { await self.research(query, job: job, id: id, child: child) }
            return .started(say: "This takes a few minutes. I will tell you when I have it.")
        }
        let read = await lookup(query, id: id, child: child, job: job)
        try? FileManager.default.removeItem(at: job)
        switch read {
        case .none(let code): return Self.no(code)
        case .pages(let pages):
            turnWithWebText = turn
            return .pages(WebPages(query: query, pages: pages))
        }
    }

    /// A second research is kept until the first has ended. The model answers one call at a time, so two at once would only be slower.
    private func wait(for w: Waiting, say: @Sendable (String) async -> Void) async -> WebReply {
        func same(_ a: String) -> Bool { WebText.words(a) == WebText.words(w.query) }
        if same(current) || queue.contains(where: { same($0.query) }) { return .no(code: .busy, say: "I am already looking into that. I will tell you when I have it.") }
        guard queue.count < 3 else { return .no(code: .busy, say: "I am still looking into: \(current). \(queue.count) more are waiting, so please ask me again later.") }
        let ahead = queue.last?.query ?? current
        queue.append(w)
        await say("I am still looking into: \(ahead). After that I will look into: \(w.query).")
        return .started(say: "I'll tell you what I find.")
    }
    /// Research has ended, or was stopped: the next one that waits.
    private func next() {
        guard !researching, !queue.isEmpty else { return }
        Task { await self.startNext() }                 // not in the task that ended: that one may have been cancelled
    }
    private func startNext() async {
        guard !researching, !queue.isEmpty else { return }
        let w = queue.removeFirst()
        if case .no(let code, let line) = await search(w.query, .research, turn: w.turn, limits: w.limits, approved: w.approved, say: { _ in }), code != .stopped {
            // Nobody waits for this answer in a turn, so it is told like a finding.
            await onFinding(WebFinding(query: w.query, finishedAt: now(), spoken: "I could not look into: \(w.query). \(line)", answer: "", sources: [], succeeded: false))
            next()
        }
    }

    /// One `qh lookup`. The only way any query of this file reaches the web.
    private func lookup(_ query: String, id: UUID, child: ChildRun, job: URL) async -> Researcher.Looked {
        let (end, data) = await child.run(options.tool, ["lookup", "-", "--json"], input: query, environment: environment, folder: job, limit: options.lookupLimit)
        running[id] = nil
        switch Self.outcome(end, data) {
        case .failure(let e): return .none(e.code)
        case .success(let out):
            let pages = (out.pages ?? []).prefix(4).compactMap { p in
                WebSource(title: p.title ?? "", address: p.url).map { WebPages.Page(source: $0, text: String(WebText.clean(p.text).prefix(2000))) }
            }.filter { !$0.text.isEmpty }
            return pages.isEmpty ? .none(.nothingFound) : .pages(pages)
        }
    }

    // MARK: research in rounds

    private func rounds(_ query: String, _ limits: ResearchLimits, approved: Bool, job: URL, think: @escaping ResearchThinker) async {
        let began = Date(), progress = onProgress
        let r = Researcher(ask: query, limits: limits, today: now(), caps: caps, think: { await self.thought($0, $1, $2, think) },
                           look: { await self.further($0, asked: query, found: $1, limits, approved: approved, job: job) },
                           progress: { line in if !Task.isCancelled { await progress(line) } }, spent: { await self.worked(since: began) })
        let result = await r.run()
        let stopped = Task.isCancelled
        researchIDs = []; researchTask = nil; researching = false
        if stopped { try? FileManager.default.removeItem(at: job); next(); return }
        let f: WebFinding
        switch result {
        case .success(let n):
            f = WebFinding(query: query, finishedAt: now(), spoken: n.spoken(), answer: n.report(on: query), sources: n.sources, succeeded: true, notes: n)
        case .failure(.none(let code, let read, let searches)):
            // The links are still worth something: the user can read them.
            let links = read.isEmpty ? "" : " The pages I read are on your screen."
            let answer = read.isEmpty ? "" : "Research: \(query)\n\nNothing on these pages could be confirmed. Searched for: \(searches.joined(separator: "; "))."
            f = WebFinding(query: query, finishedAt: now(), spoken: "I looked into: \(query). \(Self.line(code))\(links)", answer: answer, sources: read.map(\.source), succeeded: false)
        }
        keep(f, in: job)
        await onFinding(f)
        next()
    }
    private func keep(_ f: WebFinding, in job: URL) {
        let saved = (try? Self.coder.encode(f)).map { Self.write($0, to: job.appendingPathComponent("finding.json")) } ?? false
        unsaved = saved ? nil : f
        if !f.answer.isEmpty { Self.write(Data((f.answer + "\n\nSources\n" + f.sources.map(\.url.absoluteString).joined(separator: "\n") + "\n").utf8), to: job.appendingPathComponent("report.txt")) }
    }

    /// A query of the rounds: guarded against the stores of this moment, logged, then sent.
    private func further(_ proposed: String, asked: String, found: String, _ limits: ResearchLimits, approved: Bool, job: URL) async -> Researcher.Looked {
        guard let words = await stored() else { return .none(.noStoreCheck) }
        guard let q = rules.further(proposed, asked: asked, found: found, stored: words, limits: limits, approved: approved) else { return .none(.privateWords) }
        let key = WebText.words(q).sorted().joined(separator: " ")
        if let s = seen[key], Date().timeIntervalSince(s.at) < 1200 { return .pages(s.pages) }
        // One after the other, a moment apart; and not at all while the engines refuse for longer than a research can wait.
        let turn = max(Date(), restUntil, lastAsked.addingTimeInterval(gap)), wait = turn.timeIntervalSinceNow
        guard wait <= 8 else { return .none(.enginesBusy) }
        lastAsked = turn
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
        guard !Task.isCancelled else { return .none(.stopped) }
        // Refused while this one waited.
        guard restUntil.timeIntervalSinceNow <= 0 else { return .none(.enginesBusy) }
        guard log(LoggedSearch(at: now(), kind: .research, query: q, part: q == asked ? nil : true)) else { return .none(.noLog) }
        let id = UUID(), child = ChildRun()
        researchIDs.insert(id); running[id] = child
        defer { researchIDs.remove(id) }
        let got = await lookup(q, id: id, child: child, job: job)
        switch got {
        case .pages(let p):
            refusals = 0; seen[key] = (Date(), p)
            if seen.count > 60, let old = seen.min(by: { $0.value.at < $1.value.at })?.key { seen[old] = nil }
        case .none(.enginesBusy):
            // Three that were refused together are one refusal.
            if restUntil.timeIntervalSinceNow <= 0 { refusals += 1; restUntil = Date().addingTimeInterval(min(120, restFor * pow(2, Double(refusals - 1)))) }
        default: break
        }
        return got
    }

    /// Asks the model, but never while the user is served: a call that is running then is given up and asked again afterwards.
    private func thought(_ m: [ResearchMessage], _ tokens: Int, _ limit: TimeInterval, _ think: @escaping ResearchThinker) async -> String? {
        for _ in 0..<6 {
            // A turn that never said it was over does not hold the research for ever.
            while served, Date().timeIntervalSince(servedSince) < 45, !Task.isCancelled { try? await Task.sleep(nanoseconds: 50_000_000) }
            guard !Task.isCancelled else { return nil }
            gaveWay = false
            let began = Date(), t = Task { await think(m, tokens, limit) }
            thinking = t
            let said = await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }
            thinking = nil
            guard gaveWay, !Task.isCancelled else { return said }
            waited += Date().timeIntervalSince(began)
        }
        return nil
    }
    private func worked(since began: Date) -> TimeInterval {
        let all = Date().timeIntervalSince(began)
        return all > 180 ? all : all - waited - (served ? Date().timeIntervalSince(servedSince) : 0)
    }

    // MARK: research in the background, by `qh` alone

    private func research(_ query: String, job: URL, id: UUID, child: ChildRun) async {
        let limit = Int(options.researchLimit)
        let arguments = ["research", "-", "--json", "--no-context7", "--rounds", "2", "--timeout", String(max(30, limit / 2)), "--max-seconds", String(limit),
                         "--yield-file", yieldFile.path, "--dir", job.path]
        // a little longer than qh's own limit, which ends its agent more gently
        let (end, data) = await child.run(options.tool, arguments, input: query, environment: environment, folder: job, limit: options.researchLimit + 15)
        running[id] = nil; researchIDs = []; researching = false
        let f: WebFinding
        switch Self.outcome(end, data) {
        case .failure(let e) where e.code == .stopped:
            try? FileManager.default.removeItem(at: job); next()
            return
        case .failure(let e):
            f = WebFinding(query: query, finishedAt: now(), spoken: "I looked into: \(query). \(Self.line(e.code))", answer: "", sources: [], succeeded: false)
        case .success(let out):
            var byNumber: [Int: WebSource] = [:]
            for s in (out.sources ?? []).prefix(30) { byNumber[s.n] = WebSource(title: "", address: s.url) }
            let answer = String((out.answer ?? "").prefix(20_000))
            let short = AnswerCheck.short(report: answer, sources: byNumber)
            f = WebFinding(query: query, finishedAt: now(), spoken: "I looked into: \(query). \(short ?? Self.line(.nothingFound))", answer: short == nil ? "" : answer,
                           sources: byNumber.sorted { $0.key < $1.key }.map(\.value), succeeded: short != nil)
        }
        keep(f, in: job)
        await onFinding(f)
        next()
    }

    public func isResearching() async -> Bool { researching || !queue.isEmpty }
    public func underWay() async -> [String] { (researching ? [current] : []) + queue.map(\.query) }

    public func latestFinding() async -> WebFinding? {
        removeOld()
        if let u = unsaved, now().timeIntervalSince(u.finishedAt) > options.keepFor { unsaved = nil }
        let onDisk = jobs().compactMap { try? Self.decoder.decode(WebFinding.self, from: Data(contentsOf: $0.appendingPathComponent("finding.json"))) }
        return (onDisk + [unsaved].compactMap { $0 }).max { $0.finishedAt < $1.finishedAt }
    }

    public func ownerTurn(_ active: Bool) async {
        if active, !served { served = true; servedSince = Date(); if let t = thinking { gaveWay = true; t.cancel() } }
        if !active, served { served = false; if researchTask != nil { waited += Date().timeIntervalSince(servedSince) } }
        if active { Self.write(Data(), to: yieldFile) } else { try? FileManager.default.removeItem(at: yieldFile) }
    }

    // MARK: files (owner-only)

    private var yieldFile: URL { options.folder.appendingPathComponent("owner-turn") }
    private var logFile: URL { options.folder.appendingPathComponent("searches.jsonl") }
    private var jobsFolder: URL { options.folder.appendingPathComponent("jobs") }
    private static let maxLogged = 500
    private static let coder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    private func jobs() -> [URL] { (try? FileManager.default.contentsOfDirectory(at: jobsFolder, includingPropertiesForKeys: [.creationDateKey])) ?? [] }

    private func removeOld() {
        for j in jobs() where UUID(uuidString: j.lastPathComponent) != nil {
            guard let made = try? j.resourceValues(forKeys: [.creationDateKey]).creationDate, now().timeIntervalSince(made) > options.keepFor else { continue }
            try? FileManager.default.removeItem(at: j)
        }
    }

    private func makeJob() -> URL? {
        removeOld()
        let j = jobsFolder.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: j, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return j
        } catch { return nil }
    }

    @discardableResult private static func write(_ d: Data, to u: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try d.write(to: u, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
            return true
        } catch { return false }
    }

    private func logged() -> [LoggedSearch] {
        guard let d = try? Data(contentsOf: logFile) else { return [] }
        return d.split(separator: 10).compactMap { try? Self.decoder.decode(LoggedSearch.self, from: $0) }
    }
    private func log(_ s: LoggedSearch) -> Bool {
        // A log that is there but cannot be read is never replaced: that would lose every earlier search.
        if FileManager.default.fileExists(atPath: logFile.path), (try? Data(contentsOf: logFile)) == nil { return false }
        let lines = (logged() + [s]).suffix(Self.maxLogged).compactMap { try? Self.coder.encode($0) }
        return Self.write(Data(lines.joined(separator: [10])) + [10], to: logFile)
    }
    public func recentSearches(_ count: Int) async -> [LoggedSearch] { logged().suffix(max(0, count)).reversed() }

    // MARK: the child process

    /// The program and, in a checkout, the code beside it that it loads.
    private var toolIsOurs: Bool {
        let code = options.tool.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("src/qh/cli.py").path
        return options.trusted(options.tool.path) && (!FileManager.default.fileExists(atPath: code) || options.trusted(code))
    }

    /// A short list, not Jarvis' own environment: no key and no token goes along. `qh` finds the model settings itself.
    private var environment: [String: String] {
        var e = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "HOME": FileManager.default.homeDirectoryForCurrentUser.path, "TMPDIR": NSTemporaryDirectory(),
                 "LANG": "en_US.UTF-8", "PYTHONUTF8": "1", "PYTHONDONTWRITEBYTECODE": "1", "SEARXNG_URL": options.searxng.absoluteString]
        if let f = options.envFile { e["QH_ENV_FILE"] = f }
        return e
    }

    private struct Failure: Error { let code: WebRefusal }
    private static func outcome(_ end: ChildRun.End, _ data: Data) -> Result<HarnessOutput, Failure> {
        switch end {
        case .missing: return .failure(Failure(code: .toolMissing))
        case .stopped: return .failure(Failure(code: .stopped))
        case .failed: return .failure(Failure(code: .failed))
        case .tooSlow, .exited(124): return .failure(Failure(code: .tooSlow))
        case .exited(let status):
            guard let out = HarnessOutput.read(data) else { return .failure(Failure(code: status == 2 ? .toolOld : .failed)) }      // 2: qh does not know the command
            if out.ok, status == 0 { return .success(out) }
            switch out.error {
            case "search_down": return .failure(Failure(code: .searchOff))
            case "engines_busy": return .failure(Failure(code: .enginesBusy))
            case "no_results", "no_pages", "no_answer": return .failure(Failure(code: .nothingFound))
            case "model_down", "setup": return .failure(Failure(code: .modelOff))
            case "bad_query": return .failure(Failure(code: .badQuery))
            default: return .failure(Failure(code: .failed))
            }
        }
    }

    // MARK: what Jarvis says when there is no answer

    static func no(_ c: WebRefusal) -> WebReply { .no(code: c, say: line(c)) }
    static func line(_ c: WebRefusal) -> String {
        switch c {
        case .searchOff: return "I can't search the web right now. The search service on this Mac is not running; it needs Docker."
        case .enginesBusy: return "The search engines are not answering this Mac right now. Please try again in a few minutes."
        case .toolMissing: return "I can't search the web. The search tool, qh, is not on this Mac."
        case .toolUnsafe: return "I did not search. Another account on this Mac could have changed the search tool, qh."
        case .toolOld: return "I can't search the web yet. The search tool, qh, is too old and needs an update."
        case .privateWords: return "I did not search, because that would send something private to the web."
        case .badQuery: return "I could not make a search out of that."
        case .secondSearch: return "I search once for each thing you ask. Ask again if you want another search."
        case .busy: return "I am still researching something else. Say stop to end it."
        case .expired: return "That question is too old. Please ask again."
        case .stopped: return "Stopped."
        case .noStoreCheck: return "I did not search, because I could not check the words against your private data."
        case .noLog: return "I did not search, because I could not write it to the search log."
        case .nothingFound: return "I found nothing I could rely on."
        case .tooSlow: return "The search took too long, so I ended it."
        case .modelOff: return "The model did not answer, so there is no result."
        case .failed: return "The search failed."
        }
    }
}
