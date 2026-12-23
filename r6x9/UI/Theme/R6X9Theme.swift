//
//  R6X9Theme.swift
//  r6x9
//

import SwiftUI
import UIKit

/// Dark & Minimalist design system blending obsidian translucent glass with crisp semantic tokens.
public enum R6X9Theme {
    /// Deep obsidian slate background `#0A0D14`
    public static let background = Color(red: 10.0 / 255.0, green: 13.0 / 255.0, blue: 20.0 / 255.0)
    /// Minimalist dark card surface `#121722`
    public static let surface = Color(red: 18.0 / 255.0, green: 23.0 / 255.0, blue: 34.0 / 255.0)
    /// Elevated interactive surface `#1B2334`
    public static let surfaceElevated = Color(red: 27.0 / 255.0, green: 35.0 / 255.0, blue: 52.0 / 255.0)

    /// Refined indigo-violet primary accent (modern dark-minimalist evolution of r6x9)
    public static let accent = Color(red: 112.0 / 255.0, green: 72.0 / 255.0, blue: 232.0 / 255.0)
    public static let accentBright = Color(red: 162.0 / 255.0, green: 128.0 / 255.0, blue: 255.0 / 255.0)
    public static let accentGlow = Color(red: 130.0 / 255.0, green: 92.0 / 255.0, blue: 245.0 / 255.0)

    public static let border = Color.white.opacity(0.11)
    public static let borderSubtle = Color.white.opacity(0.07)

    public static let statusActive = Color(red: 46.0 / 255.0, green: 213.0 / 255.0, blue: 115.0 / 255.0)
    public static let statusWarning = Color(red: 255.0 / 255.0, green: 177.0 / 255.0, blue: 66.0 / 255.0)
    public static let statusDanger = Color(red: 255.0 / 255.0, green: 71.0 / 255.0, blue: 87.0 / 255.0)
    public static let statusInfo = Color(red: 56.0 / 255.0, green: 189.0 / 255.0, blue: 248.0 / 255.0)

    public static var primaryGradient: LinearGradient {
        LinearGradient(
            colors: [accent, Color(red: 142.0 / 255.0, green: 92.0 / 255.0, blue: 252.0 / 255.0)],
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
            colors: [statusDanger, Color(red: 215.0 / 255.0, green: 42.0 / 255.0, blue: 68.0 / 255.0)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    // MARK: - Subtle Haptics
    public static func hapticLight() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    public static func hapticMedium() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    public static func hapticSuccess() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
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
                            .fill(R6X9Theme.surface.opacity(0.76))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                highlightAccent ? R6X9Theme.accentBright.opacity(0.72) : Color.white.opacity(0.16),
                                Color.white.opacity(0.05)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: highlightAccent ? 1.2 : 0.85
                    )
            )
            .shadow(
                color: highlightAccent ? R6X9Theme.accent.opacity(0.24) : Color.black.opacity(0.42),
                radius: highlightAccent ? 14 : 12,
                x: 0,
                y: 6
            )
    }
}

public extension View {
    func r6x9GlassCard(cornerRadius: CGFloat = 18, highlightAccent: Bool = false) -> some View {
        modifier(R6X9GlassCardModifier(cornerRadius: cornerRadius, highlightAccent: highlightAccent))
    }
}

/// Smooth pulsing live status indicator dot (inspired by Reloc's HUD telemetry).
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
                    .fill(color.opacity(animate ? 0.0 : 0.42))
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

/// Minimalist 40x40 circular dark-glass map HUD button.
public struct R6X9HUDIconButton: View {
    public let systemName: String
    public var tint: Color = .white
    public var isHighlighted: Bool = false
    public var badgeText: String? = nil
    public let action: () -> Void

    public init(
        systemName: String,
        tint: Color = .white,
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
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isHighlighted ? tint : .white.opacity(0.92))
                    .frame(width: 40, height: 40)
                    .background(
                        Circle()
                            .fill(.ultraThinMaterial)
                            .overlay(Circle().fill(R6X9Theme.surface.opacity(0.78)))
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isHighlighted ? tint.opacity(0.75) : Color.white.opacity(0.14),
                                lineWidth: isHighlighted ? 1.2 : 0.85
                            )
                    )
                    .shadow(color: Color.black.opacity(0.38), radius: 8, y: 4)

                if let badgeText {
                    Text(badgeText)
                        .font(.system(size: 8, weight: .heavy, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1.5)
                        .background(R6X9Theme.accent, in: Capsule())
                        .offset(x: 4, y: -3)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

/// Crisp tinted square icon badge for minimalist Settings cards.
public struct R6X9SettingsIconBadge: View {
    public let systemName: String
    public let color: Color

    public init(systemName: String, color: Color) {
        self.systemName = systemName
        self.color = color
    }

    public var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 32, height: 32)
            .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(color.opacity(0.28), lineWidth: 0.8)
            )
    }
}
