import Foundation

/// Runs one `qh` command as a child process. Output goes to a file, because a helper process that lives longer would keep a pipe open.
final class ChildRun: @unchecked Sendable {
    enum End: Equatable { case exited(Int32), tooSlow, stopped, missing, failed }
    private let lock = NSLock()
    private let process = Process()
    private var forced: End?
    /// `qh` needs a few seconds to take its agent down with it.
    static let grace: TimeInterval = 8
    static let maxOutput = 1_000_000

    func run(_ tool: URL, _ arguments: [String], input: String, environment: [String: String], folder: URL, limit: TimeInterval) async -> (End, Data) {
        guard FileManager.default.isExecutableFile(atPath: tool.path) else { return (.missing, Data()) }
        let out = folder.appendingPathComponent("out-\(UUID().uuidString).json")
        guard FileManager.default.createFile(atPath: out.path, contents: nil, attributes: [.posixPermissions: 0o600]), let sink = try? FileHandle(forWritingTo: out) else { return (.failed, Data()) }
        defer { try? sink.close(); try? FileManager.default.removeItem(at: out) }
        let stdin = Pipe()
        process.executableURL = tool; process.arguments = arguments; process.environment = environment; process.currentDirectoryURL = folder
        process.standardInput = stdin; process.standardOutput = sink; process.standardError = FileHandle.nullDevice
        let end: End = await withCheckedContinuation { done in
            process.terminationHandler = { p in done.resume(returning: self.ending(p.terminationStatus)) }
            lock.lock()
            if forced != nil { lock.unlock(); process.terminationHandler = nil; done.resume(returning: .stopped); return }
            do { try process.run() } catch { lock.unlock(); process.terminationHandler = nil; done.resume(returning: .failed); return }
            lock.unlock()
            _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try? stdin.fileHandleForWriting.close()
            DispatchQueue.global().asyncAfter(deadline: .now() + limit) { [weak self] in self?.end(.tooSlow) }
        }
        guard let h = try? FileHandle(forReadingFrom: out) else { return (end, Data()) }
        defer { try? h.close() }
        return (end, (try? h.read(upToCount: Self.maxOutput)) ?? Data())
    }

    func stop() { end(.stopped) }

    private func ending(_ status: Int32) -> End { lock.lock(); defer { lock.unlock() }; return forced ?? .exited(status) }

    private func end(_ why: End) {
        lock.lock(); defer { lock.unlock() }
        guard forced == nil else { return }
        guard process.processIdentifier != 0 else { forced = why; return }
        guard process.isRunning else { return }
        forced = why
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.grace) { [process] in if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
    }
}

/// The children that run now, for the moment the app ends. `qh` takes its own helpers down when it is told to stop.
final class LiveChildren: @unchecked Sendable {
    private let lock = NSLock(); private var all: [ChildRun] = []
    func set(_ c: [ChildRun]) { lock.withLock { all = c } }
    func stop() { for c in lock.withLock({ all }) { c.stop() } }
}

/// What `qh lookup --json` and `qh research --json` print.
struct HarnessOutput: Decodable {
    struct Page: Decodable { let url: String; let title: String?; let text: String }
    struct Source: Decodable { let n: Int; let url: String }
    let ok: Bool
    let error: String?
    let pages: [Page]?
    let answer: String?
    let sources: [Source]?
    static func read(_ d: Data) -> HarnessOutput? { try? JSONDecoder().decode(HarnessOutput.self, from: d) }
}

public enum SearchService {
    public static func isUp(_ base: URL) async -> Bool {
        guard base.scheme == "http", ["127.0.0.1", "localhost"].contains(base.host ?? "") else { return false }
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 2; c.timeoutIntervalForResource = 2; c.connectionProxyDictionary = [:]
        let session = URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        guard let (d, r) = try? await session.data(from: base.appendingPathComponent("healthz")), (r as? HTTPURLResponse)?.statusCode == 200 else { return false }
        return String(decoding: d.prefix(20), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "OK"
    }
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
}
