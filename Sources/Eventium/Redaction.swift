// Secret redaction for logs and error text.
//
// Copyright 2026 Titan Virtual Corp.
// SPDX-License-Identifier: Apache-2.0
//
// A secret is redacted by WHERE it appears, not by trying to recognise it:
// an allow-list of body fields is a fixed, auditable set, whereas a pattern
// that spots "things that look like keys" fails open the first time the
// format changes.
//
// There is no header list here. This client logs no header value at all,
// which is stronger than redacting a set of known names -- a header this
// package has never heard of still cannot leak. The narrower question of
// which headers a caller may not SET is managedCredentialHeaders, and it is
// deliberately only the two this SDK sends itself, matching every other
// official SDK.

import Foundation

enum Redaction {
    static let redacted = "[REDACTED]"

    /// JSON keys whose value is never printed, lower-case.
    ///
    /// The same list every official Eventium SDK uses: a value redacted in
    /// one language must be redacted in all of them.
    static let secretBodyKeys: Set<String> = [
        "key", "api_key", "apikey", "secret", "client_secret",
        "signing_secret", "password", "new_password", "token",
        "access_token", "refresh_token", "id_token", "authorization",
        "session",
    ]

    /// The two headers this SDK sets itself, and so the two a caller may
    /// not set through the configuration.
    static let managedCredentialHeaders: Set<String> = ["authorization", "x-api-key"]

    static func isManagedCredentialHeader(_ name: String) -> Bool {
        managedCredentialHeaders.contains(name.lowercased())
    }

    /// Renders a known credential as a short, non-reusable fingerprint.
    ///
    /// The length is kept because "the key I configured is 0 characters
    /// long" is the single most common cause of a 401, and it cannot be
    /// read off a fully blanked value.
    static func mask(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "[empty]" }
        // Characters, not bytes or scalars: Swift's Character is a grapheme
        // cluster, so a flag or a combined emoji is never cut in half.
        let count = value.count
        let keep = 4
        if count <= keep { return "[redacted, len=\(count)]" }
        return "\(value.prefix(keep))...[redacted, len=\(count)]"
    }

    /// Replaces the value of every secret key, at any depth.
    static func redactBody(_ value: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for (key, inner) in value {
            if secretBodyKeys.contains(key.lowercased()) {
                out[key] = redacted
            } else {
                out[key] = redactAny(inner)
            }
        }
        return out
    }

    private static func redactAny(_ value: Any) -> Any {
        if let object = value as? [String: Any] { return redactBody(object) }
        // Arrays are walked too. A list of credential objects is exactly
        // the shape the API-keys listing returns, so stopping at the top
        // level would redact nothing on the one response that most needs it.
        if let array = value as? [Any] { return array.map(redactAny) }
        return value
    }
}
