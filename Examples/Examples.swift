// Worked examples for the Eventium Swift SDK.
//
// Copyright 2026 Titan Virtual Corp.
// SPDX-License-Identifier: Apache-2.0
//
// Compiled by CI. A README example that nothing builds is a snippet that
// stops compiling the first time an API changes and nobody notices until a
// developer copies it.
//
//   swift run EventiumExamples health
//   swift run EventiumExamples keys
//   swift run EventiumExamples chat "what did we decide about the migration?"
//
// Reads EVENTIUM_API_KEY from the environment. Never hardcode a credential,
// and never ship one in a binary: for credential purposes a mobile app is the
// same as a browser.

import Eventium

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Foundation

func makeClient() throws -> Client {
    guard let key = ProcessInfo.processInfo.environment["EVENTIUM_API_KEY"],
          !key.isEmpty else {
        // Unauthenticated is a legitimate state: /api/health answers without
        // a credential, so the health example still demonstrates something.
        print("note: EVENTIUM_API_KEY is not set; running unauthenticated")
        return try Client()
    }
    return try Client(Configuration(credential: .apiKey(key)))
}

func health(_ client: Client) async throws {
    let result = try await client.health.check()
    print("healthy:", Page.healthIsOK(result))
    print("contract:", client.contractVersion)
}

func keys(_ client: Client) async throws {
    // Page.items, not a hand-written lookup. This listing nests its rows
    // under "keys", and four SDKs once omitted that, so the call returned an
    // empty collection from a perfectly good response.
    let rows = try await client.apiKeys.list()
    print("\(rows.count) key(s)")
    for row in rows {
        print(" -", Page.field(row, "id"), Page.field(row, "name"))
    }
}

func chat(_ client: Client, _ message: String) async throws {
    // A turn belongs to a thread, so the thread comes first. There is no
    // documented operation that streams without one.
    let thread = try await client.chat.createThread(mode: "single")
    // Chat.threadIDFrom, NOT Page.field(thread, "id"). The 201 answers
    // {"schema_version":"1.0","thread":{...,"id":"<uuid>"}}, so reading the
    // top level returns "" from a successful create -- the java and kotlin
    // SDKs shipped exactly that, handing back a null id on every success.
    let threadID = Chat.threadIDFrom(thread)
    print("thread:", threadID)

    // Minted HERE rather than inside the SDK, because RESUMING needs the SAME
    // value: an unknown client_request_id on reconnect makes the server
    // dispatch a SECOND execution instead of re-attaching to the first, which
    // is a silent duplicate run rather than a visible error. A value you never
    // saw cannot be deliberately re-sent, so a resumable caller keeps its own.
    let clientRequestID = Namespace.newClientRequestID()

    // mode is auto, write or rule -- a DIFFERENT enum from createThread's
    // single/multi. Pass the same clientRequestID with a lastEventID to
    // resume rather than re-run.
    let stream = try await client.chat.stream(
        message, threadID: threadID, mode: "auto", clientRequestID: clientRequestID)
    for try await event in stream {
        print(event.text, terminator: "")
    }
    print()

    // Reached only when a terminal event arrived: iteration throws otherwise,
    // rather than letting a truncated answer look like a finished one.
    print("completed:", stream.completed, "last event:", stream.lastEventID)
    if !stream.completed {
        print("resume from last event:", stream.lastEventID,
              "re-sending client_request_id:", clientRequestID,
              "-- a NEW one would start a second execution rather than re-attach")
    }
}

@main
struct Examples {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let command = arguments.first ?? "health"

        do {
            let client = try makeClient()
            switch command {
            case "health":
                try await health(client)
            case "keys":
                try await keys(client)
            case "chat":
                let message = arguments.count > 1
                    ? arguments[1]
                    : "Give me a one-sentence status."
                try await chat(client, message)
            default:
                print("unknown command \"\(command)\"; try health, keys or chat")
                exit(2)
            }
        } catch let error as EventiumError {
            // The SDK's own description, which carries the request id and
            // never the credential.
            print("eventium error:", error.description)
            exit(1)
        } catch {
            print("error:", error)
            exit(1)
        }
    }
}
