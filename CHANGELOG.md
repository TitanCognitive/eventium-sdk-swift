# Changelog

All notable changes to the Eventium Swift SDK.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/).

## [Unreleased]

Nothing yet.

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
