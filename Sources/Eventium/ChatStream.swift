// NDJSON streaming for /api/chat/stream.
//
// Copyright 2026 Titan Virtual Corp.
// SPDX-License-Identifier: Apache-2.0
//
// Three things about this endpoint drive the design:
//
//   * It is NDJSON, not SSE. One JSON object per line.
//   * The HTTP status is sent BEFORE the first token exists, so a failure
//     arrives inside a 200 as an error event. A client that checks only the
//     status reports a failed turn as a success with no content.
//   * A stream that stops early looks exactly like one that finished. The
//     difference is the terminal done event, which is why `completed`
//     exists and why ending without one throws rather than returning.

import Foundation

/// One event of a chat turn.
///
/// The payload lives under `data`, not at the top level: the envelope is
/// `{type, event_id, sequence, data: {...}}`. That is observed behaviour --
/// the contract types this operation as `application/x-ndjson` with no
/// schema -- and it is kept identical to the Python and C SDKs.
public struct ChatEvent: @unchecked Sendable {
    public let raw: [String: Any]

    public init(raw: [String: Any]) { self.raw = raw }

    /// The event's `type`, or `""`.
    public var type: String { raw["type"] as? String ?? "" }

    /// The event's payload object, or empty.
    public var data: [String: Any] { raw["data"] as? [String: Any] ?? [:] }

    /// The incremental text of a `response.delta`, or `""`.
    ///
    /// The `delta`, `text`, `content` precedence is the same as every other
    /// official SDK's.
    public var text: String {
        guard type == "response.delta" else { return "" }
        for key in ["delta", "text", "content"] {
            if let value = data[key] as? String { return value }
        }
        return ""
    }

    /// The event id, used to resume.
    public var id: String? { raw["event_id"] as? String }

    /// The event's monotonic sequence, if it has one.
    public var sequence: Int? { raw["sequence"] as? Int }

    /// Whether this event ends the stream.
    public var isTerminal: Bool {
        ["done", "error", "request.cancelled"].contains(type)
    }
}

/// A chat turn, read as an async sequence of events.
public final class ChatStream: @unchecked Sendable {
    private let lines: AsyncLineReader
    private var lastSequence: Int?

    /// Whether a terminal event was seen.
    ///
    /// `false` after an early exit, which is the honest reading of a
    /// partial answer: it was not finished, it was stopped.
    public private(set) var completed = false

    /// The newest event id seen. Pass it back as `lastEventID` to
    /// **resume** a turn rather than re-run it.
    public private(set) var lastEventID = ""

    public let requestID: String

    init(bytes: AsyncLineReader, requestID: String) {
        self.lines = bytes
        self.requestID = requestID
    }

    /// The next event, or `nil` at the end of a **completed** turn.
    ///
    /// - Throws: ``EventiumError/stream(_:)`` for an in-stream `error`
    ///   event, for events out of sequence order, and for a stream that
    ///   ended without its terminal event.
    public func next() async throws -> ChatEvent? {
        while let line = try await lines.next() {
            if let event = try handle(line) { return event }
            // A blank or unparseable line is skipped rather than ending the
            // turn: a heartbeat must not look like an end.
        }
        if !completed {
            // The connection closed between the last delta and the terminal
            // event. Reporting this as a clean end is how a truncated reply
            // gets stored as a complete one.
            throw EventiumError.stream(
                "the stream ended without its terminal event; the turn did not finish. "
                + "Resume from last_event_id=\"\(lastEventID)\".")
        }
        return nil
    }

    /// Accumulates the whole turn's text. Fails if the turn did not finish.
    public func collectText() async throws -> String {
        var out = ""
        while let event = try await next() { out += event.text }
        return out
    }

    private func handle(_ line: String) throws -> ChatEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let raw = object as? [String: Any] else { return nil }

        let event = ChatEvent(raw: raw)

        if let sequence = event.sequence {
            if let previous = lastSequence, sequence <= previous {
                // Out of order or replayed. Silently accepting it would
                // duplicate or reorder text in the rendered answer.
                throw EventiumError.stream(
                    "event sequence went backwards: \(previous) then \(sequence)")
            }
            lastSequence = sequence
        }
        if let id = event.id, !id.isEmpty { lastEventID = id }

        if event.type == "error" {
            completed = true
            let message = event.data["message"] as? String
            throw EventiumError.stream(
                message ?? "the gateway reported an error inside the stream")
        }
        if event.isTerminal { completed = true }
        return event
    }
}

/// Splits an incoming byte stream into lines.
///
/// `URLSession.bytes(for:)` is unavailable on Linux in Swift 5.10, so the
/// body is read whole and split here. That is honest rather than ideal: a
/// turn is buffered before its first event is delivered. The alternative
/// is a second transport, and a second transport is where two
/// implementations of the same protocol drift.
final class AsyncLineReader: @unchecked Sendable {
    private var remaining: [String]
    private var index = 0

    init(body: String) {
        self.remaining = body.components(separatedBy: "\n")
    }

    func next() async throws -> String? {
        guard index < remaining.count else { return nil }
        defer { index += 1 }
        return remaining[index]
    }
}

/// `for try await event in stream`.
///
/// The iterator forwards to ``ChatStream/next()``, so every guarantee that
/// method makes still holds inside a `for` loop: an in-stream `error` event
/// throws, events out of sequence order throw, and a stream that ends without
/// its terminal event throws rather than ending the loop quietly.
///
/// That last one is why this conformance forwards rather than reimplementing.
/// An iterator that returned `nil` at the end of the bytes would turn a
/// truncated answer into a clean loop exit, which is the whole failure this
/// type exists to prevent -- and it would look perfectly idiomatic.
extension ChatStream: AsyncSequence {
    public typealias Element = ChatEvent

    public struct AsyncIterator: AsyncIteratorProtocol {
        private let stream: ChatStream

        init(_ stream: ChatStream) { self.stream = stream }

        public mutating func next() async throws -> ChatEvent? {
            try await stream.next()
        }
    }

    public func makeAsyncIterator() -> AsyncIterator { AsyncIterator(self) }
}
