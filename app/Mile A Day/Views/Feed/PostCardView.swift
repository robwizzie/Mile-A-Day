import SwiftUI
import CoreLocation

/// A single post in the social feed: author header, media, caption, the
/// hype/comment/share row with a quiet streak · competition line, and a report/block/delete
/// menu. The media has two FACES behind a PHOTO | MAP toggle in its corner:
/// the photo (a swipeable carousel when the run has more than one — the
/// author's, the crew's) leads, and the map (the route with its stats band,
/// or the indoor card when there is no trace) is one tap away. The Flyover
/// chip rides the map face.
///
/// Media interactions are Instagram's: pinch a photo to zoom it in place
/// (no modal — it floats over the UI and springs back), and double-tap a
/// friend's photo to hype it with a clap burst.
struct PostCardView: View {
    let post: PostItem
    /// The run's story-only photo, when different from the post media.
    var storyPhotoURL: URL? = nil
    /// Whose crew slide leads the photo face. nil = the viewer's (`myPhotoFirst`);
    /// a profile grid passes its OWNER, so their walk opens on their photo.
    var leadPhotoUserId: String? = nil
    var isHyping: Bool = false
    /// Daily hype allowance spent (never true for unlimited roles) — dims the
    /// unspent Hype button, same as the friends list.
    var isOutOfHypes: Bool = false
    let onHype: () -> Void
    let onReport: () -> Void
    let onBlock: () -> Void
    let onDelete: () -> Void
    /// Own posts: opens the caption editor (hidden from the menu when nil).
    var onEditCaption: (() -> Void)? = nil
    /// A buddy walk you're credited on: the words under YOUR OWN slide. Not
    /// `onEditCaption` — that one edits the post's caption, which belongs to
    /// the author and is not this person's to change.
    var onEditMyCollabCaption: (() -> Void)? = nil
    /// Tap the author's avatar or name to open their profile.
    var onTapAuthor: (() -> Void)? = nil
    /// Tap the collab coauthor's avatar or name to open THEIR profile —
    /// Instagram behavior: each tagged name on a collab post routes to its own
    /// person, not the primary author.
    var onTapCoauthor: (() -> Void)? = nil
    /// A credited crew member on a buddy walk, tapped from the crew list that
    /// the multi-person byline opens. Nil leaves the list read-only.
    var onTapCrewMember: ((PostCoauthorItem) -> Void)? = nil
    /// Tap an @mention inside the caption — called with the mentioned
    /// username (lowercased, without the '@') to open that user's profile.
    var onTapMention: ((String) -> Void)? = nil
    /// Tap the hype tally to see who hyped (Instagram-likes style).
    var onTapHypeCount: (() -> Void)? = nil
    /// Open the Instagram-style comments sheet.
    var onOpenComments: (() -> Void)? = nil
    /// Non-nil when the CURRENT user is this post's pending coauthor —
    /// shows the Accept/Decline collab banner. Called with accept/decline.
    var onRespondCoauthor: ((Bool) -> Void)? = nil
    /// Copy/share a link to this post. Offered on every post, own or not —
    /// the link's landing page shows nothing the recipient isn't already
    /// entitled to (see PostShareLink).
    var onShare: (() -> Void)? = nil
    /// Accepted coauthor: leave this post (remove self as coauthor).
    var onLeaveCollab: (() -> Void)? = nil
    /// Accepted coauthor: pin this collab on/off MY profile grid, called with
    /// the new value. The lighter sibling of `onLeaveCollab` — the tag stays,
    /// only my grid changes. Wired alongside it; the menu still gates on the
    /// server having sent `coauthor_on_profile`.
    var onSetCollabOnProfile: ((Bool) -> Void)? = nil
    /// Accepted coauthor: does this collab reach MY friends' feeds? Deliberately
    /// a third switch rather than folded into the grid one — "keep it off my
    /// grid" and "don't put it in my friends' feeds" are different asks, and a
    /// user who only wants the second shouldn't have to give up the tag.
    /// Gated on the server having sent `coauthor_on_feed`.
    var onSetCollabOnFeed: ((Bool) -> Void)? = nil
    /// Credited participant: is MY route drawn on this post? Overrides my
    /// global "Share route maps" for this one card. Gated on my own row
    /// actually being in `coauthors`.
    var onSetMyCollabRoute: ((Bool) -> Void)? = nil
    /// Author: add or withdraw the route map slide after posting.
    var onSetIncludeRoute: ((Bool) -> Void)? = nil
    /// Tap the stickered competition's chip to open its standings. Wired by
    /// the SURFACE, like every other navigation closure here — a host that is
    /// itself inside a sheet has to dismiss before routing, which the card
    /// can't do for it. Unwired, the chip falls back to the Compete tab,
    /// which is right for the feed and every other full-screen host.
    var onOpenCompetition: ((String) -> Void)? = nil

    @State private var hypeBurst = 0
    /// The legend chip that was tapped: that walker's line leads, the rest
    /// dim. `"author"` for the poster, else a coauthor's user id.
    @State private var highlightedRouteId: String? = nil
    /// Collapses the same physical double-tap arriving from two recognizers
    /// (the card-level SwiftUI gesture AND the zoom host's UIKit one) into a
    /// single burst + hype.
    @State private var lastDoubleTapAt = Date.distantPast
    /// Set by the route slide's Flyover chip; item-based so the cover can't
    /// race a stale value (the fullScreenCover rule in ios.md).
    @State private var flyoverLaunch: FlyoverLaunch?
    /// The media page on screen: the photo face's slides come first, the map
    /// face is the last page. Both the PHOTO | MAP toggle and a swipe move it.
    @State private var mediaPage = 0
    @State private var showCrew = false
    @State private var showSplits = false
    /// The art card's ghost-map snapshot, kept for the pinch-zoom composite
    /// (same contract the map view had).
    @State private var routeArtSnapshot: RouteMapSnapshot?
    /// Paper-plane route share payload: same rendered route image the old map
    /// chip shared, just moved into the Instagram-style action row.
    /// Own post tapped Share — the story studio, built from this card.
    @State private var storyShare: MADStoryContent?
    /// True if the current user is the post author.
    private var isMine: Bool {
        post.is_self
    }
    /// One of my own solo posts that can move onto a buddy walk's shared post
    /// (`WalkMoveOffer`); set by the menu, confirmed in `WalkMovePrompt`.
    @ObservedObject private var walkMove = WalkMoveOffer.shared
    @State private var walkMoveAsk: WalkMoveOption?

