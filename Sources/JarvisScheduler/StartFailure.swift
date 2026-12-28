import Foundation

/// The app cannot open its own database: said to the user, and the program ends with an error, so that a keepalive job
/// (scripts/print_keepalive_plist.sh, which restarts after a failure only) starts it again.
public enum StartFailure {
    public static let exitCode: Int32 = 1
    public static let title = "Jarvis cannot open its data"
    public static func text(dataDir: String) -> String {
        "No reminder will come until this is solved. Nothing was deleted.\n\nCheck that the disk is not full, then open Jarvis again. If it still fails, "
            + "the database may be damaged: the daily copies are in\n\((dataDir as NSString).appendingPathComponent("backups"))"
    }
}
