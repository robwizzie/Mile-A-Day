import Foundation
import UIKit

// Run Clubs (docs/specs/run-clubs.md, phase 1). Models mirror the backend's
// `serveClub` and friends in `clubService.ts`: snake_case as sent, enum-like
// values kept as strings so a value this build doesn't know never fails a decode.

// MARK: - Models

struct RunClub: Decodable, Identifiable, Hashable {
    struct Viewer: Decodable, Hashable {
        /// active | pending | invited | banned
        var status: String
        /// owner | admin | member, only while active
        var role: String?
        var muted: Bool?
        var post_alerts: Bool?
    }

    let club_id: String
    let slug: String
    let share_url: String?
    var name: String
    var description: String?
    var avatar_url: String?
    var tags: [String]?
    var style: String
    var activity: String
    var join_policy: String
    var visibility: String?
    var members_can_invite: Bool?
    /// Whether plain members may post in Updates. Absent on older servers = yes.
    var members_can_post: Bool?
    var home_label: String?
    let is_partner: Bool?
    let is_official: Bool?
    let member_cap: Int?
    var member_count: Int
    var viewer: Viewer?

    var id: String { club_id }

    var isOfficial: Bool { is_official == true }
    var isMember: Bool { viewer?.status == "active" }
    var isInvited: Bool { viewer?.status == "invited" }
    var isPending: Bool { viewer?.status == "pending" }
    var isOwner: Bool { isMember && viewer?.role == "owner" }
    /// Owners and admins: approve requests, remove members and posts.
    var isStaff: Bool { isMember && (viewer?.role == "owner" || viewer?.role == "admin") }
    var canInvite: Bool { isStaff || (isMember && members_can_invite == true) }
    var isFull: Bool { member_cap.map { member_count >= $0 } ?? false }

    var shareURL: URL? { URL(string: share_url ?? "https://mileaday.run/c/\(slug)") }

    var memberCountText: String {
        member_count == 1
            ? String(localized: "1 member")
            : String(localized: "\(member_count) members")
    }
}

/// The copy for the values a club is made of. Unknown values fall back to
/// something neutral rather than showing a raw key.
enum ClubCopy {
    static let styles = ["anytime", "virtual", "in_person"]
    static let activities = ["both", "run", "walk"]
    static let joinPolicies = ["open", "request", "invite_only"]
    static let tags = [
        "beginners", "walkers", "runners", "early_birds", "night_owls", "trail", "parents",
        "students", "over_50", "women", "dog_walkers", "speed", "distance", "social",
    ]
    static let maxTags = 5
    static let nameMax = 40
    static let descriptionMax = 500

    static func style(_ value: String) -> String {
        switch value {
        case "in_person": return String(localized: "In person")
        case "virtual": return String(localized: "Virtual")
        case "anytime": return String(localized: "Anytime")
        default: return String(localized: "Club")
        }
    }

    static func styleDetail(_ value: String) -> String {
        switch value {
        case "in_person": return String(localized: "You meet up and go together.")
        case "virtual": return String(localized: "Same time, wherever each of you is.")
        default: return String(localized: "No schedule. Go when you can and cheer each other on.")
        }
    }

    static func styleIcon(_ value: String) -> String {
        switch value {
        case "in_person": return "mappin.and.ellipse"
        case "virtual": return "globe"
        default: return "clock.fill"
        }
    }

    static func activity(_ value: String) -> String {
        switch value {
        case "run": return String(localized: "Running")
        case "walk": return String(localized: "Walking")
        default: return String(localized: "Running and walking")
        }
    }

    static func activityIcon(_ value: String) -> String {
        switch value {
        case "run": return "figure.run"
        case "walk": return "figure.walk"
        default: return "figure.run"
        }
    }

    static func joinPolicy(_ value: String) -> String {
        switch value {
        case "request": return String(localized: "Ask to join")
        case "invite_only": return String(localized: "Invite only")
        default: return String(localized: "Anyone can join")
        }
    }

    static func joinPolicyDetail(_ value: String) -> String {
        switch value {
        case "request": return String(localized: "You approve each person.")
        case "invite_only": return String(localized: "Only people you invite can join.")
        default: return String(localized: "People join in one tap.")
        }
    }

