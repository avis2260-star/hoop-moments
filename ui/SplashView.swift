#if canImport(SwiftUI) && os(iOS)
import SwiftUI
import UIKit

/// Opening animation, "the shot" (~2.5 s): a ball arcs into the hoop, drops through a swaying net, a
/// camera click (flash + viewfinder corners) catches the moment, then the name appears.
/// Tap to skip; with Reduce Motion a calm static logo is shown instead.
public struct SplashView: View {
    let onFinish: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    @State private var finished = false

    static let duration: TimeInterval = 2.6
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
            if reduceMotion { DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { finish() } }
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
        let p = Self.ease(Self.progress(t, from: 1.35, to: 1.85))
        let sub = Self.ease(Self.progress(t, from: 1.6, to: 2.1))
        return VStack(spacing: 8) {
            Spacer()
            Text("רגעים")
                .font(.system(size: 54, weight: .heavy, design: .rounded))
                .foregroundStyle(LinearGradient(colors: [Self.orange, .yellow], startPoint: .leading, endPoint: .trailing))
                .scaleEffect(0.8 + 0.2 * p)
                .opacity(p)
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
        min(max((t - a) / (b - a), 0), 1)
    }

    static func ease(_ x: Double) -> Double { 1 - pow(1 - x, 3) }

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

        func drawBall(at p: CGPoint, alpha: Double, spin: Double) {
            let rect = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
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

        let p = ball(at: t, start: start, control: control, rim: rim, drop: drop)
        let ballAlpha = fadeOut * (1 - progress(t, from: 1.2, to: 1.45))
        let through = t > 0.95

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
        if through { drawBall(at: p, alpha: ballAlpha, spin: spin) }   // ball behind the net once inside
        context.stroke(net, with: .color(.white.opacity(0.75 * fadeOut)), lineWidth: 1.2)
        // rim (front)
        context.stroke(Path(ellipseIn: CGRect(x: rim.x - rimW / 2, y: rim.y - rimW * 0.12, width: rimW, height: rimW * 0.24)),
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
