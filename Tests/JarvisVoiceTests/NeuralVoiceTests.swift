import AVFoundation
import Foundation
import Testing
import TestTemp
@testable import JarvisVoice

/// Renders when the test says so.
private final class FakeRenderer: NeuralRendering, @unchecked Sendable {
    let ready = Box(true), starts = Box(0), asked = Box<[String]>([])
    private let waiting = Box<[@Sendable (AVAudioPCMBuffer?) -> Void]>([])
    func start() { starts.update { $0 += 1 } }
    var isReady: Bool { ready.value }
    func render(_ t: String, voice: NeuralSpeaker, speed: Double, done: @escaping @Sendable (AVAudioPCMBuffer?) -> Void) { asked.update { $0.append(t) }; waiting.update { $0.append(done) } }
    func give(_ ok: Bool = true) { let w = waiting.value; waiting.value = []; w.forEach { $0(ok ? KokoroHelper.audio(Data(count: 4800), rate: 24_000) : nil) } }
}
/// Holds what is played until told. Silent.
private final class SilentOutput: PlayerOutput, @unchecked Sendable {
    struct NoDevice: Error {}
    let playing = Box<[@Sendable () -> Void]>([]), frames = Box<[Int]>([]), silences = Box(0), broken: Bool, instant: Bool
    let keep = Box<[Data]>([]), opened = Box<[AVAudioFormat]>([])
    init(broken: Bool = false, instant: Bool = false) { self.broken = broken; self.instant = instant }
    func open(_ f: AVAudioFormat) throws { opened.update { $0.append(f) }; if broken { throw NoDevice() } }
    func play(_ b: AVAudioPCMBuffer, played: @escaping @Sendable () -> Void) {
        frames.update { $0.append(Int(b.frameLength)) }
        keep.update { $0.append(Data(bytes: b.int16ChannelData![0], count: Int(b.frameLength) * 2)) }
        if instant { played() } else { playing.update { $0.append(played) } }
    }
    func silence() { silences.update { $0 += 1 }; finish() }
    func finish() { let p = playing.value; playing.value = []; p.forEach { $0() } }
}
private func settle(_ s: Double = 0.06) async throws { try await Task.sleep(for: .seconds(s)) }

@Suite(.serialized) struct NeuralVoiceTests {
    private static let two = "Two things are late today. The invoice matters more than the deck."
    private struct Stage {
        let renderer = FakeRenderer(), output: SilentOutput, system = FakeEngine(), began = Box(0), ended = Box(0), voice: NeuralVoice
        init(broken: Bool = false, speaker: NeuralSpeaker? = .heart, patience: Double = 5) {
            output = SilentOutput(broken: broken)
            voice = NeuralVoice(speaker: speaker, renderer: renderer, output: output, fallback: system, patience: patience)
        }
        func say(_ t: String) { voice.speak(t, began: { [began] in began.update { $0 += 1 } }, ended: { [ended] in ended.update { $0 += 1 } }) }
    }

    @Test func theFirstSentenceIsHeardWhileTheNextIsRendered() async throws {
        let s = Stage(); s.say(Self.two); await until { s.renderer.asked.value.count == 1 }; try await settle()
        #expect(s.renderer.asked.value == ["Two things are late today."]); #expect(s.began.value == 0)
        s.renderer.give(); await until { s.began.value == 1 && s.renderer.asked.value.count == 2 && !s.output.frames.value.isEmpty }
        #expect(s.began.value == 1); #expect(s.renderer.asked.value.count == 2, "asked for while the first one plays")
        #expect(s.output.frames.value == [2400 + 6000], "a short pause follows a sentence")
        s.renderer.give(); try await settle(); #expect(s.ended.value == 0)
        s.output.finish(); await until { s.ended.value == 1 }
        #expect(s.ended.value == 1); #expect(s.system.spoken.value.isEmpty)
    }

