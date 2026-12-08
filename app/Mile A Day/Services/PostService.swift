import Foundation
import UIKit
import CoreLocation

// MARK: - Models

/// One leg of a daily mile that was completed across several walks/runs.
/// Mirrors the backend's `FeedSegment`.
struct RunSegment: Codable, Equatable, Identifiable {
    let workout_id: String
    let workout_type: String?
    let distance: Double
    let duration: Double?    // seconds

    var id: String { workout_id }
    var isWalk: Bool { workout_type?.lowercased() == "walking" }
}

/// Denormalized run stats captured on a post at publish time (mirrors the
/// backend `stats_snapshot` jsonb). All optional — older/edited posts may omit.
///
/// On a post attached to the workout that completed a multi-part mile, the
/// server restates `distance`/`duration`/`pace` as the whole day's rollup before
/// sending it, so these are the combined figures rather than that one workout's.
struct PostStats: Codable, Equatable {
    let distance: Double?
    let pace: Double?       // seconds per mile
    let duration: Double?   // seconds
    let streak: Int?
    let date: String?
    var calories: Double?
    var steps: Int?
    /// Ghost race, present ONLY when the ghost was beaten — seconds of margin
    /// and the ghost's mile time.
    ///
    /// Rides in `stats_snapshot` rather than in its own column deliberately:
    /// the snapshot is jsonb that every feed projection already returns
    /// verbatim, so a ghost win reaches the feed, the profile grid, stories
    /// and post detail without touching a single one of those guard-heavy
    /// SELECTs. Defaulted so existing `PostStats(...)` call sites are
    /// unaffected, and optional so older posts decode fine.
    var ghost_margin_seconds: Double? = nil
    var ghost_target_seconds: Double? = nil
    /// A finish frame's look (`FinishFrameStyle`), chosen when it was added
    /// to the story. Same jsonb ride as the ghost fields; absent = defaults.
    var frame_theme: String? = nil
    var frame_route: String? = nil
    var frame_flamey: Bool? = nil

    /// The win, when this post carries one.
    var ghostWin: (margin: Double, ghostSeconds: Double)? {
        guard let margin = ghost_margin_seconds, margin > 0,
              let target = ghost_target_seconds, target > 0
        else { return nil }
        return (margin, target)
    }
}

extension PostStats {
    /// Decoded through `DisplayPace`'s bounds, so no surface can print a pace
    /// that isn't a real on-foot pace, or a "time" for a day that was mostly
    /// a recording left running. A stitched mile (several workouts rolled up
    /// server-side) once came through as 2.53 mi in 4:54:01 at "115:48 /mi":
    /// a Watch walk had kept recording for 4h24m over 0.82 mi, and the rollup
    /// summed its elapsed time into the day. Implausible pace → nil; a
    /// duration whose own pace (duration ÷ distance) is past the slowest
    /// plausible pace → nil, so the card shows the distance and no false time.
    /// Encoding (what the app SENDS) is untouched.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let distance = try c.decodeIfPresent(Double.self, forKey: .distance)
        let pace = try c.decodeIfPresent(Double.self, forKey: .pace)
        let duration = try c.decodeIfPresent(Double.self, forKey: .duration)
        self.distance = distance
        // DisplayPace's bounds (2:00 – 60:00 /mi), as literals: decoding runs
        // off the main actor, where its statics may not be reachable.
        let fastest: Double = 120, slowest: Double = 3600
        self.pace = pace.flatMap { ($0 >= fastest && $0 <= slowest) ? $0 : nil }
        if let duration, let distance, distance > 0, duration / distance > slowest {
            self.duration = nil
        } else {
            self.duration = duration
        }
        self.streak = try c.decodeIfPresent(Int.self, forKey: .streak)
        self.date = try c.decodeIfPresent(String.self, forKey: .date)
        self.calories = try c.decodeIfPresent(Double.self, forKey: .calories)
        self.steps = try c.decodeIfPresent(Int.self, forKey: .steps)
        self.ghost_margin_seconds = try c.decodeIfPresent(Double.self, forKey: .ghost_margin_seconds)
        self.ghost_target_seconds = try c.decodeIfPresent(Double.self, forKey: .ghost_target_seconds)
        self.frame_theme = try? c.decodeIfPresent(String.self, forKey: .frame_theme)
        self.frame_route = try? c.decodeIfPresent(String.self, forKey: .frame_route)
        self.frame_flamey = try? c.decodeIfPresent(Bool.self, forKey: .frame_flamey)
    }
}

/// One per-mile split as the feed serves it (mirrors `workout_splits`) — the
/// data behind the indoor cards' pace wave. Additive: nil on older servers, on
/// stitched-mile rollups, and on auto posts, so every consumer must treat an
/// absent array as "no wave", never as an error.
struct FeedSplit: Codable, Equatable {
    let split_number: Int
    let split_duration: Double      // seconds
    let split_distance: Double?     // miles; the last split is usually partial
    let split_pace: Double?         // seconds per mile
}

/// One comment in a card's inline preview — Instagram's rule, so the
/// conversation on a post is visible without a tap.
///
/// Nil/absent on older servers, which simply draws no preview.
struct PostCommentPreview: Codable, Identifiable, Equatable {
    let comment_id: String
    let user_id: String
    let username: String?
    let content: String
    /// A sticker comment's id; nil for text (and from older servers).
    var sticker_id: String? = nil

    /// The sticker to draw, when this build has its art.
    var sticker: FlameyPackSticker? { sticker_id.flatMap(FlameyPackSticker.init(rawValue:)) }

    var id: String { comment_id }

    var displayName: String {
        if let username, !username.isEmpty { return username }
        return "someone"
    }
}

/// One credited participant on a multi-person collab post (Buddy Walks).
///
/// snake_case to decode the backend's jsonb aggregate directly, like the rest
/// of the feed models.
struct PostCoauthorItem: Codable, Identifiable, Equatable {
    let user_id: String
    let username: String?
    let first_name: String?
    let last_name: String?
    let profile_image_url: String?
    /// "pending" | "accepted" | "declined"
    let status: String
    /// THIS person's own photo on the shared post — the slide that makes a
    /// buddy walk one card with everyone's pictures rather than one card per
    /// person. Optional: absent from every older server's response, and nil
    /// for anyone who hasn't added one. Blanked to "" when the earn-to-view
    /// gate withheld it, exactly like the author's `media_url`.
    let media_url: String?
    /// FRONT & BACK: their slide's swapped arrangement. Nil for a single shot
    /// and on older servers, and nulled outright by the earn-to-view gate —
    /// it is the same withheld photo from the other camera.
    var dual_media_url: String? = nil
    /// Which corner the inset was BAKED into — "tr"/"tl"/"bl"/"br".
    /// nil on every post made before the inset could be moved, and on
    /// every older server, which is exactly top-trailing.
    var dual_inset_corner: String? = nil
    /// Their own words under their own slide. Nil until they write one, and
    /// on older servers — the card falls back to showing nothing under a
    /// crew slide rather than the author's caption, which isn't theirs.
    ///
    /// `var` because the owner can edit it after the fact and the host patches
    /// the row in place: the card is on screen behind the sheet, and a caption
    /// that only turns up after the next refresh reads as the save failing.
    var caption: String?
    /// Their GPS trace for the walk, so the card can draw the whole group on
    /// one map. Nil for an indoor walk, for anyone who turned "Share route
    /// maps" off, and on older servers.
    let route: [[Double]]?
    /// The replay clock for `route`: seconds since THEIR first fix, one per
    /// point, and that fix's instant as epoch seconds. What lets the Flyover
    /// put each rider where they actually were at a moment and stop them
    /// where they stopped. Nil on older servers and on routes uploaded
    /// before clients sent it; a count that doesn't match `route` means "no
    /// clock" — never index one by the other without checking.
    var route_times: [Double]? = nil
    var route_started_at: Double? = nil
    /// The server trimmed this line's start & end for route privacy (it is
    /// not the viewer's own). Nil on older servers and when there's no route.
    var route_trimmed: Bool? = nil
    /// MY two switches on this shared post, and non-nil ONLY on my own row —
    /// one person's curation isn't the crew's to read, so the server nulls
    /// them for everyone else (and every older server omits them entirely).
    ///
    /// `on_feed`: does this post reach MY friends' feeds. `include_route`:
    /// is MY trace drawn on it, where nil means "follow my global Share route
    /// maps setting" rather than "off".
    var on_feed: Bool?
    var include_route: Bool?
    /// The workout MY line was resolved from — like the switches above, only
    /// ever sent on my own row, and nil on older servers. Seeds the share
    /// studio's route trim so a story cuts my route where the server does.
    var workout_id: String? = nil
    /// How far THIS person went and how long it took them — the numbers that
    /// let a card about several people walking together say what each of them
    /// did. Nil on older servers and on a collab with no linked walk.
    ///
    /// The distance is the participant row's, i.e. the same figure
    /// `buddy_group.distance_miles` sums, so the people on a card add up to
    /// the total printed above them.
    var distance_miles: Double?
    var duration_seconds: Double?
    /// Their display-pace divisor, under the same >=50%-of-elapsed rule as
    /// everyone else's (`DisplayPace`). Nil means "use elapsed".
    var moving_seconds: Double?
    /// Their own per-mile splits. Nil when their leg has none — indoor, not
    /// linked yet, or an upload that predates splits.
    var splits: [FeedSplit]?