    static func tag(_ value: String) -> String {
        switch value {
        case "beginners": return String(localized: "Beginners")
        case "walkers": return String(localized: "Walkers")
        case "runners": return String(localized: "Runners")
        case "early_birds": return String(localized: "Early birds")
        case "night_owls": return String(localized: "Night owls")
        case "trail": return String(localized: "Trail")
        case "parents": return String(localized: "Parents")
        case "students": return String(localized: "Students")
        case "over_50": return String(localized: "Over 50")
        case "women": return String(localized: "Women")
        case "dog_walkers": return String(localized: "Dog walkers")
        case "speed": return String(localized: "Speed")
        case "distance": return String(localized: "Distance")
        case "social": return String(localized: "Social")
        default: return value.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func role(_ value: String?) -> String? {
        switch value {
        case "owner": return String(localized: "Owner")
        case "admin": return String(localized: "Admin")
        default: return nil
        }
    }
}

struct ClubLimits: Decodable {
    let is_plus: Bool
    let joined: Int
    let join_limit: Int
    let owned: Int
    let owned_limit: Int
    let can_create: Bool
}

struct ClubPerson: Decodable, Identifiable, Hashable {
    let user_id: String
    let username: String?
    let first_name: String?
    let last_name: String?
    let profile_image_url: String?
    var current_streak: Int?
    /// owner | admin | member (member lists only)
    var role: String?
    var is_friend: Bool?
    var is_current_user: Bool?

    var id: String { user_id }

    var displayName: String {
        if let first = first_name, !first.isEmpty {
            if let last = last_name, !last.isEmpty { return "\(first) \(last)" }
            return first
        }
        if let username, !username.isEmpty { return username }
        return String(localized: "Runner")
    }

    var firstName: String {
        if let first = first_name, !first.isEmpty { return first }
        return displayName
    }

    var asBackendUser: BackendUser {
        BackendUser(
            user_id: user_id, username: username, email: nil, first_name: first_name,
            last_name: last_name, bio: nil, profile_image_url: profile_image_url,
            apple_id: nil, auth_provider: nil, role: nil
        )
    }
}

struct ClubDetailResponse: Decodable {
    let club: RunClub
    let owners: [ClubPerson]?
}

struct MyClubsResponse: Decodable {
    let clubs: [RunClub]
    let limits: ClubLimits?
}

struct ClubBrowseResponse: Decodable {
    let clubs: [RunClub]
    let has_more: Bool
}

struct ClubMembersResponse: Decodable {
    let members: [ClubPerson]
    let has_more: Bool
    let total_count: Int?
}

struct ClubRequestsResponse: Decodable {
    let requests: [ClubPerson]
    let invited: [ClubPerson]
    let banned: [ClubPerson]
}

struct ClubStats: Decodable {
    struct RollCall: Decodable {
        let done: Int
        let of: Int
        let faces: [ClubPerson]?
        let viewer_done: Bool?
    }
    struct Miles: Decodable {
        let week: Double
        let month: Double
        let since_joining: Double
    }
    struct Streak: Decodable {
        let days: Int
        let at_least: Bool?
    }
    /// One record or award: who, their number, and the day (records only).
    struct Holder: Decodable {
        let user: ClubPerson
        let value: Double
        let on: String?
    }
    struct Records: Decodable {
        let longest_workout: Holder?
        let fastest_mile: Holder?
        let longest_streak: Holder?
    }
    struct Awards: Decodable {
        let week_starts_on: String?
        let week_ends_on: String?
        let most_miles: Holder?
        let biggest_jump: Holder?
        let early_bird: Holder?
        let most_hype: Holder?

        var isEmpty: Bool {
            most_miles == nil && biggest_jump == nil && early_bird == nil && most_hype == nil
        }
    }

    let roll_call: RollCall
    let miles: Miles
    // Added after the first backend release: optional so an older server still decodes.
    let club_streak: Streak?
    let records: Records?
    let awards: Awards?
}

struct ClubJoinResult: Decodable {
    /// active | pending
    let status: String
}

struct ClubInviteResult: Decodable {
    /// invited | active (they had already asked to join)
    let status: String
}

struct ClubNotificationPrefs: Decodable {
    let muted: Bool
    let post_alerts: Bool
}

struct ClubsForPostResponse: Decodable {
    struct Entry: Decodable {
        let club_id: String
        /// Staff took it out of that club: it can't be shared there again.
        let removed: Bool?
    }
    let clubs: [Entry]?
}

// MARK: - Errors

/// A refusal the server explained (`{ "error": "join_limit" }`), turned into
/// words. Anything unexplained gets one generic line; the raw code is never shown.
struct ClubFailure: Error, Identifiable {
    let code: String
    var id: String { code }

    init(_ error: Error) {
        switch error {
        case APIError.apiError(let code), APIError.conflict(let code), APIError.badRequest(let code):
            self.code = code
        case APIError.notFound:
            self.code = "club_not_found"
        case APIError.rateLimited:
            self.code = "rate_limited"
        default:
            self.code = "unknown"
        }
    }

    /// The join limit, and creating a club, are what Mile A Day+ unlocks.
    var needsPlus: Bool { code == "plus_required" }
    var isJoinLimit: Bool { code == "join_limit" }

    var message: String {
        switch code {
        case "plus_required": return String(localized: "Starting a club is part of Mile A Day+.")
        case "join_limit": return String(localized: "You're in as many clubs as your plan allows. Leave one to join another.")
        case "owned_limit": return String(localized: "You already run the most clubs one person can.")
        case "club_full": return String(localized: "This club is full.")
        case "invite_only": return String(localized: "This club is invite only.")
        case "banned": return String(localized: "You can't join this club.")
        case "last_owner": return String(localized: "You're the only owner. Make someone else an owner first, or close the club.")
        case "owner_limit": return String(localized: "A club can have up to 5 owners.")
        case "member_owned_limit": return String(localized: "They already run the most clubs one person can.")
        case "member_at_limit": return String(localized: "They're already in as many clubs as their plan allows.")
        case "not_a_friend": return String(localized: "You can only invite your friends.")
        case "already_member": return String(localized: "They're already a member.")
        case "cannot_invite": return String(localized: "They can't be invited to this club.")
        case "not_allowed", "members_only": return String(localized: "You don't have permission to do that.")
        case "official_club": return String(localized: "That can't be changed for this club.")
        case "name_required", "name_too_short": return String(localized: "Give the club a name of at least 3 characters.")
        case "name_too_long": return String(localized: "That name is too long.")
        case "name_characters", "name_not_allowed": return String(localized: "That name can't be used. Try another.")
        case "club_not_found": return String(localized: "This club isn't available.")
        case "author_private": return String(localized: "Your workouts are private, so your posts can't be shared to a club.")
        case "post_not_on_feed": return String(localized: "Only posts on your feed can be shared to a club.")
        case "crew_not_in_club": return String(localized: "Everyone on this post needs to be in the club first.")
        case "removed_by_club": return String(localized: "The club removed this post, so it can't be shared again.")
        case "description_not_allowed", "description_characters", "home_label_not_allowed", "home_label_characters":
            return String(localized: "Some of that wording can't be used. Try changing it.")
        case "staff_only": return String(localized: "Only owners and admins can post announcements and polls.")
        case "posting_closed": return String(localized: "Only owners and admins can post in this club right now. You can still reply.")
        case "body_required": return String(localized: "Write something, or add a photo.")
        case "body_too_long", "reply_too_long": return String(localized: "That's too long. Try trimming it.")
        case "body_not_allowed", "body_characters", "reply_not_allowed", "reply_characters",
             "poll_option_not_allowed", "poll_option_characters":
            return String(localized: "Some of that wording can't be used. Try changing it.")
        case "reply_required": return String(localized: "Write a reply first.")
        case "poll_options_too_few": return String(localized: "A poll needs at least 2 options.")
        case "poll_options_too_many": return String(localized: "A poll can have up to 6 options.")
        case "poll_options_duplicate": return String(localized: "Two options are the same.")
        case "poll_options_invalid", "poll_option_too_long": return String(localized: "Check the poll options. Each needs a few words, up to 60 characters.")
        case "poll_closes_invalid": return String(localized: "Pick a closing time in the future.")
        case "poll_closed": return String(localized: "This poll has closed.")
        case "message_not_found", "reply_not_found": return String(localized: "That's no longer here.")
        case "own_content": return String(localized: "You can't report something you posted.")
        case "image_too_large": return String(localized: "That photo is too large. Try another.")
        case "rate_limited": return String(localized: "That's a lot at once. Try again in a little while.")
        default: return String(localized: "That didn't work. Check your connection and try again.")
        }
    }
}

// MARK: - API

enum ClubService {
    private struct OK: Decodable { let success: Bool? }

    private static func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    private static func query(_ items: [(String, String?)]) -> String {
        var components = URLComponents()
        components.queryItems = items.compactMap { name, value in
            guard let value, !value.isEmpty else { return nil }
            return URLQueryItem(name: name, value: value)
        }
        guard let encoded = components.percentEncodedQuery, !encoded.isEmpty else { return "" }
        return "?\(encoded)"
    }

    static func mine() async throws -> MyClubsResponse {
        try await APIClient.fancyFetch(endpoint: "/clubs/mine", responseType: MyClubsResponse.self)
    }

    static func browse(
        search: String? = nil, style: String? = nil, activity: String? = nil, tag: String? = nil,
        limit: Int = 25, offset: Int = 0
    ) async throws -> ClubBrowseResponse {
        let q = query([
            ("q", search?.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("style", style), ("activity", activity), ("tag", tag),
            ("limit", String(limit)), ("offset", String(offset)),
        ])
        return try await APIClient.fancyFetch(endpoint: "/clubs/browse\(q)", responseType: ClubBrowseResponse.self)
    }

    static func club(id: String) async throws -> ClubDetailResponse {
        try await APIClient.fancyFetch(endpoint: "/clubs/\(id)", responseType: ClubDetailResponse.self)
    }

    static func club(slug: String) async throws -> ClubDetailResponse {
        let safe = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
        return try await APIClient.fancyFetch(endpoint: "/clubs/by-slug/\(safe)", responseType: ClubDetailResponse.self)
    }

    static func create(_ fields: [String: Any]) async throws -> ClubDetailResponse {
        try await APIClient.fancyFetch(
            endpoint: "/clubs", method: .POST, body: try json(fields), responseType: ClubDetailResponse.self)
    }

    static func update(clubId: String, _ fields: [String: Any]) async throws -> ClubDetailResponse {
        try await APIClient.fancyFetch(
            endpoint: "/clubs/\(clubId)", method: .PATCH, body: try json(fields),
            responseType: ClubDetailResponse.self)
    }

    static func archive(clubId: String) async throws {
        _ = try await APIClient.fancyFetch(endpoint: "/clubs/\(clubId)/archive", method: .POST, responseType: OK.self)
    }

    static func join(clubId: String) async throws -> ClubJoinResult {
        try await APIClient.fancyFetch(endpoint: "/clubs/\(clubId)/join", method: .POST, responseType: ClubJoinResult.self)
    }

    /// Leaves the club, withdraws a request, or turns an invite down.
    static func leave(clubId: String) async throws {
        _ = try await APIClient.fancyFetch(endpoint: "/clubs/\(clubId)/leave", method: .POST, responseType: OK.self)
    }

    static func invite(clubId: String, userId: String) async throws -> ClubInviteResult {
        try await APIClient.fancyFetch(
            endpoint: "/clubs/\(clubId)/invite", method: .POST, body: try json(["user_id": userId]),
            responseType: ClubInviteResult.self)
    }

    static func setNotifications(clubId: String, muted: Bool? = nil, postAlerts: Bool? = nil) async throws -> ClubNotificationPrefs {
        var body: [String: Any] = [:]
        if let muted { body["muted"] = muted }
        if let postAlerts { body["post_alerts"] = postAlerts }
        return try await APIClient.fancyFetch(
            endpoint: "/clubs/\(clubId)/notifications", method: .PUT, body: try json(body),
            responseType: ClubNotificationPrefs.self)
    }

    static func members(clubId: String, limit: Int = 50, offset: Int = 0) async throws -> ClubMembersResponse {
        try await APIClient.fancyFetch(
            endpoint: "/clubs/\(clubId)/members?limit=\(limit)&offset=\(offset)",
            responseType: ClubMembersResponse.self)
    }

    static func requests(clubId: String) async throws -> ClubRequestsResponse {
        try await APIClient.fancyFetch(endpoint: "/clubs/\(clubId)/requests", responseType: ClubRequestsResponse.self)
    }

    /// approve, decline, remove, ban, unban, make_admin, remove_admin,
    /// make_owner, remove_owner, step_down
    static func updateMember(clubId: String, userId: String, action: String) async throws {
        _ = try await APIClient.fancyFetch(
            endpoint: "/clubs/\(clubId)/members/\(userId)", method: .PATCH,
            body: try json(["action": action]), responseType: OK.self)
    }

    static func leaderboard(
        clubId: String, metric: LeaderboardMetric, period: LeaderboardPeriod, limit: Int = 50, offset: Int = 0
    ) async throws -> LeaderboardPage {
        try await APIClient.fancyFetch(
            endpoint: "/clubs/\(clubId)/leaderboard?metric=\(metric.rawValue)&period=\(period.rawValue)&limit=\(limit)&offset=\(offset)",
            responseType: LeaderboardPage.self)
    }

    static func stats(clubId: String) async throws -> ClubStats {
        try await APIClient.fancyFetch(endpoint: "/clubs/\(clubId)/stats", responseType: ClubStats.self)
    }

    static func feed(clubId: String, before: String? = nil) async throws -> UnifiedFeedResponse {
        let q = query([("limit", "20"), ("before", before)])
        return try await APIClient.fancyFetch(endpoint: "/clubs/\(clubId)/feed\(q)", responseType: UnifiedFeedResponse.self)
    }

    static func sharePost(clubId: String, postId: String) async throws {
        _ = try await APIClient.fancyFetch(
            endpoint: "/clubs/\(clubId)/posts", method: .POST, body: try json(["post_id": postId]),
            responseType: OK.self)
    }

    /// The author un-shares their own post; staff remove anyone's.
    static func removePost(clubId: String, postId: String) async throws {
        _ = try await APIClient.fancyFetch(
            endpoint: "/clubs/\(clubId)/posts/\(postId)", method: .DELETE, responseType: OK.self)
    }

    /// The clubs one of the viewer's own posts has been shared to.
    static func clubShares(forPost postId: String) async throws -> [ClubsForPostResponse.Entry] {
        let response = try await APIClient.fancyFetch(
            endpoint: "/clubs/post/\(postId)", responseType: ClubsForPostResponse.self)
        return response.clubs ?? []
    }

    static func report(clubId: String, reason: String, details: String?) async throws {
        var body: [String: Any] = ["reason": reason]
        if let details, !details.isEmpty { body["details"] = details }
        _ = try await APIClient.fancyFetch(
            endpoint: "/clubs/\(clubId)/report", method: .POST, body: try json(body), responseType: OK.self)
    }

    static func removeAvatar(clubId: String) async throws {
        _ = try await APIClient.fancyFetch(endpoint: "/clubs/\(clubId)/avatar", method: .DELETE, responseType: OK.self)
    }

    /// The club's photo. Multipart, so it can't go through `fancyFetch`; the
    /// token comes from `TokenStore`, as the shoe photo upload does.
    static func uploadAvatar(clubId: String, image: UIImage) async throws -> String {
        struct Response: Decodable { let avatar_url: String }
        guard let url = URL(string: "\(AppConfig.baseURL)/clubs/\(clubId)/avatar"),
              let jpeg = image.jpegData(compressionQuality: 0.85)
        else { throw APIError.invalidURL }
        guard let token = TokenStore.accessToken else { throw APIError.notAuthenticated }
        let boundary = UUID().uuidString
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"image\"; filename=\"club.jpg\"\r\n".utf8))
        body.append(Data("Content-Type: image/jpeg\r\n\r\n".utf8))
        body.append(jpeg)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw APIError.serverError(http.statusCode) }
        return try JSONDecoder().decode(Response.self, from: data).avatar_url
    }
}

