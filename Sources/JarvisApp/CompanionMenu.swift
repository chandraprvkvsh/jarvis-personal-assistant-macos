import AppKit
import JarvisScheduler
import JarvisServices
import JarvisSuite
import JarvisTurn

/// The part of the menu about the apps Jarvis works with: which of them run, and the switch for health questions. It also starts them.
@MainActor final class CompanionMenu: NSObject, NSMenuDelegate {
    private let companions: Companions?, path = SuiteWiring.switchesPath()
    private var rows: [Companion: NSMenuItem] = [:]
    private let health = NSMenuItem(title: "Wellbeing answers health questions", action: nil, keyEquivalent: ""),
                aloud = NSMenuItem(title: "Read out health answers", action: nil, keyEquivalent: "")

    /// `mayStart` false (tests, isolated copies): only the rows, and nothing is looked at or started.
    init(runtime: Runtime, mayStart: Bool) {
        let path = path, services = LocalServices(), siblings = LiveSiblings(launcher: { _ in false })
        companions = mayStart ? Companions(host: LiveCompanionHost(probe: { c in
            switch c {
            case .momentum: (try? await services.health(.momentum)) != nil
            case .wellbeing: (try? await services.health(.wellbeing)) != nil
            case .vitalis: siblings.isRunning(.vitalis)
            }
        }), switches: { SuiteSwitches.load(path: path) }) : nil
        super.init()
        guard let companions else { return }
        TurnWiring.services(on: runtime)?.onDown = { k in Task { await companions.start(k == .wellbeing ? .wellbeing : .momentum) }; return true }
    }
    func add(to menu: NSMenu) {
        menu.addItem(.separator())
        for c in Companion.allCases { rows[c] = menu.addItem(withTitle: "\(c.rawValue): \(CompanionState.unknown.words)", action: nil, keyEquivalent: "") }
        health.action = #selector(toggle); health.target = self; menu.addItem(health)
        health.toolTip = "On: a question about your health goes to Vitalis and is also answered by Project Wellbeing, which keeps it in its own database on this Mac. Off: it goes to Vitalis only."
        aloud.action = #selector(toggleAloud); aloud.target = self; menu.addItem(aloud)
        aloud.toolTip = "On: answers about your health are spoken like any other. Off: they are only shown on the screen."
        menu.delegate = self
        show()
    }
    /// Returns at once.
    func start() {
        guard let companions else { return }
        Task {
            await companions.onChange { s in Task { @MainActor in self.show(s) } }
            await companions.startAll()
        }
    }
    private func show(_ s: [Companion: CompanionState] = [:]) { for (c, x) in s { rows[c]?.title = "\(c.rawValue): \(x.words)" }; let w = SuiteSwitches.load(path: path); health.state = w.wellbeingHealth ? .on : .off; aloud.state = w.speaksHealth ? .on : .off }
    func menuWillOpen(_ menu: NSMenu) { show(); if let companions { Task { await companions.look() } } }
    @objc private func toggle() {
        // A damaged file stays as it is and means off.
        try? SuiteSwitches.setWellbeingHealth(health.state != .on, path: path); show()
    }
    @objc private func toggleAloud() { try? SuiteSwitches.setSpeaksHealth(aloud.state != .on, path: path); show() }
}
