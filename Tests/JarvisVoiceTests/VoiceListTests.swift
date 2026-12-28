import Foundation
import Testing
@testable import JarvisVoice

@Suite struct VoiceListTests {
    final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [Bool] = []
        var onMain: [Bool] { lock.withLock { seen } }
        func read() -> [VoiceCandidate] { lock.withLock { seen.append(Thread.isMainThread) }; return [] }
    }
    @Test func theyAreListedOnceAndAgainOnlyOffTheMainThread() async {
        let r = Reads(), list = VoiceList { r.read() }
        _ = list.all; _ = list.all
        #expect(r.onMain.count == 1)
        await withCheckedContinuation { c in DispatchQueue.main.async { list.refresh { c.resume() } } }
        #expect(r.onMain.count == 2 && r.onMain.last == false)
        _ = list.all
        #expect(r.onMain.count == 2)
    }
}
