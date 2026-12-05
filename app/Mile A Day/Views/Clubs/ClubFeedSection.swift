import SwiftUI

/// A club's feed: posts its members shared into it, newest share first. The
/// cards are the friends feed's own (`PostCardView`), so a post looks and
/// behaves the same in both places. Drawn inside the club page's scroll view.
struct ClubFeedSection: View {
    let club: RunClub
    /// Bumped by the club page to reload (pull to refresh, a post shared).
    let reloadToken: Int
    let onShare: () -> Void

    @State private var feed: [FeedEntry] = []
    @State private var nextBefore: String?
    @State private var isLoading = true
    @State private var failed = false
    @State private var isLoadingMore = false

    @State private var hypingIds: Set<String> = []
    @State private var hypesRemaining: Int?
    @State private var hypesUnlimited = false
    @State private var commentsPost: PostItem?
    @State private var reportingPost: PostItem?
    @State private var profileUser: BackendUser?
    @State private var hypersContext: HypersListContext?
    @State private var sharingURL: ShareURL?
    @State private var deleting: FeedEntry?
    @State private var removing: FeedEntry?
    @State private var failure: ClubFailure?
    @State private var outOfHypes = false
    @StateObject private var friendService = FriendService()

    private var currentUserId: String? { UserDefaults.standard.string(forKey: "backendUserId") }
    private var isOutOfHypes: Bool { !hypesUnlimited && hypesRemaining == 0 }

