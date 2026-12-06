import SwiftUI
import UIKit

/// Musie's look: a porcelain player body, a recessed glass screen with a silver title bar and a
/// violet selection bar, and a soft satin click wheel. Original design, not any vendor's trade dress.
enum Theme {
    static func color(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }

    // Body
    static let bodyTop = color(light: 0xF6F4F0, dark: 0x3A3A3E)
    static let bodyBottom = color(light: 0xE2DFD9, dark: 0x1F1F22)
    static let bodyEdge = color(light: 0xCFCBC4, dark: 0x0E0E10)
    static let bodyMiddle = color(light: 0xECE9E4, dark: 0x2C2C30)

    /// Three top-to-bottom stops for the body backdrop. Neon themes run from a saturated colour into a
    /// bright glow in light mode, and from a deep shade up to the neon in dark mode.
    static func bodyGradient(_ theme: BodyTheme) -> [Color] {
        switch theme {
        case .classic:
            return [bodyTop, bodyMiddle, bodyBottom]
        case .lime:
            return neon(light: (0x3FCB2E, 0x7FE65A, 0xD8FBC4), dark: (0x0F3D0C, 0x2E9E23, 0x7FE65A))
        case .electric:
            return neon(light: (0x1F8BFF, 0x5CB6FF, 0xCDEBFF), dark: (0x082A5C, 0x1F6FE0, 0x5CB6FF))
        case .hotPink:
            return neon(light: (0xFF2E93, 0xFF6FB5, 0xFFD3E8), dark: (0x4A0628, 0xD01F78, 0xFF6FB5))
        case .tangerine:
            return neon(light: (0xFF7A00, 0xFFA640, 0xFFE2BF), dark: (0x4A2200, 0xE06A00, 0xFFA640))
        case .ultraviolet:
            return neon(light: (0x8F3CFF, 0xB077FF, 0xE6D6FF), dark: (0x24074F, 0x7A2FE6, 0xB077FF))
        case .sunshine:
            return neon(light: (0xFFD000, 0xFFE34D, 0xFFF6C2), dark: (0x4A3B00, 0xD9AE00, 0xFFE34D))
        }
    }

    private static func neon(light: (UInt32, UInt32, UInt32), dark: (UInt32, UInt32, UInt32)) -> [Color] {
        [
            color(light: light.0, dark: dark.0),
            color(light: light.1, dark: dark.1),
            color(light: light.2, dark: dark.2),
        ]
    }

    // Screen
    static let bezel = color(light: 0x1B1B1D, dark: 0x050506)
    static let screen = color(light: 0xFCFCFD, dark: 0x16161A)
    static let titleBarTop = color(light: 0xF8F9FB, dark: 0x34343A)
    static let titleBarBottom = color(light: 0xD5D9E0, dark: 0x232328)
    static let titleText = color(light: 0x1C1C1E, dark: 0xF2F2F7)
    static let rowText = color(light: 0x111113, dark: 0xF2F2F7)
    static let rowSubtext = color(light: 0x6B6B73, dark: 0x9C9CA6)
    static let divider = color(light: 0xE7E7EC, dark: 0x2A2A30)
    static let selectionTop = Color(UIColor(hex: 0x8A7CFA))
    static let selectionBottom = Color(UIColor(hex: 0x5B47DE))

    // Wheel
    static let wheelTop = color(light: 0xFFFFFF, dark: 0x2C2C30)
    static let wheelBottom = color(light: 0xE9E8E6, dark: 0x1A1A1D)
    static let wheelLabel = color(light: 0xA3A3AA, dark: 0x8D8D95)
    static let wheelEdge = color(light: 0xD3D1CD, dark: 0x0B0B0C)
    static let centerTop = color(light: 0xF1EFEB, dark: 0x3B3B40)
    static let centerBottom = color(light: 0xDEDBD5, dark: 0x26262A)

    // Scores
    static func scoreColor(_ score: Int) -> Color {
        switch score {
        case 80...: return Color(UIColor(hex: 0x2FB36B))
        case 60..<80: return Color(UIColor(hex: 0x6A5AE0))
        case 40..<60: return Color(UIColor(hex: 0xE39B2D))
        default: return Color(UIColor(hex: 0xD8524A))
        }
    }

    static let selectionGradient = LinearGradient(colors: [selectionTop, selectionBottom], startPoint: .top, endPoint: .bottom)

    static let rowHeight: CGFloat = 44
    static let titleBarHeight: CGFloat = 30
    static let screenCorner: CGFloat = 10
    static let bezelCorner: CGFloat = 16
    static let playerHeight: CGFloat = 200
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

enum Haptics {
    private static let selection = UISelectionFeedbackGenerator()
    private static let impact = UIImpactFeedbackGenerator(style: .light)
    static var enabled = true

    static func tick() {
        guard enabled else { return }
        selection.selectionChanged()
    }

    static func press() {
        guard enabled else { return }
        impact.impactOccurred()
    }
}