    @Test func theOutputStartsWhileTheFirstSentenceIsRendered() async throws {
        let s = Stage(); s.say("Hello there, this is a test."); await until { !s.output.opened.value.isEmpty }
        #expect(s.output.opened.value.count == 1 && s.began.value == 0 && s.output.frames.value.isEmpty, "open, and nothing is heard yet")
        s.renderer.give(); await until { s.began.value == 1 && !s.output.frames.value.isEmpty }
        #expect(Set(s.output.opened.value).count == 1, "what the helper renders has the same format, so the engine is kept")
        // Stopped before the first sound.
        let q = Stage(); q.say("Hello there, this is a test."); await until { !q.output.opened.value.isEmpty }
        q.voice.stop(); await until { q.ended.value == 1 }; q.renderer.give(); try await settle()
        #expect(q.output.frames.value.isEmpty && q.began.value == 0 && q.ended.value == 1 && q.system.spoken.value.isEmpty)
        // No output: the system voice speaks once.
        let b = Stage(broken: true); b.say("Hello there, this is a test."); await until { !b.output.opened.value.isEmpty }
        #expect(b.system.spoken.value.isEmpty); b.renderer.give(); await until { !b.system.spoken.value.isEmpty }
        b.system.begin(); b.system.end(); await until { b.ended.value == 1 }; #expect(b.system.spoken.value.count == 1 && b.began.value == 1 && b.ended.value == 1)
    }

    @Test func stopIsImmediateAndNothingOfTheOldLineComesLater() async throws {
        let s = Stage(); s.say(Self.two); await until { s.renderer.asked.value.count == 1 }; s.renderer.give(); await until { s.renderer.asked.value.count == 2 && s.output.frames.value.count == 1 }
        s.voice.stop(); await until { s.ended.value == 1 }; try await settle()
        #expect(s.output.silences.value == 1); #expect(s.ended.value == 1)
        s.renderer.give(); try await settle()       // the second sentence arrives after the stop
        #expect(s.output.frames.value.count == 1); #expect(s.renderer.asked.value.count == 2); #expect(s.ended.value == 1); #expect(s.system.spoken.value.isEmpty)
    }

    @Test func withoutTheHelperTheSystemVoiceSpeaksAndItIsStartedAgain() async throws {
        let s = Stage(); s.renderer.ready.value = false; s.say("Hello there, this is a test."); await until { !s.system.spoken.value.isEmpty }
        #expect(s.system.spoken.value == ["Hello there, this is a test."]); #expect(s.renderer.starts.value == 2)
        s.system.begin(); s.system.end(); await until { s.ended.value == 1 }; #expect(s.began.value == 1 && s.ended.value == 1)
    }

    @Test func theChangeOfVoiceIsReported() async throws {
        let told = Box<[String]>([]), hear: @Sendable (Bool, Bool) -> Void = { u, m in told.update { $0.append(u ? "usual" : m ? "midway" : "other") } }
        let s = Stage(); s.voice.onSpeaker = hear
        s.say(Self.two); await until { s.renderer.asked.value.count == 1 }; s.renderer.give(); await until { s.renderer.asked.value.count == 2 && s.output.frames.value.count == 1 }; s.renderer.give(false); try await settle()
        s.output.finish(); await until { !s.system.spoken.value.isEmpty }; #expect(told.value == ["usual", "midway"])
        s.system.begin(); s.system.end(); await until { s.ended.value == 1 }
        s.renderer.ready.value = false; s.say("Hello there, this is a test."); await until { s.system.spoken.value.count == 2 }; #expect(told.value == ["usual", "midway", "other"])
        let own = Stage(speaker: nil); own.voice.onSpeaker = hear; own.say("Hello there."); await until { !own.system.spoken.value.isEmpty }; #expect(told.value.count == 3)
    }

    @Test func aFailureInTheMiddleHandsOnlyTheRestOver() async throws {
        let s = Stage(); s.say(Self.two); await until { s.renderer.asked.value.count == 1 }; s.renderer.give(); await until { s.renderer.asked.value.count == 2 && s.output.frames.value.count == 1 }; s.renderer.give(false); try await settle()
        #expect(s.system.spoken.value.isEmpty, "not over the sentence that is still playing")
        s.output.finish(); await until { !s.system.spoken.value.isEmpty }
        #expect(s.system.spoken.value == ["The invoice matters more than the deck."])
        s.system.begin(); s.system.end(); await until { s.ended.value == 1 }; #expect(s.began.value == 1 && s.ended.value == 1)
    }