    /// My own row among the credited participants, if I'm one of them. The
    /// server only fills a participant's private switches (`on_feed`,
    /// `include_route`) on their OWN row, so this is the only row worth
    /// reading them from.
    private var myCoauthorRow: PostCoauthorItem? {
        guard let me = UserDefaults.standard.string(forKey: "backendUserId") else { return nil }
        return post.acceptedCoauthors.first { $0.user_id == me }
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The caption / comment-preview size. It is a SIZE, not a `madFont`,
    /// because the name and @mention runs carry their own font inside the
    /// AttributedString and have to be handed the same scaled value.
    @MADScaledMetric(relativeTo: .subheadline) private var captionSize: CGFloat = 14

    @Environment(\.feedCardChrome) private var chrome
    @Environment(\.feedMediaCornerRadius) private var mediaRadius

    /// Stacked (Feed tab): media runs edge to edge and only the text rows sit
    /// on the gutter. Boxed: the surface's own inset already does that.
    private var textInset: CGFloat { chrome == .stacked ? FeedLayout.gutter : 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: FeedLayout.rowGap) {
            header
                // A tap on the training chip explains it (the chip sits inside the
                // author button's label, so the tap target is laid over it).
                .modifier(PostTrainingTagTapLayer(tag: PostTrainingTag(post.training_tag)))
                .padding(.horizontal, textInset)
            // Instagram behavior: double-tap ANYWHERE on the post body —
            // photo, route map, stats, caption, or the space between — hypes.
            // `simultaneousGesture` so single taps (paging dots, horizontal
            // swipes, pinch zoom) are untouched. The header and footer stay
            // out so double-tapping a button can't hype by accident.
            VStack(alignment: .leading, spacing: MADTheme.Spacing.sm) {
                media
                // The names-to-colours key belongs to the map, so it shows only
                // while the map face is up — under it rather than on it, since
                // the stats band owns the bottom of that face.
                if currentFace == .map {
                    crewRouteLegend
                        .padding(.horizontal, textInset)
                }
                // The header shows the day's combined mile when this post is
                // attached to the workout that completed one made of several
                // walks; without the breakdown that total looks like a single run.
                if let segments = post.segments, segments.count > 1 {
                    MileSegmentStrip(
                        segments: segments,
                        accent: ActivityCardView.color(post.workout_type)
                    )
                    .padding(.horizontal, textInset)
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(
                TapGesture(count: 2).onEnded { doubleTapHype() }
            )
            if onRespondCoauthor != nil {
                coauthorInviteBanner
                    .padding(.horizontal, textInset)
            }
            footer
                .padding(.horizontal, textInset)
        }
        // Boxed on detail screens, stacked on the Feed tab (`FeedLayout`).
        .modifier(FeedCardSurface(chrome: chrome))
        // Dynamic Type: the card's chrome (header, controls, footer, captions,
        // comments) scales; the MEDIA does not — its faces carry no madFont
        // text, and the indoor card is also baked by ImageRenderer for zoom.
        // Applied above the presentations so the flyover and the share studio
        // don't inherit it.
        .madTypeCap(.madCardCap)
        .fullScreenCover(item: $flyoverLaunch) { launch in
            RouteFlyoverPlayerView(launch: launch)
        }
        .sheet(item: $storyShare) { content in
            ShareStudioView(content: content,
                            link: post.share_to_feed == false
                                ? nil : PostShareLink.url(for: post.post_id))
        }
        .modifier(WalkMovePrompt(post: post, asking: $walkMoveAsk))
    }

    /// "Walk · 1.08 mi · 2d" under the name: what it was (in the walk-blue /
    /// run-red language), how far, how long ago. The distance carries the feed
    /// role's framing ("+0.14 mi extra" once the goal was already banked), so
    /// the numbers no longer need a chip row of their own.
    private var subtitleLine: some View {
        HStack(spacing: 4) {
            Image(systemName: ActivityCardView.icon(post.workout_type, paceSecondsPerMile: post.stats_snapshot?.pace))
                .madFont(size: 10, weight: .bold)
                .foregroundColor(ActivityCardView.color(post.workout_type))
            Text(headerSubtitle)
                .madFont(size: 12, weight: .medium, design: .rounded)
                .foregroundColor(.white.opacity(0.5))
                // "Walk · 1.08 mi · 2d" beside a 40pt avatar: at accessibility
                // sizes one line truncates away the distance, so it may wrap
                // there. One line at every size it always fitted in.
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            // What kind of session it was, when the poster left the tag on.
            // Never the thing that gets squeezed: the line beside it truncates.
            if let tag = PostTrainingTag(post.training_tag) {
                PostTrainingTagChip(tag: tag)
                    .anchorPreference(key: PostTrainingTagAnchorKey.self, value: .bounds) { $0 }
                    .padding(.leading, 2)
            }
        }
    }

    private var headerSubtitle: String {
        var parts = [Self.activityNoun(post.workout_type, pace: post.stats_snapshot?.pace)]
        if let d = post.stats_snapshot?.distance, d > 0 {
            parts.append(post.feed_role == "extra" ? "+\(d.distanceFormatted) extra" : d.distanceFormatted)
        }
        parts.append(post.relativeTime)
        return parts.joined(separator: " · ")
    }

    /// "Walk" / "Run" — the noun form of `ActivityCardView.verb`, with the
    /// same pace-aware fallback for `.other`-typed workouts.
    static func activityNoun(_ type: String?, pace: Double?) -> String {
        switch ActivityCardView.verb(type, paceSecondsPerMile: pace) {
        case "Ran": return "Run"
        case "Walked": return "Walk"
        case "Hiked": return "Hike"
        case "Cycled": return "Ride"
        default: return "Workout"
        }
    }

    /// Name style shared by the header's tappable name segments.
    private func nameText(_ name: String) -> some View {
        Text(name)
            .madFont(size: 15, weight: .bold, design: .rounded)
            .foregroundColor(.white)
            .lineLimit(1)
    }

    /// "Beat the ghost" chip, shown when the post's workout won its race.
    ///
    /// The margin is the whole story — "GHOST −14s" says you beat the thing you
    /// were chasing by fourteen seconds, in the width of a word. `fixedSize()`
    /// because on a collab header carrying two names, the chip must never be
    /// what gets squeezed — let the names truncate instead.
    private func ghostChip(margin: Double) -> some View {
        HStack(spacing: 4) {
            GhostSprite(size: 11, color: .white, floats: false)
            Text("−\(max(1, Int(margin.rounded())))s")
                .madFont(size: 10, weight: .black, design: .rounded, monospacedDigit: true)
        }
        .foregroundColor(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            Capsule().fill(
                LinearGradient(
                    colors: [Color(red: 0.42, green: 0.31, blue: 0.85),
                             Color(red: 0.24, green: 0.18, blue: 0.55)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        )
        .fixedSize()
    }

    /// Buddy Walk header: a stack of avatars plus a byline that collapses past
    /// three names. Deliberately a separate branch from the two-person collab
    /// header below rather than a generalization of it — that one is tuned and
    /// shipped, and a walk with one friend must keep looking exactly as it does
    /// today.
    private var multiCollabHeader: some View {
        let others = post.acceptedCoauthors
        return HStack(spacing: FeedLayout.avatarGap) {
            ZStack(alignment: .leading) {
                Button { onTapAuthor?() } label: {
                    AvatarView(name: post.displayName, imageURL: post.profile_image_url, size: 40)
                }
                .buttonStyle(.plain)
                .allowsHitTesting(onTapAuthor != nil)

                // Only ever two overlap on the author; more than that and the
                // stack reads as mush at 40pt. The count lives in the byline.
                ForEach(Array(others.prefix(2).enumerated()), id: \.element.id) { index, coauthor in
                    AvatarView(
                        name: coauthor.displayName,
                        imageURL: coauthor.profile_image_url,
                        size: 26
                    )
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.7), lineWidth: 2))
                    .offset(x: 24 + CGFloat(index) * 16, y: 8)
                }
            }
            .padding(.trailing, CGFloat(min(others.count, 2)) * 16)

            VStack(alignment: .leading, spacing: 1) {
                // One tap target, and it opens EVERYONE: "rob, Megs & 2
                // others" used to route to the author alone, so the two
                // people folded into "others" were unreachable from the card
                // that credits them. The list names each person and opens
                // their profile.
                Button {
                    MADHaptics.tap()
                    showCrew = true
                } label: {
                    nameText(post.multiCollabByline)
                }
                .buttonStyle(.plain)

                subtitleLine
            }
        }
        // On the HEADER node: the card root already owns the flyover cover
        // and the share sheet, the media node owns splits — a fourth
        // presentation on any of those drops one.
        .sheet(isPresented: $showCrew) {
            PostCrewSheet(post: post) { member in
                // Dismiss first, then open — a profile raised in the sheet's
                // own dismissal transaction is dropped (the HypersListSheet
                // rule). `member` nil means the author.
                showCrew = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    if let member { onTapCrewMember?(member) } else { onTapAuthor?() }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: FeedLayout.avatarGap) {
            if post.isMultiCollab {
                multiCollabHeader
            } else if post.hasAcceptedCoauthor {
                // Collab post: overlapping avatars + "a & b", like Instagram's
                // collab header — and like Instagram, each avatar/name is its
                // OWN tap target routing to that person's profile.
                // The overlap is PADDING, not `.offset` — an offset draws
                // outside the layout bounds, so the cluster measured 40pt tall
                // while occupying 44, and everything else in the header (the
                // chips especially) centered 2pt high against it.
                ZStack(alignment: .bottomTrailing) {
                    Button { onTapAuthor?() } label: {
                        AvatarView(name: post.displayName, imageURL: post.profile_image_url, size: 40)
                    }
                    .buttonStyle(.plain)
                    .allowsHitTesting(onTapAuthor != nil)
                    .padding(.trailing, 8)
                    .padding(.bottom, 4)
                    Button { onTapCoauthor?() } label: {
                        AvatarView(name: post.coauthorDisplayName,
                                   imageURL: post.coauthor_profile_image_url, size: 26)
                            .overlay(Circle().strokeBorder(Color.black.opacity(0.7), lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .allowsHitTesting(onTapCoauthor != nil)
                }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 0) {
                        Button { onTapAuthor?() } label: { nameText(post.displayName) }
                            .buttonStyle(.plain)
                            .allowsHitTesting(onTapAuthor != nil)
                        Text(" & ")
                            .madFont(size: 15, weight: .bold, design: .rounded)
                            .foregroundColor(.white.opacity(0.6))
                        Button { onTapCoauthor?() } label: { nameText(post.coauthorDisplayName) }
                            .buttonStyle(.plain)
                            .allowsHitTesting(onTapCoauthor != nil)
                    }
                    subtitleLine
                }
            } else {
                Button {
                    onTapAuthor?()
                } label: {
                    HStack(spacing: FeedLayout.avatarGap) {
                        AvatarView(name: post.displayName, imageURL: post.profile_image_url, size: 40)
                        VStack(alignment: .leading, spacing: 1) {
                            nameText(post.displayName)
                            subtitleLine
                        }
                    }
                }
                .buttonStyle(.plain)
                .allowsHitTesting(onTapAuthor != nil)
            }
            if let win = post.stats_snapshot?.ghostWin { ghostChip(margin: win.margin) }
            Spacer()
            Menu {
                if post.is_self {
                    if let onEditCaption {
                        Button(action: onEditCaption) {
                            Label("Edit caption", systemImage: "pencil")
                        }
                    }
                    // The route was the one thing about a post you could only
                    // decide before sharing, and it's the thing people most
                    // often want back. Withdrawing the slide doesn't touch the
                    // trace, so turning it on again restores the same map.
                    if let onSetIncludeRoute, post.is_auto != true,
                       let showing = post.include_route {
                        Button {
                            onSetIncludeRoute(!showing)
                        } label: {
                            Label(showing ? "Hide the route map" : "Show the route map",
                                  systemImage: showing ? "map.slash" : "map")
                        }
                    }
                    Button(role: .destructive, action: onDelete) {
                        Label(post.share_to_feed == false ? "Delete story" : "Delete post",
                              systemImage: "trash")
                    }
                    // A photo from a buddy walk that landed as its own post:
                    // put it where it belongs, as my slide on the walk's post.
                    if let option = walkMove.options[post.post_id] {
                        Button {
                            walkMoveAsk = option
                        } label: {
                            Label("Move to buddy walk post", systemImage: "person.2.fill")
                        }
                    }
                } else if let onLeaveCollab {
                    // Accepted coauthor: the post is the AUTHOR's to edit or
                    // delete, but leaving it is theirs. Reporting/blocking a
                    // post you're an author of makes no sense, so neither shows.
                    //
                    // Your words under your own picture, first because it is
                    // the only thing here that ADDS to the post. The author
                    // has had "Edit caption" since captions existed; a
                    // credited participant could only ever type one in the
                    // composer at the instant they added the photo, so anyone
                    // who didn't had a slide on the card that could never
                    // carry their voice — and the card, correctly, shows
                    // nothing under it, which reads as their words being lost.
                    // Only offered once there IS a slide of theirs to caption.
                    if let onEditMyCollabCaption, myCoauthorRow?.media_url != nil {
                        Button(action: onEditMyCollabCaption) {
                            Label(myCoauthorRow?.caption?.isEmpty == false
                                  ? "Edit my caption" : "Add my caption",
                                  systemImage: "pencil")
                        }
                    }
                    // Curating comes BEFORE leaving, and isn't destructive:
                    // most people who don't want a tag on their grid still
                    // want the tag. `coauthor_on_profile` is nil on servers
                    // that don't know about the grid split — no toggle then.
                    if let onSetCollabOnProfile, let onProfile = post.coauthor_on_profile {
                        Button {
                            onSetCollabOnProfile(!onProfile)
                        } label: {
                            Label(onProfile ? "Remove from my grid" : "Add to my grid",
                                  systemImage: onProfile ? "minus.square" : "square.grid.3x3")
                        }
                    }
                    if let onSetCollabOnFeed, let onFeed = post.coauthor_on_feed {
                        Button {
                            onSetCollabOnFeed(!onFeed)
                        } label: {
                            Label(onFeed ? "Hide from my friends' feeds"
                                         : "Show in my friends' feeds",
                                  systemImage: onFeed ? "eye.slash" : "eye")
                        }
                    }
                    // Being credited on someone's post is not consent to
                    // publish your own GPS trace, and the answer can differ
                    // per walk — hence a per-post override above the global
                    // setting rather than only the global one.
                    if let onSetMyCollabRoute, let mine = myCoauthorRow,
                       mine.include_route != nil || mine.route != nil {
                        let showing = mine.include_route ?? true
                        Button {
                            onSetMyCollabRoute(!showing)
                        } label: {
                            Label(showing ? "Hide my route on this post"
                                          : "Show my route on this post",
                                  systemImage: showing ? "map.slash" : "map")
                        }
                    }
                    Button(role: .destructive, action: onLeaveCollab) {
                        Label("Remove me from this post", systemImage: "person.badge.minus")
                    }
                } else {
                    Button(action: onReport) { Label("Report", systemImage: "flag") }
                    Button(role: .destructive, action: onBlock) {
                        Label("Block \(post.displayName)", systemImage: "hand.raised")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .madFont(size: 15, weight: .semibold, maxScale: 1.3)
                    .foregroundColor(.white.opacity(0.45))
                    .padding(6)
                    .contentShape(Rectangle())
            }
        }
    }

    /// Route slide coordinates. An AUTO card has no picture of its own any
    /// more — it IS this slide (or the indoor card): drawn live from the
    /// walk's route and stats, so it animates, carries the crew's lines as
    /// they sync, and nothing about it is a stale upload. `post.photoURL` is
    /// what keeps an older card's baked picture from standing in front of it.
    private var routeSlideCoordinates: [CLLocationCoordinate2D]? {
        post.routeCoordinates
    }

    /// Image slides, real moment first: when the run has a story photo it
    /// leads, and the post media (photo or route/stats card) becomes the
    /// second slide — never a cramped corner thumbnail. Photos the server
    /// withheld arrive blank and drop out here; `photoSlides` puts a single
    /// lock in their place, ahead of whatever survived.
    ///
    /// Each carries its own FRONT & BACK twin, and the STORY photo never has
    /// one: it is a different picture entirely, so pairing it with the post's
    /// swapped frame would offer a flip between two unrelated shots.
    private var photoURLs: [(url: URL, flip: URL?, corner: DualInsetCorner)] {
        var result: [(url: URL, flip: URL?, corner: DualInsetCorner)] = []
        if let storyPhotoURL {
            result.append((url: storyPhotoURL, flip: nil, corner: .topTrailing))
        }
        if let media = post.photoURL {
            // The corner the poster left the inset in. It travels with the
            // post because the inset is BAKED into the picture and this card
            // only lays an invisible target over it — guess it and the tap
            // lands on nothing. `parse` falls back to top-trailing, which is
            // where every photo posted before it could be moved sits.
            result.append((
                url: media,
                flip: post.dualMediaURL,
                corner: DualInsetCorner.parse(post.dual_inset_corner)
            ))
        }
        return result
    }

    /// Whether to append a branded workout-stats card as the run's second
    /// slide. Only when there's no route map to show instead and we actually
    /// have stats — so every photo post reads "photo → the run", not a lone
    /// photo. An AUTO card always has it (it IS the card, drawn live), even
    /// behind a story photo; a photo post with a story photo already has two
    /// pictures of the run and skips it.
    private var workoutCardStats: PostStats? {
        guard routeSlideCoordinates == nil,
              post.is_auto == true || storyPhotoURL == nil,
              let stats = post.stats_snapshot,
              (stats.distance ?? 0) > 0
        else { return nil }
        return stats
    }

    /// Footer button: toggle hype with the same clap burst the double-tap uses.
    private func celebrateAndHype() {
        hypeBurst += 1
        MADHaptics.action()
        onHype()
    }

    /// Double-tap anywhere on the post body: clap burst + hype (once — a
    /// re-double-tap replays the burst without double-counting). Your own
    /// post included: self-hypes are allowed, like liking your own photo.
    private func doubleTapHype() {
        let now = Date()
        guard now.timeIntervalSince(lastDoubleTapAt) > 0.35 else { return }
        lastDoubleTapAt = now
        hypeBurst += 1
        MADHaptics.action()
        if !post.is_hyped { onHype() }
    }

    /// Shown in place of a WITHHELD PHOTO — a frosted "run to unlock" card,
    /// matching the app's earn-to-view story gate. It's one slide among the
    /// rest, so it clips like a photo slide rather than squaring off next to
    /// them.
    private var lockedMediaCard: some View {
        ZStack {
            LinearGradient(
                colors: [MADTheme.Colors.madRed.opacity(0.30), Color.black.opacity(0.65)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            VStack(spacing: 10) {
                Image(systemName: "lock.fill")
                    .madFont(size: 32, weight: .bold, maxScale: 1.5)
                    .foregroundColor(.white)
                Text("Finish your mile to unlock")
                    .madFont(size: 15, weight: .heavy, design: .rounded)
                    .foregroundColor(.white)
                Text("Today's photos open up once you complete your own mile.")
                    .madFont(size: 12, weight: .medium, design: .rounded)
                    .foregroundColor(.white.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(4.0 / 5.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: mediaRadius, style: .continuous))
    }

    /// One page of the media carousel.
    private enum MediaSlide {
        /// Stands in for the photo(s) the server withheld.
        case locked
        /// `flip` is FRONT & BACK's other arrangement, nil on a single shot.
        case photo(url: URL, flip: URL?, corner: DualInsetCorner, badged: Bool)
        /// A crew member's own photo on a buddy walk's shared post — captioned
        /// with their name, because on a card with four pictures on it "whose
        /// is this" is the question every slide raises.
        case crewPhoto(url: URL, flip: URL?, corner: DualInsetCorner, userId: String, name: String, username: String?, caption: String?)
        case route(coords: [CLLocationCoordinate2D])
        case statsCard(stats: PostStats)
    }

    /// Each credited participant's photo, in the order the server credited
    /// them — the same order the route colours use, so slide 3 belongs to the
    /// person whose line is the third in the legend.
    private var crewPhotoSlides: [MediaSlide] {
        post.acceptedCoauthors.compactMap { coauthor -> MediaSlide? in
            guard let url = coauthor.mediaURL else { return nil }
            return .crewPhoto(url: url, flip: coauthor.dualMediaURL,
                              corner: DualInsetCorner.parse(coauthor.dual_inset_corner),
                              userId: coauthor.user_id,
                              name: coauthor.displayName,
                              username: coauthor.username, caption: coauthor.caption)
        }
    }

    /// The PHOTO face's pages in swipe order: the lock (standing in for ANY
    /// withheld photo, however many were held back) → the photos that survived
    /// the gate → the crew's photos. The route/stats card is not a page here
    /// any more — it's the MAP face.
    ///
    /// The lock only ever replaces a picture, so a viewer who hasn't run yet
    /// can still flip to a friend's map, just not see their photo.
    private var photoSlides: [MediaSlide] {
        var slides: [MediaSlide] = []
        if post.isPhotoLocked { slides.append(.locked) }
        for photo in photoURLs {
            // Never the stats card any more — an auto card is the MAP face,
            // drawn live — so no photo slide wears the "Stats" badge.
            slides.append(.photo(url: photo.url, flip: photo.flip, corner: photo.corner,
                                 badged: false))
        }
        // The crew's photos ride BEHIND the author's: a buddy walk reads "their
        // shot → everyone else's shots". Empty on every ordinary post.
        slides.append(contentsOf: crewPhotoSlides)
        return myPhotoFirst(slides)
    }

    /// On a walk I was on and added a photo to, MY slide leads.
    ///
    /// A buddy walk is ONE post, so there is no "my post" to open — my
    /// picture of it is a slide on somebody else's card, three swipes in,
    /// and the card I see is led by a photo I didn't take. Everyone on the
    /// walk sees their own first, which is as close as one shared card gets
    /// to each person having posted it.
    ///
    /// Order-only, and only for a slide that is mine: the author's own view is
    /// unchanged (their photo already leads), a viewer who wasn't on the walk
    /// sees the author-first order, and nothing is added or removed. The lock
    /// stays first when it's there — it stands in for a photo this viewer
    /// hasn't earned, and moving it behind one would read as the gate being
    /// off.
    private func myPhotoFirst(_ slides: [MediaSlide]) -> [MediaSlide] {
        guard let me = leadPhotoUserId ?? UserDefaults.standard.string(forKey: "backendUserId"),
              me != post.user_id,
              let mine = post.acceptedCoauthors.first(where: { $0.user_id == me }),
              let myURL = mine.mediaURL,
              let index = slides.firstIndex(where: {
                  if case .crewPhoto(let url, _, _, _, _, _, _) = $0 { return url == myURL }
                  return false
              })
        else { return slides }
        var reordered = slides
        let slide = reordered.remove(at: index)
        // Behind the lock, never in front of it.
        reordered.insert(slide, at: post.isPhotoLocked ? 1 : 0)
        return reordered
    }

    /// What the MAP face shows: the route — the crew's lines too, or only
    /// theirs when the author walked indoors (a group card with bare numbers
    /// while the routes it's about exist is the old bug in miniature) — else
    /// the run as the indoor card. nil = nothing to flip to.
    private var mapSlide: MediaSlide? {
        if let coords = routeSlideCoordinates { return .route(coords: coords) }
        if !companionRoutes.isEmpty { return .route(coords: []) }
        if let stats = workoutCardStats { return .statsCard(stats: stats) }
        return nil
    }

    private enum MediaFace: Equatable {
        case photo, map
    }

    /// Every page in swipe order: the photo face's slides, then the map face.
    private var mediaPages: [MediaSlide] {
        photoSlides + (mapSlide.map { [$0] } ?? [])
    }

    /// The map face's page index, when there is one.
    private var mapPageIndex: Int? {
        mapSlide == nil ? nil : photoSlides.count
    }

    /// The face on screen, read off the page — so a swipe and a toggle tap
    /// can't disagree about what's showing.
    private var currentFace: MediaFace {
        if let mapPageIndex, mediaPage >= mapPageIndex { return .map }
        return photoSlides.isEmpty ? .map : .photo
    }

    private var hasFaceToggle: Bool { !photoSlides.isEmpty && mapSlide != nil }

    /// 4:5 whenever a PHOTO is among the pages (photos are composed for it,
    /// and a TabView's pages share one size), 1:1 when the card is only our
    /// own drawing — an auto card, a routeless workout card — which is the
    /// same card ~20% shorter. A card with no pages at all keeps 4:5 for its
    /// placeholder.
    private var mediaAspect: CGFloat {
        photoSlides.isEmpty && mapSlide != nil ? FeedMediaAspect.compact : FeedMediaAspect.photo
    }

    /// "MAP" when there's a route to draw, "STATS" for the indoor card —
    /// never "indoor": routeless can also mean maps switched off.
    private var mapFaceTitle: String {
        if case .statsCard = mapSlide { return "Stats" }
        return "Map"
    }

    @ViewBuilder
    private func slideView(_ slide: MediaSlide) -> some View {
        switch slide {
        case .locked:
            lockedMediaCard
        case .photo(let url, let flip, let corner, let badged):
            ZoomablePhotoSlide(
                url: url,
                flipURL: flip,
                flipCorner: corner,
                badge: badged ? ("Stats", "chart.bar.fill") : nil,
                onDoubleTap: doubleTapHype
            )
        case .crewPhoto(let url, let flip, let corner, _, let name, _, _):
            ZoomablePhotoSlide(
                url: url,
                flipURL: flip,
                flipCorner: corner,
                badge: (name, "person.fill"),
                onDoubleTap: doubleTapHype
            )
        case .route(let coords):
            routeSlide(coords)
        case .statsCard(let stats):
            workoutCardSlide(stats)
        }
    }

    /// One 4:5 media box: a swipeable carousel of every page (photos first,
    /// the map last), the FLYOVER/SPLITS chips leading and the PHOTO | MAP
    /// toggle trailing, jumping between the two faces. Every one of those is
    /// overlaid on this container — i.e. AFTER every slide's
    /// `.instagramZoomable` — or the zoom gesture host eats their taps. The
    /// hype burst plays centered over whichever page is showing.
    @ViewBuilder
    private var media: some View {
        let pages = mediaPages
        Group {
            if pages.count > 1 {
                TabView(selection: $mediaPage) {
                    ForEach(Array(pages.enumerated()), id: \.offset) { index, slide in
                        slideView(slide).tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                .indexViewStyle(.page(backgroundDisplayMode: .interactive))
            } else if let only = pages.first {
                slideView(only)
            } else {
                emptyMedia
            }
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(mediaAspect, contentMode: .fit)
        .overlay(HypeBurstView(trigger: hypeBurst))
        // On the MEDIA node: the card root already owns the flyover cover
        // and the share sheet, and two presentations on one node drop one.
        .sheet(isPresented: $showSplits) {
            // On a walk together the sheet opens on ME when I was there —
            // the first question anyone asks of a shared card is their own
            // number, and everyone else is one tap away in the picker.
            WorkoutSplitsSheet(
                walkers: crewWalkers,
                workoutType: post.workout_type,
                isIndoor: post.is_indoor,
                groupDistance: post.buddy_group?.distance_miles,
                initialWalkerId: crewWalkers.first(where: { $0.id == currentUserId })?.id
            )
        }
    }

    /// FLYOVER · SPLITS · PHOTO | MAP — the host's controls. Never ON the
    /// media: there is no corner of a 4:5 card that is reliably empty (the
    /// route face bakes its stats across the bottom, the routeless card draws
    /// its capsule across the top, a crew photo badges its top-left), and
    /// chips placed per-face both covered something and moved as you swiped.
    /// They ride the trailing end of the ACTION row instead when it fits, and
    /// drop to a row of their own above it when it doesn't (`FeedActionRow`
    /// owns that fitting — arrangement only, never content).
    private var hasMediaControls: Bool { canPlayFlyover || hasSplits || hasFaceToggle }

    /// The leading half of the control row, shared by both arrangements so the
    /// two candidates cannot drift into offering different things.
    ///
    /// FLYOVER and SPLITS show on EVERY face. They used to hide while a photo
    /// was up (keeping their slot, so the row didn't reflow mid-swipe), which
    /// read as the post having no flyover at all — and left an empty gap
    /// beside a lone PHOTO | MAP toggle. They are controls of the WALK, not
    /// of the map page: the flyover and the splits sheet open over the card
    /// whichever face is showing, so there is nothing to hide them for.
    @ViewBuilder
    private func mediaControlChips(compactSplits: Bool) -> some View {
        if canPlayFlyover { flyoverChip }
        if hasSplits { splitsChip(iconOnly: compactSplits) }
    }

    /// The post's per-mile splits, shaped for drawing. Empty on older servers,
    /// stitched rollups and auto posts — the chip then simply isn't there.
    private var splitBars: [WorkoutSplitBar] {
        WorkoutSplitBar.bars(from: post.splits)
    }

    /// The chip draws when ANYONE on the walk has splits. On a buddy card the
    /// author is often the person whose phone didn't record any, and gating on
    /// theirs alone hid the whole crew's.
    private var hasSplits: Bool {
        !splitBars.isEmpty
            || post.acceptedCoauthors.contains { !($0.splits ?? []).isEmpty }
    }

    private func splitsChip(iconOnly: Bool) -> some View {
        SplitsChipButton(accent: ActivityCardView.color(post.workout_type), iconOnly: iconOnly) {
            showSplits = true
        }
    }

    /// No media at all — the empty-state placeholder.
    private var emptyMedia: some View {
        ZoomablePhotoSlide(
            url: nil,
            badge: nil,
            onDoubleTap: doubleTapHype
        )
    }

    /// PHOTO | MAP, trailing end of the control row. Photo leads. Lifted off
    /// the card's ground rather than the black glass it wore on a photo —
    /// a 55%-black capsule on a dark card reads as a hole in it.
    private var faceToggle: some View {
        HStack(spacing: 2) {
            faceSegment("Photo", .photo)
            faceSegment(mapFaceTitle, .map)
        }
        .padding(3)
        .background(Capsule().fill(Color.white.opacity(0.06)))
    }

    private func faceSegment(_ title: String, _ target: MediaFace) -> some View {
        let selected = currentFace == target
        return Button {
            guard !selected else { return }
            MADHaptics.tap()
            withAnimation(.easeInOut(duration: 0.25)) {
                mediaPage = target == .map ? (mapPageIndex ?? 0) : 0
            }
        } label: {
            Text(title)
                .madFont(size: 12, weight: .semibold, design: .rounded)
                .foregroundColor(.white.opacity(selected ? 0.95 : 0.5))
                // "PHOTO" and "MAP"/"STATS" are constants, so this can't
                // publish a runaway width — and it is what stopped a narrow
                // card rendering the segment as "PHOT / O".
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(selected ? Color.white.opacity(0.14) : Color.clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show \(title.lowercased())")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// ▶ FLYOVER, top-left of the media — the shared chip, in the workout's colour.
    private var flyoverChip: some View {
        FlyoverChipButton(accent: ActivityCardView.color(post.workout_type)) {
            flyoverLaunch = makeFlyoverLaunch(routeSlideCoordinates ?? [])
        }
    }

    /// The run itself as the animated indoor card — the second face when a
    /// photo post has no GPS route to show (Fun or Modern by the AUTHOR's
    /// dashboard style). The card-level double-tap covers it. Zooms
    /// like every other slide; the card is pure SwiftUI so its zoom copy
    /// renders on demand at pinch-begin as a still frame of the same inputs.
    private func workoutCardSlide(_ stats: PostStats) -> some View {
        indoorCard(stats, still: false)
            .frame(maxWidth: .infinity)
            .instagramZoomable(
                imageProvider: {
                    // SAME construction as the live card (one helper), still
                    // frame only — a divergent zoom copy is the live-vs-baked
                    // drift class WorkoutStatTileGrid exists to prevent.
                    let renderer = ImageRenderer(content:
                        indoorCard(stats, still: true)
                            .frame(width: FeedMediaAspect.designSize(mediaAspect).width,
                                   height: FeedMediaAspect.designSize(mediaAspect).height)
                            .environment(\.feedMediaCornerRadius, mediaRadius)
                    )
                    renderer.scale = 2
                    renderer.isOpaque = true
                    return renderer.uiImage
                },
                onDoubleTap: doubleTapHype
            )
    }

    private func indoorCard(_ stats: PostStats, still: Bool) -> IndoorWorkoutCard {
        IndoorWorkoutCard(
            stats: stats,
            workoutType: post.workout_type,
            splits: WorkoutSplitBar.bars(from: post.splits),
            avatar: RouteArtAvatar(name: post.displayName, imageURL: post.profile_image_url),
            isIndoor: post.is_indoor,
            authorFlamey: post.author_flamey,
            isOwn: post.is_self,
            aspect: mediaAspect,
            still: still
        )
    }

    /// Stats to overlay on the live route slide — same band the auto post
    /// bakes into its image, so a route NEVER shows as a bare map when the
    /// post carries numbers.
    private var routeOverlayStats: RunStatsInput? {
        guard let stats = post.stats_snapshot, let distance = stats.distance, distance > 0
        else { return nil }
        return RunStatsInput(
            distance: distance,
            paceSecondsPerMile: stats.pace,
            durationSeconds: stats.duration,
            streak: stats.streak,
            calories: stats.calories,
            steps: stats.steps,
            workoutId: nil,
            dateText: stats.date
        )
    }

    /// Everyone else's trace, in the order the server credited them so the
    /// colours are stable between reads. Empty for an ordinary post, and for
    /// any crew member who walked indoors or shares no maps.
    /// Every credited person's colour, keyed by user id — the ONE assignment.
    ///
    /// Colours are assigned across the WHOLE credited crew and then filtered,
    /// never assigned to the filtered list: a coauthor who walked indoors must
    /// not shift everybody behind them onto a different colour, or the same
    /// walk keys differently depending on whose route happened to load. It's a
    /// map rather than an array for the same reason the route legend and the
    /// splits picker both read it: the person you tap in one has to be the
    /// person whose line you were looking at in the other.
    ///
    /// `avoiding:` is what keeps the first companion off the author's own
    /// accent — a walking crew card drew blue beside blue without it.
    private var crewColors: [String: Color] {
        let palette = CrewRoutePalette.companionColors(
            count: post.acceptedCoauthors.count,
            avoiding: ActivityCardView.color(post.workout_type)
        )
        var out: [String: Color] = [:]
        for (index, coauthor) in post.acceptedCoauthors.enumerated() {
            out[coauthor.user_id] = palette[index]
        }
        return out
    }

    private var companionRoutes: [CompanionRoute] {
        let colors = crewColors
        return post.acceptedCoauthors.compactMap { coauthor -> CompanionRoute? in
            guard let coords = coauthor.routeCoordinates,
                  let color = colors[coauthor.user_id] else { return nil }
            return CompanionRoute(
                id: coauthor.user_id,
                coordinates: coords,
                color: color,
                pointTimes: coauthor.route_times,
                trimmedForPrivacy: coauthor.route_trimmed ?? false
            )
        }
    }

    /// Everyone who walked, for the splits sheet: the author first (it's their
    /// card), then the crew in credited order — the same order the route
    /// colours and the photo slides use.
    ///
    /// Includes people with no splits on purpose. A crew member whose phone
    /// hasn't handed us any is still someone who was on the walk, and a picker
    /// that silently omits them reads as the app having lost them; the sheet
    /// says so in words instead.
    private var crewWalkers: [WorkoutSplitsSheet.Walker] {
        let colors = crewColors
        var walkers: [WorkoutSplitsSheet.Walker] = [
            WorkoutSplitsSheet.Walker(
                id: post.user_id,
                name: post.is_self ? "You" : post.displayName,
                color: ActivityCardView.color(post.workout_type),
                distance: post.stats_snapshot?.distance,
                durationSeconds: post.stats_snapshot?.duration,
                movingSeconds: nil,
                bars: splitBars,
                servedPace: post.stats_snapshot?.pace
            )
        ]
        for coauthor in post.acceptedCoauthors {
            walkers.append(
                WorkoutSplitsSheet.Walker(
                    id: coauthor.user_id,
                    name: coauthor.user_id == currentUserId ? "You" : coauthor.displayName,
                    color: colors[coauthor.user_id] ?? .white,
                    distance: coauthor.distance_miles,
                    durationSeconds: coauthor.duration_seconds,
                    movingSeconds: coauthor.moving_seconds,
                    bars: WorkoutSplitBar.bars(from: coauthor.splits)
                )
            )
        }
        return walkers
    }

    /// The signed-in user, for "You" and for whose slide leads.
    private var currentUserId: String? {
        UserDefaults.standard.string(forKey: "backendUserId")
    }

    /// "3.2 mi between the 3 of you" — the walk, not the walker.
    ///
    /// A buddy post's own stat strip shows the AUTHOR's distance, which is
    /// correct (it's their post and their photo) and also, on a card whose
    /// whole subject is that several people went out together, the smaller and
    /// less interesting of the two numbers. The recap has always led with the
    /// combined figure; the card never showed it at all.
    @ViewBuilder
    private var crewGroupLine: some View {
        if let group = post.buddy_group, group.crew_size > 1, group.distance_miles > 0 {
            // A quiet line under the actions (Instagram's "liked by" slot),
            // not a tinted capsule between the photo and its controls — the
            // pill there pushed the controls off the media and read as a
            // button that did nothing.
            HStack(spacing: 6) {
                Image(systemName: "figure.2")
                    .madFont(size: 12, weight: .bold)
                    .foregroundColor(ActivityCardView.color(post.workout_type))
                    .accessibilityHidden(true)
                (Text(group.distance_miles.distanceFormatted)
                    .foregroundColor(.white)
                 + Text(" between the \(group.crew_size) of you")
                    .foregroundColor(.white.opacity(0.6)))
                    .madFont(size: 13, weight: .bold, design: .rounded)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.top, 2)
            .accessibilityElement(children: .combine)
        }
    }

    /// The names-to-colours key under a combined map. Without it a card with
    /// four lines on it is just four lines — the whole point is seeing which
    /// one is yours. Each chip is a BUTTON: tap a walker to bring their line
    /// to the front and dim the rest (two people who walked the same loop
    /// are laned apart, but a tap is how you're sure); tap again to clear.
    @ViewBuilder
    private var crewRouteLegend: some View {
        let companions = companionRoutes
        if !companions.isEmpty {
            let byId: [String: String] = Dictionary(
                post.acceptedCoauthors.map { ($0.user_id, $0.displayName) },
                uniquingKeysWith: { first, _ in first }
            )
            // Each line's own distance, on its own chip: the map already says
            // who is who, and this is the other half of the same question.
            let milesById: [String: Double] = Dictionary(
                post.acceptedCoauthors.compactMap { c in
                    c.distance_miles.map { (c.user_id, $0) }
                },
                uniquingKeysWith: { first, _ in first }
            )
            // Wraps rather than truncates: five names on one line would clip
            // whoever came last, which on a card about being together is the
            // one thing it must not do.
            FlowLayout(spacing: 10) {
                legendChip(
                    id: Self.authorRouteId,
                    name: post.displayName,
                    color: ActivityCardView.color(post.workout_type),
                    miles: post.stats_snapshot?.distance
                )
                ForEach(companions) { companion in
                    legendChip(
                        id: companion.id,
                        name: byId[companion.id] ?? "a friend",
                        color: companion.color,
                        miles: milesById[companion.id]
                    )
                }
            }
            .padding(.horizontal, 2)
        }
    }

    /// Sentinel the art view uses for the poster's own line.
    private static let authorRouteId = "author"

    private func legendChip(
        id: String,
        name: String,
        color: Color,
        miles: Double? = nil
    ) -> some View {
        let selected = highlightedRouteId == id
        let dimmed = highlightedRouteId != nil && !selected
        return Button {
            MADHaptics.tap()
            withAnimation(.easeInOut(duration: 0.2)) {
                highlightedRouteId = selected ? nil : id
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: selected ? "scope" : "hand.tap.fill")
                    .madFont(size: 10, weight: .bold, maxScale: 1.5)
                    .foregroundColor(.white.opacity(dimmed ? 0.35 : 0.8))
                Capsule()
                    .fill(color)
                    .frame(width: selected ? 18 : 14, height: 4)
                Text(name)
                    .madFont(size: 12, weight: selected ? .heavy : .semibold, design: .rounded)
                    .foregroundColor(.white.opacity(dimmed ? 0.4 : (selected ? 0.95 : 0.75)))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if let miles, miles > 0 {
                    Text(miles.distanceFormatted)
                        .madFont(size: 11, weight: .bold, design: .rounded)
                        .monospacedDigit()
                        .foregroundColor(.white.opacity(dimmed ? 0.3 : 0.55))
                }
                if selected {
                    Image(systemName: "checkmark")
                        .madFont(size: 9, weight: .black, maxScale: 1.5)
                        .foregroundColor(color)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(selected ? color.opacity(0.18) : Color.white.opacity(0.07))
            )
            .overlay(
                Capsule().strokeBorder(
                    selected ? color.opacity(0.78) : Color.white.opacity(0.13),
                    lineWidth: selected ? 1.5 : 1
                )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(selected ? "\(name)'s route, highlighted" : "Highlight \(name)'s route")
    }

    /// Riders for the crew's lines, keyed the same way `companionRoutes` is
    /// (user id), so each badge lands on its owner's line.
    private var companionRouteAvatars: [String: RouteArtAvatar] {
        Dictionary(
            post.acceptedCoauthors.map {
                ($0.user_id, RouteArtAvatar(name: $0.displayName, imageURL: $0.profile_image_url))
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func routeSlide(_ coords: [CLLocationCoordinate2D]) -> some View {
        RouteArtView(
            coordinates: coords,
            routeColor: ActivityCardView.color(post.workout_type),
            pointTimes: post.route_times,
            companionRoutes: companionRoutes,
            authorAvatar: RouteArtAvatar(name: post.displayName, imageURL: post.profile_image_url),
            companionAvatars: companionRouteAvatars,
            onSnapshot: { routeArtSnapshot = $0 },
            paletteDate: RelativeTime.date(from: post.created_at),
            highlightedRouteId: highlightedRouteId,
            routeTrimmed: post.route_trimmed ?? false,
            flamey: cardFlamey
        )
        .frame(maxWidth: .infinity)
        .aspectRatio(mediaAspect, contentMode: .fit)
        .overlay {
            if let stats = routeOverlayStats {
                RouteStatsBandOverlay(stats: stats, workoutType: post.workout_type ?? "running")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: mediaRadius, style: .continuous))
        // Same pinch-zoom as the photo slides. The floating copy (canvas +
        // route + stats band) is composed at pinch-begin — nothing big is
        // baked per card up front.
        .instagramZoomable(
            imageProvider: { routeZoomComposite(coords) },
            onDoubleTap: doubleTapHype
        )
    }

    /// The whole crew flies — construction shared with the `?flyover=1` deep
    /// link via `FlyoverLaunch.forPost`; the card only adds the hype wiring
    /// (closures belong to the surface, not the factory).
    private func makeFlyoverLaunch(_ coords: [CLLocationCoordinate2D]) -> FlyoverLaunch? {
        guard var launch = FlyoverLaunch.forPost(post) else { return nil }
        launch.initiallyHyped = post.is_hyped
        launch.onHype = { onHype() }
        return launch
    }

    private var canPlayFlyover: Bool {
        // The raw route, not the slide's: an auto post hides its route slide
        // (the media is already the route) but flies like any other card.
        let hasRoute = (post.routeCoordinates?.count ?? 0) >= 2 || !companionRoutes.isEmpty
        return hasRoute && (isMine || post.flyover_allowed != false)
    }

    /// The AUTHOR's Flamey when they're on Fun (nil = the Modern card) —
    /// their style decides their card, never the viewer's. A coauthor viewing
    /// still sees the poster's, since `is_self` is "you POSTED this".
    private var cardFlamey: FlameyLook? {
        FeedCardFlamey.look(authorFlamey: post.author_flamey, isOwn: post.is_self)
    }

    /// The route slide's floating zoom copy, on demand — the slide's own
    /// aspect at 720 wide, so the lift is pixel-identical.
    private func routeZoomComposite(_ coords: [CLLocationCoordinate2D]) -> UIImage? {
        let type = post.workout_type ?? "running"
        let stats = routeOverlayStats
        return RouteArtView.zoomComposite(
            coordinates: coords,
            routeColor: ActivityCardView.color(post.workout_type),
            companionRoutes: companionRoutes,
            authorAvatar: RouteArtAvatar(name: post.displayName, imageURL: post.profile_image_url),
            companionAvatars: companionRouteAvatars,
            underlay: routeArtSnapshot,
            paletteDate: RelativeTime.date(from: post.created_at),
            highlightedRouteId: highlightedRouteId,
            routeTrimmed: post.route_trimmed ?? false,
            flamey: cardFlamey,
            size: CGSize(width: 720, height: (720 / mediaAspect).rounded())
        ) {
            if let stats {
                RouteStatsBandOverlay(stats: stats, workoutType: type)
                    .frame(width: 720, height: (720 / mediaAspect).rounded())
            }
        }
    }

    /// "rob added you to this post" — Accept / Decline, shown only to the
    /// invited coauthor while the invite is pending.
    private var coauthorInviteBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.2.fill")
                .madFont(size: 14, weight: .bold)
                .foregroundColor(MADTheme.Colors.madRed)
            Text("\(post.displayName) added you to this post")
                .madFont(size: 13, weight: .bold, design: .rounded)
                .foregroundColor(.white)
                .lineLimit(2)
            Spacer()
            Button("Accept") { onRespondCoauthor?(true) }
                .madFont(size: 13, weight: .bold, design: .rounded)
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(MADTheme.Colors.redGradient))
            Button("Decline") { onRespondCoauthor?(false) }
                .madFont(size: 13, weight: .bold, design: .rounded)
                .foregroundColor(.white.opacity(0.7))
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: MADTheme.CornerRadius.medium, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
    }

    /// Actions (with the media controls trailing when they fit), then ONE
    /// line for the streak, competition and exact time, then the words. The
    /// streak and the timestamp were two lines of their own, and the controls
    /// a third row under the media.
    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            FeedActionRow(hasControls: hasMediaControls) {
                footerActions
            } controls: { compact in
                mediaControlChips(compactSplits: compact)
            } trailing: {
                if hasFaceToggle { faceToggle }
            }
            crewGroupLine
            footerMeta
            captionLine
            commentPreview
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private var footerActions: some View {
        hypeControl
        footerIconButton(
            icon: "bubble.right",
            label: commentActionLabel,
            accessibilityLabel: "Comments",
            action: { onOpenComments?() }
        )
        .disabled(onOpenComments == nil)
        if canOpenStudio || (onShare != nil && post.share_to_feed != false) {
            footerIconButton(
                icon: "paperplane",
                label: nil,
                accessibilityLabel: "Share",
                action: sharePostOrRoute
            )
        }
    }

    /// "🔥 23-day streak · 🏆 Fall Mile Clash ›   OCT 1 · 1:25 PM" — the
    /// streak, the stickered competition and the time on ONE quiet line.
    private var footerMeta: some View {
        let competition = tappableCompetition
        return FeedMetaLine(streak: post.stats_snapshot?.streak, timestamp: absoluteTimestamp,
                            hasMiddle: competition != nil) {
            if let competition { competitionLink(competition) }
        }
    }

    /// Clap + count. The clap hypes — your own post too — and the count opens
    /// who hyped (the old "N hypes" line, folded into the row; each name in
    /// that list opens a profile).
    private var hypeControl: some View {
        HStack(spacing: 4) {
            HypeButton(
                isHyped: post.is_hyped,
                isBusy: isHyping,
                isOutOfHypes: isOutOfHypes && !post.is_hyped,
                style: .compactIcon,
                action: celebrateAndHype
            )
            if let count = post.hype_count, count > 0 {
                Button {
                    onTapHypeCount?()
                } label: {
                    Text("\(count)")
                        .madFont(size: 14, weight: .heavy, design: .rounded, monospacedDigit: true)
                        .foregroundColor(.white.opacity(0.92))
                        .frame(minWidth: 24, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(onTapHypeCount == nil)
                .accessibilityLabel("\(count) hype\(count == 1 ? "" : "s")")
            }
        }
    }

    /// The competition this card can open, or nil — which is the usual answer.
    ///
    /// THREE things must line up, and each is doing real work. The poster has
    /// to have STICKERED one (`competition_id`): a competition reaches a post
    /// because someone put it there, never because the author happened to be
    /// in it — the old `CompetitionFlairRow` drew from the plain list and so
    /// announced a closed group's user-typed name to the poster's whole circle
    /// on a walk that had nothing to do with it. The server has to still be
    /// serving it in `competitions` (it lists the author's accepted comps for
    /// the post's day, three soonest-ending), which is what keeps a chip off a
    /// card whose competition has since gone. And `viewer_in` has to be true:
    /// standings belong to the people in them, every competition in this app
    /// is a closed invite group, so a non-member gets the sticker as a picture
    /// and no way in. Nil on older servers ⇒ no chip, since "unknown" here has
    /// to fail closed.
    private var tappableCompetition: PostCompetitionRef? {
        guard let stickered = post.competition_id, !stickered.isEmpty else { return nil }
        return post.competitions?.first { $0.id == stickered && $0.viewer_in == true }
    }

    /// The way into the competition on the photo above it — the trailing half
    /// of `footerMeta`. Same gate (`tappableCompetition`) and same action as
    /// the chip it replaced; only the weight changed.
    private func competitionLink(_ competition: PostCompetitionRef) -> some View {
        Button {
            openCompetition(competition.id)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "trophy.fill")
                    .madFont(size: 10, weight: .semibold)
                    .accessibilityHidden(true)
                Text(competition.displayName)
                    .madFont(size: 12, weight: .semibold, design: .rounded)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.right")
                    .madFont(size: 9, weight: .bold)
                    .opacity(0.7)
                    .accessibilityHidden(true)
            }
            .foregroundColor(.white.opacity(0.6))
            // A line of text, but still a tap target: the frame pads the hit
            // area without adding visible weight.
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open \(competition.displayName) standings")
    }

    private func openCompetition(_ id: String) {
        if let onOpenCompetition {
            onOpenCompetition(id)
            return
        }
        DeepLinkRouter.shared.requestOpenCompetition(id: id)
        NotificationCenter.default.post(
            name: NSNotification.Name("MAD_SwitchTab"),
            object: nil,
            userInfo: ["tab": 1]
        )
    }

    private var commentActionLabel: String? {
        guard let count = post.comment_count, count > 0 else { return nil }
        return "\(count)"
    }

    /// One Share button with one meaning.
    ///
    /// It used to fork: a route IMAGE on your own post, a LINK on anybody
    /// else's, from the same unlabelled paperplane — a control that does two
    /// different things is one nobody learns. Your own walk now opens the story
    /// studio (every face, Instagram included); somebody else's still shares
    /// the link, because exporting a friend's route hands their loop to the
    /// open web and route art is own-content only.
    ///
    /// A buddy walk you were credited on is your walk too: it opens the studio
    /// like a solo post, built from YOUR numbers and YOUR route.
    private func sharePostOrRoute() {
        guard canOpenStudio else {
            onShare?()
            return
        }
        MADHaptics.tap()
        TelemetryService.record(ShareTelemetry.opened)
        let photoURL = sharePhotoURL
        if let photoURL, FeedImageCache.image(for: photoURL) == nil {
            // On screen means almost always cached; a slide swiped to before
            // it finished loading is fetched rather than dropped.
            Task { @MainActor in
                let image = await FeedImageLoader.fullImage(for: photoURL)
                storyShare = storyContent(photo: image)
            }
        } else {
            storyShare = storyContent(photo: photoURL.flatMap { FeedImageCache.image(for: $0) })
        }
    }

    /// The author, or a credited participant on a buddy walk.
    private var canOpenStudio: Bool { isMine || myCoauthorRow != nil }

    /// The picture the share leads with: the slide on screen when it's a
    /// photo — on a buddy walk, whichever shot the viewer swiped to, exactly
    /// like a solo post shares the photo it shows — else the sharer's own
    /// (the map face, the lock).
    private var sharePhotoURL: URL? {
        let pages = mediaPages
        if mediaPage < pages.count {
            switch pages[mediaPage] {
            case .photo(let url, _, _, _): return url
            case .crewPhoto(let url, _, _, _, _, _, _): return url
            default: break
            }
        }
        if !isMine, let mine = myCoauthorRow { return mine.mediaURL }
        return post.storyPhotoURL ?? post.photoURL
    }

    /// This card, as a story. The photo is the one on screen (see
    /// `sharePhotoURL`); its absence simply drops the Photo face rather than
    /// blocking the share.
    private func storyContent(photo: UIImage?) -> MADStoryContent {
        if !isMine, let mine = myCoauthorRow {
            return crewStoryContent(mine, photo: photo)
        }
        let stats = post.stats_snapshot
        var content = MADStoryContent(
            distanceMiles: stats?.distance,
            paceSecondsPerMile: stats?.pace,
            durationSeconds: stats?.duration,
            streak: stats?.streak,
            activityName: Self.activityNoun(post.workout_type, pace: stats?.pace),
            date: nil,
            dateText: stats?.date,
            coordinates: post.routeCoordinates ?? [],
            routeColor: ActivityCardView.color(post.workout_type),
            photo: photo,
            avatar: RouteArtAvatar(name: post.displayName,
                                   imageURL: post.profile_image_url)
        )
        // Lets the studio cut the shared route exactly where the server does.
        content.workoutId = post.workout_id
        return content
    }

    /// A credited participant's story of somebody else's buddy post: their
    /// own distance, time and route — the post's stats snapshot is the
    /// author's, and route art is own-content only — under their own name.
    private func crewStoryContent(_ mine: PostCoauthorItem, photo: UIImage?) -> MADStoryContent {
        let pace = mine.distance_miles.flatMap { miles -> Double? in
            guard miles > 0 else { return nil }
            return DisplayPace.secondsPerMile(distanceMiles: miles,
                                              movingSeconds: mine.moving_seconds,
                                              elapsedSeconds: mine.duration_seconds)
        }
        // The snapshot's streak is the author's. Mine is only known for today.
        let postedToday = RelativeTime.date(from: post.created_at)
            .map { Calendar.current.isDateInToday($0) } ?? false
        var content = MADStoryContent(
            distanceMiles: mine.distance_miles,
            paceSecondsPerMile: pace,
            durationSeconds: mine.duration_seconds,
            streak: postedToday ? UserManager.shared.freshBackendStreak : nil,
            activityName: Self.activityNoun(post.workout_type, pace: pace),
            date: nil,
            dateText: post.stats_snapshot?.date,
            // Hidden from this post by me ⇒ not on my story either.
            coordinates: mine.include_route == false ? [] : (mine.routeCoordinates ?? []),
            routeColor: ActivityCardView.color(post.workout_type),
            photo: photo,
            avatar: RouteArtAvatar(name: mine.displayName,
                                   imageURL: mine.profile_image_url)
        )
        // Same trim the server applies to my line (nil on older servers:
        // the studio then seeds from the route itself).
        content.workoutId = mine.workout_id
        return content
    }

    /// Whose words sit under the card: the author's on the author's slides and
    /// the map, and a crew member's own under THEIR slide — Instagram's rule
    /// for a shared carousel. A buddy post is one card with everyone's
    /// picture on it, and the author's caption under a friend's photo reads
    /// as the friend saying it.
    private var currentCaption: (id: String, name: String, username: String?, text: String)? {
        let pages = mediaPages
        if mediaPage < pages.count,
           case .crewPhoto(_, _, _, let userId, let name, let username, let caption) = pages[mediaPage] {
            guard let caption, !caption.isEmpty else { return nil }
            return (userId, name, username, caption)
        }
        guard let caption = post.caption, !caption.isEmpty else { return nil }
        return (post.user_id, post.displayName, post.username, caption)
    }

    /// Everyone's words, for the MAP face.
    ///
    /// A photo slide belongs to one person, so it carries one caption — theirs.
    /// The map belongs to the whole walk, and it is the one face where the
    /// author's caption alone reads as the only thing anybody said about it.
    /// So the map shows every caption on the post, author first, each under
    /// its own name — the same rows the photo faces show one at a time.
    private var allCaptions: [(id: String, name: String, username: String?, text: String)] {
        var out: [(id: String, name: String, username: String?, text: String)] = []
        if let caption = post.caption, !caption.isEmpty {
            out.append((post.user_id, post.displayName, post.username, caption))
        }
        for coauthor in post.acceptedCoauthors {
            guard let caption = coauthor.caption, !caption.isEmpty else { continue }
            out.append((coauthor.user_id, coauthor.displayName, coauthor.username, caption))
        }
        return out
    }

    @ViewBuilder
    private var captionLine: some View {
        // The map is the whole walk's face, so it carries the whole walk's
        // words; a photo carries the words of whoever took it.
        // The id is the person whose words these are, never the post's author:
        // a crew caption filed under `post.user_id` gave the author's identity
        // to somebody else's line, so swiping between two captioned slides
        // reused the same row rather than replacing it.
        let rows: [(id: String, name: String, username: String?, text: String)] =
            currentFace == .map
                ? allCaptions
                : currentCaption.map { [$0] } ?? []
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(rows, id: \.id) { row in
                    captionRow(name: row.name, username: row.username, text: row.text)
                }
            }
            .padding(.top, 1)
        }
    }

    /// A name and the words after it, as ONE flowing line — the name a link to
    /// that person's profile, the @mentions inside the words links to theirs.
    ///
    /// The name used to be a plain `Text` beside the caption, so the most
    /// prominent name on the card was the one thing on it that didn't open
    /// anybody. Both are links in a single `Text` rather than Buttons, which is
    /// what lets a comment-preview row stay one tap target for the thread while
    /// the name inside it still reaches the profile.
    private func captionRow(name: String, username: String?, text: String) -> some View {
        var line = MentionText.nameLink(name, username: username, size: captionSize)
        line += AttributedString(" ")
        line += MentionText.attributed(text, size: captionSize)
        return Text(line)
            .madFont(size: captionSize, weight: .medium, design: .rounded)
            .foregroundColor(.white.opacity(0.9))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Profile links route in-app — the scheme is ours alone, so a tap
            // is consumed here whether or not this surface routes profiles;
            // handing `mad-mention://` to the system would open nothing.
            .environment(\.openURL, OpenURLAction { url in
                if let username = MentionText.username(from: url) {
                    onTapMention?(username)
                    return .handled
                }
                return .systemAction
            })
    }

    /// A sticker comment in the preview: the name, then the sticker small,
    /// so the card shows the joke instead of its stand-in text.
    private func stickerPreviewRow(name: String, username: String?, sticker: FlameyPackSticker) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(MentionText.nameLink(name, username: username, size: captionSize))
                .madFont(size: captionSize, weight: .medium, design: .rounded)
                .foregroundColor(.white.opacity(0.9))
                .lineLimit(1)
                .environment(\.openURL, OpenURLAction { url in
                    if let username = MentionText.username(from: url) {
                        onTapMention?(username)
                        return .handled
                    }
                    return .systemAction
                })
            Image(sticker.assetName)
                .resizable()
                .scaledToFit()
                .frame(width: 36, height: 36)
                .accessibilityLabel(Text("Sticker: \(sticker.title)"))
            Spacer(minLength: 0)
        }
    }

    /// The last two comments, under the caption — Instagram's rule.
    ///
    /// A conversation nobody sees until they tap through is happening in a
    /// room off the side of the feed. Two lines is enough to show that people
    /// are talking without turning a card into a thread, and the "View all N"
    /// link above them (only once there are more than two) is the way in.
    ///
    /// The block opens comments, including the comment lines themselves —
    /// tapping a comment wants the comment. The commenter's NAME is the one
    /// exception, and it is a link rather than a nested Button precisely so it
    /// can be: it reaches their profile while the rest of the row still opens
    /// the thread, which is Instagram's split.
    @ViewBuilder
    private var commentPreview: some View {
        let preview = post.comment_preview ?? []
        if !preview.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                if let count = post.comment_count, count > preview.count {
                    Button {
                        onOpenComments?()
                    } label: {
                        Text("View all \(count) comments")
                            .madFont(size: 13, weight: .semibold, design: .rounded)
                            .foregroundColor(.white.opacity(0.5))
                    }
                    .buttonStyle(.plain)
                    .disabled(onOpenComments == nil)
                }
                ForEach(preview) { comment in
                    Button {
                        onOpenComments?()
                    } label: {
                        if let sticker = comment.sticker {
                            stickerPreviewRow(name: comment.displayName,
                                              username: comment.username,
                                              sticker: sticker)
                        } else {
                            captionRow(name: comment.displayName,
                                       username: comment.username,
                                       text: comment.content)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(onOpenComments == nil)
                }
            }
            .padding(.top, 1)
        }
    }

    private func footerIconButton(
        icon: String,
        label: String?,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                // Secondary to Hype on purpose: a step smaller and dimmer than
                // the clap, so the row reads as one primary action and two
                // quiet ones of equal weight, with the counts kept.
                Image(systemName: icon)
                    .madFont(size: 20, weight: .regular, maxScale: 1.4)
                if let label {
                    Text(label)
                        .madFont(size: 13, weight: .semibold, design: .rounded, monospacedDigit: true)
                }
            }
            .foregroundColor(.white.opacity(0.62))
            // 44pt in both directions — the dimmer glyph is no reason for a
            // smaller target.
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }

    private var absoluteTimestamp: String? {
        guard let date = RelativeTime.date(from: post.created_at) else { return nil }
        return FeedTimestamp.timestamp(for: date)
    }
}

/// One 4:5 media slide with cached loading and Instagram pinch-zoom. The
/// loaded UIImage feeds the zoom overlay so the floating copy is pixel-
/// identical to what's in the card.
struct ZoomablePhotoSlide: View {
    @Environment(\.feedMediaCornerRadius) private var mediaRadius
    let url: URL?
    /// FRONT & BACK: the same photo arranged the other way round. Non-nil
    /// turns the baked corner inset into a control — tap it and the two
    /// frames trade places.
    ///
    /// Both urls are complete pictures, so this is a crossfade between two
    /// finished images rather than any client-side compositing: nothing here
    /// has to know where the inset is in order to DRAW it, only where to put
    /// the tap (`DualPhotoLayout`, the one definition of that rectangle).
    var flipURL: URL? = nil
    /// Which corner the flip's inset was baked into, so the tap target lands
    /// on the small picture rather than where it used to be.
    var flipCorner: DualInsetCorner = .topTrailing
    var badge: (text: String, icon: String)? = nil
    var onDoubleTap: (() -> Void)? = nil

    @State private var loadedImage: UIImage?
    @State private var loadedFlip: UIImage?
    /// Showing the swapped arrangement. Per-slide and deliberately NOT
    /// persisted: it is a way of looking at one photo, not a preference.
    @State private var flipped = false

    /// Whichever frame is on screen, for the zoom host — pinching a photo has
    /// to magnify the one being looked at.
    private var shownImage: UIImage? {
        flipped ? (loadedFlip ?? loadedImage) : loadedImage
    }

    var body: some View {
        ZStack {
            FeedImageView(url: url, loadedImage: $loadedImage)
            if let flipURL {
                // BOTH frames load, stacked, and the swap is an opacity
                // crossfade between two images already in hand. Fetching the
                // second only on the first tap would put a spinner in the
                // middle of the one gesture this feature is — and a swap that
                // stalls reads as broken, not as loading. Feed rows are lazy,
                // so nothing off screen pays for it.
                FeedImageView(url: flipURL, loadedImage: $loadedFlip)
                    .opacity(flipped ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(4.0 / 5.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: mediaRadius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: mediaRadius, style: .continuous))
        .instagramZoomable(image: shownImage, onDoubleTap: onDoubleTap)
        // AFTER the zoom host, like every other control on a slide — the
        // zoom gesture host eats the taps of anything overlaid before it.
        .overlay {
            if flipURL != nil {
                GeometryReader { geo in
                    DualSwapTapTarget(canvas: geo.size, corner: flipCorner) {
                        MADHaptics.tap()
                        withAnimation(.easeInOut(duration: 0.22)) { flipped.toggle() }
                    }
                }
            }
        }
        .overlay(alignment: .topLeading) {
            if let badge {
                HStack(spacing: 5) {
                    Image(systemName: badge.icon)
                        .madFont(size: 11, weight: .bold, maxScale: 1.5)
                    Text(badge.text)
                        .madFont(size: 12, weight: .bold, design: .rounded)
                }
                .foregroundColor(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.black.opacity(0.55)))
                .padding(10)
                .allowsHitTesting(false)
            }
        }
    }
}

/// Everyone on a buddy walk's post, as a list — the author first, then the
/// crew in the order they were credited (the same order the route colours
/// and the photo slides use). Tapping a row hands that person back to the
/// host, which owns profile navigation; the sheet never presents one itself.
struct PostCrewSheet: View {
    let post: PostItem
    /// Called with the tapped crew member, or nil for the author.
    let onSelect: (PostCoauthorItem?) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                MADTheme.Colors.appBackgroundGradient.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: MADTheme.Spacing.sm) {
                        row(
                            name: post.displayName,
                            imageURL: post.profile_image_url,
                            role: "Posted this",
                            hasPhoto: true
                        ) { onSelect(nil) }
                        ForEach(post.acceptedCoauthors) { member in
                            row(
                                name: member.displayName,
                                imageURL: member.profile_image_url,
                                role: member.mediaURL != nil ? "Added a photo" : "On the walk",
                                hasPhoto: member.mediaURL != nil
                            ) { onSelect(member) }
                        }
                    }
                    .padding(MADTheme.Spacing.md)
                }
            }
            .navigationTitle("\(post.acceptedCoauthors.count + 1) on this walk")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .madFont(size: 15, weight: .bold, design: .rounded)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(
        name: String,
        imageURL: String?,
        role: String,
        hasPhoto: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            MADHaptics.tap()
            action()
        } label: {
            HStack(spacing: MADTheme.Spacing.md) {
                AvatarView(name: name, imageURL: imageURL, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .madFont(size: 14, weight: .semibold, design: .rounded)
                        .foregroundStyle(MADTheme.Colors.madWhite)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(role)
                        .madFont(size: 12, design: .rounded)
                        .foregroundStyle(MADTheme.Colors.madWhite.opacity(0.55))
                }
                Spacer(minLength: MADTheme.Spacing.xs)
                if hasPhoto {
                    Image(systemName: "photo.fill")
                        .madFont(size: 12, weight: .semibold)
                        .foregroundStyle(MADTheme.Colors.madWhite.opacity(0.45))
                        .accessibilityHidden(true)
                }
                Image(systemName: "chevron.right")
                    .madFont(size: 11, weight: .bold)
                    .foregroundStyle(MADTheme.Colors.madWhite.opacity(0.35))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: MADTheme.CornerRadius.large, style: .continuous)
                    .fill(MADTheme.Colors.madWhite.opacity(0.08))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
