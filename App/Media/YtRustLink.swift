import Foundation
import NotchedCore

/// Carries the domain's save requests to yt-rust's control socket, each id once and off the main
/// thread, and hands the answer back as `.playlistReply`. A test run has no socket path: it records
/// what it would have sent and never reaches a real yt-rust.
@MainActor
final class YtRustLink {
    private let path: String?
    private let answer: @MainActor (Int, LinkReply) -> Void
    private var lastID = 0
    /// The last command acted on, and how many so far. A test run reads these.
    private(set) var lastCommand: LinkCommand?
    private(set) var count = 0

    init(path: String?, answer: @escaping @MainActor (Int, LinkReply) -> Void) {
        self.path = path
        self.answer = answer
    }

    func reflect(_ request: LinkRequest?) {
        guard let request, request.id > lastID else { return }
        lastID = request.id
        lastCommand = request.command
        count += 1
        guard let path else { return }
        let command = request.command
        Task.detached { [answer] in
            let reply: LinkReply
            do throws(YtRustSocket.Failure) {
                // An add waits on YouTube, and yt-rust's own HTTP timeout is 20 s.
                let line = try YtRustSocket.exchange(YtRustWire.requestLine(command), path: path, timeout: .seconds(45))
                reply = YtRustWire.reply(to: command, line: line)
            } catch {
                switch error {
                case .unreachable: reply = .failed(.unreachable)
                case .noReply: reply = .failed(.other("yt-rust did not answer."))
                }
            }
            await answer(request.id, reply)
        }
    }
}
