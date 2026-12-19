import Foundation

struct ToolExecutionOutcome: Sendable, Equatable {
    let toolID: String
    let toolName: String
    let exitCode: Int32
    let stdout: String
    let stderr: String
    let duration: TimeInterval
    let timedOut: Bool
    let truncatedStdout: Bool
    let truncatedStderr: Bool
    let stdoutSpool: ProcessOutputSpool?
    let stdoutBytesAreValidUTF8: Bool
    let stdoutPreservationError: String?
    let upstreamMCPResult: MCPBridgeUpstreamResultContext?
    /// Set when a signal killed the tool; see `CommandRunResult`.
    let terminationSignal: Int32?
    /// The tool's MCP server answered that the owner has to sign in, so its
    /// page can offer that.
    let needsSignIn: Bool

    init(
        toolID: String,
        toolName: String,
        exitCode: Int32,
        stdout: String,
        stderr: String,
        duration: TimeInterval,
        timedOut: Bool,
        truncatedStdout: Bool,
        truncatedStderr: Bool,
        stdoutSpool: ProcessOutputSpool? = nil,
        stdoutBytesAreValidUTF8: Bool = true,
        stdoutPreservationError: String? = nil,
        upstreamMCPResult: MCPBridgeUpstreamResultContext? = nil,
        terminationSignal: Int32? = nil,
        needsSignIn: Bool = false
    ) {
        self.toolID = toolID
        self.toolName = toolName
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.duration = duration
        self.timedOut = timedOut
        self.truncatedStdout = truncatedStdout
        self.truncatedStderr = truncatedStderr
        self.stdoutSpool = stdoutSpool
        self.stdoutBytesAreValidUTF8 = stdoutBytesAreValidUTF8
        self.stdoutPreservationError = stdoutPreservationError
        self.upstreamMCPResult = upstreamMCPResult
        self.terminationSignal = terminationSignal
        self.needsSignIn = needsSignIn
    }

    var succeeded: Bool {
        exitCode == 0 && !timedOut
    }

    var outputByteCount: Int {
        stdoutSpool?.sizeBytes ?? stdout.utf8.count
    }
}

protocol ToolExecuting: Sendable {
    /// Checks a call the way `execute` will, without running anything. The
    /// server calls this before asking the owner to approve, so the owner is
    /// never prompted for a call that cannot run.
    func validate(toolID: String, parameters: [String: ToolArgumentValue]) throws
    func execute(toolID: String, parameters: [String: ToolArgumentValue]) async throws -> ToolExecutionOutcome
    func execute(
        toolID: String,
        parameters: [String: ToolArgumentValue],
        expectedSecurityFingerprint: String?
    ) async throws -> ToolExecutionOutcome
    /// Where an Upload File call would save its file: the real path its
    /// `path` resolves to now (SPEC D83). The upload keeps it, so the call's
    /// second half saves there or nowhere. Nil for every other call.
    func uploadDestination(toolID: String, parameters: [String: ToolArgumentValue]) -> String?
}

extension ToolExecuting {
    /// Executors with nothing to check in advance accept every call.
    func validate(toolID _: String, parameters _: [String: ToolArgumentValue]) throws {}

    /// Executors without native tools save no uploads.
    func uploadDestination(toolID _: String, parameters _: [String: ToolArgumentValue]) -> String? { nil }

    /// Test/dedicated executors that do not own a mutable catalog may use the
    /// original execution requirement. Production catalog runtimes override
    /// this witness and enforce the expected fingerprint atomically.
    func execute(
        toolID: String,
        parameters: [String: ToolArgumentValue],
        expectedSecurityFingerprint _: String?
    ) async throws -> ToolExecutionOutcome {
        try await execute(toolID: toolID, parameters: parameters)
    }
}

struct ConfiguredToolExecutor: ToolExecuting {
    let toolsByID: [String: ToolDefinition]
    private let ambiguousToolIDs: Set<String>
    let environment: [String: String]
    private let runner: any ProcessRunning
    private let mcpBridgeClient = MCPHTTPBridgeClient()
    private let mcpStdioBridgeClient: MCPStdioBridgeClient
    private let nativeToolExecutor: NativeToolExecutor
    private let fileTransferPolicy: FileTransferPathPolicy

