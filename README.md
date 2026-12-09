# Eventium SDK for Swift

The official Swift client for the Eventium API — governed Atlas memory, chat,
documents, media, skills and the marketplace — built against the pinned
contract `2026-08-11` (34 paths, 39 operations).

## Status: not published

`eventium-swift` is **not on any package index**, and Swift Package Manager
resolves from a git tag, so there is nothing to add to your `Package.swift`
from a registry yet. Build from this repository.

Six of the eleven official Eventium SDKs ARE now published — TypeScript, Python,
Rust, .NET and Go, plus the CLI — measured against the live registries on
2026-12-09. Swift, C and C++ have no package index by design; Java, Kotlin and PHP
are not published yet. A package is called
available only once it has been installed from a clean machine by someone who
then ran a request against the API — never on the strength of a passing suite.

## Requirements

Swift 5.9 or later. The manifest declares macOS 12, iOS 15, tvOS 15 and
watchOS 8 as floors, which are what `async`/`await` and strict concurrency
checking need.

**Nothing is built or tested in CI yet** — there is no CI in this repository, and
Swift-on-Windows needs a toolchain the authoring workstation does not have, so the
suite has not run here either. Linux is the intended first target. The Apple platform floors are
declared from the language features used, not measured on a device. They are a
statement about what the code requires, not a claim that anyone has run it
there, and the distinction is the point.

## Zero dependencies

`dependencies: []`. Transport is `URLSession`, JSON is `JSONSerialization`,
both from Foundation. Adding `AsyncHTTPClient` would impose SwiftNIO on every
consumer to gain nothing this SDK needs. `MetadataTests` asserts the manifest
still declares nothing, so a dependency cannot arrive without the licensing
audit in [`../LICENSING.md`](../LICENSING.md) being updated.

## Getting started

```swift
import Eventium

let client = try Client(Configuration(
    credential: .apiKey(ProcessInfo.processInfo.environment["EVENTIUM_API_KEY"]!)
))

let health = try await client.health.check()
print(Page.healthIsOK(health))
```

Read the key from the environment. A developer API key does not belong in a
shipped binary: for credential purposes an iOS app is the same as a browser,
so a mobile integration calls your own server, exactly as a web front end
does.

### Listing

```swift
let keys = try await client.apiKeys.list()
for key in keys {
    print(Page.field(key, "id"), Page.field(key, "name"))
}
```

Use `Page.items` rather than reaching for a key yourself. A list response
nests its rows under a name that varies by operation — `items`, `data`,
`results`, `threads`, **`keys`** and others. Four SDKs once omitted `keys`, so
`apiKeys.list()` returned an *empty* collection from a perfectly good
response while three green suites certified it.

### Streaming chat

```swift
let thread = try await client.chat.createThread(mode: "single")
let stream = try await client.chat.stream(
    "What did we decide about the migration?",
    threadID: Page.field(thread, "id"))

for try await event in stream {
    print(event.text, terminator: "")
}
```

`ChatStream` is an `AsyncSequence`, and the iterator forwards to the same
`next()` the manual form uses, so a truncated turn throws out of the `for`
loop rather than ending it quietly. `stream.collectText()` is the one-shot
equivalent.

Three things about this endpoint drive the design, and ignoring any of them
produces a client that silently loses answers:

- It is **NDJSON**, not SSE — one JSON object per line.
- The HTTP status is sent **before the first token exists**, so a failed turn
  arrives inside a `200` as an `error` event. A client that checks only the
  status reports a failure as an empty success.
- A stream that stops early looks exactly like one that finished. The
  difference is the terminal event, so ending without one **throws** rather
  than returning the partial text. Resume from `stream.lastEventID`.

The payload lives under `data` — `data.delta`, then `data.text`, then
`data.content`. A top-level `text` is not the payload, and a test pins that
wrong reading as wrong rather than only pinning the right one as right.

### Errors

```swift
do {
    _ = try await client.apiKeys.list()
} catch let error as EventiumError {
    if let api = error.apiError {
        print(api.status, api.code, api.message)
        if api.retryable && api.retryableStated {
            // The server said so, rather than us inferring it from a number.
        }
    }
}
```

Three error dialects reach a client — the documented `eventium.error.v1`
envelope, a flat `{"error": …}` from the credential layer on every 401, and a
framework `{"code": …, "message": …}` — normalised to one type.

A `503` is both a transient failure and a permanent fail-closed gate, so
`retryable` and `retryableStated` are carried as two separate facts. Retry on
the server's statement, not on the status number.

Retries use **full jitter**: uniform over `[0, capped exponential]`, not
`half + jitter`. A `503` on a POST is not replayed without a server statement
or an idempotency key.

### Credentials never reach your logs

The `authorization` and `x-api-key` headers are refused outright — exactly
those two, the ones this SDK sets. `Cookie` is redacted rather than refused,
because a caller may legitimately need to set one. A test asserts the
non-refusal too: pinning what is *allowed* is what stops someone later
"tightening" the list into the whole redaction set and breaking callers.

## Namespaces

`health`, `platform`, `me`, `apiKeys`, `webhooks`, `chat`, `mcp`, `skills`,
`marketplace`, `documents`, `media`, `workspaces`.

There is no `projects` namespace, and a test walks the path table to keep it
that way. The contract does not publish one.

`client.mcp` is the REST tool-template lane (`/api/mcp/tools*`), which reads
an installable tool table that is **empty in production**. It is **not** the
hosted MCP server and not protocol discovery. For MCP client configuration
see [`../integrations/`](../integrations/).

## Testing

```sh
swift test
```

`swift:5.10-slim` is a **runtime image with no compiler**. Use `swift:5.10`:

```sh
docker run --rm -v "$PWD:/w" -w /w swift:5.10 swift test
```

The suite is offline. Transport behaviour is exercised by intercepting
`URLProtocol` rather than by a real socket, which is a **genuine difference**
from the sibling SDKs: the C, Go and .NET suites drive a loopback server and
therefore cover header framing and connection handling that this one does not.
Recorded here rather than left for someone to discover.

Set `EVENTIUM_SDK_PARITY_REQUIRED=1` to turn a skipped cross-language parity
check into a failure. A skipped test and a passing one are indistinguishable
in a summary line.

## Contributing

See [`../CONTRIBUTING.md`](../CONTRIBUTING.md). The short version: derive
tests from the contract rather than from the code, pair every derived check
with one that proves it found something, and prove a regression test by
reintroducing the defect it guards against.

## Licence

Apache-2.0. See [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE).
