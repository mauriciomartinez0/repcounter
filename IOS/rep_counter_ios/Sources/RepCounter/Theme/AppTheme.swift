// Design tokens: two themes, neutral actions, lime only for the sensor and the
// data it measures. Every screen reads its colors from `AppColors` (environment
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
    let isDark: Bool

    /// Aliases of older names.
    var track: Color { fill }
    var mark: Color { sensor }
    var dot: Color { lime }

    /// Counter once the target is reached: lime in both themes, on purpose.
    var hitBg: Color { lime }
    var hitInk: Color { Color(hex: 0x0B0D04) }

    static let light = AppColors(
        bg: Color(hex: 0xF4F5EF),
        surface: Color(hex: 0xFFFFFF),
        elevated: Color(hex: 0xFFFFFF),
        fill: Color(hex: 0xE7E9DF),
        line: Color(hex: 0xDCDFD2),
        control: Color(hex: 0x7E836F),
        ink: Color(hex: 0x0B0D04),
        ink2: Color(hex: 0x484C3C),
        ink3: Color(hex: 0x5F6351),
        btnBg: Color(hex: 0x0B0D04),
        btnInk: Color(hex: 0xFFFFFF),
        segment: Color(hex: 0xFFFFFF),
        sensor: Color(hex: 0x3F6B00),
        sensorTint: Color(hex: 0xE4F2C2),
        lime: Color(hex: 0xC8FF2E),
        red: Color(hex: 0xB3261E),
        redTint: Color(hex: 0xFBE4E1),
        redInk: Color(hex: 0xFFFFFF),
        amber: Color(hex: 0x8A5200),
        amberTint: Color(hex: 0xFBECD0),
        scrim: Color(hex: 0x0B0D04, alpha: 0.4),
        dotRing: Color(hex: 0x0B0D04),
        isDark: false
    )

    static let dark = AppColors(
        bg: Color(hex: 0x060705),
        surface: Color(hex: 0x15170F),
        elevated: Color(hex: 0x1E2117),
        fill: Color(hex: 0x26291E),
        line: Color(hex: 0x2C3024),
        control: Color(hex: 0x767B68),
        ink: Color(hex: 0xF4F6EC),
        ink2: Color(hex: 0xB4B8A6),
        ink3: Color(hex: 0x969A87),
        btnBg: Color(hex: 0xF4F6EC),
        btnInk: Color(hex: 0x0B0D04),
        segment: Color(hex: 0x3A3E30),
        sensor: Color(hex: 0xC8FF2E),
        sensorTint: Color(hex: 0x26310C),
        lime: Color(hex: 0xC8FF2E),
        red: Color(hex: 0xFF7A70),
        redTint: Color(hex: 0x37150F),
        redInk: Color(hex: 0x0B0D04),
        amber: Color(hex: 0xFFB547),
        amberTint: Color(hex: 0x33240A),
        scrim: Color(hex: 0x000000, alpha: 0.6),
        dotRing: nil,
        isDark: true
    )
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
