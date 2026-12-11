// The HTTP client: one request, its retries, and the response.
//
// Copyright 2026 Titan Virtual Corp.
// SPDX-License-Identifier: Apache-2.0

import Foundation

#if canImport(FoundationNetworking)
// On Linux, URLSession lives in a separate module. Without this the package
// compiles on macOS and fails on the platform CI actually runs.
import FoundationNetworking
#endif

/// `URLSession.data(for:)` for every platform this package supports.
///
/// swift-corelibs-foundation does not provide the async `data(for:)` on
/// Linux in Swift 5.10, so calling it compiles on macOS and fails on the only
/// platform CI actually builds. Bridging the delegate-free `dataTask` keeps
/// ONE transport path on all platforms: the alternative is `#if canImport`
/// around every call site, which is two implementations of the same request
/// and is where two clients drift apart.
extension URLSession {
    func dataCompat(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            let task = self.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let data, let response else {
                    continuation.resume(throwing: URLError(.badServerResponse))
                    return
                }
                continuation.resume(returning: (data, response))
            }
            task.resume()
        }
    }
}

/// A request under construction.
public struct Request {
    public var method: String
    public var path: String
    public var query: [String: String]
    public var body: [String: Any]?
    /// Sent as `Idempotency-Key`.
    ///
    /// A value set HERE is the CALLER's, and it is the only kind that unlocks
    /// retrying a write: without one, a non-idempotent request is not
    /// replayed on a transient failure unless the server itself said it was
    /// safe.
    ///
    /// Leaving it nil does NOT mean no header is sent. Since 0.1.1 `send`
    /// mints one for every non-safe method, because the gateway requires the
    /// header. A minted key is deliberately NOT treated as a caller's; see
    /// `send`.
    public var idempotencyKey: String?
    public var requestID: String?
    public var accept: String

    public init(
        _ method: String,
        _ path: String,
        query: [String: String] = [:],
        body: [String: Any]? = nil,
        idempotencyKey: String? = nil,
        requestID: String? = nil,
        accept: String = "application/json"
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.body = body
        self.idempotencyKey = idempotencyKey
        self.requestID = requestID
        self.accept = accept
    }

    /// Adds a query parameter when the value is non-empty.
    public func withQuery(_ name: String, _ value: String?) -> Request {
        guard let value, !value.isEmpty else { return self }
        var copy = self
        copy.query[name] = value
        return copy
    }
}

// `body` is [String: Any], which Swift cannot prove Sendable. The value is
// only ever constructed and read on one task, and the alternative is a
// typed model layer over schemas the gateway does not fully type -- which
// would silently drop fields a caller can currently see.
extension Request: @unchecked Sendable {}

/// An Eventium API client.
public final class Client: @unchecked Sendable {
    public static let version = "0.1.5"

    /// Methods that cannot create an effect, so they need no idempotency key.
    ///
    /// Deliberately NOT `Retry.isIdempotent`'s list, which also contains PUT
    /// and DELETE: those are idempotent but NOT safe, they do create effects,
    /// and the gateway's idempotency layer claims them like any other write.
    public static let safeMethods = ["GET", "HEAD", "OPTIONS"]

    /// Whether `method` can create an effect, and so needs a key.
    public static func needsIdempotencyKey(_ method: String) -> Bool {
        !safeMethods.contains(method.uppercased())
    }

    /// Mints an `Idempotency-Key`.
    ///
    /// Minted ONCE PER LOGICAL CALL and re-sent across this SDK's own
    /// retries, so a retried write is deduplicated by the gateway rather
    /// than applied twice.
    public static func newIdempotencyKey() -> String {
        UUID().uuidString.lowercased()
    }

    private let configuration: Configuration
    private let resolvedBaseURL: String
    private let session: URLSession

