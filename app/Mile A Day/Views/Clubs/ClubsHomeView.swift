import SwiftUI

/// The Clubs page of the Community tab: invites, your clubs, a few to
/// discover, and the way to start one. Lives inside the tab's NavigationStack.
struct ClubsHomeView: View {
    @ObservedObject private var store = ClubStore.shared
    @ObservedObject private var plusStore = PlusStore.shared
    @ObservedObject private var router = ClubDeepLink.shared

    @State private var suggested: [RunClub] = []
    @State private var showCreate = false
    @State private var showPaywall = false
    @State private var showBrowse = false
    @State private var opened: RunClub?
    @State private var busyClubId: String?
    @State private var failure: ClubFailure?

    private var isPlus: Bool { store.limits?.is_plus ?? plusStore.isPlus }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if !store.hasLoaded {
                    if store.loadFailed {
                        loadFailedCard
                    } else {
                        ProgressView().tint(.white).padding(.top, 60)
                    }
                } else {
                    if !store.invites.isEmpty {
                        ClubSectionLabel(title: String(localized: "Invites"))
                        ForEach(store.invites) { inviteCard($0) }
                    }

                    if store.joined.isEmpty && store.pending.isEmpty {
                        welcomeCard
                    } else {
                        ClubSectionLabel(title: String(localized: "Your clubs"))
                            .padding(.top, store.invites.isEmpty ? 0 : 8)
                        ForEach(store.joined) { club in
                            NavigationLink(destination: ClubDetailView(clubId: club.club_id, preview: club)) {
                                ClubRow(club: club)
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(store.pending) { club in
                            NavigationLink(destination: ClubDetailView(clubId: club.club_id, preview: club)) {
                                ClubRow(club: club, note: String(localized: "Waiting for approval"))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if !discover.isEmpty {
                        HStack {
                            ClubSectionLabel(title: String(localized: "Find a club"))
                            Button {
                                MADHaptics.tap()
                                showBrowse = true
                            } label: {
                                Text("See all")
                                    .madFont(size: 14, weight: .semibold, design: .rounded, maxScale: 1.3)
                                    .foregroundColor(MADTheme.Colors.madRed)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 8)
                        ForEach(discover) { club in
                            NavigationLink(destination: ClubDetailView(clubId: club.club_id, preview: club)) {
                                ClubRow(club: club)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    actions
                    limitLine
                }
            }
            .padding(.horizontal, MADTheme.Spacing.md)
            .padding(.top, MADTheme.Spacing.sm)
            .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .refreshable { await load() }
        .task { await load() }
        .task(id: router.pendingSlug) { await openPendingLink() }
        .navigationDestination(isPresented: $showBrowse) { ClubBrowseView() }
        .navigationDestination(item: $opened) { club in
            ClubDetailView(clubId: club.club_id, preview: club)
        }
        .sheet(isPresented: $showCreate) {
            ClubEditorView(mode: .create) { created in
                store.apply(created)
                opened = created
                Task { await store.refresh() }
            }
        }
        .sheet(isPresented: $showPaywall) {
            PlusPaywallView(context: .settings) { purchased in
                guard purchased else { return }
                Task {
                    await store.refresh()
                    showCreate = true
                }
            }
        }
        .clubFailureAlert($failure)
    }

    /// A few public clubs the viewer isn't in.
    private var discover: [RunClub] {
        let mine = Set(store.clubs.map(\.club_id))
        return Array(suggested.filter { !mine.contains($0.club_id) }.prefix(3))
    }

    private var welcomeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Find your people")
                .madFont(size: 20, weight: .heavy, design: .rounded)
                .foregroundColor(.white)
            Text("A club is a shared space for people who run or walk their mile: one feed, one leaderboard, and a roll call of who's done today.")
                .madFont(size: 14, weight: .medium, design: .rounded)
                .foregroundColor(.white.opacity(0.65))
                .fixedSize(horizontal: false, vertical: true)
        }
        .clubCard()
    }

    private var loadFailedCard: some View {
        VStack(spacing: 12) {
            ClubEmptyState(
                systemImage: "wifi.exclamationmark",
                title: String(localized: "Couldn't load clubs"),
                message: String(localized: "Check your connection and try again.")
            )
            ClubSecondaryButton(title: String(localized: "Try again"), systemImage: "arrow.clockwise") {
                Task { await load() }
            }
        }
        .clubCard()
    }

    private func inviteCard(_ club: RunClub) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(destination: ClubDetailView(clubId: club.club_id, preview: club)) {
                HStack(spacing: 12) {
                    ClubAvatar(club: club, size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(club.name)
                            .madFont(size: 16, weight: .bold, design: .rounded)
                            .foregroundColor(.white)
                            .madNameLines()
                        Text("You're invited · \(club.memberCountText)")
                            .madFont(size: 13, weight: .medium, design: .rounded)
                            .foregroundColor(.white.opacity(0.6))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            HStack(spacing: 10) {
                ClubSecondaryButton(title: String(localized: "Not now")) {
                    Task { await respond(club, accept: false) }
                }
                ClubPrimaryButton(title: String(localized: "Join"), isBusy: busyClubId == club.club_id) {
                    Task { await respond(club, accept: true) }
                }
            }
        }
        .clubCard()
    }

    private var actions: some View {
        VStack(spacing: 10) {
            if discover.isEmpty {
                ClubSecondaryButton(title: String(localized: "Find a club"), systemImage: "magnifyingglass") {
                    showBrowse = true
                }
            }
            Button {
                MADHaptics.tap()
                if isPlus { showCreate = true } else { showPaywall = true }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(MADTheme.Colors.madRed)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Start a club")
                            .madFont(size: 16, weight: .bold, design: .rounded)
                            .foregroundColor(.white)
                        Text(isPlus
                             ? String(localized: "Name it, pick how it runs, invite your people.")
                             : String(localized: "Included with Mile A Day+."))
                            .madFont(size: 13, weight: .medium, design: .rounded)
                            .foregroundColor(.white.opacity(0.6))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: isPlus ? "chevron.right" : "lock.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white.opacity(0.35))
                        .accessibilityHidden(true)
                }
                .clubCard()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 8)
    }

    /// How many clubs the viewer may be in, said once, where it's useful.
    @ViewBuilder private var limitLine: some View {
        if let limits = store.limits, limits.joined > 0 {
            Text(limits.is_plus
                 ? String(localized: "You're in \(limits.joined) of \(limits.join_limit) clubs.")
                 : String(localized: "You're in \(limits.joined) of \(limits.join_limit) clubs. Mile A Day+ members can join up to 5."))
                .madFont(size: 12, weight: .medium, design: .rounded)
                .foregroundColor(.white.opacity(0.5))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
        }
    }

    private func load() async {
        async let mine: Void = store.refresh()
        if let page = try? await ClubService.browse(limit: 8) { suggested = page.clubs }
        await mine
    }

    private func respond(_ club: RunClub, accept: Bool) async {
        guard busyClubId == nil else { return }
        busyClubId = club.club_id
        defer { busyClubId = nil }
        do {
            if accept {
                _ = try await ClubService.join(clubId: club.club_id)
                MADHaptics.success()
            } else {
                try await ClubService.leave(clubId: club.club_id)
            }
            await store.refresh()
        } catch {
            failure = ClubFailure(error)
        }
    }

    /// A club link (`mileaday.run/c/<slug>`) opened while signed in.
    private func openPendingLink() async {
        guard let slug = router.pendingSlug else { return }
        router.pendingSlug = nil
        do {
            opened = try await ClubService.club(slug: slug).club
        } catch {
            failure = ClubFailure(error)
        }
    }
}

/// A club link waiting for the Clubs page to open it.
@MainActor
final class ClubDeepLink: ObservableObject {
    static let shared = ClubDeepLink()
    private init() {}

    @Published var pendingSlug: String?

    /// `mileaday://c/<slug>` or `https://mileaday.run/c/<slug>`.
    nonisolated static func slug(from url: URL) -> String? {
        let raw: String?
        if url.scheme == "mileaday", url.host == "c" {
            raw = url.lastPathComponent
        } else if url.scheme == "https", let host = url.host?.lowercased(),
                  host == "mileaday.run" || host == "www.mileaday.run" {
            let parts = url.path.split(separator: "/").map(String.init)
            raw = (parts.count == 2 && parts[0] == "c") ? parts[1] : nil
        } else {
            raw = nil
        }
        guard let raw, !raw.isEmpty, raw != "/",
              raw.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" })
        else { return nil }
        return raw.lowercased()
    }

    /// True when the URL was a club link and it has been parked.
    func handle(_ url: URL) -> Bool {
        guard let slug = Self.slug(from: url) else { return false }
        pendingSlug = slug
        return true
    }
}
