import SwiftUI

/// Who is in the club. Owners and admins also see who is waiting, who has
/// been invited and who is banned, and can act on each person.
struct ClubMembersView: View {
    let club: RunClub
    @ObservedObject var friendService: FriendService
    /// Called after a change that alters the club itself (the member count,
    /// the viewer's own role).
    let onChanged: () async -> Void

    @State private var members: [ClubPerson] = []
    @State private var hasMore = false
    @State private var requests: ClubRequestsResponse?
    @State private var isLoading = true
    @State private var failed = false
    @State private var busyUserId: String?
    @State private var failure: ClubFailure?
    @State private var pending: PendingAction?
    @State private var profileUser: BackendUser?
    @State private var showInvite = false
    /// The viewer's role, kept current here: stepping down changes it.
    @State private var myRole: String?

    private struct PendingAction: Identifiable {
        let person: ClubPerson
        let action: String
        var id: String { "\(person.user_id)-\(action)" }
    }

    private static let pageSize = 50
    private var role: String { myRole ?? club.viewer?.role ?? "member" }
    private var isOwner: Bool { role == "owner" }
    private var isStaff: Bool { role == "owner" || role == "admin" }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if isLoading && members.isEmpty {
                    ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 60)
                } else if failed && members.isEmpty {
                    ClubEmptyState(
                        systemImage: "wifi.exclamationmark",
                        title: String(localized: "Couldn't load members"),
                        message: String(localized: "Pull down to try again.")
                    )
                } else {
                    if let waiting = requests?.requests, !waiting.isEmpty {
                        ClubSectionLabel(title: String(localized: "Asked to join"))
                        group(waiting) { person in
                            HStack(spacing: 8) {
                                smallButton(String(localized: "Decline"), filled: false) {
                                    Task { await act(person, "decline") }
                                }
                                smallButton(String(localized: "Approve"), filled: true) {
                                    Task { await act(person, "approve") }
                                }
                            }
                        }
                    }

                    ClubSectionLabel(title: String(localized: "Members"))
                    group(members) { person in
                        memberMenu(person)
                    }
                    if hasMore {
                        ProgressView().tint(.white).frame(maxWidth: .infinity)
                            .task { await loadMore() }
                    }

                    if let invited = requests?.invited, !invited.isEmpty {
                        ClubSectionLabel(title: String(localized: "Invited"))
                        group(invited) { _ in EmptyView() }
                    }
                    if let banned = requests?.banned, !banned.isEmpty {
                        ClubSectionLabel(title: String(localized: "Banned"))
                        group(banned) { person in
                            smallButton(String(localized: "Unban"), filled: false) {
                                Task { await act(person, "unban") }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, MADTheme.Spacing.md)
            .padding(.top, MADTheme.Spacing.sm)
            .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .background(MADTheme.Colors.appBackgroundGradient.ignoresSafeArea())
        .navigationTitle("Members")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if club.canInvite {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showInvite = true } label: {
                        Image(systemName: "person.badge.plus")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .accessibilityLabel("Invite friends")
                    }
                }
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $showInvite, onDismiss: { Task { await load() } }) {
            ClubInviteView(club: club, friendService: friendService)
        }
        .sheet(item: $profileUser) { user in
            NavigationStack { UserProfileDetailView(user: user, friendService: friendService) }
        }
        .confirmationDialog(
            pending.map(confirmTitle) ?? "",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible,
            presenting: pending
        ) { item in
            Button(confirmButton(item.action), role: .destructive) {
                Task { await act(item.person, item.action) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(confirmMessage(item.action))
        }
        .clubFailureAlert($failure)
    }

    // MARK: - Rows

    private func group<Trailing: View>(
        _ people: [ClubPerson], @ViewBuilder trailing: @escaping (ClubPerson) -> Trailing
    ) -> some View {
        VStack(spacing: 0) {
            ForEach(people) { person in
                HStack(spacing: 8) {
                    Button {
                        if person.is_current_user != true { profileUser = person.asBackendUser }
                    } label: {
                        ClubPersonRow(person: person, subtitle: subtitle(person)) { EmptyView() }
                    }
                    .buttonStyle(.plain)
                    if busyUserId == person.user_id {
                        ProgressView().tint(.white)
                    } else {
                        trailing(person)
                    }
                }
                if person.id != people.last?.id {
                    Divider().overlay(Color.white.opacity(0.06))
                }
            }
        }
        .padding(.horizontal, DashboardCardSurface.padding)
        .padding(.vertical, 4)
        .background(DashboardCardSurface(style: .fun))
    }

    private func subtitle(_ person: ClubPerson) -> String? {
        var parts: [String] = []
        if person.is_current_user == true { parts.append(String(localized: "You")) }
        if let role = ClubCopy.role(person.role) { parts.append(role) }
        if person.is_friend == true { parts.append(String(localized: "Friend")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func smallButton(_ title: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            MADHaptics.tap()
            action()
        } label: {
            Text(title)
                .madFont(size: 13, weight: .bold, design: .rounded, maxScale: 1.3)
                .lineLimit(1)
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .background(Capsule().fill(filled ? MADTheme.Colors.madRed : Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
    }

    /// What the viewer may do to this person. The server decides in the end;
    /// this only avoids offering what it would refuse.
    private func actions(for person: ClubPerson) -> [(action: String, title: String, icon: String, destructive: Bool)] {
        let target = person.role ?? "member"
        if person.is_current_user == true {
            return isOwner
                ? [("step_down", String(localized: "Step down as owner"), "arrow.down.circle", false)]
                : []
        }
        var list: [(String, String, String, Bool)] = []
        if isOwner {
            switch target {
            case "member":
                list.append(("make_admin", String(localized: "Make admin"), "person.badge.shield.checkmark", false))
                list.append(("make_owner", String(localized: "Make owner"), "star", false))
            case "admin":
                list.append(("make_owner", String(localized: "Make owner"), "star", false))
                list.append(("remove_admin", String(localized: "Remove as admin"), "person.badge.minus", false))
            default:
                list.append(("remove_owner", String(localized: "Remove as owner"), "star.slash", false))
            }
        }
        let mayRemove = isOwner ? target != "owner" : (role == "admin" && target == "member")
        if mayRemove {
            list.append(("remove", String(localized: "Remove from club"), "person.fill.xmark", true))
            list.append(("ban", String(localized: "Ban from club"), "hand.raised", true))
        }
        return list
    }

    @ViewBuilder private func memberMenu(_ person: ClubPerson) -> some View {
        let options = actions(for: person)
        if !options.isEmpty {
            Menu {
                ForEach(options, id: \.action) { option in
                    Button(role: option.destructive ? .destructive : nil) {
                        if option.destructive || option.action == "step_down" || option.action == "remove_owner" {
                            pending = PendingAction(person: person, action: option.action)
                        } else {
                            Task { await act(person, option.action) }
                        }
                    } label: {
                        Label(option.title, systemImage: option.icon)
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white.opacity(0.6))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Options for \(person.displayName)")
            }
        }
    }

    private func confirmTitle(_ item: PendingAction) -> String {
        switch item.action {
        case "remove": return String(localized: "Remove \(item.person.firstName) from the club?")
        case "ban": return String(localized: "Ban \(item.person.firstName) from the club?")
        case "remove_owner": return String(localized: "Remove \(item.person.firstName) as an owner?")
        default: return String(localized: "Step down as an owner?")
        }
    }

    private func confirmButton(_ action: String) -> String {
        switch action {
        case "remove": return String(localized: "Remove")
        case "ban": return String(localized: "Ban")
        case "remove_owner": return String(localized: "Remove as owner")
        default: return String(localized: "Step down")
        }
    }

    private func confirmMessage(_ action: String) -> String {
        switch action {
        case "remove": return String(localized: "Their posts come out of the club's feed. They can join again.")
        case "ban": return String(localized: "Their posts come out of the club's feed and they can't come back unless you unban them.")
        case "remove_owner": return String(localized: "They stay in the club as an admin.")
        default: return String(localized: "You stay in the club as an admin.")
        }
    }

    // MARK: - Loading and actions

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await ClubService.members(clubId: club.club_id, limit: Self.pageSize, offset: 0)
            members = page.members
            hasMore = page.has_more
            failed = false
            if let me = page.members.first(where: { $0.is_current_user == true }) { myRole = me.role }
        } catch {
            failed = true
        }
        requests = isStaff ? try? await ClubService.requests(clubId: club.club_id) : nil
    }

    private func loadMore() async {
        guard hasMore else { return }
        guard let page = try? await ClubService.members(
            clubId: club.club_id, limit: Self.pageSize, offset: members.count)
        else { return }
        let known = Set(members.map(\.user_id))
        members.append(contentsOf: page.members.filter { !known.contains($0.user_id) })
        hasMore = page.has_more
    }

    private func act(_ person: ClubPerson, _ action: String) async {
        guard busyUserId == nil else { return }
        busyUserId = person.user_id
        defer { busyUserId = nil }
        do {
            try await ClubService.updateMember(clubId: club.club_id, userId: person.user_id, action: action)
            MADHaptics.success()
            await load()
            await onChanged()
        } catch {
            failure = ClubFailure(error)
        }
    }
}

// MARK: - Invite

/// Invite friends to the club. Friends only: a club never reaches into
/// someone's notifications who doesn't know the person inviting them.
struct ClubInviteView: View {
    let club: RunClub
    @ObservedObject var friendService: FriendService

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var isLoading = true
    @State private var invited: Set<String> = []
    @State private var joined: Set<String> = []
    @State private var busyUserId: String?
    @State private var failure: ClubFailure?

    private var friends: [BackendUser] {
        let all = friendService.friends.sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return all }
        return all.filter {
            $0.displayName.lowercased().contains(query) || ($0.username ?? "").lowercased().contains(query)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    if let url = club.shareURL {
                        ShareLink(item: url, message: Text("Join \(club.name) on Mile A Day.")) {
                            HStack(spacing: 10) {
                                Image(systemName: "link")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(MADTheme.Colors.madRed)
                                    .accessibilityHidden(true)
                                Text("Share the club's link")
                                    .madFont(size: 15, weight: .semibold, design: .rounded)
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                Spacer(minLength: 4)
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.white.opacity(0.4))
                                    .accessibilityHidden(true)
                            }
                            .clubCard()
                        }
                        .buttonStyle(.plain)
                    }

                    if isLoading && friendService.friends.isEmpty {
                        ProgressView().tint(.white).padding(.top, 40)
                    } else if friendService.friends.isEmpty {
                        ClubEmptyState(
                            systemImage: "person.2.fill",
                            title: String(localized: "No friends to invite yet"),
                            message: String(localized: "Add friends first, or share the club's link.")
                        )
                    } else {
                        searchField
                        VStack(spacing: 0) {
                            ForEach(friends) { friend in
                                friendRow(friend)
                                if friend.id != friends.last?.id {
                                    Divider().overlay(Color.white.opacity(0.06))
                                }
                            }
                        }
                        .padding(.horizontal, DashboardCardSurface.padding)
                        .padding(.vertical, 4)
                        .background(DashboardCardSurface(style: .fun))
                    }
                }
                .padding(.horizontal, MADTheme.Spacing.md)
                .padding(.top, MADTheme.Spacing.sm)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .background(MADTheme.Colors.appBackgroundGradient.ignoresSafeArea())
            .navigationTitle("Invite friends")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
            }
            .task {
                try? await friendService.loadFriends()
                isLoading = false
            }
            .clubFailureAlert($failure)
        }
        .preferredColorScheme(.dark)
        .madTypeCap(.madCardCap)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white.opacity(0.5))
                .accessibilityHidden(true)
            TextField("", text: $search, prompt: Text("Search friends").foregroundColor(.white.opacity(0.4)))
                .madFont(size: 16, weight: .medium, design: .rounded)
                .foregroundColor(.white)
                .autocorrectionDisabled()
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.07)))
    }

    private func friendRow(_ friend: BackendUser) -> some View {
        HStack(spacing: 12) {
            AvatarView(name: friend.displayName, imageURL: friend.profile_image_url, size: 42)
            Text(friend.displayName)
                .madFont(size: 15, weight: .semibold, design: .rounded)
                .foregroundColor(.white)
                .madNameLines()
            Spacer(minLength: 6)
            if busyUserId == friend.user_id {
                ProgressView().tint(.white)
            } else if joined.contains(friend.user_id) {
                status(String(localized: "Member"))
            } else if invited.contains(friend.user_id) {
                status(String(localized: "Invited"))
            } else {
                Button {
                    MADHaptics.tap()
                    Task { await invite(friend) }
                } label: {
                    Text("Invite")
                        .madFont(size: 13, weight: .bold, design: .rounded, maxScale: 1.3)
                        .lineLimit(1)
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 34)
                        .background(Capsule().fill(MADTheme.Colors.madRed))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 8)
    }

    private func status(_ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .bold))
                .accessibilityHidden(true)
            Text(text)
                .madFont(size: 13, weight: .semibold, design: .rounded, maxScale: 1.3)
                .lineLimit(1)
        }
        .foregroundColor(.white.opacity(0.6))
    }

    private func invite(_ friend: BackendUser) async {
        guard busyUserId == nil else { return }
        busyUserId = friend.user_id
        defer { busyUserId = nil }
        do {
            let result = try await ClubService.invite(clubId: club.club_id, userId: friend.user_id)
            if result.status == "active" { joined.insert(friend.user_id) } else { invited.insert(friend.user_id) }
            MADHaptics.success()
        } catch {
            let refusal = ClubFailure(error)
            if refusal.code == "already_member" {
                joined.insert(friend.user_id)
            } else {
                failure = refusal
            }
        }
    }
}
