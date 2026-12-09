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
    let thread = try await client.chat.createThread(mode: "single")
    let threadID = Page.field(thread, "id")
    print("thread:", threadID)

    let stream = try await client.chat.stream(message, threadID: threadID)
    for try await event in stream {
        print(event.text, terminator: "")
    }
    print()

    // Reached only when a terminal event arrived: iteration throws otherwise,
    // rather than letting a truncated answer look like a finished one.
    print("completed:", stream.completed, "last event:", stream.lastEventID)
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
