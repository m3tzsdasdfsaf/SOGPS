//
//  R6X9ManualCoordinateSheet.swift
//  r6x9
//

import SwiftUI

/// Clean Dark & Minimalist manual WGS-84 coordinate entry sheet (supports pasting "lat, lon").
public struct R6X9ManualCoordinateSheet: View {
    @EnvironmentObject private var appState: R6X9AppState
    @EnvironmentObject private var loc: R6X9Localization
    @Environment(\.dismiss) private var dismiss

    public let onApply: (R6X9Coordinate) -> Void

    @State private var latInput: String = ""
    @State private var lonInput: String = ""
    @State private var altInput: String = ""

    public init(onApply: @escaping (R6X9Coordinate) -> Void) {
        self.onApply = onApply
    }

    private var parsedCoordinate: R6X9Coordinate? {
        let trimmedLat = latInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLon = lonInput.trimmingCharacters(in: .whitespacesAndNewlines)

        // Allow pasting "24.713552, 46.675296" directly into the first field
        if trimmedLon.isEmpty, trimmedLat.contains(",") {
            let parts = trimmedLat.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if parts.count >= 2,
               let lat = Double(parts[0]), let lon = Double(parts[1]),
               (-90.0...90.0).contains(lat), (-180.0...180.0).contains(lon) {
                let alt = Double(altInput.trimmingCharacters(in: .whitespacesAndNewlines)) ?? appState.activeCoordinate.altitude
                return R6X9Coordinate(latitude: lat, longitude: lon, altitude: min(50_000, max(-500, alt)))
            }
        }

        guard let lat = Double(trimmedLat),
              let lon = Double(trimmedLon),
              lat.isFinite, lon.isFinite,
              (-90.0...90.0).contains(lat),
              (-180.0...180.0).contains(lon) else {
            return nil
        }
        let alt = Double(altInput.trimmingCharacters(in: .whitespacesAndNewlines)) ?? appState.activeCoordinate.altitude
        return R6X9Coordinate(latitude: lat, longitude: lon, altitude: min(50_000, max(-500, alt)))
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                R6X9Theme.background.ignoresSafeArea()

                VStack(spacing: 14) {
                    VStack(spacing: 10) {
                        fieldRow(icon: "arrow.up.and.down", placeholder: loc.t(.manualLatPlaceholder), text: $latInput)
                        fieldRow(icon: "arrow.left.and.right", placeholder: loc.t(.manualLonPlaceholder), text: $lonInput)
                        fieldRow(icon: "mountain.2.fill", placeholder: loc.t(.manualAltPlaceholder), text: $altInput)

                        Text(loc.t(.manualPasteHint))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.5))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 2)
                    }
                    .padding(14)
                    .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(R6X9Theme.border, lineWidth: 1))

                    Button {
                        guard let coord = parsedCoordinate else { return }
                        R6X9Theme.hapticMedium()
                        appState.applyManualCoordinate(
                            latitude: coord.latitude,
                            longitude: coord.longitude,
                            altitude: coord.altitude
                        )
                        onApply(coord)
                        dismiss()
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

    private func fieldRow(icon: String, placeholder: String, text: Binding<String>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(R6X9Theme.accentBright)
                .frame(width: 22)
            TextField(placeholder, text: text)
                .keyboardType(.numbersAndPunctuation)
                .autocorrectionDisabled()
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(.white)
                .environment(\.layoutDirection, .leftToRight)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(R6X9Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(R6X9Theme.border, lineWidth: 0.9))
    }
}
