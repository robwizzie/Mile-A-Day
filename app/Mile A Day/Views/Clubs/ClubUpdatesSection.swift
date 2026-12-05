import SwiftUI

/// What to report from a club's Updates.
struct ClubReportTarget: Identifiable {
    let clubId: String
    let messageId: String
    var replyId: String? = nil
    var id: String { replyId ?? messageId }
}

/// A club's Updates: what its owners announce, the polls they run, and what
/// members say back. Announcements and polls are for owners and admins; any
/// member can post a message (unless the club turned that off), reply and vote.
struct ClubUpdatesSection: View {
    let club: RunClub
    let reloadToken: Int
    let onOpenProfile: (ClubPerson) -> Void

    @State private var pinned: ClubMessage?
    @State private var messages: [ClubMessage] = []
    @State private var nextBefore: String?
    @State private var canPost = true
    @State private var canAnnounce = false
    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var isLoadingMore = false
    @State private var votingId: String?
    @State private var failure: ClubFailure?

    @State private var compose: ClubComposePreset?
    @State private var thread: ClubMessage?
    @State private var image: ClubImageItem?
    @State private var reporting: ClubReportTarget?
    @State private var deleting: ClubMessage?
    @State private var blocking: ClubMessage?

    var body: some View {
        LazyVStack(spacing: 12) {
            if canPost { composeEntry }
            if isLoading && messages.isEmpty && pinned == nil {
                ProgressView().tint(.white).padding(.top, 40)
            } else if loadFailed && messages.isEmpty && pinned == nil {
                ClubEmptyState(
                    systemImage: "wifi.exclamationmark",
                    title: String(localized: "Couldn't load updates"),
                    message: String(localized: "Pull down to try again.")
                )
            } else if messages.isEmpty && pinned == nil {
                ClubEmptyState(
                    systemImage: "bubble.left.and.bubble.right",
                    title: String(localized: "Nothing here yet"),
                    message: canAnnounce
                        ? String(localized: "Post where you're meeting, run a poll for the time, or just say hello.")
                        : String(localized: "Announcements, polls and messages from the club show up here.")
                )
            } else {
                if let pinned { card(pinned) }
                ForEach(messages.filter { $0.message_id != pinned?.message_id }) { message in
                    card(message)
                        .onAppear { if message.message_id == messages.last?.message_id { Task { await loadMore() } } }
                }
                if isLoadingMore { ProgressView().tint(.white).padding(.vertical, 12) }
            }
        }
        .task(id: reloadToken) { await load() }
        .sheet(item: $compose) { preset in
            ClubComposeView(club: club, preset: preset, canAnnounce: canAnnounce) { posted in
                messages.insert(posted, at: 0)
            }
        }
        .sheet(item: $thread) { message in
            ClubThreadView(
                club: club, message: message,
                onChanged: { replace($0) },
                onDeleted: { remove($0) },
                onBlocked: { Task { await load() } },
                onOpenProfile: onOpenProfile
            )
        }
        .fullScreenCover(item: $image) { ClubImageViewer(url: $0.url) }
        .sheet(item: $reporting) { target in
            ClubReportSheet(club: club, target: target) { remove(target.messageId) }
        }
        .confirmationDialog(
            deleting?.is_self == true ? "Delete this?" : "Remove this from the club?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { message in
            Button(message.is_self ? "Delete" : "Remove", role: .destructive) { Task { await delete(message) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its replies go with it. This can't be undone.")
        }
        .confirmationDialog(
            "Block \(blocking?.author.person.firstName ?? "")?",
            isPresented: Binding(get: { blocking != nil }, set: { if !$0 { blocking = nil } }),
            titleVisibility: .visible,
            presenting: blocking
        ) { message in
            Button("Block", role: .destructive) { Task { await block(message) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("You won't see each other's posts, messages or replies anywhere in Mile A Day.")
        }
        .clubFailureAlert($failure)
    }

    // MARK: Compose entry

    /// One tap to write; for owners and admins, one tap to the thing they
    /// most often need to say.
    private var composeEntry: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                MADHaptics.tap()
                compose = .message
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 15, weight: .semibold))
                        .accessibilityHidden(true)
                    Text("Write to the club")
                        .madFont(size: 15, weight: .semibold, design: .rounded)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    Image(systemName: "photo")
                        .font(.system(size: 15, weight: .semibold))
                        .accessibilityHidden(true)
                }
                .foregroundColor(.white.opacity(0.75))
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.07)))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Write a message, with or without a photo")

            if canAnnounce {
                ClubFlowLayout(spacing: 8) {
                    quick(String(localized: "Announcement"), "megaphone.fill", .announcement(nil))
                    quick(String(localized: "Poll"), "chart.bar.fill", .poll)
                    quick(String(localized: "Run cancelled"), "xmark.octagon.fill", .announcement("cancelled"))
                    quick(String(localized: "Run changed"), "arrow.triangle.2.circlepath", .announcement("changed"))
                }
            }
        }
        .clubCard()
    }

    private func quick(_ title: String, _ icon: String, _ preset: ClubComposePreset) -> some View {
        Button {
            MADHaptics.tap()
            compose = preset
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .bold))
                    .accessibilityHidden(true)
                Text(title)
                    .madFont(size: 13, weight: .semibold, design: .rounded, maxScale: 1.3)
                    .lineLimit(1)
            }
            .foregroundColor(.white.opacity(0.85))
            .padding(.horizontal, 11)
            .frame(minHeight: 34)
            .background(Capsule().fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    // MARK: Cards

    private func card(_ message: ClubMessage) -> some View {
        ClubMessageCard(
            message: message,
            isVoting: votingId == message.message_id,
            onVote: { ids in Task { await vote(message, ids) } },
            onAction: { action in handle(action, for: message) }
        )
    }

    private func handle(_ action: ClubMessageAction, for message: ClubMessage) {
        switch action {
        case .openThread: thread = message
        case .openAuthor: onOpenProfile(message.author.person)
        case .openImage: if let url = message.imageURL { image = ClubImageItem(url: url) }
        case .pin(let on): Task { await pin(message, on) }
        case .delete: deleting = message
        case .report: reporting = ClubReportTarget(clubId: club.club_id, messageId: message.message_id)
        case .block: blocking = message
        }
    }

    private func replace(_ message: ClubMessage) {
        if let index = messages.firstIndex(where: { $0.message_id == message.message_id }) { messages[index] = message }
        if pinned?.message_id == message.message_id { pinned = message.pinned ? message : nil }
    }

    private func remove(_ messageId: String) {
        messages.removeAll { $0.message_id == messageId }
        if pinned?.message_id == messageId { pinned = nil }
    }

    // MARK: Loading

    private func load() async {
        do {
            let page = try await ClubService.messages(clubId: club.club_id)
            pinned = page.pinned
            messages = page.items
            nextBefore = page.next_before
            canPost = page.can_post ?? true
            canAnnounce = page.can_announce ?? club.isStaff
            loadFailed = false
        } catch {
            loadFailed = true
        }
        isLoading = false
    }

    private func loadMore() async {
        guard let before = nextBefore, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        guard let page = try? await ClubService.messages(clubId: club.club_id, before: before) else { return }
        let known = Set(messages.map(\.message_id))
        messages.append(contentsOf: page.items.filter { !known.contains($0.message_id) })
        nextBefore = page.next_before
    }

    // MARK: Actions

    private func vote(_ message: ClubMessage, _ optionIds: [String]) async {
        guard votingId == nil else { return }
        votingId = message.message_id
        defer { votingId = nil }
        do {
            replace(try await ClubService.vote(clubId: club.club_id, messageId: message.message_id, optionIds: optionIds))
        } catch {
            failure = ClubFailure(error)
            await load()
        }
    }

    private func pin(_ message: ClubMessage, _ on: Bool) async {
        do {
            _ = try await ClubService.pinMessage(clubId: club.club_id, messageId: message.message_id, pinned: on)
            await load()
        } catch {
            failure = ClubFailure(error)
        }
    }

    private func delete(_ message: ClubMessage) async {
        do {
            try await ClubService.deleteMessage(clubId: club.club_id, messageId: message.message_id)
            remove(message.message_id)
        } catch {
            failure = ClubFailure(error)
        }
    }

    private func block(_ message: ClubMessage) async {
        do {
            try await BlockService.block(userId: message.author.user_id)
            messages.removeAll { $0.author.user_id == message.author.user_id }
            if pinned?.author.user_id == message.author.user_id { pinned = nil }
            await load()
        } catch {
            failure = ClubFailure(error)
        }
    }
}
