import Foundation
import Testing
@testable import MacRemote

/// D94: MCP servers the owner adds in MacRemote, kept in its own
/// `mcp-servers.json` and read by the scanner like any other config.
@Suite("Servers added in MacRemote")
struct AddedMCPServersTests {
    // MARK: The list file

    @Test("Adding and removing a server keeps every other entry and key, in an owner-only file")
    func addAndRemoveKeepOtherEntries() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let list = AddedMCPServers(homeDirectory: home)
        try FileManager.default.createDirectory(at: list.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"Other":{"command":"other","custom":1}},"note":"keep"}"#.utf8).write(to: list.fileURL)

        try list.add(name: "Memory", server: .command(["npx", "-y", "server memory"], environment: ["TOKEN": "s3cret"]))

        let added = try readJSON(list.fileURL)
        let servers = try #require(added["mcpServers"] as? [String: Any])
        let memory = try #require(servers["Memory"] as? [String: Any])
        #expect(memory["command"] as? String == "npx")
        #expect(memory["args"] as? [String] == ["-y", "server memory"])
        #expect(memory["env"] as? [String: String] == ["TOKEN": "s3cret"])
        #expect((servers["Other"] as? [String: Any])?["custom"] as? Int == 1)
        #expect(added["note"] as? String == "keep")
        let mode = try FileManager.default.attributesOfItem(atPath: list.fileURL.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)

        try list.remove(names: ["Memory"])

        let removed = try readJSON(list.fileURL)
        #expect((removed["mcpServers"] as? [String: Any])?.keys.sorted() == ["Other"])
        #expect(removed["note"] as? String == "keep")
        #expect(try list.names() == ["Other"])
    }

    @Test("A name another added server already uses, spelled differently, is refused")
    func duplicateNameIsRefused() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let list = AddedMCPServers(homeDirectory: home)
        try list.add(name: "My Docs", server: .address("http://127.0.0.1:8000/mcp"))

        #expect(throws: AddedMCPServers.Problem.duplicateName("my-docs")) {
            try list.add(name: "my-docs", server: .address("http://127.0.0.1:9000/mcp"))
        }
        #expect(try list.names() == ["My Docs"])
    }

    @Test("The list is never written through a link")
    func linkIsRefused() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let list = AddedMCPServers(homeDirectory: home)
        let elsewhere = home.appendingPathComponent("elsewhere.json")
        let original = Data(#"{"mcpServers":{}}"#.utf8)
        try original.write(to: elsewhere)
        try FileManager.default.createDirectory(at: list.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: list.fileURL, withDestinationURL: elsewhere)

        #expect(throws: AddedMCPServers.Problem.listIsLink) {
            try list.add(name: "Memory", server: .command(["npx"], environment: [:]))
        }
        #expect(try Data(contentsOf: elsewhere) == original)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: list.fileURL.path) == elsewhere.path)
    }

    @Test("A list MacRemote can't read is left as it is")
    func unreadableListIsLeftAlone() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let list = AddedMCPServers(homeDirectory: home)
        try FileManager.default.createDirectory(at: list.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data(#"{"mcpServers": {"Hand Edited": {"command": "x"}}, // a comment"#.utf8)
        try original.write(to: list.fileURL)

        #expect(throws: AddedMCPServers.Problem.listUnreadable) {
            try list.add(name: "Memory", server: .command(["npx"], environment: [:]))
        }
        #expect(try Data(contentsOf: list.fileURL) == original)
    }

    // MARK: Reading the owner's input

    @Test("A pasted command splits into the exact items that run", arguments: [
        (#"npx -y @modelcontextprotocol/server-filesystem /Users/me/Documents"#,
         ["npx", "-y", "@modelcontextprotocol/server-filesystem", "/Users/me/Documents"]),
        (#"python3   '/path with spaces/server.py'  --flag"#, ["python3", "/path with spaces/server.py", "--flag"]),
        (#"node "say \"hi\" C:\dir" a\ b"#, ["node", #"say "hi" C:\dir"#, "a b"]),
        (#"server '' "$HOME" ~/notes *"#, ["server", "", "$HOME", "~/notes", "*"]),
        ("uvx \\\n  mcp-server-time", ["uvx", "mcp-server-time"]),
    ])
    func commandSplits(line: String, items: [String]) throws {
        #expect(try AddedMCPServers.commandItems(from: line) == items)
    }

    @Test("A command that can't be read exactly is refused", arguments: [
        (#"npx "unclosed"#, AddedMCPServers.Problem.unclosedQuote),
        (#"npx 'unclosed"#, AddedMCPServers.Problem.unclosedQuote),
        (#"npx ends\"#, AddedMCPServers.Problem.endsWithBackslash),
        (#"bin/server --stdio"#, AddedMCPServers.Problem.executableNotNameOrPath),
    ])
    func commandIsRefused(line: String, problem: AddedMCPServers.Problem) {
        #expect(throws: problem) { try AddedMCPServers.commandItems(from: line) }
    }

    @Test("Only an address on this Mac is accepted")
    func addressMustBeOnThisMac() throws {
        for address in ["http://127.0.0.1:8000/mcp", "http://localhost:3000/mcp", "https://[::1]:8443/mcp"] {
            #expect(try AddedMCPServers.address(from: address) == address)
        }
        #expect(throws: AddedMCPServers.Problem.addressNotOnThisMac("127.0.0.1.example.com")) {
            try AddedMCPServers.address(from: "https://127.0.0.1.example.com/mcp")
        }
        #expect(throws: AddedMCPServers.Problem.addressNotOnThisMac("mcp.example.com")) {
            try AddedMCPServers.address(from: "https://mcp.example.com/mcp")
        }
        #expect(throws: AddedMCPServers.Problem.addressNotWeb) {
            try AddedMCPServers.address(from: "ftp://127.0.0.1/mcp")
        }
    }

    // MARK: Scanning

    @Test("A scan reads the list as Added by You, with the exact command and an environment kept in the file")
    func scanReadsTheList() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let list = AddedMCPServers(homeDirectory: home)
        try list.add(name: "Notes", server: .command(["/usr/bin/false", "--root", "/a folder"], environment: ["NOTES_TOKEN": "s3cret"]))
        try list.add(name: "Docs", server: .address("http://[::1]:8000/mcp"))

        let scanner = LocalMCPScanner(homeDirectory: home, executablePath: { _ in nil })
        let candidates = await scanner.scan(includeRemote: false, probe: false, includeRuntimeSources: false)

        let notes = try #require(candidates.first { $0.displayName == "Notes" })
        #expect(notes.id == "macremote.notes")
        #expect(notes.isInAddedServerList)
        #expect(notes.bridgeable)
        #expect(notes.command == "/usr/bin/false")
        #expect(notes.args == ["--root", "/a folder"])
        let token = try #require(notes.environment.first)
        #expect(token.name == "NOTES_TOKEN")
        #expect(token.value == nil)
        #expect(token.valueSource?.kind == .jsonFile)
        #expect(token.valueSource?.filePath == list.fileURL.path)
        #expect(token.valueSource?.keyPath == ["mcpServers", "Notes", "env", "NOTES_TOKEN"])

        let docs = try #require(candidates.first { $0.displayName == "Docs" })
        #expect(docs.isInAddedServerList)
        #expect(docs.transport == .http)
        #expect(docs.isLocal)
        #expect(docs.url == "http://[::1]:8000/mcp")
    }

    // MARK: Adding, owning, and removing

    @MainActor
    @Test("Add Server imports the server's tools, keeping its environment out of tools.json")
    func addImportsTheServer() async throws {
        let context = try AddedServersContext()
        defer { context.tearDown() }
        let server = try context.installMockServer(expectingToken: "s3cret")

        #expect(context.model.addMCPServer(
            name: "Notes",
            server: .command([server.path, "--stdio"], environment: ["NOTES_TOKEN": "s3cret"])
        ) == nil)

        #expect(await eventually { context.model.tools.contains { $0.id == "notes_echo" } })
        let tool = try #require(context.model.tools.first { $0.id == "notes_echo" })
        let bridge = try #require(tool.mcpStdioBridge)
        #expect(bridge.command == server.path)
        #expect(bridge.args == ["--stdio"])
        #expect(bridge.discoveryOwners?.map(\.source) == [AddedMCPServers.source])
        #expect(bridge.environment.first?.valueSource?.kind == .jsonFile)
        #expect(context.model.addedMCPServerCandidateID == "macremote.notes")
        let stored = try String(contentsOf: context.storeURL, encoding: .utf8)
        #expect(stored.contains("notes_echo"))
        #expect(!stored.contains("s3cret"))
    }

    @MainActor
    @Test("A server in MacRemote's list keeps its tools when another app drops it, and loses them when removed here")
    func addedServerOwnsItsTools() async throws {
        let context = try AddedServersContext()
        defer { context.tearDown() }
        let claudeConfig = context.home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
        try FileManager.default.createDirectory(at: claudeConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"browser":{"command":"/usr/bin/false"}}}"#.utf8).write(to: claudeConfig)
        try AddedMCPServers(homeDirectory: context.home).add(name: "browser", server: .command(["/usr/bin/false"], environment: [:]))

        context.model.refreshLocalMCPDiscovery(trigger: .launch)
        #expect(await eventually { context.ownerSources(of: "browser") == ["claude_desktop", "macremote"] })
        let candidate = try #require(context.model.localMCPScanState.candidates.first { $0.displayName == "browser" })
        let tool = importedTool(id: "browser_echo", candidate: candidate)
        _ = try context.model.replaceLocalMCPBridgeTools([tool], bridgeIdentity: candidate.bridgeIdentity)

        try FileManager.default.removeItem(at: claudeConfig)
        context.model.refreshLocalMCPDiscovery(trigger: .launch)
        #expect(await eventually { context.ownerSources(of: "browser") == ["macremote"] })
        #expect(context.model.tools.contains { $0.id == tool.id })

        let remaining = try #require(context.model.localMCPScanState.candidates.first { $0.displayName == "browser" })
        #expect(context.model.removeAddedMCPServer(candidateID: remaining.id) == nil)

        #expect(await eventually { !context.model.tools.contains { $0.id == tool.id } })
        #expect(context.model.localMCPScanState.candidates.allSatisfy { $0.displayName != "browser" })
        #expect(try AddedMCPServers(homeDirectory: context.home).names().isEmpty)
    }

    @MainActor
    @Test("Remove Server waits for the running import, so a late import never brings its tools back")
    func removalWaitsForTheImport() async throws {
        let context = try AddedServersContext()
        defer { context.tearDown() }
        let server = try context.installMockServer(expectingToken: "gate")
        // The server holds its tools/list reply until `release` exists.
        let waiting = context.home.appendingPathComponent("waiting")
        let release = context.home.appendingPathComponent("release")
        // No token check: the two rows below then name the same server.
        let script = try String(contentsOf: server, encoding: .utf8)
            .replacingOccurrences(of: "if os.environ.get(\"NOTES_TOKEN\") != \"gate\":\n    sys.exit(3)\n", with: "")
            .replacingOccurrences(of: "import json, os, sys", with: "import json, os, sys, time")
            .replacingOccurrences(of: "elif method == \"tools/list\":", with: """
            elif method == "tools/list":
                    open(\(String(reflecting: waiting.path)), "w").close()
                    while not os.path.exists(\(String(reflecting: release.path))):
                        time.sleep(0.01)
            """)
        try Data(script.utf8).write(to: server)

        #expect(context.model.addMCPServer(name: "Notes", server: .command([server.path], environment: [:])) == nil)
        #expect(await eventually { FileManager.default.fileExists(atPath: waiting.path) })
        let candidate = try #require(context.model.localMCPScanState.candidates.first { $0.displayName == "Notes" })

        #expect(context.model.removeAddedMCPServer(candidateID: candidate.id) == "Wait for the current import to finish, then remove Notes.")

        // The same command added under a second name is the same server, now
        // shown under that name; removing it waits for the import too.
        #expect(context.model.addMCPServer(name: "Alpha", server: .command([server.path], environment: [:])) == nil)
        #expect(await eventually { context.model.localMCPScanState.candidates.contains { $0.displayName == "Alpha" } })
        let alpha = try #require(context.model.localMCPScanState.candidates.first { $0.displayName == "Alpha" })
        #expect(context.model.removeAddedMCPServer(candidateID: alpha.id) == "Wait for the current import to finish, then remove Alpha.")
        #expect(try AddedMCPServers(homeDirectory: context.home).names().sorted() == ["Alpha", "Notes"])

        try Data().write(to: release)
        #expect(await eventually { context.model.localMCPWorkingServerID == nil })
        #expect(context.model.tools.contains { $0.id == "notes_echo" })

        #expect(context.model.removeAddedMCPServer(candidateID: alpha.id) == nil)
        #expect(await eventually { !context.model.tools.contains { $0.id == "notes_echo" } })
        #expect(try AddedMCPServers(homeDirectory: context.home).names().isEmpty)
    }
}