// MARK: - Shared state

/// The viewer's clubs, shared by the Clubs page and anything that needs to
/// know which clubs a post could go to. Loaded on demand, never at launch.
@MainActor
final class ClubStore: ObservableObject {
    static let shared = ClubStore()
    private init() {}

    @Published private(set) var clubs: [RunClub] = []
    @Published private(set) var limits: ClubLimits?
    @Published private(set) var hasLoaded = false
    @Published private(set) var loadFailed = false

    var joined: [RunClub] { clubs.filter(\.isMember) }
    var invites: [RunClub] { clubs.filter(\.isInvited) }
    var pending: [RunClub] { clubs.filter(\.isPending) }

    /// Clubs that count against the limit: the official club is free.
    var atJoinLimit: Bool {
        guard let limits else { return false }
        return limits.joined >= limits.join_limit
    }

    func refresh() async {
        guard TokenStore.hasTokens else { return }
        do {
            let response = try await ClubService.mine()
            clubs = response.clubs
            limits = response.limits
            loadFailed = false
            hasLoaded = true
        } catch {
            loadFailed = !hasLoaded
        }
    }

    /// Keeps a club the viewer just changed in step without a round trip.
    func apply(_ club: RunClub) {
        if let index = clubs.firstIndex(where: { $0.club_id == club.club_id }) {
            if club.viewer == nil { clubs.remove(at: index) } else { clubs[index] = club }
        } else if club.viewer != nil {
            clubs.append(club)
        }
    }

