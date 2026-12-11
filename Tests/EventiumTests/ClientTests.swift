// Configuration, redaction, retry and transport behaviour.
//
// Copyright 2026 Titan Virtual Corp.
// SPDX-License-Identifier: Apache-2.0
//
// The transport tests intercept at the URLProtocol layer rather than
// running a socket server, which is a REAL difference from the other SDKs
// in this family and is stated plainly in the README. Foundation on Linux
// offers no HTTP server, and the alternatives were a SwiftNIO dependency
// imposed on every consumer or a spawned helper process in another
// language. URLProtocol still exercises everything this SDK decides --
// header construction, the retry rule, redirect refusal, dialect parsing --
// because it sits below all of them; what it does not exercise is
// URLSession itself, and nothing in this SDK is responsible for that.

import XCTest
@testable import Eventium

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A scripted response.
struct ScriptedResponse {
    let status: Int
    let body: String
    var headers: [String: String] = [:]
    var contentType = "application/json"
}

/// Intercepts URLSession and serves the script, recording every request.
///
/// CONTRACT ENFORCEMENT added 2026-12-11. Until then this served a scripted
/// response per request index and inspected nothing -- not the method, not the
/// path, not the headers, not the body -- so the suite stayed green while both
/// headline chat operations built requests the deployed gateway refuses. See
/// ContractRequirements for the measurement and the two rules. `enforce` is
/// true by DEFAULT, because the permissive default is exactly what certified
/// this defect through four releases: a test that wants a bare request has to
/// say so by name.
final class ScriptedProtocol: URLProtocol {
    nonisolated(unsafe) static var script: [ScriptedResponse] = []
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var bodies: [String] = []
    nonisolated(unsafe) static var enforce = true
    nonisolated(unsafe) private static let lock = NSLock()

    static func reset(_ responses: [ScriptedResponse], enforce: Bool = true) {
        lock.lock()
        defer { lock.unlock() }
        script = responses
        requests = []
        bodies = []
        self.enforce = enforce
    }

    static func record(_ request: URLRequest) -> ScriptedResponse {
        lock.lock()
        defer { lock.unlock() }
        let index = requests.count
        requests.append(request)
        // httpBodyStream, because URLProtocol sees the stream form.
        bodies.append(Self.readBody(request))
        guard index < script.count else {
            return ScriptedResponse(status: 500, body: "{}")
        }
        return script[index]
    }

