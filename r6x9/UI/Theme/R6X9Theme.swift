//
//  R6X9Theme.swift
//  r6x9
//

import SwiftUI
import UIKit

/// Dark Purple Glass design system:
/// - Background: `#000000` / `#08060D`
/// - Cards/Sheets: `.ultraThinMaterial` + `#120C1F` (0.75 opacity)
/// - Borders: `0.5pt` `LinearGradient` (`#A855F7` top-left to `.clear` bottom-right)
/// - Accent: `#A855F7` -> `#7C3AED`
/// - Text: `#F3E8FF` / `#C4B5FD` / `#9082A8`
public enum R6X9Theme {
    /// Deep obsidian-violet canvas (`#08060D`) & pure OLED black (`#000000`)
    public static let backgroundPure = Color.black
    public static let background = Color(red: 8.0 / 255.0, green: 6.0 / 255.0, blue: 13.0 / 255.0)
    /// Dark purple glass surface (`#120C1F`)
    public static let surface = Color(red: 18.0 / 255.0, green: 12.0 / 255.0, blue: 31.0 / 255.0)
    /// Interactive elevated purple-glass tint (`#1D1430`)
    public static let surfaceElevated = Color(red: 29.0 / 255.0, green: 20.0 / 255.0, blue: 48.0 / 255.0)

    /// Accent Purple (`#A855F7` -> `#7C3AED`)
    public static let accentBright = Color(red: 168.0 / 255.0, green: 85.0 / 255.0, blue: 247.0 / 255.0) // #A855F7
    public static let accent = Color(red: 124.0 / 255.0, green: 58.0 / 255.0, blue: 237.0 / 255.0)       // #7C3AED
    public static let accentGlow = Color(red: 168.0 / 255.0, green: 85.0 / 255.0, blue: 247.0 / 255.0)

    /// Typography hierarchy (`#F3E8FF` / `#C4B5FD` / `#9082A8`)
    public static let textPrimary = Color(red: 243.0 / 255.0, green: 232.0 / 255.0, blue: 255.0 / 255.0)   // #F3E8FF
    public static let textSecondary = Color(red: 196.0 / 255.0, green: 181.0 / 255.0, blue: 253.0 / 255.0) // #C4B5FD
    public static let textMuted = Color(red: 144.0 / 255.0, green: 130.0 / 255.0, blue: 168.0 / 255.0)     // #9082A8

    public static let border = Color(red: 168.0 / 255.0, green: 85.0 / 255.0, blue: 247.0 / 255.0).opacity(0.28)
    public static let borderSubtle = Color.white.opacity(0.08)

    public static let statusActive = Color(red: 46.0 / 255.0, green: 213.0 / 255.0, blue: 115.0 / 255.0)   // Green (verified lock)
    public static let statusWarning = Color(red: 251.0 / 255.0, green: 146.0 / 255.0, blue: 60.0 / 255.0)  // Orange (waiting lock)
    public static let statusDanger = Color(red: 244.0 / 255.0, green: 63.0 / 255.0, blue: 94.0 / 255.0)     // Red/Rose
    public static let statusInfo = Color(red: 168.0 / 255.0, green: 85.0 / 255.0, blue: 247.0 / 255.0)     // Purple (transition)
    public static let statusTransitionYellow = Color(red: 250.0 / 255.0, green: 204.0 / 255.0, blue: 21.0 / 255.0)

    public static var primaryGradient: LinearGradient {
        LinearGradient(
            colors: [accentBright, accent],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    public static var glassBorderGradient: LinearGradient {
        LinearGradient(
            colors: [accentBright.opacity(0.85), Color.clear],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    public static var activeGradient: LinearGradient {
        LinearGradient(
            colors: [statusActive, Color(red: 22.0 / 255.0, green: 163.0 / 255.0, blue: 94.0 / 255.0)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    public static var dangerGradient: LinearGradient {
        LinearGradient(
            colors: [statusDanger, Color(red: 190.0 / 255.0, green: 18.0 / 255.0, blue: 60.0 / 255.0)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    // MARK: - Tactile Haptics
    public static func hapticSoft() {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }

    public static func hapticLight() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    public static func hapticMedium() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    public static func hapticSuccess() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    public static func hapticError() {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
}

public struct R6X9GlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 18
    var highlightAccent: Bool = false

    public func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(R6X9Theme.surface.opacity(0.75))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                R6X9Theme.accentBright.opacity(highlightAccent ? 0.95 : 0.65),
                                Color.clear
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.5
                    )
            )
            .shadow(
                color: highlightAccent ? R6X9Theme.accentBright.opacity(0.26) : Color.black.opacity(0.55),
                radius: highlightAccent ? 14 : 10,
                x: 0,
                y: 5
            )
    }
}

public extension View {
    func r6x9GlassCard(cornerRadius: CGFloat = 18, highlightAccent: Bool = false) -> some View {
        modifier(R6X9GlassCardModifier(cornerRadius: cornerRadius, highlightAccent: highlightAccent))
    }
}

public struct R6X9PulsingDot: View {
    public let color: Color
    public var isPulsing: Bool = true
    public var size: CGFloat = 8
    @State private var animate: Bool = false

    public init(color: Color, isPulsing: Bool = true, size: CGFloat = 8) {
        self.color = color
        self.isPulsing = isPulsing
        self.size = size
    }

    public var body: some View {
        ZStack {
            if isPulsing {
                Circle()
                    .fill(color.opacity(animate ? 0.0 : 0.45))
                    .frame(width: animate ? size * 2.5 : size, height: animate ? size * 2.5 : size)
                    .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: animate)
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size * 2.5, height: size * 2.5)
        .onAppear { animate = isPulsing }
        .onChange(of: isPulsing) { _, active in animate = active }
    }
}

public struct R6X9HUDIconButton: View {
    public let systemName: String
    public var tint: Color = R6X9Theme.textPrimary
    public var isHighlighted: Bool = false
    public var badgeText: String? = nil
    public let action: () -> Void

    public init(
        systemName: String,
        tint: Color = R6X9Theme.textPrimary,
        isHighlighted: Bool = false,
        badgeText: String? = nil,
        action: @escaping () -> Void
    ) {
        self.systemName = systemName
        self.tint = tint
        self.isHighlighted = isHighlighted
        self.badgeText = badgeText
        self.action = action
    }

    public var body: some View {
        Button {
            R6X9Theme.hapticLight()
            action()
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: systemName)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(isHighlighted ? tint : R6X9Theme.textPrimary.opacity(0.92))
                    .frame(width: 36, height: 36)
                    .background(
                        Circle()
                            .fill(.ultraThinMaterial)
                            .overlay(Circle().fill(R6X9Theme.surface.opacity(0.75)))
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        isHighlighted ? tint.opacity(0.85) : R6X9Theme.accentBright.opacity(0.55),
                                        Color.clear
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.5
                            )
                    )
                    .shadow(color: Color.black.opacity(0.45), radius: 8, y: 4)

                if let badgeText {
                    Text(badgeText)
                        .font(.system(size: 8, weight: .heavy, design: .monospaced))
                        .foregroundStyle(R6X9Theme.textPrimary)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1.5)
                        .background(R6X9Theme.primaryGradient, in: Capsule())
                        .offset(x: 4, y: -3)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

public struct R6X9SettingsIconBadge: View {
    public let systemName: String
    public let color: Color

    public init(systemName: String, color: Color) {
        self.systemName = systemName
        self.color = color
    }

    public var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 31, height: 31)
            .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        LinearGradient(colors: [color.opacity(0.5), Color.clear], startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 0.5
                    )
            )
    }
}
