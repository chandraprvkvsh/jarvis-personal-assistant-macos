import AppKit
import KitAdvice
import JarvisTurn
import SwiftUI

/// What the model may see. Only the keyboard and mouse reach this: there is no voice, control-socket or model path to `save`.
final class AdviceSetupModel: ObservableObject {
    @Published var choice: [String: Bool] = [:]
    @Published var typedHost = ""
    @Published var message = ""
    @Published private(set) var badge = ""
    private let dataDir: String
    private let modelURL: String?
    var saved: (() -> Void)?

    init(dataDir: String, modelURL: String?) {
        self.dataDir = dataDir
        self.modelURL = modelURL
        reload()
    }
    private var consent: AdviceDesk.Consent { AdviceDesk.Consent(dataDir: dataDir, modelURL: modelURL) }
    var host: String? { modelURL.flatMap { AdviceSetup.confirmWord(forModelURL: $0) } }
    var needsHost: Bool { AdviceConsentForm.needsHost(choice) }

    func refreshBadge() { badge = AdviceConsentForm.badge(consent) }
    func reload() { choice = consent.store.effective(); typedHost = ""; message = ""; refreshBadge() }

    func save() {
        let result = AdviceConsentForm.save(choice, typedHost: typedHost, modelURL: modelURL, to: consent)
        switch result {
        case .saved: reload(); message = "Saved."; saved?()
        case .noModel: message = "No model is set up, so health and relationships cannot be allowed. Nothing was changed."
        case .wrongHost: message = "That is not the model host. Nothing was changed."
        case .notSaved: refreshBadge(); message = "The choice could not be saved, so everything is held back."
        }
    }
}

struct AdviceSetupView: View {
    @ObservedObject var m: AdviceSetupModel
    var close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                MarkView(size: 36).accessibilityHidden(true)
                Text("What may the language model read when you ask for advice?").font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(ConsentCategories.all, id: \.self) { cat in
                    if cat != ConsentCategories.all.first { Divider().padding(.leading, 12) }
                    row(cat)
                }
            }.windowCard()
            if m.needsHost {
                VStack(alignment: .leading, spacing: 8) {
                    if let host = m.host {
                        Text("Health and relationship counts would go to the model at \(host), and to no other host. Type that host to agree:").fixedSize(horizontal: false, vertical: true)
                        TextField("Model host", text: $m.typedHost).textFieldStyle(.roundedBorder).onSubmit { m.save() }
                    } else {
                        Text("No model is set up, so health and relationships cannot be allowed.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading).windowCard(edge: Theme.warn)
            }
            if !m.message.isEmpty { Text(m.message).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true) }
            Label(m.badge, systemImage: "eye").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack { Spacer(); Button("Close", action: close).keyboardShortcut(.cancelAction); Button("Save") { m.save() }.keyboardShortcut(.defaultAction) }
        }.padding(20).frame(width: 460).tint(Theme.accent)
    }

    /// The name of the kind, and under it what exactly would be read.
    private func row(_ cat: String) -> some View {
        let about = AdviceConsentForm.about[cat] ?? cat, parts = about.components(separatedBy: ": ")
        let name = parts[0].prefix(1).uppercased() + parts[0].dropFirst(), what = parts.dropFirst().joined(separator: ": ")
        return Toggle(isOn: Binding(get: { m.choice[cat] ?? false }, set: { m.choice[cat] = $0 })) {
            // A check mark, not a switch: a switch turns grey in a window that is not in front, and then on looks like off.
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                if !what.isEmpty { Text(what).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }.padding(.leading, 4).frame(maxWidth: .infinity, alignment: .leading)
        }.toggleStyle(.checkbox).padding(.horizontal, 12).padding(.vertical, 9)
    }
}

final class AdviceSetupWindow: NSWindow {
    init(model: AdviceSetupModel) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 460, height: 360), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        title = "Advice setup"; isReleasedWhenClosed = false
        contentView = NSHostingView(rootView: AdviceSetupView(m: model, close: { [weak self] in self?.close() }))
        center()
    }
}
