//
//  R6X9JoystickPadView.swift
//  r6x9
//

import SwiftUI

/// Dark & Minimalist 360° glassmorphic floating joystick pad with Cruise Lock support.
public struct R6X9JoystickPadView: View {
    private struct DragVectorState: Equatable {
        var isDragging: Bool = false
        var offset: CGSize = .zero
        var headingDegrees: Double? = nil
    }

    public let headingDegrees: Double
    public let isMoving: Bool
    public let isCruiseLocked: Bool
    public let onVectorChange: (_ magnitude: Double, _ headingDegrees: Double?) -> Void

    @GestureState private var dragState = DragVectorState()

    private let outerDiameter: CGFloat = 132
    private let knobDiameter: CGFloat = 46
    private var maxRadius: CGFloat { (outerDiameter - knobDiameter) * 0.5 }
    private var activeHeading: Double { dragState.headingDegrees ?? headingDegrees }

    public init(
        headingDegrees: Double,
        isMoving: Bool,
        isCruiseLocked: Bool,
        onVectorChange: @escaping (_ magnitude: Double, _ headingDegrees: Double?) -> Void
    ) {
        self.headingDegrees = headingDegrees
        self.isMoving = isMoving
        self.isCruiseLocked = isCruiseLocked
        self.onVectorChange = onVectorChange
    }

    public var body: some View {
        ZStack {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(Circle().fill(R6X9Theme.surface.opacity(0.75)))
                .frame(width: outerDiameter, height: outerDiameter)
                .overlay(
                    Circle()
                        .strokeBorder(
                            isCruiseLocked
                                ? R6X9Theme.statusActive.opacity(0.85)
                                : (dragState.isDragging ? R6X9Theme.accentBright.opacity(0.8) : Color.white.opacity(0.16)),
                            lineWidth: isCruiseLocked || dragState.isDragging ? 1.8 : 0.9
                        )
                )
                .shadow(color: .black.opacity(0.45), radius: 14, y: 6)

            Circle()
                .strokeBorder(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .frame(width: outerDiameter * 0.56, height: outerDiameter * 0.56)

            if dragState.isDragging || isCruiseLocked || isMoving {
                Image(systemName: "arrowtriangle.up.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(isCruiseLocked ? R6X9Theme.statusActive : R6X9Theme.accentBright)
                    .offset(y: -(outerDiameter * 0.5 - 8))
                    .rotationEffect(.degrees(activeHeading))
            }

            Group {
                Text("N").offset(y: -(outerDiameter * 0.36))
                Text("S").offset(y: outerDiameter * 0.36)
                Text("W").offset(x: -(outerDiameter * 0.36))
                Text("E").offset(x: outerDiameter * 0.36)
            }
            .font(.system(size: 9, weight: .bold, design: .rounded))
            .foregroundStyle(.white.opacity(0.42))

            Circle()
                .fill(isCruiseLocked ? R6X9Theme.activeGradient : R6X9Theme.primaryGradient)
                .frame(width: knobDiameter, height: knobDiameter)
                .overlay(
                    Image(systemName: isCruiseLocked ? "location.north.fill" : "safari.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .rotationEffect(.degrees(isCruiseLocked ? activeHeading : 0))
                )
                .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
                .shadow(color: (isCruiseLocked ? R6X9Theme.statusActive : R6X9Theme.accent).opacity(0.45), radius: 8, y: 3)
                .offset(dragState.offset)
                .animation(
                    dragState.isDragging ? nil : .spring(response: 0.24, dampingFraction: 0.72),
                    value: dragState.offset
                )
        }
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($dragState) { value, state, _ in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    let clampedDist = min(maxRadius, hypot(dx, dy))
                    let angleRad = atan2(dx, -dy)
                    let magnitude = Double(clampedDist / max(1, maxRadius))
                    let headingDeg = ((angleRad * 180.0 / .pi) + 360.0).truncatingRemainder(dividingBy: 360.0)
                    state = DragVectorState(
                        isDragging: true,
                        offset: CGSize(width: sin(angleRad) * clampedDist, height: -cos(angleRad) * clampedDist),
                        headingDegrees: magnitude > 0.05 ? headingDeg : nil
                    )
                }
                .onChanged { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    let clampedDist = min(maxRadius, hypot(dx, dy))
                    let angleRad = atan2(dx, -dy)
                    let magnitude = Double(clampedDist / max(1, maxRadius))
                    let headingDeg = ((angleRad * 180.0 / .pi) + 360.0).truncatingRemainder(dividingBy: 360.0)
                    onVectorChange(magnitude, magnitude > 0.05 ? headingDeg : nil)
                }
        )
        .onChange(of: dragState.isDragging) { _, dragging in
            if dragging {
                R6X9Theme.hapticLight()
            } else {
                onVectorChange(0.0, nil)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}
