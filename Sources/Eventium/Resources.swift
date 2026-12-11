// The twelve namespaces, one method per published operation.
//
// Copyright 2026 Titan Virtual Corp.
// SPDX-License-Identifier: Apache-2.0
//
// Operations the platform implements but does not publish are ABSENT. That
// is a boundary, not an omission: an undocumented route carries no
// compatibility guarantee, and a client that called one would break its
// users on a deployment they could not see.
//
// There is no Projects namespace, because the published contract has no
// projects collection. Me.scopes() is the discovery operation.

import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Base for the twelve namespaces.
public class Namespace {
    let client: Client
    init(_ client: Client) { self.client = client }

    static func requireText(_ value: String, _ name: String) throws {
        if value.trimmingCharacters(in: .whitespaces).isEmpty {
            throw EventiumError.invalidArgument("\(name) must not be empty")
        }
    }

    static func requireUUID(_ value: String, _ name: String) throws {
        try requireText(value, name)
        guard UUID(uuidString: value) != nil else {
            throw EventiumError.invalidArgument("\(name) must be a UUID, got \"\(value)\"")
        }
    }

    /// A client-side thread id, used as the gateway's `source_id`.
    static func newClientThreadID() -> String { newUUID() }

    /// A UUIDv4, lowercased, which is the form the gateway returns.
    public static func newUUID() -> String { UUID().uuidString.lowercased() }

    /// Mints a `client_request_id` for one streamed turn.
    ///
    /// This is the turn's DURABLE EXECUTION IDENTITY, not a trace id. The
    /// gateway uses it to decide whether an arriving request is a new turn or
    /// a reconnect to one already running, so a reconnect carrying an unknown
    /// value makes the server dispatch a SECOND execution rather than
    /// re-attaching to the first -- a silent duplicate run rather than a
    /// visible error. Mint it once per logical turn and re-send the same
    /// value when resuming.
    public static func newClientRequestID() -> String { newUUID() }

    /// The `mode` enum of `POST /api/chat/stream`.
    ///
    /// A DIFFERENT closed set from thread creation's `single`/`multi`.
    /// Conflating the two sends "single" to an operation that accepts none
    /// of it.
    public static let streamModes = ["auto", "write", "rule"]
}

public final class Health: Namespace {
    /// `GET /api/health`.
    public func check() async throws -> Any? {
        try await client.send(Request("GET", APIPaths.of("health")))
    }

    /// `GET /api/health/deps`.
    public func dependencies() async throws -> Any? {
        try await client.send(Request("GET", APIPaths.of("health_deps")))
    }

    /// Whether the gateway reported healthy.
    public static func isOK(_ health: Any?) -> Bool { Page.healthIsOK(health) }
}

public final class Platform: Namespace {
    /// `GET /api/public-config`.
    public func config() async throws -> Any? {
        try await client.send(Request("GET", APIPaths.of("public_config")))
    }
}

public final class Me: Namespace {
    /// `GET /api/me/scopes` -- the contexts this credential can address.
    ///
    /// This is the project-discovery operation; the published contract has
    /// no `/projects` collection.
    public func scopes() async throws -> [Any] {
        Page.items(try await client.send(Request("GET", APIPaths.of("me_scopes"))))
    }

    /// `GET /api/me/capabilities`.
    ///
    /// Answers 404 for a scope the credential does not own, and **503 when
    /// the entitlement authority is unreachable** -- it fails closed, so do
    /// not read a 503 as "no access".
    public func capabilities(workspaceID: String? = nil) async throws -> Any? {
        if let workspaceID, !workspaceID.isEmpty {
            try Namespace.requireUUID(workspaceID, "workspaceID")
        }
        return try await client.send(
            Request("GET", APIPaths.of("me_capabilities")).withQuery("workspace_id", workspaceID))
    }

