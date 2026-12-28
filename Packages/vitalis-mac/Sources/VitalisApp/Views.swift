import SwiftUI
import AppKit
import VitalisCore
import VitalisSafety

/// Local view state. The Command Line Tools have no SwiftUI macro plugin, so `@State` is not available; this is the same idea as a plain object.
final class Local<T>: ObservableObject { @Published var v: T; init(_ v: T) { self.v = v } }

enum Tab: String, CaseIterable, Identifiable {
    case log = "Log", today = "Today", timeline = "Timeline", ask = "Ask", medicines = "Medicines", appointments = "Appointments", trends = "Trends", settings = "Settings"
    var id: String { rawValue }
    var symbol: String {
        switch self { case .log: return "square.and.pencil"; case .today: return "sun.max"; case .timeline: return "list.bullet"; case .medicines: return "pills"
            case .appointments: return "calendar"; case .ask: return "questionmark.bubble"; case .trends: return "chart.xyaxis.line"; case .settings: return "gearshape" }
    }
}

struct MainView: View {
    @ObservedObject var model: VitalisModel
    var body: some View {
        NavigationSplitView {
            List(Tab.allCases, selection: $model.tab) { t in Label(t.rawValue, systemImage: t.symbol).tag(t) }
                .navigationSplitViewColumnWidth(min: 150, ideal: 170)
        } detail: {
            VStack(spacing: 0) {
                if let b = model.banner { HStack { Text(b).font(.callout); Spacer(); Button("Dismiss") { model.banner = nil }.buttonStyle(.link) }.padding(8).background(Color.accentColor.opacity(0.12)) }
                Group {
                    switch model.tab {
                    case .log: LogView(model: model)
                    case .today: TodayView(model: model)
                    case .timeline: TimelineView(model: model)
                    case .ask: AskView(model: model)
                    case .medicines: MedicinesView(model: model)
                    case .appointments: AppointmentsView(model: model)
                    case .trends: TrendsView(model: model)
                    case .settings: SettingsView(model: model)
                    }
                }
                Divider()
                Text("Vitalis is a personal log, not medical advice. If this may be an emergency, call your local emergency number.")
                    .font(.caption2).foregroundStyle(.secondary).padding(6)
            }
        }
        .frame(minWidth: 700, minHeight: 540)
    }
}

struct AskView: View {
    @ObservedObject var model: VitalisModel
    @StateObject private var q = Local("")
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ask about your own log").font(.title2.bold())
            Text("Examples: when did I last have a headache? how many headaches in the last 30 days? average sleep this week? It only looks at what you logged, and it never gives advice.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                TextField("Your question", text: $q.v, onCommit: { model.ask(q.v) }).textFieldStyle(.roundedBorder)
                Button(model.busy ? "Looking..." : "Ask") { model.ask(q.v) }.disabled(model.busy || q.v.trimmed.isEmpty)
            }
            if let a = model.answer {
                Text(a.text).font(.body).textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.1)).cornerRadius(8)
                if a.usedModel { Text("Phrased by your model from the entries below. Checked: it may only cite them and add no numbers.").font(.caption).foregroundStyle(.secondary) }
                ForEach(a.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
                if !a.citations.isEmpty {
                    Text("Entries used").font(.headline).padding(.top, 4)
                    ForEach(a.citations, id: \.id) { c in Text(c.line).font(.callout).foregroundStyle(.secondary) }
                }
            }
            Spacer()
        }.padding(20)
    }
}

struct LogView: View {
    @ObservedObject var model: VitalisModel
    @StateObject private var text = Local("")
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tell Vitalis what happened").font(.title2.bold())
            Text("Type it the way you would say it. Nothing is saved until you confirm each item below.").font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $text.v).font(.body).frame(height: 90).overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.4)))
                .accessibilityLabel("Health note")
            HStack {
                Button(model.busy ? "Reading..." : "Read it") { model.submit(text.v); text.v = "" }.keyboardShortcut(.return, modifiers: .command).disabled(model.busy || text.v.trimmed.isEmpty)
                if model.proposals.count > 1 { Button("Save the sure ones") { model.acceptAllSafe() } }
                Spacer()
            }
            ForEach(model.safetyMessages, id: \.self) { m in
                Text(m).padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Color.red.opacity(0.10)).cornerRadius(8)
            }
            ForEach(model.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
            if model.proposals.isEmpty { Spacer() } else {
                Text("Waiting for your OK").font(.headline)
                List(model.proposals) { p in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.summary).font(.body)
                            if let at = p.at { Text(at.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary) }
                            if !p.flags.isEmpty { Text(p.flags.joined(separator: " · ")).font(.caption).foregroundStyle(.orange) }
                        }
                        Spacer()
                        Button("Save") { model.accept(p) }.disabled(p.target == .appointment && p.at == nil)
                        Button("Discard") { model.reject(p) }
                    }
                }
            }
        }.padding(16)
    }
}

