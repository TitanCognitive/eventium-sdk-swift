// NDJSON streaming behaviour.
//
// Copyright 2026 Titan Virtual Corp.
// SPDX-License-Identifier: Apache-2.0
//
// ChatStream reads from a line source, so the whole NDJSON state machine is
// exercised directly -- real line splitting, real JSON, no network. The
// HTTP layer around it is covered in ClientTests.

import XCTest
@testable import Eventium

final class StreamTests: XCTestCase {
    private func stream(_ lines: [String]) -> ChatStream {
        ChatStream(
            bytes: AsyncLineReader(body: lines.joined(separator: "\n") + "\n"),
            requestID: "req_test")
    }

    func testACompleteTurnStreamsAndReportsCompleted() async throws {
        // The real envelope: the payload is under "data", not at the top
        // level.
        let turn = stream([
            #"{"type":"response.delta","data":{"delta":"Hel"},"sequence":1,"event_id":"e1"}"#,
            #"{"type":"response.delta","data":{"delta":"lo"},"sequence":2,"event_id":"e2"}"#,
            #"{"type":"done","sequence":3,"event_id":"e3"}"#,
        ])

        let text = try await turn.collectText()
        XCTAssertEqual(text, "Hello")
        XCTAssertTrue(turn.completed, "a terminal event was seen")
        XCTAssertEqual(turn.lastEventID, "e3")
        XCTAssertEqual(turn.requestID, "req_test")
    }

    func testATopLevelTextIsNotThePayload() {
        // The assertion that fails if the payload is read from the top
        // level. The Rust SDK shipped that bug with fixtures written to
        // match it -- SDK-DEFECT-01's failure mode, inside the programme
        // built to prevent it.
        let flat = ChatEvent(raw: ["type": "response.delta", "text": "hi"])
        XCTAssertEqual(flat.text, "", "a top-level `text` is not the event payload")

        for key in ["delta", "text", "content"] {
            let nested = ChatEvent(raw: ["type": "response.delta", "data": [key: "hi"]])
            XCTAssertEqual(nested.text, "hi", "data.\(key) was not read")
        }

        // Precedence, same as every other official SDK.
        let both = ChatEvent(raw: [
            "type": "response.delta",
            "data": ["content": "c", "text": "t", "delta": "d"],
        ])
        XCTAssertEqual(both.text, "d")

        // Only a delta carries text.
        let done = ChatEvent(raw: ["type": "done", "data": ["delta": "hi"]])
        XCTAssertEqual(done.text, "")
    }

    func testATurnThatStopsEarlyIsAnErrorNotAnEnd() async throws {
        // No done event. A 200 is not a completed turn, and reporting this
        // as a clean end is how a truncated reply gets stored as a complete
        // one.
        let turn = stream([
            #"{"type":"response.delta","data":{"delta":"par"},"sequence":1,"event_id":"e1"}"#,
        ])

        do {
            _ = try await turn.collectText()
            XCTFail("a truncated turn must be an error")
        } catch let error as EventiumError {
            guard case .stream(let message) = error else {
                return XCTFail("expected a stream error, got \(error)")
            }
            XCTAssertTrue(message.contains("terminal"))
        }
        XCTAssertFalse(turn.completed)
        XCTAssertEqual(turn.lastEventID, "e1", "the resume point must survive the failure")
    }

    func testAnErrorEventInsideA200IsAnError() async throws {
        let turn = stream([
            #"{"type":"response.delta","data":{"delta":"x"},"sequence":1}"#,
            #"{"type":"error","data":{"message":"the model refused"},"sequence":2}"#,
        ])

        var seen = 0
        do {
            while try await turn.next() != nil { seen += 1 }
            XCTFail("an in-stream error event must surface as a failure")
        } catch let error as EventiumError {
            guard case .stream(let message) = error else {
                return XCTFail("expected a stream error, got \(error)")
            }
            XCTAssertTrue(
                message.contains("refused"),
                "the server's own message must survive: \(message)")
        }
        XCTAssertEqual(seen, 1)
    }

    func testEventsOutOfOrderAreRefused() async throws {
        let turn = stream([
            #"{"type":"response.delta","data":{"delta":"a"},"sequence":2}"#,
            #"{"type":"response.delta","data":{"delta":"b"},"sequence":1}"#,
        ])

        _ = try await turn.next()
        do {
            _ = try await turn.next()
            XCTFail("an out-of-order event must be refused")
        } catch let error as EventiumError {
            guard case .stream(let message) = error else {
                return XCTFail("expected a stream error, got \(error)")
            }
            XCTAssertTrue(message.contains("backwards"))
        }
    }

    func testABlankLineIsAHeartbeatNotAnEnd() async throws {
        let turn = stream([
            #"{"type":"response.delta","data":{"delta":"a"},"sequence":1}"#,
            "",
            #"{"type":"done","sequence":2}"#,
        ])

        let text = try await turn.collectText()
        XCTAssertEqual(text, "a")
        XCTAssertTrue(turn.completed)
    }

    func testAnUnparseableLineIsSkippedNotFatal() async throws {
        let turn = stream([
            #"{"type":"response.delta","data":{"delta":"a"},"sequence":1}"#,
            "not json at all",
            #"{"type":"done","sequence":2}"#,
        ])

        let text = try await turn.collectText()
        XCTAssertEqual(text, "a")
        XCTAssertTrue(turn.completed)
    }

    func testTerminalEventsAreExactlyThree() {
        for type in ["done", "error", "request.cancelled"] {
            XCTAssertTrue(ChatEvent(raw: ["type": type]).isTerminal, type)
        }
        XCTAssertFalse(ChatEvent(raw: ["type": "response.delta"]).isTerminal)
    }
}
