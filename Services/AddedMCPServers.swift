import Darwin
import Foundation

/// MacRemote's own list of MCP servers the owner added (D94, D103), kept at
/// `~/Library/Application Support/MacRemote/mcp-servers.json` in the shape
/// Claude Desktop uses:
///
/// ```json
/// {"mcpServers": {
///   "Memory": {"command": "npx", "args": ["-y", "@modelcontextprotocol/server-memory"], "env": {"NAME": "value"}},
///   "Docs": {"type": "http", "url": "http://127.0.0.1:8000/mcp"},
///   "GitHub": {"type": "http", "url": "https://mcp.example.com/mcp", "apiKeyHeader": "Authorization"}
/// }}
/// ```
///
/// `apiKeyHeader` says that a key for this exact address is in the Keychain
/// (`MCPServerAccessStore`) and which header carries it. The key itself is
/// never in this file.
///
/// The scanner reads it like any other config, with source `macremote`, so
/// a row here owns its tools on its own. This type is the only writer: it
/// writes owner-only (0600), never through a link, never over a file it
/// cannot read, and keeps every entry and key it did not add.
struct AddedMCPServers: Sendable {
    /// The discovery source of a server in this list.
    static let source = "macremote"
    static let apiKeyHeaderKey = "apiKeyHeader"

    /// What the owner added: a command MacRemote starts, or an address, on
    /// this Mac or on another computer.
    enum Server: Equatable, Sendable {
        /// The exact items that run; the first is the executable, a name
        /// found the usual way or an absolute path. The environment is
        /// stored only in this file.
        case command([String], environment: [String: String])
        /// `apiKeyHeader` names the header that carries the saved API key.
        case address(String, apiKeyHeader: String? = nil)

        var configEntry: [String: Any] {
            switch self {
            case .command(let items, let environment):
                var entry: [String: Any] = [
                    "command": items.first ?? "",
                    "args": Array(items.dropFirst()),
                ]
                if !environment.isEmpty {
                    entry["env"] = environment
                }
                return entry
            case .address(let url, let apiKeyHeader):
                var entry = ["type": "http", "url": url]
                entry[AddedMCPServers.apiKeyHeaderKey] = apiKeyHeader
                return entry
            }
        }
    }

    /// Why an input or a change was refused, in the words the sheet shows.
    enum Problem: Error, Equatable, LocalizedError {
        case unclosedQuote
        case endsWithBackslash
        case executableNotNameOrPath
        case commandNotFound(String)
        case environmentLine(Int)
        case environmentName(line: Int, name: String)
        case environmentNameRepeated(String)
        case addressNotWeb
        case addressNeedsHTTPS
        case addressHasCredentials
        case addressIsMacRemote
        case duplicateAddress(serverName: String)
        case headerName
        case apiKeyMissing
        case apiKeyHasLineBreak
        case clientIDMissing
        case duplicateName(String)
        case notListed
        case listIsLink
        case listUnreadable

        var errorDescription: String? {
            switch self {
            case .unclosedQuote:
                "A quote is never closed."
            case .endsWithBackslash:
                "The command ends with a backslash."
            case .executableNotNameOrPath:
                "Start with a command name, like npx, or a full path that starts with /."
            case .commandNotFound(let command):
                "MacRemote can't find \(command) on this Mac. Enter its full path instead."
            case .environmentLine(let line):
                "Line \(line) needs the form NAME=value."
            case .environmentName(let line, let name):
                "Line \(line): \(name) isn't a valid name. Use letters, digits, and underscores, and don't start with a digit."
            case .environmentNameRepeated(let name):
                "\(name) is set more than once."
            case .addressNotWeb:
                "Enter an address that starts with http:// or https://."
            case .addressNeedsHTTPS:
                "Use https:// for an address that isn't on this Mac."
            case .addressHasCredentials:
                "Leave the user name and password out of the address."
            case .addressIsMacRemote:
                "This is MacRemote's own address. Enter the address of another server."
            case .duplicateAddress(let name):
                "MacRemote's server list already has this address: it's \(name)."
            case .headerName:
                "Use letters, digits, and hyphens for the header, as in X-API-Key. Names like Host, Cookie, and MCP-Session-Id are taken."
            case .apiKeyMissing:
                "Enter the API key."
            case .apiKeyHasLineBreak:
                "The API key and its prefix must each be on one line."
            case .clientIDMissing:
                "Enter the client ID."
            case .duplicateName(let name):
                "MacRemote's server list already has a server named \(name)."
            case .notListed:
                "MacRemote's server list doesn't have this server anymore."
            case .listIsLink:
                "MacRemote's server list (mcp-servers.json) is a link to another file, so MacRemote won't change it. Replace the link with a file, then try again."
            case .listUnreadable:
                "MacRemote's server list (mcp-servers.json) can't be read, so MacRemote won't change it. Fix or remove the file, then try again."
            }
        }
    }

