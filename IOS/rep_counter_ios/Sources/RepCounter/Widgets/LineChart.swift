// Line chart of one series over time: three hairline guides with their values
// on the right, the dates below, one sensor-colored line and a dot on the
// latest point. It has no background: the caller puts it in a card.

import SwiftUI

struct ChartPoint {
    let date: Date
    let value: Double
}

struct LineChart: View {
    let points: [ChartPoint]
    let format: (Double) -> String
    /// Draw as steps (weights move in jumps, not slopes).
    var step = false
    var height: CGFloat = 140
    @Environment(\.colors) private var c

    /// Half the line height of an axis label, so labels and guides line up.
    private static let inset: CGFloat = 8

    var body: some View {
        if let first = points.first, let last = points.last {
            let ticks = axis
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 8) {
                    Canvas { ctx, size in
                        draw(ctx, size, lo: ticks[0], hi: ticks[2])
                    }
                    .frame(height: height)
                    dates(first.date, last.date)
                }
                VStack(alignment: .trailing, spacing: 0) {
                    axisLabel(ticks[2])
                    Spacer(minLength: 0)
                    axisLabel(ticks[1])
                    Spacer(minLength: 0)
                    axisLabel(ticks[0])
                }
                .frame(height: height)
            }
            .font(.text(12, .medium))
            .foregroundStyle(c.ink3)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(summary(first, last))
        } else {
            Text("Todavía no hay datos.")
                .font(.text(15))
                .foregroundStyle(c.ink2)
                .frame(maxWidth: .infinity)
                .frame(height: height)
        }
    }

    private func axisLabel(_ value: Double) -> some View {
        Text(format(value))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .frame(height: Self.inset * 2)
    }

    /// First, middle and last date. A single day gets one label, under its dot.
    private func dates(_ first: Date, _ last: Date) -> some View {
        let from = formatShortDate(first)
        let to = formatShortDate(last)
        let half = formatShortDate(first.addingTimeInterval(last.timeIntervalSince(first) / 2))
        return HStack(spacing: 4) {
            if from != to { Text(from) }
            Spacer(minLength: 0)
            if half != from && half != to {
                Text(half)
                Spacer(minLength: 0)
            }
            Text(to)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private func summary(_ first: ChartPoint, _ last: ChartPoint) -> String {
        let values = points.map(\.value)
        let low = format(values.min() ?? first.value)
        let high = format(values.max() ?? first.value)
        return "Gráfica de \(points.count) \(plural(points.count, "punto", "puntos")), de \(low) a \(high). "
            + "Último valor \(format(last.value)), \(formatShortDate(last.date))."
    }

    /// Bottom, middle and top of the scale: round values that hold every
    /// point, and whose labels stay distinct once formatted.
    private var axis: [Double] {
        let values = points.map(\.value)
        let low = values.min() ?? 0
        let high = values.max() ?? 0
        let flat = high == low
        let wholeOnly = values.allSatisfy { $0 == $0.rounded() }
        let target = flat ? max(abs(low) * 0.1, wholeOnly ? 1 : 0.01) : (high - low) / 2
        var power = floor(log10(target))
        var ticks = [low, low + target, low + 2 * target]
        for _ in 0..<4 {
            for base in [1, 2, 2.5, 4, 5] {
                let size = base * pow(10, power)
                // Tolerance: 0,1 + 0,2 is not exactly 0,3.
                if size < target * 0.999999 || (wholeOnly && size < 1) { continue }
                if base == 2.5 && power < 1 { continue }
                var from = floor(low / size + 1e-6) * size
                if flat {
                    from -= size
                    if low >= 0 { from = max(0, from) }
                }
                ticks = [from, from + size, from + 2 * size]
                if ticks[2] >= high - size * 1e-6, Set(ticks.map(format)).count == 3 { return ticks }
            }
            power += 1
        }
        return [min(low, ticks[0]), ticks[1], max(high, ticks[2])]
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, lo: Double, hi: Double) {
        let inset = Self.inset
        var rules = Path()
        for y in [inset, size.height / 2, size.height - inset] {
            rules.move(to: CGPoint(x: 0, y: y))
            rules.addLine(to: CGPoint(x: size.width, y: y))
        }
        ctx.stroke(rules, with: .color(c.line), lineWidth: 0.5)

        guard let firstPoint = points.first, let lastPoint = points.last else { return }
        let first = firstPoint.date.timeIntervalSince1970
        let span = max(0.001, lastPoint.date.timeIntervalSince1970 - first)
        let h = size.height - 2 * inset
        let w = size.width - 2 * inset

        func at(_ p: ChartPoint) -> CGPoint {
            let x = points.count == 1
                ? size.width - inset
                : inset + CGFloat((p.date.timeIntervalSince1970 - first) / span) * w
            let y = inset + CGFloat(1 - (p.value - lo) / max(0.000001, hi - lo)) * h
            return CGPoint(x: x, y: y)
        }

        var path = Path()
        for (i, p) in points.enumerated() {
            let o = at(p)
            if i == 0 {
                path.move(to: o)
            } else if step {
                let prev = at(points[i - 1])
                // Hold the previous value, then rise over a short ramp, as drawn.
                let ramp = min(18, (o.x - prev.x) / 2)
                path.addLine(to: CGPoint(x: o.x - ramp, y: prev.y))
                path.addLine(to: o)
            } else {
                path.addLine(to: o)
            }
        }
        ctx.stroke(path, with: .color(c.sensor),
                   style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))

        let end = at(lastPoint)
        let dot = Path(ellipseIn: CGRect(x: end.x - 5, y: end.y - 5, width: 10, height: 10))
        ctx.fill(dot, with: .color(c.dot))
        ctx.stroke(dot, with: .color(c.dotRing ?? c.dot), lineWidth: 1.5)
    }
}

/// Tiny chart for a list row: the line alone, evenly spaced.
struct Sparkline: View {
    let values: [Double]
    @Environment(\.colors) private var c

    var body: some View {
        Canvas { ctx, size in
            guard let lo = values.min(), let hi = values.max() else { return }
            let inset: CGFloat = 3
            let w = size.width - 2 * inset
            let h = size.height - 2 * inset
            func at(_ i: Int, _ v: Double) -> CGPoint {
                let x = values.count == 1 ? size.width - inset : inset + w * CGFloat(i) / CGFloat(values.count - 1)
                let y = hi == lo ? size.height / 2 : inset + CGFloat(1 - (v - lo) / (hi - lo)) * h
                return CGPoint(x: x, y: y)
            }
            if values.count == 1 {
                let p = at(0, lo)
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(c.sensor))
                return
            }
            var path = Path()
            for (i, v) in values.enumerated() {
                if i == 0 { path.move(to: at(i, v)) } else { path.addLine(to: at(i, v)) }
            }
            ctx.stroke(path, with: .color(c.sensor),
                       style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}
