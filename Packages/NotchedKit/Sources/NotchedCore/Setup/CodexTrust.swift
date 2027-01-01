import Foundation

/// Codex runs a hook only once it is trusted, which it records by the hook's hash. These are the
/// requests that trust Notched's own hooks through `codex app-server`, the interface Codex's own apps
/// use, and what it answers. Every other hook is left as it is, and a hook that changes later has
/// another hash, so Codex asks about it again.
public enum CodexTrust {
    public struct Hook: Decodable, Equatable, Sendable {
        public let key: String
        public let command: String?
        /// `user` for the hooks in the user's own file, as opposed to a project's or a plugin's.
        public let source: String
        public let currentHash: String
        public let trustStatus: String

        public var isTrusted: Bool { trustStatus == "trusted" || trustStatus == "managed" }
    }

    private struct Listing: Decodable {
        struct Folder: Decodable { let hooks: [Hook] }
        let data: [Folder]
    }

    /// The hooks that run exactly `command`, from the answer to `hooks/list`. One that only contains it
    /// could do anything else as well.
    public static func hooks(running command: String, in listing: Data) throws -> [Hook] {
        try JSONDecoder().decode(Listing.self, from: listing).data.flatMap(\.hooks)
            .filter { $0.command == command && $0.source == "user" }
    }

    /// The parameters of a `config/batchWrite` that trusts the hooks as they are now.
    public static func approving(_ hooks: [Hook]) -> [String: Any] {
        write([["keyPath": "hooks.state", "mergeStrategy": "upsert",
                "value": Dictionary(hooks.map { ($0.key, ["trusted_hash": $0.currentHash]) }, uniquingKeysWith: { a, _ in a })]])
    }

    /// The parameters of a `config/batchWrite` that deletes what Codex recorded about the hooks.
    public static func forgetting(_ hooks: [Hook]) -> [String: Any] {
        // a quote in the key, from the home folder's name, would end the path early
        write(hooks.filter { !$0.key.contains { "\"\\".contains($0) } }.map {
            ["keyPath": "hooks.state.\"\($0.key)\"", "mergeStrategy": "replace", "value": NSNull()]
        })
    }

    private static func write(_ edits: [[String: Any]]) -> [String: Any] {
        ["edits": edits, "reloadUserConfig": true]
    }
}