    /// Confirms the configured credential is accepted, cheaply.
    ///
    /// `false` only for a genuine 401. Any other failure throws, because
    /// "the gateway is down" and "your key is wrong" are different answers,
    /// and collapsing them is how a service tells someone to rotate a key
    /// that was fine.
    public func verifyCredential() async throws -> Bool {
        do {
            _ = try await client.send(Request("GET", APIPaths.of("me_scopes")))
            return true
        } catch let error as EventiumError {
            if error.apiError?.status == 401 { return false }
            throw error
        }
    }

    /// Whether a capability document grants a capability.
    public static func allows(_ document: Any?, _ capability: String) -> Bool {
        guard let object = document as? [String: Any] else { return false }
        return Page.items(object["capabilities"]).contains { ($0 as? String) == capability }
    }
}

public final class APIKeys: Namespace {
    /// `GET /api/api-keys`.
    ///
    /// The collection is read through ``Page/items(_:)`` rather than by
    /// naming `keys` here. Reaching past that abstraction is how
    /// SDK-DEFECT-01 happened.
    public func list() async throws -> [Any] {
        Page.items(try await client.send(Request("GET", APIPaths.of("api_keys"))))
    }

    /// `POST /api/api-keys`. The response carries the secret **once and
    /// never again**; store it before discarding the value.
    public func create(name: String, scopes: [String] = []) async throws -> Any? {
        try Namespace.requireText(name, "name")
        var body: [String: Any] = ["name": name]
        if !scopes.isEmpty { body["scopes"] = scopes }
        return try await client.send(Request("POST", APIPaths.of("api_keys"), body: body))
    }

    /// `DELETE /api/api-keys/{key_id}`.
    public func delete(keyID: String) async throws -> Any? {
        try Namespace.requireText(keyID, "keyID")
        return try await client.send(
            Request("DELETE", APIPaths.fill(APIPaths.of("api_key_item"), "key_id", keyID)))
    }
}

public final class Webhooks: Namespace {
    public func eventTypes() async throws -> [Any] {
        Page.items(try await client.send(Request("GET", APIPaths.of("webhook_events"))))
    }

    public func listEndpoints() async throws -> [Any] {
        Page.items(try await client.send(Request("GET", APIPaths.of("webhook_endpoints"))))
    }

    /// A destination must be `https://`: the gateway posts signed payloads.
    public func createEndpoint(
        url: String, events: [String], description: String? = nil
    ) async throws -> Any? {
        try Namespace.requireText(url, "url")
        guard url.hasPrefix("https://") else {
            throw EventiumError.invalidArgument(
                "a webhook destination must be https://: the gateway posts signed "
                + "payloads to it")
        }
        var body: [String: Any] = ["url": url, "events": events]
        if let description, !description.isEmpty { body["description"] = description }
        return try await client.send(
            Request("POST", APIPaths.of("webhook_endpoints"), body: body))
    }

    /// Omitted fields are left unchanged.
    public func updateEndpoint(
        endpointID: String, patch: [String: Any]
    ) async throws -> Any? {
        try Namespace.requireText(endpointID, "endpointID")
        return try await client.send(Request(
            "PATCH",
            APIPaths.fill(APIPaths.of("webhook_endpoint_item"), "endpoint_id", endpointID),
            body: patch))
    }

    /// `hard` requests permanent removal; the default deactivates and is
    /// reversible.
    public func deleteEndpoint(endpointID: String, hard: Bool = false) async throws -> Any? {
        try Namespace.requireText(endpointID, "endpointID")
        let request = Request(
            "DELETE",
            APIPaths.fill(APIPaths.of("webhook_endpoint_item"), "endpoint_id", endpointID))
        return try await client.send(hard ? request.withQuery("hard", "true") : request)
    }

    /// A limit of 0 or less omits the parameter.
    public func deliveries(limit: Int = 0) async throws -> [Any] {
        var request = Request("GET", APIPaths.of("webhook_deliveries"))
        if limit > 0 { request = request.withQuery("limit", String(limit)) }
        return Page.items(try await client.send(request))
    }

