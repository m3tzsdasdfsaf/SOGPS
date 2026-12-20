import SwiftUI

public enum R6X9Theme {
    /// Deep midnight-blue background `#091220`
    public static let background = Color(red: 9.0 / 255.0, green: 18.0 / 255.0, blue: 32.0 / 255.0)
    public static let surface = Color(red: 14.0 / 255.0, green: 26.0 / 255.0, blue: 46.0 / 255.0)
    public static let surfaceElevated = Color(red: 21.0 / 255.0, green: 36.0 / 255.0, blue: 62.0 / 255.0)
    /// Primary purple accent `#800080`
    public static let accent = Color(red: 128.0 / 255.0, green: 0.0 / 255.0, blue: 128.0 / 255.0)
    public static let accentBright = Color(red: 184.0 / 255.0, green: 56.0 / 255.0, blue: 212.0 / 255.0)
    public static let border = Color.white.opacity(0.12)
    public static let statusActive = Color(red: 46.0 / 255.0, green: 213.0 / 255.0, blue: 115.0 / 255.0)
    public static let statusWarning = Color(red: 255.0 / 255.0, green: 177.0 / 255.0, blue: 66.0 / 255.0)
    public static let statusDanger = Color(red: 255.0 / 255.0, green: 71.0 / 255.0, blue: 87.0 / 255.0)
}

public struct R6X9GlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 18

    public func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(R6X9Theme.background.opacity(0.88))
                    .background(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(.ultraThinMaterial)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [R6X9Theme.accentBright.opacity(0.45), R6X9Theme.border],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
            .shadow(color: Color.black.opacity(0.45), radius: 14, x: 0, y: 8)
    }
}

public extension View {
    func r6x9GlassCard(cornerRadius: CGFloat = 18) -> some View {
        modifier(R6X9GlassCardModifier(cornerRadius: cornerRadius))
    }
}
