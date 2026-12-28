import AppKit
import SwiftUI

/// An answer as it is laid out for reading. Only the layout: every word of the text is in one of the blocks, in its order.
enum AnswerBlock: Equatable {
    case paragraph(String)
    /// A list, with the line that led to it when that ends in a colon.
    case list(title: String?, items: [String])
    /// "1. Name", and the indented lines under it.
    case option(number: String, title: String, details: [String])

    static func parse(_ text: String) -> [AnswerBlock] {
        var out: [AnswerBlock] = [], open = false      // open: the last block still takes lines
        let lines = text.components(separatedBy: .newlines)
        for (i, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces), indented = raw.first?.isWhitespace == true
            if line.isEmpty { open = false; continue }
            if let item = bullet(line) {
                if open, case .list(let t, let items)? = out.last { out[out.count - 1] = .list(title: t, items: items + [item]) } else { out.append(.list(title: nil, items: [item])) }
            } else if !indented, let (number, title) = numbered(line) {
                out.append(.option(number: number, title: title, details: []))
            } else if open, indented, case .option(let n, let t, let d)? = out.last {
                out[out.count - 1] = .option(number: n, title: t, details: d + [line])
            } else if open, indented, case .list(let t, var items)? = out.last, let last = items.popLast() {
                out[out.count - 1] = .list(title: t, items: items + [last + "\n" + line])
            } else if line.hasSuffix(":"), line.count <= 60, i + 1 < lines.count, bullet(lines[i + 1].trimmingCharacters(in: .whitespaces)) != nil {
                out.append(.list(title: String(line.dropLast()), items: []))
            } else if open, case .paragraph(let p)? = out.last {
                out[out.count - 1] = .paragraph(p + "\n" + line)
            } else { out.append(.paragraph(line)) }
            open = true
        }
        return out
    }

    private static func bullet(_ l: String) -> String? {
        guard let mark = ["- ", "\u{2022} ", "* "].first(where: l.hasPrefix) else { return nil }
        return l.dropFirst(mark.count).trimmingCharacters(in: .whitespaces)
    }
    private static func numbered(_ l: String) -> (String, String)? {
        let n = l.prefix { $0.isASCII && $0.isNumber }, rest = l.dropFirst(n.count)
        guard (1...2).contains(n.count), rest.hasPrefix(". ") else { return nil }
        return (String(n), rest.dropFirst(2).trimmingCharacters(in: .whitespaces))
    }

    /// Too much to show at once: it scrolls.
    static func isLong(_ text: String) -> Bool { text.count > 700 || text.components(separatedBy: .newlines).count > 14 }
}

struct AnswerView: View {
    let text: String
    var body: some View {
        let blocks = AnswerBlock.parse(text), short = blocks.count == 1 && text.count <= 180
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                switch b {
                case .paragraph(let p): Text(p).font(.system(size: short ? 17 : 14, weight: short ? .medium : .regular)).lineSpacing(short ? 2 : 3)
                case .list(let title, let items):
                    VStack(alignment: .leading, spacing: 6) {
                        if let title { CardHeading(words: title) }
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Circle().fill(Look.accent).frame(width: 4, height: 4).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 3 }.accessibilityHidden(true)
                                Text(item).lineSpacing(2)
                            }
                        }
                    }.panelCard()
                case .option(let number, let title, let details):
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(number + ".").fontWeight(.bold).monospacedDigit().foregroundStyle(Look.accent)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title).fontWeight(.semibold)
                            ForEach(Array(details.enumerated()), id: \.offset) { _, d in Text(d).font(.system(size: 12.5)).foregroundStyle(Look.dim) }
                        }
                    }.panelCard()
                }
            }
        }
        .font(.system(size: 14)).foregroundStyle(Look.text).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Puts the whole answer, as it was given, on the clipboard.
struct CopyButton: View {
    let text: String
    private final class Told: ObservableObject { @Published var copied = false }
    @StateObject private var told = Told()
    var body: some View {
        Button {
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
            told.copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [told] in told.copied = false }
        } label: { Image(systemName: told.copied ? "checkmark" : "doc.on.doc") }
            .buttonStyle(PanelIconStyle()).help("Copy the answer").accessibilityLabel(told.copied ? "Copied" : "Copy the answer")
    }
}
