import SwiftUI

/// One update and its replies, with a box to reply at the bottom.
struct ClubThreadView: View {
    let club: RunClub
    let onChanged: (ClubMessage) -> Void
    let onDeleted: (String) -> Void
    let onBlocked: () -> Void
    let onOpenProfile: (ClubPerson) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var message: ClubMessage
    @State private var replies: [ClubReply] = []
    @State private var hasMore = false
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var isVoting = false
    @State private var draft = ""
    @State private var isSending = false
    @State private var failure: ClubFailure?
    @State private var image: ClubImageItem?
    @State private var reporting: ClubReportTarget?
    @State private var confirmDelete = false
    @State private var blockingUser: ClubPerson?
    @FocusState private var replyFocused: Bool

    init(
        club: RunClub, message: ClubMessage,
        onChanged: @escaping (ClubMessage) -> Void,
        onDeleted: @escaping (String) -> Void,
        onBlocked: @escaping () -> Void,
        onOpenProfile: @escaping (ClubPerson) -> Void
    ) {
        self.club = club
        self.onChanged = onChanged
        self.onDeleted = onDeleted
        self.onBlocked = onBlocked
        self.onOpenProfile = onOpenProfile
        _message = State(initialValue: message)
    }

    private var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private static let replyMax = 500

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ClubMessageCard(
                            message: message,
                            showsFooter: false,
                            isVoting: isVoting,
                            onVote: { ids in Task { await vote(ids) } },
                            onAction: handle
                        )
                        if isLoading {
                            ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 20)
                        } else if replies.isEmpty {
                            Text("No replies yet. Be the first.")
                                .madFont(size: 14, weight: .medium, design: .rounded)
                                .foregroundColor(.white.opacity(0.55))
                                .frame(maxWidth: .infinity)
                                .padding(.top, 16)
                        } else {
                            ForEach(replies) { reply in
                                replyRow(reply).id(reply.reply_id)
                            }
                            if hasMore {
                                Button { Task { await loadMore() } } label: {
                                    Text(isLoadingMore ? String(localized: "Loading…") : String(localized: "Show more replies"))
                                        .madFont(size: 14, weight: .semibold, design: .rounded)
                                        .foregroundColor(.white.opacity(0.8))
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                }
                                .buttonStyle(.plain)
                                .disabled(isLoadingMore)
                            }
                        }
                    }
                    .padding(.horizontal, MADTheme.Spacing.md)
                    .padding(.top, MADTheme.Spacing.sm)
                    .padding(.bottom, 20)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: replies.last?.reply_id) { _, last in
                    guard let last, !isLoadingMore else { return }
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            .safeAreaInset(edge: .bottom) { replyBar }
            .background(MADTheme.Colors.appBackgroundGradient.ignoresSafeArea())
            .navigationTitle("Replies")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
            }
            .task { await load() }
            .fullScreenCover(item: $image) { ClubImageViewer(url: $0.url) }
            .sheet(item: $reporting) { target in
                ClubReportSheet(club: club, target: target) {
                    if let replyId = target.replyId {
                        removeReply(replyId)
                    } else {
                        onDeleted(message.message_id)
                        dismiss()
                    }
                }
            }
            .confirmationDialog(
                message.is_self ? "Delete this?" : "Remove this from the club?",
                isPresented: $confirmDelete, titleVisibility: .visible
            ) {
                Button(message.is_self ? "Delete" : "Remove", role: .destructive) { Task { await deleteMessage() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Its replies go with it. This can't be undone.")
            }
            .confirmationDialog(
                "Block \(blockingUser?.firstName ?? "")?",
                isPresented: Binding(get: { blockingUser != nil }, set: { if !$0 { blockingUser = nil } }),
                titleVisibility: .visible,
                presenting: blockingUser
            ) { person in
                Button("Block", role: .destructive) { Task { await block(person) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("You won't see each other's posts, messages or replies anywhere in Mile A Day.")
            }
            .clubFailureAlert($failure)
        }
        .preferredColorScheme(.dark)
        .madTypeCap(.madCardCap)
    }

    // MARK: Replies

    private func replyRow(_ reply: ClubReply) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button { open(reply.author.person) } label: {
                AvatarView(name: reply.author.person.displayName, imageURL: reply.author.profile_image_url, size: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(reply.author.person.displayName)'s profile")
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(reply.author.person.displayName)
                        .madFont(size: 14, weight: .semibold, design: .rounded)
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(RelativeTime.short(from: reply.created_at))
                        .madFont(size: 12, weight: .medium, design: .rounded)
                        .foregroundColor(.white.opacity(0.5))
                        .lineLimit(1)
                        .fixedSize()
                }
                Text(reply.content)
                    .madFont(size: 15, weight: .regular, design: .rounded)
                    .foregroundColor(.white.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 4)
            Menu {
                if !reply.is_self {
                    Button {
                        reporting = ClubReportTarget(clubId: club.club_id, messageId: message.message_id, replyId: reply.reply_id)
                    } label: { Label("Report", systemImage: "flag") }
                    Button(role: .destructive) { blockingUser = reply.author.person } label: {
                        Label("Block \(reply.author.person.firstName)", systemImage: "hand.raised")
                    }
                }
                if reply.can_delete {
                    Button(role: .destructive) { Task { await delete(reply) } } label: {
                        Label(reply.is_self ? String(localized: "Delete") : String(localized: "Remove from club"),
                              systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white.opacity(0.5))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
                    .accessibilityLabel("More")
            }
        }
        .padding(.horizontal, 4)
    }

    private var replyBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Reply…", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .focused($replyFocused)
                .foregroundColor(.white)
                .tint(MADTheme.Colors.madRed)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.08)))
                .onChange(of: draft) { _, value in
                    if value.count > Self.replyMax { draft = String(value.prefix(Self.replyMax)) }
                }
            Button {
                Task { await send() }
            } label: {
                Group {
                    if isSending {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(.white)
                    }
                }
                .frame(width: 40, height: 40)
                .background(Circle().fill(trimmedDraft.isEmpty ? Color.white.opacity(0.12) : MADTheme.Colors.madRed))
                .accessibilityLabel("Send reply")
            }
            .buttonStyle(.plain)
            .disabled(trimmedDraft.isEmpty || isSending)
        }
        .padding(.horizontal, MADTheme.Spacing.md)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.92).ignoresSafeArea(edges: .bottom))
    }

    // MARK: Message actions

    private func handle(_ action: ClubMessageAction) {
        switch action {
        case .openThread: replyFocused = true
        case .openAuthor: open(message.author.person)
        case .openImage: if let url = message.imageURL { image = ClubImageItem(url: url) }
        case .pin(let on): Task { await pin(on) }
        case .delete: confirmDelete = true
        case .report: reporting = ClubReportTarget(clubId: club.club_id, messageId: message.message_id)
        case .block: blockingUser = message.author.person
        }
    }

    private func open(_ person: ClubPerson) {
        dismiss()
        onOpenProfile(person)
    }

    private func removeReply(_ replyId: String) {
        guard replies.contains(where: { $0.reply_id == replyId }) else { return }
        replies.removeAll { $0.reply_id == replyId }
        message.reply_count = max(0, message.reply_count - 1)
        onChanged(message)
    }

    // MARK: Network

    private func load() async {
        do {
            let page = try await ClubService.replies(clubId: club.club_id, messageId: message.message_id)
            message = page.message
            replies = page.replies
            hasMore = page.has_more
            onChanged(page.message)
        } catch {
            let refusal = ClubFailure(error)
            if refusal.code == "message_not_found" {
                onDeleted(message.message_id)
                dismiss()
                return
            }
            failure = refusal
        }
        isLoading = false
    }

    private func loadMore() async {
        guard !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        guard let page = try? await ClubService.replies(
            clubId: club.club_id, messageId: message.message_id, offset: replies.count) else { return }
        let known = Set(replies.map(\.reply_id))
        replies.append(contentsOf: page.replies.filter { !known.contains($0.reply_id) })
        hasMore = page.has_more
    }

    private func send() async {
        let text = trimmedDraft
        guard !text.isEmpty, !isSending else { return }
        isSending = true
        defer { isSending = false }
        do {
            let reply = try await ClubService.addReply(clubId: club.club_id, messageId: message.message_id, content: text)
            draft = ""
            replies.append(reply)
            message.reply_count += 1
            onChanged(message)
            MADHaptics.success()
        } catch {
            failure = ClubFailure(error)
        }
    }

    private func delete(_ reply: ClubReply) async {
        do {
            try await ClubService.deleteReply(clubId: club.club_id, messageId: message.message_id, replyId: reply.reply_id)
            removeReply(reply.reply_id)
        } catch {
            failure = ClubFailure(error)
        }
    }

    private func vote(_ optionIds: [String]) async {
        guard !isVoting else { return }
        isVoting = true
        defer { isVoting = false }
        do {
            message = try await ClubService.vote(clubId: club.club_id, messageId: message.message_id, optionIds: optionIds)
            onChanged(message)
        } catch {
            failure = ClubFailure(error)
        }
    }

    private func pin(_ on: Bool) async {
        do {
            message = try await ClubService.pinMessage(clubId: club.club_id, messageId: message.message_id, pinned: on)
            onBlocked() // a pin moves other messages too: reload the list
        } catch {
            failure = ClubFailure(error)
        }
    }

    private func deleteMessage() async {
        do {
            try await ClubService.deleteMessage(clubId: club.club_id, messageId: message.message_id)
            onDeleted(message.message_id)
            dismiss()
        } catch {
            failure = ClubFailure(error)
        }
    }

    private func block(_ person: ClubPerson) async {
        do {
            try await BlockService.block(userId: person.user_id)
            onBlocked()
            if person.user_id == message.author.user_id {
                dismiss()
            } else {
                await load()
            }
        } catch {
            failure = ClubFailure(error)
        }
    }
}
