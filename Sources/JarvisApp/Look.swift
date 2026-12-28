import SwiftUI

/// How the floating panel looks: every colour and measure of it, in one place. It is dark in both appearances, like other heads-up panels
/// of macOS; the ordinary windows follow light and dark mode through `Theme`.
enum Look {
    static func rgb(_ v: UInt32) -> Color { Color(.sRGB, red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255) }

    // Numbers, so that the tests can check the contrast.
    static let textRGB: UInt32 = 0xE8F4FF, dimRGB: UInt32 = 0xA3C6DE, accentRGB: UInt32 = 0x6FE3FF, warnRGB: UInt32 = 0xFFC069, alertRGB: UInt32 = 0xFF9A90
    /// The lightest places text can stand on.
    static let glowRGB: UInt32 = 0x0D3B57, bubbleRGB: UInt32 = 0x0F3A52, cardRGB: UInt32 = 0x07202E, warnCardRGB: UInt32 = 0x2A2113, crisisRGB: UInt32 = 0x2B0D12
    static let onAccentRGB: UInt32 = 0x00131C, ringRGB: UInt32 = 0x38D6FF

    static let text = rgb(textRGB), dim = rgb(dimRGB), accent = rgb(accentRGB), warn = rgb(warnRGB), alert = rgb(alertRGB)
    static let ring = rgb(ringRGB), bubble = rgb(bubbleRGB), card = rgb(cardRGB), warnCard = rgb(warnCardRGB), crisis = rgb(crisisRGB), onAccent = rgb(onAccentRGB)
    static let edge = rgb(0x1C6F93), cardEdge = rgb(0x1D5C7A), bubbleEdge = rgb(0x1F6B8F), crisisEdge = rgb(0xFF6B60)

    static let width: CGFloat = 390, corner: CGFloat = 22, cardCorner: CGFloat = 12, margin: CGFloat = 18
    static let bigRings: CGFloat = 146, smallRings: CGFloat = 46

    static var background: some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(RadialGradient(stops: [.init(color: rgb(glowRGB), location: 0), .init(color: rgb(0x06121D), location: 0.5), .init(color: rgb(0x03070C), location: 1)],
                                 center: UnitPoint(x: 0.5, y: 0.16), startRadius: 0, endRadius: 560))
    }
}

/// What the panel is doing, as far as the picture goes. The words beside it come from `PanelText.title`.
enum PanelState: String, CaseIterable {
    case ready, listening, thinking, speaking

    static func of(recording: Bool, listening: Bool, thinking: Bool, speaking: Bool) -> PanelState {
        recording || listening ? .listening : speaking ? .speaking : thinking ? .thinking : .ready
    }
    /// Beside the word, so that the state shows without motion and without colour.
    var symbol: String? { switch self { case .ready: nil; case .listening: "mic.fill"; case .thinking: "ellipsis"; case .speaking: "speaker.wave.2.fill" } }
    /// Seconds for one turn of the outer ring, and for one beat of the core.
    var turn: Double { self == .thinking ? 1.8 : 14 }
    var beat: Double { switch self { case .ready, .thinking: 3.2; case .listening: 0.9; case .speaking: 0.5 } }
}

struct ReactorRings: View {
    let state: PanelState
    let onScreen: Bool
    var size: CGFloat = Look.bigRings
    @Environment(\.accessibilityReduceMotion) private var still
    // Not `@State`: in this SDK it is a macro, and the Command Line Tools come without its plugin.
    @StateObject private var motion = Motion()

    static func moves(_ s: PanelState, onScreen: Bool, reduceMotion: Bool) -> Bool { onScreen && !reduceMotion && s != .ready }

    /// Where the rings are. The speed changes gently, and a pause does not make them jump.
    final class Motion: ObservableObject {
        private(set) var turns = 0.0, beats = 0.0
        private var speed = 1 / PanelState.ready.turn, pulse = 1 / PanelState.ready.beat, last: Date?
        func step(to now: Date, _ s: PanelState) {
            let dt = min(max(now.timeIntervalSince(last ?? now), 0), 0.1), ease = min(1, dt * 4)
            last = now
            speed += (1 / s.turn - speed) * ease; pulse += (1 / s.beat - pulse) * ease
            turns += speed * dt; beats += pulse * dt
        }
    }

