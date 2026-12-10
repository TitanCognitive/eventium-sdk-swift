// The SDK is checked against the pinned contract, not against itself.
//
// Copyright 2026 Titan Virtual Corp.
// SPDX-License-Identifier: Apache-2.0
//
// testEveryContractCollectionKeyIsRecognised is the one that matters. It
// DERIVES the required set of page collection keys from the document rather
// than trusting Page.collectionKeys to be complete, because that list being
// trusted is exactly how SDK-DEFECT-01 happened: "keys" was missing from it
// in all four SDKs that existed, the API-keys listing returned an empty
// collection from a perfectly good response, and three green suites
// certified the bug because every fixture had been written from the code
// instead of from the contract.

import XCTest
@testable import Eventium

final class ContractTests: XCTestCase {
    /// How deep `$ref` chains are followed. A cycle must fail, not recurse.
    private static let maxRefDepth = 8

    private func resolve(
        _ root: [String: Any], _ schema: [String: Any]?, _ depth: Int
    ) -> [String: Any]? {
        guard let schema, depth <= Self.maxRefDepth else { return nil }
        let prefix = "#/components/schemas/"
        if let reference = schema["$ref"] as? String, reference.hasPrefix(prefix) {
            let name = String(reference.dropFirst(prefix.count))
            let components = root["components"] as? [String: Any]
            let schemas = components?["schemas"] as? [String: Any]
            return resolve(root, schemas?[name] as? [String: Any], depth + 1)
        }
        return schema
    }

    /// Every array-valued property of a 2xx response body in the contract.
    private func contractCollectionKeys() -> [String] {
        let root = Contract.document
        var found = Set<String>()

        for (_, item) in root["paths"] as? [String: Any] ?? [:] {
            guard let operations = item as? [String: Any] else { continue }
            for (_, operation) in operations {
                guard let operation = operation as? [String: Any],
                      let responses = operation["responses"] as? [String: Any] else { continue }
                for (status, response) in responses where status.hasPrefix("2") {
                    guard let response = response as? [String: Any],
                          let content = response["content"] as? [String: Any],
                          let media = content["application/json"] as? [String: Any],
                          let resolved = resolve(root, media["schema"] as? [String: Any], 0),
                          let properties = resolved["properties"] as? [String: Any]
                    else { continue }
                    for (name, property) in properties {
                        let resolvedProperty = resolve(root, property as? [String: Any], 0)
                        if resolvedProperty?["type"] as? String == "array" {
                            found.insert(name)
                        }
                    }
                }
            }
        }
        return found.sorted()
    }

    func testTheContractStillDeclaresCollectionsToFind() {
        // Guard the guard, asserted FIRST rather than relying on a
        // neighbouring test to notice. A derivation that silently stops
        // matching the document's shape requires nothing, and a requirement
        // of nothing is satisfied by anything -- which reads as green and
        // is worse than having no guard at all.
        let derived = contractCollectionKeys()
        XCTAssertGreaterThanOrEqual(
            derived.count, 5,
            "the derivation found only \(derived.count) collection keys (\(derived)); it "
            + "has stopped matching the document's shape, so the guard below would "
            + "require nothing")
        XCTAssertTrue(
            derived.contains("keys"),
            "the contract declares the API-keys listing with a `keys` array; a "
            + "derivation that cannot see it cannot protect against SDK-DEFECT-01")
    }

    func testEveryContractCollectionKeyIsRecognised() {
        let derived = contractCollectionKeys()
        XCTAssertFalse(derived.isEmpty, "nothing derived; see the companion test")

        let missing = derived.filter { !Page.collectionKeys.contains($0) }
        XCTAssertTrue(
            missing.isEmpty,
            "the page reader does not recognise \(missing), so those operations would "
            + "return an empty collection from a successful response. Append them to "
            + "collectionKeys -- append, never insert, because precedence is "
            + "observable for a response carrying two.")
    }

    func testTheRecognisedSetIsASupersetNotAnEqualSet() {
        // Deliberately NOT equality. Several entries are observed gateway
        // behaviour the contract does not type, and tightening this would
        // delete tolerance the SDK needs.
        XCTAssertGreaterThan(Page.collectionKeys.count, contractCollectionKeys().count)
    }

    func testTheAPIKeysCollectionIsReadByCount() {
        // The defect returned an EMPTY collection rather than a wrong one,
        // so the assertion is on the count. Checking items[0]["id"] cannot
        // tell "empty" from "absent".
        let page: [String: Any] = ["keys": [["id": "k1"], ["id": "k2"]]]
        XCTAssertEqual(Page.items(page).count, 2)
        XCTAssertEqual(Page.field(Page.items(page).first, "id"), "k1")
    }

    func testANonArrayValueIsNotMistakenForAPage() {
        // "keys" is an ordinary English word.
        let bodies: [[String: Any]] = [
            ["keys": "piano"],
            ["keys": ["a": 1]],
            ["unrelated": 1],
        ]
        for body in bodies {
            XCTAssertTrue(Page.items(body).isEmpty, "treated as a page: \(body)")
        }
    }

