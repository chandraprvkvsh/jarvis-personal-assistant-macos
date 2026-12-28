import CryptoKit
import Foundation

struct DoorProof: Sendable {
    let kind: ServiceKind, port: Int
    private let key: SymmetricKey

    /// nil without a usable token file: then nothing is sent.
    init?(_ k: ServiceKind, port: Int, file: URL) {
        guard let t = Self.token(file) else { return nil }
        kind = k; self.port = port; key = SymmetricKey(data: Data(t.utf8))
    }

    static func nonce() -> String { SymmetricKey(size: .bits256).withUnsafeBytes { hex($0) } }

    /// Whether the answer to our nonce came from the holder of the token.
    func proves(_ proof: String, mine: String, theirs: String) -> Bool {
        guard theirs.range(of: "^[0-9a-f.]{16,200}$", options: .regularExpression) != nil, theirs.utf8.allSatisfy({ $0 != 10 }), let code = Self.bytes(proof) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(code, authenticating: Self.text(["server", kind.app, "\(port)", mine, theirs]), using: key)
    }
    func sign(_ r: inout URLRequest, path: String, theirs: String) {
        let body = Self.hex(SHA256.hash(data: r.httpBody ?? Data()))
        let code = HMAC<SHA256>.authenticationCode(for: Self.text(["client", kind.app, "\(port)", theirs, r.httpMethod ?? "GET", path, body]), using: key)
        r.setValue(theirs, forHTTPHeaderField: "X-Jarvis-Nonce")
        r.setValue(body, forHTTPHeaderField: "X-Jarvis-Body")
        r.setValue(Self.hex(code), forHTTPHeaderField: "X-Jarvis-Proof")
    }

    private static func text(_ parts: [String]) -> Data { Data((["jarvis-door-1"] + parts).joined(separator: "\n").utf8) }
    private static func hex(_ b: some Sequence<UInt8>) -> String { b.map { String(format: "%02x", $0) }.joined() }
    private static func bytes(_ s: String) -> Data? {
        let u = Array(s.utf8)
        guard u.count == 64 else { return nil }
        var d = Data()
        for i in stride(from: 0, to: 64, by: 2) {
            guard let hi = Character(UnicodeScalar(u[i])).hexDigitValue, let lo = Character(UnicodeScalar(u[i + 1])).hexDigitValue else { return nil }
            d.append(UInt8(hi * 16 + lo))
        }
        return d
    }

    /// Only from a regular file of this user that nobody else can use, and not through a link.
    static func token(_ file: URL) -> String? {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_uid == getuid(), s.st_mode & 0o077 == 0, let d = try? h.read(upToCount: 200) else { return nil }
        let t = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return t.utf8.count == 64 && t.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } ? t : nil
    }
}
