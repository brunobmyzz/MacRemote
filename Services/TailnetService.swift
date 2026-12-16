import Darwin
import Foundation

// MARK: - Reading Tailscale's answers (SPEC D93)

/// What Tailscale Serve has on one HTTPS port of this Mac, read from
/// `tailscale serve status --json`.
enum ServePortState: Equatable, Sendable {
    /// Nothing on this Mac serves the port.
    case free
    /// Funnel is on for the port, so what it serves would be public.
    case funnel
    /// Something holds the port: Serve's saved configuration, or a foreground
    /// session that does not send the whole host to one address.
    case used
    /// One foreground session sends everything on the host to this address.
    case proxying(String)
}

/// Pure readers for the Tailscale command's JSON answers. Anything they do not
/// recognize reads as unusable, so MacRemote never starts on a guess.
enum TailscaleAnswer {
    /// This Mac's name on the tailnet, from `tailscale status --json`:
    /// lowercased, without the trailing dot. Ready means a running backend
    /// and a name; `Self.Online` flips while a node works fine, so it is not
    /// read. HTTPS needs a certificate for that name (`CertDomains`).
    static func node(fromStatus data: Data) -> Result<String, TailnetProblem> {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let backend = root["BackendState"] as? String else {
            return .failure(.unreadableAnswer)
        }
        var name = ((root["Self"] as? [String: Any])?["DNSName"] as? String ?? "").lowercased()
        if name.hasSuffix(".") {
            name.removeLast()
        }
        guard backend == "Running", !name.isEmpty else {
            return .failure(.notConnected)
        }
        // The name becomes the address apps use and the only extra Host the
        // server answers, so it must be a plain DNS name.
        guard name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }) else {
            return .failure(.unreadableAnswer)
        }
        let certificates = (root["CertDomains"] as? [Any] ?? []).compactMap { ($0 as? String)?.lowercased() }
        guard certificates.contains(name) else {
            return .failure(.noHTTPSCertificate)
        }
        return .success(name)
    }

    /// What Serve has on `port`, from `tailscale serve status --json`, where
    /// `host` is `<name>:<port>`. Nil when the answer is not in the shape
    /// Tailscale uses.
    static func servePort(_ port: UInt16, host: String, fromServeStatus data: Data) -> ServePortState? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let saved = PortUse(config: root, port: port, host: host) else {
            return nil
        }
        var sessions: [PortUse] = []
        switch root["Foreground"] {
        case nil, is NSNull:
            break
        case let foreground as [String: Any]:
            for session in foreground.values {
                guard let config = session as? [String: Any],
                      let use = PortUse(config: config, port: port, host: host) else {
                    return nil
                }
                sessions.append(use)
            }
        default:
            return nil
        }

        if saved.funnel || sessions.contains(where: \.funnel) {
            return .funnel
        }
        if saved.usesPort {
            return .used
        }
        let users = sessions.filter(\.usesPort)
        guard let only = users.first else {
            return .free
        }
        if users.count == 1, let proxy = only.rootProxy {
            return .proxying(proxy)
        }
        return .used
    }

    /// True when Serve sends the host to `target`. Tailscale may write the
    /// address with a trailing slash.
    static func isServing(_ state: ServePortState, target: String) -> Bool {
        guard case .proxying(let proxy) = state else { return false }
        return withoutTrailingSlash(proxy) == withoutTrailingSlash(target)
    }

    /// Why a serve process that never confirmed its address failed, from
    /// what it printed.
    static func startProblem(fromServeOutput output: String, port: UInt16) -> TailnetProblem {
        if output.localizedCaseInsensitiveContains("listener already exists") {
            return .portInUse(port, nextFree: nil)
        }
        if let match = output.firstMatch(of: /https:\/\/login\.tailscale\.com\/f\/serve\?[^\s"']+/) {
            return .serveNotEnabled(URL(string: String(match.output)))
        }
        if output.localizedCaseInsensitiveContains("serve is not enabled") {
            return .serveNotEnabled(nil)
        }
        let lastLine = output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty }
        return .didNotStart(detail: lastLine.map { String($0.prefix(300)) })
    }

    private static func withoutTrailingSlash(_ value: String) -> String {
        value.hasSuffix("/") ? String(value.dropLast()) : value
    }

    /// How one Serve configuration, the saved one or one foreground session,
    /// uses the port.
    private struct PortUse {
        let usesPort: Bool
        let funnel: Bool
        /// Where the configuration sends `/` on the host, if it does.
        let rootProxy: String?

        init?(config: [String: Any], port: UInt16, host: String) {
            guard let tcp = Self.table(config["TCP"]),
                  let web = Self.table(config["Web"]),
                  let allowFunnel = Self.table(config["AllowFunnel"]) else {
                return nil
            }
            let suffix = ":\(port)"
            usesPort = tcp[String(port)] != nil || web.keys.contains { $0.hasSuffix(suffix) }
            funnel = allowFunnel.contains { $0.key.hasSuffix(suffix) && ($0.value as? Bool) == true }
            let site = web.first { $0.key.lowercased() == host }?.value as? [String: Any]
            let handler = (site?["Handlers"] as? [String: Any])?["/"] as? [String: Any]
            rootProxy = handler?["Proxy"] as? String
        }

        /// A missing table is empty; anything but an object is unreadable.
        private static func table(_ value: Any?) -> [String: Any]? {
            switch value {
            case nil, is NSNull: [:]
            case let table as [String: Any]: table
            default: nil
            }
        }
    }
}

