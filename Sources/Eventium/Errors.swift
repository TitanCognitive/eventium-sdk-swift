// One error type over three wire dialects.
//
// Copyright 2026 Titan Virtual Corp.
// SPDX-License-Identifier: Apache-2.0
//
// The gateway speaks three and documents one:
//
//   1. eventium.error.v1 -- {"error": {"code", "message", "retryable", ...}},
//      the documented envelope.
//   2. A flat {"error": "Invalid API key"}, produced by the credential layer
//      before any handler runs. Every 401 looks like this.
//   3. The framework's own {"code": 405, "message": ...} for an unrouted path.
//
// A client that understands only the documented envelope reports every
// authentication failure as "unknown error".

import Foundation

/// A non-2xx response, normalised across all three dialects.
public struct APIError: Sendable, Equatable {
    /// The HTTP status.
    public let status: Int

    /// The server's code, or a synthetic `HTTP_<status>`.
    public let code: String

    public let message: String

    /// Whether a retry may succeed. Read it together with
    /// ``retryableStated``: the gateway answers 503 both for a transient
    /// failure and for a permanently closed entitlement gate, so this is
    /// only trustworthy when the server actually said it.
    public let retryable: Bool

    /// `true` when the *server* stated it; `false` when this SDK inferred
    /// it from the status.
    public let retryableStated: Bool

    public let requestID: String?

    /// The capability a 403 named, if it named one.
    public let capability: String?

    public let retryAfter: TimeInterval?

    /// Statuses this SDK retries when the server made no statement.
    ///
    /// 503 is here, and that is exactly why ``retryableStated`` exists: a
    /// 503 from a fail-closed entitlement gate is permanent, and only the
    /// server can say which kind it is.
    static func statusIsRetryable(_ status: Int) -> Bool {
        [408, 425, 429, 500, 502, 503, 504].contains(status)
    }

    static func from(
        status: Int,
        body: Any?,
        requestID: String?,
        retryAfterHeader: String?
    ) -> APIError {
        var code = ""
        var message = ""
        var retryable = false
        var retryableStated = false
        var capability: String?
        var retryAfter: TimeInterval?
        var resolvedRequestID = requestID

        let object = body as? [String: Any]
        let error = object?["error"]

        if let envelope = error as? [String: Any] {
            // Dialect 1: the documented envelope.
            code = envelope["code"] as? String ?? ""
            message = envelope["message"] as? String ?? ""
            if let stated = envelope["retryable"] as? Bool {
                retryable = stated
                retryableStated = true
            }
            capability = envelope["capability"] as? String
            if resolvedRequestID?.isEmpty ?? true {
                resolvedRequestID = envelope["request_id"] as? String
            }
            if let seconds = envelope["retry_after"] as? Double {
                retryAfter = seconds
            }
        } else if let flat = error as? String {
            // Dialect 2: the flat credential-layer string.
            message = flat
        } else if let framework = object {
            // Dialect 3: the framework's own shape. Its "code" is an
            // integer status, not a string code, so it is not used as one
            // -- that would produce codes like "405" that collide with
            // nothing and mean nothing.
            message = framework["message"] as? String ?? ""
        }

        if retryAfter == nil, let header = retryAfterHeader, let seconds = Double(header) {
            // Only delta-seconds. The HTTP-date form is ignored on purpose:
            // acting on an absolute timestamp means trusting the client
            // clock, and a skewed clock turns a polite wait into a hot loop.
            retryAfter = seconds
        }
        if message.isEmpty { message = "HTTP \(status)" }
        if code.isEmpty { code = "HTTP_\(status)" }
        if !retryableStated { retryable = statusIsRetryable(status) }

        return APIError(
            status: status,
            code: code,
            message: message,
            retryable: retryable,
            retryableStated: retryableStated,
            requestID: resolvedRequestID,
            capability: capability,
            retryAfter: retryAfter
        )
    }
}

/// Everything this package can fail with.
public enum EventiumError: Error, Sendable {
    /// A local misconfiguration. No request was sent.
    case configuration(String)

    /// An argument was empty or malformed. No request was sent.
    case invalidArgument(String)

    /// No HTTP response was produced.
    case transport(String)

    /// A non-2xx response.
    case api(APIError)

    /// A 2xx body was not what the contract describes.
    case decoding(String)

    /// A stream failed *after* its 200. A 200 is not a completed turn.
    case stream(String)

    /// A redirect was refused. Following it would have sent the credential
    /// to a host the caller never named.
    case unexpectedRedirect(String)

    /// The API error, when this was one.
    public var apiError: APIError? {
        if case .api(let error) = self { return error }
        return nil
    }

    /// Whether retrying could help. Transport failures qualify; an API
    /// error answers for itself.
    public var isRetryable: Bool {
        switch self {
        case .api(let error): return error.retryable
        case .transport: return true
        default: return false
        }
    }
}

extension EventiumError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .configuration(let detail): return "configuration error: \(detail)"
        case .invalidArgument(let detail): return "invalid argument: \(detail)"
        case .transport(let detail): return "transport error: \(detail)"
        case .decoding(let detail): return "could not decode the response: \(detail)"
        case .stream(let detail): return "stream error: \(detail)"
        case .unexpectedRedirect(let location): return "refused a redirect to \(location)"
        case .api(let error):
            var text = "[\(error.status) \(error.code)] \(error.message)"
            if let requestID = error.requestID, !requestID.isEmpty {
                text += " (request_id=\(requestID))"
            }
            return text
        }
    }
}

extension EventiumError: LocalizedError {
    public var errorDescription: String? { description }
}
