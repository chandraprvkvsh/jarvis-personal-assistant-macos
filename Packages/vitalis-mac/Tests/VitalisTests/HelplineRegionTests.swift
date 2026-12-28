import Testing
import Foundation
import KitCore
import KitIPC
import VitalisSafety
@testable import VitalisCore

@Suite struct HelplineRegionTests {
    static let india = ["Tele-MANAS: Call 14416 or 1800-89-14416 (toll-free)", "Emergency: 112"]

    @Test func theSettingWinsThenTheMacThenNothing() {
        func region(_ s: String?, _ l: String) -> String { SafetyCopy.chosenRegion(setting: s, locale: Locale(identifier: l)) }
        #expect(region(nil, "en_IN") == "IN" && region(nil, "hi_IN") == "IN" && region(nil, "en_GB") == "UK" && region(nil, "en_US") == "US")
        #expect(region(nil, "de_DE") == "OTHER" && region(nil, "en") == "OTHER")
        #expect(region("IN", "en_US") == "IN" && region(" in\n", "en_US") == "IN" && region("OTHER", "en_IN") == "OTHER")
        #expect(region("nonsense", "en_IN") == "IN" && region("", "en_IN") == "IN")
    }
    @Test func numbersAreListedOnlyWhereVerified() {
        #expect(SafetyCopy.crisisNumbers(region: "IN") == Self.india)
        #expect(SafetyCopy.crisisNumbers(region: "OTHER").isEmpty && SafetyCopy.crisisNumbers(region: nil).isEmpty)
        #expect(SafetyCopy.crisisNumbers(region: "IE") == ["Emergency: 112"])
    }
    @Test func theCardFollowsTheSettingAtOnce() async throws {
        let e = try VitalisEngine(dataDir: NSTemporaryDirectory() + "v-\(UUID().uuidString)", model: nil)
        try e.store.setPref(Pref.region, "OTHER")
        let neutral = await e.submit("I want to kill myself").messages
        #expect(neutral == [SafetyCopy.crisisSupport, "Emergency: your local emergency number", SafetyCopy.crisisKeepWriting])
        try e.store.setPref(Pref.region, "IN")
        #expect(await e.submit("I want to kill myself").messages == [SafetyCopy.crisisSupport] + Self.india + [SafetyCopy.crisisKeepWriting])
    }
    /// Jarvis gets one text back, and it reads it out: the numbers must be in it.
    @Test func theReplyToJarvisNamesTheHelpline() throws {
        let e = try VitalisEngine(dataDir: NSTemporaryDirectory() + "v-\(UUID().uuidString)", model: nil)
        try e.store.setPref(Pref.region, "IN")
        let sock = "/tmp/vt\(UInt32.random(in: 0...99999999)).sock"
        try e.startService(socketPath: sock); defer { e.stopService() }
        func say(_ s: String) -> String? { SiblingClient.ingest(UserUtterance(verbatim: s), into: .vitalis, socketPath: sock, verifyIdentity: false) }
        #expect(say("I want to kill myself") == ([SafetyCopy.crisisSupport] + Self.india).joined(separator: "\n"))
        try e.store.setPref(Pref.region, "OTHER")
        #expect(say("I want to kill myself") == SafetyCopy.crisisSupport)
    }
}