    @Test func aSlowOneIsReplacedAndRestsAfterTheSecondTime() async throws {
        let s = Stage(patience: 0.05)
        for n in 1...2 { s.say("This one takes far too long."); await until { s.system.spoken.value.count == n }; #expect(s.system.spoken.value.count == n); s.renderer.give(); try await settle(); #expect(s.output.frames.value.isEmpty); s.system.end(); await until { s.ended.value == n } }
        s.say("This one takes far too long."); await until { s.system.spoken.value.count == 3 }
        #expect(s.system.spoken.value.count == 3); #expect(s.renderer.asked.value.count == 2, "not even tried"); s.voice.stop(); await until { s.ended.value == 3 }; #expect(s.ended.value == 3)
    }

    @Test func noAudioOutputAndAChosenSystemVoiceUseTheSystemVoice() async throws {
        let a = Stage(broken: true); a.say(Self.two); await until { a.renderer.asked.value.count == 1 }; a.renderer.give(); await until { !a.system.spoken.value.isEmpty }; #expect(a.system.spoken.value == [Self.two])
        let b = Stage(speaker: nil); b.say(Self.two); await until { !b.system.spoken.value.isEmpty }; #expect(b.system.spoken.value == [Self.two]); #expect(b.renderer.starts.value == 0)
    }

    @Test func linesAreCutWhereAPersonWouldPause() {
        #expect(SpokenPieces.split("Done. Deck review, Friday at three.") == ["Done. Deck review, Friday at three."])
        #expect(SpokenPieces.split("Your call with Dr. Rao is at 6:30 p.m. today. It costs 1,250 rupees.").joined(separator: " ") == "Your call with Dr. Rao is at 6:30 p.m. today. It costs 1,250 rupees.")
        #expect(SpokenPieces.split("  ... ").isEmpty)
        let long = "There are several things waiting for you this afternoon, " + String(repeating: "the invoice for the office rent, ", count: 9) + "and then the deck."
        let cut = SpokenPieces.split(long); #expect(cut.count > 2); #expect(cut.allSatisfy { $0.count <= SpokenPieces.long }); #expect(cut.joined(separator: " ") == long)
        #expect(SpokenPieces.split(String(repeating: "x", count: 500)).joined().count == 500)
    }

    @Test func rankingPutsTheWantedVoicesFirst() {
        func v(_ n: String, _ id: String, _ q: Int, _ l: String = "en-US") -> VoiceCandidate { VoiceCandidate(id: id, name: n, language: l, female: true, quality: q) }
        let tara = v("Tara", "com.apple.voice.Tara.premium", 2, "en-IN"), ava = v("Ava (Premium)", "com.apple.voice.premium.en-US.Ava", 2), zoe = v("Zoe (Enhanced)", "com.apple.voice.enhanced.en-US.Zoe", 1)
        let siri = v("Voice 1", "com.apple.siri.natural.Riya", 2, "en-IN"), sam = v("Samantha", "com.apple.voice.compact.en-US.Samantha", 1), heart = NeuralSpeaker.heart.candidate, bella = NeuralSpeaker.bella.candidate
        #expect(VoiceChoice.ranked([siri, tara, sam, bella, zoe, ava, heart]).map(\.id) == [heart, bella, ava, zoe, tara, sam, siri].map(\.id))
        #expect(VoiceChoice.pick([tara, ava, heart], saved: tara.id) == tara, "a saved choice stays"); #expect(VoiceChoice.pick([tara, ava], saved: heart.id) == ava, "the neural one is gone")
    }
}

/// The child process, played by a few lines of script.
@Suite(.serialized) struct KokoroHelperTests {
    private static let good = """
    import json,sys,time
    print(json.dumps({"ready":True}),flush=True)
    for l in sys.stdin:
        r=json.loads(l); t=r["text"]
        if t=="hang": time.sleep(60)
        if t=="die": sys.exit(1)
        if t=="nonsense": print("hello",flush=True); continue
        if t=="wrong": r["id"]+=5
        if t=="bad": print(json.dumps({"id":r["id"],"ok":False,"error":"render_failed"}),flush=True); continue
        b=b"\\x01\\x00"*30000
        sys.stdout.buffer.write(json.dumps({"id":r["id"],"ok":True,"rate":24000,"bytes":len(b)}).encode()+b"\\n"+b); sys.stdout.buffer.flush()
    """
    private func helper(_ script: String = good, starts: Int = 3) throws -> KokoroHelper {
        KokoroHelper(tool: URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["-I", "-c", script], temp: try temporaryFolder(), limit: 5, startLimit: 30, maxStarts: starts)
    }
    private func ready(_ h: KokoroHelper) async throws -> Bool { h.start(); for _ in 0..<1500 where !h.isReady { try await Task.sleep(for: .milliseconds(20)) }; return h.isReady }
    private func render(_ h: KokoroHelper, _ t: String) async -> Int? {
        await withCheckedContinuation { c in h.render(t, voice: .heart, speed: 1) { b in c.resume(returning: b.map { Int($0.frameLength) }) } }
    }

