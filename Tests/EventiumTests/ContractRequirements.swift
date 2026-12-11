// The contract-required-parameter guard for the scripted test gateway.
//
// Copyright 2026 Titan Virtual Corp.
// SPDX-License-Identifier: Apache-2.0
//
// WHY THIS EXISTS, and it is the whole reason the suite was not worth what it
// appeared to be worth.
//
// `ScriptedProtocol` replays a response per request index and inspects
// NOTHING: not the method, not the path, not the headers, not the body. The
// suite was green across every release while POST /api/chat/threads answered
// 422 VALIDATION_FAILED against the real service for want of an
// Idempotency-Key the SDK never sent. Eleven green SDK suites certified that
// defect through four releases on exactly this mechanism.
//
// A mock that does not enforce the contract's required parameters certifies
// conformance it never tested, and that is WORSE than having no mock, because
// it produces evidence. So the scripted gateway now refuses what the deployed
// gateway refuses, with the refusal copied from the live response rather than
// invented: status 422, code VALIDATION_FAILED, the offending field named in
// details.field.

import Foundation
@testable import Eventium

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The contract's required HEADER parameters, keyed by "METHOD templated/path".
enum ContractRequirements {

    /// Follows a local `$ref` to the node it names.
    ///
    /// EVERY parameter in this contract is declared through a `$ref`, so code
    /// that reads an operation's `parameters` list inline sees objects with no
    /// `name`, no `in` and no `required` -- it finds ZERO required headers and
    /// reports a clean result. That blindness is the mechanism by which the
    /// SDK shipped four releases without a header the gateway enforces, so
    /// resolving is not a nicety here.
    static func resolve(_ node: Any?, in document: [String: Any], depth: Int = 0) -> Any? {
        var current = node
        var step = depth
        while let object = current as? [String: Any],
              let ref = object["$ref"] as? String,
              step < 10 {
            step += 1
            guard ref.hasPrefix("#/") else { return current }
            var cursor: Any? = document
            for rawPart in ref.dropFirst(2).split(separator: "/") {
                let part = String(rawPart)
                    .replacingOccurrences(of: "~1", with: "/")
                    .replacingOccurrences(of: "~0", with: "~")
                guard let dictionary = cursor as? [String: Any],
                      let next = dictionary[part] else { return current }
                cursor = next
            }
            current = cursor
        }
        return current
    }

    /// Derived from the pinned contract, never hand-listed.
    ///
    /// A hand-listed set goes stale the first time the contract grows an
    /// operation, and goes stale silently.
    static let requiredHeaders: [String: [String]] = {
        let document = Contract.document
        guard let paths = document["paths"] as? [String: Any] else {
            // Loud, not silent. A guard that cannot read the contract it
            // enforces must not quietly degrade into the permissive mock this
            // replaced -- that is precisely the failure being fixed.
            fatalError("the test gateway cannot read the pinned contract, so it "
                       + "cannot enforce required parameters")
        }
        let verbs = ["get", "post", "put", "patch", "delete", "head", "options"]
        var out: [String: [String]] = [:]
        for (templated, rawItem) in paths {
            guard let item = resolve(rawItem, in: document) as? [String: Any] else { continue }
            let shared = (item["parameters"] as? [Any] ?? [])
                .compactMap { resolve($0, in: document) as? [String: Any] }
            for (verb, rawOperation) in item where verbs.contains(verb.lowercased()) {
                guard let operation = resolve(rawOperation, in: document) as? [String: Any]
                else { continue }
                let own = (operation["parameters"] as? [Any] ?? [])
                    .compactMap { resolve($0, in: document) as? [String: Any] }
                let names = (shared + own).compactMap { parameter -> String? in
                    guard parameter["in"] as? String == "header",
                          parameter["required"] as? Bool == true,
                          let name = parameter["name"] as? String else { return nil }
                    return name
                }
                if !names.isEmpty {
                    out["\(verb.uppercased()) \(templated)"] = Array(Set(names)).sorted()
                }
            }
        }
        return out
    }()

    /// Every templated path the requirement table mentions.
    static let templates: [String] = Array(Set(requiredHeaders.keys.map {
        String($0.drop(while: { $0 != " " }).dropFirst())
    }))

    /// The templated contract path a concrete request path corresponds to.
    ///
    /// A literal match wins; otherwise a template whose non-placeholder
    /// segments all match, so `/api/api-keys/abc` is checked against the
    /// requirements of `/api/api-keys/{key_id}`.
    static func template(for concrete: String) -> String? {
        if templates.contains(concrete) { return concrete }
        let actual = concrete.split(separator: "/").map(String.init)
        for candidate in templates {
            let parts = candidate.split(separator: "/").map(String.init)
            guard parts.count == actual.count else { continue }
            var matches = true
            for (index, part) in parts.enumerated() {
                if part.hasPrefix("{") && part.hasSuffix("}") { continue }
                if part != actual[index] { matches = false; break }
            }
            if matches { return candidate }
        }
        return nil
    }

    /// Methods that cannot create an effect, so they need no key.
    static let safeMethods = ["GET", "HEAD", "OPTIONS"]

    /// The field a request is missing, or nil when it satisfies both rules.
    ///
    /// Two rules, deliberately different in kind:
    ///
    /// 1. CONTRACT-DERIVED -- whatever the pinned document requires for this
    ///    operation, with `$ref` resolved.
    /// 2. UNCONDITIONAL -- a non-safe request must carry an `Idempotency-Key`
    ///    whatever path it is on. This cannot be derived from the contract,
    ///    because the contract UNDERSTATES it: it declares the header required
    ///    on five operations, while the gateway's `IdempotencyService.claim()`
    ///    takes `required: bool = True` and is called from dozens of handlers.
    ///    An SDK that implemented the contract exactly would still be refused
    ///    on paths the contract does not mark, which is why the assertion the
    ///    contract cannot express is written out by hand -- and only here, for
    ///    the rule itself, never for the per-operation set.
    static func missingField(method: String, path: String, headers: [String: String]) -> String? {
        let upper = method.uppercased()
        let lowered = Dictionary(
            headers.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { first, _ in first })

        if let templated = template(for: path),
           let required = requiredHeaders["\(upper) \(templated)"] {
            for name in required {
                if (lowered[name.lowercased()] ?? "")
                    .trimmingCharacters(in: .whitespaces).isEmpty {
                    return name
                }
            }
        }

        if !safeMethods.contains(upper) {
            if (lowered["idempotency-key"] ?? "")
                .trimmingCharacters(in: .whitespaces).isEmpty {
                return "Idempotency-Key"
            }
        }
        return nil
    }

    /// The live 422, copied from the deployed gateway rather than invented.
    static func refusal(field: String) -> String {
        let payload: [String: Any] = [
            "error": [
                "code": "VALIDATION_FAILED",
                "message": "\(field) is required.",
                "retryable": false,
                "details": ["field": field],
            ] as [String: Any],
        ]
        let data = try! JSONSerialization.data(withJSONObject: payload)
        return String(data: data, encoding: .utf8)!
    }
}