    var id: String { user_id }

    var displayName: String {
        if let username, !username.isEmpty { return username }
        if let first_name, !first_name.isEmpty { return first_name }
        return "a friend"
    }

    /// Their photo's URL, or nil when there isn't one / it was withheld.
    var mediaURL: URL? {
        guard let media_url, !media_url.isEmpty else { return nil }
        return ProfileImageService.fullImageURL(for: media_url)
    }

    /// The other side of their FRONT & BACK, when there is one. Gated on the
    /// primary surviving too: a withheld photo blanks `media_url` to "" while
    /// the twin is nulled, and offering a flip from a lock would hand over the
    /// picture the gate just took away.
    var dualMediaURL: URL? {
        guard mediaURL != nil, let dual_media_url, !dual_media_url.isEmpty else { return nil }
        return ProfileImageService.fullImageURL(for: dual_media_url)
    }

    /// Set only when the server withheld a photo this person HAD added — an
    /// empty string, as opposed to nil for "never added one". The card draws
    /// the lock once for the whole post, so this only has to be distinguishable.
    var hasWithheldPhoto: Bool { media_url == "" }

    var routeCoordinates: [CLLocationCoordinate2D]? { decodeRouteCoordinates(route) }
}


/// One competition the post's author was in on the post's day. Server-bounded
/// to the three ending soonest.
///
/// NOTHING DRAWS THIS ANY MORE, deliberately. It fed a "COMPETING" row under
/// every card, which announced a closed group's user-typed name to the
/// poster's whole circle on a walk that may have had nothing to do with it.
/// A competition reaches a post only when the poster puts it there — the
/// composer's competition sticker (`CompetitionStickerData`), built from the
/// Compete tab's own data rather than from this.
///
/// Kept because the field is still on the wire (removing a response field
/// breaks shipped builds, which still draw the row) and because `FeedEntry`
/// has explicit CodingKeys. Do not re-add a card row from it.
struct PostCompetitionRef: Codable, Identifiable, Equatable {
    let id: String
    let name: String?
    let type: String?
    /// The competition has finished since (an old post keeps its flair, in
    /// the past tense).
    let ended: Bool?
    /// The author's team, when the competition has teams.
    let team_name: String?
    /// The viewer is in the same competition — "you too".
    let viewer_in: Bool?

    var displayName: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        return "a competition"
    }
}

/// What a buddy walk added up to, across everyone who was on it.
///
/// Derived server-side from the session's participants rather than stored, so
/// it keeps moving as each person's workout reconciles — the same reason their
/// routes resolve at read time.
struct BuddyGroupStats: Codable, Equatable {
    let distance_miles: Double
    let crew_size: Int
}

/// A social post — a photo (run-stats overlay already baked in) plus optional
/// caption and stats. Surfaces in the Feed and/or as a Story. Field names are
/// snake_case to decode the backend JSON directly, matching FeedWorkoutItem.
struct PostItem: Codable, Identifiable {
    let post_id: String
    let user_id: String
    let username: String?
    let first_name: String?
    let last_name: String?
    let profile_image_url: String?
    let media_url: String
    /// FRONT & BACK: the swapped arrangement of the same two frames — the
    /// selfie large with the scene inset, where `media_url` is the other way
    /// round. Nil on every ordinary post and from every older server.
    ///
    /// NOT a second half of the photo: both urls are finished 4:5 pictures
    /// with the inset already baked in, so anything that only reads
    /// `media_url` still shows a complete front-and-back shot. This is what
    /// lets the card offer the tap-to-swap.
    var dual_media_url: String? = nil
    /// Which corner the inset was BAKED into — "tr"/"tl"/"bl"/"br".
    /// nil on every post made before the inset could be moved, and on
    /// every older server, which is exactly top-trailing.
    var dual_inset_corner: String? = nil
    var caption: String?
    let workout_id: String?
    /// Linked workout's feed role — display framing only: "extra" renders
    /// the distance as post-goal bonus miles, "daily_mile" as the goal.
    var feed_role: String?
    let stats_snapshot: PostStats?
    let local_date: String?
    let share_to_feed: Bool?
    let share_to_story: Bool?
    let story_expires_at: String?
    let created_at: String
    /// System-generated route/stats card (vs a deliberate user post).
    var is_auto: Bool?
    /// Does this post carry the run's route map as a slide? The author's
    /// per-post choice, changeable after posting (`setPostIncludeRoute`).
    /// Optional because older servers omit it on some projections.
    var include_route: Bool?
    /// The linked workout's type ("running"/"walking") for the type icon.
    var workout_type: String?
    /// Simplified GPS trace [[lat, lng], ...] when synced + shared.
    var route: [[Double]]?
    /// The route's replay clock (see `PostCoauthorItem.route_times`). Served
    /// under exactly the route's gates; nil on older servers and older uploads.
    var route_times: [Double]? = nil
    var route_started_at: Double? = nil
    /// Hide start & end: the server served `route` trimmed for route privacy
    /// (the viewer isn't the author) — draw it fading in and out, no start
    /// pin. Nil on older servers and when there's no route.
    var route_trimmed: Bool? = nil
    /// The competitions the author was in on this post's day. Nil = none, or
    /// an older server.
    var competitions: [PostCompetitionRef]? = nil
    /// The ONE competition the poster STICKERED onto this photo — never a
    /// guess among the list above. Nil = they added none, or an older server.
    /// Only meaningful alongside `competitions`: the matching entry's
    /// `viewer_in` is what decides whether this viewer may open it.
    var competition_id: String? = nil
    /// "hiit" / "plan" when the poster left the training tag on
    /// (`PostTrainingTag`). Nil = none, or an older server.
    var training_tag: String? = nil
    /// Per-mile splits for the linked workout — the indoor pace wave's data.
    /// Only the feed/single-post projections serve it; nil everywhere else and
    /// on older servers, which simply means no wave.
    var splits: [FeedSplit]? = nil
    /// HealthKit's indoor flag, additive. nil = unknown (older rows/clients/
    /// servers) — make NO claim then: routeless alone is never "indoor"
    /// (privacy also blanks routes).
    var is_indoor: Bool? = nil
    /// May the viewer launch this post's flyover? nil = older server.
    var flyover_allowed: Bool? = nil
    /// OWNER-ONLY: the linked walk was recorded in Stealth Mode (route
    /// withheld for good). Friends always receive false; nil = older server.
    var stealth: Bool? = nil
    /// The AUTHOR's Flamey — non-nil only when the author is on the Fun
    /// dashboard (`{"look": {slot: id} | null, "name": … | null}`); nil for a
    /// Modern author and from every older server. Drawn by the routeless
    /// card's trackside cheerleader so a post shows ITS author's mascot.
    var author_flamey: AuthorFlamey? = nil
    /// The run's ACTIVE story photo (profile posts responses) — the real
    /// picture leads wherever it exists; the workout card is secondary.
    var story_photo_url: String?
    let is_self: Bool
    var is_hyped: Bool
    var hype_count: Int?
    var comment_count: Int?
    /// The last two comments, oldest-first, drawn under the caption so a
    /// conversation is visible on the card instead of behind a tap. Nil on
    /// older servers and on a post nobody has commented on.
    var comment_preview: [PostCommentPreview]? = nil
    var is_viewed: Bool?
    /// Story rows only: does this run already have a live feed post? Hides the
    /// story viewer's "Add to feed" when the workout is already on the feed.
    var workout_on_feed: Bool?
    /// Server withheld this post's photo because it's from the viewer's local
    /// today and they haven't finished their own mile yet — the client draws a
    /// lock instead of a broken image. Absent/false = unlocked.
    var photo_locked: Bool? = nil
    /// The viewer's own emoji reaction to this story, hydrated on load so a
    /// re-view shows the reaction they already left. nil = not reacted.
    var viewer_reaction: String? = nil
    /// Collab post: the invited/accepted coauthor. Pending invites are only
    /// visible to the two authors; everyone else decodes nil.
    var coauthor_user_id: String?
    var coauthor_status: String?    // "pending" | "accepted"
    var coauthor_username: String?
    var coauthor_first_name: String?
    var coauthor_last_name: String?
    var coauthor_profile_image_url: String?
    /// Multi-person collab (Buddy Walks). Absent on every post that predates
    /// the feature, and absent from every response an older server sends, so
    /// the two-person fields above stay the source of truth whenever this is
    /// nil. Includes the participant mirrored into `coauthor_user_id`, so this
    /// is the COMPLETE list — never union it with the scalar fields.
    var coauthors: [PostCoauthorItem]?
    /// The WALK's combined figures on a buddy post — "3.2 mi between us".
    /// The number the recap headlines at hero size and the card never showed,
    /// so a post about doing it together led with one person's distance. Nil
    /// on every ordinary post and on every older server.
    var buddy_group: BuddyGroupStats?
    /// Collab only, and only when I'M the tagged coauthor: is this post on my
    /// own profile grid? nil for everyone else (it's my curation, not theirs)
    /// and on older servers. Hiding it is grid-only — the tag, the Tagged tab
    /// and both circles' feeds are untouched.
    var coauthor_on_profile: Bool? = nil
    /// Same rule as `coauthor_on_profile` and the same nil-for-everyone-else:
    /// as the tagged coauthor, does this collab reach MY friends' feeds?
    /// Turning it off removes nothing else — the tag, the author's feed and
    /// my own view of it are untouched.
    var coauthor_on_feed: Bool? = nil
    /// Non-nil when the AUTHOR pinned this to the top of their grid. Everyone
    /// sees the pins; only the author can set them. nil on older servers.
    var pinned_at: String? = nil
    /// Set when this post is attached to the workout that completed a mile made
    /// of several walks/runs — its stats are the day's combined figures and this
    /// is the per-leg breakdown behind them. nil/1 = an ordinary single run.
    var segment_count: Int?
    var segments: [RunSegment]?

