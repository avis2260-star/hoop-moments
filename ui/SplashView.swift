#if canImport(SwiftUI) && os(iOS)
import AppState
import SwiftUI
import UIKit

/// Opening animation, "the shot" (~2.8 s): a ball arcs into the hoop with its shadow on the floor, swishes
/// through a swaying net (a light tap on the phone), a camera click catches the moment, the ball bounces
/// away on the floor, and the name springs in with a shine.
/// Tap to skip; with Reduce Motion a calm static logo is shown instead.
public struct SplashView: View {
    let onFinish: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    @State private var finished = false

    static let duration: TimeInterval = 2.8
    static let orange = Color(red: 0.96, green: 0.45, blue: 0.13)

    public init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
    }

    public var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.05, green: 0.07, blue: 0.13), .black], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            if reduceMotion {
                staticLogo
            } else {
                TimelineView(.animation) { timeline in
                    let t = timeline.date.timeIntervalSince(start)
                    ZStack {
                        Canvas { context, size in Self.draw(context: &context, size: size, t: t) }
                        title(t: t)
                    }
                    .onChange(of: t >= Self.duration) { done in if done { finish() } }
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { finish() }
        .onAppear {
            start = Date()
            if reduceMotion {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { finish() }
            } else {
                // feel the swish and the shutter
                let swish = UIImpactFeedbackGenerator(style: .soft), shutter = UIImpactFeedbackGenerator(style: .rigid)
                swish.prepare(); shutter.prepare()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.95) { if !finished { swish.impactOccurred(intensity: 0.7) } }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.22) { if !finished { shutter.impactOccurred(intensity: 0.5) } }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("רגעים")
        .accessibilityAddTraits(.isHeader)
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        onFinish()
    }

    // MARK: - Title

    private func title(t: TimeInterval) -> some View {
        let p = SplashMotion.spring(Self.progress(t, from: 1.3, to: 2.0))
        let fade = Self.ease(Self.progress(t, from: 1.3, to: 1.6))
        let sub = Self.ease(Self.progress(t, from: 1.65, to: 2.15))
        let shine = Self.progress(t, from: 1.85, to: 2.45)
        return VStack(spacing: 8) {
            Spacer()
            Text("רגעים")
                .font(.system(size: 54, weight: .heavy, design: .rounded))
                .foregroundStyle(LinearGradient(colors: [Self.orange, .yellow], startPoint: .leading, endPoint: .trailing))
                .overlay {
                    // a light sweeps across the name once
                    GeometryReader { g in
                        LinearGradient(colors: [.clear, .white.opacity(0.75), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: g.size.width * 0.35)
                            .offset(x: -g.size.width * 0.35 + g.size.width * 1.35 * shine)
                            .opacity(shine > 0 && shine < 1 ? 1 : 0)
                    }
                    .mask(Text("רגעים").font(.system(size: 54, weight: .heavy, design: .rounded)))
                }
                .scaleEffect(0.82 + 0.18 * p)
                .opacity(fade)
            Text("הרגעים הגדולים של המשחק, אוטומטית")
                .font(.headline)
                .foregroundStyle(.white.opacity(0.75))
                .opacity(sub)
                .offset(y: 8 * (1 - sub))
            Spacer().frame(height: 90)
        }
        .environment(\.layoutDirection, .rightToLeft)
    }

    private var staticLogo: some View {
        VStack(spacing: 14) {
            Image(systemName: "basketball.fill").font(.system(size: 72)).foregroundStyle(Self.orange)
            Text("רגעים").font(.system(size: 48, weight: .heavy, design: .rounded)).foregroundStyle(.white)
        }
    }

    // MARK: - Drawing

    static func progress(_ t: TimeInterval, from a: TimeInterval, to b: TimeInterval) -> Double {
        SplashMotion.progress(t, from: a, to: b)
    }

    static func ease(_ x: Double) -> Double { SplashMotion.ease(x) }

    /// Through the net (0.95…1.15 s), then falls to the floor and bounces away. Returns centre and squash.
    static func ballAfter(_ t: TimeInterval, rim: CGPoint, netBottom: CGFloat, floor: CGFloat, r: CGFloat) -> (CGPoint, CGFloat) {
        if t <= 1.15 {
            let d = CGFloat(progress(t, from: 0.95, to: 1.15))
            return (CGPoint(x: rim.x, y: rim.y + (netBottom - rim.y) * d * d), 1)
        }
        let fall = SplashMotion.Fall(height: Double(floor - r - netBottom))
        let dt = t - 1.15
        let (above, squash) = fall.state(at: dt)
        let roll = CGFloat(min(dt, fall.settleTime + 0.6)) * r * 2.2  // drifts away from the hoop
        return (CGPoint(x: rim.x + roll, y: floor - r - CGFloat(above)), CGFloat(squash))
    }

    /// Ball centre at time t: arc into the rim (0…0.95 s), then down through the net.
    static func ball(at t: TimeInterval, start s: CGPoint, control c: CGPoint, rim: CGPoint, drop: CGFloat) -> CGPoint {
        if t <= 0.95 {
            let u = CGFloat(ease(progress(t, from: 0, to: 0.95)) * 0.85 + progress(t, from: 0, to: 0.95) * 0.15)
            let x = (1 - u) * (1 - u) * s.x + 2 * (1 - u) * u * c.x + u * u * rim.x
            let y = (1 - u) * (1 - u) * s.y + 2 * (1 - u) * u * c.y + u * u * rim.y
            return CGPoint(x: x, y: y)
        }
        let d = CGFloat(progress(t, from: 0.95, to: 1.35))
        return CGPoint(x: rim.x, y: rim.y + drop * d * d)
    }

    static func draw(context: inout GraphicsContext, size: CGSize, t: TimeInterval) {
        let m = min(size.width, size.height)
        let r = m * 0.055                                   // ball radius
        let rim = CGPoint(x: size.width * 0.68, y: size.height * 0.36)
        let rimW = r * 2.9
        let start = CGPoint(x: size.width * 0.12, y: size.height * 0.78)
        let control = CGPoint(x: size.width * 0.38, y: size.height * 0.02)
        let drop = r * 5.5
        let fadeOut = 1 - progress(t, from: 2.25, to: duration)

        // court glow
        let glow = Path(ellipseIn: CGRect(x: size.width * 0.1, y: size.height * 0.82, width: size.width * 0.8, height: m * 0.12))
        context.fill(glow, with: .color(orange.opacity(0.08 * fadeOut)))

        // backboard
        let board = CGRect(x: rim.x - rimW * 0.95, y: rim.y - rimW * 1.25, width: rimW * 1.9, height: rimW * 1.2)
        context.stroke(Path(roundedRect: board, cornerRadius: 4), with: .color(.white.opacity(0.55 * fadeOut)), lineWidth: 2)
        context.stroke(Path(CGRect(x: rim.x - rimW * 0.35, y: board.maxY - rimW * 0.55, width: rimW * 0.7, height: rimW * 0.45)),
                       with: .color(.white.opacity(0.35 * fadeOut)), lineWidth: 1.5)

        // net: sways after the ball goes through
        let sway = t > 0.95 ? sin((t - 0.95) * 18) * exp(-(t - 0.95) * 3.2) : 0
        let stretch = 1 + 0.35 * CGFloat(max(0, sway))
        let netH = rimW * 0.95 * stretch
        var net = Path()
        let strands = 6
        for i in 0...strands {
            let f = CGFloat(i) / CGFloat(strands)
            let top = CGPoint(x: rim.x - rimW / 2 + rimW * f, y: rim.y)
            let bottom = CGPoint(x: rim.x - rimW * 0.3 + rimW * 0.6 * f + CGFloat(sway) * r * 0.3, y: rim.y + netH)
            net.move(to: top)
            net.addLine(to: bottom)
        }
        for k in 1...3 {
            let f = CGFloat(k) / 4
            let w = rimW * (1 - 0.4 * f)
            net.move(to: CGPoint(x: rim.x - w / 2 + CGFloat(sway) * r * 0.3 * f, y: rim.y + netH * f))
            net.addLine(to: CGPoint(x: rim.x + w / 2 + CGFloat(sway) * r * 0.3 * f, y: rim.y + netH * f))
        }

        let floorY = size.height * 0.86
        let netBottom = rim.y + rimW * 0.95

        func drawBall(at p: CGPoint, alpha: Double, spin: Double, squash: CGFloat = 1) {
            // squashed on the floor: wider and lower, bottom stays on the floor
            let w = r * (2 - squash), h = r * squash
            let rect = CGRect(x: p.x - w, y: p.y + r - 2 * h, width: 2 * w, height: 2 * h)
            context.fill(Path(ellipseIn: rect), with: .radialGradient(
                Gradient(colors: [Color(red: 1, green: 0.62, blue: 0.3).opacity(alpha), orange.opacity(alpha),
                                  Color(red: 0.62, green: 0.25, blue: 0.06).opacity(alpha)]),
                center: CGPoint(x: p.x - r * 0.35, y: p.y - r * 0.35), startRadius: 0, endRadius: r * 1.4))
            var seams = Path()
            seams.addEllipse(in: rect)
            seams.move(to: CGPoint(x: p.x - r, y: p.y)); seams.addLine(to: CGPoint(x: p.x + r, y: p.y))
            seams.move(to: CGPoint(x: p.x, y: p.y - r)); seams.addLine(to: CGPoint(x: p.x, y: p.y + r))
            seams.addArc(center: CGPoint(x: p.x - r * 1.25, y: p.y), radius: r * 0.95, startAngle: .degrees(-50), endAngle: .degrees(50), clockwise: false)
            seams.move(to: CGPoint(x: p.x + r * 1.25 + r * 0.95 * cos(.pi - 50 * .pi / 180), y: p.y - r * 0.95 * sin(50 * .pi / 180)))
            seams.addArc(center: CGPoint(x: p.x + r * 1.25, y: p.y), radius: r * 0.95, startAngle: .degrees(230), endAngle: .degrees(130), clockwise: true)
            var c = context
            c.translateBy(x: p.x, y: p.y)
            c.rotate(by: .radians(spin))
            c.translateBy(x: -p.x, y: -p.y)
            c.clip(to: Path(ellipseIn: rect))
            c.stroke(seams, with: .color(.black.opacity(0.55 * alpha)), lineWidth: max(1, r * 0.07))
        }

        let through = t > 0.95
        var p = ball(at: t, start: start, control: control, rim: rim, drop: drop)
        var squash: CGFloat = 1
        if through { (p, squash) = ballAfter(t, rim: rim, netBottom: netBottom, floor: floorY, r: r) }
        let ballAlpha = fadeOut

        // soft shadow on the floor: darker and tighter as the ball comes down
        let height = max(0, floorY - (p.y + r))
        let closeness = Double(max(0, 1 - height / (size.height * 0.7)))
        let sw = r * (1.0 + 0.8 * CGFloat(1 - closeness))
        context.fill(Path(ellipseIn: CGRect(x: p.x - sw, y: floorY - r * 0.18, width: 2 * sw, height: r * 0.36)),
                     with: .color(.black.opacity((0.15 + 0.4 * closeness) * fadeOut)))

        // light trail
        if t < 1.0 {
            for k in 1...5 {
                let tk = t - Double(k) * 0.035
                guard tk > 0 else { continue }
                let q = ball(at: tk, start: start, control: control, rim: rim, drop: drop)
                let rr = r * (1 - CGFloat(k) * 0.1)
                context.fill(Path(ellipseIn: CGRect(x: q.x - rr, y: q.y - rr, width: 2 * rr, height: 2 * rr)),
                             with: .color(orange.opacity(0.10 * Double(6 - k) / 5 * fadeOut)))
            }
        }
        let spin = t * 7
        if through { drawBall(at: p, alpha: ballAlpha, spin: spin, squash: squash) }   // behind the net once inside
        context.stroke(net, with: .color(.white.opacity(0.75 * fadeOut)), lineWidth: 1.2)
        // rim (front)
        let shake = t > 0.95 ? CGFloat(sin((t - 0.95) * 40) * exp(-(t - 0.95) * 9)) * r * 0.12 : 0
        context.stroke(Path(ellipseIn: CGRect(x: rim.x - rimW / 2, y: rim.y - rimW * 0.12 + shake, width: rimW, height: rimW * 0.24)),
                       with: .color(orange.opacity(fadeOut)), lineWidth: 3.5)
        if !through { drawBall(at: p, alpha: ballAlpha, spin: spin) }

        // camera click: viewfinder corners snap around the hoop + a short flash
        let click = progress(t, from: 1.05, to: 1.35)
        if click > 0 {
            let s = 1.35 - 0.35 * ease(click)
            let box = CGRect(x: rim.x - rimW * 1.3 * s, y: rim.y - rimW * 1.45 * s, width: rimW * 2.6 * s, height: rimW * 2.9 * s)
            let len = rimW * 0.45
            var corners = Path()
            for (x, y, dx, dy) in [(box.minX, box.minY, 1.0, 1.0), (box.maxX, box.minY, -1.0, 1.0),
                                   (box.minX, box.maxY, 1.0, -1.0), (box.maxX, box.maxY, -1.0, -1.0)] {
                corners.move(to: CGPoint(x: x + len * dx, y: y))
                corners.addLine(to: CGPoint(x: x, y: y))
                corners.addLine(to: CGPoint(x: x, y: y + len * dy))
            }
            context.stroke(corners, with: .color(.white.opacity(ease(click) * fadeOut)),
                           style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
        let flash = max(0, 1 - abs(t - 1.22) / 0.12)
        if flash > 0 {
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white.opacity(0.55 * flash)))
        }
    }
}
#endif