// MARK: - Tailnet sharing (SPEC D93)

/// Shares the local server on the owner's tailnet with Tailscale Serve.
///
/// While active it runs `tailscale serve --https=<httpsPort>
/// http://127.0.0.1:<port>` in the foreground as its own child, so the tailnet
/// address exists only while MacRemote holds the port: Tailscale removes a
/// foreground mount the moment its process exits, even after SIGKILL. Never
/// `--bg`, never Funnel. The owner may choose the HTTPS port (SPEC D102), but
/// only one Funnel cannot publish, and a port of its own touches no other
/// app's Serve mounts. Before it starts it checks Tailscale, refuses a port
/// anything else uses, and reports running only after Serve's own status shows
/// the mount. Like Cloudflare's helper, the child has a tether and a child
/// record, so it never outlives the app.
final class TailnetService: @unchecked Sendable {
    /// The HTTPS port the tailnet address uses until the owner chooses another.
    static let defaultPort: UInt16 = 7443
    /// The only ports Funnel publishes. MacRemote never uses one, so turning
    /// Funnel on can never make the address public.
    static let funnelPorts: Set<UInt16> = [443, 8443, 10000]
    static let downloadURL = URL(string: "https://tailscale.com/download/mac")!
    static let adminDNSURL = URL(string: "https://login.tailscale.com/admin/dns")!
    static let adminURL = URL(string: "https://login.tailscale.com/admin")!
    /// The App Store app's executable acts as the command-line tool only
    /// with this set; otherwise it tries to open the app.
    static let commandEnvironment = ["TAILSCALE_BE_CLI": "1"]
    /// Where the Tailscale command is looked for, app bundle first. It is app
    /// infrastructure, like Cloudflare's helper: never a tool, a preset, or a
    /// directory in `ExecutableLocator.searchDirectories`.
    static let commandPaths = [
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        "/opt/homebrew/bin/tailscale",
        "/usr/local/bin/tailscale"
    ]

    /// Runs one Tailscale status command and returns what it printed. Nil
    /// when it could not run, timed out, failed, or printed more than 1 MiB.
    typealias Command = @Sendable (_ executable: String, _ arguments: [String]) async -> Data?
    typealias StatusHandler = @Sendable (TailnetStatus) -> Void
    typealias LogHandler = @Sendable (AppLogEntry.Level, String) -> Void

    struct Timing: Sendable {
        /// How often the start asks Serve whether the mount is there yet.
        var confirmInterval: Duration = .milliseconds(250)
        /// How long the start waits for the mount before it gives up.
        var confirmLimit: Duration = .seconds(10)
        /// How often a running address is checked against Serve's status.
        var checkInterval: Duration = .seconds(60)
        /// How long after a failed start check the next one runs.
        var retryInterval: Duration = .seconds(30)
        /// The longest wait before a lost address is started again.
        var longestBackoff: Duration = .seconds(60)
        /// How long the serve process has to stop before it is killed.
        var stopGrace: TimeInterval = 2
    }

    private let locateCommand: @Sendable () -> String?
    private let command: Command
    private let childRecord: HelperChildRecord?
    /// The app's own executable, which can run as a `HelperTether`. Nil in
    /// tests, where the running executable is not the app.
    private let tetherExecutableURL: URL?
    private let timing: Timing