    public func sendTest(
        eventType: String? = nil, endpointID: String? = nil, data: [String: Any]? = nil
    ) async throws -> Any? {
        var body: [String: Any] = [:]
        if let eventType, !eventType.isEmpty { body["event_type"] = eventType }
        if let endpointID, !endpointID.isEmpty { body["endpoint_id"] = endpointID }
        if let data { body["data"] = data }
        return try await client.send(Request("POST", APIPaths.of("webhook_test"), body: body))
    }
}

public final class Chat: Namespace {
    /// The server's bound on `message.content`, measured from the handler.
    ///
    /// Content is TRIMMED and then length-checked, and empty is rejected.
    public static let messageContentMax = 10000

    /// The thread object from a `createThread` response, either shape.
    ///
    /// UNWRAP THE ENVELOPE. `POST /api/chat/threads` answers
    /// `{"schema_version": "1.0", "thread": {...}}`, measured on the live
    /// gateway, while `GET /api/chat/threads` yields bare thread objects
    /// inside `items`. Reading `id` off the top level of the 201 returns nil
    /// from a perfectly successful create -- which is exactly what the java
    /// and kotlin SDKs did, handing back a null id on every success while
    /// nothing failed and so nothing reported it.
    ///
    /// This defect was MASKED by the other one: the same call omitted the
    /// contract-required Idempotency-Key and 422'd, so the response path was
    /// never reached. You cannot find a parsing bug on a request that never
    /// succeeds, which is why fixing the header revealed this.
    ///
    /// BOTH shapes are accepted rather than the enveloped one alone: the
    /// contract declares NO schema for that 201, so it cannot adjudicate
    /// which is canonical, and a client that understood only the envelope
    /// would break on the flat form several fixtures already return.
    public static func threadFrom(_ response: Any?) -> [String: Any] {
        guard let object = response as? [String: Any] else { return [:] }
        if let inner = object["thread"] as? [String: Any] { return inner }
        return object
    }

    /// The created thread's id, from either response shape, or "".
    public static func threadIDFrom(_ response: Any?) -> String {
        let thread = threadFrom(response)
        return (thread["id"] as? String) ?? (thread["thread_id"] as? String) ?? ""
    }

    public func listThreads() async throws -> [Any] {
        Page.items(try await client.send(Request("GET", APIPaths.of("chat_threads"))))
    }

