import Foundation
import KitCore
import KitIPC
import VitalisCore
import VitalisSafety

// Terminal driver for Vitalis. It runs the same engine as the menu bar app, so what is tested here is what the app does.
// Usage: vitalisctl [--data DIR] [--no-model] <command> ...

var args = Array(CommandLine.arguments.dropFirst())
func take(_ flag: String) -> String? { if let i = args.firstIndex(of: flag), i + 1 < args.count { let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v }; return nil }
func has(_ flag: String) -> Bool { if let i = args.firstIndex(of: flag) { args.remove(at: i); return true }; return false }

let dataDir = take("--data") ?? AppPaths.supportDir(.vitalis)
let noModel = has("--no-model")
let tzName = take("--tz")
let tz = tzName.flatMap(TimeZone.init(identifier:)) ?? .current
guard let cmd = args.first else {
    print("usage: vitalisctl [--data DIR] [--no-model] [--tz ZONE] capture|pending|accept|reject|today|ask|advisor|trends|export|summary|med|appt|consent|region|serve|status ..."); exit(2)
}
args.removeFirst()

let (model, modelNote) = noModel ? (nil, "model off") : VitalisEngine.makeModel()
let engine: VitalisEngine
do { engine = try VitalisEngine(dataDir: dataDir, timeZone: tz, model: model, advisorModel: noModel ? nil : VitalisEngine.makeAdvisorModel()) }
catch { print("cannot open the data folder: \(error)"); exit(1) }

func printProposal(_ i: Int, _ p: Proposal) {
    print("\(i + 1). [\(p.origin.rawValue)] \(p.summary)\(p.flags.isEmpty ? "" : "  (" + p.flags.joined(separator: "; ") + ")")")
}

