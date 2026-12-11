import Foundation

/// Motion curves for the opening animation: soft, physical timing instead of straight lines.
public enum SplashMotion {
    public static func progress(_ t: Double, from a: Double, to b: Double) -> Double {
        min(max((t - a) / (b - a), 0), 1)
    }

    /// Ease-out cubic.
    public static func ease(_ x: Double) -> Double { 1 - pow(1 - min(max(x, 0), 1), 3) }

    /// Spring settle: overshoots a little (~8%) and settles at 1.
    public static func spring(_ x: Double) -> Double {
        let x = min(max(x, 0), 1)
        guard x < 1 else { return 1 }
        return 1 - exp(-7 * x) * cos(8.5 * x) * (1 - x * 0.2)
    }

    /// After the ball leaves the net: falls to the floor and bounces, losing energy each time.
    public struct Fall {
        /// Drop height (net bottom → floor), any unit.
        public var height: Double
        /// Seconds of the first fall.
        public var fallTime = 0.36
        /// Each bounce keeps this share of the height.
        public var restitution = 0.3
        /// Seconds around a floor contact where the ball squashes.
        public var squashWindow = 0.07
        public init(height: Double) { self.height = height }

        /// Height above the floor (0 = touching) and squash (1 = round, <1 = flattened) `dt` s after release.
        public func state(at dt: Double) -> (above: Double, squash: Double) {
            guard dt > 0 else { return (height, 1) }
            if dt < fallTime {
                let u = dt / fallTime
                return (height * (1 - u * u), squash(distance: fallTime - dt))
            }
            var t = dt - fallTime
            var h = height
            var contact = 0.0  // time since the last floor contact
            for _ in 0..<3 {
                h *= restitution
                let half = fallTime * sqrt(h / height)
                if t < 2 * half {
                    let u = (t - half) / half  // −1 … 1, 0 at the top
                    contact = min(t, 2 * half - t)
                    return (h * (1 - u * u), squash(distance: contact))
                }
                t -= 2 * half
            }
            return (0, 1)
        }

        private func squash(distance: Double) -> Double {
            guard distance < squashWindow else { return 1 }
            return 1 - 0.22 * (1 - distance / squashWindow)
        }

        /// When the ball comes to rest.
        public var settleTime: Double {
            var total = fallTime, h = height
            for _ in 0..<3 { h *= restitution; total += 2 * fallTime * sqrt(h / height) }
            return total
        }
    }
}
