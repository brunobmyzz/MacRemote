import Foundation
import Testing
@testable import MacRemote

@Suite(.serialized)
struct AppUpdateCheckerTests {
    // MARK: - Version comparison

    @Test func comparesVersionsNumericallyNotLexically() {
        #expect(AppUpdateChecker.isVersion("1.6.2", newerThan: "1.6.1"))
        #expect(AppUpdateChecker.isVersion("1.10.0", newerThan: "1.9.9"))
        #expect(!AppUpdateChecker.isVersion("1.9.10", newerThan: "1.10.0"))
        #expect(!AppUpdateChecker.isVersion("1.6.1", newerThan: "1.6.1"))
        #expect(!AppUpdateChecker.isVersion("1.5.9", newerThan: "1.6.0"))
    }

    @Test func normalizesTagsAndBundleVersions() {
        #expect(AppUpdateChecker.normalizedVersion("v1.6.2") == "1.6.2")
        #expect(AppUpdateChecker.normalizedVersion("V1.6.2-beta+7") == "1.6.2")
        #expect(AppUpdateChecker.compare("1.6", "1.6.0") == .orderedSame)
        #expect(AppUpdateChecker.isVersion("v1.6.2", newerThan: "1.6.1"))
    }

    // MARK: - Release decoding

    @Test func decodesTagReleasePageAndZipAsset() throws {
        let data = Data(#"""
        {
          "tag_name": "v1.6.2",
          "html_url": "https://github.com/viticci/MacRemote/releases/tag/v1.6.2",
          "assets": [
            {"name": "notes.txt", "browser_download_url": "https://example.com/notes.txt"},
            {"name": "MacRemote-1.6.2-macos-universal2.zip", "browser_download_url": "https://github.com/viticci/MacRemote/releases/download/v1.6.2/MacRemote-1.6.2-macos-universal2.zip"}
          ]
        }
        """#.utf8)

        let release = try AppUpdateChecker.release(from: data)
        #expect(release.version == "1.6.2")
        #expect(release.tagName == "v1.6.2")
        #expect(release.pageURL.absoluteString == "https://github.com/viticci/MacRemote/releases/tag/v1.6.2")
        #expect(release.downloadURL?.lastPathComponent == "MacRemote-1.6.2-macos-universal2.zip")
    }

    @Test func refusesMalformedReleaseJSON() {
        #expect(throws: AppUpdateError.unreadableResponse) {
            try AppUpdateChecker.release(from: Data("{}".utf8))
        }
    }

    @Test func onlyTheGitHubReleaseEndpointIsAllowed() {
        #expect(AppUpdateChecker.isAllowedReleaseURL(AppUpdateChecker.latestReleaseURL))
        #expect(!AppUpdateChecker.isAllowedReleaseURL(
            URL(string: "http://api.github.com/repos/viticci/MacRemote/releases/latest")!))
        #expect(!AppUpdateChecker.isAllowedReleaseURL(
            URL(string: "https://api.github.com/repos/someoneelse/MacRemote/releases/latest")!))
        #expect(!AppUpdateChecker.isAllowedReleaseURL(
            URL(string: "https://api.github.com/repos/viticci/MacRemote/releases")!))
    }

    // MARK: - The check

    @Test func newerReleaseIsReportedAsAvailable() async throws {
        AppUpdateProtocolMock.install(body: Self.releaseBody(tag: "v9.9.9"))
        let checker = AppUpdateChecker(session: AppUpdateProtocolMock.session())
        let outcome = await checker.check(currentVersion: "1.6.1")
        guard case .updateAvailable(let release) = outcome else {
            Issue.record("expected an available update, got \(outcome)")
            return
        }
        #expect(release.version == "9.9.9")
        #expect(AppUpdateProtocolMock.requestedURLs() == [AppUpdateChecker.latestReleaseURL])
    }

    @Test func sameOrOlderReleaseIsUpToDate() async {
        AppUpdateProtocolMock.install(body: Self.releaseBody(tag: "v1.6.1"))
        let checker = AppUpdateChecker(session: AppUpdateProtocolMock.session())
        #expect(await checker.check(currentVersion: "1.6.1") == .upToDate(current: "1.6.1"))
    }

    @Test func httpFailureIsReportedAsAnError() async {
        AppUpdateProtocolMock.install(body: Data(), statusCode: 503)
        let checker = AppUpdateChecker(session: AppUpdateProtocolMock.session())
        #expect(await checker.check(currentVersion: "1.6.1") == .failed(.badStatus(503)))
    }

    @Test @MainActor func storePublishesTheCheckResult() async {
        AppUpdateProtocolMock.install(body: Self.releaseBody(tag: "v9.9.9"))
        let store = AppUpdateStore(
            checker: AppUpdateChecker(session: AppUpdateProtocolMock.session()),
            currentVersion: "1.6.1"
        )
        #expect(store.state == .idle)
        store.checkForUpdates()
        for _ in 0..<200 {
            if case .available = store.state { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard case .available(let release) = store.state else {
            Issue.record("expected available, got \(store.state)")
            return
        }
        #expect(release.version == "9.9.9")
    }

    private static func releaseBody(tag: String) -> Data {
        let version = AppUpdateChecker.normalizedVersion(tag)
        return Data(#"""
        {
          "tag_name": "\#(tag)",
          "html_url": "https://github.com/viticci/MacRemote/releases/tag/\#(tag)",
          "assets": [
            {"name": "MacRemote-\#(version)-macos-universal2.zip", "browser_download_url": "https://github.com/viticci/MacRemote/releases/download/\#(tag)/MacRemote-\#(version)-macos-universal2.zip"}
          ]
        }
        """#.utf8)
    }
}

/// Answers only the GitHub release endpoint, with a scripted body and status.
private final class AppUpdateProtocolMock: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var body = Data()
    nonisolated(unsafe) private static var statusCode = 200
    nonisolated(unsafe) private static var requests: [URL] = []

    static func install(body: Data, statusCode: Int = 200) {
        lock.withLock {
            self.body = body
            self.statusCode = statusCode
            requests = []
        }
    }

    static func requestedURLs() -> [URL] {
        lock.withLock { requests }
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AppUpdateProtocolMock.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host() == AppUpdateChecker.allowedHost
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let (payload, status) = Self.lock.withLock {
            Self.requests.append(url)
            return (Self.body, Self.statusCode)
        }
        let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
