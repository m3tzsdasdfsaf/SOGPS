//
//  R6X9SavedLocationsSheet.swift
//  r6x9
//

import SwiftUI

/// Dark Purple Glass categorized favorites sheet (`الكل | العمل | السفر | المفضلة`)
/// showing custom name, category badge, coordinates, and live distance from real location.
public struct R6X9SavedLocationsSheet: View {
    @EnvironmentObject private var appState: R6X9AppState
    @EnvironmentObject private var loc: R6X9Localization
    @Environment(\.dismiss) private var dismiss

    public let onSelectLocation: (R6X9SavedLocation) -> Void

    @State private var searchText: String = ""
    @State private var selectedCategory: R6X9FavoriteCategory = .all
    @Namespace private var categoryNS

    public init(onSelectLocation: @escaping (R6X9SavedLocation) -> Void) {
        self.onSelectLocation = onSelectLocation
    }

    private var filteredItems: [R6X9SavedLocation] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return appState.savedLocations.items.filter { item in
            let matchesCategory = (selectedCategory == .all) || (item.category == selectedCategory)
            let matchesQuery = q.isEmpty
                || item.name.localizedCaseInsensitiveContains(q)
                || item.coordinate.formattedString.contains(q)
            return matchesCategory && matchesQuery
        }
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                R6X9Theme.background.ignoresSafeArea()

                VStack(spacing: 10) {
                    // Category Filter Pill Bar (All | Work | Travel | Favorites)
                    HStack(spacing: 4) {
                        ForEach(R6X9FavoriteCategory.allCases) { category in
                            let isSelected = selectedCategory == category
                            Button {
                                R6X9Theme.hapticSoft()
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                                    selectedCategory = category
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: category.systemImage)
                                        .font(.system(size: 10, weight: .bold))
                                    Text(categoryTitle(category))
                                        .font(.system(size: 11, weight: .bold, design: .rounded))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.82)
                                }
                                .foregroundStyle(isSelected ? R6X9Theme.textPrimary : R6X9Theme.textMuted)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7.5)
                                .background {
                                    if isSelected {
                                        Capsule()
                                            .fill(R6X9Theme.primaryGradient)
                                            .matchedGeometryEffect(id: "savedCatPill", in: categoryNS)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(4)
                    .r6x9GlassCard(cornerRadius: 16)
                    .padding(.horizontal, 16)
                    .padding(.top, 6)

                    if !appState.savedLocations.items.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(R6X9Theme.textMuted)
                            TextField(loc.t(.searchSavedPlaceholder), text: $searchText)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(R6X9Theme.textPrimary)
                                .multilineTextAlignment(loc.language == .ar ? .trailing : .leading)
                                .environment(\.layoutDirection, loc.layoutDirection)
                                .autocorrectionDisabled()
                            if !searchText.isEmpty {
                                Button { searchText = "" } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 14))
                                        .foregroundStyle(R6X9Theme.textMuted)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .r6x9GlassCard(cornerRadius: 13)
                        .padding(.horizontal, 16)
                    }

                    if filteredItems.isEmpty {
                        Spacer()
                        VStack(spacing: 10) {
                            Image(systemName: "bookmark.slash")
                                .font(.system(size: 34, weight: .light))
                                .foregroundStyle(R6X9Theme.accentBright.opacity(0.75))
                            Text(loc.t(.savedEmptyTitle))
                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                .foregroundStyle(R6X9Theme.textPrimary)
                            Text(loc.t(.savedEmptySubtitle))
                                .font(.system(size: 12))
                                .foregroundStyle(R6X9Theme.textMuted)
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
                                        R6X9SettingsIconBadge(systemName: item.category.systemImage, color: R6X9Theme.accentBright)

                                        VStack(alignment: .leading, spacing: 2.5) {
                                            HStack(spacing: 6) {
                                                Text(item.name)
                                                    .font(.system(size: 14, weight: .bold, design: .rounded))
                                                    .foregroundStyle(R6X9Theme.textPrimary)
                                                    .lineLimit(1)
                                                Text(categoryTitle(item.category))
                                                    .font(.system(size: 9, weight: .bold, design: .rounded))
                                                    .foregroundStyle(R6X9Theme.textSecondary)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(R6X9Theme.accent.opacity(0.24), in: Capsule())
                                            }
                                            HStack(spacing: 6) {
                                                Text(item.coordinate.formattedString)
                                                    .font(.system(size: 10.5, design: .monospaced))
                                                    .foregroundStyle(R6X9Theme.textMuted)
                                                    .environment(\.layoutDirection, .leftToRight)
                                                if let real = appState.accessoryManager.lastKnownRealLocation {
                                                    Text("• \(formattedDistance(real.distance(to: item.coordinate)))")
                                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                                        .foregroundStyle(R6X9Theme.textSecondary)
                                                }
                                            }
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
                                .listRowBackground(R6X9Theme.surface.opacity(0.85))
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

    private func categoryTitle(_ category: R6X9FavoriteCategory) -> String {
        switch category {
        case .all: return loc.t(.categoryAll)
        case .work: return loc.t(.categoryWork)
        case .travel: return loc.t(.categoryTravel)
        case .favorites: return loc.t(.categoryFavorites)
        }
    }

    private func formattedDistance(_ meters: Double) -> String {
        meters >= 1000 ? String(format: "%.1f km", meters / 1000.0) : "\(Int(meters.rounded())) m"
    }
}
