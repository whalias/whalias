import AppKit
import SwiftUI

/// The logo's two colors. Light mode uses navy because cyan on white is too faint.
enum WhaliasAccent {
    /// #0E4D64
    static let navy = Color(red: 14.0 / 255.0, green: 77.0 / 255.0, blue: 100.0 / 255.0)
    /// #00B4D8
    static let cyan = Color(red: 0.0 / 255.0, green: 180.0 / 255.0, blue: 216.0 / 255.0)

    /// Navy in Light mode and cyan in Dark mode. `Color.accentColor` follows the
    /// system accent the person picked, so fills use this instead.
    static let dynamic = Color(nsColor: NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(srgbRed: 0.0 / 255.0, green: 180.0 / 255.0, blue: 216.0 / 255.0, alpha: 1)
        }
        return NSColor(srgbRed: 14.0 / 255.0, green: 77.0 / 255.0, blue: 100.0 / 255.0, alpha: 1)
    })

    static func color(for scheme: ColorScheme) -> Color {
        scheme == .dark ? cyan : navy
    }
}