    var id: String { post_id }

    /// Whether the server locked this post's photo (viewer hasn't run today).
    var isPhotoLocked: Bool { photo_locked == true }

    var hasAcceptedCoauthor: Bool { coauthor_user_id != nil && coauthor_status == "accepted" }

    var coauthorDisplayName: String {
        if let coauthor_username, !coauthor_username.isEmpty { return coauthor_username }
        if let coauthor_first_name, !coauthor_first_name.isEmpty { return coauthor_first_name }
        return "a friend"
    }

    /// Credited participants who actually accepted. Pending invites are shown
    /// only to the people involved, and the server already applies that rule.
    var acceptedCoauthors: [PostCoauthorItem] {
        (coauthors ?? []).filter { $0.status == "accepted" }
    }

    /// Three or more people on the post (author + 2+ coauthors), i.e. more than
    /// the legacy two-person collab header can express. Below this threshold
    /// the existing `hasAcceptedCoauthor` rendering stays in charge, so nothing
    /// about a normal collab changes.
    var isMultiCollab: Bool { acceptedCoauthors.count >= 2 }

    /// More than one slide on this card, because somebody else on the walk put
    /// their own photo on it. Drives the grid tile's "there's more in here"
    /// glyph — the same signal a carousel corner gives.
    ///
    /// Crew photos only, deliberately: the route slide would qualify too, but
    /// `route` is not part of the profile-grid projection (routes are jsonb and
    /// the grid never draws one), so claiming it from `include_route` alone
    /// would put the glyph on every indoor walk that has no trace at all.
    var hasExtraSlides: Bool {
        acceptedCoauthors.contains { ($0.media_url?.isEmpty == false) }
    }

    /// "Rob, Alex & Sam" up to three people, "Rob, Alex & 2 others" beyond —
    /// a byline that grows to eight names would push the timestamp off screen.
    var multiCollabByline: String {
        var names = [displayName]
        names.append(contentsOf: acceptedCoauthors.map(\.displayName))
        switch names.count {
        case 0, 1: return displayName
        case 2: return "\(names[0]) & \(names[1])"
        case 3: return "\(names[0]), \(names[1]) & \(names[2])"
        default:
            let remaining = names.count - 2
            return "\(names[0]), \(names[1]) & \(remaining) others"
        }
    }

    /// Decoded route polyline (nil when absent or degenerate).
    var routeCoordinates: [CLLocationCoordinate2D]? { decodeRouteCoordinates(route) }

    var displayName: String {
        if let username, !username.isEmpty { return username }
        if let first_name, !first_name.isEmpty { return first_name }
        return "Someone"
    }

    var mediaURL: URL? { ProfileImageService.fullImageURL(for: media_url) }

    /// The post's own PHOTO — nil on an AUTO card. An auto card is drawn live
    /// from the walk (route art / the indoor card), so its media is either
    /// nothing (current builds post none) or, on older cards, a baked picture
    /// of that same card, which must not be drawn as if someone took it: it
    /// froze the poster's line before the crew's synced, froze their outfit,
    /// and would sit a second, stale copy beside the live one. Every surface
    /// that shows "the post's picture" reads this, never `mediaURL`.
    var photoURL: URL? { is_auto == true ? nil : mediaURL }

    /// The FRONT & BACK twin, when this post has one. Withheld alongside the
    /// primary: the earn-to-view gate blanks `media_url` to "" and nulls this,
    /// and a flip offered from a lock would serve the very photo being held.
    var dualMediaURL: URL? {
        guard !media_url.isEmpty, let dual_media_url, !dual_media_url.isEmpty else { return nil }
        return ProfileImageService.fullImageURL(for: dual_media_url)
    }

    /// The run's story photo when present and distinct from the post media.
    var storyPhotoURL: URL? {
        guard let story_photo_url, story_photo_url != media_url else { return nil }
        return ProfileImageService.fullImageURL(for: story_photo_url)
    }

    /// The picture that fronts this post on `ownerId`'s profile grid. A buddy
    /// walk is ONE card, so a crew member who added their own photo has no
    /// post of their own — on THEIR grid the walk is theirs (the server files
    /// it there, not under Tagged) and must lead with the photo they took,
    /// not the first finisher's.
    func gridLeadPhotoURL(forOwner ownerId: String) -> URL? {
        if ownerId != user_id,
           let mine = acceptedCoauthors.first(where: { $0.user_id == ownerId })?.mediaURL {
            return mine
        }
        return storyPhotoURL ?? photoURL
    }

    /// Short "2h", "5m", "now" relative time from created_at.
    var relativeTime: String { RelativeTime.short(from: created_at) }
}

/// The author's Flamey on a post or feed entry: what they dressed him in
/// (`look`, the wire `{slot: id}` — null = basic) and his name (null =
/// "Flamey"). The whole block is null unless the author is on Fun, so its
/// PRESENCE is the signal. Lenient: a malformed look reads as basic.
struct AuthorFlamey: Codable, Equatable {
    var look: FlameyLookChoice?
    var name: String?

    init(look: FlameyLookChoice? = nil, name: String? = nil) {
        self.look = look
        self.name = name
    }

    private enum CodingKeys: String, CodingKey { case look, name }

    /// Never throws on a bad value: one odd field here must not fail the
    /// whole feed page it rides on.
    init(from decoder: Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        look = (try? c?.decodeIfPresent(FlameyLookChoice.self, forKey: .look)) ?? nil
        name = (try? c?.decodeIfPresent(String.self, forKey: .name)) ?? nil
    }

    /// His name, trimmed; nil = "Flamey".
    var displayName: String? {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }

    /// The author's look, resolved for a small (compact) surface. Only
    /// what they CHOSE is drawn (the server serves only owned items), plus
    /// the day's holiday outfit like every Flamey.
    func resolved(date: Date = Date(), detail: FlameyRenderDetail = .compact) -> FlameyLook {
        let choice = look ?? .basic
        return FlameyLook.resolve(owned: Set(choice.items), choice: choice, date: date, mood: [], detail: detail)
    }
}

/// Decode a backend `[[lat, lng], ...]` trace into map coordinates. Nil when
/// absent or degenerate (fewer than 2 valid points) — the single definition of
/// "drawable route" shared by post and feed-entry models.
func decodeRouteCoordinates(_ route: [[Double]]?) -> [CLLocationCoordinate2D]? {
    guard let route, route.count >= 2 else { return nil }
    let coords = route.compactMap { pair -> CLLocationCoordinate2D? in
        guard pair.count >= 2 else { return nil }
        return CLLocationCoordinate2D(latitude: pair[0], longitude: pair[1])
    }
    return coords.count >= 2 ? coords : nil
}

/// One author's worth of active stories in the rail (lazy-loaded on tap).
struct StoryGroup: Codable, Identifiable {
    let user_id: String
    let username: String?
    let first_name: String?
    let last_name: String?
    let profile_image_url: String?
    let story_count: Int
    let has_unviewed: Bool
    let latest_at: String
    /// Distinct author-local days ("yyyy-MM-dd") this group's stories span —
    /// drives the per-day viewing gate. Optional: absent from older servers.
    let story_local_dates: [String]?
    /// Author-local days with an unseen story — the ring lights only when one
    /// of these is a day the viewer can actually watch. Optional (older
    /// servers omit it → fall back to has_unviewed).
    let unviewed_local_dates: [String]?
    /// The author's newest story photo, for the Today board tile. nil on
    /// older servers, for auto-card-only stories, and when the server's photo
    /// gate withholds a friend's today picture.
    let preview_url: String?

    var id: String { user_id }

