import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum APIError: LocalizedError, Sendable {
    case badStatus(Int, String)
    case httpStatus(Int, host: String, body: String)
    case decoding(String)
    case invalidURL
    case unsupported(String)
    case allSourcesFailed(String)

    var errorDescription: String? {
        switch self {
        case .badStatus(let code, let host):
            if code == 451 || code == 403 {
                return "\(host) is blocked in your region (HTTP \(code))."
            }
            return "\(host) returned HTTP \(code)."
        case .httpStatus(let code, let host, let body):
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                if code == 451 || code == 403 {
                    return "\(host) is blocked in your region (HTTP \(code))."
                }
                return "\(host) returned HTTP \(code)."
            }
            let snippet = trimmed.count > 240 ? String(trimmed.prefix(240)) + "..." : trimmed
            return "\(host) returned HTTP \(code): \(snippet)"
        case .decoding(let what): return "Could not read \(what) data."
        case .invalidURL: return "Invalid request URL."
        case .unsupported(let what): return "\(what) is not available on this exchange."
        case .allSourcesFailed(let detail): return "All market data sources failed. \(detail)"
        }
    }

    /// Region blocks should immediately trigger the next fallback source.
    var isRegionBlock: Bool {
        switch self {
        case .badStatus(let code, _), .httpStatus(let code, _, _):
            return code == 451 || code == 403
        default:
            return false
        }
    }
}

/// Injectable HTTP transport returning raw `(data, statusCode)` for all HTTP responses
/// without throwing on non-2xx status codes so clients can inspect provider error payloads.
protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

struct URLSessionTransport: HTTPTransport {
    let session: URLSession

    init(session: URLSession = HTTP.session) {
        self.session = session
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw APIError.decoding("HTTP")
        }
        return (data, http.statusCode)
    }

    static let standard = URLSessionTransport(session: HTTP.session)
    static let ai = URLSessionTransport(session: HTTP.aiSession)
}

enum HTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 30
        config.httpAdditionalHeaders = ["Accept": "application/json", "User-Agent": "ApexSignals/0.1"]
        return URLSession(configuration: config)
    }()

    static let aiSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 90
        config.httpAdditionalHeaders = ["User-Agent": "ApexSignals/0.3"]
        return URLSession(configuration: config)
    }()

    static func get(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else { throw APIError.decoding("HTTP") }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.badStatus(http.statusCode, url.host ?? "server")
        }
        return data
    }

    static func request(_ request: URLRequest, session: URLSession = HTTP.session) async throws -> (Data, Int) {
        let (data, status) = try await URLSessionTransport(session: session).send(request)
        guard (200..<300).contains(status) else {
            let body = String(data: data.prefix(4096), encoding: .utf8) ?? ""
            throw APIError.httpStatus(status, host: request.url?.host ?? "server", body: body)
        }
        return (data, status)
    }

    static func json(_ url: URL) async throws -> Any {
        let data = try await get(url)
        return try JSONSerialization.jsonObject(with: data)
    }

    static func url(_ base: String, _ query: [String: String]) throws -> URL {
        guard var comps = URLComponents(string: base) else { throw APIError.invalidURL }
        comps.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url else { throw APIError.invalidURL }
        return url
    }
}

/// Lenient number parsing: exchanges send numbers as strings or as JSON numbers.
@inline(__always)
func num(_ any: Any?) -> Double {
    switch any {
    case let s as String: return Double(s) ?? 0
    case let d as Double: return d
    case let i as Int: return Double(i)
    case let n as NSNumber: return n.doubleValue
    default: return 0
    }
}

@inline(__always)
func optNum(_ any: Any?) -> Double? {
    switch any {
    case let s as String: return s.isEmpty ? nil : Double(s)
    case let d as Double: return d
    case let i as Int: return Double(i)
    case let n as NSNumber: return n.doubleValue
    default: return nil
    }
}

// MARK: - WebSocket

enum WebSocketStream {
    /// Opens a WebSocket and yields every text/binary frame as `Data`.
    /// - Parameters:
    ///   - initialMessages: sent right after connecting (subscriptions).
    ///   - pingMessage: application-level keep-alive text (Bybit / OKX need one).
    static func messages(url: URL,
                         initialMessages: [String] = [],
                         pingMessage: String? = nil,
                         pingInterval: TimeInterval = 20) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let task = HTTP.session.webSocketTask(with: url)
            task.maximumMessageSize = 8 * 1024 * 1024
            task.resume()

            let reader = Task {
                do {
                    for message in initialMessages {
                        try await task.send(.string(message))
                    }
                    while !Task.isCancelled {
                        let frame = try await task.receive()
                        switch frame {
                        case .string(let text): continuation.yield(Data(text.utf8))
                        case .data(let data): continuation.yield(data)
                        @unknown default: break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            let pinger = Task {
                guard let pingMessage else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(pingInterval * 1_000_000_000))
                    if Task.isCancelled { break }
                    try? await task.send(.string(pingMessage))
                }
            }

            continuation.onTermination = { _ in
                reader.cancel()
                pinger.cancel()
                task.cancel(with: .goingAway, reason: nil)
            }
        }
    }
}

extension AsyncThrowingStream where Failure == Error {
    /// Transforms each upstream element into zero or more downstream elements.
    static func flatMapping<Upstream>(_ upstream: AsyncThrowingStream<Upstream, Error>,
                                      _ transform: @escaping (Upstream) -> [Element]) -> AsyncThrowingStream<Element, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await value in upstream {
                        for element in transform(value) { continuation.yield(element) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

func jsonObject(_ data: Data) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        return stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
