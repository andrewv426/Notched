import Darwin
import Foundation

/// The client half of yt-rust's control socket: one request line out, one reply line back.
public enum YtRustSocket {
    public enum Failure: Error, Equatable {
        /// Nothing listens at the path: yt-rust is not running, or predates the socket.
        case unreachable
        /// The connection broke or timed out before a whole reply line arrived.
        case noReply
    }

    public static var defaultPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/yt-rust/control.sock").path
    }

    /// Blocks until the reply, so call it off the main thread. The timeout covers each read and
    /// write; an add waits on YouTube, so it should exceed yt-rust's own request timeout.
    public static func exchange(_ line: Data, path: String, timeout: Duration) throws(Failure) -> Data {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw .unreachable }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw .unreachable }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        var limit = timeval(tv_sec: Int(timeout.components.seconds), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var noSigpipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe, socklen_t(MemoryLayout<Int32>.size))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw .unreachable }

        let sent = line.withUnsafeBytes { buffer -> Int in
            var sent = 0
            while sent < buffer.count {
                let n = write(fd, buffer.baseAddress! + sent, buffer.count - sent)
                guard n > 0 else { break }
                sent += n
            }
            return sent
        }
        guard sent == line.count else { throw .noReply }

        var reply = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while reply.count < 1 << 20 {
            let n = read(fd, &chunk, chunk.count)
            guard n > 0 else { break }
            reply.append(contentsOf: chunk[0..<n])
            if chunk[0..<n].contains(0x0A) { break }
        }
        guard let end = reply.firstIndex(of: 0x0A) else { throw .noReply }
        return Data(reply[..<end])
    }
}