    var previewURL: URL? {
        guard let preview_url, !preview_url.isEmpty else { return nil }
        return ProfileImageService.fullImageURL(for: preview_url)
    }

    var displayName: String {
        if let username, !username.isEmpty { return username }
        if let first_name, !first_name.isEmpty { return first_name }
        return "Someone"
    }
}

struct FeedResponse: Decodable {
    let items: [PostItem]
    let next_before: String?
    /// The author's pinned posts, present only when the caller asked for them
    /// to be split out of `items` (see `fetchUserPosts(pinsSplit:)`) and only
    /// on the first page. Absent on every older server, hence the default.
    var pinned: [PostItem]? = nil
    var pin_limit: Int? = nil
}

/// One row of the unified feed: either a photo `post` or a raw `workout`
/// activity. Type-specific fields are nil for the other kind. Decodes the
/// backend's `id` into `entryId` (Identifiable's `id` combines kind + entryId).
struct FeedEntry: Codable, Identifiable {
    let kind: String            // "post" | "workout"
    let entryId: String
    let sort_ts: String
    let user_id: String
    let username: String?
    let first_name: String?
    let last_name: String?
    let profile_image_url: String?
    // post-only
    let media_url: String?
    /// FRONT & BACK's swapped arrangement — see `PostItem.dual_media_url`.
    /// Needs a CodingKeys case below like every other field here.
    let dual_media_url: String?
    /// Which corner the inset was baked into. CodingKeys case too.
    let dual_inset_corner: String?
    var caption: String?
    let stats_snapshot: PostStats?
    /// The run's story-only photo, when one exists — powers the photo/route
    /// flip on the feed card without duplicating the run in the feed.
    let story_photo_url: String?
    /// post-only: system-generated route/stats card (vs a deliberate post).
    let is_auto: Bool?
    /// post-only: is the route map on this card? The author's per-post choice,
    /// changeable after posting from the card's ⋯ menu — hence `var`, so the
    /// feed can reflect the change without a reload. Optional: older servers
    /// don't send it, and the menu item simply isn't offered then.
    var include_route: Bool?
    /// The entry's workout: the linked workout for posts (nil when unlinked
    /// or from an older backend), the workout itself for workout entries.
    let workout_id: String?
    // workout columns (workout_type is also set for posts via their run).
    // When this entry is the anchor of a mile completed across several walks,
    // these are the DAY's combined figures, not that one workout's.
    let workout_type: String?
    /// Entry/linked workout's feed role — display framing only ("daily_mile"
    /// = the goal-completing entry, "extra" = post-goal bonus miles).
    let feed_role: String?
    let distance: Double?
    let total_duration: Double?
    /// Moving-time display-pace divisor (rollup-aware on anchors). Absent on
    /// old rows and Watch/third-party syncs — fall back to total_duration.
    let moving_seconds: Double?
    let calories: Double?
    let steps: Int?
    /// How many walks/runs the daily mile was stitched together from. nil on an
    /// extra workout, 1 on an ordinary single-workout day, >1 when the user got
    /// there in several goes. Optional: older servers omit both of these.
    let segment_count: Int?
    /// The per-leg breakdown behind a `segment_count > 1` entry.
    let segments: [RunSegment]?
    /// Simplified GPS trace [[lat, lng], ...] for the entry's workout.
    let route: [[Double]]?
    /// The route's replay clock, beside it under the same gates. Nil on older
    /// servers and on routes uploaded before clients sent one. Listed in
    /// CodingKeys below like everything else here.
    let route_times: [Double]?
    let route_started_at: Double?
    /// Hide start & end — see `PostItem.route_trimmed`. Listed in CodingKeys.
    var route_trimmed: Bool? = nil
    /// The owner's competitions on the entry's day (both kinds). Nil = none.
    let competitions: [PostCompetitionRef]?
    /// The competition the poster stickered onto the photo, when they did.
    /// Post entries only. Same CodingKeys rule as everything here.
    let competition_id: String?
    /// The post's training tag (`PostTrainingTag`). Post entries only.
    let training_tag: String?
    /// Per-mile splits for the entry's workout — the indoor pace wave. Nil on
    /// older servers and stitched rollups (auto posts carry them now: their
    /// card is drawn live). Same CodingKeys rule as
    /// everything here: listed below, or Codable synthesis dies.
    let splits: [FeedSplit]?
    /// HealthKit's indoor flag — nil means UNKNOWN, never "outdoor".
    let is_indoor: Bool?
    /// Raw workout cards: the owner's streak on that day, on the walk that
    /// completed the day's mile AND every extra walk after it (posts carry
    /// theirs in `stats_snapshot`). nil from older servers and off-streak.
    let day_streak: Int?
    /// May the viewer launch this entry's flyover (author's
    /// flyover_visibility)? nil = older server ⇒ behave as before the gate.
    let flyover_allowed: Bool?
    /// OWNER-ONLY: recorded in Stealth Mode. nil = older server.
    let stealth: Bool?
    /// The author's Flamey (see `PostItem.author_flamey`). Needs its
    /// CodingKeys case below AND its line in `asPostItem()`.
    let author_flamey: AuthorFlamey?
    // shared
    let is_self: Bool
    var is_hyped: Bool
    var hype_count: Int?
    /// Server withheld this post's photo (viewer hasn't run today) — carried
    /// into the rendered PostItem so the card draws a lock.
    let photo_locked: Bool?
    /// Post shared inside the author's 10-minute window (server truth).
    ///
    /// Nothing renders it any more: once posting is GATED on that window, every
    /// post from a current build is fresh and the chip marked nothing. Kept
    /// because the server still sends it — decoding is where an unexpected key
    /// is free and a missing one isn't, and builds that predate the gate still
    /// draw the chip from it.
    var is_fresh: Bool?
    var comment_count: Int?
    /// The last two comments (see `PostItem.comment_preview`). Needs a
    /// CodingKeys case AND a line in `asPostItem()` — a field missing from
    /// either is silently absent on the card while the model looks correct.
    var comment_preview: [PostCommentPreview]? = nil
    // Collab post fields (post entries only; nil while pending unless viewer
    // is one of the two authors).
    var coauthor_user_id: String?
    var coauthor_status: String?
    var coauthor_username: String?
    var coauthor_first_name: String?
    var coauthor_last_name: String?
    var coauthor_profile_image_url: String?
    /// Only populated when the viewer IS the coauthor — see PostItem.
    var coauthor_on_profile: Bool?
    /// Sibling of the above, same rule: as the tagged coauthor, does this
    /// collab reach MY friends' feeds?
    var coauthor_on_feed: Bool?
    /// Everyone credited on a multi-person collab (a Buddy Walk), each with
    /// their own photo and route.
    ///
    /// This was MISSING, and the omission is why a buddy walk never looked
    /// like a group post in the feed: the server has sent the array since
    /// multi-collabs shipped, `PostItem` has always had somewhere to put it,
    /// and the unified feed — which is the feed — simply never decoded it, so
    /// every card fell back to the two-person scalar columns. A four-person
    /// walk rendered as "you & one friend".
    var coauthors: [PostCoauthorItem]?
    /// The walk's combined figures — "3.2 mi between us". Same CodingKeys
    /// rule as `coauthors` above: listed below, or Codable synthesis dies for
    /// the whole struct.
    var buddy_group: BuddyGroupStats?

    enum CodingKeys: String, CodingKey {
        case kind
        case entryId = "id"
        case sort_ts, user_id, username, first_name, last_name, profile_image_url
        case media_url, dual_media_url, dual_inset_corner
        case caption, stats_snapshot, story_photo_url, is_auto
        case include_route
        // With an explicit CodingKeys enum, EVERY stored property must be
        // listed (or defaulted) — a new field left out kills Codable
        // synthesis for the whole struct (Xcode Cloud build 413).
        case workout_id, workout_type, feed_role, distance, total_duration
        case moving_seconds, calories, steps, route, splits, is_indoor, flyover_allowed
        case day_streak
        case route_times, route_started_at, route_trimmed, competitions, competition_id
        case training_tag
        case stealth, author_flamey
        case segment_count, segments
        case is_self, is_hyped, hype_count, comment_count, comment_preview
        case photo_locked, is_fresh
        case coauthor_user_id, coauthor_status, coauthor_username
        case coauthor_first_name, coauthor_last_name, coauthor_profile_image_url
        case coauthor_on_profile, coauthor_on_feed
        case coauthors, buddy_group
    }

    var id: String { "\(kind)-\(entryId)" }
    var isPost: Bool { kind == "post" }

    /// Decoded route polyline (nil when absent or degenerate).
    var routeCoordinates: [CLLocationCoordinate2D]? { decodeRouteCoordinates(route) }

    var storyPhotoURL: URL? {
        guard let story_photo_url, story_photo_url != media_url else { return nil }
        return ProfileImageService.fullImageURL(for: story_photo_url)
    }

    var displayName: String {
        if let username, !username.isEmpty { return username }
        if let first_name, !first_name.isEmpty { return first_name }
        return "Someone"
    }

