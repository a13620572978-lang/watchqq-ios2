import SwiftUI

/// WatchQQ 视觉系统：深色打底、青蓝强调色、玻璃质感卡片。
/// 遵循 Apple HIG：小屏上对比度优先、字号不低于 11pt、一个强调色只承担一个含义。
enum Theme {
    /// 全屏背景：近黑 → 深青，给 OLED 留出层次
    static let background = LinearGradient(
        colors: [
            Color(red: 0.035, green: 0.047, blue: 0.062),
            Color(red: 0.055, green: 0.102, blue: 0.118)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    /// 唯一种强调色，用于「在线 / 主操作 / 自己说的话」
    static let accent = Color(red: 0.20, green: 0.78, blue: 0.84)      // #33C7D6
    static let accentDeep = Color(red: 0.18, green: 0.42, blue: 0.97)  // #2E6CF6

    static let surface = Color.white.opacity(0.055)
    static let surfaceHi = Color.white.opacity(0.095)
    static let hairline = Color.white.opacity(0.075)

    static let textSecondary = Color(red: 0.56, green: 0.61, blue: 0.66)
    static let success = Color(red: 0.19, green: 0.82, blue: 0.35)
    static let warning = Color(red: 1.00, green: 0.70, blue: 0.20)
    static let danger = Color(red: 1.00, green: 0.27, blue: 0.23)

    static let bubbleSelf = LinearGradient(
        colors: [accent.opacity(0.82), accentDeep.opacity(0.92)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let bubbleOther = Color.white.opacity(0.09)

    static func avatarGradient(_ seed: String) -> LinearGradient {
        let palette: [(Double, Double, Double)] = [
            (0.20, 0.78, 0.84), (0.18, 0.42, 0.97), (0.45, 0.36, 0.92),
            (0.90, 0.45, 0.55), (0.24, 0.68, 0.52), (0.95, 0.62, 0.28)
        ]
        var hash: UInt64 = 5381
        for byte in seed.utf8 { hash = (hash &* 33) &+ UInt64(byte) }
        let color = palette[Int(hash % UInt64(palette.count))]
        return LinearGradient(
            colors: [Color(red: color.0, green: color.1, blue: color.2).opacity(0.95),
                     Color(red: color.0, green: color.1, blue: color.2).opacity(0.45)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}
