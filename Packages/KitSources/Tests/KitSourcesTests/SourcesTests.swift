import Foundation
import Testing
@testable import KitSources

@Suite struct SourcesUnitTests {
    @Test func sha256Vectors() {
        #expect(SHA256.hex("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(SHA256.hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func frontMatterTags() {
        #expect(NotesVault.frontMatter("---\ntags: [Health, x]\n---\nbody").tags == ["health", "x"])
        #expect(NotesVault.category(forTags: ["startup", "private"]) == "private")
        #expect(NotesVault.category(forTags: []) == "unclassified")
    }

    @Test func utcEventItem() throws {
        let ics = "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:u1\r\nSUMMARY:Sync\r\nDTSTART:20261222T090000Z\r\nDTEND:20261222T100000Z\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
        let r = try CalendarSources.events(files: [ICSFile(name: "a.ics", data: Data(ics.utf8))], now: 1_797_926_400, ownerTZ: TimeZone(identifier: "UTC")!)
        #expect(r.events.count == 1)
        #expect(r.items[0].text == "Calendar: Sync, Tue 22 Dec 09:00, 1 h")
        #expect(r.items[0].id.hasPrefix("cal:"))
    }

    @Test func notUTF8IsRefusedPerFile() throws {
        let r = try CalendarSources.events(files: [ICSFile(name: "b.ics", data: Data([0xff, 0xfe, 0x41]))], now: 0, ownerTZ: TimeZone(identifier: "UTC")!)
        #expect(r.errors == ["b.ics: is not UTF-8 text"])
    }

    private static func hostile(_ n: Int) -> String {
        var lines = ["BEGIN:VCALENDAR"]
        lines.append(contentsOf: ["BEGIN:VEVENT", "UID:early", "SUMMARY:Early", "DTSTART:20261223T090000Z", "END:VEVENT"])
        for i in 0..<n { lines.append(contentsOf: ["BEGIN:VEVENT", "UID:h\(i)", "SUMMARY:never", "DTSTART:20200101T090000Z", "DURATION:PT1H", "RRULE:FREQ=MONTHLY;BYMONTH=2;BYMONTHDAY=30", "END:VEVENT"]) }
        lines.append("END:VCALENDAR")
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    @Test func timeBudgetGivesAPartialResultAndStopsTheOtherFiles() throws {
        var t = 0.0
        let clock: () -> Double = { t += 0.01; return t }  // every look at the clock costs 10 ms: the 1.5 s budget is gone after ~150 looks
        let files = [ICSFile(name: "a.ics", data: Data(Self.hostile(40).utf8)), ICSFile(name: "b.ics", data: Data(Self.hostile(1).utf8))]
        let r = try CalendarSources.events(files: files, now: 1_797_926_400, ownerTZ: TimeZone(identifier: "UTC")!, clock: clock)
        #expect(r.errors == ["a.ics: took longer than 1.5 s to expand: partial results"])  // b.ics is not read after a "took" stop
        #expect(r.events.map(\.title) == ["Early"])
    }

    @Test func stepCapIsPerFileAndKeepsWhatWasExpanded() throws {
        let files = [ICSFile(name: "a.ics", data: Data(Self.hostile(41).utf8)), ICSFile(name: "b.ics", data: Data(Self.hostile(1).utf8))]
        let r = try CalendarSources.events(files: files, now: 1_797_926_400, ownerTZ: TimeZone(identifier: "UTC")!, timeBudget: 3600)
        #expect(r.errors == ["a.ics: more than 200000 recurrence steps: partial results"] && r.files == 2)
        #expect(r.events.map(\.title) == ["Early", "Early"])
    }

    @Test func rruleListsAreCappedAndDuplicatesCollapse() throws {
        #expect(try ICS.parseRRule("FREQ=WEEKLY;BYDAY=MO, MO ,WE")["BYDAY"] == "MO,WE")
        #expect(throws: ICSError.self) { try ICS.parseRRule("FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR,SA,SU,1MO") }
        #expect(throws: ICSError.self) { try ICS.parseRRule("FREQ=MONTHLY;BYSETPOS=1234") }
        #expect(try ICS.parseRRule("FREQ=MONTHLY;BYSETPOS=\u{661}\u{662}")["BYSETPOS"] == "\u{661}\u{662}")
    }

    @Test func pythonRegexQuirksHoldForRRuleAndTitles() {
        // Python's \d is any Unicode decimal digit and `$` also matches before a final newline; ICU's default `\d`/`$` differ.
        #expect(ICS.bydayRe.match("\u{662}MO") != nil)
        #expect(ICS.bydayRe.match("MO\n") != nil)
        #expect(ICS.bysetposRe.fullmatch("1\n") == nil)
    }
}
