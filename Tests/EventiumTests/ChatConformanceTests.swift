// The two chat operations, asserted ON THE WIRE.
//
// Copyright 2026 Titan Virtual Corp.
// SPDX-License-Identifier: Apache-2.0
//
// Every assertion in this file reads the request the SDK actually built,
// recorded by ScriptedProtocol, rather than the arguments it was given. That
// distinction is the whole reason the file exists: through 0.1.0 this SDK
// built a POST /api/chat/threads with no Idempotency-Key and a
// POST /api/chat/stream whose `message` was a string, both of which the
// deployed gateway refuses with 422, and the suite was green because nothing
// inspected the request. Measured against production on 2026-12-11:
//
//   POST /api/chat/threads   no Idempotency-Key -> 422 VALIDATION_FAILED,
//                            details.field = "Idempotency-Key"
//                            with the header    -> 201, thread created
//   POST /api/chat/stream    {"message":"<str>"} -> 422 "message must be an
//                            object."
//   PUT  /api/workspaces/<uuid>/agent-selection  -> 405 method not allowed
//   POST /api/workspaces/<uuid>/agent-selection  -> routed

import XCTest
@testable import Eventium

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class ChatConformanceTests: XCTestCase {

    private static let thread = "11111111-1111-4111-8111-111111111111"
    private static let workspace = "22222222-2222-4222-8222-222222222222"

    private func clientFor(
        _ responses: [ScriptedResponse], retries: Int = 0, enforce: Bool = true
    ) throws -> Client {
        ScriptedProtocol.reset(responses, enforce: enforce)
        let configuration = Configuration(
            baseURL: "https://api.eventium.test",
            credential: .apiKey("evk_live_TOPSECRET"),
            retry: RetryPolicy(
                maxRetries: retries, initialBackoff: 0.001, maxBackoff: 0.005)
        )
        // BEFORE the client is constructed, not after. Client.init reads
        // this static to build its session's protocolClasses, so a client
        // built first gets a session that never intercepts and reaches the
        // real internet (NSURLErrorCannotFindHost, -1003). ClientTests set
        // it after construction and only worked because some earlier test
        // had already set it -- which this class, running first
        // alphabetically, does not benefit from. Measured: exactly one test
        // failed, the alphabetically first one.
        Client.testProtocolClasses = [ScriptedProtocol.self]
        return try Client(configuration)
    }

    private func lastBody() throws -> [String: Any] {
        let raw = ScriptedProtocol.lastBody
        let decoded = try JSONSerialization.jsonObject(with: Data(raw.utf8))
        return try XCTUnwrap(decoded as? [String: Any], "the body was not a JSON object")
    }

    private func assertUUID(_ value: String?, _ label: String) {
        XCTAssertNotNil(value, "\(label) is missing")
        XCTAssertNotNil(UUID(uuidString: value ?? ""), "\(label) is not a UUID: \(value ?? "nil")")
    }

    private func ndjson() -> ScriptedResponse {
        ScriptedResponse(
            status: 200,
            body: "{\"type\":\"done\",\"sequence\":1,\"event_id\":\"e1\"}\n",
            contentType: "application/x-ndjson")
    }

    // MARK: - The header

    func testTheStreamRequestCarriesTheIdempotencyKeyHeader() async throws {
        let client = try clientFor([ndjson()])
        _ = try await client.chat.stream("hello", threadID: Self.thread)

        let last = try XCTUnwrap(ScriptedProtocol.last)
        // The contract marks this path's header REQUIRED and nothing set it
        // on this path, so no caller could supply one even knowing it was
        // needed.
        assertUUID(last.value(forHTTPHeaderField: "Idempotency-Key"), "Idempotency-Key")
    }

    func testACallerSuppliedKeyWinsOverTheMintedOne() async throws {
        let client = try clientFor([ScriptedResponse(status: 201, body: #"{"id":"t1"}"#)])
        _ = try await client.chat.createThread(idempotencyKey: "caller-chosen-key")

        let last = try XCTUnwrap(ScriptedProtocol.last)
        XCTAssertEqual(last.value(forHTTPHeaderField: "Idempotency-Key"), "caller-chosen-key")
    }

    func testEveryNonSafeRequestCarriesAKeyNotJustTheFiveNamedOnes() async throws {
        // The contract declares the header required on five operations. The
        // gateway enforces it far more widely -- IdempotencyService.claim()
        // defaults to required=True across dozens of handlers -- so this
        // asserts the UNCONDITIONAL rule, which the contract cannot express.
        // /api/webhooks/test is NOT one of the five.
        let client = try clientFor([ScriptedResponse(status: 200, body: "{}")])
        _ = try await client.webhooks.sendTest(eventType: "ping")

        let last = try XCTUnwrap(ScriptedProtocol.last)
        assertUUID(last.value(forHTTPHeaderField: "Idempotency-Key"), "Idempotency-Key")
    }

    func testASafeRequestCarriesNoKey() async throws {
        let client = try clientFor([ScriptedResponse(status: 200, body: #"{"scopes":[]}"#)])
        _ = try await client.me.scopes()

        let last = try XCTUnwrap(ScriptedProtocol.last)
        XCTAssertNil(
            last.value(forHTTPHeaderField: "Idempotency-Key"),
            "a GET cannot create an effect and needs no key")
    }

    func testAMintedKeyDoesNotUnlockTheReplayOfAWrite() async throws {
        // THE REGRESSION THIS GUARDS. Retry eligibility for a non-idempotent
        // method must stay keyed on a CALLER-supplied key or the server's own
        // retryable:true. Retry.swift reads
        //   if isIdempotent(method) || !(idempotencyKey ?? "").isEmpty
        // so if the key the SDK now mints for every POST satisfied that rule,
        // the SDK would start auto-retrying writes on every path -- including
        // those where there is no evidence the server keeps a claim to
        // deduplicate against, making the "safe replay" a genuine duplicate
        // write. The observable retry behaviour must be UNCHANGED by the
        // header becoming unconditional.
        let client = try clientFor([
            ScriptedResponse(status: 503, body: "{}"),
            ScriptedResponse(status: 200, body: "{}"),
        ], retries: 3)

        do {
            _ = try await client.webhooks.sendTest(eventType: "ping")
            XCTFail("a 503 with no server statement must fail")
        } catch is EventiumError {
            // Expected.
        }
        XCTAssertEqual(
            ScriptedProtocol.count, 1,
            "a MINTED key must not make a non-idempotent write replayable")
    }

    // MARK: - The stream body

    func testTheStreamBodyCarriesEveryRequiredField() async throws {
        let client = try clientFor([ndjson()])
        _ = try await client.chat.stream("hello", threadID: Self.thread)

        let body = try lastBody()
        // The five the gateway names, walked one 422 at a time against
        // production. The old body was {"message": "<text>"}.
        for field in ["schema_version", "thread_id", "client_request_id", "message", "mode"] {
            XCTAssertNotNil(body[field], "\(field) is required by the gateway")
        }
        XCTAssertEqual(body["schema_version"] as? String, "1.0")
        XCTAssertEqual(body["thread_id"] as? String, Self.thread)
        XCTAssertEqual(body["mode"] as? String, "auto")
        assertUUID(body["client_request_id"] as? String, "client_request_id")
    }

    func testTheStreamMessageIsAnObjectWithAUuidId() async throws {
        let client = try clientFor([ndjson()])
        _ = try await client.chat.stream("hello", threadID: Self.thread)

        let body = try lastBody()
        // "message must be an object." is the gateway's own sentence. And
        // message.id is required by the server but NOT surfaced at the top
        // level of the published schema, so a reader of the contract alone
        // would not know to send it.
        let message = try XCTUnwrap(body["message"] as? [String: Any], "message must be an object")
        XCTAssertEqual(message["content"] as? String, "hello")
        assertUUID(message["id"] as? String, "message.id")
    }

    func testTheStreamModeEnumIsNotThreadCreationsEnum() async throws {
        let client = try clientFor([ndjson()])
        do {
            // "single" and "multi" are thread creation's modes. This
            // operation accepts neither; conflating the two closed sets is
            // the trap.
            _ = try await client.chat.stream("hello", threadID: Self.thread, mode: "single")
            XCTFail("\"single\" is not a mode of this operation")
        } catch let error as EventiumError {
            guard case .invalidArgument = error else {
                return XCTFail("expected invalidArgument, got \(error)")
            }
        }
        // And refused BEFORE anything is sent, so the caller gets a sentence
        // naming the argument rather than the gateway's 422.
        XCTAssertEqual(ScriptedProtocol.count, 0, "no request must reach the wire")
    }

    func testModeIsOptionalForTheCallerAndDefaultsToAuto() async throws {
        // `mode` is OPTIONAL server-side and defaults to "auto" there, so the
        // client must not DEMAND it. It defaults it and sends it; a caller
        // omitting it is fine.
        let client = try clientFor([ndjson()])
        _ = try await client.chat.stream("hello", threadID: Self.thread)
        XCTAssertEqual(try lastBody()["mode"] as? String, "auto")
    }

    func testMessageContentIsBoundedBeforeTheRequestIsBuilt() async throws {
        // The server trims then enforces 10000 and 422s. Naming the limit
        // client-side turns that into something the caller can act on.
        let client = try clientFor([ndjson()])
        do {
            _ = try await client.chat.stream(
                String(repeating: "x", count: Chat.messageContentMax + 1),
                threadID: Self.thread)
            XCTFail("an over-long message must be refused")
        } catch let error as EventiumError {
            guard case .invalidArgument = error else {
                return XCTFail("expected invalidArgument, got \(error)")
            }
        }
        XCTAssertEqual(ScriptedProtocol.count, 0)
    }

    func testMessageContentAtTheBoundIsAccepted() async throws {
        // AT the bound, not merely under it: an off-by-one here would refuse
        // a message the server accepts, which is the SDK inventing a limit.
        let client = try clientFor([ndjson()])
        _ = try await client.chat.stream(
            String(repeating: "x", count: Chat.messageContentMax),
            threadID: Self.thread)
        XCTAssertEqual(ScriptedProtocol.count, 1)
    }

    // MARK: - The response envelope

    func testTheThreadIDIsReadFromTheEnvelopedResponse() async throws {
        // PRODUCTION'S SHAPE. POST /api/chat/threads answers
        // {"schema_version":"1.0","thread":{...,"id":"<uuid>"}}. Reading `id`
        // off the TOP LEVEL returns nil from a perfectly successful create,
        // which is what the java and kotlin SDKs shipped -- and nothing
        // failed, so nothing reported it.
        //
        // This was MASKED by the missing header: the call 422'd, so the
        // response path was never reached. A parsing bug cannot be found on a
        // request that never succeeds.
        let client = try clientFor([ScriptedResponse(
            status: 201,
            body: #"{"schema_version":"1.0","thread":{"id":"\#(Self.thread)","mode":"single"}}"#)])
        let response = try await client.chat.createThread()

        XCTAssertEqual(Chat.threadIDFrom(response), Self.thread)
        XCTAssertEqual(Chat.threadFrom(response)["mode"] as? String, "single")
    }

    func testTheThreadIDIsAlsoReadFromAFlatResponse() async throws {
        // BOTH shapes, not just the enveloped one: the contract declares no
        // schema for that 201, so it cannot adjudicate which is canonical,
        // and several fixtures return it flat. A client that understood only
        // the envelope would break on the form it handles today.
        let client = try clientFor([ScriptedResponse(
            status: 201, body: #"{"id":"\#(Self.thread)","mode":"multi"}"#)])
        let response = try await client.chat.createThread(mode: "multi")

        XCTAssertEqual(Chat.threadIDFrom(response), Self.thread)
        XCTAssertEqual(Chat.threadFrom(response)["mode"] as? String, "multi")
    }

    func testThreadCreateSendsTheSchemaVersion() async throws {
        let client = try clientFor([ScriptedResponse(status: 201, body: #"{"id":"t1"}"#)])
        _ = try await client.chat.createThread()
        XCTAssertEqual(try lastBody()["schema_version"] as? String, "1.0")
    }

    func testAStreamWithoutAThreadIsRefusedByTheClient() async throws {
        let client = try clientFor([ndjson()])
        do {
            // threadID was OPTIONAL through 0.1.0, which made the
            // one-argument call build a request that cannot succeed.
            // Refusing here names the missing argument instead of returning
            // the gateway's 422.
            _ = try await client.chat.stream("hello", threadID: "")
            XCTFail("a turn with no thread cannot succeed")
        } catch let error as EventiumError {
            guard case .invalidArgument = error else {
                return XCTFail("expected invalidArgument, got \(error)")
            }
        }
    }

    func testResumingReusesTheSameClientRequestID() async throws {
        let client = try clientFor([ndjson()])
        let chosen = "33333333-3333-4333-8333-333333333333"
        _ = try await client.chat.stream(
            "hello", threadID: Self.thread, lastEventID: "e1", clientRequestID: chosen)

        // A reconnect carrying an UNKNOWN client_request_id makes the server
        // dispatch a second execution instead of re-attaching -- a silent
        // duplicate run. So a caller must be able to pin it, and the value it
        // pins has to reach the wire.
        XCTAssertEqual(try lastBody()["client_request_id"] as? String, chosen)
    }

    // MARK: - The method

    func testWorkspaceSelectionUsesPostAndNotPut() async throws {
        let client = try clientFor([
            ScriptedResponse(status: 200, body: "{}"),
            ScriptedResponse(status: 200, body: "{}"),
        ])
        _ = try await client.workspaces.selectAgent(
            workspaceID: Self.workspace, selection: ["agent_id": "a1"])
        _ = try await client.workspaces.selectMemory(
            workspaceID: Self.workspace, selection: ["memory_id": "m1"])

        // PUT answers 405 on both. The 405 arrives in the edge PROXY's
        // envelope, {"code":405,...}, not eventium.error.v1, so it never
        // reached the SDK's error handling and nothing named it.
        XCTAssertEqual(ScriptedProtocol.requests.count, 2)
        XCTAssertEqual(ScriptedProtocol.requests[0].httpMethod, "POST")
        XCTAssertEqual(ScriptedProtocol.requests[1].httpMethod, "POST")
        XCTAssertTrue(
            ScriptedProtocol.requests[0].url?.path.contains("agent-selection") == true)
        XCTAssertTrue(
            ScriptedProtocol.requests[1].url?.path.contains("memory-selection") == true)
    }

    // MARK: - The guard itself

    func testTheScriptedGatewayRefusesAMissingRequiredHeaderLikeProduction() async throws {
        // The guard is itself under test, because a guard nobody tried to
        // defeat is a guard nobody has tested. The SDK can no longer BUILD a
        // non-safe request without the header -- which is the fix working --
        // so the refusal is exercised against ContractRequirements directly
        // rather than by trying and failing to make the client misbehave.
        let field = ContractRequirements.missingField(
            method: "POST", path: "/api/chat/threads", headers: [:])
        XCTAssertEqual(field, "Idempotency-Key")

        let decoded = try JSONSerialization.jsonObject(
            with: Data(ContractRequirements.refusal(field: "Idempotency-Key").utf8))
        let error = try XCTUnwrap((decoded as? [String: Any])?["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? String, "VALIDATION_FAILED")
        XCTAssertEqual(error["message"] as? String, "Idempotency-Key is required.")
        XCTAssertEqual((error["details"] as? [String: Any])?["field"] as? String,
                       "Idempotency-Key")
    }

    func testTheGuardWiringActuallyServesThe422AndNotJustComputesIt() async throws {
        // WITHOUT THIS TEST THE GUARD IS A GATE WITH NOTHING BEHIND IT.
        //
        // The test above proves ContractRequirements COMPUTES the right
        // refusal. It does not prove ScriptedProtocol.startLoading ever
        // SERVES it -- and nothing else can, because the SDK no longer builds
        // a non-safe request without the header, which is the fix working.
        // A guard whose wiring is never exercised is the same empty claim as
        // the permissive mock it replaced: it would report a clean result
        // either way.
        //
        // So this drives the protocol directly with a request the SDK would
        // never send, and asserts the response that comes back off the wire.
        ScriptedProtocol.reset([ScriptedResponse(status: 201, body: #"{"id":"t1"}"#)])

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ScriptedProtocol.self]
        let session = URLSession(configuration: configuration)

        var request = URLRequest(
            url: URL(string: "https://api.eventium.test/api/chat/threads")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"{"mode":"single"}"#.utf8)
        // Deliberately NO Idempotency-Key.

        let (data, response) = try await session.dataCompat(for: request)
        let http = try XCTUnwrap(response as? HTTPURLResponse)

        // Production's refusal, copied rather than invented.
        XCTAssertEqual(http.statusCode, 422, "the scripted 201 must not be served")
        let decoded = try JSONSerialization.jsonObject(with: data)
        let error = try XCTUnwrap((decoded as? [String: Any])?["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? String, "VALIDATION_FAILED")
        XCTAssertEqual(error["message"] as? String, "Idempotency-Key is required.")
        XCTAssertEqual((error["details"] as? [String: Any])?["field"] as? String,
                       "Idempotency-Key")
    }

    func testTheGuardServesTheScriptedResponseOnceTheHeaderIsPresent() async throws {
        // The other half, so the test above cannot pass by the guard refusing
        // EVERYTHING -- which would be a guard that is simply broken, and
        // would still make the previous assertion green.
        ScriptedProtocol.reset([ScriptedResponse(status: 201, body: #"{"id":"t1"}"#)])

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ScriptedProtocol.self]
        let session = URLSession(configuration: configuration)

        var request = URLRequest(
            url: URL(string: "https://api.eventium.test/api/chat/threads")!)
        request.httpMethod = "POST"
        request.setValue("a-key", forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = Data(#"{"mode":"single"}"#.utf8)

        let (_, response) = try await session.dataCompat(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 201)
    }

    func testTheGuardRefusesANonSafeRequestOnAnyPathNotJustTheNamedFive() async throws {
        // The UNCONDITIONAL rule, which the contract cannot express.
        // /api/webhooks/test carries no required header in the contract.
        XCTAssertEqual(
            ContractRequirements.missingField(
                method: "POST", path: "/api/webhooks/test", headers: [:]),
            "Idempotency-Key")
        // And a satisfied request passes.
        XCTAssertNil(ContractRequirements.missingField(
            method: "POST", path: "/api/webhooks/test",
            headers: ["Idempotency-Key": "k"]))
        // A safe method needs none.
        XCTAssertNil(ContractRequirements.missingField(
            method: "GET", path: "/api/me/scopes", headers: [:]))
    }

    func testTheGuardMatchesATemplatedPath() async throws {
        // /api/workspaces/{workspace_id}/agent-selection must be recognised
        // from a concrete uuid, or the contract rule silently never applies.
        XCTAssertEqual(
            ContractRequirements.template(
                for: "/api/workspaces/\(Self.workspace)/agent-selection"),
            "/api/workspaces/{workspace_id}/agent-selection")
    }

    func testTheRequiredHeaderSetIsDerivedFromTheContractNotHandListed() async throws {
        // Resolving $ref is load-bearing: EVERY parameter in this contract is
        // declared through a $ref, so reading an operation's `parameters`
        // list inline finds objects with no name, no `in` and no `required`
        // -- ZERO required headers, and a clean result. That blindness is the
        // mechanism by which the defect shipped. This asserts the RESOLVED
        // view sees the five, so a regression to an inline read fails here.
        let paths = ContractRequirements.requiredHeaders
            .filter { $0.value.contains("Idempotency-Key") }
            .map { String($0.key.drop(while: { $0 != " " }).dropFirst()) }
            .sorted()
        XCTAssertEqual(paths, [
            "/api/chat/stream",
            "/api/chat/threads",
            "/api/media/uploads/init",
            "/api/workspaces/{workspace_id}/agent-selection",
            "/api/workspaces/{workspace_id}/memory-selection",
        ])
    }

    func testTheContractDeclaresPostOnBothWorkspaceSelections() async throws {
        // The source of the PUT/POST correction, asserted against the pinned
        // document rather than remembered.
        let paths = try XCTUnwrap(Contract.document["paths"] as? [String: Any])
        for which in ["agent", "memory"] {
            let item = try XCTUnwrap(
                paths["/api/workspaces/{workspace_id}/\(which)-selection"] as? [String: Any])
            XCTAssertNotNil(item["post"], "\(which)-selection must publish POST")
            XCTAssertNil(item["put"], "\(which)-selection must NOT publish PUT")
        }
    }
}
