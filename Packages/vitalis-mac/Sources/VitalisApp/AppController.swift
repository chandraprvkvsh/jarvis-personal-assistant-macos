import AppKit
import SwiftUI
import ServiceManagement
import KitCore
import KitIPC
import VitalisCore

/// Test and automation switches. None of them weakens a protection in a normal launch.
struct AppArgs {
    var dataDir: String?
    var socket: String?
    var show = false
    var noModel = false
    var allowAnyPeer = false      // test mode only: lets the terminal tool stand in for Jarvis on the socket
    /// Its own data folder: a test run, which shares the installed app's identifier and so its notifications.
    var isolated: Bool { dataDir != nil }
    init(_ a: [String]) {
        var i = 0
        while i < a.count {
            switch a[i] {
            case "--data": if i + 1 < a.count { dataDir = a[i + 1]; i += 1 }
            case "--socket": if i + 1 < a.count { socket = a[i + 1]; i += 1 }
            case "--show": show = true
            case "--no-model": noModel = true
            case "--test-allow-any-peer": allowAnyPeer = true
            default: break
            }
            i += 1
        }
    }
}

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let args: AppArgs
    var engine: VitalisEngine!
    var model: VitalisModel!
    var status: NSStatusItem!
    var window: NSWindow?
    let notifications: SystemNotifications
    var startupNote: String?

    init(args: [String]) {
        self.args = AppArgs(args)
        notifications = SystemNotifications(isolated: self.args.isolated)
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        let dir = args.dataDir ?? AppPaths.supportDir(.vitalis)
        let (llm, note) = args.noModel ? (nil, "model off") : VitalisEngine.makeModel()
        startupNote = note
        do { engine = try VitalisEngine(dataDir: dir, model: llm, scheduler: notifications, advisorModel: args.noModel ? nil : VitalisEngine.makeAdvisorModel()) }
        catch { fatalError("Vitalis cannot open its data folder: \(error)") }
        model = VitalisModel(engine: engine, modelHost: llm?.host, modelNote: note)
        engine.onChange = { [weak self] in DispatchQueue.main.async { self?.model.refresh() } }
        engine.onOpenRequested = { [weak self] in DispatchQueue.main.async { self?.model.showWaiting(); self?.showWindow() } }
        buildStatusItem()
        // Only the genuine Jarvis app may use the socket (checked by code identifier), unless a test asked otherwise.
        let jarvisID = SuiteApp.jarvis.codeIdentifier
        var check: (@Sendable (pid_t) -> Bool)? = nil
        if !args.allowAnyPeer { check = { pid in CodeIdentity.matches(pid: pid, identifier: jarvisID) } }
        do { try engine.startService(socketPath: args.socket, peerCheck: check) }
        catch { model.banner = "Jarvis link is off: \(error)" }
        if args.show { showWindow() }
    }

    func applicationWillTerminate(_ n: Notification) { engine?.stopService() }

    func buildStatusItem() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let b = status.button { b.image = NSImage(systemSymbolName: "heart.text.square", accessibilityDescription: "Vitalis"); b.toolTip = "Vitalis" }
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Vitalis", action: #selector(menuOpen), keyEquivalent: "").target = self
        let pause = NSMenuItem(title: "Let Jarvis connect", action: #selector(menuJarvis(_:)), keyEquivalent: ""); pause.target = self
        pause.state = engine.suiteEnabled ? .on : .off; menu.addItem(pause)
        let login = NSMenuItem(title: "Open at login", action: #selector(menuLogin(_:)), keyEquivalent: ""); login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off; menu.addItem(login)
        menu.addItem(withTitle: "Set up notifications", action: #selector(menuNotifications), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu
    }
    @objc func menuOpen() { showWindow() }
    @objc func menuJarvis(_ item: NSMenuItem) {
        let on = item.state != .on
        try? engine.store.setPref(Pref.suiteEnabled, on ? "1" : "0"); item.state = on ? .on : .off; engine.changed()
    }
    @objc func menuLogin(_ item: NSMenuItem) {
        do { if item.state == .on { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
             item.state = SMAppService.mainApp.status == .enabled ? .on : .off }
        catch { model.banner = "Could not change the login setting: \(error.localizedDescription)"; showWindow() }
    }
    @objc func menuNotifications() {
        Task { let ok = await self.notifications.requestAuthorization()
            await MainActor.run { self.model.banner = self.args.isolated ? "Test run (--data): system notifications are left alone." : ok ? "Notifications are allowed." : "Notifications are not allowed. You can change this in System Settings."; self.engine.reschedule(); self.showWindow() } }
    }

    func showWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 660), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "Vitalis"; w.isReleasedWhenClosed = false; w.delegate = self
            w.contentView = NSHostingView(rootView: MainView(model: model))
            w.setFrameAutosaveName("VitalisMain"); w.center()
            window = w
        }
        model.refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
