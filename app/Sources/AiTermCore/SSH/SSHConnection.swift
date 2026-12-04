import Foundation

/// One of a project's SSH connections: a tunnel AiTerm runs while the person has it switched on.
/// It names a `Host` alias of `~/.ssh/config`, whose forwards, jump host and user stay there; AiTerm
/// keeps only what to call it and how it signs in. Its password, when it has one, is in the Keychain
/// under `secretKey`, never in the workspace.
public struct SSHConnection: Codable, Identifiable, Equatable, Hashable, Sendable {
    /// How ssh signs in: as `~/.ssh/config` and the agent have it, or with the password saved for it.
    public enum Auth: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
        case config, password
    }

    public var id: UUID
    /// What the heading's chip says: `dev`, `acc`, `prd`.
    public var name: String
    /// The `Host` alias ssh is given.
    public var host: String
    public var auth: Auth

    public init(id: UUID, name: String, host: String, auth: Auth) {
        self.id = id; self.name = name; self.host = host; self.auth = auth
    }

    /// The Keychain entry holding this connection's password.
    public var secretKey: String { Self.secretKey(id) }
    public static func secretKey(_ id: UUID) -> String { "ssh.password.\(id.uuidString)" }
}
