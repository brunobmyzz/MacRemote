import Foundation
import Network

/// A tiny real HTTP server on 127.0.0.1 for what a mocked `URLProtocol`
/// cannot show, such as redirects. It answers each connection once with what
/// `respond` returns and records every request.
final class LoopbackHTTPServer: @unchecked Sendable {
    struct Request: Sendable {
        var method = ""
        var path = ""
        var headers: [String: String] = [:]
        var body = ""
    }

    struct Response: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = ""
        /// Keeps the connection open after the body, as an event stream does.
        var staysOpen = false
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "LoopbackHTTPServer")
    private let lock = NSLock()
    private var received: [Request] = []
    private let respond: @Sendable (Request) -> Response

    init(respond: @escaping @Sendable (Request) -> Response) throws {
        self.respond = respond
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: self?.queue ?? .main)
            self?.receive(on: connection, buffered: Data())
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success else { throw URLError(.cannotConnectToHost) }
    }

    deinit { listener.cancel() }

    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var requests: [Request] { lock.withLock { received } }

    private func receive(on connection: NWConnection, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, _ in
            guard let self else { return connection.cancel() }
            let buffer = buffered + (data ?? Data())
            guard let request = Self.request(from: buffer) else {
                return isComplete ? connection.cancel() : self.receive(on: connection, buffered: buffer)
            }
            self.lock.withLock { self.received.append(request) }
            let response = self.respond(request)
            var head = "HTTP/1.1 \(response.status) Test\r\nConnection: close\r\n"
            if !response.staysOpen {
                head += "Content-Length: \(response.body.utf8.count)\r\n"
            }
            for (name, value) in response.headers {
                head += "\(name): \(value)\r\n"
            }
            connection.send(content: Data((head + "\r\n" + response.body).utf8), completion: .contentProcessed { _ in
                if !response.staysOpen { connection.cancel() }
            })
        }
    }

    /// The whole request, or nil while part of it is still on its way.
    private static func request(from data: Data) -> Request? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let start = (lines.first ?? "").split(separator: " ")
        guard start.count >= 2 else { return nil }
        var request = Request(method: String(start[0]), path: String(start[1]))
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            request.headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let body = data[end.upperBound...]
        guard body.count >= Int(request.headers["content-length"] ?? "0") ?? 0 else { return nil }
        request.body = String(decoding: body, as: UTF8.self)
        return request
    }
}
