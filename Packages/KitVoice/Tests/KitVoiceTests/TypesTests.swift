import Testing
@testable import KitVoice

@Test func volatileHelperSplitsWordsOverTheWholeRange() {
    let r = HeardResult.volatile("Hey  Jarvis, stop", start: 1, end: 3, receivedAt: 3.1)
    #expect(r.tokens.map(\.text) == ["Hey", "Jarvis,", "stop"])
    #expect(r.tokens.allSatisfy { $0.start == 1 && $0.end == 3 && $0.confidence == nil })
    #expect(!r.isFinal)
}
