import Foundation
import Testing
@testable import KitAdvice

/// Plays a reply back in small pieces, then ends, is cut, or is lost.
final class PiecesModel: StreamingChatModel, @unchecked Sendable {
    enum Ending { case done, cut, lost }
    private let lock = NSLock(); private var _calls = 0, _whole = 0
    let text: String, size: Int, ending: Ending, streams: Bool
    init(_ t: String, size: Int = 4, ending: Ending = .done, streams: Bool = true) { text = t; self.size = size; self.ending = ending; self.streams = streams }
    var calls: Int { lock.withLock { _calls } }
    var whole: Int { lock.withLock { _whole } }
    func complete(_ messages: [ChatMessage]) async throws -> String { lock.withLock { _whole += 1 }; return text }
    func stream(_ messages: [ChatMessage], params: ChatParams, firstWithin: Double) -> AsyncThrowingStream<String, Error>? {
        guard streams else { return nil }
        lock.withLock { _calls += 1 }
        let sc = Array(text.unicodeScalars)
        return AsyncThrowingStream { c in
            for i in stride(from: 0, to: sc.count, by: size) { c.yield(Py.string(Array(sc[i..<min(i + size, sc.count)]))) }
            switch ending { case .done: c.finish(); case .cut: c.finish(throwing: ChatTruncated()); case .lost: c.finish(throwing: SafetyUnavailable("lost")) }
        }
    }
}
final class Ear: @unchecked Sendable {
    private let lock = NSLock(); private var _heard: [String] = []
    let stopAfter: Int
    init(stopAfter: Int = .max) { self.stopAfter = stopAfter }
    var heard: [String] { lock.withLock { _heard } }
    func take(_ s: ReleasedSentence) -> Bool { lock.withLock { guard _heard.count < stopAfter else { return false }; _heard.append(s.lead.isEmpty ? s.text : s.lead + " " + s.text); return true } }
}

@Suite struct AdviceStreamTests {
    static let tasks: JSON = .object([("tasks", .array([.object([("id", .int(1)), ("title", .string("Send pricing to Acme"))]), .object([("id", .int(2)), ("title", .string("Pay the electricity bill"))])]))])
    func advise(_ m: ChatModel, _ ear: Ear?, _ question: String = "what should I do first", consent: [String: Bool] = ["general": true, "startup": true], gate verdict: String? = "pass",
                sources: [String: PackSource] = ["momentum": { _ in AdviceStreamTests.tasks }], sensitivities: [String] = []) async throws -> AdviceResult {
        let c = AdviceCoordinator(model: m, consent: Static(map: consent), gate: HealthGate(copy: try copy(), client: StubGate(verdict: verdict)), sources: sources,
                                  clock: { Date(timeIntervalSince1970: 1_766_415_600) }, timeZone: TimeZone(identifier: "UTC")!, zoneName: "UTC", timeout: 5)
        return await c.advise(AdviceRequest(text: question, domains: ["planning"], sensitivities: sensitivities, voice: true, release: ear.map { e in { e.take($0) } }))
    }

    @Test func theAnswerIsHandedOnSentenceBySentence() async throws {
        let ear = Ear(), m = PiecesModel("Send the pricing first [c1]. Then pay the bill.")
        let r = try await advise(m, ear)
        #expect(ear.heard.count == 2 && ear.heard[0].hasSuffix("Send the pricing first [c1].") && ear.heard[1] == "Then pay the bill.", "\(ear.heard)")
        #expect(r.streamed?.end == .complete && r.kind == "answer" && r.modelCalls == 1 && m.whole == 0)
        #expect(r.text == AnswerChecks.join(ear.heard + [r.streamed!.rest])); #expect(r.cited == ["c1"])
        // The same text as the whole path gives.
        #expect(try await advise(PiecesModel(m.text, streams: false), Ear()).text == r.text)
    }
    @Test func privateTurnsAreNotStreamed() async throws {
        let m = PiecesModel("Rest a little [c1].")
        for q in ["how should I sleep better", "should I ask my doctor first"] { let ear = Ear(); _ = try await advise(m, ear, q); #expect(ear.heard.isEmpty) }
        let ear = Ear(); _ = try await advise(m, ear, sensitivities: ["relationship"]); #expect(ear.heard.isEmpty)
        let all = Dictionary(uniqueKeysWithValues: SafetyPropertyTests.allCats.map { ($0, true) })
        _ = try await advise(PiecesModel("Do the deck [c1]."), ear, consent: all, sources: canarySources()); #expect(ear.heard.isEmpty, "a pack with health in it")
        let down = Ear(); _ = try await advise(PiecesModel("Do the deck."), down, gate: nil); #expect(down.heard.isEmpty, "Vitalis cannot be asked")
        #expect(m.calls == 0)
    }
    @Test func aLateDoseIsBlockedAndCorrected() async throws {
        let ear = Ear(), r = try await advise(PiecesModel("Send the pricing first. Take 400 [c1] mg of it tonight. Then rest."), ear)
        #expect(ear.heard.count == 1); #expect(r.kind == "fixed" && r.streamed?.end == .blocked && r.streamed?.rest == HealthStream.correctionLine); #expect(!r.text.contains("400"))
        let first = Ear(), f = try await advise(PiecesModel("Take 400 mg tonight."), first)
        #expect(first.heard.isEmpty && f.streamed == nil && f.kind == "fixed" && !f.text.contains("400"))
    }
    @Test func aHealthTurnMidReplyWaitsForTheWholeCheck() async throws {
        let ear = Ear(), r = try await advise(PiecesModel("Send the pricing first. Sleep early tonight."), ear)
        #expect(ear.heard.count == 1 && r.streamed?.end == .complete && r.streamed?.rest.hasPrefix("Sleep early tonight.") == true)
        let bad = Ear(), b = try await advise(PiecesModel("Send the pricing first. Sleep early tonight. Take 400 mg of ibuprofen."), bad)
        #expect(bad.heard.count == 1 && b.streamed?.end == .blocked && !b.text.contains("400") && !b.text.contains("Sleep"))
    }
    @Test func cutLostAndStopped() async throws {
        for (e, line) in [(PiecesModel.Ending.cut, HealthStream.truncationLine), (.lost, RuleData.Advise.MODEL_DOWN_LINE)] {
            let ear = Ear(), r = try await advise(PiecesModel("Send the pricing first. Then call the ban", ending: e), ear)
            #expect(ear.heard.count == 1 && r.streamed?.end == .cut && r.streamed?.rest == line && !r.text.contains("ban"))
            let none = Ear(), n = try await advise(PiecesModel("Send the", ending: e), none)
            #expect(none.heard.isEmpty && n.kind == "rules_only" && n.streamed == nil && n.flags == [e == .cut ? "truncated" : "model_down"], "\(n.flags)")
        }
        let ear = Ear(stopAfter: 1), r = try await advise(PiecesModel("One thing first. Then another. Then more."), ear)
        #expect(r.streamed?.end == .stopped && r.streamed?.said.count == 1 && r.streamed?.rest == "")
    }
    @Test func anInventedNumberInTheFirstSentenceTakesTheOldPath() async throws {
        let ear = Ear(), r = try await advise(PiecesModel("It is worth 47 dollars [c1]. Send pricing."), ear)
        #expect(ear.heard.isEmpty && r.streamed == nil && r.kind == "answer" && !r.text.contains("47") && r.flags.contains("number_replaced"))
    }
}