    /// `clientThreadID` is stored by the gateway as the thread's
    /// `source_id`, so re-sending the same value returns the existing
    /// thread rather than creating a second one. One is minted when nil.
    ///
    /// An `Idempotency-Key` IS sent. The comment that stood here until
    /// 2026-12-11 said the opposite -- "No `Idempotency-Key` is sent,
    /// matching every other official SDK: the idempotency here is the
    /// gateway's, and an operation that retries in one language and not
    /// another is a portability trap" -- and it is replaced rather than
    /// deleted, because a false claim sitting beside corrected behaviour is
    /// worse than no comment at all.
    ///
    /// The reasoning was coherent and its premise was false. Measured
    /// against the deployed gateway on 2026-12-11:
    ///
    ///     POST /api/chat/threads, no Idempotency-Key -> 422
    ///         VALIDATION_FAILED, details.field = "Idempotency-Key"
    ///     POST /api/chat/threads, with the header    -> 201, thread created
    ///
    /// So the header is not an optional optimisation this SDK was declining
    /// on portability grounds; without it the operation cannot succeed at
    /// all, in any language.
    ///
    /// The portability objection is RESOLVED rather than overridden. It was
    /// that a key present in one language unlocks automatic POST retry there
    /// and not elsewhere. Two things answer it: the key is minted once per
    /// logical call and re-sent across retries, so a replay is deduplicated
    /// server-side rather than applied twice; and a MINTED key deliberately
    /// does not unlock automatic retry at all -- only a caller-supplied one
    /// does (see `Client.send`). The retry asymmetry the comment warned
    /// about is therefore not created by this change.
    public func createThread(
        mode: String? = nil,
        clientThreadID: String? = nil,
        title: String? = nil,
        workspaceID: String? = nil,
        projectID: String? = nil,
        channelID: String? = nil,
        idempotencyKey: String? = nil
    ) async throws -> Any? {
        let mode = mode ?? "single"
        guard ["single", "multi"].contains(mode) else {
            throw EventiumError.invalidArgument(
                "mode must be \"single\" or \"multi\", got \"\(mode)\"")
        }
        if let workspaceID, !workspaceID.isEmpty {
            try Namespace.requireUUID(workspaceID, "workspaceID")
        }
        // project_id is validated like workspace_id: the server 422s a non-UUID,
        // and naming the field keeps a projectID refusal distinguishable from a
        // workspaceID one rather than arriving as an opaque gateway 422.
        if let projectID, !projectID.isEmpty {
            try Namespace.requireUUID(projectID, "projectID")
        }

        var body: [String: Any] = [
            // Pinned by the contract and deliberately NOT a caller argument:
            // letting callers set it would let them send a version this SDK
            // has not been tested against.
            "schema_version": "1.0",
            "mode": mode,
            "client_thread_id": (clientThreadID?.isEmpty == false)
                ? clientThreadID!
                : Namespace.newClientThreadID(),
        ]
        for (key, value) in [
            ("title", title), ("workspace_id", workspaceID),
            ("project_id", projectID), ("channel_id", channelID),
        ] where !(value ?? "").isEmpty {
            body[key] = value!
        }
        // Caller value wins; Client.send mints one when this is nil, which
        // is what makes the operation reachable at all.
        return try await client.send(Request(
            "POST", APIPaths.of("chat_threads"), body: body,
            idempotencyKey: idempotencyKey))
    }

