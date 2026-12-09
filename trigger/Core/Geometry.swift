import Foundation

/// Integer pixel rectangle, half-open: columns `x1..<x2`, rows `y1..<y2`.
public struct PixelRect: Equatable, Hashable, Sendable {
    public var x1: Int
    public var y1: Int
    public var x2: Int
    public var y2: Int

    public init(x1: Int, y1: Int, x2: Int, y2: Int) {
        self.x1 = x1
        self.y1 = y1
        self.x2 = x2
        self.y2 = y2
    }

    public var width: Int { max(0, x2 - x1) }
    public var height: Int { max(0, y2 - y1) }
    public var isEmpty: Bool { width == 0 || height == 0 }

    public func clamped(width w: Int, height h: Int) -> PixelRect {
        let cx1 = min(max(x1, 0), w)
        let cy1 = min(max(y1, 0), h)
        return PixelRect(x1: cx1, y1: cy1, x2: max(cx1, min(x2, w)), y2: max(cy1, min(y2, h)))
    }
}

/// Axis-aligned box in pixel coordinates; (x, y) is the top-left corner (image convention, y down).
public struct BoundingBox: Equatable, Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        precondition(width >= 0 && height >= 0, "BoundingBox width/height must be >= 0")
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public static func fromCorners(x1: Double, y1: Double, x2: Double, y2: Double) -> BoundingBox {
        BoundingBox(x: x1, y: y1, width: max(0, x2 - x1), height: max(0, y2 - y1))
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var area: Double { width * height }
    public var centerX: Double { x + width / 2 }
    public var centerY: Double { y + height / 2 }

    public func intersectionArea(with other: BoundingBox) -> Double {
        let w = min(maxX, other.maxX) - max(x, other.x)
        let h = min(maxY, other.maxY) - max(y, other.y)
        return max(0, w) * max(0, h)
    }

    public func iou(with other: BoundingBox) -> Double {
        let inter = intersectionArea(with: other)
        let union = area + other.area - inter
        return union > 0 ? inter / union : 0
    }

    public func contains(x px: Double, y py: Double) -> Bool {
        x <= px && px <= maxX && y <= py && py <= maxY
    }

    /// Grown by `ratio` of width/height on every side.
    public func expanded(by ratio: Double) -> BoundingBox {
        let dx = width * ratio
        let dy = height * ratio
        return BoundingBox(x: x - dx, y: y - dy, width: width + 2 * dx, height: height + 2 * dy)
    }

    public func clipped(width w: Double, height h: Double) -> BoundingBox {
        let x1 = min(max(x, 0), w)
        let y1 = min(max(y, 0), h)
        let x2 = min(max(maxX, 0), w)
        let y2 = min(max(maxY, 0), h)
        return .fromCorners(x1: x1, y1: y1, x2: x2, y2: y2)
    }

    public func translated(dx: Double, dy: Double) -> BoundingBox {
        BoundingBox(x: x + dx, y: y + dy, width: width, height: height)
    }

    public func scaled(by sx: Double, _ sy: Double? = nil) -> BoundingBox {
        let sy = sy ?? sx
        return BoundingBox(x: x * sx, y: y * sy, width: width * sx, height: height * sy)
    }

    /// Integer bounds rounded outward — suitable for cropping.
    public var integerBounds: PixelRect {
        PixelRect(
            x1: Int(x.rounded(.down)), y1: Int(y.rounded(.down)),
            x2: Int(maxX.rounded(.up)), y2: Int(maxY.rounded(.up))
        )
    }
}

/// Region of interest in normalized frame coordinates (0...1) — independent of resolution.
public struct ROI: Equatable, Hashable, Sendable {
    public let name: String
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(name: String, x: Double, y: Double, width: Double, height: Double) throws {
        let eps = 1e-6
        guard !name.isEmpty else { throw ConfigError.invalid("ROI name must not be empty") }
        guard (0..<1).contains(x), (0..<1).contains(y) else {
            throw ConfigError.invalid("ROI '\(name)': x/y must be in [0, 1)")
        }
        guard width > 0, height > 0 else { throw ConfigError.invalid("ROI '\(name)': width/height must be > 0") }
        guard x + width <= 1 + eps, y + height <= 1 + eps else {
            throw ConfigError.invalid("ROI '\(name)' extends outside the frame")
        }
        self.name = name
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public func box(frameWidth: Int, frameHeight: Int) -> BoundingBox {
        BoundingBox(
            x: x * Double(frameWidth), y: y * Double(frameHeight),
            width: width * Double(frameWidth), height: height * Double(frameHeight)
        )
    }
}

extension ROI: Codable {
    private enum CodingKeys: String, CodingKey, CaseIterable { case name, x, y, width, height }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(in: decoder, known: CodingKeys.allCases.map(\.rawValue), section: "rois[]")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            name: c.decode(String.self, forKey: .name),
            x: c.decode(Double.self, forKey: .x),
            y: c.decode(Double.self, forKey: .y),
            width: c.decode(Double.self, forKey: .width),
            height: c.decode(Double.self, forKey: .height)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(x, forKey: .x)
        try c.encode(y, forKey: .y)
        try c.encode(width, forKey: .width)
        try c.encode(height, forKey: .height)
    }
}
