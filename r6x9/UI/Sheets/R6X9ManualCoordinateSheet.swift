//
//  R6X9ManualCoordinateSheet.swift
//  r6x9
//

import SwiftUI
import UIKit

/// Dark & Minimalist manual WGS-84 coordinate entry sheet with smart coordinate parsing
/// (supports `(61.5240100, 105.3187560)`, `61.5240100, 105.3187560`, brackets, spaces)
/// and one-tap Quick Paste & Go from clipboard.
public struct R6X9ManualCoordinateSheet: View {
    @EnvironmentObject private var appState: R6X9AppState
    @EnvironmentObject private var loc: R6X9Localization
    @Environment(\.dismiss) private var dismiss

    public let onApply: (R6X9Coordinate) -> Void

    @State private var latInput: String = ""
    @State private var lonInput: String = ""
    @State private var altInput: String = ""
    @State private var pasteErrorMessage: String?

    public init(onApply: @escaping (R6X9Coordinate) -> Void) {
        self.onApply = onApply
    }

    /// Parses a free-form coordinate string such as:
    /// - `(61.5240100, 105.3187560)`
    /// - `61.5240100, 105.3187560`
    /// - `24.713552 46.675296`
    /// - `Lat: 24.713552, Lon: 46.675296`
    public static func parseCoordinatePair(from raw: String) -> (latitude: Double, longitude: Double)? {
        let normalized = normalizeDigits(raw)
        let pattern = #"[-+]?\d+(?:\.\d+)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = normalized as NSString
        let matches = regex.matches(in: normalized, range: NSRange(location: 0, length: ns.length))
        guard matches.count >= 2 else { return nil }

        let latStr = ns.substring(with: matches[0].range)
        let lonStr = ns.substring(with: matches[1].range)
        guard let lat = Double(latStr),
              let lon = Double(lonStr),
              lat.isFinite, lon.isFinite,
              (-90.0...90.0).contains(lat),
              (-180.0...180.0).contains(lon) else {
            return nil
        }
        return (lat, lon)
    }

    private static func normalizeDigits(_ raw: String) -> String {
        let arabicDigits: [Character: Character] = [
            "٠": "0", "١": "1", "٢": "2", "٣": "3", "٤": "4",
            "٥": "5", "٦": "6", "٧": "7", "٨": "8", "٩": "9",
            "٫": ".", "،": ","
        ]
        var result = String()
        result.reserveCapacity(raw.count)
        for ch in raw {
            result.append(arabicDigits[ch] ?? ch)
        }
        return result
    }

    private static func parseSingleNumber(_ raw: String) -> Double? {
        let cleaned = normalizeDigits(raw)
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
            .replacingOccurrences(of: "°", with: "")
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(cleaned), value.isFinite else { return nil }
        return value
    }

    private var resolvedAltitude: Double {
        let alt = Self.parseSingleNumber(altInput) ?? appState.activeCoordinate.altitude
        return min(50_000, max(-500, alt))
    }

