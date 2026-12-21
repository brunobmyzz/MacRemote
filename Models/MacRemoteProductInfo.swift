import Foundation

/// Product identity MacRemote publishes when it speaks MCP as either a server
/// or a client.
enum MacRemoteProductInfo {
    static let name = "MacRemote"
    /// The running app's own version. A test run has no app bundle to read.
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    /// Where people read about MacRemote. Each Mac's own public link is a
    /// private endpoint, not a product page.
    static let websiteURL = "https://www.macstories.net"

    static var mcpClientInfo: [String: Any] {
        [
            "name": name,
            "version": version
        ]
    }
}
