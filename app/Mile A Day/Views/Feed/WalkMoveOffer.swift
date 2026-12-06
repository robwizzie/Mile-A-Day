import SwiftUI

/// Where one of your own solo posts would move to: the shared post of the
/// buddy walk it was taken on (server `GET /posts/:id/walk-move`).
struct WalkMoveOption: Equatable {
    /// The solo post that would move.
    let postId: String
    /// The walk's shared post it would join.
    let targetPostId: String
    /// Whose post that is, for the confirmation ("Greg's post").
    let authorName: String?
}

extension PostService {
    private struct WalkMoveEnvelope: Decodable {
        struct Author: Decodable {
            let first_name: String?
            let username: String?
        }
        let available: Bool?
        let post_id: String?
        let author: Author?
    }

    /// Can this post of mine move onto a buddy walk's shared post? nil when
    /// it can't (not from a walk I was on, the walk has no shared post, my
    /// photo is already on it). The server decides all of it.
    static func walkMoveOption(postId: String) async throws -> WalkMoveOption? {
        let reply = try await APIClient.fancyFetch(
            endpoint: "/posts/\(postId)/walk-move",
            responseType: WalkMoveEnvelope.self
        )
        guard reply.available == true, let target = reply.post_id, !target.isEmpty
        else { return nil }
        var name = reply.author?.first_name?.trimmingCharacters(in: .whitespaces)
        if name?.isEmpty != false { name = reply.author?.username.map { "@\($0)" } }
        return WalkMoveOption(postId: postId, targetPostId: target, authorName: name)
    }

    /// Move it: my photo becomes my slide on the walk's post and the solo
    /// post leaves the feed. Returns the walk's post id.
    static func moveToWalk(postId: String) async throws -> String {
        let reply = try await APIClient.fancyFetch(
            endpoint: "/posts/\(postId)/walk-move",
            method: .POST,
            responseType: WalkMoveEnvelope.self
        )
        return reply.post_id ?? ""
    }
}

/// Which of my posts can move onto a buddy walk's shared post.
///
/// A photo from a buddy walk is meant to be a slide on the walk's ONE post.
/// When it lands as a solo card instead (the server didn't know the poster
/// was on the walk), this is the way back: the card's menu offers "Move to
/// buddy walk post" for exactly the posts the server says can move. Asked
/// once per post per launch, and only for posts that could qualify at all,
/// so an ordinary feed costs no requests.
@MainActor
final class WalkMoveOffer: ObservableObject {
    static let shared = WalkMoveOffer()

    /// Posted after a move. `userInfo`: `postId` (gone), `targetPostId`.
    static let didMove = Notification.Name("MAD_PostMovedToWalk")

    @Published private(set) var options: [String: WalkMoveOption] = [:]
    private var asked: Set<String> = []

    /// Only a recent photo post of my own with no crew on it can be a stray
    /// from a walk. Thirty days keeps old posts from ever asking.
    static func couldQualify(_ post: PostItem) -> Bool {
        guard post.is_self, post.is_auto != true, post.share_to_feed != false,
              !post.media_url.isEmpty,
              post.coauthor_user_id == nil, post.acceptedCoauthors.isEmpty
        else { return false }
        guard let created = BuddyDate.parse(post.created_at) else { return true }
        return Date().timeIntervalSince(created) < 30 * 24 * 60 * 60
    }

    func check(_ post: PostItem) async {
        guard Self.couldQualify(post), !asked.contains(post.post_id) else { return }
        asked.insert(post.post_id)
        // A failure just means no offer this launch.
        if let option = try? await PostService.walkMoveOption(postId: post.post_id) {
            options[post.post_id] = option
        }
    }

    /// Returns nil on success, else the sentence to show.
    func move(_ option: WalkMoveOption) async -> String? {
        do {
            let target = try await PostService.moveToWalk(postId: option.postId)
            options[option.postId] = nil
            NotificationCenter.default.post(
                name: Self.didMove, object: nil,
                userInfo: [
                    "postId": option.postId,
                    "targetPostId": target.isEmpty ? option.targetPostId : target,
                ])
            // The feed reloads on a publish; the walk's post just gained a
            // slide and the solo card is gone, which is the same news.
            NotificationCenter.default.post(name: PostDraftStore.didPublish, object: nil)
            return nil
        } catch APIError.conflict {
            options[option.postId] = nil
            return String(localized: "This post can't be moved to the walk's post any more.")
        } catch APIError.notFound {
            options[option.postId] = nil
            return String(localized: "This post can't be moved to the walk's post any more.")
        } catch {
            return String(localized: "Couldn't move the post. Check your connection and try again.")
        }
    }
}

/// The card-side half: asks the server once when one of my own solo posts
/// appears, and owns the confirmation and failure alerts. One modifier so
/// `PostCardView.body` gains a single node.
struct WalkMovePrompt: ViewModifier {
    let post: PostItem
    /// Set by the card's menu item; cleared when the alert goes away.
    @Binding var asking: WalkMoveOption?
    @State private var failure: String?
    @State private var isMoving = false

    func body(content: Content) -> some View {
        content
            .task(id: post.post_id) { await WalkMoveOffer.shared.check(post) }
            .alert(
                "Move to the buddy walk post?",
                isPresented: Binding(
                    get: { asking != nil },
                    set: { if !$0 { asking = nil } }
                ),
                presenting: asking
            ) { option in
                Button("Move") {
                    guard !isMoving else { return }
                    isMoving = true
                    Task {
                        failure = await WalkMoveOffer.shared.move(option)
                        isMoving = false
                        if failure == nil { MADHaptics.success() }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { option in
                if let name = option.authorName {
                    Text("Your photo and caption become your slide on \(name)'s post for this walk, and this post is removed. Comments move with it; hypes on this post don't.")
                } else {
                    Text("Your photo and caption become your slide on the walk's shared post, and this post is removed. Comments move with it; hypes on this post don't.")
                }
            }
            .alert(
                "Couldn't move it",
                isPresented: Binding(
                    get: { failure != nil },
                    set: { if !$0 { failure = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
    }
}