    private var parsedCoordinate: R6X9Coordinate? {
        if let pair = Self.parseCoordinatePair(from: latInput),
           lonInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || latInput.contains(",") || latInput.contains("(") {
            return R6X9Coordinate(latitude: pair.latitude, longitude: pair.longitude, altitude: resolvedAltitude)
        }

        guard let lat = Self.parseSingleNumber(latInput),
              let lon = Self.parseSingleNumber(lonInput),
              (-90.0...90.0).contains(lat),
              (-180.0...180.0).contains(lon) else {
            return nil
        }
        return R6X9Coordinate(latitude: lat, longitude: lon, altitude: resolvedAltitude)
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                R6X9Theme.background.ignoresSafeArea()

                VStack(spacing: 14) {
                    // One-Tap Quick Paste & Go CTA
                    Button {
                        quickPasteAndApply()
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "doc.on.clipboard.fill")
                                .font(.system(size: 14.5, weight: .bold))
                                .foregroundStyle(R6X9Theme.accentBright)
                            Text(loc.t(.quickPasteButton))
                                .font(.system(size: 14, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                            Spacer()
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(R6X9Theme.statusActive)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 13)
                        .background(
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .fill(R6X9Theme.surfaceElevated)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .strokeBorder(R6X9Theme.accentBright.opacity(0.45), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)

                    if let pasteErrorMessage {
                        HStack(spacing: 7) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 12.5))
                                .foregroundStyle(R6X9Theme.statusWarning)
                            Text(pasteErrorMessage)
                                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.9))
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(R6X9Theme.statusWarning.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(R6X9Theme.statusWarning.opacity(0.4), lineWidth: 0.85)
                        )
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    // Manual Lat / Lon / Alt Card
                    VStack(spacing: 10) {
                        fieldRow(icon: "arrow.up.and.down", placeholder: loc.t(.manualLatPlaceholder), text: $latInput)
                            .onChange(of: latInput) { _, newValue in
                                pasteErrorMessage = nil
                                autoSplitIfCoordinatePair(newValue)
                            }

                        fieldRow(icon: "arrow.left.and.right", placeholder: loc.t(.manualLonPlaceholder), text: $lonInput)
                            .onChange(of: lonInput) { _, _ in
                                pasteErrorMessage = nil
                            }

                        fieldRow(icon: "mountain.2.fill", placeholder: loc.t(.manualAltPlaceholder), text: $altInput)

                        Text(loc.t(.manualPasteHint))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.5))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 2)
                    }
                    .padding(14)
                    .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(R6X9Theme.border, lineWidth: 0.85))

                    // Apply Button
                    Button {
                        guard let coord = parsedCoordinate else { return }
                        applyAndDismiss(coord)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "location.north.circle.fill")
                                .font(.system(size: 15, weight: .bold))
                            Text(loc.t(.manualApplyButton))
                                .font(.system(size: 14, weight: .bold, design: .rounded))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(R6X9Theme.primaryGradient, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(parsedCoordinate == nil)
                    .opacity(parsedCoordinate == nil ? 0.45 : 1.0)

                    Spacer()
                }
                .padding(16)
            }
            .navigationTitle(loc.t(.manualCoordTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(loc.t(.doneAction)) { dismiss() }
                        .foregroundStyle(R6X9Theme.accentBright)
                }
            }
            .onAppear {
                latInput = String(format: "%.6f", appState.activeCoordinate.latitude)
                lonInput = String(format: "%.6f", appState.activeCoordinate.longitude)
                altInput = String(format: "%.0f", appState.activeCoordinate.altitude)
            }
        }
        .environment(\.layoutDirection, loc.layoutDirection)
    }

    private func autoSplitIfCoordinatePair(_ input: String) {
        guard input.contains(",") || input.contains("(") || input.contains(" ") || input.contains(";") else { return }
        if let pair = Self.parseCoordinatePair(from: input) {
            latInput = String(format: "%.7f", pair.latitude)
            lonInput = String(format: "%.7f", pair.longitude)
        }
    }

    private func quickPasteAndApply() {
        guard let raw = UIPasteboard.general.string,
              let pair = Self.parseCoordinatePair(from: raw) else {
            R6X9Theme.hapticError()
            withAnimation(.easeInOut(duration: 0.2)) {
                pasteErrorMessage = loc.t(.clipboardInvalidError)
            }
            return
        }
        pasteErrorMessage = nil
        let coord = R6X9Coordinate(latitude: pair.latitude, longitude: pair.longitude, altitude: resolvedAltitude)
        latInput = String(format: "%.7f", pair.latitude)
        lonInput = String(format: "%.7f", pair.longitude)
        R6X9Theme.hapticSuccess()
        applyAndDismiss(coord)
    }

    private func applyAndDismiss(_ coord: R6X9Coordinate) {
        R6X9Theme.hapticMedium()
        appState.applyManualCoordinate(
            latitude: coord.latitude,
            longitude: coord.longitude,
            altitude: coord.altitude
        )
        onApply(coord)
        dismiss()
    }

    private func fieldRow(icon: String, placeholder: String, text: Binding<String>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(R6X9Theme.accentBright)
                .frame(width: 22)
            TextField(placeholder, text: text)
                .keyboardType(.numbersAndPunctuation)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(.white)
                .environment(\.layoutDirection, .leftToRight)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(R6X9Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(R6X9Theme.border, lineWidth: 0.85))
    }
}
