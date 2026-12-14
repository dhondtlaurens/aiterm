import Foundation

/// The request round the REST clients share — Jira, GitLab, GitHub and the release feeds. It builds
/// the request, sends it, tells a transport failure from a status outside 2xx from a body that is
/// not what was asked for, and decodes it; each client turns those into its own error with one
/// `mapping`. Cancellation stays cancellation: a search dropped for a newer one is not a network
/// failure to report.
///
/// No credential leaves its origin. URLSession re-sends every header of the first request on each
/// redirect hop, so a server that redirects elsewhere — GitLab sends a package download to object
/// storage — would hand the token to whatever it names. Every hop off the first request's origin
/// (scheme, host and port) loses `credentialHeaders`.
enum HTTPJSON {
    /// Text as **one** URL path segment: a `/` inside it (a GitLab project's namespace, a branch's) must not split
    /// the path, which `.urlPathAllowed` would leave alone.
    static func pathSegment(_ text: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    enum Failure: Error {
        case transport(Error)
        /// Any status outside 2xx; `0` for a response that is not HTTP at all.
        case status(Int)
        /// A 2xx whose body does not decode as the type asked for.
        case undecodable(status: Int)
    }

    /// Whether a transport failure occurred strictly before any HTTP request bytes could reach the remote host
    /// (offline, DNS failure, refused TCP connect, TLS handshake failure). Excludes timeouts and dropped connections,
    /// where the server may already have processed the request.
    static func isPreConnectTransportError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
             .clientCertificateRequired, .internationalRoamingOff, .dataNotAllowed, .callIsActive,
             .unsupportedURL, .badURL:
            return true
        default:
            return false
        }
    }

    enum PageEnding { case shortPage, emptyPage }

    /// Count raw entries before decoding is judged; a matching page can end the read early.
    static func pages<Item>(perPage: Int, limit: Int, ending: PageEnding,
        stopWhen: (([Item]) -> Bool)? = nil,
        read: (Int) async throws -> [Item]) async throws -> (items: [Item], complete: Bool) {
        var all: [Item] = []
        for page in 1...max(1, limit) {
            let batch = try await read(page)
            all += batch
            if stopWhen?(batch) == true { return (all, true) }
            switch ending {
            case .shortPage: if batch.count < perPage { return (all, true) }
            case .emptyPage: if batch.isEmpty { return (all, true) }
            }
        }
        return (all, false)
    }

    /// Jira's and GitHub's `Authorization`, and GitLab's `PRIVATE-TOKEN`.
    static let credentialHeaders = ["Authorization", "PRIVATE-TOKEN"]

    /// A request for `url` with `headers`. The clients' timeout is 15 s; a download passes its own.
    static func request(_ url: URL, headers: [String: String], timeout: TimeInterval = 15) -> URLRequest {
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.timeoutInterval = timeout
        return request
    }

    /// `string` with `query` appended; nil when it is no URL. `URLComponents(string:)` keeps a
    /// percent-encoded path verbatim, which `url.appendingPathComponent` would not.
    static func url(_ string: String, query: [URLQueryItem] = []) -> URL? {
        guard var components = URLComponents(string: string) else { return nil }
        if !query.isEmpty {
            components.queryItems = query
            // Servers parse literal + as a space, even though URLComponents leaves it unescaped.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return components.url
    }

    /// `send`, then the body decoded as `Value`, with the status it came with.
    static func decode<Value: Decodable>(_ type: Value.Type, _ request: URLRequest, session: URLSession,
                                         decoder: JSONDecoder = .snakeCase) async throws -> (value: Value, status: Int) {
        let (data, response) = try await send(request, session: session)
        do { return (try decoder.decode(Value.self, from: data), response.statusCode) }
        catch {
            // The person is told the answer was not what was expected; which field, only here.
            Log.network.failed("Reading \(request.url?.path ?? "a response") as \(Value.self)", error)
            throw Failure.undecodable(status: response.statusCode)
        }
    }

    /// `decode` with each `Failure` turned into the client's own error by `mapping`; a cancellation
    /// passes through as it is.
    static func decode<Value: Decodable, Mapped: Error>(
        _ type: Value.Type, _ request: URLRequest, session: URLSession, decoder: JSONDecoder = .snakeCase,
        mapping: (Failure) -> Mapped
    ) async throws -> (value: Value, status: Int) {
        do { return try await decode(type, request, session: session, decoder: decoder) }
        catch let failure as Failure { throw mapping(failure) }
    }

    static func send(_ request: URLRequest, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await sendUnchecked(request, session: session)
        guard (200..<300).contains(response.statusCode) else { throw Failure.status(response.statusCode) }
        return (data, response)
    }

    /// `send` that leaves the status to the caller, so a client can read the body a refusal came with.
    static func sendUnchecked(_ request: URLRequest, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        let guarded = CredentialGuard(origin: request.url)
        let (data, response) = try await transfer { try await session.data(for: request, delegate: guarded) }
        guard let http = response as? HTTPURLResponse else { throw Failure.status(0) }
        return (data, http)
    }

    /// `send` for a body streamed to a temporary file, which the caller moves or deletes. A file
    /// that came with a failed status is deleted here.
    static func download(_ request: URLRequest, session: URLSession) async throws -> (URL, HTTPURLResponse) {
        let guarded = CredentialGuard(origin: request.url)
        let (file, response) = try await transfer { try await session.download(for: request, delegate: guarded) }
        do { return (file, try check(response)) }
        catch { try? FileManager.default.removeItem(at: file); throw error }
    }

    private static func transfer<Value>(_ body: () async throws -> Value) async throws -> Value {
        // A task cancelled before it asks sends nothing: URLSession can answer before it notices.
        try Task.checkCancellation()
        do { return try await body() }
        catch {
            // URLSession reports a cancelled task as `URLError.cancelled`.
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw Failure.transport(error)
        }
    }

    private static func check(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw Failure.status(0) }
        guard (200..<300).contains(http.statusCode) else { throw Failure.status(http.statusCode) }
        return http
    }
}

