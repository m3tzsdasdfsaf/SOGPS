//
//  R6X9SavedLocationsSheet.swift
//  r6x9
//

import SwiftUI

/// Dark & Minimalist saved locations list with instant search, one-tap jump, and swipe delete.
public struct R6X9SavedLocationsSheet: View {
    @EnvironmentObject private var appState: R6X9AppState
    @EnvironmentObject private var loc: R6X9Localization
    @Environment(\.dismiss) private var dismiss

    public let onSelectLocation: (R6X9SavedLocation) -> Void

    @State private var searchText: String = ""

    public init(onSelectLocation: @escaping (R6X9SavedLocation) -> Void) {
        self.onSelectLocation = onSelectLocation
    }

    private var filteredItems: [R6X9SavedLocation] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return appState.savedLocations.items }
        return appState.savedLocations.items.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.coordinate.formattedString.contains(q)
        }
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                R6X9Theme.background.ignoresSafeArea()

                VStack(spacing: 10) {
                    if !appState.savedLocations.items.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.45))
                            TextField(loc.t(.searchSavedPlaceholder), text: $searchText)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(.white)
                                .multilineTextAlignment(loc.language == .ar ? .trailing : .leading)
                                .environment(\.layoutDirection, loc.layoutDirection)
                                .autocorrectionDisabled()
                            if !searchText.isEmpty {
                                Button { searchText = "" } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 14))
                                        .foregroundStyle(.white.opacity(0.45))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9.5)
                        .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(R6X9Theme.border, lineWidth: 0.9))
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                    }

                    if filteredItems.isEmpty {
                        Spacer()
                        VStack(spacing: 10) {
                            Image(systemName: "bookmark.slash")
                                .font(.system(size: 36, weight: .light))
                                .foregroundStyle(R6X9Theme.accentBright.opacity(0.75))
                            Text(loc.t(.savedEmptyTitle))
                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                            Text(loc.t(.savedEmptySubtitle))
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.58))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 32)
                        }
                        Spacer()
                    } else {
                        List {
                            ForEach(filteredItems) { item in
                                Button {
                                    R6X9Theme.hapticLight()
                                    onSelectLocation(item)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 11) {
                                        R6X9SettingsIconBadge(systemName: "mappin.and.ellipse", color: R6X9Theme.accentBright)

                                        VStack(alignment: .leading, spacing: 2.5) {
                                            Text(item.name)
                                                .font(.system(size: 14.5, weight: .bold, design: .rounded))
                                                .foregroundStyle(.white)
                                            Text(item.coordinate.formattedString)
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundStyle(.white.opacity(0.55))
                                                .environment(\.layoutDirection, .leftToRight)
                                        }

                                        Spacer()

                                        Button(role: .destructive) {
                                            appState.savedLocations.delete(id: item.id)
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(R6X9Theme.statusDanger.opacity(0.85))
                                                .padding(8)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.vertical, 3)
                                }
                                .listRowBackground(R6X9Theme.surface)
                            }
                        }
                        .scrollContentBackground(.hidden)
                    }
                }
            }
            .navigationTitle(loc.t(.savedSheetTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(loc.t(.doneAction)) { dismiss() }
                        .foregroundStyle(R6X9Theme.accentBright)
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}