    @Test func soundComesThroughWholeAndInOrder() async throws {
        let h = try helper(); #expect(await render(h, "early") == nil, "not started"); #expect(try await ready(h))
        for _ in 0..<5 { #expect(await render(h, "hello") == 30000) }
        #expect(await render(h, "bad") == nil); #expect(await render(h, "hello") == 30000, "one refusal is no reason to give up"); h.shutDown()
    }

    @Test(arguments: ["hang", "die", "nonsense", "wrong"]) func whateverGoesWrongIsToldAndItStartsAgain(_ how: String) async throws {
        let h = try helper(); #expect(try await ready(h))
        let t = Date(); #expect(await render(h, how) == nil); #expect(Date().timeIntervalSince(t) < 20); #expect(!h.isReady)
        #expect(await render(h, "hello") == nil); #expect(try await ready(h)); #expect(await render(h, "hello") == 30000); h.shutDown()
    }

    @Test func oneThatDiedIsLoadedAgainBeforeAnythingIsAsked() async throws {
        let h = try helper(); #expect(try await ready(h)); let first = h.processID
        #expect(await render(h, "die") == nil)
        await until { h.isReady }
        #expect(h.processID != first); #expect(await render(h, "hello") == 30000)
        h.shutDown(); try await Task.sleep(for: .seconds(1)); #expect(h.processID == nil, "shut down stays down")
    }

    @Test func oneThatKeepsFailingIsLeftAlone() async throws {
        let mark = try temporaryFolder().appendingPathComponent("n"), h = try helper("open('\(mark.path)','a').write('x')", starts: 2)
        for _ in 0..<5 { h.start(); try await Task.sleep(for: .milliseconds(400)) }
        await until { h.start(); return (try? String(contentsOf: mark, encoding: .utf8)) == "xx" }   // a slow Mac takes longer to start python
        try await Task.sleep(for: .milliseconds(400))
        #expect(try String(contentsOf: mark, encoding: .utf8) == "xx"); #expect(!h.isReady)
    }

    @Test func aFolderOthersCanWriteToIsNotUsed() throws {
        let d = try temporaryFolder(), fm = FileManager.default, script = d.appendingPathComponent("kokoro_helper.py")
        try fm.createDirectory(at: d.appendingPathComponent("venv/bin"), withIntermediateDirectories: true); try fm.createDirectory(at: d.appendingPathComponent("models"), withIntermediateDirectories: true)
        for f in ["venv/bin/python", "models/kokoro-v1.0.int8.onnx", "models/voices-v1.0.bin", "kokoro_helper.py"] { #expect(fm.createFile(atPath: d.appendingPathComponent(f).path, contents: Data("x".utf8), attributes: [.posixPermissions: 0o755])) }
        #expect(KokoroHelper.Place.find(folder: d, script: script) != nil); #expect(KokoroHelper.Place.find(folder: d, script: nil) == nil)
        let python = d.appendingPathComponent("venv/bin/python").path; chmod(python, 0o777); #expect(KokoroHelper.Place.find(folder: d, script: script) == nil); chmod(python, 0o755)
        chmod(d.appendingPathComponent("models").path, 0o777); #expect(KokoroHelper.Place.find(folder: d, script: script) == nil)
    }
}

/// The real voice, where its files are. Writes files, plays nothing, and the on-device recogniser reads them back.
@Suite(.serialized) struct NeuralVoiceLiveTests {
    static let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Tools/kokoro_voice/kokoro_helper.py").standardizedFileURL
    static let place = KokoroHelper.Place.find(script: script)

    @Test(.enabled(if: place != nil)) func firstSoundAndStopWithTheRealModel() async throws {
        let h = KokoroHelper(place: try #require(Self.place)), system = FakeEngine(), out = SilentOutput(instant: true)
        defer { h.shutDown() }
        let started = Date(), v = NeuralVoice(speaker: .heart, renderer: h, output: out, fallback: system, patience: 10)
        for _ in 0..<600 where !h.isReady { try await Task.sleep(for: .milliseconds(50)) }
        #expect(h.isReady); let start = Date().timeIntervalSince(started)
        let folder = try ProcessInfo.processInfo.environment["JARVIS_VOICE_OUT"].map { URL(fileURLWithPath: $0) } ?? temporaryFolder()
        let lines = ["Your call with Asha starts in ten minutes.", "Two things are late. The invoice matters more; it slipped twice.", "Done. Deck review, Friday at three.",
                     "Good morning. Four things today, and one is late. Shall I read them?", "Nothing is in today's log yet. What did today go into?"]
        var first: [Double] = []
        for round in 0..<4 { for (i, l) in lines.enumerated() {
            let ended = Box(false); out.keep.value = []
            v.speak(l, began: {}, ended: { ended.value = true })
            for _ in 0..<800 where !ended.value { try await Task.sleep(for: .milliseconds(10)) }
            #expect(ended.value); first.append(try #require(v.firstSound))
            if round == 0 {
                let b = try #require(KokoroHelper.audio(out.keep.value.reduce(Data(), +), rate: 24_000))
                let f = try AVAudioFile(forWriting: folder.appendingPathComponent("line\(i).wav"), settings: b.format.settings, commonFormat: .pcmFormatInt16, interleaved: false)
                try f.write(from: b)
            }
        } }
        // Interrupted in the middle of a long answer: silent at once, and the next line is not held up.
        let held = SilentOutput(), w = NeuralVoice(speaker: .bella, renderer: h, output: held, fallback: system, patience: 10), began = Box(false), over = Box<Date?>(nil)
        w.speak("Two things are late today. The invoice matters more than the deck. The deck can wait until Friday. Nothing else is open.", began: { began.value = true }, ended: { over.value = Date() })
        for _ in 0..<800 where !began.value { try await Task.sleep(for: .milliseconds(10)) }
        let stop = Date(); w.stop(); for _ in 0..<200 where over.value == nil { try await Task.sleep(for: .milliseconds(2)) }
        let took = try #require(over.value).timeIntervalSince(stop), pieces = held.frames.value.count
        #expect(took < 0.1); #expect(held.silences.value == 1); try await Task.sleep(for: .seconds(1.5)); #expect(held.frames.value.count == pieces)
        print("KOKORO stop after \(String(format: "%.3f", took)) s")
        first.sort()
        print("KOKORO start_to_ready=\(String(format: "%.2f", start)) first_audio n=\(first.count) median=\(String(format: "%.2f", first[first.count / 2])) p95=\(String(format: "%.2f", first[Int(Double(first.count) * 0.95) - 1])) max=\(String(format: "%.2f", first.last!)) files=\(folder.path)")
        #expect(system.spoken.value.isEmpty)
    }

    /// The rules it really runs under, tried from the inside.
    @Test(.enabled(if: place != nil)) func theSandboxGivesNoNetworkNoOwnFilesAndNoOtherProgram() async throws {
        let place = try #require(Self.place), base = try #require(KokoroHelper.real(temporaryFolder().path)), temp = base + "/own", fm = FileManager.default
        try fm.createDirectory(atPath: temp, withIntermediateDirectories: true); try "secret".write(toFile: base + "/other", atomically: true, encoding: .utf8)
        let home = NSHomeDirectory(), p = Process(), pipe = Pipe()
        let probe = """
        import os, socket, subprocess, sys
        def t(name, f):
            try: f(); print(name, 'open')
            except PermissionError: print(name, 'refused')
            except Exception as e: print(name, type(e).__name__)
        t('network', lambda: socket.create_connection(('127.0.0.1', 9), 1))
        t('home', lambda: os.listdir(sys.argv[1]))
        t('data', lambda: os.listdir(sys.argv[1] + '/Library/Application Support'))
        t('projects', lambda: os.listdir(sys.argv[2]))
        t('temp of others', lambda: open(sys.argv[3] + '/other').read())
        t('tmp', lambda: os.listdir('/tmp'))
        t('var tmp', lambda: os.listdir('/private/var/tmp'))
        t('disks', lambda: os.listdir('/Volumes'))
        t('write', lambda: open(sys.argv[3] + '/new', 'w'))
        t('program', lambda: subprocess.run(['/usr/bin/true']))
        t('own', lambda: open(sys.argv[3] + '/own/new', 'w'))
        """
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec"); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        p.arguments = KokoroHelper.sandbox(place, temp: URL(fileURLWithPath: temp)) + ["-I", "-B", "-c", probe, home, place.folder.deletingLastPathComponent().path, base]
        try p.run(); let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        #expect(String(decoding: d, as: UTF8.self) == ["network", "home", "data", "projects", "temp of others", "tmp", "var tmp", "disks", "write", "program"].map { $0 + " refused\n" }.joined() + "own open\n")
    }

    @Test(.enabled(if: place != nil), .enabled { await RecognizerTests.ready() }) func numbersAndNamesAreUnderstood() async throws {
        guard #available(macOS 26, *) else { return }
        // What is said is tested here, not how fast: on a busy Mac a sentence takes longer than the limit of the app, and then there is no sound.
        let h = KokoroHelper(place: try #require(Self.place), limit: 60); defer { h.shutDown() }
        h.start(); for _ in 0..<600 where !h.isReady { try await Task.sleep(for: .milliseconds(50)) }
        let d = try temporaryFolder(), clock = CaptureClock(), input = FileInput(clock: clock), heard = Box<[String]>([])
        let r = StreamRecognizer(source: input, clock: clock) { e in if case .heard(let x) = e, x.isFinal { heard.update { $0 += x.tokens.map(\.text) } } }
        r.open(); try await Task.sleep(for: .seconds(1.5)); defer { r.close() }
        var right = 0; let lines: [(String, [String])] = [("Your call with Asha starts in ten minutes.", ["call", "minutes"]), ("The invoice for 1,250 rupees is due on Friday at 6:30 PM.", ["1250", "friday", "630"]),
            ("Two things are late. The invoice matters more.", ["late", "invoice"]), ("Good morning. Four things today, and one is late.", ["morning", "late"])]
        for (i, (line, want)) in lines.enumerated() {
            for s in [NeuralSpeaker.heart, .bella] {
                heard.value = []
                let b: AVAudioPCMBuffer = try #require(await withCheckedContinuation { c in h.render(line, voice: s, speed: 1) { nonisolated(unsafe) let b = $0; c.resume(returning: b) } })
                let file = d.appendingPathComponent("\(i)\(s.rawValue).wav")
                do { let f = try AVAudioFile(forWriting: file, settings: b.format.settings, commonFormat: .pcmFormatInt16, interleaved: false); try f.write(from: b) }
                _ = try input.feed(file)
                func said() -> String { heard.value.joined(separator: " ").lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " } }
                for _ in 0..<100 where !want.allSatisfy({ said().replacingOccurrences(of: " ", with: "").contains($0) }) { try await Task.sleep(for: .milliseconds(100)) }
                let ok = want.allSatisfy { said().replacingOccurrences(of: " ", with: "").contains($0) }
                right += ok ? 1 : 0; if !ok { print("KOKORO misheard \(s.rawValue): \(line) -> \(said())") }
            }
        }
        print("KOKORO read back right: \(right) of \(lines.count * 2)")
        #expect(right >= 7)
    }
}
