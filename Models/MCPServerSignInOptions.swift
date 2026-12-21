import Foundation

/// How MacRemote gets in to one MCP server, as the owner fills it in: the
/// Sign-in part of Add MCP Server… and Sign-In Options… (SPEC D103). It never
/// carries a saved secret, only whether there is one.
struct MCPServerSignInOptions: Equatable, Sendable {
    enum Method: CaseIterable, Sendable {
        /// The server's own sign-in, if it wants one.
        case automatic
        case apiKey
        /// Sign in with an app the owner registered with the service.
        case ownApp
    }

    var method = Method.automatic
    /// Left empty, the saved key stays.
    var apiKey = ""
    var apiKeyHeader = MCPServerAccess.defaultAPIKeyHeader
    var apiKeyPrefix = MCPServerAccess.defaultAPIKeyPrefix
    var clientID = ""
    /// Left empty, the saved secret stays for as long as the client ID does.
    var clientSecret = ""
    /// Separated by spaces. Empty asks for what the server lists.
    var permissions = ""
    private(set) var hasSavedAPIKey = false
    private(set) var hasSavedClientSecret = false

    init() {}

    /// What a listed server uses now. `apiKeyHeader` comes from its row.
    init(saved: MCPServerAccess?, apiKeyHeader: String?) {
        if let apiKeyHeader {
            method = .apiKey
            self.apiKeyHeader = apiKeyHeader
            if case .apiKey(_, let prefix)? = saved {
                apiKeyPrefix = prefix
                hasSavedAPIKey = true
            }
        } else if case .ownClient(let client)? = saved {
            method = .ownApp
            clientID = client.clientID
            permissions = client.scopes?.joined(separator: " ") ?? ""
            hasSavedClientSecret = client.clientSecret != nil
        }
    }

    /// What keeps this choice from being saved: a field that is still empty,
    /// or one that is wrong. Nil when it can be saved.
    var problem: AddedMCPServers.Problem? {
        do {
            _ = try rowAPIKeyHeader()
            _ = try access()
            return nil
        } catch {
            let problem = error as? AddedMCPServers.Problem
            return problem == .apiKeyMissing && hasSavedAPIKey ? nil : problem
        }
    }

    /// Whether saving this over `saved` does anything. An app the owner
    /// registered can be saved again unchanged: that lets it sign in at
    /// another service after its server moved there.
    func canReplace(_ saved: Self) -> Bool {
        problem == nil && (self != saved || method == .ownApp)
    }

    /// What to keep in the Keychain for this choice; nil for nothing. Throws
    /// what is wrong with the input, in the words the sheet shows.
    func access(replacing saved: MCPServerAccess? = nil) throws -> MCPServerAccess? {
        switch method {
        case .automatic:
            return nil
        case .apiKey:
            var key = apiKey
            if Self.trimmed(key).isEmpty, case .apiKey(let savedKey, _)? = saved {
                key = savedKey
            }
            return try AddedMCPServers.apiKey(from: key, prefix: apiKeyPrefix)
        case .ownApp:
            let id = Self.trimmed(clientID)
            guard !id.isEmpty else { throw AddedMCPServers.Problem.clientIDMissing }
            var secret: String? = Self.trimmed(clientSecret)
            if secret?.isEmpty == true {
                secret = nil
                if case .ownClient(let client)? = saved, client.clientID == id {
                    secret = client.clientSecret
                }
            }
            let scopes = permissions.split(whereSeparator: \.isWhitespace).map(String.init)
            return .ownClient(MCPUpstreamOAuthOwnClient(
                clientID: id,
                clientSecret: secret,
                scopes: scopes.isEmpty ? nil : scopes
            ))
        }
    }

    /// The header the server's row names for its key; nil without one.
    func rowAPIKeyHeader() throws -> String? {
        method == .apiKey ? try AddedMCPServers.apiKeyHeader(from: apiKeyHeader) : nil
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