    init(
        tools: [ToolDefinition],
        environment: [String: String],
        artifactStore: ArtifactStore = ArtifactStore(),
        runner: any ProcessRunning = ProcessRunner(),
        fileTransferPolicy: FileTransferPathPolicy = FileTransferPathPolicy(),
        skills: SkillToolContext? = nil
    ) {
        let groupedTools = Dictionary(grouping: tools, by: \.id)
        toolsByID = groupedTools.compactMapValues { matchingTools in
            matchingTools.count == 1 ? matchingTools[0] : nil
        }
        ambiguousToolIDs = Set(groupedTools.compactMap { id, matchingTools in
            matchingTools.count > 1 ? id : nil
        })
        self.environment = environment
        self.runner = runner
        self.mcpStdioBridgeClient = MCPStdioBridgeClient(environment: environment)
        self.nativeToolExecutor = NativeToolExecutor(pathPolicy: fileTransferPolicy, artifactStore: artifactStore, skills: skills)
        self.fileTransferPolicy = fileTransferPolicy
    }

    /// A tool that runs without asking may only be pointed at files inside the
    /// folders the owner allowed. Tools that ask are not checked here: the
    /// owner sees the path on the approval card and decides.
    ///
    /// A bridged tool is checked too, because its server, not the owner, chose
    /// its read-only label. Its arguments are JSON the server reads as it
    /// likes, so every string at any depth counts, trimmed as a server might
    /// trim it. Only text of several lines, such as a note's body, is left
    /// alone. A relative path is the server's own business: a stdio server
    /// starts in an empty folder (`ProcessRunner.emptyWorkingDirectory`), so
    /// one names nothing unless it climbs out with `..`, which is refused.
    ///
    /// A server on another computer can't read this Mac's files, so a path in
    /// its arguments is its own business and is not judged.
    private func requireReachablePaths(for tool: ToolDefinition, parameters: [String: ToolArgumentValue]) throws {
        guard !tool.asksBeforeRunning, tool.mcpBridgeRemoteHost == nil else { return }
        let bridged = tool.backend == .mcpHTTPBridge || tool.backend == .mcpStdioBridge
        // A process tool's `stdin` is fed to the program, never named on its
        // command line.
        for (name, value) in parameters where bridged || name != "stdin" {
            for text in Self.strings(in: value) {
                let candidate = bridged ? text.trimmingCharacters(in: .whitespacesAndNewlines) : text
                if bridged, candidate.contains(where: \.isNewline) { continue }
                do {
                    try fileTransferPolicy.requireReachable(pathLikeValue: candidate, refusingURLs: !bridged)
                } catch FileTransferPathPolicy.PathError.holdsProtectedFolder {
                    throw ToolValidationError.constraintViolation(
                        "\(tool.name) runs without asking, so \"\(name)\" can't name a folder that holds protected "
                            + "locations, such as ~/.ssh or ~/Library/Keychains: the tool could read inside them. "
                            + "Name a folder inside it instead."
                    )
                } catch FileTransferPathPolicy.PathError.urlOrProtocol {
                    throw ToolValidationError.constraintViolation(
                        "\(tool.name) runs without asking, so \"\(name)\" can't hold a URL or a path behind a protocol "
                            + "name (\"://\", \"concat:/…\"): the program could fetch or open something the owner did "
                            + "not allow. The owner can set this tool to ask first to allow it."
                    )
                } catch FileTransferPathPolicy.PathError.protectedLocation {
                    throw ToolValidationError.constraintViolation(
                        "\(tool.name) runs without asking, so \"\(name)\" can't name a protected location, such as "
                            + "~/.ssh, ~/Library/Keychains, or MacRemote's own data."
                    )
                } catch {
                    throw ToolValidationError.constraintViolation(
                        "\(tool.name) runs without asking, so \"\(name)\" can only name files in the folders the owner allowed: "
                            + "\(fileTransferPolicy.allowedFoldersDescription). Paths with \"..\" or a variable such as $HOME are not accepted. "
                            + "The owner can add folders in MacRemote Settings."
                    )
                }
            }
        }
    }

    /// Every string in an argument, keys included, at any depth.
    private static func strings(in value: ToolArgumentValue) -> [String] {
        switch value {
        case .string(let text): [text]
        case .stringArray(let items): items
        case .json(let json): strings(in: json)
        }
    }

    private static func strings(in json: JSONValue) -> [String] {
        switch json {
        case .string(let text): [text]
        case .array(let items): items.flatMap(strings(in:))
        case .object(let fields): fields.flatMap { [$0.key] + strings(in: $0.value) }
        case .number, .bool, .null: []
        }
    }

