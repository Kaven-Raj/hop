// hop-forwarder: relays connections from http://hop/ (127.0.0.1:80) to the
// local golink server.
//
// launchd opens the listening socket on 127.0.0.1:80 and passes it in (see
// the "Listener" socket in com.hop.forwarder.plist), so this process never
// needs root: it runs as the unprivileged "nobody" user and only ever
// connects to 127.0.0.1.
//
// Usage: hop-forwarder <target-port>

import Darwin
import Dispatch
import Foundation

let idleTimeout = 300 // seconds a connection may sit with no data

guard CommandLine.arguments.count == 2,
      let targetPort = UInt16(CommandLine.arguments[1]), targetPort > 0 else {
    fputs("usage: hop-forwarder <target-port>\n", stderr)
    exit(64)
}

// launch_activate_socket isn't exposed to Swift, so look it up at runtime.
typealias ActivateSocket = @convention(c) (
    UnsafePointer<CChar>,
    UnsafeMutablePointer<UnsafeMutablePointer<Int32>?>,
    UnsafeMutablePointer<Int>
) -> Int32

func launchdSockets(named name: String) -> [Int32] {
    let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
    guard let symbol = dlsym(rtldDefault, "launch_activate_socket") else {
        fputs("hop-forwarder: launch_activate_socket unavailable\n", stderr)
        exit(70)
    }
    let activate = unsafeBitCast(symbol, to: ActivateSocket.self)
    var fds: UnsafeMutablePointer<Int32>?
    var count = 0
    let result = activate(name, &fds, &count)
    guard result == 0, let fds else {
        fputs("hop-forwarder: no launchd socket \"\(name)\": \(String(cString: strerror(result)))\n", stderr)
        exit(78)
    }
    defer { free(fds) }
    return Array(UnsafeBufferPointer(start: fds, count: count))
}

@Sendable func configure(_ fd: Int32) {
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    var timeout = timeval(tv_sec: idleTimeout, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
}

@Sendable func connectToTarget() -> Int32? {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = targetPort.bigEndian
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    let result = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard result == 0 else {
        close(fd)
        return nil
    }
    return fd
}

/// Copies bytes from `source` to `destination` until EOF, an error or the
/// idle timeout, then half-closes `destination`.
@Sendable func pump(from source: Int32, to destination: Int32) {
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    copying: while true {
        let n = buffer.withUnsafeMutableBytes { read(source, $0.baseAddress, $0.count) }
        if n < 0 && errno == EINTR { continue }
        if n <= 0 { break }
        var offset = 0
        while offset < n {
            let written = buffer.withUnsafeBytes { write(destination, $0.baseAddress! + offset, n - offset) }
            if written < 0 && errno == EINTR { continue }
            if written <= 0 { break copying }
            offset += written
        }
    }
    shutdown(destination, SHUT_WR)
}

@Sendable func relay(_ client: Int32) {
    configure(client)
    guard let upstream = connectToTarget() else {
        // golink isn't running; refuse rather than hang.
        close(client)
        return
    }
    configure(upstream)
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        pump(from: client, to: upstream)
        done.signal()
    }
    pump(from: upstream, to: client)
    done.wait()
    close(client)
    close(upstream)
}

for listener in launchdSockets(named: "Listener") {
    Thread.detachNewThread {
        while true {
            let client = accept(listener, nil, nil)
            if client < 0 {
                if errno != EINTR { usleep(100_000) }
                continue
            }
            Thread.detachNewThread { relay(client) }
        }
    }
}

dispatchMain()
