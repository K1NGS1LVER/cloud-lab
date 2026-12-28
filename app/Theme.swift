import SwiftUI

enum Palette {
    static let accent = Color(red: 0.32, green: 0.46, blue: 0.96)
    static let alert = Color(red: 0.89, green: 0.42, blue: 0.36)
    static let neutral = Color(nsColor: .secondaryLabelColor)
    static let mutedFill = Color.primary.opacity(0.055)
    static let subtleFill = Color.primary.opacity(0.04)
    static let border = Color.primary.opacity(0.08)
    static let card = Color(nsColor: .controlBackgroundColor)
}