    /// jq runs a program passed as an argument, and the program can load any
    /// file by name: `import "auth" as $d {search: "~/.codex"}` reads
    /// ~/.codex/auth.json, and no value looks like a path. A jq tool that runs
    /// without asking refuses a value that mentions module loading, even as a
    /// key name: jq's grammar is too rich to tell the two apart safely. A value
    /// that starts with `/` is a path, never a jq program.
    private static let jqExecutableNames: Set<String> = ["jq", "gojq", "jaq"]
    private static let jqModuleLoading = #"(?<![A-Za-z_])(import|include|modulemeta)(?![A-Za-z0-9_])"#

    private func requireNoJQModuleLoading(for tool: ToolDefinition, parameters: [String: ToolArgumentValue]) throws {
        guard !tool.asksBeforeRunning,
              Self.jqExecutableNames.contains((tool.executablePath as NSString).lastPathComponent.lowercased()) else {
            return
        }
        for (name, value) in parameters where name != "stdin" {
            for text in Self.strings(in: value)
            where !text.hasPrefix("/") && text.range(of: Self.jqModuleLoading, options: .regularExpression) != nil {
                throw ToolValidationError.constraintViolation(
                    "\(tool.name) runs without asking, so \"\(name)\" can't use import, include, or modulemeta, "
                        + "which load files by name. A filter that only mentions one of those words, for example "
                        + "as a key, is refused too. The owner can set this tool to ask first to allow it."
                )
            }
        }
    }

    /// ffmpeg's programs read `name:rest` as a protocol even without slashes
    /// (`http:host/file`, `tcp:host:port`), where every other value passes
    /// for a relative file name. One that runs without asking refuses a value
    /// that starts that way. Checked by name, like jq.
    private static let mediaExecutableNames: Set<String> = ["ffprobe", "ffmpeg", "ffplay"]