    func testKeysHasTheLowestPrecedence() {
        // Appended, not inserted: a response carrying both resolves exactly
        // as it did before "keys" existed.
        let page: [String: Any] = ["items": [1], "keys": [1, 2, 3]]
        XCTAssertEqual(Page.items(page).count, 1)
    }

    func testEveryPathIsPublished() {
        XCTAssertFalse(APIPaths.all.isEmpty, "the path table is empty")
        for (name, template) in APIPaths.all {
            XCTAssertTrue(
                Contract.publishes(template),
                "\(name) -> \(template) is not in the published contract")
        }
    }

    func testTheContractPublishesThirtyFourPaths() {
        // 37 since 2026-12-02: the contract grew to 37 paths / 42 operations on 2026-12-02 (Developer Agent Gateway)
        XCTAssertEqual(Contract.paths.count, 37)
        XCTAssertEqual(Contract.version, "2026-12-09.3")
    }

    func testNoProjectsOperationIsClaimed() {
        let published = Contract.paths
        XCTAssertFalse(published.isEmpty, "no paths parsed; this assertion would be vacuous")
        for path in published {
            XCTAssertFalse(path.contains("project"), "the contract now publishes \(path)")
        }
        for template in APIPaths.all.values {
            XCTAssertFalse(template.contains("/projects"))
        }
    }

    // MARK: - Cross-language parity

    /// Reads a sibling SDK's source, or signals that the check did not run.
    ///
    /// A skipped parity test and a passing one are indistinguishable in a
    /// summary line. Skipping is still correct when the Python source
    /// genuinely is absent -- a published package ships alone -- so
    /// EVENTIUM_SDK_PARITY_REQUIRED=1 turns it into a failure wherever the
    /// comparison is supposed to happen. CI sets it.
    private func pythonSource(_ relative: String) throws -> String {
        var directory = URL(fileURLWithPath: #filePath)
        for _ in 0..<8 {
            directory = directory.deletingLastPathComponent()
            let candidate = directory.appendingPathComponent(relative)
            if let text = try? String(contentsOf: candidate, encoding: .utf8) {
                return text
            }
        }
        if ProcessInfo.processInfo.environment["EVENTIUM_SDK_PARITY_REQUIRED"] == "1" {
            XCTFail(
                "EVENTIUM_SDK_PARITY_REQUIRED is set, but the Python SDK source "
                + "\(relative) was not found, so this cross-language check did not run")
        }
        // XCTSkip, not `return nil` with the caller bailing out: a bare return
        // reports the test as PASSED, and a pass that asserted nothing is
        // indistinguishable from a real one in a summary line. The .NET SDK
        // shipped exactly that, found by the Kotlin session. XCTest can report
        // a dynamic skip, so this one says so honestly.
        throw XCTSkip(
            "the Python SDK source \(relative) is not present, so this "
            + "cross-language check did NOT run")
    }

    func testPathTableMatchesPythonSDK() throws {
        let source = try pythonSource("python/src/eventium/resources/_shared.py")
        guard let marker = source.range(of: "PATHS: Dict[str, str] = {") else {
            return XCTFail("the Python PATHS table moved")
        }

        // Terminate on a "}" in the first column, not the first "}" in the
        // text: several values contain a {placeholder}.
        var python: [String: String] = [:]
        for line in source[marker.upperBound...].split(separator: "\n", omittingEmptySubsequences: false) {
            if line == "}" { break }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("\"") else { continue }
            let parts = trimmed.split(separator: ":", maxSplits: 1).map {
                $0.trimmingCharacters(in: CharacterSet(charactersIn: " ,\""))
            }
            if parts.count == 2 { python[parts[0]] = parts[1] }
        }

        XCTAssertGreaterThanOrEqual(
            python.count, 20,
            "parsed only \(python.count) entries from the Python table; the parser is "
            + "broken, not the tables")
        XCTAssertEqual(python, APIPaths.all, "the path tables have diverged")
    }

    func testRedactionListMatchesPythonSDK() throws {
        let source = try pythonSource("python/src/eventium/_redaction.py")
        guard let marker = source.range(of: "SECRET_BODY_KEYS = frozenset(") else {
            return XCTFail("SECRET_BODY_KEYS moved in the Python source")
        }
        let tail = source[marker.upperBound...]
        guard let end = tail.firstIndex(of: ")") else {
            return XCTFail("the Python literal is unterminated")
        }

        var python = Set<String>()
        for line in tail[..<end].split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
            if trimmed.hasPrefix("\"") {
                python.insert(trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
            }
        }

        XCTAssertGreaterThanOrEqual(
            python.count, 5,
            "parsed only \(python.count) names; the parser is broken, not the lists")
        XCTAssertEqual(python, Redaction.secretBodyKeys, "the redaction lists have diverged")
    }
}
