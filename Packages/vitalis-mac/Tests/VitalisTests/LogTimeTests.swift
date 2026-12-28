import Testing
import Foundation
@testable import VitalisCore

@Suite struct LogTimeTests {
    let tz = TimeZone(identifier: "Asia/Kolkata")!
    var lt: LogTime { LogTime(timeZone: tz) }
    var now: Date { var c = Calendar(identifier: .gregorian); c.timeZone = tz; return c.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 15, minute: 0))! }
    func parts(_ d: Date) -> (Int, Int, Int, Int, Int) {
        var c = Calendar(identifier: .gregorian); c.timeZone = tz
        let x = c.dateComponents([.month, .day, .hour, .minute, .weekday], from: d); return (x.month!, x.day!, x.hour!, x.minute!, x.weekday!)
    }
    @Test func thisMorningIsEarlierToday() throws {
        let r = try #require(lt.resolve("had two idlis this morning", now: now, direction: .past))
        #expect(parts(r.date) == (12, 21, 8, 0, 2)); #expect(!r.explicitTime)
    }
    @Test func yesterdayAtSevenPMIsExplicit() throws {
        let r = try #require(lt.resolve("ran 5 km yesterday at 7pm", now: now, direction: .past))
        #expect(parts(r.date) == (12, 20, 19, 0, 1)); #expect(r.explicitTime)
    }
    @Test func lastNightIsYesterdayLate() throws {
        let r = try #require(lt.resolve("slept badly last night", now: now, direction: .past))
        #expect(parts(r.date) == (12, 20, 22, 0, 1))
    }
    @Test func bareAtSevenWhenItIsThreePMMeansThisMorning() throws {
        let r = try #require(lt.resolve("woke up at 7", now: now, direction: .past))
        #expect(parts(r.date) == (12, 21, 7, 0, 2))
    }
    @Test func appointmentAtFourOnFridayIsAfternoon() throws {
        let r = try #require(lt.resolve("dentist on friday at 4", now: now, direction: .future))
        #expect(parts(r.date) == (12, 25, 16, 0, 6))
    }
    @Test func tomorrowAtNineThirtyAm() throws {
        let r = try #require(lt.resolve("doctor tomorrow at 9:30am", now: now, direction: .future))
        #expect(parts(r.date) == (12, 22, 9, 30, 3))
    }
    @Test func hoursAgoAndDaysAgo() throws {
        let a = try #require(lt.resolve("headache started 2 hours ago", now: now, direction: .past))
        #expect(a.date == now.addingTimeInterval(-7200)); #expect(a.explicitTime)
        let b = try #require(lt.resolve("fever 3 days ago", now: now, direction: .past))
        #expect(b.date == now.addingTimeInterval(-3 * 86400)); #expect(!b.explicitTime)
    }
    @Test func lastMondayIsAWeekBackAndMondayMeansBackForLogs() throws {
        let r = try #require(lt.resolve("gym on monday", now: now, direction: .past))   // today is Monday: a log means the previous one
        #expect(parts(r.date).1 == 14)
        let nxt = try #require(lt.resolve("meeting next monday at 10am", now: now, direction: .future))
        #expect(parts(nxt.date) == (12, 28, 10, 0, 2))
    }
    @Test func twentyFourHourClockAndNoTime() throws {
        let r = try #require(lt.resolve("bp at 19:45 yesterday", now: now, direction: .past))
        #expect(parts(r.date) == (12, 20, 19, 45, 1))
        #expect(lt.resolve("my knee hurts", now: now, direction: .past) == nil)
    }
    @Test func midnightEdgeAndDST() throws {
        // New York spring-forward day: 02:30 does not exist; the resolver must still return a date on that day
        let ny = LogTime(timeZone: TimeZone(identifier: "America/New_York")!)
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/New_York")!
        let n = c.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12))!
        let r = try #require(ny.resolve("took a pill at 2:30am today", now: n, direction: .past))
        #expect(c.component(.day, from: r.date) == 8)
    }
}