    var relativeTime: String { RelativeTime.short(from: sort_ts) }

    /// True when this entry's mile was completed across several walks/runs, so
    /// the card should explain the total rather than present it as one effort.
    var isStitchedMile: Bool { (segment_count ?? 1) > 1 }

    /// Render a post-kind entry through the existing PostCardView.
    func asPostItem() -> PostItem? {
        guard kind == "post", let media = media_url else { return nil }
        return PostItem(
            post_id: entryId, user_id: user_id, username: username,
            first_name: first_name, last_name: last_name,
            profile_image_url: profile_image_url, media_url: media,
            dual_media_url: dual_media_url, dual_inset_corner: dual_inset_corner,
            caption: caption,
            workout_id: workout_id, feed_role: feed_role,
            stats_snapshot: stats_snapshot, local_date: nil,
            share_to_feed: true, share_to_story: nil, story_expires_at: nil,
            created_at: sort_ts, is_auto: is_auto, include_route: include_route,
            workout_type: workout_type,
            route: route,
            route_times: route_times, route_started_at: route_started_at,
            route_trimmed: route_trimmed,
            competitions: competitions,
            competition_id: competition_id,
            training_tag: training_tag,
            splits: splits, is_indoor: is_indoor,
            flyover_allowed: flyover_allowed,
            stealth: stealth,
            author_flamey: author_flamey,
            story_photo_url: story_photo_url,
            is_self: is_self, is_hyped: is_hyped,
            hype_count: hype_count, comment_count: comment_count,
            comment_preview: comment_preview,
            is_viewed: nil, workout_on_feed: nil,
            photo_locked: photo_locked,
            coauthor_user_id: coauthor_user_id, coauthor_status: coauthor_status,
            coauthor_username: coauthor_username,
            coauthor_first_name: coauthor_first_name,
            coauthor_last_name: coauthor_last_name,
            coauthor_profile_image_url: coauthor_profile_image_url,
            coauthors: coauthors,
            buddy_group: buddy_group,
            coauthor_on_profile: coauthor_on_profile,
            coauthor_on_feed: coauthor_on_feed,
            segment_count: segment_count,
            segments: segments
        )
    }
}

struct UnifiedFeedResponse: Decodable {
    let items: [FeedEntry]
    let next_before: String?
}

/// One viewer of the caller's own story, with any emoji reaction they left.
struct StoryViewer: Codable, Identifiable {
    let user_id: String
    let username: String?
    let first_name: String?
    let last_name: String?
    let profile_image_url: String?
    let viewed_at: String
    let emoji: String?

    var id: String { user_id }

    var displayName: String {
        if let username, !username.isEmpty { return username }
        if let first_name, !first_name.isEmpty { return first_name }
        return "Someone"
    }

    var relativeTime: String { RelativeTime.short(from: viewed_at) }
}

struct StoryViewersResponse: Decodable {
    let viewers: [StoryViewer]
    let count: Int
}

/// One person who reacted to a story, for the bubble row shown to all viewers.
struct StoryReactor: Codable, Identifiable {
    let user_id: String
    let username: String?
    let first_name: String?
    let last_name: String?
    let profile_image_url: String?
    let emoji: String
    let created_at: String

    var id: String { user_id }

    var displayName: String {
        if let username, !username.isEmpty { return username }
        if let first_name, !first_name.isEmpty { return first_name }
        return "Someone"
    }
}

struct StoryReactorsResponse: Decodable {
    let reactors: [StoryReactor]
    let count: Int
}

/// Generic `{ ok: true }` / `{ accepted: ... }` acknowledgements.
private struct OKResponse: Decodable {
    let ok: Bool?
}

struct TermsStatus: Decodable {
    let accepted: Bool
    var accepted_at: String?
}

/// `GET /posts/window` — the server's view of what can go out now, in the same
/// two tiers `FreshPostWindowManager` keeps: `camera_open` is the ten-minute
/// countdown for a live capture, `photo_open` is the rest of the day for a
/// photo already taken on the walk.
///
/// The device's own state is what drives the UI; this exists to reconcile the
/// cases it can't see, chiefly a workout that synced while the app was closed.
/// `opened_at` is a backend `timestamptz`, so it's typed as a String and parsed
/// with fractional seconds — the `.iso8601` decoder can't read those and would
/// fail the whole payload.
struct PostWindowStatus: Decodable {
    /// The camera tier under its original name. Kept because it's what the
    /// field has always meant on the wire.
    let open: Bool
    /// Both optional so a client that ships ahead of the server deploy decodes
    /// rather than throwing; `cameraOpen`/`photoOpen` fall back to `open`,
    /// which is the pre-split behaviour (one tier, the countdown).
    let camera_open: Bool?
    let photo_open: Bool?
    let workout_id: String?
    let opened_at: String?
    let closes_at: String?
    let seconds_remaining: Double
    let mile_completed: Bool

    var cameraOpen: Bool { camera_open ?? open }
    var photoOpen: Bool { photo_open ?? open }

    var openedAtDate: Date? { BuddyDate.parse(opened_at) }
}

enum PostError: LocalizedError {
    case invalidURL
    case compressionFailed
    case notAuthenticated
    case uploadFailed(Int)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid URL"
        case .compressionFailed: return "Couldn't prepare that photo"
        case .notAuthenticated: return "You're signed out"
        case .uploadFailed(let code): return "Upload failed (\(code))"
        }
    }
}

// MARK: - Service

