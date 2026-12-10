// The app's logo: four tally marks and a lime fifth across them. The icon
// (tools/make_icon.py) uses the same geometry, on a 100 unit box.

import SwiftUI

/// The logo on its dark tile, the same in both modes.
struct AppLogo: View {
    var size: CGFloat = 72
    @Environment(\.colors) private var c

    private static let tile = Color(hex: 0x0B0D04)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        Canvas { context, canvas in
            let u = canvas.width / 100
            func stroke(_ a: CGPoint, _ b: CGPoint, _ width: CGFloat, _ color: Color) {
                var path = Path()
                path.move(to: CGPoint(x: a.x * u, y: a.y * u))
                path.addLine(to: CGPoint(x: b.x * u, y: b.y * u))
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width * u, lineCap: .round))
            }
            for x in [27, 42.33, 57.67, 73] as [CGFloat] {
                stroke(CGPoint(x: x, y: 27), CGPoint(x: x, y: 73), 8.5, Color(hex: 0xF4F6EC))
            }
            let from = CGPoint(x: 16, y: 65), to = CGPoint(x: 84, y: 35)
            stroke(from, to, 15.5, Self.tile)
            stroke(from, to, 8.5, Color(hex: 0xC8FF2E))
        }
        .frame(width: size, height: size)
        .background(Self.tile)
        .clipShape(shape)
        // On the dark background the tile needs an edge.
        .overlay { if c.isDark { shape.strokeBorder(c.line, lineWidth: 1) } }
        .accessibilityElement()
        .accessibilityLabel("Rep Counter")
        .accessibilityAddTraits(.isImage)
    }
}
