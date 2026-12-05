import SwiftUI

/// Search and filter the public clubs. Official and partner clubs lead, then
/// the biggest: the server's order, never re-sorted here.
struct ClubBrowseView: View {
    @State private var search = ""
    @State private var style: String?
    @State private var activity: String?
    @State private var clubs: [RunClub] = []
    @State private var hasMore = false
    @State private var isLoading = true
    @State private var failed = false
    @State private var loadedKey = ""

    private static let pageSize = 25

    /// What the list is showing: a change restarts it from the top.
    private var queryKey: String { "\(search)|\(style ?? "")|\(activity ?? "")" }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                searchField
                filters
                if isLoading && clubs.isEmpty {
                    ProgressView().tint(.white).padding(.top, 40)
                } else if failed && clubs.isEmpty {
                    ClubEmptyState(
                        systemImage: "wifi.exclamationmark",
                        title: String(localized: "Couldn't load clubs"),
                        message: String(localized: "Check your connection and try again.")
                    )
                } else if clubs.isEmpty {
                    ClubEmptyState(
                        systemImage: "person.3.fill",
                        title: String(localized: "No clubs match"),
                        message: String(localized: "Try a different name or clear a filter.")
                    )
                } else {
                    ForEach(clubs) { club in
                        NavigationLink(destination: ClubDetailView(clubId: club.club_id, preview: club)) {
                            ClubRow(club: club)
                        }
                        .buttonStyle(.plain)
                        .task {
                            if club.id == clubs.last?.id { await loadMore() }
                        }
                    }
                }
            }
            .padding(.horizontal, MADTheme.Spacing.md)
            .padding(.top, MADTheme.Spacing.sm)
            .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .background(MADTheme.Colors.appBackgroundGradient.ignoresSafeArea())
        .navigationTitle("Find a club")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: queryKey) {
            // Typing: wait for a pause before asking the server.
            if !loadedKey.isEmpty { try? await Task.sleep(nanoseconds: 350_000_000) }
            guard !Task.isCancelled else { return }
            await reload()
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white.opacity(0.5))
                .accessibilityHidden(true)
            TextField("", text: $search, prompt: Text("Search clubs").foregroundColor(.white.opacity(0.4)))
                .madFont(size: 16, weight: .medium, design: .rounded)
                .foregroundColor(.white)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !search.isEmpty {
                Button {
                    search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundColor(.white.opacity(0.4))
                        .accessibilityLabel("Clear search")
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.07)))
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ClubCopy.styles, id: \.self) { value in
                    filterChip(ClubCopy.style(value), icon: ClubCopy.styleIcon(value), isOn: style == value) {
                        style = style == value ? nil : value
                    }
                }
                ForEach(["run", "walk"], id: \.self) { value in
                    filterChip(ClubCopy.activity(value), icon: ClubCopy.activityIcon(value), isOn: activity == value) {
                        activity = activity == value ? nil : value
                    }
                }
            }
        }
    }

    private func filterChip(_ title: String, icon: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button {
            MADHaptics.tap()
            action()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .accessibilityHidden(true)
                Text(title)
                    .madFont(size: 13, weight: .semibold, design: .rounded, maxScale: 1.3)
                    .lineLimit(1)
            }
            .foregroundColor(isOn ? .white : .white.opacity(0.7))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Capsule().fill(isOn ? MADTheme.Colors.madRed : Color.white.opacity(0.07)))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func reload() async {
        let key = queryKey
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await ClubService.browse(
                search: search, style: style, activity: activity, limit: Self.pageSize, offset: 0)
            guard key == queryKey else { return }
            clubs = page.clubs
            hasMore = page.has_more
            failed = false
            loadedKey = key
        } catch {
            guard key == queryKey else { return }
            failed = true
            loadedKey = key
        }
    }

    private func loadMore() async {
        guard hasMore, !isLoading else { return }
        let key = queryKey
        isLoading = true
        defer { isLoading = false }
        guard let page = try? await ClubService.browse(
            search: search, style: style, activity: activity, limit: Self.pageSize, offset: clubs.count),
              key == queryKey
        else { return }
        let known = Set(clubs.map(\.club_id))
        clubs.append(contentsOf: page.clubs.filter { !known.contains($0.club_id) })
        hasMore = page.has_more
    }
}
