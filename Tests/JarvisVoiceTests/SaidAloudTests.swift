import Foundation
import Testing
import JarvisCore
@testable import JarvisVoice

@Suite struct SaidAloudTests {
    let tz = TimeZone(identifier: "Asia/Kolkata")!
    @Test func amountsAreSaidAsMoney() {
        #expect(SpeechOut.money("Logged 1200 INR on books.") == "Logged 1200 rupees on books.")
        #expect(SpeechOut.money("42.50 USD and 1 INR") == "42.50 dollars and 1 rupee")
        #expect(SpeechOut.money("What is INR?") == "What is INR?")
    }
    @Test func yesterdayAndAnotherYearAreSaid() {
        let now = Date(timeIntervalSince1970: 1_798_191_000)
        #expect(Voice.describe(now - 86_400, now: now, timeZone: tz) == "yesterday at 3 PM")
        #expect(Voice.describe(now + 376 * 86_400, now: now, timeZone: tz) == "5 Jan 2028 at 3 PM")
    }
    @Test func nagsClaimNothingThatDidNotHappen() {
        for i in 0..<12 {
            #expect(!Voice.nagTemplate(level: 0, mercy: false, collapsedCount: 3, index: i).contains("away"))
            #expect(!Voice.nagTemplate(level: 1, mercy: false, collapsedCount: 1, index: i).contains("Ten minutes"))
        }
    }
}
