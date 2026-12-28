import AVFoundation
import Foundation
import JarvisTrust

/// The neural voices that may be chosen.
public enum NeuralSpeaker: String, CaseIterable, Sendable {
    case heart = "af_heart", bella = "af_bella"
    /// As kept in `voice.json`.
    public var id: String { "kokoro.\(rawValue)" }
    public init?(id: String?) { guard let s = Self.allCases.first(where: { $0.id == id }) else { return nil }; self = s }
    public var candidate: VoiceCandidate { VoiceCandidate(id: id, name: self == .heart ? "Heart" : "Bella", language: "en-US", female: true, quality: 4) }
}

/// Renders one sentence at a time. `done` is called once on any thread; nil means it failed.
public protocol NeuralRendering: AnyObject, Sendable {
    /// Starts it when it is not running. Returns at once.
    func start()
    var isReady: Bool { get }
    func render(_ text: String, voice: NeuralSpeaker, speed: Double, done: @escaping @Sendable (AVAudioPCMBuffer?) -> Void)
}

/// Kokoro in a child process of its own, talked to through its stdin and stdout only (Tools/kokoro_voice). It has no network, may write only into
/// a private temporary folder, cannot read the user's files (`rules`), and ends with Jarvis. The words go through the pipe: never into an argument, a file or a log.
public final class KokoroHelper: NeuralRendering, @unchecked Sendable {
    public struct Place: Sendable {
        public var folder: URL, script: URL
        public init(folder: URL, script: URL) { self.folder = folder; self.script = script }
        var python: URL { folder.appendingPathComponent("venv/bin/python") }
        var models: URL { folder.appendingPathComponent("models") }
        /// Outside of the repository, because the phonemizer in it is under the GPL (Tools/kokoro_voice/README.md).
        public static let standardFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/jarvis/kokoro")

        /// The program behind the links of the environment, and the folder its own library is in.
        var base: URL? {
            guard let real = KokoroHelper.real(python.path) else { return nil }
            return URL(fileURLWithPath: real).deletingLastPathComponent().deletingLastPathComponent()
        }
        private var packages: [URL] {
            let lib = folder.appendingPathComponent("venv/lib")
            return ((try? FileManager.default.contentsOfDirectory(atPath: lib.path)) ?? []).map { lib.appendingPathComponent($0 + "/site-packages") }.filter { FileManager.default.fileExists(atPath: $0.path) }
        }

        /// nil when something is missing, or when somebody else could have changed what would be started.
        public static func find(folder: URL = standardFolder, script: URL? = Bundle.main.url(forResource: "kokoro_helper", withExtension: "py")) -> Place? {
            guard let script else { return nil }
            let p = Place(folder: folder, script: script), fm = FileManager.default
            guard fm.isExecutableFile(atPath: p.python.path), fm.isReadableFile(atPath: script.path),
                  ["kokoro-v1.0.int8.onnx", "voices-v1.0.bin"].allSatisfy({ fm.isReadableFile(atPath: p.models.appendingPathComponent($0).path) }),
                  // The interpreter too, wherever its links lead, and the packages it loads. The model files are checked by their hash at every start.
                  ([p.python, script] + ["kokoro-v1.0.int8.onnx", "voices-v1.0.bin"].map(p.models.appendingPathComponent) + p.packages).allSatisfy({ TrustedPath.isOurs($0.path) }),
                  // The sandbox opens the folder of the interpreter for reading: never one that has the home folder in it.
                  let base = p.base, !(NSHomeDirectory() + "/").hasPrefix(base.path == "/" ? "/" : base.path + "/") else { return nil }
            return p
        }
    }

    private struct Job { let id: Int, line: Data, done: @Sendable (AVAudioPCMBuffer?) -> Void }
    private let command: (tool: URL, arguments: [String])
    private let temp: URL
    /// How long one sentence, and the start, may take.
    private let limit: TimeInterval, startLimit: TimeInterval
    private let maxStarts: Int
    private let restartAfter: TimeInterval = 0.5
    private let queue = DispatchQueue(label: "jarvis.voice.kokoro", qos: .userInitiated)
    // On `queue`.
    private var process: Process?, input: FileHandle?, run = 0, counter = 0
    private var jobs: [Job] = [], buffer = Data(), body: (id: Int, rate: Double, bytes: Int)?
    private var starts: [Date] = []
    private var closed = false
    private let lock = NSLock()
    private var ready = false
    static let maxBytes = 24_000 * 2 * 90

