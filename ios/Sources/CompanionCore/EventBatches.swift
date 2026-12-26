import Foundation

/// Hand stream frames to the UI actor in ordered batches, at most one per
/// window, so that a busy fleet costs the phone a few state publishes a
/// second rather than one per tool call.
///
/// Every frame rides the window, not only tokens: with five bots working,
/// tool steps alone arrive about sixteen times a second, and each one used
/// to force a publish and a full Home render of its own. Only what someone
/// is waiting on closes the window early (`closesBatchWindow`): an ask, a
/// notification, an error, a stopped turn, the Live call's line. Hello is
/// always a batch of its own, delivered after everything before it.
///
/// Batches are pulled, not pushed. A consumer still busy with the last batch
/// can take up to four windows together. At that limit the reader waits for
/// the consumer, keeping the next delivery bounded even during hydration.
///
/// A window that reaches `maximumCount` frames closes without waiting out
/// its time. No frame is discarded or reordered while the stream runs: the
/// last folded sequence remains the replay cursor. Cancelling drops what has
/// not been handed over yet, so a reconnect replays it rather than skipping
/// it.
public func eventBatches(
    _ events: AsyncThrowingStream<StreamFrame, Error>,
    intervalNanoseconds: UInt64 = 50_000_000,
    maximumCount: Int = 100,
    cadence: StreamCadence? = nil
) -> StreamBatches {
    precondition(maximumCount > 0)
    let buffer = EventBatchBuffer(interval: intervalNanoseconds, maximumCount: maximumCount, cadence: cadence)
    let reader = Task {
        do {
            for try await frame in events {
                try Task.checkCancellation()
                await buffer.append(frame)
            }
            if Task.isCancelled { await buffer.cancel() } else { await buffer.finish() }
        } catch {
            // Our own cancellation is not the transport failing: nothing
            // pending is handed over, and nothing is thrown.
            if Task.isCancelled { await buffer.cancel() } else { await buffer.finish(throwing: error) }
        }
    }
    return StreamBatches(pump: BatchPump(buffer: buffer, reader: reader))
}

/// The batches of one stream, for a single consumer.
public struct StreamBatches: AsyncSequence, Sendable {
    public typealias Element = [StreamFrame]

    let pump: BatchPump

    public func makeAsyncIterator() -> Iterator {
        Iterator(pump: pump)
    }

    public struct Iterator: AsyncIteratorProtocol {
        let pump: BatchPump

        public mutating func next() async throws -> [StreamFrame]? {
            if Task.isCancelled {
                pump.cancel()
                return nil
            }
            return try await withTaskCancellationHandler {
                try await pump.buffer.next()
            } onCancel: { [pump] in
                pump.cancel()
            }
        }
    }
}

/// Owns the task reading the source. A consumer that stops iterating — it
/// returned, or its task was cancelled — closes the source with it, the way
/// dropping an `AsyncThrowingStream` would.
final class BatchPump: Sendable {
    let buffer: EventBatchBuffer
    private let reader: Task<Void, Never>

    init(buffer: EventBatchBuffer, reader: Task<Void, Never>) {
        self.buffer = buffer
        self.reader = reader
    }

    func cancel() {
        reader.cancel()
        Task { [buffer] in await buffer.cancel() }
    }

    deinit { cancel() }
}

extension Frame {
    /// A frame someone is waiting on. It closes the current window instead
    /// of riding it; everything else (tokens, tool steps, settled replies,
    /// bot and room updates) waits at most one window.
    var closesBatchWindow: Bool {
        switch self {
        case .notify, .liveCall:
            return true
        case let .message(_, message), let .messagePatch(_, message):
            // a new approval, question or secret request
            return message.card?.isPending == true || message.secret?.isPending == true
        case let .runtime(event):
            return ["request.opened", "request.resolved", "runtime.error", "turn.failed", "turn.aborted"]
                .contains(event.type)
        default:
            return false
        }
    }
}