    private let lock = NSLock()
    /// The latest sharing run, or the stop of it while that is finishing.
    /// Each `activate` cancels and waits for it before starting its own.
    private var supervisor: Task<Void, Never>?
    /// The serve process and the host it serves, from launch until it stops.
    private var serve: (process: ServeProcess, host: String)?
    private var wakeRequested = false

    init(
        locateCommand: @escaping @Sendable () -> String? = TailnetService.installedCommandPath,
        command: @escaping Command = TailnetService.runCommand,
        childRecord: HelperChildRecord? = nil,
        tetherExecutableURL: URL? = nil,
        timing: Timing = Timing()
    ) {
        self.locateCommand = locateCommand
        self.command = command
        self.childRecord = childRecord
        self.tetherExecutableURL = tetherExecutableURL
        self.timing = timing
    }

    /// Whether the owner may choose this port for the tailnet address. Ports
    /// below 1024 belong to macOS services such as Remote Login.
    static func canUse(_ port: UInt16) -> Bool {
        port >= 1024 && !funnelPorts.contains(port)
    }

    /// Held while `isUsedByAnotherProgram` holds a port, so two checks at the
    /// same moment never take each other for another program.
    private static let portCheckLock = NSLock()

    /// True when a program on this Mac listens on the port on every network
    /// address. Serve would take its tailnet visitors away from it. The check
    /// takes the port for an instant and lets it go.
    static func isUsedByAnotherProgram(_ port: UInt16) -> Bool {
        portCheckLock.lock()
        defer { portCheckLock.unlock() }
        func bindFails<Address>(_ family: Int32, _ address: Address) -> Bool {
            let descriptor = socket(family, SOCK_STREAM, 0)
            guard descriptor >= 0 else { return false }
            defer { close(descriptor) }
            var on: Int32 = 1
            let size = socklen_t(MemoryLayout<Int32>.size)
            // Ignores closed connections and listeners on one address only.
            setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &on, size)
            if family == AF_INET6 {
                setsockopt(descriptor, IPPROTO_IPV6, IPV6_V6ONLY, &on, size)
            }
            let failed = withUnsafeBytes(of: address) { bytes in
                bind(descriptor, bytes.assumingMemoryBound(to: sockaddr.self).baseAddress, socklen_t(bytes.count)) != 0
            }
            return failed && errno == EADDRINUSE
        }
        var anyIPv4 = sockaddr_in()
        anyIPv4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        anyIPv4.sin_family = sa_family_t(AF_INET)
        anyIPv4.sin_port = port.bigEndian
        var anyIPv6 = sockaddr_in6()
        anyIPv6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        anyIPv6.sin6_family = sa_family_t(AF_INET6)
        anyIPv6.sin6_port = port.bigEndian
        return bindFails(AF_INET, anyIPv4) || bindFails(AF_INET6, anyIPv6)
    }

    static func installedCommandPath() -> String? {
        commandPaths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The default `Command`: the exact executable and argv, no shell, an
    /// empty working folder, no input, eight seconds, at most 1 MiB.
    static let runCommand: Command = { executable, arguments in
        guard let result = try? await ProcessRunner(allowsStdoutSpooling: false).run(
            executablePath: executable,
            arguments: arguments,
            timeoutSeconds: 8,
            outputByteLimit: 1024 * 1024,
            environment: commandEnvironment
        ), result.succeeded, !result.truncatedStdout else {
            return nil
        }
        return Data(result.stdout.utf8)
    }

    func isInstalled() -> Bool {
        locateCommand() != nil
    }

    /// `<name>:<port>` while the serve process runs, else nil. The local server
    /// asks on every request, from its own queue, to decide whether a Host
    /// belongs to this Mac.
    func servedHost() -> String? {
        lock.withLock {
            guard let serve, serve.process.isRunning else { return nil }
            return serve.host
        }
    }

    /// Stops a serve process a previous launch left running. True when one
    /// was stopped.
    @discardableResult
    func stopHelperLeftByPreviousLaunch() -> Bool {
        childRecord?.stopLeftover() ?? false
    }

    /// Shares the server on `port` at the tailnet address's `httpsPort` until
    /// `deactivate`. Status and Activity lines arrive through the handlers,
    /// from any thread. Calling it again replaces the earlier sharing once
    /// that has stopped.
    func activate(port: UInt16, httpsPort: UInt16, onStatus: @escaping StatusHandler, onLog: @escaping LogHandler) {
        lock.withLock {
            let previous = supervisor
            previous?.cancel()
            wakeRequested = false
            supervisor = Task.detached { [self] in
                await previous?.value
                await supervise(port: port, httpsPort: httpsPort, report: onStatus, log: onLog)
            }
        }
    }

    /// Stops sharing. The run it stops is the one running now, never a
    /// later one, so a stop that is still finishing can't cancel a new
    /// `activate`. The returned task ends once the serve process has exited,
    /// so a caller can stop the listener after it, never before. Until then
    /// it stands in for the run, and the next `activate` waits for it.
    @discardableResult
    func deactivate() -> Task<Void, Never> {
        lock.withLock {
            let running = supervisor
            running?.cancel()
            let stopped = Task<Void, Never> { await running?.value }
            supervisor = stopped
            return stopped
        }
    }

    /// The stop for a quit: it cannot wait long, so it signals the serve
    /// process and gives it `grace` seconds before killing it. The tether
    /// covers anything this misses.
    func stopForQuit(grace: TimeInterval = 1) {
        let (running, current) = lock.withLock {
            defer {
                supervisor = nil
                serve = nil
            }
            return (supervisor, serve?.process)
        }
        running?.cancel()
        if let current {
            current.stopNow(grace: grace)
            childRecord?.clear()
        }
    }

    /// Ends the wait before the next start check, for Try Again.
    func retryNow() {
        lock.withLock { wakeRequested = true }
    }

    // MARK: Supervision

    /// Starts sharing, keeps it up, and starts it again when it stops
    /// working, until cancelled. A failed start check is retried every
    /// `retryInterval`; a lost address after a backoff that doubles to
    /// `longestBackoff`. Always ends with the serve process stopped.
    private func supervise(port: UInt16, httpsPort: UInt16, report: StatusHandler, log: LogHandler) async {
        let target = "http://127.0.0.1:\(port)"
        var losses = 0
        var problem: TailnetProblem?
        supervising: while !Task.isCancelled {
            // While a problem lasts, the status keeps naming it between checks.
            if problem == nil {
                report(losses == 0 ? .starting : .reconnecting(attempt: losses))
            }
            let started = await start(target: target, httpsPort: httpsPort)
            guard !Task.isCancelled else { break supervising }
            switch started {
            case .failure(let found):
                report(.unavailable(found))
                if found != problem {
                    log(.warning, "Sharing on your tailnet can't start: \(found.message)")
                    problem = found
                }
                losses = 0
                await pause(timing.retryInterval)
            case .success(let running):
                problem = nil
                report(.running(running.url))
                log(.info, "MacRemote is on your tailnet at \(running.url.absoluteString).")
                let since = ContinuousClock.now
                let lost = await watch(running, target: target)
                await stopServe()
                guard let lost, !Task.isCancelled else { break supervising }
                // A run that lasted a while starts the backoff over.
                losses = ContinuousClock.now - since >= timing.checkInterval ? 1 : losses + 1
                log(.warning, "\(lost) Reconnecting to your tailnet.")
                report(.reconnecting(attempt: losses))
                await pause(backoff(after: losses))
            }
        }
        await stopServe()
    }

    private struct RunningServe {
        let process: ServeProcess
        let host: String
        let httpsPort: UInt16
        let url: URL
    }

    /// One start: check Tailscale, refuse a port in use, launch the serve
    /// process, and wait until Serve's status shows the mount. Any failure
    /// leaves nothing running.
    private func start(target: String, httpsPort: UInt16) async -> Result<RunningServe, TailnetProblem> {
        guard let executable = locateCommand() else {
            return .failure(.notInstalled)
        }
        guard let statusData = await command(executable, ["status", "--json"]) else {
            return .failure(.notConnected)
        }
        let name: String
        switch TailscaleAnswer.node(fromStatus: statusData) {
        case .failure(let problem): return .failure(problem)
        case .success(let found): name = found
        }
        let host = "\(name):\(httpsPort)"
        guard let url = URL(string: "https://\(host)/mcp") else {
            return .failure(.unreadableAnswer)
        }
        guard let serveStatus = await command(executable, ["serve", "status", "--json"]),
              let state = TailscaleAnswer.servePort(httpsPort, host: host, fromServeStatus: serveStatus) else {
            return .failure(.unreadableAnswer)
        }
        switch state {
        case .funnel:
            return .failure(.funnelOn(httpsPort))
        case .free where !Self.isUsedByAnotherProgram(httpsPort):
            break
        case .free, .used, .proxying:
            return .failure(.portInUse(httpsPort, nextFree: Self.nextFreePort(after: httpsPort, serveStatus: serveStatus)))
        }
        guard !Task.isCancelled else { return .failure(.didNotStart(detail: nil)) }

        let process: ServeProcess
        do {
            process = try ServeProcess(
                executable: executable,
                arguments: ["serve", "--https=\(httpsPort)", target]
            )
        } catch {
            return .failure(.didNotStart(detail: error.localizedDescription))
        }
        childRecord?.save(pid: process.pid, executablePath: executable)
        if let tetherExecutableURL {
            process.tether = HelperTether.attach(
                executable: tetherExecutableURL,
                helperPID: process.pid,
                helperPath: HelperChildRecord.executablePath(ofProcess: process.pid) ?? executable
            )
        }
        lock.withLock { serve = (process, host) }

        let deadline = ContinuousClock.now + timing.confirmLimit
        while !Task.isCancelled {
            guard process.isRunning else {
                await stopServe()
                return .failure(TailscaleAnswer.startProblem(fromServeOutput: process.output, port: httpsPort))
            }
            let state = await serveState(executable: executable, host: host, httpsPort: httpsPort)
            if state == .funnel {
                await stopServe()
                return .failure(.funnelOn(httpsPort))
            }
            if let state, TailscaleAnswer.isServing(state, target: target) {
                return .success(RunningServe(process: process, host: host, httpsPort: httpsPort, url: url))
            }
            guard ContinuousClock.now < deadline else {
                await stopServe()
                return .failure(TailscaleAnswer.startProblem(fromServeOutput: process.output, port: httpsPort))
            }
            try? await Task.sleep(for: timing.confirmInterval)
        }
        await stopServe()
        return .failure(.didNotStart(detail: nil))
    }

    private func serveState(executable: String, host: String, httpsPort: UInt16) async -> ServePortState? {
        guard let data = await command(executable, ["serve", "status", "--json"]) else { return nil }
        return TailscaleAnswer.servePort(httpsPort, host: host, fromServeStatus: data)
    }

    /// The first of the next 100 ports that the owner may choose and nothing
    /// on this Mac uses.
    private static func nextFreePort(after port: UInt16, serveStatus: Data) -> UInt16? {
        (1...100).lazy
            .compactMap { UInt16(exactly: Int(port) + $0) }
            .first {
                canUse($0)
                    && TailscaleAnswer.servePort($0, host: "", fromServeStatus: serveStatus) == .free
                    && !isUsedByAnotherProgram($0)
            }
    }

    /// Waits while the address works. Returns why it stopped working, or nil
    /// when cancelled.
    private func watch(_ running: RunningServe, target: String) async -> String? {
        let executable = locateCommand()
        var lastCheck = ContinuousClock.now
        while !Task.isCancelled {
            guard running.process.isRunning else {
                return "Tailscale Serve stopped."
            }
            if ContinuousClock.now - lastCheck >= timing.checkInterval {
                lastCheck = .now
                if let executable, let lost = await periodicLoss(of: running, executable: executable, target: target) {
                    return lost
                }
            }
            try? await Task.sleep(for: min(.milliseconds(500), timing.checkInterval))
        }
        return nil
    }

    /// What the once-a-minute check finds wrong with a running address, or
    /// nil. An answer that can't be read proves nothing, so it never counts:
    /// only a changed name, a node that is no longer ready, or a readable
    /// serve status without the mount (gone, or with Funnel on) is a loss.
    private func periodicLoss(of running: RunningServe, executable: String, target: String) async -> String? {
        if let data = await command(executable, ["status", "--json"]) {
            switch TailscaleAnswer.node(fromStatus: data) {
            case .success(let name) where "\(name):\(running.httpsPort)" != running.host:
                return "This Mac's tailnet name changed."
            case .failure(let problem) where problem != .unreadableAnswer:
                return problem.message
            default:
                break
            }
        }
        if let state = await serveState(executable: executable, host: running.host, httpsPort: running.httpsPort),
           !TailscaleAnswer.isServing(state, target: target) {
            return "The tailnet address went away."
        }
        return nil
    }

    /// Stops the serve process, waits for it to exit, and forgets it.
    private func stopServe() async {
        guard let current = lock.withLock({ () -> ServeProcess? in
            defer { serve = nil }
            return serve?.process
        }) else {
            return
        }
        await current.stop(grace: timing.stopGrace)
        childRecord?.clear()
    }

    /// Waits `duration`, or less when cancelled or when Try Again asks.
    private func pause(_ duration: Duration) async {
        let deadline = ContinuousClock.now + duration
        while !Task.isCancelled, ContinuousClock.now < deadline {
            let woken = lock.withLock {
                defer { wakeRequested = false }
                return wakeRequested
            }
            if woken { return }
            try? await Task.sleep(for: min(.milliseconds(250), deadline - ContinuousClock.now))
        }
    }

    private func backoff(after losses: Int) -> Duration {
        let seconds = 1 << min(max(losses - 1, 0), 6)
        return min(.seconds(seconds), timing.longestBackoff)
    }
}

