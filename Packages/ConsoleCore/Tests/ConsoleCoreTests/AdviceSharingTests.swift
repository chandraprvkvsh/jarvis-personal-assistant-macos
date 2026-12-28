import Foundation
import Testing
@testable import ConsoleCore

@Suite struct AdviceSharingTests {
    final class Store: AdviceConsentStoring {
        var grant: AdviceGrant?, failure: Error?
        func load() -> AdviceGrant? { grant }
        func save(_ g: AdviceGrant) throws { grant = g }
        func revoke() throws { if let failure { throw failure }; grant = nil }
    }
    func shared() -> Store {
        var f = AdviceSetupForm(); f.health = true; f.typedHost = "10.0.0.5"
        let s = Store(); s.grant = AdviceGrant(form: f, expectedHost: "10.0.0.5", origin: .setupSheet, now: Date(timeIntervalSince1970: 0)); return s
    }

    @Test func turningSharingOffSaysSo() {
        let s = shared(), r = AdviceSharingOff(s, currentHost: "10.0.0.5")
        #expect(r.isOff); #expect(s.grant == nil); #expect(r.form == AdviceSetupForm()); #expect(r.message == "Health and relationship are not shared.")
    }
    @Test func aFailureNeverSaysNotSharedAndShowsTheStoredChoice() {
        let s = shared(); s.failure = CocoaError(.fileWriteNoPermission)
        let r = AdviceSharingOff(s, currentHost: "10.0.0.5")
        #expect(!r.isOff); #expect(r.form.health); #expect(!r.form.relationship); #expect(r.form.typedHost.isEmpty)
        #expect(!r.message.contains("not shared")); #expect(r.message.contains("may still be shared"))
    }
    @Test func onlyAMissingFileCountsAsRemoved() throws {
        let fm = FileManager.default, dir = fm.temporaryDirectory.appendingPathComponent("advice-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path); try? fm.removeItem(at: dir) }
        let file = dir.appendingPathComponent("advice-consent.json")
        try AdviceSharingOff.removeChoice(at: file)
        try Data("{}".utf8).write(to: file)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        #expect(throws: (any Error).self) { try AdviceSharingOff.removeChoice(at: file) }
        #expect(fm.fileExists(atPath: file.path))
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        try AdviceSharingOff.removeChoice(at: file)
        #expect(!fm.fileExists(atPath: file.path))
    }
}
