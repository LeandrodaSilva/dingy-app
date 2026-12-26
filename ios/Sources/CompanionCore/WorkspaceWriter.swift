import Foundation

/// Serializes snapshots on the supplied serial queue. Only the latest revision
/// can release waiting sends. Closing orders the last edit before a reload or erase.
@MainActor
public final class WorkspaceWriter<Value: Sendable> {
    public private(set) var isDurable = true
    private let queue: DispatchQueue
    private let write: @Sendable (Value) throws -> Void
    private let completed: @MainActor (Bool) -> Void
    private var pending: Value?
    private var writing = false
    private var closed = false

    public init(queue: DispatchQueue, write: @escaping @Sendable (Value) throws -> Void,
                completed: @escaping @MainActor (Bool) -> Void) {
        self.queue = queue
        self.write = write
        self.completed = completed
    }

    public func submit(_ value: Value) {
        guard !closed else { return }
        isDurable = false
        if writing {
            pending = value
            return
        }
        writing = true
        queue.async { [weak self, write] in
            let saved = (try? write(value)) != nil
            DispatchQueue.main.async { [weak self] in
                self?.finish(saved)
            }
        }
    }

    private func finish(_ saved: Bool) {
        guard !closed else { return }
        writing = false
        if let pending {
            self.pending = nil
            submit(pending)
        } else {
            isDurable = saved
            completed(saved)
        }
    }

    public func flushAndClose() {
        closed = true
        guard let pending else { return }
        self.pending = nil
        queue.async { [write] in try? write(pending) }
    }
}
