import SwiftUI
import AppKit
import Foundation

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let red, green, blue, alpha: UInt64
        switch cleaned.count {
        case 8:
            red = (value >> 24) & 0xFF
            green = (value >> 16) & 0xFF
            blue = (value >> 8) & 0xFF
            alpha = value & 0xFF
        default:
            red = (value >> 16) & 0xFF
            green = (value >> 8) & 0xFF
            blue = value & 0xFF
            alpha = 255
        }
        self.init(
            .sRGB,
            red: Double(red) / 255.0,
            green: Double(green) / 255.0,
            blue: Double(blue) / 255.0,
            opacity: Double(alpha) / 255.0
        )
    }
}

struct ThemePalette {
    let windowBackground: Color
    let card: Color
    let border: Color
    let mutedFill: Color
    let subtleFill: Color
    let text: Color
    let textSecondary: Color
    let textTertiary: Color
    let accent: Color
    let accentFill: Color
    let onAccent: Color
    let gcp: Color
    let aws: Color
    let alert: Color
}

enum AppTheme: String, CaseIterable, Identifiable {
    case mocha
    case neutral

    static let storageKey = "cloudlab.theme"
    static let legacyMochaMutedRawValue = "mochaMuted"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mocha: return "Catppuccin Mocha"
        case .neutral: return "Neutral · Black & White"
        }
    }

    var shortTitle: String {
        switch self {
        case .mocha: return "Mocha"
        case .neutral: return "Neutral"
        }
    }

    var symbol: String {
        switch self {
        case .mocha: return "moon.stars.fill"
        case .neutral: return "circle.lefthalf.filled"
        }
    }

    var palette: ThemePalette {
        switch self {
        case .mocha:
            return ThemePalette(
                windowBackground: Color(hex: "#11111b"),
                card: Color(hex: "#1e1e2e"),
                border: Color(hex: "#313244"),
                mutedFill: Color(hex: "#313244"),
                subtleFill: Color(hex: "#181825"),
                text: Color(hex: "#cdd6f4"),
                textSecondary: Color(hex: "#a6adc8"),
                textTertiary: Color(hex: "#7f849c"),
                accent: Color(hex: "#b4befe"),
                accentFill: Color(hex: "#b4befe"),
                onAccent: Color(hex: "#1e1e2e"),
                gcp: Color(hex: "#89b4fa"),
                aws: Color(hex: "#fab387"),
                alert: Color(hex: "#f38ba8")
            )
        case .neutral:
            return ThemePalette(
                windowBackground: Color(hex: "#0b0b0c"),
                card: Color(hex: "#151516"),
                border: Color(hex: "#2c2c2e"),
                mutedFill: Color(hex: "#232325"),
                subtleFill: Color(hex: "#1c1c1e"),
                text: Color(hex: "#f2f2f0"),
                textSecondary: Color(hex: "#a6a6a3"),
                textTertiary: Color(hex: "#787875"),
                accent: Color(hex: "#d4d4d1"),
                accentFill: Color(hex: "#d4d4d1"),
                onAccent: Color(hex: "#111112"),
                gcp: Color(hex: "#e2e2de"),
                aws: Color(hex: "#8f8f8c"),
                alert: Color(hex: "#c98a8a")
            )
        }
    }

    static func load() -> AppTheme {
        guard let raw = UserDefaults.standard.string(forKey: storageKey) else { return .mocha }
        if raw == legacyMochaMutedRawValue { return .mocha }
        guard let theme = AppTheme(rawValue: raw) else { return .mocha }
        return theme
    }
}

