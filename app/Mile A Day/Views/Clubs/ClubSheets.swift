import SwiftUI

/// Report a club, or one message or reply in its Updates (App Store Guideline
/// 1.2). Reasons mirror the backend's `REPORT_REASONS`, the same list a post
/// report uses.
struct ClubReportSheet: View {
    let club: RunClub
    /// nil = the club itself.
    var target: ClubReportTarget? = nil
    /// Called once a message or reply report went through: the server stops
    /// showing it to the reporter, so the host takes it off screen too.
    var onReported: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var reason = "spam"
    @State private var details = ""
    @State private var submitting = false
    @State private var submitted = false
    @State private var failure: ClubFailure?

    private let reasons: [(key: String, label: String, icon: String)] = [
        ("spam", String(localized: "Spam or misleading"), "exclamationmark.bubble"),
        ("nudity", String(localized: "Nudity or sexual content"), "eye.slash"),
        ("harassment", String(localized: "Harassment or bullying"), "person.fill.xmark"),
        ("violence", String(localized: "Violence or threats"), "exclamationmark.triangle"),
        ("other", String(localized: "Something else"), "ellipsis.circle"),
    ]

    var body: some View {
        NavigationStack {
            Form {
                if submitted {
                    Section {
                        Label(target == nil
                              ? String(localized: "Thanks. Our team will review this club within 24 hours.")
                              : String(localized: "Thanks. Our team will review this within 24 hours. You won't see it again."),
                              systemImage: "checkmark.seal.fill")
                            .foregroundColor(MADTheme.Colors.success)
                    }
                } else {
                    Section(target == nil ? String(localized: "Why are you reporting this club?") : String(localized: "Why are you reporting this?")) {
                        ForEach(reasons, id: \.key) { item in
                            Button { reason = item.key } label: {
                                HStack {
                                    Label(item.label, systemImage: item.icon).foregroundColor(.primary)
                                    Spacer()
                                    if reason == item.key {
                                        Image(systemName: "checkmark")
                                            .foregroundColor(MADTheme.Colors.madRed)
                                            .accessibilityHidden(true)
                                    }
                                }
                            }
                            .accessibilityAddTraits(reason == item.key ? .isSelected : [])
                        }
                    }
                    Section("Anything else we should know? (optional)") {
                        TextField("Details", text: $details, axis: .vertical).lineLimit(3...6)
                    }
                    if target == nil {
                        Section {
                            Text("To report one post, message or person, use the menu on it.")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .navigationTitle(target == nil ? String(localized: "Report club") : String(localized: "Report"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(submitted ? "Done" : "Cancel") { dismiss() }
                }
                if !submitted {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Send") { Task { await submit() } }
                            .fontWeight(.semibold)
                            .disabled(submitting)
                    }
                }
            }
            .clubFailureAlert($failure)
        }
    }

    private func submit() async {
        submitting = true
        defer { submitting = false }
        do {
            let note = details.trimmingCharacters(in: .whitespacesAndNewlines)
            if let target {
                try await ClubService.reportMessage(
                    clubId: target.clubId, messageId: target.messageId, replyId: target.replyId,
                    reason: reason, details: note)
                onReported()
            } else {
                try await ClubService.report(clubId: club.club_id, reason: reason, details: note)
            }
            submitted = true
        } catch {
            failure = ClubFailure(error)
        }
    }
}

/// Pick one of your own posts to share with the club. A share adds the club's
/// members to who can see that post; it stays on your own feed as it was.
struct ClubSharePostSheet: View {
    let club: RunClub
    let onChanged: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var posts: [PostItem] = []
    @State private var shared: Set<String> = []
    @State private var removedByClub: Set<String> = []
    @State private var isLoading = true
    @State private var failed = false
    @State private var busyPostId: String?
    @State private var failure: ClubFailure?
    @State private var didChange = false

    private static let shownPosts = 12

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    Text("Members of \(club.name) will see the posts you share here, including members who aren't your friends.")
                        .madFont(size: 13, weight: .medium, design: .rounded)
                        .foregroundColor(.white.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if isLoading {
                        ProgressView().tint(.white).padding(.top, 40)
                    } else if failed {
                        ClubEmptyState(
                            systemImage: "wifi.exclamationmark",
                            title: String(localized: "Couldn't load your posts"),
                            message: String(localized: "Check your connection and try again.")
                        )
                    } else if posts.isEmpty {
                        ClubEmptyState(
                            systemImage: "photo.on.rectangle.angled",
                            title: String(localized: "No posts to share yet"),
                            message: String(localized: "Post a photo from today's mile, then share it here.")
                        )
                    } else {
                        ForEach(posts) { row($0) }
                    }
                }
                .padding(.horizontal, MADTheme.Spacing.md)
                .padding(.top, MADTheme.Spacing.sm)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
            .background(MADTheme.Colors.appBackgroundGradient.ignoresSafeArea())
            .navigationTitle("Share a post")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
            }
            .task { await load() }
            .onDisappear { if didChange { onChanged() } }
            .clubFailureAlert($failure)
        }
        .preferredColorScheme(.dark)
        .madTypeCap(.madCardCap)
    }