    private static func readBody(_ request: URLRequest) -> String {
        if let data = request.httpBody { return String(data: data, encoding: .utf8) ?? "" }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let size = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: size)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return requests.count
    }

    static var last: URLRequest? {
        lock.lock()
        defer { lock.unlock() }
        return requests.last
    }

    static var lastBody: String {
        lock.lock()
        defer { lock.unlock() }
        return bodies.last ?? ""
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var scripted = Self.record(request)

        // Refuse what production refuses, BEFORE the scripted response is
        // served. The request is still recorded above, so a test can assert
        // on what was sent either way.
        if Self.enforce {
            var sent: [String: String] = [:]
            for (name, value) in request.allHTTPHeaderFields ?? [:] { sent[name] = value }
            if let field = ContractRequirements.missingField(
                method: request.httpMethod ?? "GET",
                path: request.url?.path ?? "",
                headers: sent
            ) {
                scripted = ScriptedResponse(
                    status: 422, body: ContractRequirements.refusal(field: field))
            }
        }

        var headers = scripted.headers
        headers["Content-Type"] = scripted.contentType

        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: scripted.status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(scripted.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class ClientTests: XCTestCase {
    private func clientFor(
        _ responses: [ScriptedResponse], retries: Int = 0, logger: Logger? = nil
    ) throws -> Client {
        ScriptedProtocol.reset(responses)
        var configuration = Configuration(
            baseURL: "https://api.eventium.test",
            credential: .apiKey("evk_live_TOPSECRET"),
            retry: RetryPolicy(
                maxRetries: retries, initialBackoff: 0.001, maxBackoff: 0.005),
            logger: logger
        )
        configuration.defaultHeaders["X-Tenant"] = "not-a-secret-but-still-private"
        // Injected into the client's own session configuration.
        // URLProtocol.registerClass() registers with the SHARED URL loading
        // system and never reaches a session built from its own
        // configuration: the registration succeeded and the interception
        // still did not happen, so these tests were reaching the real
        // internet and failing with "cannot find host".
        //
        // MOVED ABOVE the Client() call 2026-12-11. Client.init READS this
        // static to build its session, so setting it afterwards leaves the
        // FIRST client of a process with a non-intercepting session. This
        // worked only because ClientTests was never the first test class to
        // run; adding a class earlier in the alphabet exposed it immediately.
        Client.testProtocolClasses = [ScriptedProtocol.self]
        return try Client(configuration)
    }

    override func setUp() {
        super.setUp()
        // Injected into the client's own session configuration.
        // URLProtocol.registerClass() registers with the SHARED URL loading
        // system and never reaches a session built from its own
        // configuration: the registration succeeded and the interception
        // still did not happen, so these tests were reaching the real
        // internet and failing with "cannot find host".
        Client.testProtocolClasses = [ScriptedProtocol.self]
    }

    // MARK: - Transport

    func testTheCredentialTravelsInAHeaderAndNotTheURL() async throws {
        let client = try clientFor([ScriptedResponse(status: 200, body: #"{"status":"ok"}"#)])
        let health = try await client.health.check()

        XCTAssertTrue(Page.healthIsOK(health))
        let last = try XCTUnwrap(ScriptedProtocol.last)
        XCTAssertEqual(last.value(forHTTPHeaderField: "X-Api-Key"), "evk_live_TOPSECRET")
        XCTAssertEqual(last.url?.path, "/api/health")
        XCTAssertFalse(last.url?.absoluteString.contains("TOPSECRET") ?? true)
        XCTAssertTrue(
            last.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("eventium-swift/") ?? false)
    }

    func testTheAPIKeysCollectionIsReadFromTheWire() async throws {
        // End to end through the client, not against a hand-written
        // fixture: this is the exact response shape SDK-DEFECT-01 returned
        // nothing for.
        let client = try clientFor([ScriptedResponse(
            status: 200,
            body: #"{"keys":[{"id":"k1","name":"one"},{"id":"k2"}]}"#)])

        let keys = try await client.apiKeys.list()
        XCTAssertEqual(keys.count, 2, "the collection under `keys` was not read")
        XCTAssertEqual(Page.field(keys.first, "id"), "k1")
    }

    func testTheFlatCredentialDialectBecomesATypedError() async throws {
        let client = try clientFor([ScriptedResponse(
            status: 401, body: #"{"error":"Invalid API key"}"#)])

        do {
            _ = try await client.apiKeys.list()
            XCTFail("an unauthenticated listing must fail")
        } catch let error as EventiumError {
            let api = try XCTUnwrap(error.apiError)
            XCTAssertEqual(api.status, 401)
            XCTAssertEqual(api.message, "Invalid API key")
            XCTAssertFalse(api.retryable, "a 401 must never be retryable")
        }
    }

    func testAnUnstated503IsRetryableButNotStated() async throws {
        let client = try clientFor([ScriptedResponse(status: 503, body: "{}")])
        do {
            _ = try await client.me.scopes()
            XCTFail("a 503 must fail")
        } catch let error as EventiumError {
            let api = try XCTUnwrap(error.apiError)
            XCTAssertTrue(api.retryable)
            XCTAssertFalse(
                api.retryableStated,
                "a 503 from a fail-closed gate is permanent; only the server knows which")
        }
    }

    func testAGetIsRetriedAndAPostWithoutAKeyIsNot() async throws {
        let client = try clientFor([
            ScriptedResponse(status: 503, body: "{}"),
            ScriptedResponse(status: 503, body: "{}"),
            ScriptedResponse(status: 200, body: #"{"items":[]}"#),
        ], retries: 3)
        _ = try await client.me.scopes()
        XCTAssertEqual(ScriptedProtocol.count, 3, "a GET should have been retried twice")

        let writer = try clientFor([
            ScriptedResponse(status: 503, body: "{}"),
            ScriptedResponse(status: 503, body: "{}"),
        ], retries: 3)
        do {
            _ = try await writer.webhooks.sendTest(eventType: "ping")
            XCTFail("a 503 must fail")
        } catch {}
        XCTAssertEqual(
            ScriptedProtocol.count, 1,
            "a non-idempotent write must not be replayed on an inferred retryable")
    }

    func testAStatedRetryableUnlocksAWrite() async throws {
        let client = try clientFor([
            ScriptedResponse(status: 503, body: #"{"error":{"code":"X","retryable":true}}"#),
            ScriptedResponse(status: 200, body: "{}"),
        ], retries: 3)

        _ = try await client.webhooks.sendTest(eventType: "ping")
        XCTAssertEqual(ScriptedProtocol.count, 2, "a server statement permits a replay")
    }

    func testAThreadCreateMintsAClientThreadIDAndSendsTheHeader() async throws {
        // INVERTED 2026-12-11. This test asserted
        // XCTAssertNil(...Idempotency-Key) and was named ...NotAHeader, on the
        // reasoning that "the idempotency is the gateway's, through
        // client_thread_id -> source_id, and every other SDK sends none". It
        // therefore ENCODED THE DEFECT AS THE EXPECTATION: it would have
        // failed the fix and passed the bug, and it is the reason a green
        // suite was not evidence of anything here. The gateway answers 422
        // VALIDATION_FAILED without the header.
        //
        // Both halves are asserted now, because the client_thread_id
        // mechanism was real -- it was just never a substitute for the header
        // the server requires.
        let client = try clientFor([ScriptedResponse(status: 200, body: #"{"id":"t1"}"#)])
        _ = try await client.chat.createThread()

        let last = try XCTUnwrap(ScriptedProtocol.last)
        XCTAssertNotNil(
            last.value(forHTTPHeaderField: "Idempotency-Key"),
            "POST /api/chat/threads is 422 VALIDATION_FAILED without this header")
        XCTAssertTrue(ScriptedProtocol.lastBody.contains("client_thread_id"))
    }

    func testACrossOriginRedirectIsRefused() async throws {
        let client = try clientFor([ScriptedResponse(
            status: 302, body: "",
            headers: ["Location": "https://evil.example.com/collect"])])

        do {
            _ = try await client.me.scopes()
            XCTFail("a redirect must be refused")
        } catch let error as EventiumError {
            guard case .unexpectedRedirect(let location) = error else {
                return XCTFail("expected a refused redirect, got \(error)")
            }
            XCTAssertTrue(location.contains("evil.example.com"))
        }
        XCTAssertEqual(ScriptedProtocol.count, 1, "the redirect must not have been followed")
    }

    func testTheLoggerSeesTheRequestButNeverACredential() async throws {
        let box = LogBox()
        let client = try clientFor(
            [ScriptedResponse(status: 200, body: #"{"status":"ok"}"#)],
            logger: { line in box.append(line) })
        _ = try await client.health.check()

        let logged = box.joined()
        XCTAssertFalse(logged.isEmpty, "nothing was logged; this test would be vacuous")
        XCTAssertFalse(logged.contains("TOPSECRET"), "the api key reached the log")
        // No header VALUE appears either, secret or not -- a stronger
        // property than redacting known-secret names.
        XCTAssertFalse(logged.contains("not-a-secret-but-still-private"))
        XCTAssertTrue(logged.contains("method=GET"))
        XCTAssertTrue(logged.contains("/api/health"))
        XCTAssertTrue(logged.contains("credential=X-Api-Key:"))
        XCTAssertTrue(logged.contains("redacted"))
    }

    // MARK: - Configuration

    func testACredentialOverPlaintextIsRefused() {
        XCTAssertThrowsError(try Client(Configuration(
            baseURL: "http://api.eventium.ai", credential: .apiKey("evk_x"))))
    }

    func testLoopbackIsTheOnlyPlaintextExemption() throws {
        for allowed in [
            "http://localhost:8000", "http://127.0.0.1:9", "http://127.3.2.1:9",
        ] {
            XCTAssertNoThrow(
                try Client(Configuration(baseURL: allowed, credential: .apiKey("evk_x"))),
                "\(allowed) should be allowed")
        }
        for refused in [
            "http://127.evil.com", "http://localhost.evil.com",
            "http://127.0.0.1.evil.com", "http://10.0.0.1",
        ] {
            XCTAssertThrowsError(
                try Client(Configuration(baseURL: refused, credential: .apiKey("evk_x"))),
                "\(refused) must not be treated as loopback")
        }
    }

    func testACredentialHeaderCannotBeSmuggledIn() {
        // Exactly the two this SDK sets itself, matching every sibling.
        for name in ["Authorization", "authorization", "X-Api-Key", "x-api-key"] {
            XCTAssertThrowsError(
                try Client(Configuration(defaultHeaders: [name: "value"])),
                "\(name) must be refused as an extra header")
        }
        // Refusing Cookie would be over-reach: a session cookie against a
        // development gateway is legitimate.
        for name in ["X-Tenant", "Cookie", "X-CSRF-Token"] {
            XCTAssertNoThrow(
                try Client(Configuration(defaultHeaders: [name: "value"])),
                "\(name) must be allowed")
        }
    }

    func testACredentialInTheURLIsRefused() {
        XCTAssertThrowsError(
            try Client(Configuration(baseURL: "https://user:pass@api.eventium.ai")))
    }

    func testDescriptionNeverPrintsACredential() throws {
        let client = try Client.withAPIKey("evk_live_TOPSECRET123")
        let rendered = String(describing: client)
        XCTAssertFalse(rendered.contains("TOPSECRET123"), "the credential leaked: \(rendered)")
        XCTAssertTrue(rendered.contains("redacted"))
    }

    // MARK: - Helpers

    func testMaskKeepsAPrefixAndTheLength() {
        XCTAssertEqual(Redaction.mask("evk_live_abcdef"), "evk_...[redacted, len=15]")
        XCTAssertEqual(Redaction.mask("ab"), "[redacted, len=2]")
        XCTAssertEqual(Redaction.mask(""), "[empty]")
        // A grapheme cluster must not be cut in half.
        XCTAssertTrue(Redaction.mask("👩‍👩‍👧‍👦👩‍👩‍👧‍👦👩‍👩‍👧‍👦👩‍👩‍👧‍👦👩‍👩‍👧‍👦")
            .contains("redacted"))
    }

    func testNestedAndArrayedSecretsAreRedacted() {
        let redacted = Redaction.redactBody([
            "keys": [["id": "k1", "key": "evk_secret"]],
            "nested": ["token": "t", "safe": "visible"],
        ])
        let text = String(describing: redacted)
        XCTAssertFalse(text.contains("evk_secret"), "an arrayed secret survived")
        XCTAssertTrue(text.contains("visible"))
    }

    func testASlashInAnIDCannotAddAPathSegment() {
        let filled = APIPaths.fill("/api/api-keys/{key_id}", "key_id", "../admin")
        XCTAssertEqual(filled, "/api/api-keys/..%2Fadmin")
        XCTAssertFalse(filled.contains("/admin"))
    }

    func testBackoffIsBoundedAndActuallyJittered() {
        let policy = RetryPolicy(initialBackoff: 0.5, maxBackoff: 8, maxRetryAfter: 30)
        var draws: [TimeInterval] = []
        for attempt in 0..<6 {
            for _ in 0..<40 {
                draws.append(Retry.backoff(policy, attempt: attempt, stated: nil))
            }
        }
        // Assert the sample exists BEFORE asserting a property of every
        // member of it: a bounds check over an empty array verifies nothing
        // and reads as green.
        XCTAssertEqual(draws.count, 240, "the sample itself must not be empty")
        XCTAssertTrue(draws.allSatisfy { $0 >= 0 && $0 <= policy.maxBackoff })
        let distinct = Set(draws.map { Int($0 * 1000) })
        XCTAssertGreaterThan(distinct.count, 10, "full jitter must spread")
    }

    func testRetryAfterIsHonouredButCapped() {
        let policy = RetryPolicy(maxRetryAfter: 30)
        XCTAssertEqual(Retry.backoff(policy, attempt: 0, stated: 3600), 30)
        XCTAssertEqual(Retry.backoff(policy, attempt: 0, stated: 2), 2)
    }

    func testTheTwelveNamespacesAreReachable() throws {
        let client = try Client.withAPIKey("evk_x")
        let built: [Any] = [
            client.health, client.platform, client.me, client.apiKeys,
            client.webhooks, client.chat, client.mcp, client.skills,
            client.marketplace, client.documents, client.media, client.workspaces,
        ]
        XCTAssertEqual(built.count, 12)
        XCTAssertEqual(client.contractVersion, "2026-12-10.1")
    }

    func testHealthIsOKAcceptsBothDocumentedShapes() {
        XCTAssertTrue(Page.healthIsOK(["status": "ok"]))
        XCTAssertTrue(Page.healthIsOK(["ok": true]))
        XCTAssertFalse(Page.healthIsOK(["status": "degraded"]))
        XCTAssertFalse(Page.healthIsOK(["ok": false]))
        XCTAssertFalse(Page.healthIsOK([String: Any]()))
    }
}

/// A thread-safe sink for the logger tests.
final class LogBox: @unchecked Sendable {
    private var lines: [String] = []
    private let lock = NSLock()

    func append(_ line: String) {
        lock.lock()
        defer { lock.unlock() }
        lines.append(line)
    }

    func joined() -> String {
        lock.lock()
        defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }
}
