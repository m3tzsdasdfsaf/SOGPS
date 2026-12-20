import Combine
import Foundation

/// Evaluates daily time-based rules and automatically switches the active simulated
/// coordinate when each rule's scheduled HH:mm window becomes active.
@MainActor
public final class K7ScheduleManager: ObservableObject, K7CoordinateSource {
    @Published public var rules: [K7ScheduleRule] = []
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var activeRuleID: UUID?

    public var onCoordinateUpdate: ((K7CoordinateUpdate) -> Void)?

    private var timer: Timer?
    private let storageKey = "k7.schedule.rules"

    public init() {
        loadRules()
    }

    public func addRule(label: String, coordinate: K7Coordinate, hour: Int, minute: Int) {
        let rule = K7ScheduleRule(label: label, coordinate: coordinate, hour: hour, minute: minute)
        rules.append(rule)
        rules.sort { $0.minutesSinceMidnight < $1.minutesSinceMidnight }
        saveRules()
    }

    public func removeRule(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) where rules.indices.contains(index) {
            rules.remove(at: index)
        }
        saveRules()
    }

    public func toggleRule(_ id: UUID) {
        guard let idx = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[idx].isEnabled.toggle()
        saveRules()
        if isRunning {
            evaluateSchedule(forceEmit: false)
        }
    }

    public func start() {
        isRunning = true
        activeRuleID = nil
        evaluateSchedule(forceEmit: true)

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.evaluateSchedule(forceEmit: false)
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
    }

    public func evaluateSchedule(forceEmit: Bool) {
        let enabled = rules
            .filter(\.isEnabled)
            .sorted { $0.minutesSinceMidnight < $1.minutesSinceMidnight }

        guard !enabled.isEmpty else { return }

        let comps = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let nowMinutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)

        // Pick the latest enabled rule whose time <= now, or wrap around to the last rule of the previous day.
        let matched = enabled.last(where: { $0.minutesSinceMidnight <= nowMinutes }) ?? enabled.last
        guard let matched else { return }

        if forceEmit || activeRuleID != matched.id {
            activeRuleID = matched.id
            onCoordinateUpdate?(
                K7CoordinateUpdate(
                    coordinate: matched.coordinate,
                    speedMetersPerSecond: 0.0,
                    headingDegrees: 0.0,
                    triggerFastSwitch: true
                )
            )
        }
    }

    private func saveRules() {
        if let data = try? JSONEncoder().encode(rules) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    private func loadRules() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([K7ScheduleRule].self, from: data) else {
            return
        }
        rules = decoded.sorted { $0.minutesSinceMidnight < $1.minutesSinceMidnight }
    }
}
