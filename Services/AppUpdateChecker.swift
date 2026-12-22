import Foundation

/// One published MacRemote release, as GitHub's release feed describes it.
struct AppUpdateRelease: Equatable, Sendable {
    /// Numeric version without a leading "v", e.g. "1.6.2".
    let version: String
    /// The release tag as published, e.g. "v1.6.2".
    let tagName: String
    /// The GitHub release page a person reads in their browser.
    let pageURL: URL
    /// The macOS ZIP asset, when the release has one.
    let downloadURL: URL?
}

/// Why a check could not answer. The text is meant for a person reading
/// Settings, never a raw system error as the headline.
enum AppUpdateError: LocalizedError, Equatable, Sendable {
    case blockedURL
    case badStatus(Int)
    case unreadableResponse
    case missingVersion
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .blockedURL:
            "MacRemote only checks GitHub's release feed."
        case .badStatus(let code):
            "GitHub answered with status \(code)."
        case .unreadableResponse:
            "GitHub's answer didn't look like a release."
        case .missingVersion:
            "The latest release has no version number."
        case .transport(let message):
            message
        }
    }
}

/// The result of comparing the latest published release with the running app.
enum AppUpdateOutcome: Equatable, Sendable {
    case upToDate(current: String)
    case updateAvailable(AppUpdateRelease)
    case failed(AppUpdateError)
}

/// Reads the latest published release from GitHub and compares it with this
/// Mac's version. Read-only: it never downloads, installs, or replaces the
/// app — when a newer version exists the owner opens its release page.
struct AppUpdateChecker: Sendable {
    static let latestReleaseURL = URL(string: "https://api.github.com/repos/viticci/MacRemote/releases/latest")!
    static let allowedHost = "api.github.com"
    static let allowedPath = "/repos/viticci/MacRemote/releases/latest"

    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
            return
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        self.session = URLSession(configuration: configuration)
    }

    /// Only this one GitHub API endpoint may be contacted. Keeping the check
    /// keyed to the exact host and path makes a future edit that points the
    /// checker somewhere else fail closed instead of leaking a request.
    static func isAllowedReleaseURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return components.scheme == "https"
            && components.host?.lowercased() == allowedHost
            && components.path == allowedPath
    }

    func latestRelease() async throws -> AppUpdateRelease {
        guard Self.isAllowedReleaseURL(Self.latestReleaseURL) else { throw AppUpdateError.blockedURL }

        var request = URLRequest(url: Self.latestReleaseURL)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MacRemote", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw AppUpdateError.transport(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else { throw AppUpdateError.unreadableResponse }
        guard (200..<300).contains(http.statusCode) else { throw AppUpdateError.badStatus(http.statusCode) }
        return try Self.release(from: data)
    }

    /// Decodes GitHub's release JSON. Exposed to tests without a network call.
    static func release(from data: Data) throws -> AppUpdateRelease {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tagName = json["tag_name"] as? String else {
            throw AppUpdateError.unreadableResponse
        }
        let version = normalizedVersion(tagName)
        guard !version.isEmpty else { throw AppUpdateError.missingVersion }
        guard let pageString = json["html_url"] as? String,
              let pageURL = URL(string: pageString),
              pageURL.scheme == "https" else {
            throw AppUpdateError.unreadableResponse
        }

        var downloadURL: URL?
        if let assets = json["assets"] as? [[String: Any]] {
            let urls = assets.compactMap { asset -> (name: String, url: URL)? in
                guard let name = asset["name"] as? String,
                      let raw = asset["browser_download_url"] as? String,
                      let url = URL(string: raw), url.scheme == "https" else { return nil }
                return (name, url)
            }
            downloadURL = urls.first(where: { $0.name.hasSuffix(".zip") })?.url ?? urls.first?.url
        }

        return AppUpdateRelease(version: version, tagName: tagName, pageURL: pageURL, downloadURL: downloadURL)
    }

    /// "v1.6.2-beta+7" → "1.6.2": a leading v and any prerelease/build suffix
    /// are dropped so tags and bundle versions compare on the same terms.
    static func normalizedVersion(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("v") || value.hasPrefix("V") { value.removeFirst() }
        if let cut = value.firstIndex(where: { $0 == "-" || $0 == "+" }) {
            value = String(value[..<cut])
        }
        return value
    }

    /// Dotted numeric comparison: "1.10.0" is newer than "1.9.9".
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = normalizedVersion(lhs).split(separator: ".").map { Int($0) ?? 0 }
        let right = normalizedVersion(rhs).split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a < b ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        compare(candidate, current) == .orderedDescending
    }

    func check(currentVersion: String) async -> AppUpdateOutcome {
        do {
            let release = try await latestRelease()
            if Self.isVersion(release.version, newerThan: currentVersion) {
                return .updateAvailable(release)
            }
            return .upToDate(current: Self.normalizedVersion(currentVersion))
        } catch let error as AppUpdateError {
            return .failed(error)
        } catch {
            return .failed(.transport(error.localizedDescription))
        }
    }
}