// MARK: - The serve process

/// One running `tailscale serve`, what it printed, and a way to wait for its
/// exit. Its output is read with `read(2)` and only the start is kept: it
/// says why a start failed (a port in use, Serve not turned on).
private final class ServeProcess: @unchecked Sendable {
    private static let outputLimit = 16 * 1024

    private let process = Process()
    private let queue = DispatchQueue(label: "com.macremote.tailnet-serve")
    private let lock = NSLock()
    private var printed = Data()
    private var exited = false
    private var exitWaiters: [CheckedContinuation<Void, Never>] = []
    /// The tether watching this process. Kept so it is collected when it exits.
    var tether: Process?

    init(executable: String, arguments: [String]) throws {
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = TailnetService.commandEnvironment
        process.currentDirectoryURL = ProcessRunner.emptyWorkingDirectory()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe

        let descriptor = pipe.fileHandleForReading.fileDescriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        // Reads once. False at the end of the output. Runs on `queue` only.
        let readOnce: @Sendable () -> Bool = { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = read(descriptor, &buffer, buffer.count)
            guard count > 0 else { return false }
            self?.keep(buffer[..<count])
            return true
        }
        source.setEventHandler {
            if !readOnce() {
                source.cancel()
            }
        }
        source.setCancelHandler { [pipe] in
            try? pipe.fileHandleForReading.close()
        }
        process.terminationHandler = { [weak self, queue] _ in
            // The last lines say why it stopped and can still be unread.
            queue.sync {
                guard !source.isCancelled else { return }
                var pending = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                while poll(&pending, 1, 0) > 0, pending.revents & Int16(POLLIN) != 0, readOnce() {}
                source.cancel()
            }
            self?.markExited()
        }

        do {
            try process.run()
        } catch {
            // A dispatch source must run before it is released.
            source.resume()
            source.cancel()
            throw error
        }
        source.resume()
    }

