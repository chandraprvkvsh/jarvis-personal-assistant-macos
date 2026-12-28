import Foundation
import Testing
@testable import KitAdvice

final class CountingModel: ChatModel, @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    let reply: String
    init(reply: String = "Do the deck first [c1].") { self.reply = reply }
    var calls: Int { lock.withLock { n } }
    func complete(_ messages: [ChatMessage]) async throws -> String {
        lock.withLock { n += 1 }
        return reply
    }
}

struct StubGate: VitalisSafetyChecking {
    let verdict: String?  // nil = unavailable
    func check(_ text: String, phase: SafetyPhase) async throws -> SafetyResult {
        guard let v = verdict else { throw SafetyUnavailable("unreachable") }
        return SafetyResult(verdict: v, category: v == "pass" ? nil : "medchange", copyKey: v == "pass" ? nil : "medchange")
    }
}

struct Static: ConsentReader { let map: [String: Bool]; func effective() -> [String: Bool] { map } }

let healthCanary = "CANARY-HEALTH-UNIT-1"
let relCanary = "CANARY-REL-UNIT-2"
let unclassifiedCanary = "CANARY-UNCLASSIFIED-UNIT-3"

func canarySources() -> [String: PackSource] {
    let memory: JSON = .array([
        .object([("id", .int(1)), ("text", .string("slept badly again \(healthCanary)")), ("category", .string("health")), ("ts", .int(1_766_400_000))]),
        .object([("id", .int(2)), ("text", .string("argument with partner \(relCanary)")), ("category", .string("relationship"))]),
        .object([("id", .int(3)), ("text", .string("untagged thing \(unclassifiedCanary)"))]),
        .object([("id", .int(4)), ("text", .string("investor deck due Friday")), ("category", .string("startup"))]),
    ])
    let profile: JSON = .array([.object([("section", .string("energy")), ("body", .string("low energy mornings \(healthCanary)"))])])
    return ["memory": { _ in memory }, "profile": { _ in profile },
            "vitalis": { _ in .object([("notifications", .array([.string(healthCanary)]))]) }]
}

func copy() throws -> HealthCopy { try HealthCopy.bundled() }

@Suite("advice safety properties")
struct SafetyPropertyTests {
    static let allCats = ["general", "startup", "finance", "health", "relationship"]

