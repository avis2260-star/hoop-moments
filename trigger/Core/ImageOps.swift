import Foundation

/// Small, dependency-free image kernels (replaces the OpenCV calls of the Python reference).
/// On device these run on 320x180 motion frames and ROI crops only, so plain Swift is enough;
/// they could be swapped for vImage (Accelerate) later without changing the public API.
enum ImageOps {
    /// Source index ranges for an area resize along one axis.
    static func areaRanges(source s: Int, destination d: Int) -> [(Int, Int)] {
        (0..<d).map { i in
            let a = min(i * s / d, s - 1)
            let b = min(max((i + 1) * s / d, a + 1), s)
            return (a, b)
        }
    }

    static func resizeArea(
        _ src: [UInt8], width sw: Int, height sh: Int, channels c: Int, toWidth dw: Int, toHeight dh: Int
    ) -> [UInt8] {
        let xr = areaRanges(source: sw, destination: dw)
        let yr = areaRanges(source: sh, destination: dh)
        var dst = [UInt8](repeating: 0, count: dw * dh * c)
        src.withUnsafeBufferPointer { s in
            dst.withUnsafeMutableBufferPointer { d in
                for y in 0..<dh {
                    let (y0, y1) = yr[y]
                    for x in 0..<dw {
                        let (x0, x1) = xr[x]
                        let count = (y1 - y0) * (x1 - x0)
                        for ch in 0..<c {
                            var sum = 0
                            for yy in y0..<y1 {
                                var idx = (yy * sw + x0) * c + ch
                                for _ in x0..<x1 {
                                    sum += Int(s[idx])
                                    idx += c
                                }
                            }
                            d[(y * dw + x) * c + ch] = UInt8((sum + count / 2) / count)
                        }
                    }
                }
            }
        }
        return dst
    }

    /// Grey conversion fused with the area downscale: one read of every source pixel.
    static func lumaResizeArea(_ frame: ImageFrame, toWidth dw: Int, toHeight dh: Int) -> [UInt8] {
        let sw = frame.width
        let bpp = frame.format.bytesPerPixel
        let xr = areaRanges(source: sw, destination: dw)
        let yr = areaRanges(source: frame.height, destination: dh)
        var dst = [UInt8](repeating: 0, count: dw * dh)
        frame.pixels.withUnsafeBufferPointer { s in
            dst.withUnsafeMutableBufferPointer { d in
                for y in 0..<dh {
                    let (y0, y1) = yr[y]
                    for x in 0..<dw {
                        let (x0, x1) = xr[x]
                        var sum = 0
                        for yy in y0..<y1 {
                            var idx = (yy * sw + x0) * bpp
                            for _ in x0..<x1 {
                                if bpp == 1 {
                                    sum += Int(s[idx]) << 14
                                } else {
                                    sum += Int(s[idx + 2]) * 4899 + Int(s[idx + 1]) * 9617 + Int(s[idx]) * 1868
                                }
                                idx += bpp
                            }
                        }
                        let count = (y1 - y0) * (x1 - x0)
                        d[y * dw + x] = UInt8(min(255, (sum / count + 8192) >> 14))
                    }
                }
            }
        }
        return dst
    }

    static func gaussianKernel(size k: Int) -> [Float] {
        let sigma = 0.3 * ((Double(k) - 1) * 0.5 - 1) + 0.8  // OpenCV's default sigma for size k
        let half = k / 2
        let raw = (0..<k).map { i -> Double in
            let d = Double(i - half)
            return exp(-(d * d) / (2 * sigma * sigma))
        }
        let total = raw.reduce(0, +)
        return raw.map { Float($0 / total) }
    }

    @inline(__always)
    static func reflect101(_ i: Int, _ n: Int) -> Int {
        if n == 1 { return 0 }
        var i = i
        while i < 0 || i >= n {
            i = i < 0 ? -i : 2 * n - 2 - i
        }
        return i
    }