    /// Opens a streamed turn.
    ///
    /// The HTTP status is checked before this returns, so an authentication
    /// or entitlement failure throws here rather than yielding an empty
    /// stream.
    ///
    /// REWRITTEN 2026-12-11, because every release through 0.1.0 built a body
    /// this operation rejects outright. The old body was
    /// `["message": "<text>"]` plus an optional `thread_id`; measured against
    /// the deployed gateway that answers `422 VALIDATION_FAILED`, "message
    /// must be an object.", and once that is fixed it names each further
    /// missing field in turn. The real required set is `schema_version`,
    /// `thread_id`, `client_request_id`, `message` (an OBJECT whose `id` is a
    /// UUID) and `mode`. Note that `message.id` is NOT surfaced at the top
    /// level of the published schema, so a reader of the contract alone would
    /// not know to send it.
    ///
    /// `mode` is a DIFFERENT closed enum from thread creation's
    /// `single`/`multi`: `auto`, `write` or `rule`.
    ///
    /// `threadID` is REQUIRED and has no default. It was optional through
    /// 0.1.0, which made the one-argument call printed in this SDK's own
    /// README construct a request that cannot succeed. Create a thread first
    /// and stream against its id.
    ///
    /// When RESUMING with `lastEventID`, pass the SAME `clientRequestID` you
    /// used for the original turn. An unknown value on reconnect makes the
    /// server dispatch a second execution instead of re-attaching to the
    /// first -- a silent duplicate run rather than a visible error.
    public func stream(
        _ message: String,
        threadID: String,
        workspaceID: String? = nil,
        lastEventID: String? = nil,
        mode: String = "auto",
        clientRequestID: String? = nil,
        messageID: String? = nil,
        idempotencyKey: String? = nil
    ) async throws -> ChatStream {
        try Namespace.requireText(message, "message")
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count > Chat.messageContentMax {
            // The server trims, then enforces this bound, then 422s. Naming
            // the limit here turns that into a sentence the caller can act
            // on. The constant is declared once rather than inlined, because
            // an undeclared bound is how a caller discovers a limit from a
            // failure.
            throw EventiumError.invalidArgument(
                "message must be at most \(Chat.messageContentMax) characters after "
                + "trimming, got \(trimmed.count)")
        }
        try Namespace.requireUUID(threadID, "threadID")
        guard Namespace.streamModes.contains(mode) else {
            throw EventiumError.invalidArgument(
                "mode must be one of \(Namespace.streamModes), got \"\(mode)\"")
        }
        if let workspaceID, !workspaceID.isEmpty {
            try Namespace.requireUUID(workspaceID, "workspaceID")
        }
        if let clientRequestID, !clientRequestID.isEmpty {
            try Namespace.requireUUID(clientRequestID, "clientRequestID")
        }
        if let messageID, !messageID.isEmpty {
            try Namespace.requireUUID(messageID, "messageID")
        }

        var body: [String: Any] = [
            "schema_version": "1.0",
            "thread_id": threadID,
            "client_request_id": (clientRequestID?.isEmpty == false)
                ? clientRequestID!
                : Namespace.newClientRequestID(),
            "message": [
                "id": (messageID?.isEmpty == false) ? messageID! : Namespace.newUUID(),
                "content": message,
            ] as [String: Any],
            "mode": mode,
        ]
        // NOT a field of this operation's schema -- it belongs to thread
        // creation. Forwarded unchanged because it was already being sent,
        // and removing it would break a caller for no measured gain.
        if let workspaceID, !workspaceID.isEmpty { body["workspace_id"] = workspaceID }

        // POST /api/chat/stream is one of the five operations the contract
        // marks Idempotency-Key REQUIRED, and nothing set it on this path, so
        // no caller could supply one even knowing it was needed. This path
        // builds its URLRequest directly rather than through Client.send, so
        // it mints its own. Caller value wins.
        var request = Request(
            "POST", APIPaths.of("chat_stream"), body: body,
            idempotencyKey: (idempotencyKey?.isEmpty == false)
                ? idempotencyKey!
                : Client.newIdempotencyKey(),
            accept: "application/x-ndjson")
        request.accept = "application/x-ndjson"

        var message2 = try client.urlRequest(for: request)
        if let lastEventID, !lastEventID.isEmpty {
            message2.setValue(lastEventID, forHTTPHeaderField: "Last-Event-ID")
        }
        message2.timeoutInterval = client.streamTimeout

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await client.urlSession.dataCompat(for: message2)
        } catch {
            throw EventiumError.transport(
                "POST /api/chat/stream failed before a response arrived: \(error)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw EventiumError.transport("the response was not HTTP")
        }

        let requestID = http.allHeaderFields
            .first { ($0.key as? String)?.lowercased() == "x-request-id" }?
            .value as? String ?? ""

        guard (200..<300).contains(http.statusCode) else {
            let decoded = data.isEmpty ? nil : try? JSONSerialization.jsonObject(with: data)
            throw EventiumError.api(APIError.from(
                status: http.statusCode,
                body: decoded,
                requestID: requestID,
                retryAfterHeader: nil))
        }

        let body2 = String(data: data, encoding: .utf8) ?? ""
        return ChatStream(bytes: AsyncLineReader(body: body2), requestID: requestID)
    }
}

public final class MCP: Namespace {
    public func listTools() async throws -> [Any] {
        Page.items(try await client.send(Request("GET", APIPaths.of("mcp_tools"))))
    }

    public func installTool(_ tool: String, scope: String? = nil) async throws -> Any? {
        try Namespace.requireText(tool, "tool")
        var body: [String: Any] = ["tool": tool]
        if let scope, !scope.isEmpty { body["scope"] = scope }
        return try await client.send(
            Request("POST", APIPaths.of("mcp_tools_install"), body: body))
    }

