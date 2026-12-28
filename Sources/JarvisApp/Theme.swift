import SwiftUI
import AppKit

/// The colours of the ordinary windows, adapted to light and dark mode, and the mark of the app. The floating panel has its own: `Look`.
enum Theme {
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            let v = a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        })
    }
    static let accent = adaptive(0x00658A, 0x6FE3FF)
    static let mint = adaptive(0x0B7560, 0x5EE6C5)
    static let alert = adaptive(0xB3261E, 0xFF9A90), warn = adaptive(0x8A5200, 0xFFC069)

    /// The mark in an 18 point square: a "J" with a reminder dot. A template image, so the menu bar colours it.
    static func menuBarImage(_ label: String) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let j = NSBezierPath()
            j.lineWidth = 2.4; j.lineCapStyle = .round; j.lineJoinStyle = .round
            j.move(to: NSPoint(x: 11.5, y: 10.5)); j.line(to: NSPoint(x: 11.5, y: 6))
            j.appendArc(withCenter: NSPoint(x: 8, y: 6), radius: 3.5, startAngle: 0, endAngle: 180, clockwise: true)
            NSColor.black.setStroke(); j.stroke()
            NSColor.black.setFill(); NSBezierPath(ovalIn: NSRect(x: 10, y: 13, width: 3, height: 3)).fill()
            return true
        }
        image.isTemplate = true; image.accessibilityDescription = label
        return image
    }
}

/// The mark on its tile, for the windows. `tint` replaces the tile colour while listening or thinking.
struct MarkView: View {
    var tint: Color?
    var size: CGFloat = 34
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(tint.map { LinearGradient(colors: [$0, $0], startPoint: .top, endPoint: .bottom) }
                      ?? LinearGradient(colors: [Color(red: 0.32, green: 0.38, blue: 0.84), Color(red: 0.08, green: 0.09, blue: 0.21)], startPoint: .top, endPoint: .bottom))
            Image(nsImage: Theme.menuBarImage("Jarvis")).renderingMode(.template).resizable().foregroundColor(.white).padding(size * 0.14)
        }
        .frame(width: size, height: size)
    }
}

extension View {
    /// A group of an ordinary window, like in System Settings.
    func windowCard(edge: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return background(shape.fill(Color.primary.opacity(0.045))).overlay(shape.strokeBorder(edge ?? Color.primary.opacity(0.10), lineWidth: 1))
    }
}