    func reset() {
        clubs = []
        limits = nil
        hasLoaded = false
        loadFailed = false
    }
}

// MARK: - Updates (messages, announcements, polls)

/// One thing said in a club's Updates. `kind` and `notice` stay strings so a
/// value a later server adds still draws (as a plain message).
struct ClubMessage: Decodable, Identifiable, Hashable {
    struct Author: Decodable, Hashable {
        let user_id: String
        let username: String?
        let first_name: String?
        let last_name: String?
        let profile_image_url: String?
        /// owner | admin | member, nil once they've left the club.
        let role: String?

        var person: ClubPerson {
            ClubPerson(
                user_id: user_id, username: username, first_name: first_name, last_name: last_name,
                profile_image_url: profile_image_url, current_streak: nil, role: role,
                is_friend: nil, is_current_user: nil)
        }
    }

    struct Poll: Decodable, Hashable {
        struct Option: Decodable, Identifiable, Hashable {
            let option_id: String
            let label: String
            var votes: Int
            var viewer_voted: Bool
            var id: String { option_id }
        }

        let multi: Bool
        let closes_at: String?
        let closed: Bool
        /// People who voted (not votes: a multi-choice poll has more votes than people).
        var voters: Int
        var options: [Option]

        var viewerHasVoted: Bool { options.contains { $0.viewer_voted } }
        var totalVotes: Int { options.reduce(0) { $0 + $1.votes } }
    }

