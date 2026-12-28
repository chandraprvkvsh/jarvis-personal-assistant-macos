import Foundation

public protocol ServiceControlling: Sendable {
    var label: String { get }   // "This Mac" or "Console API at <host class>"
    func list() async throws -> [ServiceRow]
    func start(_ id: String) async throws -> ServiceOpResult
    func stop(_ id: String) async throws -> ServiceOpResult
}

public struct HTTPServiceControl: ServiceControlling {
    let client: ConsoleClient
    public init(client: ConsoleClient) { self.client = client }
    public var label: String { "Console API (\(client.decision == .allow(.loopback) ? "this Mac" : "network"))" }
    public func list() async throws -> [ServiceRow] { try await client.services() }
    public func start(_ id: String) async throws -> ServiceOpResult { try await client.start(id) }
    public func stop(_ id: String) async throws -> ServiceOpResult { try await client.stop(id) }
}
