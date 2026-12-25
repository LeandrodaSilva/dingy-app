import Foundation

/// Coalesces changes for widgets and Live Activities. The first change opens
/// a window. Its deadline never moves, and the callback reads the latest state.
@MainActor
public final class SurfaceUpdateWindow {
    private let delay: Duration
    private let publish: () -> Void
    private var pending: Task<Void, Never>?

    public init(delay: Duration = .milliseconds(400), publish: @escaping () -> Void) {
        self.delay = delay
        self.publish = publish
    }

    public func signal() {
        guard pending == nil else { return }
        pending = Task { [weak self, delay] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self else { return }
            self.pending = nil
            self.publish()
        }
    }

    deinit { pending?.cancel() }
}