    public convenience init(place p: Place, limit: TimeInterval = 4) {
        let temp = Self.privateFolder()
        self.init(tool: URL(fileURLWithPath: "/usr/bin/sandbox-exec"), arguments: Self.sandbox(p, temp: temp) + ["-I", "-B", p.script.path, "--models", p.models.path], temp: temp, limit: limit)
    }

    /// Later rules win. It may not: use the network, write outside of its temporary folder, read what is in the home folder, on other disks or in
    /// temporary files of others (Jarvis' own data, documents, the key file), start another program, or ask a system service to do any of it.
    /// Names and sizes of files can still be asked for: Python needs that on the way to its own files.
    static let rules = """
    (version 1)(allow default)
    (deny network*)
    (deny file-write*)(allow file-write* (subpath (param "TEMP")) (literal "/dev/null"))
    (deny file-read-data (subpath (param "HOME")) (subpath "/Users") (subpath "/Volumes") (subpath (param "SHARED")) (subpath "/private/var/tmp") (subpath "/private/var/folders"))
    (allow file-read-data (subpath (param "VENV")) (subpath (param "MODELS")) (subpath (param "BASE")) (subpath (param "TEMP")) (literal (param "SCRIPT")))
    (deny process-fork)
    (deny process-exec*)(allow process-exec* (literal (param "PYTHON")) (subpath (param "BASE")))
    (deny mach-lookup)(deny appleevent-send)
    """
    /// The arguments of `sandbox-exec` up to and with the interpreter. The kernel's rules know only real paths.
    static func sandbox(_ p: Place, temp: URL) -> [String] {
        let venv = real(p.folder.appendingPathComponent("venv").path) ?? "/var/empty"
        let names = ["TEMP": temp.path, "SHARED": real("/tmp") ?? "/tmp", "HOME": real(NSHomeDirectory()) ?? NSHomeDirectory(), "VENV": venv, "MODELS": real(p.models.path) ?? "/var/empty",
                     "BASE": p.base?.path ?? "/var/empty", "SCRIPT": real(p.script.path) ?? "/var/empty", "PYTHON": venv + "/bin/python"]
        return names.sorted { $0.key < $1.key }.flatMap { ["-D", "\($0.key)=\($0.value)"] } + ["-p", rules, p.python.path]
    }
    static func real(_ path: String) -> String? { realpath(path, nil).map { p in defer { free(p) }; return String(cString: p) } }

    /// Any program that speaks the protocol (tests).
    init(tool: URL, arguments: [String], temp: URL, limit: TimeInterval = 4, startLimit: TimeInterval = 60, maxStarts: Int = 3) {
        command = (tool, arguments); self.temp = temp; self.limit = limit; self.startLimit = startLimit; self.maxStarts = maxStarts
    }
    deinit { process?.terminate() }

    /// A folder of this process. What a killed helper of an earlier run left behind is removed.
    private static func privateFolder() -> URL {
        let fm = FileManager.default, base = fm.temporaryDirectory.resolvingSymlinksInPath()
        for name in (try? fm.contentsOfDirectory(atPath: base.path)) ?? [] where name.hasPrefix("jarvis-voice-") {
            if let pid = Int32(name.split(separator: "-")[2]), kill(pid, 0) == -1, errno == ESRCH { try? fm.removeItem(at: base.appendingPathComponent(name)) }
        }
        let own = base.appendingPathComponent("jarvis-voice-\(getpid())-\(UUID().uuidString.prefix(8))")
        try? fm.createDirectory(at: own, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // The kernel's rules know only the real path ("/private/var/...").
        return real(own.path).map { URL(fileURLWithPath: $0) } ?? own
    }

    public var isReady: Bool { lock.withLock { ready } }
    var processID: Int32? { queue.sync { process?.processIdentifier } }

    public func start() { queue.async { [self] in launch() } }

    private func launch() {
        guard process == nil else { return }
        // One that keeps failing stays off for a while.
        starts.removeAll { Date().timeIntervalSince($0) > 3600 }
        guard starts.count < maxStarts else { return }
        starts.append(Date())
        // The system may have cleared its temporary files since the last start.
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let p = Process(), toIt = Pipe(), fromIt = Pipe()
        p.executableURL = command.tool; p.arguments = command.arguments
        p.environment = ["PATH": "/usr/bin:/bin", "TMPDIR": temp.path, "HOME": temp.path, "LANG": "en_US.UTF-8", "ORT_DISABLE_TELEMETRY": "1"]
        p.currentDirectoryURL = temp
        p.standardInput = toIt; p.standardOutput = fromIt; p.standardError = FileHandle.nullDevice
        run += 1
        let mine = run
        // A helper that has just died must not take Jarvis with it.
        _ = fcntl(toIt.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        fromIt.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil }
            self?.queue.async { d.isEmpty ? self?.over(mine) : self?.arrived(d, mine) }
        }
        do { try p.run() } catch { fromIt.fileHandleForReading.readabilityHandler = nil; return }
        process = p; input = toIt.fileHandleForWriting
        queue.asyncAfter(deadline: .now() + startLimit) { [weak self] in if let self, self.run == mine, !self.isReady { self.over(mine) } }
    }

