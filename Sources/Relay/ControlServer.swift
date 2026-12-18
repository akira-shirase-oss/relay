import Foundation
import RelayCore

/// Listens on Relay's Unix socket for `relay` commands.
///
/// The socket lives in the user's Application Support folder and is made
/// readable and writable by its owner only (0600); every connection is also
/// checked with `getpeereid` so only processes of the same user are served.
/// That is the same trust boundary as the user's own shell, which can
/// already run anything Relay could.
final class ControlServer: @unchecked Sendable {
    typealias Handler = @MainActor (ControlRequest) -> ControlResponse

    let path: String
    private let handler: Handler
    private let queue = DispatchQueue(label: "relay.control", attributes: .concurrent)
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?

    init(path: String, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    func start() throws {
        let directory = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // Another running Relay owns the socket: never take it over.
        if (try? ControlSocket.send(ControlRequest(command: .list), to: path, timeout: 1)) != nil {
            throw ControlError.connect("another Relay is already serving \(path)")
        }
        unlink(path) // a stale socket from a previous run

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ControlError.connect("socket() failed (\(errno))") }
        // Shells started by Relay must not inherit the socket.
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var address = try ControlSocket.socketAddress(path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else { close(fd); throw ControlError.connect("bind failed (\(errno))") }
        chmod(path, 0o600)
        guard listen(fd, 16) == 0 else { close(fd); throw ControlError.connect("listen failed (\(errno))") }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        listenFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptPending() }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    func stop() {
        source?.cancel()
        source = nil
        unlink(path)
    }

    private func acceptPending() {
        while true {
            let client = accept(listenFD, nil, nil)
            if client < 0 { return } // EAGAIN: nothing more to accept
            // A command like `relay new` starts a shell while this
            // connection is open; without close-on-exec the shell would
            // inherit it and the client would never see the reply end.
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            queue.async { [weak self] in self?.serve(client) }
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        var uid = uid_t(0), gid = gid_t(0)
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { return }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let response: ControlResponse
        do {
            let data = try ControlSocket.readAll(fd, limit: ControlSocket.maximumMessageBytes, stopAtNewline: true)
            let line = data.split(separator: UInt8(ascii: "\n"), maxSplits: 1).first ?? data[...]
            let request = try JSONDecoder().decode(ControlRequest.self, from: Data(line))
            let handler = self.handler
            response = DispatchQueue.main.sync { MainActor.assumeIsolated { handler(request) } }
        } catch {
            response = .failure("bad request: \(error)")
        }
        if let out = try? JSONEncoder().encode(response) {
            try? ControlSocket.writeAll(fd, out)
        }
        shutdown(fd, SHUT_WR) // end of reply, even if a copy of fd leaked
    }
}
