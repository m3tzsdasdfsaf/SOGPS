//
//  R6X9JoystickDriver.swift
//  r6x9
//

import Combine
import Foundation

/// Smooth 360° real-time joystick coordinate source with adjustable speed (2–120 km/h)
/// and hands-free Cruise Lock mode.
@MainActor
public final class R6X9JoystickDriver: ObservableObject, R6X9CoordinateSource {
    public static let minSpeedKmh: Double = 2.0
    public static let maxSpeedKmh: Double = 120.0

    @Published public var targetSpeedKmh: Double = 18.0
    @Published public var isCruiseLocked: Bool = false
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var isMoving: Bool = false
    @Published public private(set) var currentCoordinate: R6X9Coordinate
    @Published public private(set) var headingDegrees: Double = 0.0
    @Published public private(set) var liveSpeedKmh: Double = 0.0
    @Published public private(set) var traveledMeters: Double = 0.0

    public var onCoordinateUpdate: ((R6X9CoordinateUpdate) -> Void)?

    private var timer: Timer?
    private var stickMagnitude: Double = 0.0
    private var currentSpeedMps: Double = 0.0
    private var lastTickTime: TimeInterval = ProcessInfo.processInfo.systemUptime

    public init(initialCoordinate: R6X9Coordinate) {
        self.currentCoordinate = initialCoordinate
    }

    public func syncAnchor(_ coordinate: R6X9Coordinate) {
        currentCoordinate = coordinate
    }

    public func setInput(magnitude: Double, headingDegrees: Double?) {
        stickMagnitude = min(1.0, max(0.0, magnitude))
        if let h = headingDegrees, h.isFinite {
            self.headingDegrees = ((h.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
        }
    }

    public func toggleCruiseLock() {
        isCruiseLocked.toggle()
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        currentSpeedMps = 0.0
        liveSpeedKmh = 0.0
        traveledMeters = 0.0
        lastTickTime = ProcessInfo.processInfo.systemUptime

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.step()
            }
        }
        if let timer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        isRunning = false
        isMoving = false
        isCruiseLocked = false
        stickMagnitude = 0.0
        currentSpeedMps = 0.0
        liveSpeedKmh = 0.0
    }

    private func step() {
        guard isRunning else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let dt = min(1.5, max(0.05, now - lastTickTime))
        lastTickTime = now

        let maxMps = min(Self.maxSpeedKmh, max(Self.minSpeedKmh, targetSpeedKmh)) / 3.6
        let effectiveMag = isCruiseLocked ? max(stickMagnitude, 1.0) : (stickMagnitude > 0.05 ? stickMagnitude : 0.0)
        let desiredMps = maxMps * effectiveMag

        let accel = max(2.0, maxMps * 0.9)
        let decel = max(3.5, maxMps * 1.5)
        if desiredMps > currentSpeedMps {
            currentSpeedMps = min(desiredMps, currentSpeedMps + accel * dt)
        } else {
            currentSpeedMps = max(desiredMps, currentSpeedMps - decel * dt)
        }

        if currentSpeedMps < 0.05 && effectiveMag <= 0.05 {
            currentSpeedMps = 0.0
        }

        liveSpeedKmh = currentSpeedMps * 3.6
        isMoving = currentSpeedMps >= 0.05

        let stepMeters = currentSpeedMps * dt
        guard stepMeters > 0.01 else { return }

        let organicHeading = (headingDegrees + Double.random(in: -1.2...1.2) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let next = currentCoordinate.offset(distanceMeters: stepMeters, bearingDegrees: organicHeading)
        currentCoordinate = next
        traveledMeters += stepMeters

        onCoordinateUpdate?(
            R6X9CoordinateUpdate(
                coordinate: next,
                speedMetersPerSecond: currentSpeedMps,
                headingDegrees: organicHeading,
                triggerFastSwitch: false
            )
        )
    }
}
