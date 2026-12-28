import Foundation
import KitIPC

/// What Jarvis says about Vitalis besides passing words on: how much waits there, and opening it. Counts only. Saving or discarding is a click
/// in Vitalis, whatever is said here.
public struct VitalisVoice: Sendable {
    public enum Opening: Equatable, Sendable { case open(waiting: Int), linkOff, notThere }
    let access: SiblingAccess, switches: @Sendable () -> SuiteSwitches
    /// How long a Vitalis that was closed may take to start.
    let patience: TimeInterval
    public init(access: SiblingAccess, switches: @escaping @Sendable () -> SuiteSwitches, patience: TimeInterval = 10) { self.access = access; self.switches = switches; self.patience = patience }

    /// After a hand-over. Only a live answer counts: an old snapshot would not have the new item.
    static func waitingLine(_ r: SiblingReading?) -> String? {
        guard let r, r.source == .live, r.summary.pendingProposals > 0 else { return nil }
        let n = r.summary.pendingProposals
        return (n == 1 ? "One item is waiting in Vitalis." : "\(n) items are waiting in Vitalis.") + " Say open Vitalis to see \(n == 1 ? "it" : "them")."
    }

    public func open() async -> Opening {
        guard switches().siblingsEnabled else { return .linkOff }
        if !access.isRunning(.vitalis) {
            guard await access.launch(.vitalis) else { return .notThere }
            let end = Date().addingTimeInterval(patience)
            while !access.isRunning(.vitalis), Date() < end { try? await Task.sleep(nanoseconds: 300_000_000) }
        }
        guard access.open(.vitalis) else { return .notThere }
        guard let r = access.summary(of: .vitalis), r.source == .live else { return .open(waiting: 0) }
        return .open(waiting: max(0, r.summary.pendingProposals))
    }
}
