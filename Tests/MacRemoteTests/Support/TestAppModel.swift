import Foundation
@testable import MacRemote

/// Models under test must not probe the login Keychain, the installed helper,
/// or this Mac's Tailscale.
/// Pass a credential store explicitly when a test needs it to survive a reload.
@MainActor
func makeTestAppModel(
    userDefaults: UserDefaults,
    toolStore: ToolRegistryStore,
    oauthClientCredentialStore: OAuthClientCredentialStore? = nil,
    connectorHeaderTokenStore: OAuthClientCredentialStore? = nil,
    localMCPScanner: LocalMCPScanner = LocalMCPScanner(),
    upstreamOAuthStore: MCPUpstreamOAuthStore = MCPUpstreamOAuthStore(keychain: InMemoryKeychainSecretStore()),
    upstreamOAuthClient: MCPUpstreamOAuthClient? = nil,
    mcpServerAccessStore: MCPServerAccessStore = MCPServerAccessStore(keychain: InMemoryKeychainSecretStore()),
    cliScanner: LocalCLIScanner = LocalCLIScanner(),
    locateTailscale: @escaping @Sendable () -> String? = { nil },
    provenanceInspector: any ToolProvenanceInspecting = SecStaticCodeProvenanceInspector(),
    cloudflaredManager: CloudflaredManager? = nil,
    cloudflareRunTokenStore: CloudflareRunTokenStore? = nil,
    preferencesWereReset: Bool = false
) -> AppModel {
    // Most tests model an install that has run before, whose saved tools the
    // owner has already seen. With no such marker the app treats the
    // preferences as reset and starts every saved tool Not Shared.
    if !preferencesWereReset,
       userDefaults.object(forKey: "MacRemote.seenBuiltInFileTransferToolIDs") == nil {
        userDefaults.set([String](), forKey: "MacRemote.seenBuiltInFileTransferToolIDs")
    }
    return AppModel(
        userDefaults: userDefaults,
        toolStore: toolStore,
        oauthClientCredentialStore: oauthClientCredentialStore ?? OAuthClientCredentialStore(
            userDefaults: userDefaults,
            keychain: InMemoryKeychainSecretStore()
        ),
        connectorHeaderTokenStore: connectorHeaderTokenStore ?? OAuthClientCredentialStore(
            userDefaults: userDefaults,
            service: "com.macstories.MacRemote.connectorHeaderToken",
            keychain: InMemoryKeychainSecretStore()
        ),
        localMCPScanner: localMCPScanner,
        upstreamOAuthStore: upstreamOAuthStore,
        upstreamOAuthClient: upstreamOAuthClient,
        mcpServerAccessStore: mcpServerAccessStore,
        cliScanner: cliScanner,
        locateTailscale: locateTailscale,
        provenanceInspector: provenanceInspector,
        cloudflaredManager: cloudflaredManager ?? makeIsolatedCloudflaredManager(),
        cloudflareRunTokenStore: cloudflareRunTokenStore ?? CloudflareRunTokenStore(
            keychain: InMemoryKeychainSecretStore()
        )
    )
}

extension AppModel {
    /// Shares or stops sharing one tool, without choosing apps. Returns why
    /// it can't change, or nil. The app always goes through a picker.
    func setToolEnabled(id: String, enabled: Bool) -> String? {
        setToolsEnabled(ids: [id], enabled: enabled)[id]
    }
}
