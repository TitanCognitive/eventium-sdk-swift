# Changelog

All notable changes to the Eventium Swift SDK.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/).

## [Unreleased]

Nothing yet.

## [0.1.6] - 2026-12-11

Three operations the contract publishes had no named path in this SDK.

### Added - `dev_agent_models`, `dev_agent_turn`, `developer_mcp_test_catalog`

The path table carried 27 of the 30 entries the other SDKs name. All three absent
keys are published by the pinned contract (`2026-12-10.1`, 37 paths) and were already
embedded in this package:

```
dev_agent_models            GET   /api/dev/agent/models
dev_agent_turn              POST  /api/dev/agent/turn
developer_mcp_test_catalog  GET   /api/developer/mcp-test/catalog
```

Nothing became unreachable while they were missing — a caller could pass the path
string directly — so this is completeness rather than a defect repair. Found by
independent certification reading the DISTRIBUTED tag tarball, not the repository.

**`ContractTests.testPathTableMatchesPythonSDK` detects exactly this, and it had been
reporting the divergence correctly to nobody.** It resolves the Python SDK by a
monorepo-relative path that is never present in a published tag, so it skipped. The
skip is deliberately honest — this file already explains why it throws `XCTSkip`
rather than returning, *because a bare return reports the test as PASSED* — and
`EVENTIUM_SDK_PARITY_REQUIRED=1` turns absence into a failure. But **the default path
is the one that runs, and the default was the skip.** An override CI sets and a
release does not is a guard for CI, not for the artifact.

Verified with both arms against the **published PyPI `eventium` 0.1.5 wheel** rather
than a monorepo sibling, so this is parity between two distributed artifacts:

```
parity REQUIRED, Python source hidden    exit 1, 2 failures
parity REQUIRED, published Python given  exit 0, 11 tests, 0 failures, 0 skipped
```

The control arm is the point: without it, a pass shows only that the test ran, not
that it could have failed. Full suite on `swift:6.0`: build clean, 71 tests, 0
failures.

## [0.1.5] - 2026-12-11

### Fixed

- **`Idempotency-Key` is now sent on every non-safe request.** It was sent on
  none. The omission was a documented decision resting on a false premise —
  the doc comment on `Chat.createThread` read *"No `Idempotency-Key` is sent,
  matching every other official SDK: the idempotency here is the gateway's,
  and an operation that retries in one language and not another is a
  portability trap."* The reasoning was coherent; the gateway requires the
  header regardless, and without it `POST /api/chat/threads` cannot succeed in
  any language. That comment is replaced rather than deleted, because a false
  claim sitting next to corrected behaviour is worse than no comment.

  The key is minted **once per logical call** and re-sent across the SDK's own
  retries, so a retried write is deduplicated server-side rather than applied
  twice. That *resolves* the portability objection instead of overriding it: a
  key stable for the call makes a retry safe in every language, so doing it
  everywhere removes the asymmetry rather than creating one.

  It is sent on every non-safe method rather than only the five operations the
  contract marks required, because the contract **understates** the
  requirement: the gateway's `IdempotencyService.claim()` takes
  `required: bool = True` and is called from dozens of handlers across chat,
  media, assets, resources, marketplace and the guest runtime. An SDK
  implementing the contract exactly would still be refused on paths the
  contract does not mark, and would break again the day a handler is added.
  The product's own web client takes the same approach and does not consult
  the contract at all.

- **A minted key does not change retry eligibility.** `Retry.shouldRetry` is
  `if isIdempotent(method) || !(idempotencyKey ?? "").isEmpty`, so had the
  minted key reached it, the SDK would have begun auto-retrying writes on
  every path — including those where there is no evidence the server keeps a
  claim to deduplicate against, making the "safe replay" a genuine duplicate
  write. `Client.send` therefore tracks the caller's key separately from the
  one it puts on the wire and passes only the caller's to the retry rule. The
  observable retry behaviour of this SDK is **unchanged** by this release;
  only the header changed.

- **`chat.stream` sends the body the operation actually requires:**
  `schema_version`, `thread_id`, `client_request_id`, `message` as an
  **object** whose `id` is a UUID, and `mode`. `message.id` is required by the
  server but is **not surfaced at the top level of the published schema**, so
  a reader of the contract alone would not know to send it. `mode` is `auto`,
  `write` or `rule` — a *different* closed enum from thread creation's
  `single`/`multi`.

