import SwiftUI
import AppKit
import JarvisCore
import ConsoleCore
import JarvisTurn
import JarvisVoice
import KitVoice

/// State shown in the floating panel.
final class HUDModel: ObservableObject {
    @Published var heard = "" { didSet { if heard != oldValue { replyBefore = reply } } }
    /// The answer that was on the panel when `heard` came.
    private var replyBefore = ""
    /// The answer on the panel is still the one to an earlier request.
    var replyIsOld: Bool { (thinking || listening) && !heard.isEmpty && reply == replyBefore }
    @Published var reply = "At your service. Hold Control+Option+J and speak, or type below."
    /// Why nothing happened, or why something is different now. Shown under the reply until the next request.
    @Published var note = ""
    @Published var tasks: [[String: String]] = []
    @Published var listening = false
    @Published var thinking = false
    /// A line sounds. Only for the picture.
    @Published var speaking = false
    /// The panel can be seen. Nothing moves in it otherwise.
    @Published var onScreen = false
    /// The talk key records by itself, outside the hands-free session.
    @Published var recording = false
    @Published var input = ""
    /// The hands-free state in words; nil while hands-free is off.
    @Published var status: String?
    /// The safety card. It stays until the user closes it.
    @Published var card: CrisisCard?
    /// The card's question is still open: show Yes and No.
    @Published var cardAsks = false
    @Published var approvals: [PendingApproval] = []
    /// The panel has stood still long enough for a click on Approve or Reject to be meant (`SettleGate`).
    @Published var settled = false
    /// Shown on top in a test run that has a visible panel.
    @Published var testLabel = ""
    /// What the model may see.
    @Published var badge = ""
    /// The last turns, newest first, and whether the list is open.
    @Published var recent: [TurnLog.Turn] = []
    @Published var showRecent = false
    var now: () -> Date = { Date() }
    var timeZone = TimeZone.current
    var submit: ((String) -> Void)?
    var close: (() -> Void)?
    var openDay: (() -> Void)?
    var openSetup: (() -> Void)?
    var answerCard: ((Bool) -> Void)?
    var closeCard: (() -> Void)?
    var decide: ((String, Bool) -> Void)?
}

struct HUDView: View {
    @ObservedObject var m: HUDModel
    private var state: PanelState { .of(recording: m.recording, listening: m.listening, thinking: m.thinking, speaking: m.speaking) }
    private var words: String { state == .speaking ? SessionState.speaking.words : PanelText.title(recording: m.recording, listening: m.listening, thinking: m.thinking, status: m.status) }
    private var long: Bool { AnswerBlock.isLong(m.reply) }
    /// The rings make room when there is something to read or to decide. It depends on the content only, never on the state: a panel that
    /// changes its height by itself would move the buttons under the pointer.
    private var compact: Bool { long || m.card != nil || !m.approvals.isEmpty || m.showRecent }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if !m.testLabel.isEmpty { Text(m.testLabel).font(.callout.bold()).foregroundStyle(Look.warn) }
            if let c = m.card { CardView(card: c, asks: m.cardAsks, answer: { m.answerCard?($0) }, close: { m.closeCard?() }) }
            if !m.heard.isEmpty { heard }
            if !m.reply.isEmpty { answer }
            if !m.note.isEmpty {
                Label(m.note, systemImage: "info.circle").font(.callout).foregroundStyle(Look.dim).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(m.approvals) { a in ApprovalCard(preview: a.action.preview, settled: m.settled) { m.decide?(a.id, $0) } }
            tasks
            if !m.recent.isEmpty { recent }
            input
            if !m.badge.isEmpty {
                Button { m.openSetup?() } label: { Label(m.badge, systemImage: "eye").multilineTextAlignment(.leading).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(Look.dim).font(.caption).help("Change what the model may see")
            }
        }
        .padding(Look.margin).frame(width: Look.width)
        .foregroundStyle(Look.text).tint(Look.accent)
        .background(Look.background)
        .overlay(RoundedRectangle(cornerRadius: Look.corner, style: .continuous).strokeBorder(Look.edge, lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }

    // MARK: parts

    @ViewBuilder private var header: some View {
        if compact {
            HStack(spacing: 12) {
                ReactorRings(state: state, onScreen: m.onScreen, size: Look.smallRings).overlay(DragHandle())
                stateLine.overlay(DragHandle())
                DragHandle().frame(minWidth: 8, maxWidth: .infinity).frame(height: 26)
                dayButton; closeButton
            }
        } else {
            ZStack(alignment: .top) {
                VStack(spacing: 8) {
                    ReactorRings(state: state, onScreen: m.onScreen)
                    stateLine
                }.frame(maxWidth: .infinity).overlay(DragHandle())
                HStack { dayButton; Spacer(); closeButton }
            }
        }
    }
    /// One line of a fixed height, whatever the state.
    private var stateLine: some View {
        let spread = words.count <= 26
        return HStack(spacing: 6) {
            if let s = state.symbol { Image(systemName: s).font(.system(size: 10, weight: .bold)).accessibilityHidden(true) }
            Text(words).textCase(spread ? .uppercase : nil).tracking(spread ? 2.6 : 0).lineLimit(1).minimumScaleFactor(0.75)
        }
        .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Look.accent).frame(height: 16)
        .accessibilityElement(children: .ignore).accessibilityLabel(words).accessibilityAddTraits([.isHeader, .updatesFrequently])
    }
    private var dayButton: some View {
        Button { m.openDay?() } label: { Label("My day", systemImage: "calendar").font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).frame(height: 26)
            .background(Capsule().fill(Look.ring.opacity(0.10))).contentShape(Capsule()) }
            .buttonStyle(.plain).foregroundStyle(Look.accent).help("Open the full list: overdue, today, done today")
    }
    @ViewBuilder private var closeButton: some View {
        // A safety card has its own Close and does not go away with the panel.
        if m.card == nil {
            Button { m.close?() } label: { Image(systemName: "xmark") }.buttonStyle(PanelIconStyle()).keyboardShortcut(.cancelAction).help("Close (Esc)").accessibilityLabel("Close")
        }
    }

