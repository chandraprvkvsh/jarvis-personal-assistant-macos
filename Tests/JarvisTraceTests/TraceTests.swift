import Testing
import Foundation
@testable import JarvisTrace

private final class Hand: @unchecked Sendable { var t = 10.0 }

@Suite struct TraceTests {
    @Test func onlyTheFirstTimeOfAStageCounts() {
        let h = Hand(), t = TurnTrace(.spoken, clock: { h.t })
        h.t = 10.5; t.mark(.answerReady); h.t = 12; t.mark(.answerReady)
        #expect(t.entry.at == [.submit: 0, .answerReady: 0.5]); #expect(t.has(.answerReady) && !t.has(.done))
        t.markStreamed(); #expect(t.entry.line == "spoken streamed submit=0.000 answerReady=0.500")
    }
    @Test func theLogIsARing() {
        let log = TraceLog(); for _ in 0..<(TraceLog.size + 5) { _ = log.begin(.typed) }
        #expect(log.entries.count == TraceLog.size)
    }
    @Test func turnsDoNotMarkEachOther() async {
        let log = TraceLog(), a = log.begin(.spoken), b = log.begin(.typed)
        await TurnTrace.$current.withValue(a) { await Task { TurnTrace.mark(.modelAsked) }.value }
        #expect(a.has(.modelAsked) && !b.has(.modelAsked)); TurnTrace.mark(.done); #expect(!b.has(.done))
    }
    @Test func percentiles() {
        #expect(TraceLog.percentile(0.5, of: []) == nil); #expect(TraceLog.percentile(0.5, of: [3, 1, 2]) == 2); #expect(TraceLog.percentile(0.95, of: (1...100).map(Double.init)) == 95)
    }
    @Test func theReportHoldsNamesAndNumbersOnly() {
        let h = Hand(), log = TraceLog(), t = log.begin(.spoken, clock: { h.t }); h.t = 11; t.mark(.firstSound)
        #expect(log.report == ["spoken": "1", "count": "1", "turns": "spoken submit=0.000 firstSound=1.000", "firstSound": "n=1 p50=1.000 p95=1.000",
                               "spoken.firstSound": "n=1 p50=1.000 p95=1.000", "unanswered": "0", "unfinished": "1"])
    }

    private func turn(_ log: TraceLog, _ kind: TraceEntry.Kind, _ marks: [(TurnStage, Double)]) {
        let h = Hand(), t = log.begin(kind, clock: { h.t })
        for (s, at) in marks { h.t = 10 + at; t.mark(s) }
    }
    @Test func typedAndSpokenAreApartAndTheSlowestStageIsNamed() {
        let log = TraceLog()
        for n in 1...3 { turn(log, .typed, [(.modelAsked, 0.1), (.firstText, 0.1 + Double(n)), (.answerReady, 0.2 + Double(n)), (.done, 0.3 + Double(n))]) }
        // The line is spoken after the turn: the order of the times counts, not of the names.
        turn(log, .spoken, [(.answerReady, 0.5), (.done, 0.6), (.firstSound, 2.6)])
        let r = log.report
        #expect(r["typed.firstText"] == "n=3 p50=2.100 p95=3.100"); #expect(r["spoken.firstText"] == nil); #expect(r["spoken.answerReady"] == "n=1 p50=0.500 p95=0.500")
        #expect(r["typed.slowest"] == "firstText p50=2.000"); #expect(r["spoken.slowest"] == "firstSound p50=2.000"); #expect(r["unanswered"] == "0" && r["unfinished"] == "0")
    }
    @Test func anUnfinishedOrUnansweredTurnIsCountedAndDoesNotDistort() {
        let log = TraceLog(); turn(log, .typed, [(.answerReady, 0.5), (.done, 0.6)])
        let before = log.report
        turn(log, .typed, [(.modelAsked, 90)])          // still open
        #expect(log.report["typed.slowest"] == before["typed.slowest"]); #expect(log.report["typed.done"] == before["typed.done"]); #expect(log.report["unfinished"] == "1")
        turn(log, .spoken, [(.modelAsked, 1), (.done, 30)])     // over, and no answer came
        #expect(log.report["unanswered"] == "1")
    }
}
