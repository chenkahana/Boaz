import CoreGraphics
import Foundation

/// Device status selects the eligible posture; angle changes only reset its settling deadline.
public struct DuoPostureGate {
    public static let settlingTime = Duration.seconds(2)
    public struct Sample: Hashable {
        public let isPartiallyOpen: Bool
        public let hasFold: Bool
        public let angle: Double?
        public var canSplit: Bool { isPartiallyOpen && hasFold }

        public init(isPartiallyOpen: Bool, hasFold: Bool, angle: Double?) {
            self.isPartiallyOpen = isPartiallyOpen
            self.hasFold = hasFold
            self.angle = angle.flatMap { $0.isFinite ? $0 : nil }
        }
    }

    private var sample: Sample?
    private var deadline: Duration?

    public init() {}

    /// The next deadline, measured on a monotonic clock. Repeated identical samples don't extend it.
    public mutating func observe(_ next: Sample, at now: Duration) -> Duration? {
        if next != sample {
            sample = next
            deadline = next.canSplit ? now + Self.settlingTime : nil
        }
        return deadline
    }

    public func canEnter(for sample: Sample, deadline: Duration, at now: Duration) -> Bool {
        sample.canSplit && self.sample == sample && self.deadline == deadline && now >= deadline
    }
}

public enum DuoPaneGeometry {
    /// Equal lengths along the divided axis, meeting the real seam without moving or drawing through it.
    /// Uneven exterior safe area becomes outer padding, not a different pane size.
    public static func frames(in bounds: CGRect, fold: CGRect) -> (leading: CGRect, trailing: CGRect)? {
        guard !bounds.isEmpty, !fold.isNull, !fold.isInfinite else { return nil }
        if fold.width > fold.height {
            let span = min(fold.minY - bounds.minY, bounds.maxY - fold.maxY)
            guard span > 0 else { return nil }
            return (CGRect(x: bounds.minX, y: fold.minY - span, width: bounds.width, height: span),
                    CGRect(x: bounds.minX, y: fold.maxY, width: bounds.width, height: span))
        }
        let span = min(fold.minX - bounds.minX, bounds.maxX - fold.maxX)
        guard span > 0 else { return nil }
        return (CGRect(x: fold.minX - span, y: bounds.minY, width: span, height: bounds.height),
                CGRect(x: fold.maxX, y: bounds.minY, width: span, height: bounds.height))
    }
}
