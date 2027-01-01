import Darwin
import Foundation
import NotchedCore

/// Unix domain socket server that holds open connections from waiting `notched-agent` hooks and
/// writes the user's decision back to the matching token. When `path` is nil (in tests), it records
/// requests without opening a socket.
@MainActor
final class AgentReplyServer {
    private let path: String?
    private let answer: @MainActor (Int, String?) -> Void
    private var lastID = 0
    private var core: ServerCore?
    private(set) var lastRequest: AgentReplyRequest?
    private(set) var count = 0

    init(path: String?, answer: @escaping @MainActor (Int, String?) -> Void) {
        self.path = path
        self.answer = answer
    }

    func start() {
        guard let path, core == nil else { return }
        let server = ServerCore(path: path)
        server.start()
        core = server
    }

    func stop() {
        core?.stop()
        core = nil
    }

    func reflect(_ request: AgentReplyRequest?) {
        guard let request, request.id > lastID else { return }
        lastID = request.id
        lastRequest = request
        count += 1
        guard let core else { return }
        let id = request.id
        let answer = self.answer
        core.respond(token: request.token, decision: request.decision) { error in
            Task { @MainActor in
                answer(id, error)
            }
        }
    }
}

private final class ServerCore: @unchecked Sendable {
    private let path: String
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var pending: [String: Int32] = [:]
    private var stopped = false

    init(path: String) {
        self.path = path
    }

    func start() {
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            return
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            close(fd)
            return
        }
        chmod(path, 0o600)
        guard listen(fd, 16) == 0 else {
            close(fd)
            unlink(path)
            return
        }

        lock.withLock { listenFD = fd }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            acceptLoop(listenFD: fd)
        }
    }

    func respond(token: String, decision: AgentReplyDecision, completion: @escaping @Sendable (String?) -> Void) {
        let clientFD: Int32? = lock.withLock { pending.removeValue(forKey: token) }
        guard let clientFD else {
            completion("Prompt already closed")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = Self.writeDecision(decision, to: clientFD)
            close(clientFD)
            completion(ok ? nil : "Could not send reply")
        }
    }

    func stop() {
        let (fd, waiting): (Int32, [Int32]) = lock.withLock {
            stopped = true
            let listen = listenFD
            listenFD = -1
            let clients = Array(pending.values)
            pending.removeAll()
            return (listen, clients)
        }
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        for clientFD in waiting {
            _ = Self.writeDecision(.passthrough, to: clientFD)
            close(clientFD)
        }
        unlink(path)
    }

    private func acceptLoop(listenFD: Int32) {
        while true {
            let clientFD = accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                register(clientFD: clientFD)
            }
        }
    }

    private func register(clientFD: Int32) {
        var noSigpipe: Int32 = 1
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 1024)
        while buffer.count < 64 * 1024 {
            let n = read(clientFD, &chunk, chunk.count)
            guard n > 0 else { break }
            buffer.append(contentsOf: chunk[0..<n])
            if chunk[0..<n].contains(0x0A) { break }
        }
        guard let end = buffer.firstIndex(of: 0x0A),
              let registration = AgentReplyWire.parseRegistration(Data(buffer[..<end])) else {
            close(clientFD)
            return
        }

        let stale: Int32? = lock.withLock {
            guard !stopped else { return clientFD }
            return pending.updateValue(clientFD, forKey: registration.token)
        }
        if let stale { close(stale) }
    }

    private static func writeDecision(_ decision: AgentReplyDecision, to fd: Int32) -> Bool {
        var noSigpipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        let line = AgentReplyWire.decisionLine(decision)
        let sent = line.withUnsafeBytes { buffer -> Int in
            var sent = 0
            while sent < buffer.count {
                let n = write(fd, buffer.baseAddress! + sent, buffer.count - sent)
                guard n > 0 else { break }
                sent += n
            }
            return sent
        }
        return sent == line.count
    }
}