    /// Builds a client.
    ///
    /// - Throws: ``EventiumError/configuration(_:)`` when a credential
    ///   would travel over plaintext to a non-loopback host, when the base
    ///   URL carries userinfo, or when a credential header was supplied
    ///   through `defaultHeaders`.
    public init(_ configuration: Configuration = Configuration()) throws {
        self.configuration = configuration
        self.resolvedBaseURL = try configuration.validated()

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.timeoutIntervalForRequest = configuration.requestTimeout
        sessionConfiguration.httpAdditionalHeaders = [:]
        // Redirects are decided here, not by URLSession, so refusing one is
        // a typed error naming the destination rather than a silent follow.
        // Test seam. URLProtocol.registerClass() registers with the shared
        // URL loading system and does NOT reach a session built from its own
        // configuration, so the scripted protocol never intercepted and every
        // transport test failed with "cannot find host" -- against the real
        // internet. Internal, so a consumer cannot reach it.
        if let injected = Client.testProtocolClasses {
            sessionConfiguration.protocolClasses =
                injected + (sessionConfiguration.protocolClasses ?? [])
        }
        self.session = URLSession(
            configuration: sessionConfiguration,
            delegate: RedirectRefuser(),
            delegateQueue: nil
        )
    }

    /// URLProtocol subclasses inserted ahead of the system's, for tests.
    ///
    /// `nonisolated(unsafe)` because it is written once by a test before any
    /// client exists. It is internal: nothing a consumer can set.
    nonisolated(unsafe) internal static var testProtocolClasses: [AnyClass]?

    /// A client from an API key, with every other default.
    public static func withAPIKey(_ key: String) throws -> Client {
        try Client(Configuration(credential: .apiKey(key)))
    }

    /// A client configured entirely from the environment.
    public static func fromEnvironment() throws -> Client {
        try Client(.fromEnvironment())
    }

    public var baseURL: String { resolvedBaseURL }

    /// Whether a credential is *configured* -- not whether it is accepted.
    /// Only a request establishes that; see ``Me/verifyCredential()``.
    public var isAuthenticated: Bool { configuration.credential != nil }

    public var contractVersion: String { Contract.version }

    func log(_ message: String) { configuration.logger?(message) }