    private func row(_ post: PostItem) -> some View {
        HStack(spacing: 12) {
            thumbnail(post)
            VStack(alignment: .leading, spacing: 3) {
                Text(title(post))
                    .madFont(size: 15, weight: .semibold, design: .rounded)
                    .foregroundColor(.white)
                    .lineLimit(2)
                if let day = ClubFormat.day(post.local_date) {
                    Text(day)
                        .madFont(size: 12, weight: .medium, design: .rounded)
                        .foregroundColor(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if busyPostId == post.post_id {
                ProgressView().tint(.white)
            } else if removedByClub.contains(post.post_id) {
                Text("Removed by the club")
                    .madFont(size: 12, weight: .medium, design: .rounded, maxScale: 1.3)
                    .foregroundColor(.white.opacity(0.5))
                    .multilineTextAlignment(.trailing)
            } else {
                let isShared = shared.contains(post.post_id)
                Button {
                    MADHaptics.tap()
                    Task { await toggle(post) }
                } label: {
                    Text(isShared ? String(localized: "Shared") : String(localized: "Share"))
                        .madFont(size: 13, weight: .bold, design: .rounded, maxScale: 1.3)
                        .lineLimit(1)
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 34)
                        .background(Capsule().fill(isShared ? Color.white.opacity(0.12) : MADTheme.Colors.madRed))
                }
                .buttonStyle(.plain)
                .accessibilityHint(isShared ? "Removes it from the club" : "Shares it with the club")
            }
        }
        .clubCard()
    }

    private func thumbnail(_ post: PostItem) -> some View {
        Group {
            if let url = post.photoURL {
                CachedThumbnailImage(
                    url: url,
                    pointSize: CGSize(width: 56, height: 56),
                    placeholder: { Color.white.opacity(0.08) },
                    failure: { Color.white.opacity(0.08) }
                )
            } else {
                ZStack {
                    Color.white.opacity(0.08)
                    Image(systemName: "figure.run")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(.white.opacity(0.5))
                }
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityHidden(true)
    }

    private func title(_ post: PostItem) -> String {
        if let caption = post.caption?.trimmingCharacters(in: .whitespacesAndNewlines), !caption.isEmpty {
            return caption
        }
        return post.is_auto == true ? String(localized: "Your mile") : String(localized: "Photo post")
    }

    private func load() async {
        guard let userId = UserDefaults.standard.string(forKey: "backendUserId") else {
            isLoading = false
            failed = true
            return
        }
        do {
            let page = try await PostService.fetchUserPosts(userId: userId)
            // Only posts on the feed can go to a club.
            let mine = Array(page.items.filter { $0.share_to_feed != false }.prefix(Self.shownPosts))
            posts = mine
            failed = false
            isLoading = false
            await loadShared(mine)
        } catch {
            failed = true
            isLoading = false
        }
    }

    /// Which of these posts are already in this club, asked together.
    private func loadShared(_ mine: [PostItem]) async {
        let clubId = club.club_id
        await withTaskGroup(of: (String, Bool?).self) { group in
            for post in mine {
                group.addTask {
                    let entries = try? await ClubService.clubShares(forPost: post.post_id)
                    guard let entry = entries?.first(where: { $0.club_id == clubId }) else { return (post.post_id, nil) }
                    return (post.post_id, entry.removed == true)
                }
            }
            for await (postId, removed) in group {
                guard let removed else { continue }
                if removed { removedByClub.insert(postId) } else { shared.insert(postId) }
            }
        }
    }

    private func toggle(_ post: PostItem) async {
        guard busyPostId == nil else { return }
        busyPostId = post.post_id
        defer { busyPostId = nil }
        do {
            if shared.contains(post.post_id) {
                try await ClubService.removePost(clubId: club.club_id, postId: post.post_id)
                shared.remove(post.post_id)
            } else {
                try await ClubService.sharePost(clubId: club.club_id, postId: post.post_id)
                shared.insert(post.post_id)
                MADHaptics.success()
            }
            didChange = true
        } catch {
            let refusal = ClubFailure(error)
            if refusal.code == "removed_by_club" { removedByClub.insert(post.post_id) }
            failure = refusal
        }
    }
}