    private var heard: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 4, topTrailingRadius: 14, style: .continuous)
        return HStack {
            Spacer(minLength: 44)
            Text(m.heard).font(.system(size: 14)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.vertical, 8).background(shape.fill(Look.bubble)).overlay(shape.strokeBorder(Look.bubbleEdge, lineWidth: 1))
        }.accessibilityElement(children: .ignore).accessibilityLabel("You said: \(m.heard)")
    }

    private var answer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if long {
                ScrollView { AnswerView(text: m.reply).padding(.trailing, 10).padding(.bottom, 20) }
                    .frame(height: m.approvals.isEmpty ? 320 : 220)
                    .mask(VStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .black.opacity(0.1)], startPoint: .top, endPoint: .bottom).frame(height: 20) })
                HStack { Spacer(); CopyButton(text: m.reply) }
            } else {
                HStack(alignment: .top, spacing: 6) {
                    AnswerView(text: m.reply)
                    if !m.heard.isEmpty { CopyButton(text: m.reply) }
                }
            }
        }
        // Until the new answer is there, the last one steps back: it does not belong to what was just said.
        .opacity(m.replyIsOld ? 0.5 : 1)
        .accessibilityElement(children: .contain).accessibilityLabel("Jarvis")
    }

    private var tasks: some View {
        let top = PanelText.top(m.tasks)
        return VStack(alignment: .leading, spacing: 7) {
            if m.tasks.isEmpty { Text("Nothing open. Suspicious.").font(.callout).foregroundStyle(Look.dim) }
            ForEach(Array(top.rows.enumerated()), id: \.offset) { _, t in
                let due = PanelText.due(PanelText.expected(t), now: m.now(), timeZone: m.timeZone), late = due == "overdue", level = Int(t["level"] ?? "0") ?? 0
                HStack(spacing: 8) {
                    Image(systemName: level >= 2 ? "exclamationmark.circle.fill" : "circle").font(.system(size: 11)).foregroundStyle(levelColor(level)).accessibilityHidden(true)
                    Text(t["title"] ?? "").font(.system(size: 13)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(due).font(.system(size: 12, weight: late ? .semibold : .regular)).monospacedDigit().foregroundStyle(late ? Look.alert : Look.dim).lineLimit(1).layoutPriority(1)
                }.accessibilityElement(children: .combine)
            }
            if top.more > 0 { Text("+\(top.more) more in My day").font(.caption).foregroundStyle(Look.dim) }
        }.panelCard()
    }
    private func levelColor(_ l: Int) -> Color { l >= 3 ? Look.alert : l >= 1 ? Look.warn : Look.accent }

    private var recent: some View {
        DisclosureGroup(isExpanded: $m.showRecent) {
            ScrollView { VStack(alignment: .leading, spacing: 10) { ForEach(Array(m.recent.enumerated()), id: \.offset) { _, t in TurnRow(turn: t) } }.padding(.top, 6) }.frame(maxHeight: 200)
        } label: { Text("Last turns: what I heard, what I did").foregroundStyle(Look.dim) }.font(.caption)
    }

    private var input: some View {
        let shape = RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous)
        return HStack(spacing: 8) {
            TextField("", text: $m.input, onCommit: {
                let t = m.input.trimmingCharacters(in: .whitespaces); m.input = ""; if !t.isEmpty { m.submit?(t) }
            })
            .textFieldStyle(.plain).font(.system(size: 14)).accessibilityLabel("Type a request, press Return")
            // The system's own placeholder is too faint on this background.
            .overlay(alignment: .leading) { if m.input.isEmpty { Text("Type a request, press Return").font(.system(size: 14)).foregroundStyle(Look.dim).allowsHitTesting(false).accessibilityHidden(true) } }
            Image(systemName: "return").font(.system(size: 11, weight: .semibold)).foregroundStyle(Look.dim).accessibilityHidden(true)
        }
        .padding(.horizontal, 12).frame(height: 38)
        .background(shape.fill(Look.card.opacity(0.7))).overlay(shape.strokeBorder(Look.cardEdge, lineWidth: 1))
    }
}