extension JSONDecoder {
    /// GitHub's and GitLab's payloads are snake_case.
    static let snakeCase: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()
}

extension JSONEncoder {
    /// GitLab's request bodies are snake_case.
    static let snakeCase: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }()
}

/// An element of a JSON list that may not decode, so one malformed entry drops only itself.
@propertyWrapper struct Lenient<Value: Decodable>: Decodable {
    var value: Value?
    var wrappedValue: Value? { value }
    init(wrappedValue: Value?) { value = wrappedValue }
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

extension Lenient: Sendable where Value: Sendable {}

extension KeyedDecodingContainer {
    func decode<Value>(_ type: Lenient<Value>.Type, forKey key: Key) throws -> Lenient<Value> {
        try decodeIfPresent(type, forKey: key) ?? Lenient(wrappedValue: nil)
    }

    /// `key` as `Value`, or nil when it is absent, null or of another type: one odd field of a
    /// payload that has others worth reading is treated as not sent.
    func lenient<Value: Decodable>(_ type: Value.Type, forKey key: Key) -> Value? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }
}

/// Drops the credentials from a redirect that leaves the first request's origin.
///
/// The completion-handler form, not the `async` one: URLSession runs an `async` delegate method as a
/// task on Swift's cooperative pool, so the redirect waited for a free worker while the request's
/// timeout ran — and with every worker busy (the parallel test runner parks them all in blocking
/// tests for longer than the timeout) the hop timed out. This form runs on the session's own queue.
private final class CredentialGuard: NSObject, URLSessionTaskDelegate, Sendable {
    let origin: URL?
    init(origin: URL?) { self.origin = origin }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, let origin, url.isSameOrigin(as: origin) else {
            var request = request
            for header in HTTPJSON.credentialHeaders { request.setValue(nil, forHTTPHeaderField: header) }
            return completionHandler(request)
        }
        completionHandler(request)
    }
}

extension URL {
    /// The host as DNS compares it, in one spelling: ASCII, case-insensitively, a trailing dot ignored. Foundation
    /// hands back a host typed in Unicode as its punycode but a percent-encoded one decoded to Unicode, so a name with
    /// any character outside ASCII is converted to punycode here. Saved credentials, their match on load and the
    /// redirect check then agree on every spelling of one host. A name that has no ASCII form has no host.
    var comparableHost: String? {
        guard var name = host else { return nil }
        if !name.allSatisfy(\.isASCII) {
            var components = URLComponents()
            components.scheme = "https"
            components.host = name
            guard let ascii = components.url?.host, ascii.allSatisfy(\.isASCII) else { return nil }
            name = ascii
        }
        name = name.lowercased()
        while name.hasSuffix(".") { name.removeLast() }
        return name
    }

    /// The port as written, unless it is the scheme's own (443 for https, 80 for http), which
    /// names nothing the URL would not use anyway.
    var comparablePort: Int? {
        switch (scheme?.lowercased(), port) {
        case ("https", 443), ("http", 80): return nil
        default: return port
        }
    }

    /// Two URLs without a comparable host are not one origin: nothing says they name the same server.
    func isSameOrigin(as other: URL) -> Bool {
        guard let host = comparableHost else { return false }
        return scheme?.lowercased() == other.scheme?.lowercased() && host == other.comparableHost
            && comparablePort == other.comparablePort
    }
}

/// Request construction shared by the two code hosts; each call supplies its host's error mapping.
struct HostAPI: Sendable {
    var base: String, headers: [String: String], session: URLSession
    var malformed: any Error
    var mapping: @Sendable (HTTPJSON.Failure) -> any Error

    func get<Value: Decodable>(_ type: Value.Type, path: String, query: [URLQueryItem] = []) async throws -> Value {
        try await HTTPJSON.decode(type, request(path, query: query), session: session, mapping: mapping).value
    }

    func send<Body: Encodable, Value: Decodable>(_ type: Value.Type, method: String, path: String,
                                                body: Body, encoder: JSONEncoder = JSONEncoder()) async throws -> Value {
        var request = try request(path)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpMethod = method
        request.httpBody = try encoder.encode(body)
        return try await HTTPJSON.decode(type, request, session: session, mapping: mapping).value
    }

    private func request(_ path: String, query: [URLQueryItem] = []) throws -> URLRequest {
        guard let url = HTTPJSON.url(base + path, query: query) else { throw malformed }
        return HTTPJSON.request(url, headers: headers)
    }
}
