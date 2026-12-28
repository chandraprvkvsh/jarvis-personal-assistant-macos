import Foundation
import KitVoice
import Speech
import Testing
@testable import JarvisVoice

/// The real on-device recogniser on generated speech. No microphone. Skipped where the speech model is not installed.
@Suite(.serialized) struct RecognizerTests {
    static func ready() async -> Bool {
        guard #available(macOS 26, *) else { return false }
        return await StreamRecognizer.modelInstalled(Locale(identifier: "en-US"))
    }

    @Test(.enabled { await RecognizerTests.ready() }) func wordTimesAreOnTheCaptureClockAcrossARestart() async throws {
        guard #available(macOS 26, *) else { return }
        let d = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: d) }
        let clip = d.appendingPathComponent("c.aiff")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-v", "Samantha", "-o", clip.path, "Jarvis, buy some milk."]
        try p.run(); p.waitUntilExit()

        let clock = CaptureClock(), input = FileInput(clock: clock)
        let finals = Box<[HeardResult]>([]), problems = Box(0)
        let r = StreamRecognizer(source: input, clock: clock) { e in
            switch e {
            case .heard(let h): if h.isFinal { finals.update { $0.append(h) } }
            case .failed, .stalled: problems.update { $0 += 1 }
            case .cut, .soundLost: problems.update { $0 += 1 }
            default: break
            }
        }
        r.open()
        for round in 0..<2 {
            finals.value = []
            if round == 1 { r.restart() }
            try await Task.sleep(for: .seconds(1.5))
            let (start, end) = try input.feed(clip)
            for _ in 0..<300 where finals.value.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
            let words = finals.value.flatMap(\.tokens)
            let first = try #require(words.first)
            #expect(first.text.hasPrefix("Jarvis"))
            #expect(abs(first.start - start) < 0.4)
            #expect(try #require(finals.value.first).receivedAt > end)
        }
        r.check()
        #expect(problems.value == 0)
        r.close()
    }

    /// With the second ear, without it by choice, and going on without it after its analyzer failed.
    @Test(.enabled { await RecognizerTests.ready() }) func theSecondEarHearsTheNameAndCanBeMissing() async throws {
        guard #available(macOS 26, *) else { return }
        let d = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: d) }
        let clip = d.appendingPathComponent("c.aiff")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-v", "Samantha", "-o", clip.path, "Jarvis, buy some milk."]
        try p.run(); p.waitUntilExit()
        let hasModel = await DictationTranscriber.installedLocales.contains { $0.identifier(.bcp47) == "en-US" }

        for wanted in [true, false] {
            let clock = CaptureClock(), input = FileInput(clock: clock)
            let hits = Box<[WakeEarHit]>([]), ears = Box<[Bool]>([]), finals = Box(0), spoken = Box(0.0), problems = Box(0)
            let r = StreamRecognizer(source: input, clock: clock, secondEar: wanted) { e in
                switch e {
                case .heard(let h): if h.isFinal { finals.update { $0 += 1 } }
                case .earHeard(let h): hits.update { $0.append(h) }
                case .secondEar(let on): ears.update { $0.append(on) }
                case .voice(let t): spoken.value = t
                case .failed, .stalled, .cut, .soundLost: problems.update { $0 += 1 }
                default: break
                }
            }
            r.open()
            try await Task.sleep(for: .seconds(1.5))
            let (start, end) = try input.feed(clip)
            for _ in 0..<300 where finals.value == 0 { try await Task.sleep(for: .milliseconds(100)) }
            #expect(ears.value == [wanted && hasModel])
            #expect(abs(spoken.value - end) < 0.3)
            if wanted && hasModel {
                let first = try #require(hits.value.first), last = try #require(hits.value.last)
                #expect(first.at < end, "heard while the sentence was still going on")
                #expect(abs(first.onsetAt - start) < 0.3)
                #expect(last.standing && last.command?.last?.lowercased().hasPrefix("milk") == true)

                #expect(r.goOnWithoutEar(1))
                #expect(!r.goOnWithoutEar(1), "an old analyzer decides nothing")
                finals.value = 0
                try await Task.sleep(for: .seconds(1.5))
                _ = try input.feed(clip)
                for _ in 0..<300 where finals.value == 0 { try await Task.sleep(for: .milliseconds(100)) }
                #expect(ears.value == [true, false]); #expect(finals.value > 0)
                #expect(!r.goOnWithoutEar(2), "nothing left to go without")
            } else {
                #expect(hits.value.isEmpty)
            }
            #expect(problems.value == 0)
            r.close()
        }
    }
}