struct TodayView: View {
    @ObservedObject var model: VitalisModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Today").font(.title2.bold())
            if let t = model.today {
                Text("\(t.entries.count) logged, \(t.pending) waiting for your OK").foregroundStyle(.secondary)
                if !t.upcomingAppointments.isEmpty {
                    Text("Coming up").font(.headline)
                    ForEach(t.upcomingAppointments) { a in Text("\(a.title), \(a.at.formatted(date: .abbreviated, time: .shortened))") }
                }
                Text("Logged today").font(.headline)
                if t.entries.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) }
                List(t.entries) { e in EntryRow(entry: e) }
            }
        }.padding(16)
    }
}

struct EntryRow: View {
    let entry: Entry
    var body: some View {
        HStack {
            Text(entry.kind.label).font(.caption.bold()).frame(width: 90, alignment: .leading)
            Text(describe(entry))
            Spacer()
            Text(entry.at.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
        }
    }
    func describe(_ e: Entry) -> String {
        Proposal(batch: "", createdAt: e.at, sourceText: e.text, target: .entry, entryKind: e.kind, fields: e.fields, value: e.value, unit: e.unit, origin: .user).summary
            .replacingOccurrences(of: "\(e.kind.label): ", with: "")
    }
}

struct TimelineView: View {
    @ObservedObject var model: VitalisModel
    @StateObject private var kind = Local<EntryKind?>(nil)
    var rows: [Entry] { model.entries.filter { kind.v == nil || $0.kind == kind.v } }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text("Timeline").font(.title2.bold()); Spacer()
                Picker("Show", selection: $kind.v) { Text("Everything").tag(EntryKind?.none); ForEach(EntryKind.allCases, id: \.self) { Text($0.label).tag(EntryKind?.some($0)) } }.frame(width: 200) }
            List(rows) { e in
                HStack { EntryRow(entry: e); Text(e.at.formatted(date: .abbreviated, time: .omitted)).font(.caption2).foregroundStyle(.secondary)
                    Button(role: .destructive) { model.delete(e) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Delete this record") }
            }
        }.padding(16)
    }
}

struct MedicinesView: View {
    @ObservedObject var model: VitalisModel
    @StateObject private var name = Local(""); @StateObject private var dose = Local(""); @StateObject private var times = Local("")
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Medicines").font(.title2.bold())
            Text("Written exactly as you stated them. Vitalis never suggests a dose.").font(.callout).foregroundStyle(.secondary)
            HStack { TextField("Name", text: $name.v); TextField("Dose as written", text: $dose.v); TextField("Times, e.g. 08:00, 20:00", text: $times.v)
                Button("Add") { model.save(Medication(name: name.v.trimmed, dose: dose.v.trimmed, times: times.v.split(separator: ",").map { String($0).trimmed }.filter { !$0.isEmpty })); name.v = ""; dose.v = ""; times.v = "" }.disabled(name.v.trimmed.isEmpty) }
            List(model.meds) { m in
                HStack {
                    VStack(alignment: .leading) { Text("\(m.name) \(m.dose)".trimmed).bold(); Text(m.times.isEmpty ? "No reminder times" : m.times.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Toggle("Reminders on", isOn: Binding(get: { m.active }, set: { var x = m; x.active = $0; model.update(x) })).toggleStyle(.switch).labelsHidden().help("Reminders on")
                    Toggle("Show in Jarvis", isOn: Binding(get: { m.shareWithJarvis }, set: { var x = m; x.shareWithJarvis = $0; model.update(x) })).toggleStyle(.checkbox)
                    Button("Taken") { model.taken(m) }
                    Button(role: .destructive) { model.remove(m) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                }
            }
        }.padding(16)
    }
}

struct AppointmentsView: View {
    @ObservedObject var model: VitalisModel
    @StateObject private var title = Local(""); @StateObject private var at = Local(Date().addingTimeInterval(86400))
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Appointments").font(.title2.bold())
            HStack { TextField("What", text: $title.v); DatePicker("", selection: $at.v).labelsHidden()
                Button("Add") { model.save(Appointment(title: title.v.trimmed, at: at.v)); title.v = "" }.disabled(title.v.trimmed.isEmpty) }
            List(model.appts) { a in
                HStack {
                    VStack(alignment: .leading) { Text(a.title).bold().strikethrough(a.done); Text(a.at.formatted(date: .complete, time: .shortened)).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Toggle("Show in Jarvis", isOn: Binding(get: { a.shareWithJarvis }, set: { var x = a; x.shareWithJarvis = $0; model.update(x) })).toggleStyle(.checkbox)
                    Button(a.done ? "Reopen" : "Done") { var x = a; x.done.toggle(); model.update(x) }
                    Button(role: .destructive) { model.remove(a) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                }
            }
        }.padding(16)
    }
}

struct Spark: View {
    let points: [TrendPoint]
    var body: some View {
        GeometryReader { g in
            let vals = points.map(\.value); let lo = (vals.min() ?? 0), hi = max((vals.max() ?? 1), lo + 1)
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(Array(points.enumerated()), id: \.offset) { _, p in
                    VStack(spacing: 2) {
                        Text(Format.number(p.value)).font(.system(size: 9)).foregroundStyle(.secondary)
                        RoundedRectangle(cornerRadius: 2).fill(Color.accentColor.opacity(0.7)).frame(height: max(4, (g.size.height - 16) * CGFloat((p.value - lo) / (hi - lo)) * 0.9 + 4))
                    }
                }
            }
        }.frame(height: 70)
    }
}