    public func invokeTool(_ tool: String, arguments: [String: Any]) async throws -> Any? {
        try Namespace.requireText(tool, "tool")
        return try await client.send(Request(
            "POST", APIPaths.of("mcp_tools_invoke"),
            body: ["tool": tool, "arguments": arguments]))
    }
}

public final class Skills: Namespace {
    public func list() async throws -> [Any] {
        Page.items(try await client.send(Request("GET", APIPaths.of("skills"))))
    }

    public func install(_ skill: String, scope: String? = nil) async throws -> Any? {
        try Namespace.requireText(skill, "skill")
        var body: [String: Any] = ["skill": skill]
        if let scope, !scope.isEmpty { body["scope"] = scope }
        return try await client.send(Request("POST", APIPaths.of("skills_install"), body: body))
    }
}

public final class Marketplace: Namespace {
    public func listings() async throws -> [Any] {
        Page.items(try await client.send(Request("GET", APIPaths.of("marketplace_listings"))))
    }

    public func createListing(_ listing: [String: Any]) async throws -> Any? {
        try await client.send(
            Request("POST", APIPaths.of("marketplace_listings"), body: listing))
    }

    public func install(listingID: String, options: [String: Any]? = nil) async throws -> Any? {
        try Namespace.requireText(listingID, "listingID")
        return try await client.send(Request(
            "POST",
            APIPaths.fill(APIPaths.of("marketplace_install"), "listing_id", listingID),
            body: options))
    }
}

public final class Documents: Namespace {
    /// Supply `content` or `url`.
    public func ingest(_ document: [String: Any]) async throws -> Any? {
        guard document["content"] != nil || document["url"] != nil else {
            throw EventiumError.invalidArgument("document ingestion needs content or url")
        }
        return try await client.send(
            Request("POST", APIPaths.of("documents_ingest"), body: document))
    }
}

public final class Media: Namespace {
    public func initUpload(
        _ descriptor: [String: Any], idempotencyKey: String? = nil
    ) async throws -> Any? {
        try await client.send(Request(
            "POST", APIPaths.of("media_uploads_init"),
            body: descriptor, idempotencyKey: idempotencyKey))
    }
}

public final class Workspaces: Namespace {
    /// `POST /api/workspaces/{workspace_id}/agent-selection`.
    ///
    /// CORRECTED 2026-12-11: this sent PUT, and said PUT, through every
    /// release to 0.1.0. The contract declares POST, and the gateway routes
    /// only POST. Measured:
    ///
    ///     PUT  /api/workspaces/<uuid>/agent-selection -> 405 method not allowed
    ///     POST /api/workspaces/<uuid>/agent-selection -> routed
    ///
    /// The 405 was especially hard to see from an application, because it
    /// comes back in the edge PROXY's envelope (`{"code":405,...}`) rather
    /// than the gateway's `eventium.error.v1` dialect, so it never reached
    /// the error handling that would have named it.
    public func selectAgent(
        workspaceID: String, selection: [String: Any], idempotencyKey: String? = nil
    ) async throws -> Any? {
        try Namespace.requireUUID(workspaceID, "workspaceID")
        return try await client.send(Request(
            "POST",
            APIPaths.fill(APIPaths.of("workspace_agent_selection"), "workspace_id", workspaceID),
            body: selection, idempotencyKey: idempotencyKey))
    }

    /// `POST /api/workspaces/{workspace_id}/memory-selection`.
    ///
    /// CORRECTED 2026-12-11 from PUT, which answers 405. See `selectAgent`.
    public func selectMemory(
        workspaceID: String, selection: [String: Any], idempotencyKey: String? = nil
    ) async throws -> Any? {
        try Namespace.requireUUID(workspaceID, "workspaceID")
        return try await client.send(Request(
            "POST",
            APIPaths.fill(APIPaths.of("workspace_memory_selection"), "workspace_id", workspaceID),
            body: selection, idempotencyKey: idempotencyKey))
    }
}