    let fileURL: URL

    init(homeDirectory: URL) {
        fileURL = MCPConfigLocator.addedServersFile(homeDirectory: homeDirectory)
    }

    /// The names in the list, sorted.
    func names() throws -> [String] {
        ((try load())["mcpServers"] as? [String: Any])?.keys.sorted() ?? []
    }

    /// The name of the listed server at `address`, if there is one. Two rows
    /// there would share one sign-in and one set of tools.
    func serverName(at address: String) throws -> String? {
        Self.serverName(at: address, in: (try load())["mcpServers"] as? [String: Any] ?? [:])
    }

    private static func serverName(at address: String, in servers: [String: Any]) -> String? {
        let account = MCPUpstreamOAuthStore.account(for: address)
        return servers.keys.sorted().first { name in
            ((servers[name] as? [String: Any])?["url"] as? String).map(MCPUpstreamOAuthStore.account(for:)) == account
        }
    }

    /// Adds one server under `name`, which becomes its config key. A name is
    /// taken when another row has the same scanner slug ("My Docs" and
    /// "my-docs" would share a server id).
    func add(name: String, server: Server) throws {
        var object = try load()
        var servers = object["mcpServers"] as? [String: Any] ?? [:]
        let slug = LocalMCPScanner.stableSlug(name)
        guard !servers.keys.contains(where: { LocalMCPScanner.stableSlug($0) == slug }) else {
            throw Problem.duplicateName(name)
        }
        if case .address(let url, _) = server, let listed = Self.serverName(at: url, in: servers) {
            throw Problem.duplicateAddress(serverName: listed)
        }
        servers[name] = server.configEntry
        object["mcpServers"] = servers
        try write(object)
    }

    /// Changes which header carries the saved API key of the server named
    /// `name`; nil when it no longer uses one.
    func setAPIKeyHeader(_ header: String?, named name: String) throws {
        var object = try load()
        guard var servers = object["mcpServers"] as? [String: Any],
              var row = servers[name] as? [String: Any] else {
            throw Problem.notListed
        }
        row[Self.apiKeyHeaderKey] = header
        servers[name] = row
        object["mcpServers"] = servers
        try write(object)
    }

    /// Removes the rows named `names`; every other row and key stays.
    func remove(names: [String]) throws {
        var object = try load()
        guard var servers = object["mcpServers"] as? [String: Any],
              names.contains(where: { servers[$0] != nil }) else {
            throw Problem.notListed
        }
        for name in names {
            servers[name] = nil
        }
        object["mcpServers"] = servers
        try write(object)
    }

    // MARK: Reading the owner's input

    /// Splits a pasted command line into the exact items that run. Single
    /// quotes keep everything; double quotes keep everything but `\"` and
    /// `\\`; outside quotes a backslash keeps the next character, and a
    /// backslash before a line break joins the lines. There is no shell, so
    /// `$NAME`, `~`, and `*` stay as typed.
    static func commandItems(from line: String) throws -> [String] {
        enum Quote { case none, single, double }
        let characters = Array(line)
        var items: [String] = []
        var current = ""
        var hasItem = false
        var quote = Quote.none
        var index = 0
        while index < characters.count {
            let character = characters[index]
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            switch quote {
            case .single:
                if character == "'" { quote = .none } else { current.append(character) }
            case .double:
                if character == "\"" {
                    quote = .none
                } else if character == "\\", let next, next == "\"" || next == "\\" {
                    current.append(next)
                    index += 1
                } else {
                    current.append(character)
                }
            case .none:
                if character.isWhitespace {
                    if hasItem {
                        items.append(current)
                        current = ""
                        hasItem = false
                    }
                } else if character == "'" || character == "\"" {
                    quote = character == "'" ? .single : .double
                    hasItem = true
                } else if character == "\\" {
                    guard let next else { throw Problem.endsWithBackslash }
                    if !next.isNewline {
                        current.append(next)
                        hasItem = true
                    }
                    index += 1
                } else {
                    current.append(character)
                    hasItem = true
                }
            }
            index += 1
        }
        guard quote == .none else { throw Problem.unclosedQuote }
        if hasItem {
            items.append(current)
        }
        if let executable = items.first, !executable.hasPrefix("/"), executable.contains("/") || executable.isEmpty {
            throw Problem.executableNotNameOrPath
        }
        return items
    }

