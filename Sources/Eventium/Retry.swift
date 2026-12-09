// When a request may be sent again, and how long to wait.
//
// Copyright 2026 Titan Virtual Corp.
// SPDX-License-Identifier: Apache-2.0
//
// The rule that matters is the second one. A non-idempotent request that
// failed TRANSIENTLY may already have been applied -- the gateway could
// have processed it and lost the response -- so replaying it risks a silent
// duplicate. A duplicate is worse than a visible error, so this SDK does
// not retry one unless the caller supplied an idempotency key or the server
// itself said retryable: true.

import Foundation

enum Retry {
    static func isIdempotent(_ method: String) -> Bool {
        ["GET", "HEAD", "OPTIONS", "PUT", "DELETE"].contains(method.uppercased())
    }

    static func shouldRetry(
        _ failure: EventiumError,
        method: String,
        idempotencyKey: String?,
        attempt: Int,
        maxRetries: Int
    ) -> Bool {
        guard attempt < maxRetries, failure.isRetryable else { return false }
        if isIdempotent(method) || !(idempotencyKey ?? "").isEmpty { return true }

        // Non-idempotent, no key: only an explicit server statement unlocks
        // a replay. An inferred retryable is this SDK's guess, and a guess
        // is not a good enough reason to risk applying a write twice.
        guard let api = failure.apiError else { return false }
        return api.retryableStated && api.retryable
    }

    /// How long to wait before the next attempt, in seconds.
    ///
    /// Full jitter: uniform over `[0, capped exponential]` rather than
    /// `capped/2 + jitter`. Full jitter spreads a thundering herd properly;
    /// the half-and-jitter variant leaves every client waking in the same
    /// half of the window.
    static func backoff(
        _ policy: RetryPolicy,
        attempt: Int,
        stated: TimeInterval?
    ) -> TimeInterval {
        if let stated {
            // Honoured, but capped: a mistaken or hostile Retry-After must
            // not be able to park a caller for an hour.
            if stated < 0 { return 0 }
            return min(stated, policy.maxRetryAfter)
        }

        var ceiling = policy.initialBackoff
        var step = 0
        while step < attempt && ceiling < policy.maxBackoff {
            ceiling *= 2
            step += 1
        }
        ceiling = min(ceiling, policy.maxBackoff)
        guard ceiling > 0 else { return 0 }
        return TimeInterval.random(in: 0...ceiling)
    }
}