// MARK: - Helpers

private func makeHome() throws -> URL {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    return home
}

private func readJSON(_ url: URL) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
}

/// Polls until `condition` holds, for up to about ten seconds.
@MainActor
private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<1_000 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

private func importedTool(id: String, candidate: LocalMCPServerCandidate) -> ToolDefinition {
    ToolDefinition(
        id: id,
        name: "\(candidate.displayName): Echo",
        summary: "Imported test tool.",
        executablePath: "",
        argumentPattern: [],
        parameters: [],
        capability: .readOnly,
        timeoutSeconds: 5,
        outputByteLimit: 1_024,
        origin: .userDefined,
        category: .developer,
        backend: .mcpStdioBridge,
        mcpStdioBridge: MCPStdioBridgeConfiguration(
            serverIdentity: candidate.persistedServerIdentity,
            discoverySource: candidate.source,
            discoverySourcePath: candidate.sourcePath,
            discoveryOwners: candidate.configurationOwners,
            serverName: candidate.displayName,
            command: candidate.command ?? "/usr/bin/false",
            args: candidate.args,
            toolName: "echo",
            environment: candidate.environment
        )
    )
}

/// A model over a temporary home and tool store, so nothing touches the
/// real Application Support folder or preferences.
@MainActor
private struct AddedServersContext {
    let root: URL
    let home: URL
    let storeURL: URL
    let suiteName: String
    let model: AppModel

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        storeURL = root.appendingPathComponent("tools.json")
        suiteName = "MacRemoteAddedMCPServersTests.\(UUID().uuidString)"
        let defaults = try #require(TestDefaults.suite(suiteName))
        model = makeTestAppModel(
            userDefaults: defaults,
            toolStore: ToolRegistryStore(fileURL: storeURL),
            localMCPScanner: LocalMCPScanner(homeDirectory: home, executablePath: { _ in nil })
        )
    }

    func tearDown() {
        TestDefaults.suite(suiteName)?.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }

    func ownerSources(of name: String) -> [String] {
        model.localMCPScanState.candidates.first { $0.displayName == name }?
            .configurationOwners.map(\.source).sorted() ?? []
    }

    /// A stdio MCP server with one read-only `echo` tool. It answers only
    /// when started with `NOTES_TOKEN` set to `token`, so a listing proves
    /// the environment reached it from MacRemote's list.
    func installMockServer(expectingToken token: String) throws -> URL {
        let url = home.appendingPathComponent("notes-mcp")
        try Data("""
        #!/usr/bin/env python3
        import json, os, sys
        if os.environ.get("NOTES_TOKEN") != "\(token)":
            sys.exit(3)
        for line in sys.stdin:
            message = json.loads(line)
            if "id" not in message:
                continue
            method = message.get("method")
            if method == "initialize":
                result = {"protocolVersion": "2025-06-18", "serverInfo": {"name": "notes", "version": "1"}, "capabilities": {"tools": {}}}
            elif method == "tools/list":
                result = {"tools": [{"name": "echo", "description": "Echo a value.", "inputSchema": {"type": "object", "properties": {}}, "annotations": {"readOnlyHint": True}}]}
            else:
                print(json.dumps({"jsonrpc": "2.0", "id": message["id"], "error": {"code": -32601, "message": "Method not found"}}), flush=True)
                continue
            print(json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": result}), flush=True)
        """.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }
}