func colorHexSelfTest() -> Bool {
    func checkColorComponents(_ hex: String, r: Double, g: Double, b: Double, a: Double, label: String) -> Bool {
        let c = NSColor(Color(hex: hex)).usingColorSpace(.sRGB)
        guard let c else { print("FAIL colorHex \(label): can't convert to sRGB"); return false }
        let dr = Double(c.redComponent), dg = Double(c.greenComponent), db = Double(c.blueComponent), da = Double(c.alphaComponent)
        let close = { (x: Double, y: Double) in abs(x - y) < 0.001 }
        guard close(dr, r), close(dg, g), close(db, b), close(da, a) else {
            print("FAIL colorHex \(label): expected (\(r),\(g),\(b),\(a)) got (\(dr),\(dg),\(db),\(da))")
            return false
        }
        print("PASS colorHex \(label): \(hex) → (\(dr), \(dg), \(db), \(da))")
        return true
    }
    var ok = true
    ok = ok && checkColorComponents("#ff0000", r: 1, g: 0, b: 0, a: 1, label: "solid red")
    ok = ok && checkColorComponents("00ff00", r: 0, g: 1, b: 0, a: 1, label: "green no hash")
    ok = ok && checkColorComponents("#0000ff", r: 0, g: 0, b: 1, a: 1, label: "solid blue")
    ok = ok && checkColorComponents("#8040c0", r: 128.0/255, g: 64.0/255, b: 192.0/255, a: 1, label: "mixed 6-digit")
    ok = ok && checkColorComponents("#ff000080", r: 1, g: 0, b: 0, a: 128.0/255, label: "8-digit with alpha")
    ok = ok && checkColorComponents(" #ffffff ", r: 1, g: 1, b: 1, a: 1, label: "whitespace trimmed")
    return ok
}

func themeSelfTest() -> Bool {
    // All themes produce distinct, non-default palettes with valid colors.
    let themes = AppTheme.allCases
    guard themes.count == 2, themes.contains(.mocha), themes.contains(.neutral) else {
        print("FAIL theme: expected exactly mocha + neutral cases")
        return false
    }
    for theme in themes {
        let p = theme.palette
        guard p.text != p.windowBackground else { print("FAIL theme \(theme.rawValue): text on background"); return false }
        guard p.accent != p.text else { print("FAIL theme \(theme.rawValue): accent equals text"); return false }
        guard p.gcp != p.aws else { print("FAIL theme \(theme.rawValue): cloud colors identical"); return false }
        guard p.alert != p.text else { print("FAIL theme \(theme.rawValue): alert equals text"); return false }
        print("PASS theme palette valid: \(theme.title)")
    }
    // Palettes must differ between themes.
    let mocha = AppTheme.mocha.palette
    let neutral = AppTheme.neutral.palette
    guard mocha.windowBackground != neutral.windowBackground else { print("FAIL theme: backgrounds identical"); return false }
    // Raw values round-trip; legacy and unknown values map to defaults.
    guard AppTheme(rawValue: "mocha") == .mocha, AppTheme(rawValue: "neutral") == .neutral else { print("FAIL theme: rawValue round-trip"); return false }
    guard AppTheme(rawValue: AppTheme.legacyMochaMutedRawValue) == nil else { print("FAIL theme: legacy rawValue should not init"); return false }
    print("PASS theme rawValue round-trip + legacy mapping")
    return true
}

enum Palette {
    static var current: ThemePalette = AppTheme.load().palette

    static var windowBackground: Color { current.windowBackground }
    static var card: Color { current.card }
    static var border: Color { current.border }
    static var mutedFill: Color { current.mutedFill }
    static var subtleFill: Color { current.subtleFill }
    static var text: Color { current.text }
    static var textSecondary: Color { current.textSecondary }
    static var textTertiary: Color { current.textTertiary }
    static var accent: Color { current.accent }
    static var accentFill: Color { current.accentFill }
    static var onAccent: Color { current.onAccent }
    static var gcp: Color { current.gcp }
    static var aws: Color { current.aws }
    static var alert: Color { current.alert }
    static var neutral: Color { current.textSecondary }

    static func cloud(_ cloud: CloudKind) -> Color {
        switch cloud {
        case .gcp: return gcp
        case .aws: return aws
        }
    }
}
