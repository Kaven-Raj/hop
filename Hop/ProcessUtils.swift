import Darwin
import Foundation

/// Low-level helpers for PID files, process inspection and port checks.
enum ProcessUtils {
    // MARK: PID file

    static func readPID(at url: URL) -> pid_t? {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 0 else { return nil }
        return pid
    }

    static func writePID(_ pid: pid_t, to url: URL) {
        try? "\(pid)\n".write(to: url, atomically: true, encoding: .utf8)
    }

    static func removePIDFile(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Process inspection

    static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// The executable path of a running process, or nil if it can't be read.
    static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    static func isGolink(_ pid: pid_t) -> Bool {
        guard let path = executablePath(of: pid) else { return false }
        return (path as NSString).lastPathComponent == "golink"
    }

    /// Sends SIGTERM to a process that is not our child, waits up to
    /// `timeout`, then sends SIGKILL. Blocks the calling thread.
    static func terminate(pid: pid_t, timeout: TimeInterval = 3) {
        guard isAlive(pid) else { return }
        kill(pid, SIGTERM)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !isAlive(pid) { return }
            usleep(50_000)
        }
        kill(pid, SIGKILL)
    }

    /// Sends SIGTERM to a child `Process`, waits up to `timeout`, then
    /// sends SIGKILL. Blocks the calling thread until the child has exited.
    static func terminate(_ process: Process, timeout: TimeInterval = 3) {
        guard process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            usleep(50_000)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
    }

    // MARK: Ports

    /// True if something accepts TCP connections on 127.0.0.1:`port`.
    static func isListening(port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr(ServerConfig.host)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }

    /// Describes the process listening on `port` (e.g. "node (pid 123)"),
    /// using lsof. Returns nil if it can't be determined.
    static func listenerDescription(port: Int) -> String? {
        let lsof = Process()
        lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        lsof.arguments = ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpc"]
        let pipe = Pipe()
        lsof.standardOutput = pipe
        lsof.standardError = FileHandle.nullDevice
        guard (try? lsof.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        lsof.waitUntilExit()
        var pid: String?
        var command: String?
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            if line.hasPrefix("p"), pid == nil { pid = String(line.dropFirst()) }
            if line.hasPrefix("c"), command == nil { command = String(line.dropFirst()) }
        }
        guard let pid else { return nil }
        return "\(command ?? "unknown") (pid \(pid))"
    }
}
