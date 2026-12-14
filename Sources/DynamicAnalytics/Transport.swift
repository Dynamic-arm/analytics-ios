import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// The answer to one batch, as the queue needs it.
public struct SendResult: Sendable, Equatable {
    /// The backend stored the batch (202): drop it from the queue.
    public var ok: Bool
    /// Send the same batch again later (429, 5xx, network errors), after
    /// `retryAfter` seconds when the backend said.
    public var retry: Bool
    public var retryAfter: TimeInterval?

    public init(ok: Bool, retry: Bool, retryAfter: TimeInterval? = nil) {
        self.ok = ok
        self.retry = retry
        self.retryAfter = retryAfter
    }
}

/// Sends batch bodies (JSON) and reads the remote config. Called on the
/// SDK's own queue.
public protocol Transport: Sendable {
    func send(_ body: Data) -> SendResult
    /// The remote config, or nil when it could not be read.
    func config() -> RemoteConfig?
}

extension Transport {
    public func config() -> RemoteConfig? { nil }
}

/// POST <apiHost>/v1/batch (gzipped over 1 KB) and GET <apiHost>/v1/config
/// with URLSession. Retries and backoff are the queue's.
final class URLSessionTransport: Transport, @unchecked Sendable {
    private let url: URL
    private let configURL: URL
    private let writeKey: String
    private let session: URLSession

    init(apiHost: String, writeKey: String, session: URLSession = .shared) {
        let host = apiHost.hasSuffix("/") ? String(apiHost.dropLast()) : apiHost
        url = URL(string: "\(host)/v1/batch")!
        configURL = URL(string: "\(host)/v1/config")!
        self.writeKey = writeKey
        self.session = session
    }

    func send(_ body: Data) -> SendResult {
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(writeKey, forHTTPHeaderField: "X-Write-Key")
        if body.count >= gzipMinBytes, let zipped = gzip(body) {
            req.setValue("gzip", forHTTPHeaderField: "Content-Encoding")
            req.httpBody = zipped
        } else {
            req.httpBody = body
        }
        let reply = fetch(req)
        return Self.classify(reply.response, reply.error)
    }

    func config() -> RemoteConfig? {
        var req = URLRequest(url: configURL, timeoutInterval: 15)
        req.setValue(writeKey, forHTTPHeaderField: "X-Write-Key")
        let reply = fetch(req)
        guard reply.error == nil, reply.response?.statusCode == 200, let data = reply.data else { return nil }
        return RemoteConfig.parse(data)
    }

    /// A request, waited for (the SDK's queue is the only caller).
    private func fetch(_ req: URLRequest) -> Reply {
        let done = DispatchSemaphore(value: 0)
        let box = Box()
        session.dataTask(with: req) { data, response, error in
            box.value = Reply(data: data, response: response as? HTTPURLResponse, error: error)
            done.signal()
        }.resume()
        done.wait()
        return box.value
    }

    static func classify(_ response: HTTPURLResponse?, _ error: Error?) -> SendResult {
        guard error == nil, let response else { return SendResult(ok: false, retry: true) }  // offline
        switch response.statusCode {
        case 200..<300: return SendResult(ok: true, retry: false)
        case 429, 500...:
            let after = (response.value(forHTTPHeaderField: "Retry-After")).flatMap(TimeInterval.init)
            return SendResult(ok: false, retry: true, retryAfter: after.flatMap { $0 > 0 ? $0 : nil })
        // 400, 401, 413: sending it again would fail the same way.
        default: return SendResult(ok: false, retry: false)
        }
    }

    /// A response, its body, or why there was none.
    private struct Reply {
        var data: Data?
        var response: HTTPURLResponse?
        var error: Error?
    }

    private final class Box: @unchecked Sendable {
        var value = Reply()
    }
}