    var body: some View {
        // A stack, not a Group: the sheets and the load task below must attach once.
        LazyVStack(spacing: 12) {
            shareRow
            if isLoading && feed.isEmpty {
                ProgressView().tint(.white).padding(.top, 30)
            } else if failed && feed.isEmpty {
                ClubEmptyState(
                    systemImage: "wifi.exclamationmark",
                    title: String(localized: "Couldn't load the feed"),
                    message: String(localized: "Pull down to try again.")
                )
            } else if feed.isEmpty {
                ClubEmptyState(
                    systemImage: "photo.on.rectangle.angled",
                    title: String(localized: "Nothing here yet"),
                    message: String(localized: "Share one of your posts to get the club going.")
                )
            } else {
                ForEach(feed) { entry in
                    VStack(spacing: 6) {
                        card(for: entry)
                        if canRemove(entry) { removeRow(entry) }
                    }
                    .task {
                        if entry.id == feed.last?.id { await loadMore() }
                    }
                }
                if isLoadingMore { ProgressView().tint(.white).padding(.vertical, 12) }
            }
        }
        .task(id: reloadToken) { await reload() }
        .sheet(item: $commentsPost) { post in
            CommentsSheet(post: post, canModerate: post.is_self) { newCount in
                if let index = feed.firstIndex(where: { $0.isPost && $0.entryId == post.post_id }) {
                    feed[index].comment_count = newCount
                }
            }
        }
        .sheet(item: $reportingPost) { post in
            ReportPostSheet(postId: post.post_id) { reportingPost = nil }
        }
        .sheet(item: $profileUser) { user in
            NavigationStack { UserProfileDetailView(user: user, friendService: friendService) }
        }
        .sheet(item: $hypersContext) { context in
            HypersListSheet(context: context)
        }
        .sheet(item: $sharingURL) { ShareLinkSheet(url: $0.url) }
        .confirmationDialog(
            "Delete this post?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete post", role: .destructive) {
                if let entry = deleting { Task { await delete(entry) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It comes off your feed and every club it's in.")
        }
        .confirmationDialog(
            "Remove this post from the club?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove from club", role: .destructive) {
                if let entry = removing { Task { await remove(entry) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(removing?.is_self == true
                 ? "It stays on your own feed."
                 : "It stays on their own feed. They won't be able to share it here again.")
        }
        .alert("You're out of hypes for today", isPresented: $outOfHypes) {
            Button("OK", role: .cancel) {}
        }
        .clubFailureAlert($failure)
    }

    private var shareRow: some View {
        Button {
            MADHaptics.tap()
            onShare()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "square.and.arrow.up.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(MADTheme.Colors.madRed)
                    .accessibilityHidden(true)
                Text("Share a post with the club")
                    .madFont(size: 15, weight: .semibold, design: .rounded)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white.opacity(0.3))
                    .accessibilityHidden(true)
            }
            .clubCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func card(for entry: FeedEntry) -> some View {
        let openProfile: () -> Void = {
            guard entry.user_id != currentUserId else { return }
            profileUser = BackendUser(
                user_id: entry.user_id, username: entry.username, email: nil,
                first_name: entry.first_name, last_name: entry.last_name, bio: nil,
                profile_image_url: entry.profile_image_url, apple_id: nil, auth_provider: nil, role: nil
            )
        }
        let openHypers = {
            hypersContext = HypersListContext(
                contextType: entry.isPost ? "post" : "mile", contextId: entry.entryId, targetUserId: entry.user_id)
        }
        if entry.isPost, let post = entry.asPostItem() {
            PostCardView(
                post: post,
                storyPhotoURL: entry.storyPhotoURL,
                isHyping: hypingIds.contains(entry.id),
                isOutOfHypes: isOutOfHypes,
                onHype: { Task { await hype(entry) } },
                onReport: { reportingPost = post },
                onBlock: { Task { await block(entry) } },
                onDelete: { deleting = entry },
                onTapAuthor: openProfile,
                onTapCrewMember: { member in
                    guard member.user_id != currentUserId else { return }
                    profileUser = BackendUser(
                        user_id: member.user_id, username: member.username, email: nil,
                        first_name: member.first_name, last_name: member.last_name, bio: nil,
                        profile_image_url: member.profile_image_url, apple_id: nil, auth_provider: nil, role: nil
                    )
                },
                onTapHypeCount: openHypers,
                onOpenComments: { commentsPost = post },
                onShare: { sharingURL = ShareURL(url: PostShareLink.url(for: post.post_id)) }
            )
        } else {
            ActivityCardView(
                entry: entry,
                isHyping: hypingIds.contains(entry.id),
                isOutOfHypes: isOutOfHypes,
                onHype: { Task { await hype(entry) } },
                onTapAuthor: openProfile,
                onTapHypeCount: openHypers,
                onBlock: entry.is_self ? nil : { Task { await block(entry) } }
            )
        }
    }

    /// The author takes their own post out; owners and admins take anyone's.
    private func canRemove(_ entry: FeedEntry) -> Bool {
        entry.isPost && (entry.is_self || club.isStaff)
    }

    private func removeRow(_ entry: FeedEntry) -> some View {
        Button {
            MADHaptics.tap()
            removing = entry
        } label: {
            Text("Remove from club")
                .madFont(size: 12, weight: .semibold, design: .rounded, maxScale: 1.3)
                .foregroundColor(.white.opacity(0.55))
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Loading

    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await ClubService.feed(clubId: club.club_id)
            feed = page.items
            nextBefore = page.next_before
            failed = false
        } catch {
            failed = true
        }
        if let status = try? await HypeService.status() {
            hypesRemaining = status.hypes_remaining
            hypesUnlimited = status.unlimited ?? false
        }
    }

    private func loadMore() async {
        guard let cursor = nextBefore, !isLoadingMore, !isLoading else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        guard let page = try? await ClubService.feed(clubId: club.club_id, before: cursor) else { return }
        let known = Set(feed.map(\.id))
        feed.append(contentsOf: page.items.filter { !known.contains($0.id) })
        nextBefore = page.next_before
    }

    // MARK: - Actions

    private func update(_ id: String, _ mutate: (inout FeedEntry) -> Void) {
        guard let index = feed.firstIndex(where: { $0.id == id }) else { return }
        mutate(&feed[index])
    }

    /// Optimistic, like the friends feed: the card flips at once and only a
    /// refusal walks it back.
    private func hype(_ entry: FeedEntry) async {
        guard !hypingIds.contains(entry.id) else { return }
        let context = HypeContext(
            contextType: entry.isPost ? "post" : "mile",
            contextId: entry.entryId,
            contextLabel: entry.caption ?? entry.displayName
        )
        let wasHyped = entry.is_hyped
        hypingIds.insert(entry.id)
        defer { hypingIds.remove(entry.id) }
        let set: (Bool) -> Void = { hyped in
            update(entry.id) { e in
                guard e.is_hyped != hyped else { return }
                e.is_hyped = hyped
                e.hype_count = max(0, (e.hype_count ?? 0) + (hyped ? 1 : -1))
            }
        }
        set(!wasHyped)
        do {
            let response = wasHyped
                ? try await HypeService.removeHype(targetUserId: entry.user_id, context: context)
                : try await HypeService.sendHype(targetUserId: entry.user_id, context: context)
            hypesRemaining = response.hypes_remaining
            hypesUnlimited = response.unlimited ?? hypesUnlimited
            if wasHyped { MADHaptics.tap() } else { MADHaptics.success() }
        } catch APIError.rateLimited {
            set(wasHyped)
            hypesRemaining = 0
            MADHaptics.warning()
            outOfHypes = true
        } catch APIError.conflict {
            // Already hyped on the server: what the card shows is true.
        } catch {
            set(wasHyped)
        }
    }

    private func block(_ entry: FeedEntry) async {
        do {
            try await BlockService.block(userId: entry.user_id)
            feed.removeAll { $0.user_id == entry.user_id }
        } catch {
            failure = ClubFailure(error)
        }
    }

    private func delete(_ entry: FeedEntry) async {
        do {
            try await PostService.deletePost(postId: entry.entryId)
            feed.removeAll { $0.id == entry.id }
            if let workoutId = entry.workout_id { PostedWorkoutRegistry.clear(workoutId) }
        } catch {
            failure = ClubFailure(error)
        }
    }

    private func remove(_ entry: FeedEntry) async {
        do {
            try await ClubService.removePost(clubId: club.club_id, postId: entry.entryId)
            feed.removeAll { $0.id == entry.id }
        } catch {
            failure = ClubFailure(error)
        }
    }
}