switch cmd {
case "capture":
    let text = args.joined(separator: " ")
    let r = await engine.submit(text)
    for m in r.messages { print("SAFETY: \(m)") }
    if r.held { print("HELD: nothing was saved."); exit(0) }
    for (i, p) in r.proposals.enumerated() { printProposal(i, p) }
    for n in r.notes { print("NOTE: \(n)") }
    print("engine=\(r.engine.rawValue) proposals=\(r.proposals.count)")
case "pending":
    let ps = try engine.store.proposals()
    for (i, p) in ps.enumerated() { printProposal(i, p) }
    print("pending=\(ps.count)")
case "accept":
    if args.first == "all" { let r = try engine.acceptAllSafe(); print("accepted=\(r.accepted) left=\(r.left)") }
    else if let n = args.first.flatMap(Int.init) {
        let ps = try engine.store.proposals(); guard (1...max(ps.count, 1)).contains(n), n <= ps.count else { print("no such proposal"); exit(1) }
        try engine.accept(ps[n - 1].id); print("accepted 1")
    } else { print("accept <number|all>"); exit(2) }
case "reject":
    guard let n = args.first.flatMap(Int.init) else { print("reject <number>"); exit(2) }
    let ps = try engine.store.proposals(); guard n >= 1, n <= ps.count else { print("no such proposal"); exit(1) }
    try engine.reject(ps[n - 1].id); print("rejected 1")
case "today":
    let d = try engine.insights.today(now: Date())
    print("logged today: \(d.entries.count)  pending: \(d.pending)")
    for e in d.entries { print("- \(e.kind.rawValue): \(e.fields.isEmpty ? e.text : e.fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))\(e.value.map { " value=\(Format.number($0))" } ?? "")") }
    for a in d.upcomingAppointments { print("appointment: \(a.title)") }
case "ask":
    let a = await engine.ask(args.joined(separator: " "))
    print(a.text)
    for c in a.citations { print("  - \(c.line)") }
    for n in a.notes { print("note: \(n)") }
    if a.usedModel { print("(phrased by the model, checked against the cited entries)") }
case "advisor":
    if args.first == "on" { try engine.store.setPref(Advisor.enabledKey, "1"); print("model phrasing on (still needs consent for the host)") }
    else if args.first == "off" { try engine.store.setPref(Advisor.enabledKey, nil); print("model phrasing off") }
    else { print("advisor model phrasing: \(engine.store.pref(Advisor.enabledKey) == "1" ? "on" : "off")") }
case "trends":
    let t = try engine.insights.trends(now: Date())
    print("sleep average: \(t.sleepAverage.map(Format.number) ?? "none")  bp range: \(t.bpRange.map { "\($0.min) to \($0.max)" } ?? "none")  doses logged \(t.dosesLogged) of \(t.dosesScheduled)")
case "export":
    switch args.first ?? "json" {
    case "json": FileHandle.standardOutput.write(try Exporter.json(store: engine.store))
    case "md": print(try Exporter.markdown(store: engine.store, from: Date().addingTimeInterval(-30 * 86400), to: Date().addingTimeInterval(86400), timeZone: tz))
    case "csv": print(try Exporter.csv(store: engine.store, timeZone: tz), terminator: "")
    default: print("export json|md|csv"); exit(2)
    }
case "summary":
    print(try engine.summary().json())
case "med":
    guard args.first == "add", args.count >= 2 else { print("med add NAME [--dose D] [--times 08:00,20:00] [--share]"); exit(2) }
    args.removeFirst()
    let dose = take("--dose") ?? ""; let times = (take("--times") ?? "").split(separator: ",").map(String.init); let share = has("--share")
    try engine.store.addMedication(Medication(name: args.joined(separator: " "), dose: dose, times: times, shareWithJarvis: share)); engine.changed(); print("added")
case "appt":
    guard args.first == "add", args.count >= 2 else { print("appt add TITLE --at \"friday at 4\" [--share]"); exit(2) }
    args.removeFirst()
    let at = take("--at") ?? ""; let share = has("--share")
    guard let r = LogTime(timeZone: tz).resolve(at, now: Date(), direction: .future) else { print("could not read the date"); exit(1) }
    try engine.store.addAppointment(Appointment(title: args.joined(separator: " "), at: r.date, shareWithJarvis: share)); engine.changed(); print("added")
case "consent":
    if args.first == "off" { try engine.store.setPref(ConsentPolicy.consentKey, nil); print("consent removed") }
    else if let h = args.first { try engine.store.setPref(ConsentPolicy.consentKey, h); print("consent saved for \(h)") }
    else { print("consent: \(engine.store.pref(ConsentPolicy.consentKey) ?? "none")") }
case "region":
    if let r = args.first?.uppercased() {
        guard r == "AUTO" || SafetyCopy.regions.contains(r) else { print("region auto|\(SafetyCopy.regions.joined(separator: "|"))"); exit(2) }
        try engine.store.setPref(Pref.region, r == "AUTO" ? nil : r)
    }
    print("helpline region: \(engine.helplineRegion)\(engine.store.pref(Pref.region) == nil ? " (from this Mac)" : "")")
    for l in SafetyCopy.crisisNumbers(region: engine.helplineRegion) { print("  \(l)") }
case "status":
    print("data: \(dataDir)\nmodel: \(model != nil ? "configured (\(model!.host))" : "none (\(modelNote ?? ""))")\nconsent: \(engine.store.pref(ConsentPolicy.consentKey) ?? "none")\nJarvis access: \(engine.suiteEnabled ? "on" : "off")")
case "kill":
    try engine.store.setPref(Pref.suiteEnabled, args.first == "off" ? "0" : "1"); print("Jarvis access \(args.first == "off" ? "off" : "on")")
case "serve":
    let sock = take("--socket") ?? AppPaths.socketPath(.vitalis)
    try engine.startService(socketPath: sock)
    print("serving on \(sock)"); fflush(stdout)
    while true { try await Task.sleep(nanoseconds: 3_600_000_000_000) }
default:
    print("unknown command \(cmd)"); exit(2)
}
