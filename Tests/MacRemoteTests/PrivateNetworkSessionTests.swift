import Foundation
import Testing
@testable import MacRemote

/// Sign-in tokens stay out of files, away from other hosts, and out of the
/// text a calling app reads.
struct PrivateNetworkSessionTests {
    @Test func keepsNoCacheCookiesOrPasswords() {
        let configuration = PrivateNetworkSession.shared.configuration
        #expect(configuration.urlCache == nil)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.urlCredentialStorage == nil)
    }

    @Test func clearsWhatEarlierVersionsLeftAndNothingElse() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "library-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: library) }
        let mine = library.appending(path: "Caches/test.app"), other = library.appending(path: "Caches/other.app")
        let cookies = library.appending(path: "HTTPStorages")
        for folder in [mine.appending(path: "fsCachedData"), other, cookies] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let gone = ["Cache.db", "Cache.db-wal", "Cache.db-shm", "fsCachedData/1"].map { mine.appending(path: $0) }
            + [cookies.appending(path: "test.app.binarycookies")]
        let kept = [mine.appending(path: "notes.txt"), other.appending(path: "Cache.db")]
        for file in gone + kept {
            try Data("x".utf8).write(to: file)
        }

        PrivateNetworkSession.clearSharedCache(bundleIdentifier: "test.app", library: library)

        #expect(gone.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        #expect(kept.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        #expect(URLCache.shared.diskCapacity == 0)
    }

    /// A redirect to another host carries neither the headers nor the body
    /// there; one to the same host keeps the sign-in.
    @Test(arguments: [302, 307]) func redirectsNeverCarryASignInToAnotherHost(status: Int) async throws {
        let stranger = try LoopbackHTTPServer { _ in .init(body: "{}") }
        let away = "http://127.0.0.1:\(stranger.port)/mcp"
        let server = try LoopbackHTTPServer { request in
            switch request.path {
            case "/away": .init(status: status, headers: ["Location": away])
            case "/moved": .init(status: status, headers: ["Location": "/mcp"])
            default: .init(body: "{}")
            }
        }
        func send(_ path: String) async throws -> Int? {
            var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(server.port)\(path)")))
            request.httpMethod = "POST"
            request.httpBody = Data("refresh_token=secret-refresh".utf8)
            request.setValue("Bearer secret-token", forHTTPHeaderField: "Authorization")
            request.setValue("secret-key-1", forHTTPHeaderField: "X-Api-Key")
            let (_, response) = try await PrivateNetworkSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode
        }

        #expect(try await send("/away") == status)
        #expect(stranger.requests.isEmpty)
        #expect(try await send("/moved") == 200)
        #expect(server.requests.last?.path == "/mcp")
        #expect(server.requests.last?.headers["authorization"] == "Bearer secret-token")
    }

    /// A server that repeats the sign-in it was sent doesn't pass it on.
    @Test func hidesASignInTheServerRepeats() async throws {
        let server = try LoopbackHTTPServer { request in
            .init(status: 403, body: "No access for \(request.headers["authorization"] ?? "") or key \(request.headers["x-api-key"] ?? "") in eu-west-1")
        }
        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(server.port)/mcp")))
        request.setValue("Bearer secret-token", forHTTPHeaderField: "Authorization")
        request.setValue("secret-key-1", forHTTPHeaderField: "X-Api-Key")
        request.setValue("eu-west-1", forHTTPHeaderField: "X-Region")
        let (data, _) = try await MCPHTTPResponseBody.data(for: request, session: PrivateNetworkSession.shared)
        #expect(String(decoding: data, as: UTF8.self) == "No access for [hidden] or key [hidden] in eu-west-1")
    }

    /// The same, when the reply is JSON that writes "/" as "\\/", and when the
    /// key is part of the address. A tool argument is not a sign-in.
    @Test func hidesAKeyHoweverItWasSentButNotAToolsArgument() async throws {
        let server = try LoopbackHTTPServer { _ in
            .init(status: 404, body: #"{"error":"kJ8\/q2Vv+Zr1 at /mcp?api_key=in-the-address for automation"}"#)
        }
        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(server.port)/mcp?api_key=in-the-address")))
        request.setValue("Bearer kJ8/q2Vv+Zr1", forHTTPHeaderField: "Authorization")
        request.setValue("automation", forHTTPHeaderField: "Mcp-Param-Keyword")
        let (data, _) = try await MCPHTTPResponseBody.data(for: request, session: PrivateNetworkSession.shared)
        #expect(String(decoding: data, as: UTF8.self) == #"{"error":"[hidden] at /mcp?api_key=[hidden] for automation"}"#)
    }

    /// A project's name or ID in the address looks like a key. It is hidden in
    /// a refusal, but a good reply needs it: a link, an ID for the next call,
    /// the address of the sign-in service.
    @Test(arguments: [
        (200, #"{"result":"composable-architecture-docs"}"#, false),
        (200, #"{"error":"composable-architecture-docs"}"#, true),
        (200, #"{"result":{"isError":true,"content":"composable-architecture-docs"}}"#, true),
        (200, #"{"result":{"status":"failed","statusMessage":"composable-architecture-docs"}}"#, true),
        (404, #"{"result":"composable-architecture-docs"}"#, true),
    ])
    func hidesAPartOfTheAddressOnlyInARefusal(status: Int, body: String, isHidden: Bool) async throws {
        let server = try LoopbackHTTPServer { _ in .init(status: status, body: body) }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)/composable-architecture-docs/mcp"))
        let (data, _) = try await MCPHTTPResponseBody.data(for: URLRequest(url: url), session: PrivateNetworkSession.shared)
        let expected = isHidden ? body.replacing("composable-architecture-docs", with: "[hidden]") : body
        #expect(String(decoding: data, as: UTF8.self) == expected)
    }

    @Test func fileTransferNeverReachesNetworkCachesOrCookies() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let files = ["Caches/com.example/Cache.db", "HTTPStorages/com.example/httpstorages.sqlite", "Cookies/c.binarycookies"]
            .map { home.appending(path: "Library/\($0)") }
        for file in files {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
        }
        let policy = FileTransferPathPolicy(homeDirectory: home.path, allowedFolders: ["/"])
        for file in files {
            #expect(throws: FileTransferPathPolicy.PathError.pathDenied) { try policy.resolveUserPath(file.path) }
        }
    }
}