- **`threadID` is now a required argument of `chat.stream`.** It was optional,
  which allowed a one-argument call that constructs a request the gateway
  rejects.

- **`workspaces.selectAgent` and `selectMemory` send `POST`, not `PUT`.** Both
  the code and its doc comments said `PUT`; the contract declares `POST` and
  the gateway routes only `POST`. The `405` was unusually hard to see from an
  application, because it returns in the edge **proxy's** envelope
  (`{"code":405,...}`) rather than the gateway's `eventium.error.v1` dialect,
  so it never reached the error handling that would have named it.

- **A latent bug in the test harness itself.** `ClientTests.clientFor` set
  `Client.testProtocolClasses` *after* constructing the client, but
  `Client.init` **reads** that static to build its session — so the first
  client created in a process got a session that never intercepts and reached
  the real internet (`NSURLErrorCannotFindHost`). It worked only because
  `ClientTests` was never the first test class to run; adding a class earlier
  in the alphabet exposed it immediately, as exactly one failure in the
  alphabetically first test. The assignment is moved above the constructor.

- **A third defect, which only appears once the first is fixed: the response
  envelope was never unwrapped.** `POST /api/chat/threads` answers
  `{"schema_version":"1.0","thread":{...,"id":"<uuid>"}}`, and `Examples.swift` and the README read
  `id` off the **outer** object — so every successful create yielded no id at
  all. Nothing threw, so nothing reported it. The java and kotlin SDKs shipped
  exactly this.

  It was **masked by the missing header**: the call 422'd, so the response path
  was never reached. A parsing bug cannot be found on a request that never
  succeeds, which is why fixing the header revealed this one. New
  ``Chat.threadFrom()` and `Chat.threadIDFrom()`` accept **both** shapes — the contract declares no schema for
  that 201, so it cannot adjudicate which is canonical, and several fixtures
  return it flat.

- `createThread` now sends `schema_version: "1.0"`, which the contract pins and
  which is deliberately not a caller argument.

- `message.content` is bounded client-side at **10000 characters after
  trimming**, the limit the handler enforces, so an over-long message is a
  sentence naming the limit rather than a `422`. Tested **at** the bound as
  well as past it, because an off-by-one there would refuse a message the
  server accepts — the SDK inventing a limit of its own.

- `mode` is validated client-side against `auto`/`write`/`rule` and refused
  **before any request is sent**, with a test asserting zero requests reached
  the wire. It is **optional server-side** and defaults to `auto` there, so the
  client defaults it and sends it rather than demanding it: a caller omitting
  it is fine.

### Changed — the scripted test gateway now enforces the contract

This is the substantive change, because the defects above are not interesting
on their own: **eleven green SDK suites certified them through four releases.**

`ScriptedProtocol` served a response per request index and inspected nothing —
not the method, not the path, not the headers, not the body. A mock that does
not enforce the contract's required parameters certifies conformance it never
tested, and that is *worse* than having no mock, because it produces evidence.

It now refuses what production refuses, with the refusal copied from the live
response rather than invented: `422`, `VALIDATION_FAILED`, the field named in
`details.field`. Two rules, deliberately different in kind, in the new
`Tests/EventiumTests/ContractRequirements.swift`:

1. **Contract-derived.** The required-header set is computed from the pinned
   `openapi.json` by **resolving `$ref`**. Every parameter in that document is
   declared through a `$ref`, so code that reads an operation's `parameters`
   list inline sees objects with no `name`, no `in` and no `required` — it
   finds **zero** required headers and reports a clean result. That blindness
   is the mechanism by which this shipped. Hand-listing the five operations was
   rejected: a hand-listed set goes stale the first time the contract grows an
   operation, and goes stale silently.
2. **Unconditional.** A non-safe request must carry an `Idempotency-Key`
   whatever path it is on. This rule cannot be derived from the contract,
   because the contract understates it — so it is the one assertion written
   out by hand.

Enforcement is **on by default**; a test that wants a bare request has to say
so by name. The permissive default is what certified this defect four times.

Proven by re-introducing the defect rather than assumed. Making
`Client.newIdempotencyKey()` return `""` and re-running the full suite:

| arm | failing tests of 71 |
|---|---|
| fixed SDK | **0** |
| defect re-injected, contract-enforcing gateway | **13** |
| defect re-injected, **the permissive gateway that shipped** | **13** |

