// Client configuration, and the credential rules it enforces.
//
// Copyright 2026 Titan Virtual Corp.
// SPDX-License-Identifier: Apache-2.0
//
// Every rule here is a refusal rather than a warning. A credential sent
// somewhere it should not go cannot be un-sent, so the only useful time to
// object is before the request exists.

import Foundation

/// How a credential is presented.
public enum Credential: Sendable, Equatable {
    /// A developer key, sent as `X-Api-Key`.
    case apiKey(String)

    /// A token, sent as `Authorization: Bearer`.
    case bearerToken(String)

    var header: (name: String, value: String) {
        switch self {
        case .apiKey(let key): return ("X-Api-Key", key)
        case .bearerToken(let token): return ("Authorization", "Bearer \(token)")
        }
    }
}

// Hand-written so a credential cannot reach a log through string
// interpolation of a configuration.
extension Credential: CustomStringConvertible {
    public var description: String {
        "\(header.name): \(Redaction.mask(header.value))"
    }
}

/// Retry behaviour.
public struct RetryPolicy: Sendable, Equatable {
    public var maxRetries: Int
    public var initialBackoff: TimeInterval
    public var maxBackoff: TimeInterval
    /// Cap on a server-supplied `Retry-After`, so a mistaken or hostile
    /// header cannot park a caller for an hour.
    public var maxRetryAfter: TimeInterval

    public init(
        maxRetries: Int = 3,
        initialBackoff: TimeInterval = 0.5,
        maxBackoff: TimeInterval = 8,
        maxRetryAfter: TimeInterval = 30
    ) {
        self.maxRetries = maxRetries
        self.initialBackoff = initialBackoff
        self.maxBackoff = maxBackoff
        self.maxRetryAfter = maxRetryAfter
    }
}

/// A logging sink. Every line handed to it has already been redacted.
public typealias Logger = @Sendable (String) -> Void

/// Client configuration. Validated by ``Configuration/validated()``.
public struct Configuration: Sendable {
    public static let defaultBaseURL = "https://api.eventium.ai"

    public var baseURL: String
    public var credential: Credential?
    public var requestTimeout: TimeInterval
    /// Separate from the request timeout: a streamed turn is legitimately
    /// long, while a connect that takes as long is broken.
    public var streamTimeout: TimeInterval
    public var retry: RetryPolicy
    /// Off by default. A redirect can move a request to another host, and
    /// the credential goes with it.
    public var followRedirects: Bool
    public var userAgent: String?
    public var defaultHeaders: [String: String]
    public var logger: Logger?

    public init(
        baseURL: String = Configuration.defaultBaseURL,
        credential: Credential? = nil,
        requestTimeout: TimeInterval = 30,
        streamTimeout: TimeInterval = 300,
        retry: RetryPolicy = RetryPolicy(),
        followRedirects: Bool = false,
        userAgent: String? = nil,
        defaultHeaders: [String: String] = [:],
        logger: Logger? = nil
    ) {
        self.baseURL = baseURL
        self.credential = credential
        self.requestTimeout = requestTimeout
        self.streamTimeout = streamTimeout
        self.retry = retry
        self.followRedirects = followRedirects
        self.userAgent = userAgent
        self.defaultHeaders = defaultHeaders
        self.logger = logger
    }

    /// Reads `EVENTIUM_API_KEY`, `EVENTIUM_BEARER_TOKEN` and
    /// `EVENTIUM_BASE_URL`. Values already set win.
    public static func fromEnvironment() -> Configuration {
        var configuration = Configuration()
        let environment = ProcessInfo.processInfo.environment
        if let key = environment["EVENTIUM_API_KEY"], !key.isEmpty {
            configuration.credential = .apiKey(key)
        } else if let token = environment["EVENTIUM_BEARER_TOKEN"], !token.isEmpty {
            configuration.credential = .bearerToken(token)
        }
        if let base = environment["EVENTIUM_BASE_URL"], !base.isEmpty {
            configuration.baseURL = base
        }
        return configuration
    }

    /// Validates and returns the normalised base URL.
    func validated() throws -> String {
        var base = baseURL
        while base.hasSuffix("/") { base.removeLast() }

        guard base.hasPrefix("http://") || base.hasPrefix("https://") else {
            throw EventiumError.configuration(
                "the base URL must be http:// or https://, got \"\(base)\"")
        }
        guard let url = URL(string: base), let host = url.host else {
            throw EventiumError.configuration("the base URL is not a URL: \"\(base)\"")
        }
        if url.user != nil || url.password != nil {
            // userinfo in the authority is a credential in a URL, which
            // ends up in logs, proxies and Referer headers.
            throw EventiumError.configuration(
                "the base URL must not carry credentials in the URL")
        }

        if let credential {
            switch credential {
            case .apiKey(let key) where key.trimmingCharacters(in: .whitespaces).isEmpty:
                throw EventiumError.configuration("the API key is blank")
            case .bearerToken(let token)
                where token.trimmingCharacters(in: .whitespaces).isEmpty:
                throw EventiumError.configuration("the bearer token is blank")
            default:
                break
            }
            if url.scheme == "http" && !Configuration.isLoopback(host) {
                throw EventiumError.configuration(
                    "refusing to send a credential over plaintext to \(base). "
                    + "Use https://, or a loopback host for local testing.")
            }
        }

        for name in defaultHeaders.keys where Redaction.isManagedCredentialHeader(name) {
            throw EventiumError.configuration(
                "\(name) cannot be set through defaultHeaders: a credential supplied "
                + "this way bypasses the plaintext check. Use the credential property.")
        }

        return base
    }

    /// Whether the host is one a plaintext credential may reach.
    ///
    /// Exact matches only: `127.evil.com` and `localhost.evil.com` are not
    /// loopback, and a prefix test would say they were.
    static func isLoopback(_ host: String) -> Bool {
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if ["localhost", "::1", "0.0.0.0"].contains(bare) { return true }
        guard bare.hasPrefix("127.") else { return false }
        let parts = bare.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }
}