struct TrendsView: View {
    @ObservedObject var model: VitalisModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Last seven days").font(.title2.bold())
                Text("Numbers only. Vitalis does not say what they mean.").font(.callout).foregroundStyle(.secondary)
                if let t = model.trends {
                    GroupBox("Sleep (hours)") { VStack(alignment: .leading) { if t.sleepHours.isEmpty { Text("No sleep logged.") } else { Spark(points: t.sleepHours); Text("Average \(t.sleepAverage.map(Format.number) ?? "-") hours") } } }
                    GroupBox("Blood pressure") { VStack(alignment: .leading) { if t.systolic.isEmpty { Text("No readings.") } else { Spark(points: t.systolic); if let r = t.bpRange { Text("Lowest \(r.min), highest \(r.max)") } } } }
                    GroupBox("Weight") { VStack(alignment: .leading) { if t.weight.isEmpty { Text("No weights.") } else { Spark(points: t.weight) } } }
                    GroupBox("Medicine doses") { Text(t.dosesScheduled == 0 ? "No reminder times set." : "\(t.dosesLogged) logged of \(t.dosesScheduled) scheduled") }
                }
            }.padding(16)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: VitalisModel
    @StateObject private var confirmErase = Local(false)
    var body: some View {
        Form {
            Section("Model") {
                if let host = model.modelHost {
                    Text("A model is configured at \(host). Health notes are sent there only after you approve it here.").font(.callout)
                    if model.consentHost?.lowercased() == host.lowercased() {
                        Label("Approved for this address", systemImage: "checkmark.shield")
                        Button("Withdraw approval") { model.set(ConsentPolicy.consentKey, nil) }
                    } else { Button("Allow health notes to go to \(host)") { model.set(ConsentPolicy.consentKey, host) } }
                    Toggle("Let the model phrase answers in Ask (off by default)", isOn: Binding(get: { model.advisorModelOn }, set: { model.set(Advisor.enabledKey, $0 ? "1" : nil) }))
                    Toggle("Never use the model", isOn: Binding(get: { model.modelDisabled }, set: { model.set(ConsentPolicy.disabledKey, $0 ? "1" : nil) }))
                } else { Text("No model configured (\(model.modelNote ?? "none")). Vitalis works fully without one.").font(.callout) }
            }
            Section("Notifications") {
                Toggle("Name the medicine or visit in notifications", isOn: Binding(get: { model.notifyDetails }, set: { model.set(Pref.notifyDetails, $0 ? "1" : "0") }))
                Text("Off by default so a locked screen shows nothing about your health.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Helplines") {
                Picker("Region", selection: Binding(get: { model.helplineRegion }, set: { model.set(Pref.region, $0.isEmpty ? nil : $0) })) {
                    Text("Same as this Mac").tag("")
                    ForEach(SafetyCopy.regions, id: \.self) { Text($0 == SafetyCopy.neutralRegion ? "Somewhere else (no numbers)" : $0).tag($0) }
                }
                Text("Which emergency number and crisis helpline the safety messages name.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Jarvis") {
                Toggle("Let Jarvis connect", isOn: Binding(get: { model.jarvisAccess }, set: { model.set(Pref.suiteEnabled, $0 ? "1" : "0") }))
                Text("Jarvis can see counts and only the items you mark \"Show in Jarvis\". It never sees your records.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Your data") {
                Button("Export everything (JSON)") { save("vitalis-export.json") { try Exporter.json(store: model.engine.store) } }
                Button("Export a readable record (Markdown)") { save("vitalis-record.md") { Data(try Exporter.markdown(store: model.engine.store, from: Date().addingTimeInterval(-90 * 86400), to: Date().addingTimeInterval(86400), timeZone: model.engine.timeZone).utf8) } }
                Button("Export a spreadsheet (CSV)") { save("vitalis-timeline.csv") { Data(try Exporter.csv(store: model.engine.store, timeZone: model.engine.timeZone).utf8) } }
                Button("Erase everything...", role: .destructive) { confirmErase.v = true }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Erase every record, medicine and appointment? This cannot be undone.", isPresented: $confirmErase.v) { Button("Erase everything", role: .destructive) { model.eraseEverything() } }
    }
    func save(_ name: String, _ make: () throws -> Data) {
        let p = NSSavePanel(); p.nameFieldStringValue = name
        if p.runModal() == .OK, let url = p.url {
            do { try make().write(to: url, options: [.atomic]); chmod(url.path, 0o600); model.banner = "Saved \(url.lastPathComponent)." } catch { model.banner = "Could not save: \(error.localizedDescription)" }
        }
    }
}