Honest attribution, because it differs from php's: disabling the gateway guard
and re-running the same injection also gives 13, so in this package the
explicit wire assertions catch the regression **on their own** and the guard
adds no extra detection *for this particular injection*. Its value here is
prospective — a resource method added later that omits the header fails
without anyone writing a test naming it. That is why the guard's own wiring is
tested directly (`testTheGuardWiringActuallyServesThe422AndNotJustComputesIt`)
rather than inferred from the suite going red: the SDK can no longer build a
bad request, so nothing else would ever exercise the refusal path, and a gate
with nothing behind it reports a clean result either way.

Measured rather than assumed: the three failures that are pre-existing in the
internal staging tree — two stale `2026-08-11` contract literals and two
missing `Page.collectionKeys` entries — **do not exist in this repository**. It
already carries the `2026-12-10.1` pin and both collection keys, so its
baseline was 46 tests / 0 failures and none of those fixes were ported in.

This repository also already carried the `project_id` UUID validation, which
is preserved untouched.

One test asserted the header was **absent**
(`testAThreadCreateMintsAClientThreadIDNotAHeader`). It encoded the defect as
the expectation, so it would have failed this fix and passed the bug. It is
inverted, renamed, and carries a comment saying so.

A new `testTheNewestChangelogHeadingIsThisVersion` ties `Client.version` to
this file. There was **no** such assertion before — and deliberately as an
**equality**, not the `version in changelog` membership form carried by the
php, dotnet and C SDKs, which is satisfied forever by the first released entry.

### Documentation

- The README and `Examples/Examples.swift` already created a thread before
  streaming, which php's did not. Both now also state that **resuming requires
  re-sending the same `clientRequestID`**: an unknown value on reconnect makes
  the server dispatch a second execution instead of re-attaching, which is a
  silent duplicate run rather than a visible error.
- Both document the `mode` enum and the unconditional `Idempotency-Key`.

## [0.1.2] - 2026-12-10

Re-pins the package's contract resource to `2026-12-09.3` (file sha256
`74c7a24b4cc2c5a9e5d67db63a3f6bff312a60ba8cfc2f7728e4b6c5c449fc28`, canonical
sha256 `9e54774c31ec4cd95f91c40f9144198da79c4fb3647086365747f78af8d55da7`). The
preceding tag `v0.1.1` pinned a superseded `2026-08-11` contract; Swift Package
Manager has no retraction mechanism, so this higher tag is the correction —
resolve `from: "0.1.2"`. The surface is 37 paths / 42 operations.

### Changed

- Contract resource advanced from `2026-08-11` to `2026-12-09.3`; README and
  the contract-version literals in the tests and `Contract` doc comment updated
  to match.

### Fixed

- SDK-DEFECT-01 for `GET /api/me/capabilities`: `access_overlays` and
  `privileged_grants` are arrays in the `CapabilityDocumentV1` and were not in
  `collectionKeys`, so the page reader returned an empty array from a
  successful response. Appended (lowest precedence).

## [0.1.0] - 2026-11-12

Initial release. **Not published** to the Swift Package Index or tagged for
Swift Package Manager consumption; see the status note in the README.

### Added

- An async/await client for every operation in the published Eventium
  developer contract, across twelve namespaces, with the contract pinned at
  `2026-08-11` and shipped as a package resource.
- **Zero package dependencies.** Transport is URLSession, JSON is
  JSONSerialization.
- One error enum over the gateway's three wire dialects. `APIError` carries
  `code`, `retryable` and `retryableStated` — the last of which records
  whether the *server* stated retryability or the SDK inferred it, because
  a 503 is returned both for a transient failure and for a permanently
  closed entitlement gate.
- NDJSON chat streaming with `Last-Event-ID` resumption, out-of-order
  detection, and a truncated-stream error: a 200 is not a completed turn.
- Bounded, full-jitter retries that refuse to replay a non-idempotent
  request without an idempotency key or an explicit server statement.
- Strict concurrency checking enabled, and `Sendable` conformance stated
  rather than assumed.

### Notes

- The contract-derived SDK-DEFECT-01 guard is present from the first
  commit, and the streaming payload is read from `data` — both of which
  earlier SDKs in this family got wrong.
- The transport tests intercept at the URLProtocol layer rather than
  running a socket server, which is a real difference from the other SDKs
  and is stated in the README.
