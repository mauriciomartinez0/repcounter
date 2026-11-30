// "Dónde va el sensor" drawing: the weight stack and the barbell have their
// own illustration; the other placements reuse their icon at a large size.
// The shapes scale with the card, the labels keep their size to stay legible.

import SwiftUI

struct SensorDiagram: View {
    let exercise: Exercise
    @Environment(\.colors) private var c

    var body: some View {
        drawing
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(c.surface, in: RoundedRectangle(cornerRadius: kRadius))
    }

    @ViewBuilder private var drawing: some View {
        if exercise.onWeightStack {
            Canvas { ctx, size in drawStack(ctx, size) }
                .accessibilityElement()
                .accessibilityLabel("Pila de pesas con el pasador. El sensor va encima, pegado a la placa "
                    + "superior. Si no se puede, también sirve en el costado de la placa.")
        } else if exercise.placement == .equipment && exercise.equipment == .barbell {
            Canvas { ctx, size in drawBarbell(ctx, size) }
                .accessibilityElement()
                .accessibilityLabel("Barra con discos. El sensor va sobre la barra, en el centro.")
        } else {
            ViewThatFits(in: .vertical) {
                placement(iconSize: 60)
                placement(iconSize: 36)
            }
            .accessibilityElement()
            .accessibilityLabel(exercise.placementNote)
        }
    }

    private func placement(iconSize: CGFloat) -> some View {
        VStack(spacing: 4) {
            Text("Sensor").font(.text(13, .semibold)).foregroundStyle(c.sensor)
            AppIcon(exercise.placement.icon, size: iconSize, strokeWidth: 1.4)
        }
        .padding(.vertical, 6)
    }

    /// Maps the 350 × 150 drawing space onto the card, centered.
    private struct Space {
        let scale: CGFloat
        let origin: CGPoint

        init(_ size: CGSize) {
            scale = min(size.width / 350, size.height / 150)
            origin = CGPoint(x: (size.width - 350 * scale) / 2, y: (size.height - 150 * scale) / 2)
        }

        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + x * scale, y: origin.y + y * scale)
        }
    }

    private func drawSensor(_ ctx: GraphicsContext, _ rect: CGRect) {
        let sensor = Path(roundedRect: rect, cornerRadius: 4)
        ctx.fill(sensor, with: .color(c.lime))
        ctx.stroke(sensor, with: .color(Color(hex: 0x0B0D04)), lineWidth: 1.5)
    }

    private func label(_ text: String, weight: TextWeight = .semibold, color: Color) -> Text {
        Text(text).font(.text(13, weight)).foregroundColor(color)
    }

    /// Guide rods, the plates with the selector pin, the cable, the sensor on
    /// the top plate and, dashed, the side of that plate as the alternative.
    private func drawStack(_ context: GraphicsContext, _ size: CGSize) {
        let space = Space(size)
        var ctx = context
        ctx.translateBy(x: space.origin.x, y: space.origin.y)
        ctx.scaleBy(x: space.scale, y: space.scale)
        let outline = StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)

        var rods = Path()
        for x in [160.0, 230.0] {
            rods.move(to: CGPoint(x: x, y: 12))
            rods.addLine(to: CGPoint(x: x, y: 142))
        }
        ctx.stroke(rods, with: .color(c.ink3), lineWidth: 1.5)

        var cable = Path()
        cable.move(to: CGPoint(x: 195, y: 12))
        cable.addLine(to: CGPoint(x: 195, y: 58))
        ctx.stroke(cable, with: .color(c.ink), lineWidth: 1.5)

        for i in 0..<5 {
            let plate = Path(roundedRect: CGRect(x: 150, y: 58 + CGFloat(i) * 16, width: 90, height: 12),
                             cornerRadius: 3)
            ctx.fill(plate, with: .color(c.surface))
            ctx.stroke(plate, with: .color(c.ink2), style: outline)
        }

        // Selector pin, in the third plate.
        var pin = Path()
        pin.move(to: CGPoint(x: 132, y: 96))
        pin.addLine(to: CGPoint(x: 150, y: 96))
        ctx.stroke(pin, with: .color(c.ink), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        ctx.fill(Path(ellipseIn: CGRect(x: 125, y: 92, width: 8, height: 8)), with: .color(c.ink))

        drawSensor(ctx, CGRect(x: 201, y: 42, width: 24, height: 16))
        // Dashed so it reads as "or here", not as a second sensor.
        ctx.stroke(Path(roundedRect: CGRect(x: 242, y: 56, width: 14, height: 16), cornerRadius: 3),
                   with: .color(c.sensor), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2.5]))

        // Unscaled labels, kept a line apart when the drawing is small.
        let labelX = space.point(284, 0).x
        let mainY = space.point(0, 50).y
        let sideY = max(space.point(0, 70).y, mainY + 18)
        var pointers = Path()
        pointers.move(to: space.point(227, 50))
        pointers.addLine(to: CGPoint(x: labelX - 4, y: mainY))
        context.stroke(pointers, with: .color(c.sensor), lineWidth: 1.25)
        var sidePointer = Path()
        sidePointer.move(to: space.point(259, 66))
        sidePointer.addLine(to: CGPoint(x: labelX - 4, y: sideY))
        context.stroke(sidePointer, with: .color(c.sensor), lineWidth: 1.25)
        context.draw(label("Sensor", color: c.sensor), at: CGPoint(x: labelX, y: mainY), anchor: .leading)
        context.draw(label("o aquí", weight: .regular, color: c.ink2), at: CGPoint(x: labelX, y: sideY),
                     anchor: .leading)
    }

    private func drawBarbell(_ context: GraphicsContext, _ size: CGSize) {
        let space = Space(size)
        var ctx = context
        ctx.translateBy(x: space.origin.x, y: space.origin.y)
        ctx.scaleBy(x: space.scale, y: space.scale)

        var bar = Path()
        bar.move(to: CGPoint(x: 18, y: 86))
        bar.addLine(to: CGPoint(x: 332, y: 86))
        ctx.stroke(bar, with: .color(c.ink2), style: StrokeStyle(lineWidth: 4, lineCap: .round))

        for (x, y, w, h) in [(48.0, 34.0, 13.0, 104.0), (65.0, 48.0, 10.0, 76.0), (79.0, 77.0, 8.0, 18.0),
                             (289.0, 34.0, 13.0, 104.0), (275.0, 48.0, 10.0, 76.0), (263.0, 77.0, 8.0, 18.0)] {
            let plate = Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: 3)
            ctx.fill(plate, with: .color(c.surface))
            ctx.stroke(plate, with: .color(c.ink2), lineWidth: 1.5)
        }

        drawSensor(ctx, CGRect(x: 160, y: 74, width: 30, height: 24))

        let top = space.point(175, 72)
        let pointerEnd = CGPoint(x: top.x, y: top.y - max(6, 16 * space.scale))
        var pointer = Path()
        pointer.move(to: top)
        pointer.addLine(to: pointerEnd)
        context.stroke(pointer, with: .color(c.sensor), lineWidth: 1.25)
        context.draw(label("Sensor", color: c.sensor), at: CGPoint(x: pointerEnd.x, y: pointerEnd.y - 2),
                     anchor: .bottom)
    }
}
