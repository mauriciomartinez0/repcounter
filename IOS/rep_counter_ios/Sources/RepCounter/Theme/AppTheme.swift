// Design tokens. Neutral actions; lime only for the sensor and the data it
// measures, except in the Lima theme. The palettes are in AppThemes.swift. Every screen reads its colors from `AppColors` (environment
// `\.colors`) so the dark-mode switch in Ajustes changes the whole app at once.

import CoreText
import SwiftUI

/// Side margin used by every screen.
let kGutter: CGFloat = 20
let kRadius: CGFloat = 16
let kFieldRadius: CGFloat = 12
/// Bottom scroll margin of the root tabs, so content clears the floating bar.
let kTabBarInset: CGFloat = 104

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

/// How a theme draws cards and lists.
enum ContainerStyle { case filled, outlined, plain }

struct AppColors: Equatable {
    let bg: Color
    let surface: Color
    /// Sheets and alerts.
    let elevated: Color
    let fill: Color
    let line: Color
    let control: Color
    let ink: Color
    let ink2: Color
    let ink3: Color
    let btnBg: Color
    let btnInk: Color
    /// The chosen part of a segmented control.
    let segment: Color
    /// Lines and text of measured data. Never a generic action.
    let sensor: Color
    let sensorTint: Color
    /// Fill only; in the light theme it needs a dark border or ink on top.
    let lime: Color
    let red: Color
    let redTint: Color
    /// Text on a solid red button.
    let redInk: Color
    let amber: Color
    let amberTint: Color
    let scrim: Color
    /// Nil when the sensor dot has no ring (dark theme).
    let dotRing: Color?
    /// A card inside a sheet, and the buttons inside that card.
    let sheetCard: Color
    let sheetButton: Color
    /// Border of a sheet and, in Contorno, of every container.
    let outline: Color?
    /// What is chosen: chips, switches, checkboxes.
    let select: Color
    let selectInk: Color
    let container: ContainerStyle
    /// The chosen tab and segment use `select` too.
    let tintsSelection: Bool
    let isDark: Bool

    /// Round buttons and pills straight on the background.
    var raised: Color { container == .filled ? surface : fill }
    var segmentInk: Color { tintsSelection ? selectInk : ink }
    /// Lime on white needs an edge to be seen.
    var selectEdge: Color? { tintsSelection && !isDark ? selectInk : nil }

    /// Aliases of older names.
    var track: Color { fill }
    var mark: Color { sensor }
    var dot: Color { lime }

    /// Counter once the target is reached: lime in every theme, on purpose.
    var hitBg: Color { lime }
    var hitInk: Color { Color(hex: 0x0B0D04) }

    static let light = AppTheme.negro.colors(dark: false)
}

private struct AppColorsKey: EnvironmentKey {
    static let defaultValue = AppColors.light
}

extension EnvironmentValues {
    var colors: AppColors {
        get { self[AppColorsKey.self] }
        set { self[AppColorsKey.self] = newValue }
    }
}

// MARK: - Type

enum TextWeight {
    case regular, medium, semibold, bold

    var fontWeight: Font.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        }
    }
}

extension Font {
    /// The system face (SF), fixed size.
    static func text(_ size: CGFloat, _ weight: TextWeight = .regular) -> Font {
        .system(size: size, weight: weight.fontWeight)
    }

    /// Barlow Condensed Medium with tabular figures, so digits do not jump
    /// while counting. Only for numbers of 32 or more.
    static func number(_ size: CGFloat) -> Font {
        .custom("BarlowCondensed-Medium", fixedSize: size).monospacedDigit()
    }
}

/// Registers the bundled fonts once at launch. They ship as a SwiftPM
/// resource, so Info.plist's UIAppFonts cannot point at them.
enum FontRegistry {
    static func registerAll() {
        let root = Bundle.module.bundleURL
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
            return
        }
        for case let url as URL in files where url.pathExtension.lowercased() == "ttf" {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}
