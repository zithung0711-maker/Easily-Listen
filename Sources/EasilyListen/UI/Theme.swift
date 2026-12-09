import SwiftUI

/// Bảng màu định nghĩa trực tiếp trong code (không dùng `.xcassets` vì `ipeddle` không compile asset catalog).
enum AppTheme {
    static let background = Color(red: 0.06, green: 0.07, blue: 0.10)
    static let surface = Color(red: 0.11, green: 0.13, blue: 0.18)
    static let surfaceElevated = Color(red: 0.16, green: 0.19, blue: 0.25)
    static let accent = Color(red: 0.22, green: 0.80, blue: 0.56)
    static let textPrimary = Color(red: 0.96, green: 0.97, blue: 0.98)
    static let textSecondary = Color(red: 0.64, green: 0.68, blue: 0.76)
    static let danger = Color(red: 0.92, green: 0.34, blue: 0.34)

    static func formatDuration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite && seconds > 0 else { return "0:00" }
        let total = Int(seconds)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}