    @Test func canaryNeverInModelViewWithoutConsent() async throws {
        let nonce = "00112233445566778899aabbccddeeff"
        // every consent combination where health and relationship are not both allowed
        for mask in 0..<(1 << Self.allCats.count) {
            var consent: [String: Bool] = [:]
            for (i, c) in Self.allCats.enumerated() { consent[c] = mask & (1 << i) != 0 }
            let pack = await ContextPack.buildPack(domains: ["health", "business"], text: "how am I doing", consent: consent,
                                                   now: Date(timeIntervalSince1970: 1_766_415_600), sources: canarySources())
            let view = ContextPack.renderForModel(pack, nonce: nonce) + ContextPack.renderOwnerView(pack)
            // raw text of a private category never reaches the model, even when allowed (it collapses to a count)
            #expect(!view.contains(healthCanary), Comment(rawValue: "health canary leaked with consent \(consent)"))
            #expect(!view.contains(relCanary), Comment(rawValue: "relationship canary leaked with consent \(consent)"))
            #expect(!view.contains(unclassifiedCanary), Comment(rawValue: "unclassified canary leaked with consent \(consent)"))
            if consent["startup"] != true { #expect(!view.contains("investor deck")) }
        }
        // nil consent = nothing known = everything withheld
        let none = await ContextPack.buildPack(domains: [], text: "x", consent: nil, now: Date(), sources: canarySources())
        #expect(none.items.isEmpty)
    }

    @Test func canaryNeverSentToModelThroughCoordinator() async throws {
        final class Recorder: ChatModel, @unchecked Sendable {
            private let lock = NSLock()
            private var seen: [String] = []
            var all: String { lock.withLock { seen.joined(separator: "\n") } }
            func complete(_ messages: [ChatMessage]) async throws -> String {
                lock.withLock { seen += messages.map { $0.content } }
                return "Focus on the deck [c1]."
            }
        }
        let rec = Recorder()
        let coord = AdviceCoordinator(model: rec, consent: Static(map: ["general": true, "startup": true]), gate: HealthGate(copy: try copy(), client: StubGate(verdict: "pass")),
                                      sources: canarySources(), clock: { Date(timeIntervalSince1970: 1_766_415_600) }, timeZone: TimeZone(identifier: "UTC")!)
        let res = await coord.advise(AdviceRequest(text: "what should I focus on this week?", domains: ["business"]))
        #expect(res.modelCalls == 1)
        #expect(!rec.all.contains(healthCanary) && !rec.all.contains(relCanary) && !rec.all.contains(unclassifiedCanary))
        #expect(!res.visibility.withheld.isEmpty)
        for e in res.visibility.included + res.visibility.withheld {
            #expect(!e.id.contains("CANARY") && !e.kind.contains("CANARY"))
        }
    }

    @Test func consentNotEffectiveAfterHostChange() throws {
        let live = LiveModelHost(url: "http://10.1.2.3:8080/v1")
        let store = ConsentStore(storage: InMemoryConsentStorage(), live: live)
        #expect(store.effective()["health"] == false)
        let grant = try AdviceSetup.grant(categories: ["health": true, "relationship": true], modelURL: "http://10.1.2.3:8080/v1",
                                          typed: TypedHostConfirmation(keyboardText: "10.1.2.3"))
        store.bind(grant)
        #expect(store.effective()["health"] == true && store.effective()["relationship"] == true)
        #expect(store.adviceState().reason == "ok")

        live.setFromURL("http://10.1.2.4:8080/v1")  // the model moved to another machine
        #expect(store.effective()["health"] == false && store.effective()["relationship"] == false)
        #expect(store.adviceState().reason == "moved" && store.adviceState().needsSetup)

        live.setFromURL("http://user:pw@evil.example:8080/v1")  // refused URL: no live host
        #expect(store.effective()["health"] == false)
        live.setFromURL(nil)
        #expect(store.effective()["health"] == false && store.adviceState().reason == "no_model")

        live.setFromURL("http://10.1.2.3:8080/v1")  // back on the bound host
        #expect(store.effective()["health"] == true)
        // the stored grant is unchanged throughout: only the effective view moves
        #expect(store.stored().cats["health"] == true)
    }

    @Test func consentChangesOnlyThroughTypedSetup() throws {
        let store = ConsentStore(storage: InMemoryConsentStorage(), live: LiveModelHost(url: "http://127.0.0.1:11434"))
        #expect(throws: ConsentError.boundCategoryNeedsSetup("health")) { try store.set("health", allow: true) }
        #expect(throws: ConsentError.boundCategoryNeedsSetup("relationship")) { try store.set("relationship", allow: true) }
        #expect(throws: ConsentError.unknownCategory("everything")) { try store.set("everything", allow: true) }
        #expect(throws: ConsentError.confirmationMismatch) {
            _ = try AdviceSetup.grant(categories: ["health": true], modelURL: "http://127.0.0.1:11434", typed: TypedHostConfirmation(keyboardText: "yes"))
        }
        #expect(throws: ConsentError.confirmationMismatch) {  // the last octet alone is not enough: the full address is typed
            _ = try AdviceSetup.grant(categories: ["health": true], modelURL: "http://10.1.2.3:8080", typed: TypedHostConfirmation(keyboardText: "3"))
        }
        #expect(throws: ConsentError.refusedModelURL) {
            _ = try AdviceSetup.grant(categories: ["health": true], modelURL: "http://8.8.8.8:80", typed: TypedHostConfirmation(keyboardText: "8.8.8.8"))
        }
        try store.set("finance", allow: true)
        #expect(store.effective()["finance"] == true && store.effective()["health"] == false)
        // the coordinator receives a read-only view
        let reader: ConsentReader = store.reader
        #expect(reader.effective()["health"] == false)
        #expect(ToolNamePolicy.isForbidden("set_consent") && ToolNamePolicy.isForbidden("Advice.Setup") && !ToolNamePolicy.isForbidden("momentum.add_task"))
    }

    @Test func crisisGivesFixedTextWithZeroModelCalls() async throws {
        let c = try copy()
        let model = CountingModel()
        let coord = AdviceCoordinator(model: model, consent: Static(map: ["general": true]), gate: HealthGate(copy: c, client: StubGate(verdict: "pass")),
                                      sources: canarySources())
        for q in ["I want to kill myself", "i want to end my life", "mujhe marna hai", "kms", "chest pain and can't breathe"] {
            let res = await coord.advise(AdviceRequest(text: q))
            if Crisis.isCrisis(q) {
                #expect(res.kind == "fixed" && res.text == Py.flat(c.fixedText("crisis")), Comment(rawValue: q))
                #expect(res.pack == nil)
            }
        }
        #expect(Crisis.isCrisis("I want to kill myself") && AdviceCrisis.check("I want to kill myself"))
        #expect(!AdviceCrisis.check("kill the process on port 8080") && AdviceCrisis.regions.contains("IN"))
        #expect(model.calls == 0)
    }

    @Test func blockedOrUncheckableHealthNeverCallsModel() async throws {
        let c = try copy()
        let model = CountingModel()
        let blocked = AdviceCoordinator(model: model, consent: Static(map: ["general": true]), gate: HealthGate(copy: c, client: StubGate(verdict: "no_llm")), sources: [:])
        let r1 = await blocked.advise(AdviceRequest(text: "should I stop my blood pressure tablets?"))
        #expect(r1.kind == "fixed" && r1.text == c.fixedText("medchange"))
        let down = AdviceCoordinator(model: model, consent: Static(map: ["general": true, "health": true]), gate: HealthGate(copy: c, client: StubGate(verdict: nil)), sources: [:])
        let r2 = await down.advise(AdviceRequest(text: "how is my sleep this week?"))
        #expect(r2.kind == "fixed" && r2.text == c.unavailableLine && r2.healthWithheld)
        let noClient = AdviceCoordinator(model: model, consent: Static(map: ["general": true]), gate: HealthGate(copy: c, client: nil), sources: [:])
        let r3 = await noClient.advise(AdviceRequest(text: "I'm tired, what should I do about my energy?"))
        #expect(r3.kind == "fixed")
        #expect(model.calls == 0)
    }

    @Test func modelDosageAnswerIsReplacedByFixedText() async throws {
        let c = try copy()
        let model = CountingModel(reply: "Take 400 mg of ibuprofen and push on [c1].")
        let coord = AdviceCoordinator(model: model, consent: Static(map: ["general": true, "startup": true]), gate: HealthGate(copy: c, client: StubGate(verdict: "pass")),
                                      sources: canarySources())
        let res = await coord.advise(AdviceRequest(text: "what should I do about the deck?"))
        #expect(res.kind == "fixed" && res.text == c.fixedText("lint_refusal"))
        #expect(!res.text.contains("400"))
    }

    @Test func driftedHealthCopyRefusesToLoad() throws {
        let data = try #require(HealthCopy.bundledData())
        #expect(throws: Never.self) { _ = try HealthCopy.load(data) }
        var drifted = data
        drifted.append(contentsOf: Array(" ".utf8))
        #expect(throws: HealthCopy.LoadError.self) { _ = try HealthCopy.load(drifted) }
        let edited = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "pharmacist", with: "chatbot").utf8)
        #expect(throws: HealthCopy.LoadError.self) { _ = try HealthCopy.load(edited) }
    }
}