    var body: some View {
        let moves = Self.moves(state, onScreen: onScreen, reduceMotion: still)
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moves)) { t in
            let _ = moves ? motion.step(to: t.date, state) : ()
            let turns = motion.turns, beat = moves ? (1 - cos(motion.beats * 2 * .pi)) / 2 : 0.4
            Canvas { c, area in Self.draw(&c, area, turns: turns, beat: beat, bright: state != .ready) }
        }
        .frame(width: size, height: size).accessibilityHidden(true)
    }

    private static func draw(_ c: inout GraphicsContext, _ area: CGSize, turns: Double, beat: Double, bright: Bool) {
        let k = area.width / 150, mid = CGPoint(x: area.width / 2, y: area.height / 2), on = bright ? 1.0 : 0.7
        func circle(_ r: Double) -> Path { Path(ellipseIn: CGRect(x: mid.x - r * k, y: mid.y - r * k, width: 2 * r * k, height: 2 * r * k)) }
        /// `parts` is one stretch of line, gap, line, gap; it is fitted so that `count` of them close the circle.
        func ring(_ r: Double, _ width: Double, _ parts: [Double], _ count: Double, _ opacity: Double, _ angle: Double) {
            var g = c
            g.translateBy(x: mid.x, y: mid.y); g.rotate(by: .radians(angle * 2 * .pi)); g.translateBy(x: -mid.x, y: -mid.y)
            let fit = 2 * .pi * r * k / (parts.reduce(0, +) * count), dash = parts.map { CGFloat($0 * fit) }
            if bright { g.stroke(circle(r), with: .color(Look.ring.opacity(opacity * 0.16)), style: StrokeStyle(lineWidth: (width + 6) * k, dash: dash)) }      // the glow
            g.stroke(circle(r), with: .color(Look.ring.opacity(opacity * on)), style: StrokeStyle(lineWidth: max(width * k, 0.8), dash: dash))
        }
        c.fill(circle(74), with: .radialGradient(Gradient(colors: [Look.ring.opacity(bright ? 0.30 : 0.14), Look.ring.opacity(0)]), center: mid, startRadius: 0, endRadius: 74 * k))
        c.stroke(circle(70), with: .color(Look.ring.opacity(0.28)), lineWidth: max(k, 0.6))
        ring(62, 3, [70, 26, 20, 26], 3, 1, turns)
        ring(50, 7, [5, 8], 24, 0.6, -turns * 1.55)
        ring(38, 2, [90, 30], 2, 1, turns)
        let swell = 1 + 0.14 * beat
        c.fill(circle(24 * swell), with: .color(Look.ring.opacity(0.24 * on)))
        c.fill(circle(17 * swell), with: .color(Look.ring.opacity(0.35 * on)))
        c.fill(circle(12.5 * swell), with: .radialGradient(Gradient(colors: [.white.opacity(on), Look.ring.opacity(on)]), center: mid, startRadius: 0, endRadius: 13 * swell * k))
    }
}

/// A bordered card of the panel.
struct PanelCard: ViewModifier {
    var fill = Look.card, edge = Look.cardEdge, line: CGFloat = 1
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous)
        content.padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(fill.opacity(0.92)))
            .overlay(shape.strokeBorder(contrast == .increased ? Look.text : edge, lineWidth: line))
    }
}
extension View {
    func panelCard(fill: Color = Look.card, edge: Color = Look.cardEdge, line: CGFloat = 1) -> some View { modifier(PanelCard(fill: fill, edge: edge, line: line)) }
}

/// The small heading of a card.
struct CardHeading: View {
    let words: String
    var symbol: String?
    var color = Look.accent
    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
            Text(words).textCase(.uppercase).tracking(1.2)
        }.font(.system(size: 10.5, weight: .semibold)).foregroundStyle(color).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

/// Buttons of the panel. The system's own look grey in a panel that does not take the keyboard.
struct PanelButtonStyle: ButtonStyle {
    var prominent = false
    var color = Look.accent
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        configuration.label.font(.system(size: 13, weight: .semibold)).foregroundStyle(prominent ? Look.onAccent : color)
            .padding(.horizontal, 14).frame(minWidth: 64, minHeight: 28)
            .background(shape.fill(prominent ? color : color.opacity(0.12)))
            .overlay(shape.strokeBorder(color.opacity(prominent ? 0 : 0.6), lineWidth: 1))
            .contentShape(shape)
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}
/// Quiet buttons with a symbol only, with a target that is easy to hit.
struct PanelIconStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .semibold)).foregroundStyle(Look.dim).frame(width: 26, height: 26)
            .background(Circle().fill(Look.ring.opacity(configuration.isPressed ? 0.25 : 0.10))).contentShape(Circle())
    }
}
