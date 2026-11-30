// The movement of one set: the height of the weight stack, or the angle,
// over the time of the set. Each rep is one wave: a sensor-colored line over
// a light fill, with the range and the time around it. It has no background:
// the caller puts it in a card.

import SwiftUI

struct TraceChart: View {
    let trace: SetTrace
    var height: CGFloat = 72
    /// Live, on the counter: the width is always this many seconds (the line
    /// grows from the left until it fills them, then scrolls), and the scale
    /// never shrinks below a few cm or degrees, so a still stack is a flat
    /// line instead of magnified noise.
    var liveSeconds: Double?
    /// Angle that counts a rep, as a dashed line. Ignored on height traces.
    var threshold: Double?
    @Environment(\.colors) private var c

    private var thresholdLine: Double? { trace.kind == .angle ? threshold : nil }

    private func format(_ v: Double) -> String {
        trace.kind == .height ? "\(formatNumber(v.rounded())) cm" : "\(Int(v.rounded()))°"
    }

    var body: some View {
        let minSpan = liveSeconds == nil ? 1.0 : (trace.kind == .height ? 10 : 20)
        let minValue = trace.values.min() ?? 0
        let maxValue = trace.values.max() ?? 1
        // The threshold is always inside the scale.
        let low = thresholdLine.map { min($0, minValue) } ?? minValue
        let high = thresholdLine.map { max($0, maxValue) } ?? maxValue
        let pad = max(0, minSpan - (high - low)) / 2
        let lo = trace.kind == .angle ? max(0, low - pad) : low - pad
        let hi = max(lo + minSpan, high + pad)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(trace.kind == .height ? "Recorrido" : "Ángulo")
                    .font(.text(13, .medium))
                    .foregroundStyle(c.ink2)
                Spacer(minLength: 8)
                Text(format(hi)).font(.text(12, .medium)).foregroundStyle(c.ink3)
            }
            .lineLimit(1)
            Canvas { ctx, size in draw(ctx, size, lo: lo, hi: hi) }
                .frame(height: height)
                .padding(.vertical, 4)
            HStack {
                if let liveSeconds {
                    Text("−\(Int(liveSeconds)) s")
                    Spacer()
                    Text(format(lo))
                    Spacer()
                    Text("ahora")
                } else {
                    Text("0 s")
                    Spacer()
                    Text(format(lo))
                    Spacer()
                    Text("\(Int(trace.seconds.rounded())) s")
                }
            }
            .font(.text(12, .medium))
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(c.ink3)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(trace.kind == .height ? "Recorrido" : "Ángulo") durante "
                + "\(Int(trace.seconds.rounded())) segundos, de \(format(lo)) a \(format(hi))."
                + (thresholdLine.map { " Umbral \(format($0))." } ?? ""))
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, lo: Double, hi: Double) {
        let inset: CGFloat = 2
        var rules = Path()
        rules.move(to: CGPoint(x: 0, y: inset))
        rules.addLine(to: CGPoint(x: size.width, y: inset))
        rules.move(to: CGPoint(x: 0, y: size.height - inset))
        rules.addLine(to: CGPoint(x: size.width, y: size.height - inset))
        ctx.stroke(rules, with: .color(c.line), lineWidth: 0.5)

        defer { drawThreshold(ctx, size, inset: inset, lo: lo, hi: hi) }
        let values = trace.values
        guard values.count > 1 else { return }
        let h = size.height - 2 * inset
        // At most about one point per pixel: a long set has thousands.
        let stride = max(1, values.count / max(1, Int(size.width)))
        // Live: a fixed time scale, so the line moves at a steady pace.
        let span = max(values.count - 1, Int((liveSeconds ?? 0) * Double(trace.sampleHz)))
        var path = Path()
        var endX: CGFloat = 0
        for i in Swift.stride(from: 0, to: values.count, by: stride) {
            let x = CGFloat(i) / CGFloat(span) * size.width
            let y = inset + CGFloat(1 - (values[i] - lo) / (hi - lo)) * h
            if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            endX = x
        }
        var area = path
        area.addLine(to: CGPoint(x: endX, y: size.height - inset))
        area.addLine(to: CGPoint(x: 0, y: size.height - inset))
        area.closeSubpath()
        ctx.fill(area, with: .color(c.lime.opacity(c.isDark ? 0.12 : 0.3)))
        ctx.stroke(path, with: .color(c.sensor),
                   style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        if liveSeconds != nil, let last = values.last {
            // Where the stack (or the limb) is right now.
            let x = CGFloat(values.count - 1) / CGFloat(span) * size.width
            let y = inset + CGFloat(1 - (last - lo) / (hi - lo)) * h
            let dot = Path(ellipseIn: CGRect(x: x - 4, y: y - 4, width: 8, height: 8))
            ctx.fill(dot, with: .color(c.dot))
            if let ring = c.dotRing { ctx.stroke(dot, with: .color(ring), lineWidth: 1.5) }
        }
    }

    private func drawThreshold(_ ctx: GraphicsContext, _ size: CGSize, inset: CGFloat, lo: Double, hi: Double) {
        guard let value = thresholdLine else { return }
        let y = inset + CGFloat(1 - (value - lo) / (hi - lo)) * (size.height - 2 * inset)
        var line = Path()
        line.move(to: CGPoint(x: 0, y: y))
        line.addLine(to: CGPoint(x: size.width, y: y))
        ctx.stroke(line, with: .color(c.ink2), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        // The label goes under the line when there is no room above it.
        let label = ctx.resolve(Text("Umbral \(format(value))").font(.text(12, .medium)).foregroundColor(c.ink2))
        ctx.draw(label, at: CGPoint(x: size.width, y: y < 18 ? y + 2 : y - 2),
                 anchor: y < 18 ? .topTrailing : .bottomTrailing)
    }
}
