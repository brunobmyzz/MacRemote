import Foundation

/// The network session for every request MacRemote makes, so nothing it sends
/// or receives is left on this Mac.
///
/// `URLSession.shared` keeps a cache file of requests and replies in
/// `~/Library/Caches`, sign-in headers included, where any program or file
/// tool can read it. This session keeps no cache, cookies, or passwords, and
/// never follows a redirect to another host, which would hand that host the
/// sign-in.
enum PrivateNetworkSession {
    static let shared = make()

    /// `protocolClasses` is for tests that answer requests themselves.
    static func make(protocolClasses: [AnyClass]? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        if let protocolClasses {
            configuration.protocolClasses = protocolClasses
        }
        return URLSession(configuration: configuration, delegate: SameHostRedirects(), delegateQueue: nil)
    }

    /// Deletes what earlier versions left in the app's cache and cookie files,
    /// and stops the shared session from writing a cache again. Runs at launch,
    /// before anything uses the network.
    static func clearSharedCache(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        library: URL = URL.libraryDirectory
    ) {
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return }
        let cache = library.appending(path: "Caches/\(bundleIdentifier)")
        let leftovers = ["Cache.db", "Cache.db-wal", "Cache.db-shm", "fsCachedData"].map { cache.appending(path: $0) }
            + [library.appending(path: "HTTPStorages/\(bundleIdentifier).binarycookies")]
        for file in leftovers {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

/// Follows a redirect only to the same scheme, host, and port. A refused one
/// comes back to the caller as the 3xx reply itself.
private final class SameHostRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let original = task.originalRequest, let from = original.url, let to = request.url,
              from.scheme?.lowercased() == to.scheme?.lowercased(),
              from.host?.lowercased() == to.host?.lowercased(),
              Self.port(of: from) == Self.port(of: to) else {
            return nil
        }
        // The system drops this header from every redirect, even to the same
        // host, where "/mcp" to "/mcp/" is common.
        var request = request
        request.setValue(original.value(forHTTPHeaderField: "Authorization"), forHTTPHeaderField: "Authorization")
        return request
    }

    /// `https://host` and `https://host:443` are the same place.
    private static func port(of url: URL) -> Int? {
        url.port ?? ["http": 80, "https": 443][url.scheme?.lowercased() ?? ""]
    }
}