    let message_id: String
    let club_id: String
    /// message | announcement | poll
    let kind: String
    /// cancelled | changed, on an announcement about a run.
    let notice: String?
    let body: String
    let image_url: String?
    let image_aspect: Double?
    let created_at: String
    var pinned: Bool
    let author: Author
    let is_self: Bool
    let can_delete: Bool
    let can_pin: Bool
    var reply_count: Int
    var poll: Poll?

    var id: String { message_id }
    var isAnnouncement: Bool { kind == "announcement" }
    var isPoll: Bool { kind == "poll" && poll != nil }
    var imageURL: URL? { ProfileImageService.fullImageURL(for: image_url) }
}

struct ClubReply: Decodable, Identifiable, Hashable {
    let reply_id: String
    let message_id: String
    let content: String
    let created_at: String
    let author: ClubMessage.Author
    let is_self: Bool
    let can_delete: Bool
    var id: String { reply_id }
}

struct ClubMessagesResponse: Decodable {
    let pinned: ClubMessage?
    let items: [ClubMessage]
    let next_before: String?
    let can_post: Bool?
    let can_announce: Bool?
}

struct ClubRepliesResponse: Decodable {
    let message: ClubMessage
    let replies: [ClubReply]
    let has_more: Bool
}

/// What the composer sends.
struct ClubMessageDraft {
    var kind = "message"
    var notice: String?
    var body = ""
    var image: UIImage?
    var pollOptions: [String] = []
    var pollMulti = false
    var pollClosesAt: Date?
}