    /// Reads one `NAME=value` per line. Blank lines are skipped; the value is
    /// everything after the first `=`, exactly as typed.
    static func environment(from text: String) throws -> [String: String] {
        var environment: [String: String] = [:]
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (offset, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            guard let separator = line.firstIndex(of: "="), separator != line.startIndex else {
                throw Problem.environmentLine(offset + 1)
            }
            let name = String(line[..<separator])
            guard name.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil else {
                throw Problem.environmentName(line: offset + 1, name: name)
            }
            guard environment[name] == nil else {
                throw Problem.environmentNameRepeated(name)
            }
            environment[name] = String(line[line.index(after: separator)...])
        }
        return environment
    }

    /// An `https://` address, or an `http://` one whose host is this Mac, as
    /// the scanner judges it, so what the sheet accepts is what a scan
    /// imports. `macRemoteAddresses` are the ones MacRemote itself answers at:
    /// its local address, public link, and tailnet address. Adding one would
    /// have MacRemote call itself.
    static func address(from text: String, macRemoteAddresses: [String] = []) throws -> String {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard LocalMCPScanner.looksLikeHTTPURL(address),
              let components = URLComponents(string: address), components.host?.isEmpty == false else {
            throw Problem.addressNotWeb
        }
        guard components.user == nil, components.password == nil else {
            throw Problem.addressHasCredentials
        }
        guard components.scheme?.lowercased() == "https" || LocalMCPScanner.isLoopbackMCPURL(address) else {
            throw Problem.addressNeedsHTTPS
        }
        guard !macRemoteAddresses.compactMap(listener(at:)).contains(where: { $0 == listener(at: address) }) else {
            throw Problem.addressIsMacRemote
        }
        return address
    }

    /// The host and port an address connects to. This Mac's names are one host.
    private static func listener(at address: String) -> String? {
        guard let components = URLComponents(string: address), var host = components.host?.lowercased() else {
            return nil
        }
        // "name." is the same host as "name".
        if host.hasSuffix(".") { host.removeLast() }
        let port = components.port ?? (components.scheme?.lowercased() == "https" ? 443 : 80)
        return "\(LocalMCPScanner.isLoopbackMCPURL(address) ? "localhost" : host):\(port)"
    }

    /// The header an API key goes in. A name MacRemote or the system sets
    /// itself is refused: the key would replace it, or never be sent.
    static func apiKeyHeader(from text: String) throws -> String {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let reserved: Set<String> = ["host", "content-length", "content-type", "accept", "cookie"]
        guard name.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil,
              !reserved.contains(name.lowercased()),
              !name.lowercased().hasPrefix("mcp-") else {
            throw Problem.headerName
        }
        return name
    }

    /// The API key as it is saved. Spaces and line breaks around a pasted key
    /// are dropped; one inside it, or in the prefix, could smuggle in a header.
    static func apiKey(from text: String, prefix: String) throws -> MCPServerAccess {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw Problem.apiKeyMissing }
        guard (prefix + key).rangeOfCharacter(from: .newlines.union(.controlCharacters)) == nil else {
            throw Problem.apiKeyHasLineBreak
        }
        return .apiKey(key, prefix: prefix)
    }

    // MARK: The file

    /// The whole file as JSON, or an empty object when there is none yet.
    /// Opens without following a link, so a link is refused, never read.
    private func load() throws -> [String: Any] {
        let descriptor = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            switch errno {
            case ENOENT: return [:]
            case ELOOP: throw Problem.listIsLink
            default: throw Problem.listUnreadable
            }
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard let data = try? handle.readToEnd() ?? Data() else {
            throw Problem.listUnreadable
        }
        if String(decoding: data, as: UTF8.self).allSatisfy(\.isWhitespace) {
            return [:]
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["mcpServers"] == nil || object["mcpServers"] is [String: Any] else {
            throw Problem.listUnreadable
        }
        return object
    }

    /// Writes a new owner-only file beside the list, then renames it over the
    /// list, so a reader sees the old list or the new one, never part of one,
    /// and the environment values are never readable by anyone else.
    private func write(_ object: [String: Any]) throws {
        let data = try JSONSerialization.checkedData(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = folder.appendingPathComponent(".\(fileURL.lastPathComponent).\(UUID().uuidString)")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            guard rename(temporary.path, fileURL.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            unlink(temporary.path)
            throw error
        }
    }
}

extension LocalMCPServerCandidate {
    /// True when MacRemote's own list declares this server (D94), alone or
    /// beside other apps' configs.
    var isInAddedServerList: Bool {
        configurationOwners.contains { $0.source == AddedMCPServers.source }
    }
}
