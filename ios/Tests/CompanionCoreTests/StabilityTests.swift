import XCTest
@testable import CompanionCore

final class StabilityTests: XCTestCase {
    private static func delta(_ seq: Int) -> StreamFrame {
        StreamFrame(frame: .runtime(RuntimeEvent(type: "content.delta", threadId: "agent-\(seq % 50)",
                                                  delta: "x", streamKind: "assistant_text")), seq: seq)
    }

    func testSlowReaderBoundsBacklogForFiftyAgents() async throws {
        let source = AsyncThrowingStream<StreamFrame, Error>.makeStream()
        let batches = eventBatches(source.stream, intervalNanoseconds: 60_000_000_000)
        for seq in 1...10_000 { source.continuation.yield(Self.delta(seq)) }
        source.continuation.finish()
        try await Task.sleep(nanoseconds: 300_000_000)
        var state = CompanionState()
        state.resetCursor("stress:0")
        var maximum = 0
        var deliveries = 0
        var expected = 1
        for try await batch in batches {
            maximum = max(maximum, batch.count)
            deliveries += 1
            XCTAssertEqual(batch.compactMap(\.seq), Array(expected..<(expected + batch.count)))
            expected += batch.count
            var next = state
            next.applyBatch(batch)
            state = next
        }
        print("[50 agents] frames=\(expected - 1) deliveries=\(deliveries) largest=\(maximum)")
        XCTAssertEqual(state.cursor, "stress:10000")
        XCTAssertEqual(state.streaming.count, 50)
        XCTAssertTrue(state.streaming.values.allSatisfy { $0.count == 200 })
        XCTAssertLessThanOrEqual(maximum, 400)
    }

    func testFullTransportRetriesInOrder() async throws {
        let source = AsyncThrowingStream<StreamFrame, Error>.makeStream(bufferingPolicy: .bufferingOldest(2))
        let producer = Task {
            for seq in 1...100 { try await source.continuation.enqueueInOrder(Self.delta(seq)) }
            source.continuation.finish()
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        var actual = [Int]()
        for try await frame in source.stream { if let seq = frame.seq { actual.append(seq) } }
        try await producer.value
        XCTAssertEqual(actual, Array(1...100))
    }

    func testCancellationReleasesBlockedProducerAndScreenFrames() async throws {
        let buffer = EventBatchBuffer(interval: 60_000_000_000, maximumCount: 100)
        let screen = StreamFrame(frame: .screen(botId: "b", png: "data", mime: "image/png"), seq: 1)
        await buffer.append(screen)
        await buffer.append(screen)
        let done = expectation(description: "producer released")
        let producer = Task {
            await buffer.append(screen)
            done.fulfill()
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        await buffer.cancel()
        await fulfillment(of: [done], timeout: 2)
        await producer.value
        let next = try await buffer.next()
        XCTAssertNil(next)
    }

    func testReplayedDeltasAreIgnoredWithoutSkippingGapsOrUnnumberedEvents() {
        var state = CompanionState()
        state.resetCursor("stress:0")
        state.applyBatch([Self.delta(1), Self.delta(51)])
        var unnumbered = Self.delta(101)
        unnumbered.seq = nil
        let fresh = state.applyBatch([Self.delta(1), Self.delta(51), Self.delta(101), Self.delta(101), unnumbered])
        XCTAssertEqual(fresh.count, 2)
        XCTAssertEqual(state.streaming["agent-1"], "xxxx")
        XCTAssertTrue(state.applyBatch([Self.delta(51)]).isEmpty)
        XCTAssertEqual(state.cursor, "stress:101")
        state.resetCursor("new:0")
        XCTAssertEqual(state.applyBatch([Self.delta(1)]).count, 1)
        XCTAssertEqual(state.cursor, "new:1")
    }

    func testFailedRuntimeReleasesPartialText() {
        var state = CompanionState()
        state.apply(Self.delta(1))
        state.apply(.runtime(RuntimeEvent(type: "content.delta", threadId: "agent-1", delta: "partial", streamKind: "reasoning_text")))
        state.apply(.runtime(RuntimeEvent(type: "runtime.error", threadId: "agent-1")))
        XCTAssertNil(state.streaming["agent-1"])
        XCTAssertNil(state.reasoning["agent-1"])
    }

    func testUnrelatedOutputCannotFinishAWorkflowAfterFailure() {
        let pending = PendingStep(id: UUID(), thread: "t", agent: "agent-1")
        var prompt = Message(id: "user", role: .user, kind: .text, at: 1)
        prompt.sendId = pending.id.uuidString
        var reply = Message(id: "reply", role: .bot, kind: .text, at: 2)
        reply.text = "not a confirmed final reply"
        reply.turnTerminal = false
        XCTAssertNil(pending.result(in: [prompt, reply]))
        var other = prompt
        other.id = "other"
        other.sendId = UUID().uuidString
        reply.turnTerminal = true
        XCTAssertNil(pending.result(in: [prompt, other, reply]))
        XCTAssertEqual(pending.result(in: [prompt, reply]), reply.text)
    }
}

private final class DiskProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var writes: [Int] = []
    var values: [Int] { lock.withLock { writes } }
    func write(_ n: Int) {
        lock.withLock { writes.append(n) }
    }
}

extension StabilityTests {
    @MainActor
    func testBurstOnlyConfirmsTheNewestSnapshot() async {
        let probe = DiskProbe()
        let done = expectation(description: "latest confirmed")
        let writer = WorkspaceWriter<Int>(queue: DispatchQueue(label: "burst"), write: { probe.write($0) }) { saved in
            XCTAssertTrue(saved)
            XCTAssertEqual(probe.values, [1, 100])
            done.fulfill()
        }
        for n in 1...100 { writer.submit(n) }
        XCTAssertFalse(writer.isDurable)
        await fulfillment(of: [done], timeout: 3)
        XCTAssertTrue(writer.isDurable)
    }

    @MainActor
    func testClosingBeforeSwitchOrdersFinalEditBeforeReload() async {
        let probe = DiskProbe()
        let queue = DispatchQueue(label: "switch")
        let done = expectation(description: "reload")
        let writer = WorkspaceWriter<Int>(queue: queue, write: { probe.write($0) }) { _ in
            XCTFail("Obsolete writer released a send")
        }
        writer.submit(1)
        writer.submit(2)
        writer.submit(3)
        writer.flushAndClose()
        queue.async {
            XCTAssertEqual(probe.values, [1, 3])
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 3)
    }

    @MainActor
    func testFailedSaveRequiresSuccessfulRetry() async {
        let failed = expectation(description: "locked")
        let retried = expectation(description: "unlocked")
        let writer = WorkspaceWriter<Int>(queue: DispatchQueue(label: "retry"), write: { n in
            if n == 1 { throw CocoaError(.fileWriteNoPermission) }
        }) { saved in
            if saved { retried.fulfill() } else { failed.fulfill() }
        }
        writer.submit(1)
        await fulfillment(of: [failed], timeout: 3)
        XCTAssertFalse(writer.isDurable)
        writer.submit(2)
        await fulfillment(of: [retried], timeout: 3)
        XCTAssertTrue(writer.isDurable)
    }
}
