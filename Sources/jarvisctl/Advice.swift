import Foundation
import JarvisLLM
import JarvisScheduler
import JarvisAdvisor
import JarvisTurn
import KitAdvice

/// `jarvisctl advice setup|status|used`. Consent for private data is given here only, at a keyboard, by typing the model host.
func runAdvice(_ o: Options) -> Int32 {
    let dir = o.flags["data-dir"] ?? Runtime.defaultDataDir
    let loaded = LLMConfig.loadChecked(testMode: false)
    if loaded.config == nil, let n = loaded.note { print("Model: \(n)") }
    let consent = AdviceDesk.Consent(dataDir: dir, modelURL: loaded.config?.baseURL.absoluteString)
    switch o.positional.first {
    case "status": AdviceCommand.status(consent).forEach { print($0) }; return 0
    case "used": return AdviceCommand.used(dataDir: dir).map { $0.forEach { print($0) }; return 0 } ?? 1
    case "setup":
        guard isatty(STDIN_FILENO) != 0, isatty(STDOUT_FILENO) != 0 else { fail("advice setup needs a terminal: the model host has to be typed there. Nothing was changed.") }
        return AdviceCommand.setup(consent, modelURL: loaded.config?.baseURL.absoluteString, ask: { q in print(q, terminator: " "); fflush(stdout); return readLine() }, say: { print($0) }) ? 0 : 1
    default: fail("usage: jarvisctl advice setup|status|used [--data-dir DIR]")
    }
}

enum AdviceCommand {
    static let changed = "Saved.", unchanged = "Nothing was changed."

    static func status(_ c: AdviceDesk.Consent) -> [String] {
        let s = c.store.adviceState()
        let seen = ConsentCategories.all.filter { s.effective[$0] ?? false }
        var out = ["Model: \(LLMHost.classLabel[s.hostClass] ?? s.hostClass)"]
        out.append(c.live.current == nil ? "Advice is built by rules only: no model is set up." : "The model may see: \(seen.isEmpty ? "nothing" : seen.joined(separator: ", ")).")
        let held = ConsentCategories.all.filter { !(s.effective[$0] ?? false) }
        if !held.isEmpty { out.append("Held back: \(held.joined(separator: ", ")).") }
        switch s.reason {
        case "moved": out.append("The model host changed since you gave consent, so health and relationship are held back. Run: jarvisctl advice setup")
        case "unbound", "no_model": if s.needsSetup { out.append("Your consent is not tied to the present model host, so health and relationship are held back. Run: jarvisctl advice setup") }
        default: if let g = s.grantedUTC { out.append("Consent given \(g).") }
        }
        return out
    }

    /// Ids and categories of the last answer, never text. Nil when the file cannot be read.
    static func used(dataDir: String) -> [String]? {
        let path = (dataDir as NSString).appendingPathComponent(AdviceStore.fileName)
        guard FileManager.default.fileExists(atPath: path) else { return ["No advice has been given yet."] }
        guard let r = try? AdviceStore(path: path) else { fputs("cannot read \(AdviceStore.fileName)\n", stderr); return nil }
        guard let last = try? r.latest() else { return ["No advice has been given yet."] }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"
        var out = ["Last answer: \(f.string(from: last.at)), \(last.kind == "model" ? "worded by the model" : "built by rules")"]
        var seen: Set<String> = []
        for u in last.uses where u.included && seen.insert(u.source + u.ref).inserted { out.append("used      \(u.source)  \(u.ref)  (\(u.category))") }
        let held = Dictionary(grouping: last.uses.filter { !$0.included }, by: \.category).map { "\($0.value.count) \($0.key)" }.sorted()
        if !held.isEmpty { out.append("held back \(held.joined(separator: ", "))") }
        return out
    }

    /// True when something was saved. `ask` is the keyboard; nil from it (end of input) changes nothing.
    static func setup(_ c: AdviceDesk.Consent, modelURL: String?, ask: (String) -> String?, say: (String) -> Void) -> Bool {
        let now = c.store.effective()
        say("What may the language model read when you ask for advice? Enter keeps the present choice.")
        var choice: [String: Bool] = [:]
        for cat in ConsentCategories.all {
            let was = now[cat] ?? false
            guard let a = ask("  \(AdviceConsentForm.about[cat] ?? cat)? [\(was ? "Y/n" : "y/N")]")?.trimmingCharacters(in: .whitespaces).lowercased() else { say(unchanged); return false }
            switch a {
            case "": choice[cat] = was
            case "y", "yes": choice[cat] = true
            case "n", "no": choice[cat] = false
            default: say("Please answer y or n. " + unchanged); return false
            }
        }
        var typed = ""
        if AdviceConsentForm.needsHost(choice), let word = modelURL.flatMap({ AdviceSetup.confirmWord(forModelURL: $0) }) {
            say("Health or relationship counts would go to the model at \(word), and to no other host.")
            guard let host = ask("Type that host to agree:") else { say(unchanged); return false }
            typed = host
        }
        switch AdviceConsentForm.save(choice, typedHost: typed, modelURL: modelURL, to: c) {
        case .saved: break
        case .noModel: say("No model host is set up, so health and relationship cannot be allowed. " + unchanged); return false
        case .wrongHost: say("That is not the model host. " + unchanged); return false
        case .notSaved: say("The choice could not be saved, so everything is held back."); return false
        }
        say(changed); status(c).forEach(say)
        return true
    }
}