actor EventBatchBuffer {
    let cadence: StreamCadence?
    let interval: UInt64
    let maximumCount: Int
    /// Frames inside the open window.
    private var pending: [StreamFrame] = []
    private var buffered = 0
    private var screens = 0
    private var blockedReader: CheckedContinuation<Void, Never>?

    private var full: Bool { buffered / maximumCount >= 4 || screens >= 2 }

    private func releaseReader() {
        blockedReader?.resume()
        blockedReader = nil
    }

    private func take() -> [StreamFrame] {
        let batch = ready.removeFirst()
        buffered -= batch.count
        if screens > 0 {
            for frame in batch {
                if case .screen = frame.frame { screens -= 1 }
            }
        }
        if !full { releaseReader() }
        return batch
    }
    /// Closed windows the consumer has not taken yet. Consecutive windows
    /// merge into one batch; a hello never merges with anything.
    private var ready: [[StreamFrame]] = []
    private var waiter: CheckedContinuation<[StreamFrame]?, Error>?
    private var timer: Task<Void, Never>?
    private var generation = 0
    /// No more input: the source finished, failed or was cancelled.
    private var ended = false
    /// The source's error, thrown once every batch before it is taken.
    private var failure: Error?

    init(interval: UInt64, maximumCount: Int, cadence: StreamCadence? = nil) {
        self.cadence = cadence
        self.interval = interval
        self.maximumCount = maximumCount
    }

    func append(_ frame: StreamFrame) async {
        guard !ended else { return }
        if full {
            await withCheckedContinuation { blockedReader = $0 }
            guard !ended, !Task.isCancelled else { return }
        }
        buffered += 1
        if case .screen = frame.frame { screens += 1 }
        if case .hello = frame.frame {
            closeWindow()
            ready.append([frame])
            deliver()
            return
        }
        pending.append(frame)
        if full || frame.frame.closesBatchWindow || pending.count >= maximumCount {
            closeWindow()
            deliver()
            return
        }
        guard timer == nil else { return }
        let expected = generation
        let delay = cadence?.nanoseconds ?? interval
        timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            await self?.windowElapsed(expected)
        }
    }

    /// The next batch, waiting for one when none is ready. Nil once the
    /// source has finished (or the stream was cancelled) and every batch
    /// has been taken; a source failure is thrown in its place.
    func next() async throws -> [StreamFrame]? {
        if !ready.isEmpty { return take() }
        if ended {
            if let failure {
                self.failure = nil
                throw failure
            }
            return nil
        }
        precondition(waiter == nil, "one consumer at a time")
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }

    func finish(throwing error: Error? = nil) {
        guard !ended else { return }
        closeWindow()
        ended = true
        releaseReader()
        failure = error
        deliver()
    }

    func cancel() {
        ended = true
        releaseReader()
        failure = nil
        timer?.cancel()
        timer = nil
        pending.removeAll()
        ready.removeAll()
        waiter?.resume(returning: nil)
        waiter = nil
    }

    private func windowElapsed(_ expected: Int) {
        guard expected == generation else { return }
        closeWindow()
        deliver()
    }

    /// Move the open window to the consumer's queue, merging it into a
    /// batch the consumer has not taken yet.
    private func closeWindow() {
        timer?.cancel()
        timer = nil
        generation &+= 1
        guard !pending.isEmpty else { return }
        if !ready.isEmpty, !Self.isHello(ready[ready.count - 1]) {
            ready[ready.count - 1].append(contentsOf: pending)
            pending.removeAll(keepingCapacity: true)
        } else {
            ready.append(pending)
            pending = []
        }
    }

    /// Hand a waiting consumer the next batch, or the end of the stream.
    private func deliver() {
        guard let waiter else { return }
        if !ready.isEmpty {
            self.waiter = nil
            waiter.resume(returning: take())
        } else if ended {
            self.waiter = nil
            if let failure {
                self.failure = nil
                waiter.resume(throwing: failure)
            } else {
                waiter.resume(returning: nil)
            }
        }
    }

    private static func isHello(_ batch: [StreamFrame]) -> Bool {
        guard batch.count == 1, case .hello = batch[0].frame else { return false }
        return true
    }
}

/// Read by the stream actor at the start of each new window.
public final class StreamCadence: @unchecked Sendable {
    private let lock = NSLock()
    private var interval: UInt64 = 100_000_000

    public init() {}

    public func update(busy: Int, screens: Bool, saving: Bool) {
        let milliseconds = screens ? (saving ? 100 : 50) : (saving ? 250 : busy >= 8 ? 160 : 100)
        lock.withLock { interval = UInt64(milliseconds) * 1_000_000 }
    }

    public var nanoseconds: UInt64 { lock.withLock { interval } }
}

extension AsyncThrowingStream<StreamFrame, Error>.Continuation {
    /// With bufferingOldest a dropped element is always the new one. Retry
    /// that frame before reading more bytes, preserving cursor order.
    func enqueueInOrder(_ frame: StreamFrame) async throws {
        var delay: UInt64 = 1_000_000
        while !Task.isCancelled {
            switch yield(frame) {
            case .enqueued: return
            case .dropped:
                try await Task.sleep(nanoseconds: delay)
                delay = min(delay * 2, 16_000_000)
            case .terminated: throw CancellationError()
            @unknown default: throw CancellationError()
            }
        }
        throw CancellationError()
    }
}
