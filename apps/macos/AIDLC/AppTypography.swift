import SwiftUI

enum AppTypography {
    static let welcome = Font.system(size: 42, weight: .bold, design: .rounded)
    static let pageTitle = Font.system(size: 30, weight: .bold, design: .rounded)
    static let sectionTitle = Font.system(size: 20, weight: .semibold)
    static let itemTitle = Font.system(size: 16, weight: .semibold)
    static let label = Font.system(size: 13, weight: .medium)
    static let detail = Font.system(size: 13)
    static let metadata = Font.system(size: 12)
    static let code = Font.system(size: 13, design: .monospaced)

    static let bodySize: CGFloat = 15
    static let body = Font.system(size: bodySize)
    static let readingLineSpacing: CGFloat = 5
    static let editorLineSpacing: CGFloat = 3
    static let secondaryText = Color.primary.opacity(0.74)

    static func markdownHeading(_ level: Int) -> Font {
        switch level {
        case 1: .system(size: 23, weight: .semibold)
        case 2: sectionTitle
        case 3: .system(size: 18, weight: .semibold)
        default: itemTitle
        }
    }
}
