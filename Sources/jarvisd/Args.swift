import Foundation

struct DaemonArgs {
    var port: UInt16 = 8765
    var dataDir: String
    var testMode = false, offline = false, speak = false, help = false
    var tz = TimeZone.current
    var clockStart: Date?

    struct Refused: Error { var why: String }

    /// Anything not understood stops the start: a dropped or mistyped flag would use the real data or the model.
    static func parse(_ argv: [String], defaultDataDir: String) throws -> DaemonArgs {
        var a = DaemonArgs(dataDir: defaultDataDir)
        var i = 0
        var clock: String?
        func value(_ what: String) throws -> String {
            i += 1
            guard i < argv.count, !argv[i].isEmpty, !argv[i].hasPrefix("--") else { throw Refused(why: what) }
            return argv[i]
        }
        while i < argv.count {
            switch argv[i] {
            case "--port":
                guard let p = UInt16(try value("--port needs a number")), p > 0 else { throw Refused(why: "--port needs a number") }
                a.port = p
            case "--data-dir": a.dataDir = try value("--data-dir needs a folder")
            case "--test-mode": a.testMode = true
            case "--offline": a.offline = true
            case "--speak": a.speak = true
            case "--tz":
                guard let z = TimeZone(identifier: try value("--tz needs a zone")) else { throw Refused(why: "--tz is not a known time zone") }
                a.tz = z
            case "--clock": clock = try value("--clock needs \"yyyy-MM-dd HH:mm\"")
            case "--help", "-h": a.help = true
            default: throw Refused(why: "unknown option \(argv[i]); see --help")
            }
            i += 1
        }
        if let clock {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = a.tz; f.dateFormat = "yyyy-MM-dd HH:mm"
            guard let d = f.date(from: clock) else { throw Refused(why: "--clock needs \"yyyy-MM-dd HH:mm\"") }
            a.clockStart = d
        }
        // A fake clock drives trash purge and backup rotation, so it never touches the real data.
        func place(_ p: String) -> String { URL(fileURLWithPath: p).standardizedFileURL.resolvingSymlinksInPath().path.lowercased() }
        if a.testMode && !a.help && place(a.dataDir) == place(defaultDataDir) { throw Refused(why: "--test-mode needs its own --data-dir") }
        return a
    }

    static func refusal(_ argv: [String], defaultDataDir: String) -> String? {
        do { _ = try parse(argv, defaultDataDir: defaultDataDir); return nil } catch { return (error as? Refused)?.why ?? "\(error)" }
    }
}