/// Something waits for the user. Neither button answers to a key, and both wait until the panel has stood still (`SettleGate`).
struct ApprovalCard: View {
    let preview: String
    let settled: Bool
    let decide: (Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "hand.raised.fill").foregroundStyle(Look.warn).accessibilityHidden(true)
                Text("Waiting for you: \(preview)").font(.system(size: 14, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Reject") { decide(false) }.buttonStyle(PanelButtonStyle(color: Look.text)).disabled(!settled)
                Button("Approve") { decide(true) }.buttonStyle(PanelButtonStyle(prominent: true, color: Look.warn)).disabled(!settled)
            }
        }.panelCard(fill: Look.warnCard, edge: Look.warn)
    }
}

/// One past turn. A private one shows that it happened, not what was said.
struct TurnRow: View {
    let turn: TurnLog.Turn
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let heard = turn.heard {
                Text((turn.spoken ? "Heard: " : "Typed: ") + "\"\(heard)\"" + ((turn.confidence ?? 1) < 0.6 ? " (not sure)" : "")).foregroundStyle(Look.dim)
                Text((turn.reply ?? "").isEmpty ? "No answer." : turn.reply!).lineLimit(3)
                if !turn.did.isEmpty { Text(turn.did.joined(separator: ", ")).foregroundStyle(Look.accent) }
            } else { Text("A private turn. Its words were not kept.").foregroundStyle(Look.dim) }
        }.font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Fixed safety text. Words and buttons, never colour alone.
struct CardView: View {
    let card: CrisisCard
    let asks: Bool
    let answer: (Bool) -> Void
    let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(card.title).font(.system(size: 18, weight: .bold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            Text(card.body).font(.system(size: 15)).lineSpacing(2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            ForEach(Array(card.lines.enumerated()), id: \.offset) { _, l in
                Text(l).font(.system(size: 15, weight: .semibold)).monospacedDigit().fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            HStack(spacing: 8) {
                if asks { Button("Yes") { answer(true) }; Button("No") { answer(false) } }
                Spacer()
                Button("Close", action: close)
            }.buttonStyle(PanelButtonStyle(color: Look.text)).padding(.top, 2)
        }
        .foregroundStyle(.white).padding(.vertical, 4).panelCard(fill: Look.crisis, edge: Look.crisisEdge, line: 2)
    }
}

/// The rings and the space beside them move the panel. Buttons are never under it, so no click is taken for a drag.
struct DragHandle: NSViewRepresentable {
    final class Grip: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    }
    func makeNSView(context: Context) -> Grip { Grip() }
    func updateNSView(_ view: Grip, context: Context) {}
}

final class ReactorPanel: NSPanel {
    private static let placeKey = "JarvisPanelTopLeft"
    private var moved: NSObjectProtocol?
    override var canBecomeKey: Bool { true }
    var onEscape: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onEscape?() }
    /// Whether Jarvis sounds just now. Looked at only while the panel can be seen.
    var sounding: (() -> Bool)?
    private let model: HUDModel
    private var ear: Timer?, watch: NSObjectProtocol?

    override func orderFrontRegardless() { super.orderFrontRegardless(); seen(true) }
    override func orderOut(_ sender: Any?) { super.orderOut(sender); seen(false) }
    private func seen(_ on: Bool) {
        if model.onScreen != on { model.onScreen = on }
        guard on != (ear != nil) else { return }
        ear?.invalidate(); ear = nil
        guard on else { if model.speaking { model.speaking = false }; return }
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = self.sounding?() ?? false
            if self.model.speaking != now { self.model.speaking = now }
        }
        t.tolerance = 0.1; RunLoop.main.add(t, forMode: .common); ear = t
    }

    init(model: HUDModel) {
        self.model = model
        super.init(contentRect: NSRect(x: 0, y: 0, width: Look.width, height: 280), styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true; level = .floating; backgroundColor = .clear; hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = NSHostingView(rootView: HUDView(m: model))
        // Behind another window, on a locked screen or on a display that sleeps: nothing to draw either.
        watch = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: self, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.seen(self.isVisible && self.occlusionState.contains(.visible))
        }
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            setFrameTopLeftPoint(NSPoint(x: f.midX - Look.width / 2, y: f.maxY - 24))
        }
        // Where the user left it, if a screen still shows that place.
        if let saved = UserDefaults.standard.string(forKey: Self.placeKey) {
            let p = NSPointFromString(saved)
            if NSScreen.screens.contains(where: { $0.visibleFrame.insetBy(dx: -1, dy: -1).contains(NSPoint(x: p.x + Look.width / 2, y: p.y - 20)) }) { setFrameTopLeftPoint(p) }
        }
        moved = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: self, queue: .main) { [weak self] _ in
            guard let self, NSEvent.pressedMouseButtons != 0 else { return }       // only a drag by hand is remembered
            UserDefaults.standard.set(NSStringFromPoint(NSPoint(x: self.frame.minX, y: self.frame.maxY)), forKey: Self.placeKey)
        }
    }
}
