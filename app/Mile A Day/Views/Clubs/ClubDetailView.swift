import SwiftUI

/// One club. Someone who isn't a member sees what it is and how to join;
/// a member gets the feed, the leaderboard and the stats.
struct ClubDetailView: View {
    let clubId: String
    /// What the list already knew, drawn at once while the full club loads.
    var preview: RunClub? = nil

    private enum Page: String, Hashable { case updates, feed, board, stats }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = ClubStore.shared
    @ObservedObject private var plusStore = PlusStore.shared
    @StateObject private var friendService = FriendService()

    @State private var club: RunClub?
    @State private var owners: [ClubPerson] = []
    @State private var loadFailure: ClubFailure?
    @State private var failure: ClubFailure?
    @State private var page: Page = .updates
    @State private var reloadToken = 0
    @State private var isJoining = false

    @State private var showMembers = false
    @State private var showInvite = false
    @State private var showEdit = false
    @State private var showReport = false
    @State private var showSharePost = false
    @State private var showPaywall = false
    @State private var confirmLeave = false
    @State private var offerPlus = false
    @State private var shareURL: ShareURL?
    @State private var profileUser: BackendUser?

    private var shown: RunClub? { club ?? preview }
    private var currentUserId: String? { UserDefaults.standard.string(forKey: "backendUserId") }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if let club = shown {
                    header(club)
                    if club.isMember {
                        MADPillPicker(
                            selection: $page,
                            options: [
                                // Four pages: titles only, so they fit a 320pt screen.
                                .init(id: Page.updates, title: String(localized: "Updates")),
                                .init(id: Page.feed, title: String(localized: "Feed")),
                                .init(id: Page.board, title: String(localized: "Board")),
                                .init(id: Page.stats, title: String(localized: "Stats")),
                            ]
                        )
                        switch page {
                        case .updates:
                            ClubUpdatesSection(club: club, reloadToken: reloadToken) { openProfile($0.asBackendUser) }
                        case .feed:
                            ClubFeedSection(club: club, reloadToken: reloadToken) { showSharePost = true }
                        case .board:
                            ClubLeaderboardSection(club: club, reloadToken: reloadToken, onOpenProfile: openProfile)
                        case .stats:
                            ClubStatsSection(club: club, reloadToken: reloadToken, onOpenProfile: openProfile)
                        }
                    } else {
                        joinCard(club)
                        aboutCard(club)
                    }
                } else if let loadFailure {
                    ClubEmptyState(
                        systemImage: "person.3.fill",
                        title: String(localized: "Club unavailable"),
                        message: loadFailure.message
                    )
                    .padding(.top, 40)
                } else {
                    ProgressView().tint(.white).padding(.top, 80)
                }
            }
            .padding(.horizontal, MADTheme.Spacing.md)
            .padding(.top, MADTheme.Spacing.sm)
            .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .background(MADTheme.Colors.appBackgroundGradient.ignoresSafeArea())
        .navigationTitle(shown?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarMenu }
        .refreshable {
            await load()
            reloadToken += 1
        }
        .task { await load() }
        .navigationDestination(isPresented: $showMembers) {
            if let club = shown {
                ClubMembersView(club: club, friendService: friendService) { await load() }
            }
        }
        .sheet(isPresented: $showInvite) {
            if let club = shown { ClubInviteView(club: club, friendService: friendService) }
        }
        .sheet(isPresented: $showEdit) {
            if let club = shown {
                ClubEditorView(mode: .edit(club), onClosed: {
                    store.apply(closed(club))
                    dismiss()
                }) { updated in
                    self.club = updated
                    store.apply(updated)
                }
            }
        }
        .sheet(isPresented: $showReport) {
            if let club = shown { ClubReportSheet(club: club) }
        }
        .sheet(isPresented: $showSharePost) {
            if let club = shown {
                ClubSharePostSheet(club: club) { reloadToken += 1 }
            }
        }
        .sheet(isPresented: $showPaywall) {
            PlusPaywallView(context: .settings) { purchased in
                guard purchased else { return }
                Task { await store.refresh() }
            }
        }
        .sheet(item: $shareURL) { ShareLinkSheet(url: $0.url) }
        .sheet(item: $profileUser) { user in
            NavigationStack { UserProfileDetailView(user: user, friendService: friendService) }
        }
        .confirmationDialog(
            "Leave \(shown?.name ?? "")?",
            isPresented: $confirmLeave,
            titleVisibility: .visible
        ) {
            Button("Leave club", role: .destructive) { Task { await leave() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your posts come out of the club's feed. You can join again later.")
        }
        .alert("You're in as many clubs as your plan allows", isPresented: $offerPlus) {
            Button("See Mile A Day+") { showPaywall = true }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Mile A Day+ members can join up to 5 clubs. Or leave a club to join this one.")
        }
        .clubFailureAlert($failure)
    }

    // MARK: - Header

    private func header(_ club: RunClub) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                ClubAvatar(club: club, size: 68)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(club.name)
                            .madFont(size: 21, weight: .heavy, design: .rounded)
                            .foregroundColor(.white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.75)
                        if club.isOfficial { ClubOfficialBadge() }
                    }
                    Button {
                        guard club.isMember else { return }
                        MADHaptics.tap()
                        showMembers = true
                    } label: {
                        HStack(spacing: 4) {
                            Text(club.memberCountText)
                                .madFont(size: 14, weight: .semibold, design: .rounded)
                                .lineLimit(1)
                            if club.isMember {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .bold))
                                    .accessibilityHidden(true)
                            }
                        }
                        .foregroundColor(.white.opacity(0.65))
                    }
                    .buttonStyle(.plain)
                    .disabled(!club.isMember)
                }
                Spacer(minLength: 0)
            }
            if club.isMember, let text = club.description, !text.isEmpty {
                Text(text)
                    .madFont(size: 14, weight: .medium, design: .rounded)
                    .foregroundColor(.white.opacity(0.7))
                    .madBodyLines(3)
            }
            chips(club)
        }
        .clubCard()
    }

    private func chips(_ club: RunClub) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ClubChip(text: ClubCopy.style(club.style), systemImage: ClubCopy.styleIcon(club.style))
                ClubChip(text: ClubCopy.activity(club.activity), systemImage: ClubCopy.activityIcon(club.activity))
                if let place = club.home_label, !place.isEmpty {
                    ClubChip(text: place, systemImage: "mappin")
                }
                ForEach(club.tags ?? [], id: \.self) { ClubChip(text: ClubCopy.tag($0)) }
            }
        }
    }

    // MARK: - Not a member

    @ViewBuilder private func joinCard(_ club: RunClub) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            switch club.viewer?.status {
            case "invited":
                joinLine(String(localized: "You're invited to this club."))
                HStack(spacing: 10) {
                    ClubSecondaryButton(title: String(localized: "Not now")) { Task { await leave() } }
                    ClubPrimaryButton(title: String(localized: "Join club"), isBusy: isJoining) { Task { await join() } }
                }
            case "pending":
                joinLine(String(localized: "Your request is in. The club's owners will let you know."))
                ClubSecondaryButton(title: String(localized: "Withdraw request")) { Task { await leave() } }
            case "banned":
                joinLine(String(localized: "You can't join this club."))
            default:
                if club.isFull {
                    joinLine(String(localized: "This club is full."))
                } else if club.join_policy == "invite_only" {
                    joinLine(String(localized: "This club is invite only. Ask a member to invite you."))
                } else if club.join_policy == "request" {
                    joinLine(String(localized: "The owners approve each new member."))
                    ClubPrimaryButton(title: String(localized: "Ask to join"), isBusy: isJoining) { Task { await join() } }
                } else {
                    ClubPrimaryButton(title: String(localized: "Join club"), systemImage: "person.badge.plus", isBusy: isJoining) {
                        Task { await join() }
                    }
                }
            }
        }
        .clubCard()
    }

    private func joinLine(_ text: String) -> some View {
        Text(text)
            .madFont(size: 14, weight: .medium, design: .rounded)
            .foregroundColor(.white.opacity(0.75))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func aboutCard(_ club: RunClub) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let text = club.description, !text.isEmpty {
                Text(text)
                    .madFont(size: 15, weight: .medium, design: .rounded)
                    .foregroundColor(.white.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
            }
            fact(ClubCopy.styleIcon(club.style), ClubCopy.style(club.style), ClubCopy.styleDetail(club.style))
            fact("person.2.fill", String(localized: "What members get"),
                 String(localized: "A shared feed, a leaderboard and a daily roll call of who got their mile."))
            if !owners.isEmpty {
                fact("star.fill", String(localized: "Run by"),
                     owners.map(\.displayName).formatted(.list(type: .and)))
            }
        }
        .clubCard()
    }

    private func fact(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(MADTheme.Colors.madRed)
                .frame(width: 22)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .madFont(size: 14, weight: .bold, design: .rounded)
                    .foregroundColor(.white)
                Text(detail)
                    .madFont(size: 13, weight: .medium, design: .rounded)
                    .foregroundColor(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Menu

    @ToolbarContentBuilder private var toolbarMenu: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if let club = shown {
                Menu {
                    if let url = club.shareURL {
                        Button {
                            shareURL = ShareURL(url: url)
                        } label: { Label("Share club", systemImage: "square.and.arrow.up") }
                    }
                    if club.isMember {
                        if club.canInvite {
                            Button { showInvite = true } label: { Label("Invite friends", systemImage: "person.badge.plus") }
                        }
                        Button { showMembers = true } label: { Label("Members", systemImage: "person.2") }
                        Section("Notifications") {
                            Toggle(isOn: Binding(
                                get: { club.viewer?.post_alerts == true },
                                set: { value in Task { await setNotifications(postAlerts: value) } }
                            )) { Label("New post alerts", systemImage: "bell") }
                            Toggle(isOn: Binding(
                                get: { club.viewer?.muted == true },
                                set: { value in Task { await setNotifications(muted: value) } }
                            )) { Label("Mute this club", systemImage: "bell.slash") }
                        }
                        if club.isOwner {
                            Button { showEdit = true } label: { Label("Edit club", systemImage: "pencil") }
                        }
                    }
                    Section {
                        if !club.isOwner {
                            Button { showReport = true } label: { Label("Report club", systemImage: "flag") }
                        }
                        if club.isMember {
                            Button(role: .destructive) { confirmLeave = true } label: {
                                Label("Leave club", systemImage: "rectangle.portrait.and.arrow.right")
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 34, height: 34)
                        .accessibilityLabel("Club options")
                }
            }
        }
    }

    // MARK: - Actions

    private func openProfile(_ user: BackendUser) {
        guard user.user_id != currentUserId else { return }
        profileUser = user
    }

    private func load() async {
        do {
            let response = try await ClubService.club(id: clubId)
            club = response.club
            owners = response.owners ?? []
            loadFailure = nil
            store.apply(response.club)
        } catch {
            if club == nil { loadFailure = ClubFailure(error) }
        }
    }

    private func join() async {
        guard !isJoining else { return }
        isJoining = true
        defer { isJoining = false }
        do {
            let result = try await ClubService.join(clubId: clubId)
            if result.status == "active" { MADHaptics.success() }
            await load()
            await store.refresh()
        } catch {
            let refusal = ClubFailure(error)
            // The limit is what Plus raises: offer it rather than only refusing.
            if refusal.isJoinLimit && !(store.limits?.is_plus ?? plusStore.isPlus) {
                offerPlus = true
            } else {
                failure = refusal
            }
        }
    }

    /// Leaves, withdraws a request, or turns an invite down.
    private func leave() async {
        do {
            try await ClubService.leave(clubId: clubId)
            await load()
            await store.refresh()
        } catch {
            failure = ClubFailure(error)
        }
    }

    private func setNotifications(muted: Bool? = nil, postAlerts: Bool? = nil) async {
        do {
            let prefs = try await ClubService.setNotifications(clubId: clubId, muted: muted, postAlerts: postAlerts)
            guard var updated = shown else { return }
            updated.viewer?.muted = prefs.muted
            updated.viewer?.post_alerts = prefs.post_alerts
            club = updated
            store.apply(updated)
        } catch {
            failure = ClubFailure(error)
        }
    }

    /// The club as the viewer's list should see it once it has been closed.
    private func closed(_ club: RunClub) -> RunClub {
        var gone = club
        gone.viewer = nil
        return gone
    }
}
