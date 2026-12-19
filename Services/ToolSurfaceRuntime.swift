import Foundation

final class ToolSurfaceRuntime: ToolExecuting, @unchecked Sendable {
    private let lock = NSLock()
    private let environment: [String: String]
    private let artifactStore: ArtifactStore
    private let mcpBridgeClient: MCPHTTPBridgeClient
    private let mcpStdioBridgeClient: MCPStdioBridgeClient
    private var tools: [ToolDefinition]
    private var preExecutionCheck: (@Sendable (ToolDefinition) async throws -> Void)?
    private var skills: SkillToolContext?
    private var signInRequiredHandler: (@Sendable (ToolDefinition) -> Void)?

    init(
        tools: [ToolDefinition] = [],
        environment: [String: String],
        artifactStore: ArtifactStore = ArtifactStore(),
        mcpBridgeClient: MCPHTTPBridgeClient = MCPHTTPBridgeClient()
    ) {
        self.tools = tools
        self.environment = environment
        self.artifactStore = artifactStore
        self.mcpBridgeClient = mcpBridgeClient
        self.mcpStdioBridgeClient = MCPStdioBridgeClient(environment: environment)
    }

    func update(tools: [ToolDefinition]) {
        lock.lock()
        self.tools = tools
        lock.unlock()
    }

    /// R16 pre-execution revalidation point for remote MCP calls: the owner
    /// installs a check that throws before a tool whose binary identity
    /// changed since add can run.
    func setPreExecutionCheck(_ check: (@Sendable (ToolDefinition) async throws -> Void)?) {
        lock.lock()
        preExecutionCheck = check
        lock.unlock()
    }

    /// Told about each call whose MCP server answered that the owner has to
    /// sign in (SPEC D103), so its page can say so.
    func setSignInRequiredHandler(_ handler: (@Sendable (ToolDefinition) -> Void)?) {
        lock.withLock { signInRequiredHandler = handler }
    }

    /// What the Skills tools read and change (SPEC D90); AppModel installs it.
    func setSkillToolContext(_ context: SkillToolContext?) {
        lock.lock()
        skills = context
        lock.unlock()
    }

    /// The context AppModel installed, for the inspector's Test Tool.
    var skillToolContext: SkillToolContext? { skillsSnapshot() }

    private func skillsSnapshot() -> SkillToolContext? {
        lock.lock()
        defer { lock.unlock() }
        return skills
    }

    private func preExecutionCheckSnapshot() -> (@Sendable (ToolDefinition) async throws -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        return preExecutionCheck
    }

    func toolsSnapshot() -> [ToolDefinition] {
        lock.lock()
        defer { lock.unlock() }
        return tools
    }

    func tool(id: String) -> ToolDefinition? {
        lock.lock()
        defer { lock.unlock() }
        return tools.first { $0.id == id }
    }

    func validate(toolID: String, parameters: [String: ToolArgumentValue]) throws {
        try ConfiguredToolExecutor(
            tools: toolsSnapshot(),
            environment: environment,
            artifactStore: artifactStore,
            skills: skillsSnapshot()
        )
        .validate(toolID: toolID, parameters: parameters)
    }

    func uploadDestination(toolID: String, parameters: [String: ToolArgumentValue]) -> String? {
        ConfiguredToolExecutor(
            tools: toolsSnapshot(),
            environment: environment,
            artifactStore: artifactStore,
            skills: skillsSnapshot()
        )
        .uploadDestination(toolID: toolID, parameters: parameters)
    }

    func execute(toolID: String, parameters: [String: ToolArgumentValue] = [:]) async throws -> ToolExecutionOutcome {
        try await execute(
            toolID: toolID,
            parameters: parameters,
            expectedSecurityFingerprint: nil
        )
    }

    func execute(
        toolID: String,
        parameters: [String: ToolArgumentValue],
        expectedSecurityFingerprint: String?
    ) async throws -> ToolExecutionOutcome {
        let snapshot = toolsSnapshot()
        guard let tool = snapshot.first(where: { $0.id == toolID }) else {
            throw ToolValidationError.unknownTool(toolID)
        }
        if let expectedSecurityFingerprint,
           tool.securityFingerprint != expectedSecurityFingerprint {
            throw ToolSecurityFingerprintError.changed
        }
        if let check = preExecutionCheckSnapshot() {
            try await check(tool)
        }
        if tool.backend == .mcpHTTPBridge {
            let outcome = try await mcpBridgeClient.call(tool: tool, parameters: parameters)
            if outcome.needsSignIn {
                lock.withLock { signInRequiredHandler }?(tool)
            }
            return outcome
        }
        if tool.backend == .mcpStdioBridge {
            return try await mcpStdioBridgeClient.call(tool: tool, parameters: parameters)
        }
        return try await ConfiguredToolExecutor(
            tools: snapshot,
            environment: environment,
            artifactStore: artifactStore,
            skills: skillsSnapshot()
        )
            .execute(
                toolID: toolID,
                parameters: parameters,
                expectedSecurityFingerprint: expectedSecurityFingerprint
            )
    }
}