extension ClubService {
    private struct MessageEnvelope: Decodable { let message: ClubMessage }
    private struct ReplyEnvelope: Decodable { let reply: ClubReply }
    private struct ErrorBody: Decodable { let error: String? }

    static func messages(clubId: String, before: String? = nil, limit: Int = 20) async throws -> ClubMessagesResponse {
        let q = query([("limit", String(limit)), ("before", before)])
        return try await APIClient.fancyFetch(endpoint: "/clubs/\(clubId)/messages\(q)", responseType: ClubMessagesResponse.self)
    }

    static func deleteMessage(clubId: String, messageId: String) async throws {
        _ = try await APIClient.fancyFetch(
            endpoint: "/clubs/\(clubId)/messages/\(messageId)", method: .DELETE, responseType: OK.self)
    }

    static func pinMessage(clubId: String, messageId: String, pinned: Bool) async throws -> ClubMessage {
        try await APIClient.fancyFetch(
            endpoint: "/clubs/\(clubId)/messages/\(messageId)/pin", method: .POST,
            body: try json(["pinned": pinned]), responseType: MessageEnvelope.self
        ).message
    }

    static func vote(clubId: String, messageId: String, optionIds: [String]) async throws -> ClubMessage {
        try await APIClient.fancyFetch(
            endpoint: "/clubs/\(clubId)/messages/\(messageId)/vote", method: .PUT,
            body: try json(["option_ids": optionIds]), responseType: MessageEnvelope.self
        ).message
    }

