// The package's own metadata, checked rather than assumed.
//
// Copyright 2026 Titan Virtual Corp.
// SPDX-License-Identifier: Apache-2.0
//
// Every other official Eventium SDK carries this guard, and it exists because
// packaging defects are invisible to a suite that only exercises code: the
// Python wheel and the npm tarball both shipped without their NOTICE while
// every functional test passed. A licence file on disk is not a licence file
// in the artifact.
//
// It also refuses to ship a URL nobody has opened. This programme published a
// support URL that 404'd, and found platform metadata pointing at a document
// that 403s.

import XCTest
@testable import Eventium

final class MetadataTests: XCTestCase {

    // MARK: - Locating the package

    /// The package root, found by walking up from this file.
    private static func packageRoot() throws -> URL {
        var directory = URL(fileURLWithPath: #filePath)
        for _ in 0..<8 {
            directory = directory.deletingLastPathComponent()
            let manifest = directory.appendingPathComponent("Package.swift")
            if FileManager.default.fileExists(atPath: manifest.path) {
                return directory
            }
        }
        throw XCTSkip("package root not found from \(#filePath)")
    }

    private func read(_ name: String) throws -> String {
        try String(contentsOf: try Self.packageRoot().appendingPathComponent(name),
                   encoding: .utf8)
    }

    /// Every `.swift` file under one of the package's directories.
    private func swiftFiles(in directory: String) throws -> [(name: String, text: String)] {
        let base = try Self.packageRoot().appendingPathComponent(directory)
        guard let enumerator = FileManager.default.enumerator(atPath: base.path) else {
            return []
        }
        var files: [(String, String)] = []
        while let entry = enumerator.nextObject() as? String {
            guard entry.hasSuffix(".swift") else { continue }
            let text = try String(contentsOf: base.appendingPathComponent(entry),
                                  encoding: .utf8)
            files.append((directory + "/" + entry, text))
        }
        return files
    }

    // MARK: - Licensing

    func testTheLicenceAndNoticeShip() throws {
        let licence = try read("LICENSE")
        XCTAssertTrue(licence.contains("Apache License"), "LICENSE is not the Apache text")
        XCTAssertTrue(licence.contains("Version 2.0"), "LICENSE is not version 2.0")

        let notice = try read("NOTICE")
        XCTAssertTrue(notice.contains("Titan Virtual Corp"),
                      "NOTICE does not name the copyright holder")
        XCTAssertFalse(notice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       "NOTICE is empty")
    }

    func testEverySourceCarriesItsSPDXIdentifier() throws {
        let sources = try swiftFiles(in: "Sources") + swiftFiles(in: "Examples")

        // Guard the guard, asserted before the requirement it protects: a walk
        // that finds nothing requires nothing, and a requirement of nothing is
        // satisfied by anything.
        XCTAssertGreaterThanOrEqual(
            sources.count, 9,
            "walked only \(sources.count) source files; the enumeration has stopped "
            + "matching the tree, so the assertion below would be vacuous")

        let missing = sources
            .filter { !$0.text.contains("SPDX-License-Identifier: Apache-2.0") }
            .map(\.name)
        XCTAssertEqual(missing, [], "sources without an SPDX identifier")
    }

    // MARK: - No credentials

    func testNoCredentialLiteralShips() throws {
        let files = try swiftFiles(in: "Sources")
            + swiftFiles(in: "Tests")
            + swiftFiles(in: "Examples")
        XCTAssertGreaterThanOrEqual(
            files.count, 13,
            "scanned only \(files.count) files; the scan is broken, not the tree")

        // A real key, not the token "evk_" appearing in prose.
        let pattern = try NSRegularExpression(pattern: "evk_[A-Za-z0-9]{8,}")
        for file in files {
            let range = NSRange(file.text.startIndex..., in: file.text)
            XCTAssertNil(pattern.firstMatch(in: file.text, range: range),
                         "\(file.name) contains a credential-shaped literal")
        }
    }

    // MARK: - No unverified URLs

    /// URLs allowed to appear in this package, each with the date it was
    /// actually fetched. Adding an entry without fetching it defeats the point.
    private static let verifiedURLs: [String: String] = [
        "https://api.eventium.ai": "2026-11-12, 302",
        "https://api.eventium.ai/keys": "2026-11-12, 200",
        "https://mcp.eventium.ai/mcp": "2026-11-12, 401 fail-closed",
        "https://developer.eventium.ai/docs/integrations/rest-or-mcp.html": "2026-11-12, 200",
        "https://www.apache.org/licenses/LICENSE-2.0": "Apache licence text",
    ]

    /// Known broken. Reappearance is a regression, not a typo.
    private static let knownBadURLs: Set<String> = [
        "https://app.eventium.ai/docs/index.html",  // 403
        "https://github.com/eventium/support",      // never existed; shipped once as a 404
    ]

    func testEveryURLInTheSourcesIsVerified() throws {
        // Sources only. Tests deliberately contain hostile and broken URLs --
        // https://evil.example.com/collect for the redirect refusal,
        // https://user:pass@api.eventium.ai for credential-in-URL rejection,
        // and this file's own knownBadURLs list -- and a guard that forbids
        // them there would forbid testing the behaviour it exists to protect.
        // What ships to a reader is Sources.
        let files = try swiftFiles(in: "Sources") + swiftFiles(in: "Examples")
        // Requires a real host: a dotted name with a letter TLD. The first
        // version matched any scheme prefix, so "https://" and "https://:" --
        // the literals this SDK uses to validate a base URL -- were reported
        // as unverified URLs. A guard that flags its own code as a defect
        // gets switched off.
        // A Swift raw string: `\.` is not a valid escape in an ordinary
        // literal, and writing the pattern through a patch script silently
        // lost one backslash level. `#"..."#` takes the regex verbatim.
        let pattern = try NSRegularExpression(
            pattern: #"https://[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}[A-Za-z0-9._~:/?#@!$&*+,;=%-]*"#)

        var found = Set<String>()
        for file in files {
            let range = NSRange(file.text.startIndex..., in: file.text)
            for match in pattern.matches(in: file.text, range: range) {
                guard let swiftRange = Range(match.range, in: file.text) else { continue }
                var url = String(file.text[swiftRange])
                while let last = url.last, ".,)\"'>".contains(last) {
                    url.removeLast()
                }
                found.insert(url)
            }
        }

        XCTAssertGreaterThanOrEqual(
            found.count, 1,
            "no URL found in Sources at all; the extraction has stopped matching, "
            + "so this check would pass vacuously")

        for url in found.sorted() {
            XCTAssertFalse(Self.knownBadURLs.contains(url),
                           "\(url) is known broken and must not reappear")
            XCTAssertNotNil(
                Self.verifiedURLs[url],
                "\(url) is not on the verified list. Fetch it, then add it with the date.")
        }
    }

    // MARK: - The manifest describes what we publish

    func testThePackageManifestIsWhatWePublish() throws {
        let manifest = try read("Package.swift")
        XCTAssertTrue(manifest.contains("name: \"eventium-swift\""),
                      "the package name changed")
        XCTAssertTrue(manifest.contains("name: \"Eventium\", targets: [\"Eventium\"]"),
                      "the Eventium library product changed")
        XCTAssertTrue(
            manifest.contains("dependencies: []"),
            "a dependency was added, but sdk/LICENSING.md records this package as "
            + "having none. Update the audit before adding one.")
    }

    func testTheChangelogIsNotAPlaceholder() throws {
        let changelog = try read("CHANGELOG.md")
        XCTAssertGreaterThan(changelog.count, 80, "CHANGELOG.md is a stub")
        XCTAssertFalse(changelog.lowercased().contains("tbd"),
                       "CHANGELOG.md still contains a TBD")
    }

    func testTheNewestChangelogHeadingIsThisVersion() throws {
        // ADDED 2026-12-11. This package had NO assertion tying Client.version
        // to the changelog at all -- only the stub check above, which a
        // changelog that never mentions the shipping version passes happily.
        //
        // The equality, not membership, is the point. The php, dotnet and C
        // SDKs each carried `version in changelog`, which is satisfied FOREVER
        // by the first released entry: every later release passes while the
        // changelog says nothing whatever about the version being shipped. The
        // NEWEST released heading has to EQUAL the version, so an unchanged
        // changelog fails the release that forgot it.
        let changelog = try read("CHANGELOG.md")
        let released = changelog
            .split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix("## [") && !$0.contains("Unreleased") }
            .compactMap { line -> String? in
                guard let open = line.firstIndex(of: "["),
                      let close = line.firstIndex(of: "]") else { return nil }
                return String(line[line.index(after: open)..<close])
            }
        XCTAssertFalse(released.isEmpty, "the changelog records no released version")
        XCTAssertEqual(
            released.first, Client.version,
            "the newest changelog heading is [\(released.first ?? "none")] but "
            + "Client.version is \(Client.version)")
    }
}
