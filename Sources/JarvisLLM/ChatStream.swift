import Foundation
import JarvisCore

/// A piece of a streamed completion. The model's thinking is dropped here: no case could carry it.
public enum ChatDelta: Equatable, Sendable {
    case text(String)
    /// The model said why it stopped ("stop", "length"). Always the last one. A stream without it was lost and throws.
    case finished(String?)
}

public protocol StreamingTransport: ChatTransport {
    /// `request.timeout` = seconds until the first visible text. No tools can be offered (`ChatRequest` has no field for them).
    func stream(_ request: ChatRequest) -> AsyncThrowingStream<ChatDelta, Error>
}

extension URLSessionTransport: StreamingTransport {
    /// Silence between two pieces after which the reply counts as lost.
    static let stall: TimeInterval = 4
    static let maxBytes = 2_000_000

    public func stream(_ r: ChatRequest) -> AsyncThrowingStream<ChatDelta, Error> { stream(r, stall: Self.stall) }

    func stream(_ r: ChatRequest, stall: TimeInterval) -> AsyncThrowingStream<ChatDelta, Error> {
        AsyncThrowingStream { out in
            let watch = Watch(first: r.timeout, stall: stall)
            let work = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: try urlRequest(r, stream: true))
                    guard let http = response as? HTTPURLResponse else { throw LLMError.badResponse }
                    guard http.statusCode == 200 else { throw LLMError.http(http.statusCode) }
                    // A server that does not know `stream` answers whole.
                    guard http.mimeType?.lowercased() == "text/event-stream" else {
                        var data = Data()
                        for try await b in bytes { data.append(b); if data.count > Self.maxBytes { throw LLMError.badResponse } }
                        let whole = try Self.response(data)
                        if !whole.content.isEmpty { out.yield(.text(whole.content)) }
                        out.yield(.finished(whole.finishReason)); out.finish(); return
                    }
                    var reader = StreamReader(), size = 0
                    for try await line in bytes.lines {
                        size += line.utf8.count
                        if size > Self.maxBytes { throw LLMError.badResponse }
                        let deltas = try reader.read(line)
                        if reader.heardFromModel { watch.heard(visible: deltas.contains { if case .text = $0 { return true } else { return false } }) }
                        deltas.forEach { out.yield($0) }
                        if reader.isDone { out.finish(); return }
                    }
                    throw LLMError.transport("the reply ended early")
                } catch let e as LLMError { out.finish(throwing: e) }
                catch let e as URLError where e.code == .timedOut { out.finish(throwing: LLMError.timeout) }
                catch { out.finish(throwing: LLMError.transport(Redact.scrub("\(error)", secret: config.apiKey))) }
            }
            let guardian = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    if watch.isLate { out.finish(throwing: LLMError.timeout); work.cancel(); return }
                }
            }
            out.onTermination = { _ in work.cancel(); guardian.cancel() }
        }
    }
}

extension URLSessionTransport {
    package var modelName: String { config.model }

    /// The events of a streamed completion as JSON text, "[DONE]" left out. For `JarvisBrain`, the only caller that may offer the model tools
    /// (`ChatRequest` has no field for them). Same host rule, no redirects, no proxy, same limits as `stream`.
    /// `first`: seconds until the server sends anything at all; `whole`: until the end of the reply.
    package func events(body: Data, first: TimeInterval, whole: TimeInterval) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { out in
            let watch = Watch(first: first, stall: Self.stall), end = Date().addingTimeInterval(whole)
            let work = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: try urlRequest(body: body, timeout: whole))
                    guard let http = response as? HTTPURLResponse else { throw LLMError.badResponse }
                    guard http.statusCode == 200 else { throw LLMError.http(http.statusCode) }
                    guard http.mimeType?.lowercased() == "text/event-stream" else { throw LLMError.badResponse }
                    var size = 0
                    for try await line in bytes.lines {
                        size += line.utf8.count
                        if size > Self.maxBytes { throw LLMError.badResponse }
                        guard line.hasPrefix("data:") else { continue }
                        watch.heard(visible: true)
                        let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if data == "[DONE]" { out.finish(); return }
                        out.yield(data)
                    }
                    out.finish()
                } catch let e as LLMError { out.finish(throwing: e) }
                catch let e as URLError where e.code == .timedOut { out.finish(throwing: LLMError.timeout) }
                catch { out.finish(throwing: LLMError.transport(Redact.scrub("\(error)", secret: config.apiKey))) }
            }
            let guardian = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    if watch.isLate || Date() > end { out.finish(throwing: LLMError.timeout); work.cancel(); return }
                }
            }
            out.onTermination = { _ in work.cancel(); guardian.cancel() }
        }
    }
}

/// Knows when the model has been silent for too long.
private final class Watch: @unchecked Sendable {
    private let lock = NSLock(), first: TimeInterval, stall: TimeInterval, began = DispatchTime.now().uptimeNanoseconds
    private var last: UInt64?, visible = false
    init(first: TimeInterval, stall: TimeInterval) { self.first = first; self.stall = stall }
    func heard(visible v: Bool) { lock.withLock { last = DispatchTime.now().uptimeNanoseconds; visible = visible || v } }
    var isLate: Bool {
        lock.withLock {
            let now = DispatchTime.now().uptimeNanoseconds
            if !visible, Double(now - began) / 1e9 > first { return true }
            return last.map { Double(now - $0) / 1e9 > stall } ?? false
        }
    }
}

/// Server-sent events of an OpenAI-style completion, line by line.
struct StreamReader {
    private(set) var isDone = false
    /// Anything came from the model, thinking included.
    private(set) var heardFromModel = false
    private var finish: String?, finished = false
    private var thoughts = InlineThoughts()

    mutating func read(_ line: String) throws -> [ChatDelta] {
        guard !isDone, line.hasPrefix("data:") else { return [] }       // comments, event names and ids
        let body = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if body == "[DONE]" { guard finished else { throw LLMError.transport("the reply ended early") }; return end() }
        guard let o = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any], o["error"] == nil else { throw LLMError.badResponse }
        // A usage record at the end has no choices.
        guard let choice = (o["choices"] as? [[String: Any]])?.first else { return [] }
        heardFromModel = true
        var out: [ChatDelta] = []
        if let t = (choice["delta"] as? [String: Any])?["content"] as? String, !t.isEmpty { let v = thoughts.visible(t); if !v.isEmpty { out.append(.text(v)) } }
        if let f = choice["finish_reason"] as? String { finish = f; finished = true; return out + end() }
        return out
    }
    private mutating func end() -> [ChatDelta] {
        isDone = true
        let left = thoughts.rest()
        return (left.isEmpty ? [] : [.text(left)]) + [.finished(finish)]
    }
}

/// Some servers put the thinking into the text, as a leading <think> block. It may be split over any number of pieces.
struct InlineThoughts {
    private enum Place { case start, inside, after }
    private var place = Place.start, held = ""
    mutating func visible(_ t: String) -> String {
        if place == .after { return t }
        held += t
        if place == .start {
            let lead = held.drop { $0.isWhitespace }
            if lead.count < 7, "<think>".hasPrefix(lead) { return "" }
            guard lead.hasPrefix("<think>") else { place = .after; defer { held = "" }; return held }
            place = .inside
        }
        guard let end = held.range(of: "</think>") else { return "" }
        defer { held = "" }
        place = .after
        return String(held[end.upperBound...])
    }
    /// What was kept because it could have become a tag. Thinking that never ended stays hidden.
    mutating func rest() -> String { defer { held = "" }; return place == .start ? held : "" }
}