    /// Separable Gaussian blur on a single-channel image (border: reflect-101, like OpenCV).
    static func gaussianBlur(_ src: [UInt8], width w: Int, height h: Int, kernelSize k: Int) -> [UInt8] {
        guard k > 1 else { return src }
        let kernel = gaussianKernel(size: k)
        let half = k / 2
        var tmp = [Float](repeating: 0, count: w * h)
        var dst = [UInt8](repeating: 0, count: w * h)
        src.withUnsafeBufferPointer { s in
            tmp.withUnsafeMutableBufferPointer { t in
                for y in 0..<h {
                    let row = y * w
                    for x in 0..<w {
                        var acc: Float = 0
                        for j in 0..<k {
                            acc += kernel[j] * Float(s[row + reflect101(x + j - half, w)])
                        }
                        t[row + x] = acc
                    }
                }
            }
        }
        tmp.withUnsafeBufferPointer { t in
            dst.withUnsafeMutableBufferPointer { d in
                for y in 0..<h {
                    for x in 0..<w {
                        var acc: Float = 0
                        for j in 0..<k {
                            acc += kernel[j] * t[reflect101(y + j - half, h) * w + x]
                        }
                        d[y * w + x] = UInt8(min(255, max(0, acc.rounded())))
                    }
                }
            }
        }
        return dst
    }

    /// 1 where |a - b| > threshold, else 0.
    static func diffMask(_ a: [UInt8], _ b: [UInt8], threshold: Int) -> [UInt8] {
        var mask = [UInt8](repeating: 0, count: a.count)
        a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in
                mask.withUnsafeMutableBufferPointer { m in
                    for i in 0..<pa.count where abs(Int(pa[i]) - Int(pb[i])) > threshold {
                        m[i] = 1
                    }
                }
            }
        }
        return mask
    }

    /// OpenCV-style 8-bit HSV: H in 0...180, S and V in 0...255.
    @inline(__always)
    static func hsv(b: UInt8, g: UInt8, r: UInt8) -> (h: Int, s: Int, v: Int) {
        let ri = Int(r), gi = Int(g), bi = Int(b)
        let v = max(ri, gi, bi)
        let mn = min(ri, gi, bi)
        let diff = v - mn
        let s = v == 0 ? 0 : (255 * diff + v / 2) / v
        guard diff > 0 else { return (0, s, v) }
        var h: Double
        if v == ri {
            h = 60 * Double(gi - bi) / Double(diff)
        } else if v == gi {
            h = 120 + 60 * Double(bi - ri) / Double(diff)
        } else {
            h = 240 + 60 * Double(ri - gi) / Double(diff)
        }
        if h < 0 { h += 360 }
        return (Int((h / 2).rounded()), s, v)
    }

    /// Binary 3x3 cross erosion / dilation (OpenCV's 3x3 ellipse kernel is a cross).
    static func morph(_ src: [UInt8], width w: Int, height h: Int, erode: Bool) -> [UInt8] {
        var dst = [UInt8](repeating: 0, count: w * h)
        src.withUnsafeBufferPointer { s in
            dst.withUnsafeMutableBufferPointer { d in
                for y in 0..<h {
                    for x in 0..<w {
                        let c = s[y * w + x]
                        let l = x > 0 ? s[y * w + x - 1] : c
                        let r = x < w - 1 ? s[y * w + x + 1] : c
                        let u = y > 0 ? s[(y - 1) * w + x] : c
                        let dn = y < h - 1 ? s[(y + 1) * w + x] : c
                        d[y * w + x] = erode ? (c & l & r & u & dn) : (c | l | r | u | dn)
                    }
                }
            }
        }
        return dst
    }

    struct Component {
        var area = 0
        var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
    }

    /// 8-connected components of a 0/1 mask.
    static func connectedComponents(_ mask: [UInt8], width w: Int, height h: Int) -> [Component] {
        var labels = [Int32](repeating: 0, count: w * h)
        var components: [Component] = []
        var stack: [Int] = []
        for start in 0..<(w * h) where mask[start] != 0 && labels[start] == 0 {
            var comp = Component()
            let label = Int32(components.count + 1)
            labels[start] = label
            stack.append(start)
            while let p = stack.popLast() {
                let px = p % w, py = p / w
                comp.area += 1
                comp.minX = min(comp.minX, px); comp.maxX = max(comp.maxX, px)
                comp.minY = min(comp.minY, py); comp.maxY = max(comp.maxY, py)
                for dy in -1...1 {
                    let ny = py + dy
                    guard ny >= 0, ny < h else { continue }
                    for dx in -1...1 {
                        let nx = px + dx
                        guard nx >= 0, nx < w else { continue }
                        let q = ny * w + nx
                        if mask[q] != 0 && labels[q] == 0 {
                            labels[q] = label
                            stack.append(q)
                        }
                    }
                }
            }
            components.append(comp)
        }
        return components
    }
}
