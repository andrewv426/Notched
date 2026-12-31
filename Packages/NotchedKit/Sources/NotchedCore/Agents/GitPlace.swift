import Foundation

/// What a folder belongs to: the repository's name, also from inside a worktree or a package of it, and
/// the branch it is on.
///
/// Only the helper looks. It runs inside the agent's own app, which macOS already lets into the project.
/// The app would need the user's permission first for a project in Documents, Desktop or Downloads.
public struct GitPlace: Equatable, Sendable {
    public let project: String
    public let branch: String?

    /// Nil outside a repository.
    public init?(of cwd: String) {
        var folder = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL
        while folder.path != "/" {
            var git = folder.appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: git.path, isDirectory: &isDirectory) {
                if !isDirectory.boolValue {
                    let prefix = "gitdir: "
                    guard let pointer = Self.readStart(of: git), pointer.hasPrefix(prefix) else { return nil }
                    let path = pointer.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
                    git = URL(fileURLWithPath: path, isDirectory: true, relativeTo: folder).standardizedFileURL
                    // a worktree's lives in its repository, at <repository>/.git/worktrees/<name>
                    if let main = git.path.range(of: "/.git/worktrees/") {
                        folder = URL(fileURLWithPath: String(git.path[..<main.lowerBound]), isDirectory: true)
                    }
                }
                let prefix = "ref: refs/heads/"
                let head = Self.readStart(of: git.appendingPathComponent("HEAD"))
                project = folder.lastPathComponent
                branch = head.flatMap { $0.hasPrefix(prefix) ? $0.dropFirst(prefix.count).trimmingCharacters(in: .newlines) : nil }
                return
            }
            folder.deleteLastPathComponent()
        }
        return nil
    }

    /// The first 4 KB of a file in a repository, which someone else may have written and made huge.
    private static func readStart(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4096)).map { String(decoding: $0, as: UTF8.self) }
    }
}