    var pid: Int32 { process.processIdentifier }

    var isRunning: Bool {
        lock.withLock { !exited }
    }

    var output: String {
        lock.withLock { String(decoding: printed, as: UTF8.self) }
    }

    /// Asks the process to stop, kills it after `grace` seconds, and returns
    /// once it has exited. Cancelling the caller does not cut the wait short.
    func stop(grace: TimeInterval) async {
        if process.isRunning {
            process.terminate()
            let pid = pid
            DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [process] in
                if process.isRunning {
                    kill(pid, SIGKILL)
                }
            }
        }
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let done = lock.withLock {
                if exited { return true }
                exitWaiters.append(waiter)
                return false
            }
            if done { waiter.resume() }
        }
    }

    /// The same stop without waiting for the exit, for a quit.
    func stopNow(grace: TimeInterval) {
        guard process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(grace)
        while process.isRunning, Date() < deadline {
            usleep(20_000)
        }
        if process.isRunning {
            kill(pid, SIGKILL)
        }
    }

    private func keep(_ bytes: ArraySlice<UInt8>) {
        lock.withLock {
            let room = Self.outputLimit - printed.count
            if room > 0 {
                printed.append(contentsOf: bytes.prefix(room))
            }
        }
    }

    private func markExited() {
        let waiters = lock.withLock {
            exited = true
            defer { exitWaiters = [] }
            return exitWaiters
        }
        for waiter in waiters {
            waiter.resume()
        }
    }
}