    static func replies(clubId: String, messageId: String, offset: Int = 0, limit: Int = 50) async throws -> ClubRepliesResponse {
        let q = query([("limit", String(limit)), ("offset", String(offset))])
        return try await APIClient.fancyFetch(
            endpoint: "/clubs/\(clubId)/messages/\(messageId)/replies\(q)", responseType: ClubRepliesResponse.self)
    }

    static func addReply(clubId: String, messageId: String, content: String) async throws -> ClubReply {
        try await APIClient.fancyFetch(
            endpoint: "/clubs/\(clubId)/messages/\(messageId)/replies", method: .POST,
            body: try json(["content": content]), responseType: ReplyEnvelope.self
        ).reply
    }

    static func deleteReply(clubId: String, messageId: String, replyId: String) async throws {
        _ = try await APIClient.fancyFetch(
            endpoint: "/clubs/\(clubId)/messages/\(messageId)/replies/\(replyId)", method: .DELETE, responseType: OK.self)
    }

    /// `replyId` nil reports the message itself.
    static func reportMessage(clubId: String, messageId: String, replyId: String?, reason: String, details: String?) async throws {
        var body: [String: Any] = ["reason": reason]
        if let details, !details.isEmpty { body["details"] = details }
        let tail = replyId.map { "/replies/\($0)/report" } ?? "/report"
        _ = try await APIClient.fancyFetch(
            endpoint: "/clubs/\(clubId)/messages/\(messageId)\(tail)", method: .POST,
            body: try json(body), responseType: OK.self)
    }

    private static let pollCloseFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Words go as JSON; a picture makes it multipart, which `fancyFetch`
    /// can't send, so that path maps the server's `{error}` itself.
    static func postMessage(clubId: String, draft: ClubMessageDraft) async throws -> ClubMessage {
        var fields: [String: Any] = [
            "kind": draft.kind,
            "body": draft.body.trimmingCharacters(in: .whitespacesAndNewlines),
        ]
        if let notice = draft.notice { fields["notice"] = notice }
        if draft.kind == "poll" {
            fields["poll_options"] = draft.pollOptions
            fields["poll_multi"] = draft.pollMulti
            if let closes = draft.pollClosesAt { fields["poll_closes_at"] = pollCloseFormatter.string(from: closes) }
        }
        guard let image = draft.image else {
            return try await APIClient.fancyFetch(
                endpoint: "/clubs/\(clubId)/messages", method: .POST,
                body: try json(fields), responseType: MessageEnvelope.self
            ).message
        }

        guard let url = URL(string: "\(AppConfig.baseURL)/clubs/\(clubId)/messages"),
              let jpeg = image.clubUploadJPEG()
        else { throw APIError.invalidURL }
        guard let token = TokenStore.accessToken else { throw APIError.notAuthenticated }
        let boundary = UUID().uuidString
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        var body = Data()
        for (name, value) in fields {
            let text: String
            if let list = value as? [String] {
                text = String(data: try JSONSerialization.data(withJSONObject: list), encoding: .utf8) ?? "[]"
            } else if let flag = value as? Bool {
                text = flag ? "true" : "false"
            } else {
                text = "\(value)"
            }
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(text)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"image\"; filename=\"update.jpg\"\r\n".utf8))
        body.append(Data("Content-Type: image/jpeg\r\n\r\n".utf8))
        body.append(jpeg)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 429 { throw APIError.rateLimited("rate_limited") }
            if http.statusCode == 413 { throw APIError.apiError("image_too_large") }
            if let code = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error {
                throw APIError.apiError(code)
            }
            throw APIError.serverError(http.statusCode)
        }
        return try JSONDecoder().decode(MessageEnvelope.self, from: data).message
    }
}

private extension UIImage {
    /// Under the server's 5 MB limit with room to spare; a flyer keeps its small print.
    func clubUploadJPEG(maxSide: CGFloat = 2000) -> Data? {
        let longest = max(size.width, size.height)
        guard longest > maxSide else { return jpegData(compressionQuality: 0.82) }
        let scale = maxSide / longest
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: 0.82)
    }
}