    func url(for request: Request) throws -> URL {
        var components = URLComponents(string: resolvedBaseURL + request.path)
        if !request.query.isEmpty {
            components?.queryItems = request.query
                .sorted { $0.key < $1.key }
                .map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components?.url else {
            throw EventiumError.invalidArgument("could not build a URL for \(request.path)")
        }
        return url
    }

    func urlRequest(for request: Request) throws -> URLRequest {
        var message = URLRequest(url: try url(for: request))
        message.httpMethod = request.method.uppercased()
        message.setValue(request.accept, forHTTPHeaderField: "Accept")
        message.setValue(
            configuration.userAgent ?? "eventium-swift/\(Client.version)",
            forHTTPHeaderField: "User-Agent"
        )
        for (name, value) in configuration.defaultHeaders {
            message.setValue(value, forHTTPHeaderField: name)
        }
        if let credential = configuration.credential {
            message.setValue(credential.header.value, forHTTPHeaderField: credential.header.name)
        }
        if let key = request.idempotencyKey, !key.isEmpty {
            message.setValue(key, forHTTPHeaderField: "Idempotency-Key")
        }
        if let id = request.requestID, !id.isEmpty {
            message.setValue(id, forHTTPHeaderField: "X-Request-ID")
        }
        if let body = request.body {
            message.httpBody = try JSONSerialization.data(withJSONObject: body)
            message.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return message
    }

    /// Sends a request and decodes the JSON response.
    public func send(_ request: Request) async throws -> Any? {
        // The caller's key and the key that goes on the wire are tracked
        // SEPARATELY, and the distinction is load-bearing twice over.
        //
        // ON THE WIRE: every non-safe request carries one. The contract
        // declares the header required on only five operations, but the
        // gateway enforces it far more widely -- unified_chat's
        // IdempotencyService.claim() takes `required: bool = True` and is
        // called from dozens of handlers across chat, media, assets,
        // resources, marketplace and the guest runtime. An SDK that
        // implemented the contract exactly would still omit the header on
        // paths that refuse without it, and would break again the day a new
        // handler is added. The product's own web client takes this same
        // approach and does not consult the contract at all: it sets the
        // header on every non-GET/HEAD request, in all three transports.
        //
        // FOR RETRY: only a CALLER-SUPPLIED key unlocks the automatic replay
        // of a non-idempotent request. A minted key must NOT, because the SDK
        // minting one for every POST would otherwise silently switch on
        // auto-retry for every write on every path -- including those where
        // there is no evidence the server keeps a claim to deduplicate
        // against, which makes the "safe replay" a genuine duplicate write.
        // So the observable retry behaviour of this SDK is UNCHANGED by the
        // header becoming unconditional. Only the header changed.
        let callerKey = (request.idempotencyKey?.isEmpty == false)
            ? request.idempotencyKey
            : nil
        var wire = request
        if callerKey == nil, Client.needsIdempotencyKey(request.method) {
            wire.idempotencyKey = Client.newIdempotencyKey()
        }

        var attempt = 0
        while true {
            let credential = configuration.credential.map {
                // The header NAME plus a mask. Never the value, and never
                // any other header's value.
                "\($0.header.name):\(Redaction.mask($0.header.value))"
            } ?? "none"
            log("eventium request method=\(request.method) url=\(try url(for: request)) "
                + "credential=\(credential) attempt=\(attempt)")

            do {
                return try await perform(wire)
            } catch let failure as EventiumError {
                guard Retry.shouldRetry(
                    failure,
                    method: request.method,
                    // callerKey, NOT wire.idempotencyKey. A key this SDK
                    // minted is not the caller accepting a replay.
                    idempotencyKey: callerKey,
                    attempt: attempt,
                    maxRetries: configuration.retry.maxRetries
                ) else { throw failure }

                let wait = Retry.backoff(
                    configuration.retry,
                    attempt: attempt,
                    stated: failure.apiError?.retryAfter
                )
                log("eventium retry attempt=\(attempt + 1) in=\(wait)s reason=\(failure)")
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                attempt += 1
            }
        }
    }

    private func perform(_ request: Request) async throws -> Any? {
        let message = try urlRequest(for: request)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.dataCompat(for: message)
        } catch {
            throw EventiumError.transport(
                "\(request.method) \(request.path) failed before a response arrived: \(error)")
        }

        guard let http = response as? HTTPURLResponse else {
            throw EventiumError.transport("the response was not HTTP")
        }

        let header = { (name: String) -> String? in
            http.allHeaderFields
                .first { ($0.key as? String)?.lowercased() == name }?
                .value as? String
        }

        if (300..<400).contains(http.statusCode) {
            let location = header("location") ?? ""
            if !configuration.followRedirects {
                log("eventium refused a redirect to \(location)")
                throw EventiumError.unexpectedRedirect(location)
            }
            // Even when enabled, only same-origin: a redirect that changes
            // host would carry the credential somewhere the caller never
            // named.
            if !location.hasPrefix(resolvedBaseURL) {
                log("eventium refused a cross-origin redirect to \(location)")
                throw EventiumError.unexpectedRedirect(location)
            }
        }

        var decoded: Any?
        if !data.isEmpty {
            // A gateway error page is commonly not JSON. The status still
            // has to be reported.
            decoded = try? JSONSerialization.jsonObject(with: data)
        }

        if (200..<300).contains(http.statusCode) { return decoded }

        throw EventiumError.api(APIError.from(
            status: http.statusCode,
            body: decoded,
            requestID: header("x-request-id"),
            retryAfterHeader: header("retry-after")
        ))
    }

    // MARK: - Namespaces

    public var health: Health { Health(self) }
    public var platform: Platform { Platform(self) }
    public var me: Me { Me(self) }
    public var apiKeys: APIKeys { APIKeys(self) }
    public var webhooks: Webhooks { Webhooks(self) }
    public var chat: Chat { Chat(self) }
    public var mcp: MCP { MCP(self) }
    public var skills: Skills { Skills(self) }
    public var marketplace: Marketplace { Marketplace(self) }
    public var documents: Documents { Documents(self) }
    public var media: Media { Media(self) }
    public var workspaces: Workspaces { Workspaces(self) }

    var streamTimeout: TimeInterval { configuration.streamTimeout }
    var urlSession: URLSession { session }
}

/// Keeps the credential out of string interpolation.
extension Client: CustomStringConvertible {
    public var description: String {
        let credential = configuration.credential.map(\.description) ?? "none"
        return "Eventium.Client(baseURL: \(resolvedBaseURL), credential: \(credential), "
            + "contract: \(Contract.version))"
    }
}

/// Refuses every redirect at the session level.
///
/// The decision is made in `perform`, which can name the destination in a
/// typed error. This delegate exists so URLSession does not quietly follow
/// one first, which would send the credential before anything could object.
private final class RedirectRefuser: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
