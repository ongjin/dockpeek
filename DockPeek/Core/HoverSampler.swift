import Foundation

/// Sample every tick, including idle ones, so speed uses the actual time since
/// the last position even when the poller changes frequency.
struct HoverSampler {
    enum Motion { case unchanged, fast, settled }

    private static let velocityThreshold: CGFloat = 1200  // pt/s
    private var previous: (point: CGPoint, time: TimeInterval, inDock: Bool)?
    private var retryOnStop = false

    mutating func sample(_ point: CGPoint, at time: TimeInterval, in dock: CGRect) -> Motion {
        let inDock = dock.contains(point)
        defer { previous = (point, time, inDock) }

        guard let last = previous else { return .settled }
        if point == last.point, inDock == last.inDock, !retryOnStop { return .unchanged }

        let elapsed = time - last.time
        let distance = hypot(point.x - last.point.x, point.y - last.point.y)
        let fast = elapsed > 0 && distance > Self.velocityThreshold * elapsed

        // A fast pass is ignored. If it ends on an icon, process the first
        // stationary tick there, then go back to skipping identical samples.
        retryOnStop = fast && inDock
        return fast ? .fast : .settled
    }
}
