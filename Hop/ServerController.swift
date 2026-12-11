import AppKit

/// Runs golink as a child process and tracks whether it is serving.
@MainActor
final class ServerController: ObservableObject {
    enum State: Equatable {
        case stopped
        case starting
        case running
        case error(String)
    }

    @Published private(set) var state: State = .stopped
    /// True while a golink child process exists (it may not be healthy yet).
    @Published private(set) var isProcessRunning = false

    let log = LogWriter(url: Paths.serverLog)

    private var process: Process?
    private var startTask: Task<Void, Never>?
    private var healthTask: Task<Void, Never>?
    private var stopRequested = false
    private var errorOnExit: String?
    /// Set when Hop stops an unresponsive golink in order to start it again.
    private var restartAfterStop = false
    /// When Hop restarted golink on its own, to stop retrying a server that keeps failing.
    private var recentRestarts: [Date] = []
    private var failedProbes = 0
    private var wakeObserver: NSObjectProtocol?

    private let maxRestarts = 3
    private let restartWindow: TimeInterval = 60

    private let startTimeout: TimeInterval = 15
    private let startingInterval: UInt64 = 2_000_000_000
    private let runningInterval: UInt64 = 30_000_000_000

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 2
        return URLSession(configuration: config)
    }()

    /// Whether the menu should offer Stop rather than Start.
    var canStop: Bool { isProcessRunning || state == .starting }

    var statusText: String {
        switch state {
        case .stopped: return "Stopped"
        case .starting: return "Starting…"
        case .running: return "Running on \(ServerConfig.listenAddress)"
        case .error(let reason): return "Error: \(reason)"
        }
    }

    init() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.checkAfterWake() }
        }
    }

    // MARK: - Start

    /// Starts golink at the user's request, which also resets the restart limit.
    func start() {
        recentRestarts = []
        launchServer()
    }

    private func launchServer() {
        guard !canStop else { return }
        state = .starting
        failedProbes = 0
        startTask = Task { await launch() }
    }

    private func launch() async {
        do {
            try Paths.ensureDirectories()
        } catch {
            fail("can't create data folder")
            return
        }
        guard let binary = Paths.golinkBinary else {
            fail("golink binary missing from app")
            return
        }

        let log = self.log
        let port = ServerConfig.port
        let portOwner: String?? = await Task.detached {
            Self.cleanUpLeftoverServer(log: log)
            guard ProcessUtils.isListening(port: port) else { return String??.none }
            return .some(ProcessUtils.listenerDescription(port: port))
        }.value

        // Stop was chosen while we were checking.
        guard !Task.isCancelled, state == .starting else { return }

        if let owner = portOwner {
            log.note("Port \(port) is already in use by \(owner ?? "an unknown process"); not starting")
            fail("port \(port) in use")
            return
        }

        let child = Process()
        child.executableURL = binary
        child.arguments = [
            "-dev-listen", ServerConfig.listenAddress,
            "-hostname", ServerConfig.linkHost,
            "-sqlitedb", Paths.database.path,
        ]
        child.currentDirectoryURL = Paths.appSupport
        child.standardInput = FileHandle.nullDevice

        let output = Pipe()
        child.standardOutput = output
        child.standardError = output
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                log.writeServerOutput(data)
            }
        }

        child.terminationHandler = { [weak self] proc in
            let pid = proc.processIdentifier
            let status = proc.terminationStatus
            Task { @MainActor in self?.processDidExit(pid: pid, status: status) }
        }

        log.resetLastLine()
        do {
            try child.run()
        } catch {
            log.note("Couldn't launch golink: \(error.localizedDescription)")
            fail("couldn't launch golink")
            return
        }

        process = child
        isProcessRunning = true
        stopRequested = false
        errorOnExit = nil
        ProcessUtils.writePID(child.processIdentifier, to: Paths.pidFile)
        log.note("Started golink (pid \(child.processIdentifier)) on \(ServerConfig.listenAddress)")
        startHealthChecks()
    }

    /// Kills a golink left running by a previous Hop that didn't shut down
    /// cleanly, as recorded in the PID file, and clears stale PID files.
    nonisolated private static func cleanUpLeftoverServer(log: LogWriter) {
        defer { ProcessUtils.removePIDFile(at: Paths.pidFile) }
        guard let pid = ProcessUtils.readPID(at: Paths.pidFile),
              ProcessUtils.isAlive(pid),
              ProcessUtils.isGolink(pid) else { return }
        log.note("Stopping leftover golink (pid \(pid)) from a previous session")
        ProcessUtils.terminate(pid: pid)
    }

    // MARK: - Stop

    func stop() {
        restartAfterStop = false
        if process != nil { stopRequested = true }
        stopProcess()
    }

    private func stopProcess() {
        startTask?.cancel()
        healthTask?.cancel()
        guard let child = process else {
            state = .stopped
            return
        }
        log.note("Stopping golink (pid \(child.processIdentifier))")
        Task.detached { ProcessUtils.terminate(child) }
    }

    /// Stops the server and waits for it to exit. Used when Hop quits.
    func stopAndWait() {
        startTask?.cancel()
        healthTask?.cancel()
        if let child = process {
            stopRequested = true
            log.note("Hop is quitting; stopping golink (pid \(child.processIdentifier))")
            ProcessUtils.terminate(child)
            process = nil
            isProcessRunning = false
        }
        ProcessUtils.removePIDFile(at: Paths.pidFile)
        state = .stopped
        log.close()
    }

    private func processDidExit(pid: pid_t, status: Int32) {
        guard let child = process, child.processIdentifier == pid else { return }
        process = nil
        isProcessRunning = false
        healthTask?.cancel()
        ProcessUtils.removePIDFile(at: Paths.pidFile)

        if stopRequested {
            stopRequested = false
            log.note("golink stopped")
            if restartAfterStop {
                restartAfterStop = false
                launchServer()
                return
            }
            if let message = errorOnExit {
                errorOnExit = nil
                state = .error(message)
            } else {
                state = .stopped
            }
            return
        }

        log.note("golink exited unexpectedly (status \(status))")
        Task {
            // Give the output pipe a moment to deliver golink's last words.
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard self.process == nil else { return }
            let detail = self.log.lastLine().map(Self.stripTimestamp) ?? "exited with status \(status)"
            if self.allowRestart() {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard self.process == nil, !self.canStop else { return }
                self.launchServer()
            } else {
                self.state = .error(Self.shorten(detail))
            }
        }
    }

    // MARK: - Recovery

    /// Records a restart Hop is about to make on its own, or refuses once
    /// golink has needed `maxRestarts` within `restartWindow`.
    private func allowRestart() -> Bool {
        let now = Date()
        recentRestarts.removeAll { now.timeIntervalSince($0) > restartWindow }
        guard recentRestarts.count < maxRestarts else {
            log.note("golink failed \(maxRestarts) times within \(Int(restartWindow)) seconds; not restarting it again. Start it from the menu after checking the log.")
            return false
        }
        recentRestarts.append(now)
        log.note("Restarting golink (\(recentRestarts.count) of \(maxRestarts))")
        return true
    }

    /// Stops a golink that's running but not answering, then starts it again.
    private func restartUnresponsive() {
        guard process != nil else { return }
        guard allowRestart() else {
            state = .error("server not responding")
            return
        }
        restartAfterStop = true
        stopRequested = true
        stopProcess()
    }

    /// After sleep, check golink straight away rather than at the next timer.
    private func checkAfterWake() async {
        guard isProcessRunning, state != .starting else { return }
        log.note("Mac woke up; checking golink")
        // Give networking a moment to come back.
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        for attempt in 1...3 {
            guard isProcessRunning, state != .starting else { return }
            if await probe() {
                applyHealth(true)
                return
            }
            if attempt < 3 { try? await Task.sleep(nanoseconds: 3_000_000_000) }
        }
        guard isProcessRunning, state != .starting else { return }
        log.note("golink isn't responding after wake")
        restartUnresponsive()
    }

    private func fail(_ reason: String) {
        state = .error(reason)
    }

    // MARK: - Health

    /// Re-checks health now, e.g. when the menu opens.
    func refresh() {
        guard isProcessRunning, state != .starting else { return }
        Task {
            let healthy = await probe()
            applyHealth(healthy)
        }
    }

    private func startHealthChecks() {
        healthTask?.cancel()
        healthTask = Task { [weak self] in
            let startedAt = Date()
            var delay: UInt64 = 250_000_000 // first check soon after launch
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: delay)
                guard let self, !Task.isCancelled else { return }
                let healthy = await self.probe()
                guard !Task.isCancelled, self.isProcessRunning else { return }

                if self.state == .starting {
                    if healthy {
                        self.state = .running
                        self.log.note("golink is responding")
                        delay = self.runningInterval
                    } else if Date().timeIntervalSince(startedAt) > self.startTimeout {
                        self.log.note("golink didn't respond within \(Int(self.startTimeout)) seconds")
                        self.errorOnExit = "server didn't respond"
                        self.stop()
                        return
                    } else {
                        delay = self.startingInterval
                    }
                } else {
                    self.applyHealth(healthy)
                    // Two missed checks in a row (a minute apart): restart it.
                    self.failedProbes = healthy ? 0 : self.failedProbes + 1
                    if self.failedProbes >= 2 {
                        self.restartUnresponsive()
                        return
                    }
                    delay = self.runningInterval
                }
            }
        }
    }

    private func applyHealth(_ healthy: Bool) {
        guard isProcessRunning, state != .starting else { return }
        if healthy {
            if state != .running { log.note("golink is responding again") }
            state = .running
        } else if state == .running {
            log.note("golink stopped responding")
            state = .error("server not responding")
        }
    }

    private func probe() async -> Bool {
        var request = URLRequest(url: ServerConfig.localURL)
        request.timeoutInterval = 2
        do {
            let (_, response) = try await session.data(for: request)
            return response is HTTPURLResponse
        } catch {
            return false
        }
    }

    // MARK: - Helpers

    /// Removes Go's default "2006/01/02 15:04:05 " log prefix.
    nonisolated private static func stripTimestamp(_ line: String) -> String {
        line.replacingOccurrences(
            of: #"^\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2} "#,
            with: "",
            options: .regularExpression
        )
    }

    nonisolated private static func shorten(_ text: String, limit: Int = 60) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
    }
}