    public func render(_ text: String, voice: NeuralSpeaker, speed: Double, done: @escaping @Sendable (AVAudioPCMBuffer?) -> Void) {
        queue.async { [self] in
            counter += 1
            guard isReady, input != nil, let line = try? JSONSerialization.data(withJSONObject: ["id": counter, "text": text, "voice": voice.rawValue, "speed": speed]) else { return done(nil) }
            jobs.append(Job(id: counter, line: line + Data([10]), done: done))
            if jobs.count == 1 { send() }
        }
    }

    /// One at a time, so that the limit counts from when it is really worked on.
    private func send() {
        guard let j = jobs.first, let input else { return }
        let mine = run
        do { try input.write(contentsOf: j.line) } catch { return over(mine) }
        queue.asyncAfter(deadline: .now() + limit) { [weak self] in if let self, self.run == mine, self.jobs.first?.id == j.id { self.over(mine) } }
    }

    private func arrived(_ d: Data, _ mine: Int) {
        guard run == mine, process != nil else { return }
        buffer.append(d)
        while true {
            if let b = body {
                guard buffer.count >= b.bytes else { return }
                let pcm = Data(buffer.prefix(b.bytes)); buffer = Data(buffer.dropFirst(b.bytes)); body = nil
                finish(b.id, Self.audio(pcm, rate: b.rate), mine)
            } else {
                guard let end = buffer.firstIndex(of: 10) else { if buffer.count > 4096 { over(mine) }; return }
                let line = Data(buffer[buffer.startIndex..<end]); buffer = Data(buffer[buffer.index(after: end)...])
                guard let h = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return over(mine) }
                if !isReady { guard h["ready"] as? Bool == true else { return over(mine) }; lock.withLock { ready = true }; continue }
                guard let id = h["id"] as? Int, id == jobs.first?.id else { return over(mine) }
                if h["ok"] as? Bool == true {
                    guard let n = h["bytes"] as? Int, n > 0, n % 2 == 0, n <= Self.maxBytes, let rate = h["rate"] as? Double, (8000...48000).contains(rate) else { return over(mine) }
                    body = (id, rate, n)
                } else { finish(id, nil, mine) }
            }
            if run != mine || process == nil { return }
        }
    }

    private func finish(_ id: Int, _ b: AVAudioPCMBuffer?, _ mine: Int) {
        guard let j = jobs.first, j.id == id else { return over(mine) }
        jobs.removeFirst()
        send()
        j.done(b)
    }

    /// It ended, hung or talks nonsense. Whoever waits is told; the next `start` tries again.
    private func over(_ mine: Int) {
        guard run == mine, let p = process else { return }
        lock.withLock { ready = false }
        process = nil; try? input?.close(); input = nil; buffer = Data(); body = nil
        if p.isRunning { p.terminate(); let pid = p.processIdentifier; queue.asyncAfter(deadline: .now() + 1) { if p.isRunning { kill(pid, SIGKILL) } } }
        let waiting = jobs; jobs = []
        waiting.forEach { $0.done(nil) }
        // Loaded again now, so that the next line does not fall to the system voice. `maxStarts` bounds it.
        if !closed { queue.asyncAfter(deadline: .now() + restartAfter) { [weak self] in if let self, !self.closed { self.launch() } } }
    }

    /// Ends the helper and removes its folder.
    public func shutDown() {
        queue.sync { closed = true; over(run); starts = [Date](repeating: Date(), count: maxStarts) }
        try? FileManager.default.removeItem(at: temp)
    }

    static func audio(_ pcm: Data, rate: Double) -> AVAudioPCMBuffer? {
        guard let f = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: false),
              let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(pcm.count / 2)) else { return nil }
        b.frameLength = b.frameCapacity
        pcm.withUnsafeBytes { raw in _ = memcpy(b.int16ChannelData![0], raw.baseAddress!, pcm.count) }
        return b
    }
}