/// Stateless API surface for stories + the social feed. JSON calls go through
/// APIClient.fancyFetch (auto token refresh); the photo upload hand-rolls
/// multipart like ProfileImageService.
enum PostService {
    /// Percent-encoding for query-string VALUES (pagination cursors).
    /// `.urlQueryAllowed` leaves '+' literal, and the backend's query parser
    /// decodes a literal '+' as a SPACE — which corrupted the old
    /// "…12:34:56.123456+00" timestamp cursors and silently froze feed
    /// pagination after the first page. Encoding the reserved characters
    /// guarantees the cursor arrives byte-identical.
    private static let queryValueAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "+&=?")
        return set
    }()

    /// A `before=` query suffix for the given cursor, safely encoded.
    fileprivate static func beforeSuffix(_ before: String?) -> String {
        guard let before,
              let encoded = before.addingPercentEncoding(withAllowedCharacters: queryValueAllowed)
        else { return "" }
        return "&before=\(encoded)"
    }

    /// JPEG-encode a post image for upload, normalizing away formats that
    /// `UIImage.jpegData` silently rejects. Composer flattens (SwiftUI
    /// `ImageRenderer`) and modern iPhone camera captures are frequently
    /// wide-gamut / extended-range (Display P3, 16-bit float) bitmaps — and
    /// ImageIO's JPEG encoder can't write those, so `jpegData` returns nil and
    /// a perfectly valid photo dies with "Couldn't prepare that photo". Only
    /// HDR/wide-gamut source photos trip it, which is why it hit some users and
    /// not others. Redrawing into an opaque, standard-range sRGB bitmap first
    /// guarantees an encodable image without touching the happy path.
    private static func jpegDataForUpload(_ image: UIImage, quality: CGFloat = 0.85) -> Data? {
        if let data = image.jpegData(compressionQuality: quality) { return data }

        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = true
        format.scale = image.scale > 0 ? image.scale : 1
        // Force an 8-bit sRGB context; the source's P3/extended-range colors are
        // converted down as it draws, yielding a bitmap JPEG always accepts.
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        return renderer.jpegData(withCompressionQuality: quality) { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    /// Upload a flattened post photo (overlay already composited). Returns the
    /// server `media_url` to reference when creating the post.
    static func uploadMedia(_ image: UIImage) async throws -> String {
        guard let url = URL(string: "\(AppConfig.baseURL)/posts/media") else {
            throw PostError.invalidURL
        }
        guard let imageData = jpegDataForUpload(image) else {
            throw PostError.compressionFailed
        }
        guard let accessToken = TokenStore.accessToken else {
            throw PostError.notAuthenticated
        }

        let boundary = UUID().uuidString
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"image\"; filename=\"post.jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(imageData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw PostError.uploadFailed(0) }
        guard http.statusCode == 200 else { throw PostError.uploadFailed(http.statusCode) }

        struct MediaResponse: Decodable { let media_url: String }
        return try JSONDecoder().decode(MediaResponse.self, from: data).media_url
    }

    /// Create a post from an already-uploaded media_url. Throws APIError.apiError
    /// with code "mile_not_completed" / "terms_not_accepted" when gated, and
    /// APIError.conflict ("workout_already_posted") when the workout already has
    /// a live user post for that destination (one deliberate post per workout —
    /// delete the old one to post again).
    static func createPost(
        /// nil only for a LIVE auto card (`isAuto`), which has no picture:
        /// the key is omitted and the server stores none.
        mediaUrl: String?,
        /// FRONT & BACK: the swapped arrangement of the same two frames.
        /// Absent on every ordinary post, and an older server ignores the key
        /// entirely — in which case the post is simply the primary, which is
        /// already a complete picture with the inset baked into it.
        dualMediaUrl: String? = nil,
        /// Which corner the inset was BAKED into ("tr"/"tl"/"bl"/"br"). The
        /// feed card lays its swap target over a region of a photograph it
        /// did not draw, so it has to be told where the poster left it.
        /// Absent means the original top-trailing.
        dualInsetCorner: String? = nil,
        caption: String?,
        workoutId: String?,
        shareToFeed: Bool,
        shareToStory: Bool,
        stats: PostStats?,
        isAuto: Bool = false,
        includeRoute: Bool = true,
        coauthorUserId: String? = nil,
        // Buddy Walks: credit every participant. The backend writes both the
        // post_coauthors rows and the legacy scalar columns, so a shipped
        // client still renders a coherent two-person collab.
        coauthorUserIds: [String]? = nil,
        buddySessionId: String? = nil,
        // Where the photo came from. The server holds a live capture to the
        // 10 minutes after the walk and a camera-roll pick (or a story being
        // promoted) to the rest of the day. Omitted on the auto route/stats
        // card, which is exempt from both.
        photoSource: PostPhotoSource? = nil,
        // The competition the poster put on the photo via the sticker tray, so
        // a fellow member can tap the chip through to the standings. Sent only
        // when the sticker is actually ON — the server re-checks the author's
        // membership before storing it, and stores nothing when they aren't in
        // it, so this is a claim rather than an authorization.
        competitionId: String? = nil,
        // "hiit" / "plan" (`PostTrainingTag`), sent only with the composer's
        // switch on. An older server ignores it.
        trainingTag: String? = nil
    ) async throws -> PostItem {
        struct Body: Encodable {
            let media_url: String?
            let dual_media_url: String?
            let dual_inset_corner: String?
            let caption: String?
            let workout_id: String?
            let share_to_feed: Bool
            let share_to_story: Bool
            let stats_snapshot: PostStats?
            let is_auto: Bool
            let include_route: Bool
            let coauthor_user_id: String?
            let coauthor_user_ids: [String]?
            let buddy_session_id: String?
            let photo_source: String?
            let competition_id: String?
            let training_tag: String?
        }
        let bodyData = try JSONEncoder().encode(
            Body(
                media_url: mediaUrl,
                dual_media_url: dualMediaUrl,
                dual_inset_corner: dualInsetCorner,
                caption: caption,
                workout_id: workoutId,
                share_to_feed: shareToFeed,
                share_to_story: shareToStory,
                stats_snapshot: stats,
                is_auto: isAuto,
                include_route: includeRoute,
                coauthor_user_id: coauthorUserId,
                coauthor_user_ids: coauthorUserIds,
                buddy_session_id: buddySessionId,
                photo_source: photoSource?.rawValue,
                competition_id: competitionId,
                training_tag: trainingTag
            )
        )
        return try await APIClient.fancyFetch(
            endpoint: "/posts",
            method: .POST,
            body: bodyData,
            responseType: PostItem.self
        )
    }

    /// Put YOUR photo on a buddy walk's shared post.
    ///
    /// The other half of "one walk, one post". Everyone on the walk wants to
    /// share their picture of it; before this the only way to do that was to
    /// open a second post for the same walk, so a walk two people took filled
    /// the feed twice with the crew split across both cards. This lands the
    /// same photo on the card that already exists, as another slide.
    ///
    /// Idempotent — re-sending REPLACES your slide. Swapping your picture is
    /// editing your own contribution, not adding a second one.
    static func addCrewPhoto(
        postId: String,
        mediaUrl: String,
        caption: String? = nil,
        photoSource: PostPhotoSource?,
        /// FRONT & BACK's other frame for THIS slide — same contract as the
        /// author's, and re-sending without one drops it, because replacing
        /// your picture replaces the whole of it.
        dualMediaUrl: String? = nil,
        /// Which corner this slide's inset was baked into.
        dualInsetCorner: String? = nil
    ) async throws {
        struct Body: Encodable {
            let media_url: String
            let caption: String?
            let photo_source: String?
            let dual_media_url: String?
            let dual_inset_corner: String?
        }
        let bodyData = try JSONEncoder().encode(
            Body(
                media_url: mediaUrl,
                caption: caption,
                photo_source: photoSource?.rawValue,
                dual_media_url: dualMediaUrl,
                dual_inset_corner: dualInsetCorner
            )
        )
        _ = try await APIClient.fancyFetch(
            endpoint: "/posts/\(postId)/crew-photo",
            method: .PUT,
            body: bodyData,
            responseType: OKResponse.self
        )
    }

    /// Edit the caption on YOUR OWN slide of a buddy walk's shared post.
    ///
    /// The author has always been able to edit theirs; a credited participant
    /// could only ever type one in the composer at the moment they added the
    /// photo, so anyone who didn't — or whose build predates per-slide
    /// captions — had a picture on the card that could never carry their
    /// words. Not the same call as `addCrewPhoto`: the photo is already there
    /// and is not re-sent, which is also why the server doesn't charge this
    /// the posting window.
    static func setCrewCaption(postId: String, caption: String?) async throws {
        struct Body: Encodable { let caption: String? }
        let bodyData = try JSONEncoder().encode(Body(caption: caption))
        _ = try await APIClient.fancyFetch(
            endpoint: "/posts/\(postId)/crew-photo",
            method: .PATCH,
            body: bodyData,
            responseType: OKResponse.self
        )
    }

    static func fetchStoriesRail() async throws -> [StoryGroup] {
        try await APIClient.fancyFetch(endpoint: "/posts/stories", responseType: [StoryGroup].self)
    }

    static func fetchUserStories(userId: String) async throws -> [PostItem] {
        try await APIClient.fancyFetch(endpoint: "/posts/stories/\(userId)", responseType: [PostItem].self)
    }

    static func markStoryViewed(postId: String) async throws {
        _ = try await APIClient.fancyFetch(
            endpoint: "/posts/stories/\(postId)/view",
            method: .POST,
            responseType: OKResponse.self
        )
    }

    /// Who saw the caller's own story, with any emoji reactions (reactors first).
    static func storyViewers(postId: String) async throws -> StoryViewersResponse {
        try await APIClient.fancyFetch(
            endpoint: "/posts/stories/\(postId)/viewers",
            responseType: StoryViewersResponse.self
        )
    }

    /// Everyone who reacted to a story — visible to any circle viewer, for the
    /// reaction-bubble row (not just the author's private viewers list).
    static func storyReactors(postId: String) async throws -> StoryReactorsResponse {
        try await APIClient.fancyFetch(
            endpoint: "/posts/stories/\(postId)/reactions",
            responseType: StoryReactorsResponse.self
        )
    }

    /// Emoji-react to a friend's story. Re-reacting swaps the emoji.
    static func reactToStory(postId: String, emoji: String) async throws {
        struct Body: Encodable { let emoji: String }
        let bodyData = try JSONEncoder().encode(Body(emoji: emoji))
        _ = try await APIClient.fancyFetch(
            endpoint: "/posts/stories/\(postId)/react",
            method: .POST,
            body: bodyData,
            responseType: OKResponse.self
        )
    }

    /// The caller's own post photos from this day in past years — fuel for
    /// the "On this day" memories surface.
    static func fetchPostMemories() async throws -> [PostItem] {
        struct MemoriesResponse: Decodable { let items: [PostItem] }
        return try await APIClient.fancyFetch(
            endpoint: "/posts/memories",
            responseType: MemoriesResponse.self
        ).items
    }

    /// One page of the feed. Pass the previous page's `next_before` to paginate.
    static func fetchFeed(before: String? = nil) async throws -> FeedResponse {
        let endpoint = "/posts/feed?limit=20" + beforeSuffix(before)
        return try await APIClient.fancyFetch(endpoint: endpoint, responseType: FeedResponse.self)
    }

    /// The unified feed: photo posts + workout activity interleaved, paginated.
    static func fetchUnifiedFeed(before: String? = nil) async throws -> UnifiedFeedResponse {
        let endpoint = "/posts/feed/unified?limit=20" + beforeSuffix(before)
        return try await APIClient.fancyFetch(endpoint: endpoint, responseType: UnifiedFeedResponse.self)
    }

    /// ONE post, shaped exactly like its feed entry. Backs opening a post
    /// directly from a link or a notification — a post can be far older than
    /// anything the feed has paged in, so there is nothing to scroll to.
    /// Throws `APIError.notFound` when it's deleted or not visible to the
    /// caller (the server deliberately doesn't distinguish the two).
    static func fetchPost(postId: String) async throws -> FeedEntry {
        try await APIClient.fancyFetch(
            endpoint: "/posts/\(postId)",
            responseType: FeedEntry.self
        )
    }

    /// A user's permanent posts for the Instagram-style profile grid.
    /// `includeStories` (own profile only — the server enforces it) also
    /// returns story-only posts whose run isn't on the feed, so the owner can
    /// review and promote them.
    static func fetchUserPosts(
        userId: String,
        before: String? = nil,
        includeStories: Bool = false,
        sort: PostGridSort = .newest,
        filter: PostGridFilter = .all,
        // Pins come back inline unless this is set, which is what keeps a
        // pinned post visible to any caller that doesn't know about pins.
        pinsSplit: Bool = false
    ) async throws -> FeedResponse {
        var endpoint = "/posts/user/\(userId)?limit=24" + beforeSuffix(before)
        if includeStories { endpoint += "&include_stories=true" }
        if sort != .newest { endpoint += "&sort=\(sort.rawValue)" }
        if filter != .all { endpoint += "&filter=\(filter.rawValue)" }
        if pinsSplit { endpoint += "&pins=split" }
        return try await APIClient.fancyFetch(endpoint: endpoint, responseType: FeedResponse.self)
    }

    /// Pin / unpin one of YOUR OWN posts to the top of your grid.
    /// Throws `APIError.conflict` once `PostGridPreferences.pinLimit` are set —
    /// the cap is a choice to make, not a pin to silently evict.
    static func setPostPinned(postId: String, pinned: Bool) async throws {
        struct Body: Encodable { let pinned: Bool }
        let bodyData = try JSONEncoder().encode(Body(pinned: pinned))
        _ = try await APIClient.fancyFetch(
            endpoint: "/posts/\(postId)/pin",
            method: .POST,
            body: bodyData,
            responseType: OKResponse.self
        )
    }

    /// Posts a user is TAGGED in — visible collabs + caption @mentions —
    /// for the profile's Instagram-style "Tagged" tab.
    static func fetchUserTaggedPosts(
        userId: String,
        before: String? = nil
    ) async throws -> FeedResponse {
        let endpoint = "/posts/user/\(userId)/tagged?limit=24" + beforeSuffix(before)
        return try await APIClient.fancyFetch(endpoint: endpoint, responseType: FeedResponse.self)
    }

    /// Accept (true) or decline/leave (false) a collab-post invite.
    static func respondToCoauthor(postId: String, accept: Bool) async throws {
        struct Body: Encodable { let accept: Bool }
        let bodyData = try JSONEncoder().encode(Body(accept: accept))
        _ = try await APIClient.fancyFetch(
            endpoint: "/posts/\(postId)/coauthor",
            method: .POST,
            body: bodyData,
            responseType: OKResponse.self
        )
    }

    /// Pin a collab I'm tagged in on or off MY profile grid. Nothing else
    /// moves: the tag stays live, the post stays in my Tagged tab, on the
    /// author's grid, and in every feed it already reached. Distinct from
    /// `respondToCoauthor(accept: false)`, which severs the tag outright.
    static func setCoauthorOnProfile(postId: String, onProfile: Bool) async throws {
        struct Body: Encodable { let on_profile: Bool }
        let bodyData = try JSONEncoder().encode(Body(on_profile: onProfile))
        _ = try await APIClient.fancyFetch(
            endpoint: "/posts/\(postId)/coauthor/profile",
            method: .POST,
            body: bodyData,
            responseType: OKResponse.self
        )
    }

    /// As the tagged coauthor: does this collab reach MY friends' feeds?
    ///
    /// Deliberately separate from `setCoauthorOnProfile` — "keep it off my
    /// grid" and "don't put it in my friends' feeds" are different asks, and
    /// bundling them would make quieting the broadcast cost you the credit.
    /// Turning it off removes nothing else: the tag stays, the author's own
    /// circle keeps the post, and I still see it myself.
    static func setCoauthorOnFeed(postId: String, onFeed: Bool) async throws {
        struct Body: Encodable { let on_feed: Bool }
        let bodyData = try JSONEncoder().encode(Body(on_feed: onFeed))
        _ = try await APIClient.fancyFetch(
            endpoint: "/posts/\(postId)/coauthor/feed",
            method: .POST,
            body: bodyData,
            responseType: OKResponse.self
        )
    }

    /// As a credited participant: is MY route drawn on this post?
    /// `nil` restores "follow my global Share route maps setting", which is
    /// what every crew photo starts as.
    static func setCoauthorRoute(postId: String, includeRoute: Bool?) async throws {
        struct Body: Encodable { let include_route: Bool? }
        let bodyData = try JSONEncoder().encode(Body(include_route: includeRoute))
        _ = try await APIClient.fancyFetch(
            endpoint: "/posts/\(postId)/coauthor/route",
            method: .POST,
            body: bodyData,
            responseType: OKResponse.self
        )
    }

    /// Add or withdraw the route map on one of your own posts, after posting.
    ///
    /// The route is otherwise the only part of a post you can only decide
    /// BEFORE sharing, and it's the part people most often want back. The
    /// trace itself is untouched — this withdraws the slide, and turning it
    /// back on restores it.
    static func setPostIncludeRoute(postId: String, includeRoute: Bool) async throws {
        struct Body: Encodable { let include_route: Bool }
        let bodyData = try JSONEncoder().encode(Body(include_route: includeRoute))
        _ = try await APIClient.fancyFetch(
            endpoint: "/posts/\(postId)",
            method: .PATCH,
            body: bodyData,
            responseType: OKResponse.self
        )
    }

    // MARK: - Story Highlights

    /// Someone's highlight rail (the circles above their grid).
    static func fetchHighlights(userId: String) async throws -> [PostHighlight] {
        struct Response: Decodable { let items: [PostHighlight] }
        return try await APIClient.fancyFetch(
            endpoint: "/posts/highlights/\(userId)",
            responseType: Response.self
        ).items
    }

    /// One highlight, opened. Members come back in the owner's chosen order,
    /// already filtered to what this viewer may see.
    static func fetchHighlight(highlightId: String) async throws -> PostHighlightDetail {
        try await APIClient.fancyFetch(
            endpoint: "/posts/highlights/detail/\(highlightId)",
            responseType: PostHighlightDetail.self
        )
    }

    /// One member of a highlight on the wire: a post, and which face of it.
    ///
    /// Sent alongside `post_ids` rather than instead of it. The server reads
    /// `slides` when it is there and `post_ids` otherwise, so a server that
    /// predates faces still gets a usable list — it de-duplicates, so a walk
    /// kept under two faces lands there once, as the whole post. Degrading to
    /// the walk itself is right; sending no `post_ids` at all would make the
    /// save fail outright against that server.
    struct HighlightSlideRef: Encodable {
        let post_id: String
        let slide_key: String

        init(postId: String, slideKey: HighlightSlideKey) {
            post_id = postId
            slide_key = slideKey.wireValue
        }
    }

    /// Create a highlight from posts you posted or were on. `slides` order IS
    /// the order.
    ///
    /// `coverImageUrl` is a media_url from `uploadMedia` — a cover picked from
    /// the camera roll, which outranks `coverPostId` server-side.
    @discardableResult
    static func createHighlight(
        title: String,
        slides: [HighlightSlideRef],
        coverPostId: String? = nil,
        coverImageUrl: String? = nil
    ) async throws -> String {
        struct Body: Encodable {
            let title: String
            let post_ids: [String]
            let slides: [HighlightSlideRef]
            let cover_post_id: String?
            let cover_image_url: String?
        }
        struct Response: Decodable { let highlight_id: String }
        let bodyData = try JSONEncoder().encode(
            Body(
                title: title,
                post_ids: slides.map(\.post_id),
                slides: slides,
                cover_post_id: coverPostId,
                cover_image_url: coverImageUrl
            )
        )
        return try await APIClient.fancyFetch(
            endpoint: "/posts/highlights",
            method: .POST,
            body: bodyData,
            responseType: Response.self
        ).highlight_id
    }

    /// Rename, re-cover or re-order. `slides` is the list you want to END UP
    /// with — adding, removing and reordering are all the same call, because a
    /// drag-to-reorder UI can't honestly produce anything else.
    ///
    /// `coverImageUrl` has three states and the encoder is why they're spelled
    /// this way: nil is omitted from the body (leave the uploaded cover as it
    /// is), a media_url replaces it, and the EMPTY STRING clears it so the
    /// cover falls back to a post inside the highlight.
    static func updateHighlight(
        highlightId: String,
        title: String? = nil,
        slides: [HighlightSlideRef]? = nil,
        coverPostId: String? = nil,
        coverImageUrl: String? = nil
    ) async throws {
        struct Body: Encodable {
            let title: String?
            let post_ids: [String]?
            let slides: [HighlightSlideRef]?
            let cover_post_id: String?
            let cover_image_url: String?
        }
        let bodyData = try JSONEncoder().encode(
            Body(
                title: title,
                post_ids: slides?.map(\.post_id),
                slides: slides,
                cover_post_id: coverPostId,
                cover_image_url: coverImageUrl
            )
        )
        _ = try await APIClient.fancyFetch(
            endpoint: "/posts/highlights/\(highlightId)",
            method: .PATCH,
            body: bodyData,
            responseType: OKResponse.self
        )
    }

    /// Delete the grouping. The posts inside are untouched.
    static func deleteHighlight(highlightId: String) async throws {
        _ = try await APIClient.fancyFetch(
            endpoint: "/posts/highlights/\(highlightId)",
            method: .DELETE,
            responseType: OKResponse.self
        )
    }

    /// The caller's own recent posts keyed by workout id — the ONE batched
    /// lookup every past-workout list uses to badge a photo and preview it.
    ///
    /// Three screens had grown their own copy of this loop with different page
    /// counts, which is how the same walk could badge a photo on one list and
    /// not on another. Best effort by contract: a failed page stops the walk
    /// and returns what landed, because a missing badge is a smaller wrong
    /// than an error state on a list of workouts.
    static func fetchOwnPostsByWorkout(userId: String, pages: Int) async -> [String: PostItem] {
        var map: [String: PostItem] = [:]
        var before: String? = nil
        for _ in 0..<max(1, pages) {
            guard let page = try? await fetchUserPosts(
                userId: userId, before: before, includeStories: true
            ) else { break }
            for post in page.items {
                guard let wid = post.workout_id, map[wid] == nil else { continue }
                map[wid] = post
            }
            guard let next = page.next_before else { break }
            before = next
        }
        return map
    }

    /// The caller's own post (feed or story-only) linked to a workout, if any.
    /// Scans the first few pages of own posts — Recent Workouts surfaces
    /// recent runs, so the match is nearly always on page one.
    static func fetchOwnPostForWorkout(workoutId: String, userId: String) async throws -> PostItem? {
        var before: String? = nil
        for _ in 0..<3 {
            let page = try await fetchUserPosts(userId: userId, before: before, includeStories: true)
            if let match = page.items.first(where: { $0.workout_id == workoutId }) { return match }
            guard let next = page.next_before else { return nil }
            before = next
        }
        return nil
    }

    /// Edit a post's caption. Pass nil (or whitespace) to clear it.
    static func updateCaption(postId: String, caption: String?) async throws {
        struct Body: Encodable { let caption: String }
        // The server trims and stores "" as NULL, so an empty string clears.
        let bodyData = try JSONEncoder().encode(Body(caption: caption ?? ""))
        _ = try await APIClient.fancyFetch(
            endpoint: "/posts/\(postId)",
            method: .PATCH,
            body: bodyData,
            responseType: OKResponse.self
        )
    }

    /// Promote a story-only post onto the feed in place (keeps its original
    /// date, media, and stats). Throws APIError.conflict
    /// ("workout_already_posted") when the run already has a deliberate feed
    /// post.
    static func addPostToFeed(postId: String) async throws {
        struct Body: Encodable { let add_to_feed: Bool }
        let bodyData = try JSONEncoder().encode(Body(add_to_feed: true))
        _ = try await APIClient.fancyFetch(
            endpoint: "/posts/\(postId)",
            method: .PATCH,
            body: bodyData,
            responseType: OKResponse.self
        )
    }

    static func deletePost(postId: String) async throws {
        _ = try await APIClient.fancyFetch(
            endpoint: "/posts/\(postId)",
            method: .DELETE,
            responseType: OKResponse.self
        )
    }

    static func reportPost(postId: String, reason: String, details: String?) async throws {
        struct Body: Encodable {
            let reason: String
            let details: String?
        }
        let bodyData = try JSONEncoder().encode(Body(reason: reason, details: details))
        _ = try await APIClient.fancyFetch(
            endpoint: "/posts/\(postId)/report",
            method: .POST,
            body: bodyData,
            responseType: OKResponse.self
        )
    }

    /// The server's posting window. See `PostWindowStatus`.
    static func postWindow() async throws -> PostWindowStatus {
        try await APIClient.fancyFetch(
            endpoint: "/posts/window",
            responseType: PostWindowStatus.self
        )
    }

    static func termsStatus() async throws -> TermsStatus {
        // Pin the cache key BEFORE the await: if the account switches while
        // the request is in flight, the response must land under the user
        // who made it, not whoever is signed in when it returns.
        let cacheKey = termsCacheKey(userId: currentUserId)
        let status: TermsStatus = try await APIClient.fancyFetch(
            endpoint: "/posts/terms",
            responseType: TermsStatus.self
        )
        UserDefaults.standard.set(status.accepted, forKey: cacheKey)
        return status
    }

    @discardableResult
    static func acceptTerms() async throws -> TermsStatus {
        let cacheKey = termsCacheKey(userId: currentUserId)
        let status: TermsStatus = try await APIClient.fancyFetch(
            endpoint: "/posts/terms/accept",
            method: .POST,
            responseType: TermsStatus.self
        )
        UserDefaults.standard.set(status.accepted, forKey: cacheKey)
        return status
    }

    // MARK: Community-guidelines acceptance cache

    /// Same accessor the sibling services (WorkoutService, FriendService…)
    /// keep for the logged-in backend user id.
    private static var currentUserId: String? {
        UserDefaults.standard.string(forKey: "backendUserId")
    }

    /// Local memo of the server-side guidelines acceptance so composer gates
    /// can decide instantly (and offline) instead of blocking on a round-trip.
    /// The server stays the source of truth: every termsStatus/acceptTerms
    /// response refreshes it, and a `terms_not_accepted` publish rejection
    /// clears it. Keyed per backend user so account switches can't leak an
    /// acceptance across users.
    private static func termsCacheKey(userId: String?) -> String {
        "post.terms.accepted.\(userId ?? "anon")"
    }

    static var termsAcceptedCached: Bool {
        UserDefaults.standard.bool(forKey: termsCacheKey(userId: currentUserId))
    }

    static func cacheTermsAccepted(_ accepted: Bool) {
        UserDefaults.standard.set(accepted, forKey: termsCacheKey(userId: currentUserId))
    }
}

/// Blocking is broader than posts (it tears down friendship too), so it lives
/// in its own small service hitting /blocks.
enum BlockService {
    private struct OK: Decodable { let ok: Bool? }

    static func block(userId: String) async throws {
        _ = try await APIClient.fancyFetch(endpoint: "/blocks/\(userId)", method: .POST, responseType: OK.self)
    }

    static func unblock(userId: String) async throws {
        _ = try await APIClient.fancyFetch(endpoint: "/blocks/\(userId)", method: .DELETE, responseType: OK.self)
    }

    /// Someone this user blocked. `blockedAt` is whole-second ISO (the
    /// server formats it), so it's safe to parse with `.iso8601`.
    struct BlockedUser: Decodable, Identifiable, Equatable {
        let userId: String
        let username: String?
        let firstName: String?
        let lastName: String?
        let profileImageUrl: String?
        let blockedAt: String?

        var id: String { userId }

        var displayName: String {
            let full = [firstName, lastName].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " ")
            if !full.isEmpty { return full }
            return username ?? "Someone"
        }

        enum CodingKeys: String, CodingKey {
            case userId = "user_id"
            case username
            case firstName = "first_name"
            case lastName = "last_name"
            case profileImageUrl = "profile_image_url"
            case blockedAt = "blocked_at"
        }
    }

    private struct BlockedList: Decodable { let users: [BlockedUser] }

    /// Who this user has blocked, newest first (never who blocked them).
    static func list() async throws -> [BlockedUser] {
        try await APIClient.fancyFetch(endpoint: "/blocks", responseType: BlockedList.self).users
    }
}

