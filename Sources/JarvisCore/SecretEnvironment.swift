import Darwin
import Foundation

// In crt_externs.h, which the Darwin module leaves out.
@_silgen_name("_NSGetEnviron") private func environmentBlock() -> UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>>

/// Keys do not belong into the environment of a running app: every program it starts inherits them, and other programs of the user can read
/// them there. Jarvis reads its settings file itself (`LLMConfig`), so what a shell or `open` handed over is taken out at the start.
public enum SecretEnvironment {
    /// The model settings, and whatever else is named like a secret.
    public static func isSecret(_ name: String) -> Bool {
        let n = name.uppercased()
        return n.hasPrefix("LOCAL_LLM_") || n.hasSuffix("_KEY") || ["APIKEY", "API_KEY", "ACCESS_KEY", "PRIVATE_KEY", "SECRET", "TOKEN", "PASSWORD", "PASSWD", "CREDENTIAL"].contains { n.contains($0) }
    }

    /// Without the secrets, for a child process of a door that keeps its own (jarvisd, jarvisctl).
    public static func without(_ e: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] { e.filter { !isSecret($0.key) } }

    /// Call first of all, before other threads run. The values are overwritten in place as well: `unsetenv` alone leaves them where `ps` finds them.
    public static func wipe(where chosen: (String) -> Bool = isSecret) {
        var names: Set<String> = []
        var p = environmentBlock().pointee
        while let entry = p.pointee {
            if let eq = strchr(entry, 61) {
                let name = String(decoding: UnsafeRawBufferPointer(start: entry, count: eq - entry), as: UTF8.self)
                if chosen(name) { names.insert(name); let v = eq + 1; memset_s(v, strlen(v), 0, strlen(v)) }
            }
            p += 1
        }
        for n in names { unsetenv(n) }
    }
}
