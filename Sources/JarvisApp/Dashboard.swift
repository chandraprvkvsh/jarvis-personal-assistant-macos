import SwiftUI
import AppKit
import ServiceManagement
import JarvisCore
import JarvisSuite

/// What the "my day" window shows. Refreshed only while the window is open, so it costs nothing the rest of the time.
final class DashboardModel: ObservableObject {
    @Published var day = DaySummary(now: Date())
    @Published var input = ""
    @Published var lastHeard = ""
    @Published var reply = ""
    @Published var suite: [SuiteCard] = []
    var submit: ((String) -> Void)?
}

struct DashboardView: View {
    @ObservedObject var m: DashboardModel
    let timeZone: TimeZone

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if m.day.openCount == 0 && m.day.doneToday.isEmpty {
                        Text("Nothing open and nothing done yet today. Suspicious.").foregroundColor(.secondary).padding(.top, 8)
                    }
                    section("Overdue", m.day.overdue, tint: Theme.alert, done: false)
                    section("Today", m.day.today, tint: Theme.accent, done: false)
                    section("Later", m.day.later, tint: .secondary, done: false)
                    section("No time set", m.day.noTime, tint: .secondary, done: false)
                    section("Done today", m.day.doneToday, tint: Theme.mint, done: true)
                    ForEach(m.suite) { card in suiteCard(card) }
                }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer
        }
        .frame(minWidth: 460, minHeight: 520)
        .tint(Theme.accent)
    }

    var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                MarkView(size: 40).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(greeting).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text(dateLine).font(.callout).foregroundColor(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(m.day.doneToday.count) done").font(.headline).foregroundColor(Theme.mint)
                    Text("\(m.day.openCount) open").font(.callout).foregroundColor(m.day.overdue.isEmpty ? .secondary : Theme.alert)
                }
            }
            ProgressView(value: m.day.progress).tint(Theme.mint).accessibilityLabel("Done today")
        }.padding(18)
    }

    var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !m.reply.isEmpty { Text(m.reply).font(.callout).fixedSize(horizontal: false, vertical: true) }
            TextField("Type a request, press Return. Or hold Control+Option+J and speak.", text: $m.input, onCommit: {
                let t = m.input.trimmingCharacters(in: .whitespaces); m.input = ""; if !t.isEmpty { m.submit?(t) }
            }).textFieldStyle(.roundedBorder)
        }.padding(14)
    }

    func suiteCard(_ c: SuiteCard) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) { Image(systemName: c.isHealth ? "lock.shield" : "briefcase").foregroundColor(Theme.accent).accessibilityHidden(true); Text(c.title).font(.headline) }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            if !c.headline.isEmpty { Text(c.headline).font(.callout) }
            ForEach(c.lines, id: \.self) { Text($0).font(.callout).foregroundColor(.secondary) }
            if let n = c.note { Text(n).font(.caption2).foregroundColor(.secondary) }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading).windowCard()
    }

    @ViewBuilder func section(_ title: String, _ items: [DayItem], tint: Color, done: Bool) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(title).font(.headline).foregroundColor(tint == .secondary ? .primary : tint)
                    Text("\(items.count)").font(.callout).monospacedDigit().foregroundColor(.secondary)
                }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    ForEach(items) { it in
                        if it.id != items.first?.id { Divider().padding(.leading, 36) }
                        row(it, tint: tint, done: done).padding(.horizontal, 12).padding(.vertical, 9)
                    }
                }.windowCard()
            }
        }
    }

    func row(_ it: DayItem, tint: Color, done: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : (it.level >= 2 ? "exclamationmark.circle.fill" : "circle"))
                .foregroundColor(done ? Theme.mint : levelColor(it.level)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(it.title).strikethrough(done).foregroundColor(done ? .secondary : .primary).lineLimit(2)
                if it.slips > 0 && !done { Text("slipped \(it.slips) time\(it.slips == 1 ? "" : "s")").font(.caption).foregroundColor(.secondary) }
            }
            if it.recurring { Image(systemName: "repeat").font(.caption).foregroundColor(.secondary).accessibilityLabel("Repeats") }
            Spacer()
            Text(when(it, done: done)).font(.callout).monospacedDigit().foregroundColor(tint == Theme.alert ? Theme.alert : .secondary)
        }.accessibilityElement(children: .combine)
    }

    func levelColor(_ l: Int) -> Color { l >= 3 ? Theme.alert : l >= 1 ? Theme.warn : Theme.accent }

    func when(_ it: DayItem, done: Bool) -> String {
        let f = DateFormatter(); f.timeZone = timeZone
        if done, let c = it.completedAt { f.dateFormat = "h:mm a"; return f.string(from: c) }
        guard let d = it.due else { return "" }
        let cal = { var c = Calendar(identifier: .gregorian); c.timeZone = timeZone; return c }()
        f.dateFormat = cal.isDate(d, inSameDayAs: m.day.now) ? "h:mm a" : "EEE h:mm a"
        return f.string(from: d)
    }

    var greeting: String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let h = cal.component(.hour, from: m.day.now)
        return h < 5 ? "Still up, sir?" : h < 12 ? "Good morning, sir." : h < 18 ? "Good afternoon, sir." : "Good evening, sir."
    }
    var dateLine: String { let f = DateFormatter(); f.timeZone = timeZone; f.dateFormat = "EEEE d MMMM"; return f.string(from: m.day.now) }
}

/// A normal window (not the floating panel) so it can be moved, resized and kept beside other work.
final class DashboardWindow: NSWindow, NSWindowDelegate {
    var onClose: (() -> Void)?
    init(model: DashboardModel, timeZone: TimeZone) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 520, height: 680), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                   backing: .buffered, defer: false)
        title = "Jarvis: my day"
        isReleasedWhenClosed = false
        contentView = NSHostingView(rootView: DashboardView(m: model, timeZone: timeZone))
        setFrameAutosaveName("JarvisDayWindow")
        if !setFrameUsingName("JarvisDayWindow") { center() }
        delegate = self
    }
    func windowWillClose(_ notification: Notification) { onClose?() }
}

/// "Open at login" without a helper app: the system's own login item API, controlled from the menu.
enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }
    /// Registered, but macOS waits for the user to allow it.
    static var needsConsent: Bool { SMAppService.mainApp.status == .requiresApproval }
    static func set(_ on: Bool) throws { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
}