// MARK: - Relative time helper

enum RelativeTime {
    private static let parser: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let parserNoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Parsed timestamps, keyed by the string they came from.
    ///
    /// `NSCache` because this is read from view bodies on the main thread and
    /// from the odd background helper, and it evicts itself under memory
    /// pressure — an unbounded dictionary of every timestamp the feed has ever
    /// loaded is not worth the milliseconds.
    private static let cache: NSCache<NSString, NSDate> = {
        let c = NSCache<NSString, NSDate>()
        c.countLimit = 2_000
        return c
    }()

    /// An `ISO8601DateFormatter` parse is not cheap, and the feed asks for the
    /// same answer over and over: `PostCardView` parses `created_at` three
    /// times per card and `ActivityCardView` parses `sort_ts` four times, on
    /// every body evaluation, for every card on screen. Memoised, because the
    /// same string always yields the same date.
    static func date(from iso: String) -> Date? {
        let key = iso as NSString
        if let hit = cache.object(forKey: key) { return hit as Date }
        guard let parsed = parser.date(from: iso) ?? parserNoFrac.date(from: iso) else {
            return nil
        }
        cache.setObject(parsed as NSDate, forKey: key)
        return parsed
    }

    /// "now", "5m", "2h", "3d" — compact age for feed/story headers.
    static func short(from iso: String) -> String {
        guard let date = date(from: iso) else { return "" }
        let seconds = max(0, Date().timeIntervalSince(date))
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        if seconds < 86_400 { return "\(Int(seconds / 3600))h" }
        return "\(Int(seconds / 86_400))d"
    }
}
