import XCTest
@testable import Hopet

/// The `hopet-emit` end of a reply channel, connected to Hopet's end by a local socket pair.
final class HookPeer {
    enum Outcome: Equatable {
        /// The connection is open and nothing was sent: `hopet-emit` keeps waiting.
        case waiting
        /// Closed without a reply: `hopet-emit` prints `{}` and Claude shows its own prompt.
        case handedBack
        /// The JSON text of the reply frame.
        case replied(String)
    }

    let channel: SocketServer.ClientChannel
    private var fd: Int32

    init() throws {
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var noSigpipe: Int32 = 1
        setsockopt(fds[0], SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe, socklen_t(MemoryLayout<Int32>.size))
        channel = SocketServer.ClientChannel(fd: fds[0], monitorQueue: DispatchQueue(label: "hook-peer"))
        fd = fds[1]
    }

    deinit {
        disconnect()
        channel.reply(nil)
    }

    /// `hopet-emit` died, for example because the user decided in the terminal.
    func disconnect() {
        guard fd >= 0 else { return }
        close(fd)
        fd = -1
    }

    /// Replies are written before the router or prompter returns, so this does not block.
    func outcome() -> Outcome {
        var received = Data()
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = recv(fd, &chunk, chunk.count, MSG_DONTWAIT)
            if count > 0 {
                received.append(chunk, count: count)
                continue
            }
            if let frame = FrameCodec.decode(buffer: received).0.first {
                return .replied(String(decoding: frame, as: UTF8.self))
            }
            return count == 0 ? .handedBack : .waiting
        }
    }
}