    private func requireNoMediaProtocols(for tool: ToolDefinition, parameters: [String: ToolArgumentValue]) throws {
        guard !tool.asksBeforeRunning,
              Self.mediaExecutableNames.contains((tool.executablePath as NSString).lastPathComponent.lowercased()) else {
            return
        }
        for (name, value) in parameters where name != "stdin" {
            for text in Self.strings(in: value)
            where text.range(of: #"^[A-Za-z][A-Za-z0-9+.,-]*:"#, options: .regularExpression) != nil
                && !text.lowercased().hasPrefix("file:") {
                throw ToolValidationError.constraintViolation(
                    "\(tool.name) runs without asking, so \"\(name)\" can't start with a protocol name such as "
                        + "\"http:\" or \"concat:\". Pass the file's absolute path. The owner can set this tool to "
                        + "ask first to allow it."
                )
            }
        }
    }

    func validate(toolID: String, parameters: [String: ToolArgumentValue]) throws {
        // Unknown and duplicate IDs are reported by `execute`.
        guard let tool = toolsByID[toolID] else { return }
        switch tool.backend {
        case .mcpHTTPBridge, .mcpStdioBridge:
            // The upstream server owns its own argument rules, except where
            // a tool that runs without asking may reach.
            try requireReachablePaths(for: tool, parameters: parameters)
        case .native:
            try ToolArgumentResolver.validateNativeArguments(for: tool, parameters: parameters)
            try nativeToolExecutor.validatePaths(in: parameters)
            try nativeToolExecutor.validateEdit(of: tool, parameters: parameters)
            try nativeToolExecutor.validateUpload(of: tool, parameters: parameters)
            try nativeToolExecutor.validateSkillsCall(of: tool, parameters: parameters)
        case .process:
            let arguments = try ToolArgumentResolver.arguments(for: tool, parameters: parameters)
            try FirstPartyFlexibleCommandPolicy.validate(tool: tool, arguments: arguments)
            try requireReachablePaths(for: tool, parameters: parameters)
            try requireNoJQModuleLoading(for: tool, parameters: parameters)
            try requireNoMediaProtocols(for: tool, parameters: parameters)
        }
    }

    func uploadDestination(toolID: String, parameters: [String: ToolArgumentValue]) -> String? {
        guard toolsByID[toolID]?.nativeToolID == .fsUploadFile else { return nil }
        return nativeToolExecutor.uploadDestination(parameters)
    }

    func execute(toolID: String, parameters: [String: ToolArgumentValue] = [:]) async throws -> ToolExecutionOutcome {
        if ambiguousToolIDs.contains(toolID) {
            throw ToolIdentifierError.duplicate(toolID)
        }
        guard let tool = toolsByID[toolID] else {
            throw ToolValidationError.unknownTool(toolID)
        }

        if tool.backend == .mcpHTTPBridge {
            return try await mcpBridgeClient.call(tool: tool, parameters: parameters)
        }
        if tool.backend == .mcpStdioBridge {
            return try await mcpStdioBridgeClient.call(tool: tool, parameters: parameters)
        }
        if tool.backend == .native {
            try ToolArgumentResolver.validateNativeArguments(for: tool, parameters: parameters)
            return try await nativeToolExecutor.execute(
                tool: tool,
                parameters: parameters,
                timeoutSeconds: tool.timeoutSeconds
            )
        }

        do {
            let arguments = try ToolArgumentResolver.arguments(for: tool, parameters: parameters)
            try FirstPartyFlexibleCommandPolicy.validate(tool: tool, arguments: arguments)
            try requireReachablePaths(for: tool, parameters: parameters)
            try requireNoJQModuleLoading(for: tool, parameters: parameters)
            try requireNoMediaProtocols(for: tool, parameters: parameters)
            let standardInput = parameters["stdin"]?.stringValue
            if let suffix = tool.processInvocation?.preflightSuffix {
                let removed = Set(tool.processInvocation?.preflightRemovingArguments ?? [])
                let preflightArguments = arguments.filter { !removed.contains($0) } + suffix
                let preflight = try await runner.run(
                    executablePath: tool.executablePath,
                    arguments: preflightArguments,
                    timeoutSeconds: tool.timeoutSeconds,
                    outputByteLimit: tool.outputByteLimit,
                    environment: environment,
                    standardInput: standardInput
                )
                if preflight.exitCode != 0 || preflight.timedOut {
                    return ToolExecutionOutcome(
                        toolID: toolID,
                        toolName: tool.name,
                        exitCode: preflight.exitCode,
                        stdout: preflight.stdout,
                        stderr: "Preflight failed; the requested change was not applied.\n\(preflight.stderr)",
                        duration: preflight.duration,
                        timedOut: preflight.timedOut,
                        truncatedStdout: preflight.truncatedStdout,
                        truncatedStderr: preflight.truncatedStderr,
                        stdoutSpool: preflight.stdoutSpool,
                        stdoutBytesAreValidUTF8: preflight.stdoutBytesAreValidUTF8,
                        stdoutPreservationError: preflight.stdoutPreservationError,
                        terminationSignal: preflight.terminationSignal
                    )
                }
            }
            let result = try await runner.run(
                executablePath: tool.executablePath,
                arguments: arguments,
                timeoutSeconds: tool.timeoutSeconds,
                outputByteLimit: tool.outputByteLimit,
                environment: environment,
                standardInput: standardInput
            )

            return ToolExecutionOutcome(
                toolID: toolID,
                toolName: tool.name,
                exitCode: result.exitCode,
                stdout: result.stdout,
                stderr: result.stderr,
                duration: result.duration,
                timedOut: result.timedOut,
                truncatedStdout: result.truncatedStdout,
                truncatedStderr: result.truncatedStderr,
                stdoutSpool: result.stdoutSpool,
                stdoutBytesAreValidUTF8: result.stdoutBytesAreValidUTF8,
                stdoutPreservationError: result.stdoutPreservationError,
                terminationSignal: result.terminationSignal
            )
        } catch ProcessRunnerError.executableUnavailable {
            // Preserve the path internally for registry recovery while the MCP
            // error formatter emits a path-free, user-facing message.
            throw ToolValidationError.executableUnavailable(tool.executablePath)
        }
    }

    func execute(
        toolID: String,
        parameters: [String: ToolArgumentValue],
        expectedSecurityFingerprint: String?
    ) async throws -> ToolExecutionOutcome {
        if ambiguousToolIDs.contains(toolID) {
            throw ToolIdentifierError.duplicate(toolID)
        }
        guard let tool = toolsByID[toolID] else {
            throw ToolValidationError.unknownTool(toolID)
        }
        if let expectedSecurityFingerprint,
           tool.securityFingerprint != expectedSecurityFingerprint {
            throw ToolSecurityFingerprintError.changed
        }
        return try await execute(toolID: toolID, parameters: parameters)
    }
}
