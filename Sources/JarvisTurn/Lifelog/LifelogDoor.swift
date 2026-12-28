import Foundation
import JarvisLifelog
import JarvisSuite

/// What a door brings for the life log.
public struct LifelogDoor: Sendable {
    /// nil: the installed lifelog, with its database under the data folder of the runtime, so a test run never sees the user's log.
    public var link: (any LifelogCalling)?
    /// "lifelog" in suite.json. Asked for every sentence. nil: the file of the runtime, so a test run does not follow the user's own switches.
    public var switches: (@Sendable () -> SuiteSwitches)?
    public init(link: (any LifelogCalling)? = nil, switches: (@Sendable () -> SuiteSwitches)? = nil) { self.link = link; self.switches = switches }

    public static func folder(in dataDir: String) -> String { (dataDir as NSString).appendingPathComponent("lifelog") }
}
