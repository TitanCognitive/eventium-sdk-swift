// Resolving the collection out of a page response.
//
// Copyright 2026 Titan Virtual Corp.
// SPDX-License-Identifier: Apache-2.0
//
// The gateway does not use one property name for every collection. Which
// name a given operation uses is part of the contract, and a client that
// hardcodes one is correct for one endpoint and silently empty for the rest.

import Foundation

public enum Page {
    /// Keys the gateway has used for a page's collection, in precedence
    /// order.
    ///
    /// New keys are **appended, never inserted**: precedence is observable
    /// behaviour for a response carrying two of them, so inserting one
    /// would silently change which collection an existing caller receives.
    ///
    /// `keys` was missing from this list in all four official SDKs until
    /// 2026-11-12 (SDK-DEFECT-01), which made the API-keys listing return
    /// an empty collection from a perfectly good response --
    /// indistinguishable from an account with no keys. The guard against a
    /// repeat is not vigilance but
    /// `ContractTests.testEveryContractCollectionKeyIsRecognised`, which
    /// derives the required set from the pinned contract instead of
    /// trusting this list to be complete.
    public static let collectionKeys: [String] = [
        "items", "data", "results", "threads", "scopes", "tools",
        "skills", "endpoints", "deliveries", "events", "listings", "keys",
        // api_key_scopes/models added 2026-12-02 with the 37/42 re-pin; appended, never inserted.
        "api_key_scopes", "models",
        // access_overlays/privileged_grants: GET /api/me/capabilities returns the
        // CapabilityDocumentV1 with both as arrays (2026-12-09.3 re-pin). Appended, never inserted.
        "access_overlays", "privileged_grants",
    ]

    /// The collection inside a page response, or an empty array.
    ///
    /// A bare array is a collection. An object is searched for the first
    /// recognised key whose value is **an array** -- the value check
    /// matters because `keys` is an ordinary English word and some other
    /// response may use it for a scalar or an object, which is not a page.
    public static func items(_ page: Any?) -> [Any] {
        if let array = page as? [Any] { return array }
        guard let object = page as? [String: Any] else { return [] }
        for key in collectionKeys {
            if let array = object[key] as? [Any] { return array }
        }
        return []
    }

    /// The opaque cursor for the next page, if there is one.
    public static func nextCursor(_ page: Any?) -> String? {
        guard let object = page as? [String: Any] else { return nil }
        for key in ["next_cursor", "nextCursor", "cursor", "next"] {
            if let cursor = object[key] as? String, !cursor.isEmpty { return cursor }
        }
        return nil
    }

    /// A string field from a decoded object, or the fallback.
    public static func field(_ value: Any?, _ name: String, _ fallback: String = "") -> String {
        guard let object = value as? [String: Any],
              let field = object[name] as? String else { return fallback }
        return field
    }

    /// Whether the gateway reported healthy.
    ///
    /// `/api/health` has answered both `{"status":"ok"}` and `{"ok":true}`
    /// across releases, so both are accepted and anything else reads as not
    /// healthy rather than being guessed at.
    public static func healthIsOK(_ health: Any?) -> Bool {
        guard let object = health as? [String: Any] else { return false }
        if let ok = object["ok"] as? Bool, ok { return true }
        let status = object["status"] as? String
        return status == "ok" || status == "healthy"
    }
}
