import Foundation
import Security
import Darwin

/// Who is on the other end of a socket. A matching user id only says "some process of mine"; this checks the program.
public enum CodeIdentity {
    /// The process id of the peer on a connected Unix socket.
    public static func peerPID(_ fd: Int32) -> pid_t? {
        var pid: pid_t = 0
        var len = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) == 0, pid > 0 else { return nil }
        return pid
    }

    /// True when the running process `pid` is signed with exactly this identifier (ad-hoc signatures carry one too).
    public static func matches(pid: pid_t, identifier: String) -> Bool {
        guard identifier.range(of: #"^[A-Za-z0-9.\-_]+$"#, options: .regularExpression) != nil else { return false }
        var code: SecCode?
        let attrs = [kSecGuestAttributePid: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess, let code else { return false }
        var req: SecRequirement?
        guard SecRequirementCreateWithString("identifier \"\(identifier)\"" as CFString, [], &req) == errSecSuccess, let req else { return false }
        return SecCodeCheckValidity(code, [], req) == errSecSuccess
    }
}
