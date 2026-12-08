import SwiftUI
import UIKit
import CoreLocation

// MARK: - Story share canvas
//
// The app's other share images are 4:5 and 2:3. An Instagram Story is 9:16, so
// every one of them lands letterboxed with about a third of the screen as empty
// bar — which is most of why a good share card still doesn't get posted. This is
// the one canvas built for that shape.
//
// TWO AXES, and keeping them apart is the whole point. `MADStoryDesign` is WHAT
// the card shows (the photo, the route, the streak). `MADStoryFormat` is WHAT
// SHAPE it arrives in (a full story frame, or a sticker to drop on one). They
// used to be one four-way picker — Photo | Route | Streak | Sticker — which
// asked two different questions in one control and so could not be learned:
// picking "Sticker" silently threw away the design you had chosen, and picking
// a design silently threw away the sticker. Every design now renders in both
// formats off the same layout, so the two choices are independent and neither
// one destroys the other.
//
// Three rules hold on every card:
//   * ONE brand lockup, bottom-left, and it carries mileaday.run. There used to
//     be a second one at the top of every frame — the same logo and wordmark
//     twice on one card, which is the thing that made these read as unfinished.
//     A story link isn't tappable for most accounts, so the URL baked into the
//     picture is the only route from a screenshot back to the app.
//   * The STREAK rides along wherever we have one. It is the number Strava
//     structurally cannot show, and the one most likely to make a viewer ask
//     what app this is.
//   * Distances go through `DistanceUnits`, never a hardcoded "MI". A card is a
//     surface the user reads, and it was the one place still printing miles at
//     someone who set the app to kilometres.
//   * Colours come from `MADTheme` tokens and the flame is the app's OWN
//     (`FlameBuddyView`), so the card looks like the app the user actually
//     opens. Hand-mixed near-copies of either drift, and this
//     file had already drifted: a bespoke orange `flame.fill` belonging to
//     neither style, over a ground a shade darker than the real token.

/// What the card shows.
enum MADStoryDesign: String, CaseIterable, Identifiable {
    case photo, route, streak

    var id: String { rawValue }

    var title: String {
        switch self {
        case .photo: return "Photo"
        case .route: return "Route"
        case .streak: return "Streak"
        }
    }

    var icon: String {
        switch self {
        case .photo: return "photo"
        case .route: return "point.topleft.down.curvedto.point.bottomright.up"
        case .streak: return "flame.fill"
        }
    }
}

/// What shape it arrives in.
enum MADStoryFormat: String, CaseIterable, Identifiable {
    /// The full 9:16 frame. One tap in Instagram and the story is finished.
    case story
    /// A card with transparent surround, dropped draggable onto a story the
    /// walker was already making.
    case sticker

    var id: String { rawValue }

    var title: String {
        switch self {
        case .story: return "Full story"
        case .sticker: return "Sticker"
        }
    }

    /// What picking this actually does, in the sheet, under the control.
    ///
    /// "Sticker" names a property of the FILE — a transparent edge — which no
    /// preview can show, since a preview has to stand it on some background or
    /// other. Without this line the choice is unguessable, and the answer
    /// people reached for was "I'm not sure how sticker works".
    var explainer: String {
        switch self {
        case .story:
            return "Posts as a finished story, ready to share."
        case .sticker:
            return "Saves with a see-through edge, so you can drop it onto a story you're already making."
        }
    }

    var icon: String {
        switch self {
        case .story: return "rectangle.portrait"
        case .sticker: return "square.on.square"
        }
    }

    /// Rendered at scale 3, so the story frame lands at exactly the 1080×1920
    /// Instagram wants and the sticker at 960×1200.
    var size: CGSize {
        switch self {
        case .story: return CGSize(width: 360, height: 640)
        case .sticker: return CGSize(width: 320, height: 400)
        }
    }

    var isTransparent: Bool { self == .sticker }

    var margin: CGFloat { self == .story ? 28 : 22 }

    var cornerRadius: CGFloat { self == .story ? 0 : 30 }

    /// A sticker is narrow enough that a third column squeezes every value.
    var maxStats: Int { self == .story ? 3 : 2 }
}

/// Everything a card can draw. Built by the caller from whatever it has — every
/// field is optional, and a design simply omits what it wasn't given rather
/// than printing a zero.
struct MADStoryContent: Identifiable {
    let id = UUID()
    var distanceMiles: Double?
    var paceSecondsPerMile: Double?
    var durationSeconds: Double?
    var streak: Int?
    var totalMiles: Double?
    /// "Walk" / "Run", for the kicker line above the distance.
    var activityName: String?
    /// When the walk happened — drives `RouteArtView`'s time-of-day cast.
    var date: Date?
    /// Already-formatted date, for callers holding the server's string rather
    /// than a Date (`PostStats.date`). Preferred over formatting `date`.
    var dateText: String?
    var coordinates: [CLLocationCoordinate2D] = []
    var routeColor: Color = MADTheme.Colors.madRed
    var photo: UIImage?
    var avatar: RouteArtAvatar?
    /// The author's profile picture, ALREADY DOWNLOADED.
    ///
    /// `ImageRenderer` drives no view lifecycle, so a badge that fetches its own
    /// picture bakes as initials every time — which is exactly what shipped: a
    /// route card wearing "RO" over somebody's own walk. `ShareStudioView` loads
    /// this before it renders and hands it down; nothing here ever awaits.
    var avatarImage: UIImage?
    /// A deliberately TINY copy of `photo`, drawn scaled-up as the card's
    /// background wash behind the framed photo.
    ///
    /// Not `.blur()`: this has to survive `ImageRenderer`, and a 20pt-wide image
    /// stretched to 360×640 with high interpolation is a smooth gradient by
    /// construction — no effect for the renderer to drop.
    var photoWash: UIImage?
    /// Active energy for the walk, when the caller has it (HealthKit's own, or
    /// the app's estimate). Only ever shown as a plain number — never as a
    /// health claim.
    var calories: Double? = nil
    /// Did this walk (or day) bank the goal? Decides "Mile done." against a
    /// softer line on the Flamey card. nil = unknown ⇒ judged from the
    /// distance (a single walk that covered a mile did the mile).
    var goalMet: Bool? = nil
    /// A week's recap — its presence turns the studio into the WEEK studio.
    var week: WeeklyRecap? = nil
    /// Last month's recap — its presence turns the studio into the MONTH studio.
    var month: MonthlyRecapStats? = nil
    /// An earned medal — its presence turns the studio into the MEDAL studio.
    var medal: ShareMedal? = nil
    /// A race PR — its presence turns the studio into the RECORD studio.
    var record: ShareRecord? = nil
    /// A whole year (Year in Miles), with its downloaded faces and photos — its
    /// presence turns the studio into the YEAR studio.
    var year: YearShareContent? = nil
    /// The dark map snapshot behind the "On the map" route card, resolved by
    /// the studio BEFORE rendering (ImageRenderer can't await a snapshotter).
    /// Generated at exactly `MapRouteShareCard.artSize`.
    var mapUnderlay: RouteMapSnapshot? = nil
    /// The walk's workout id, when the caller has one. Seeds the SAME
    /// per-walk jitter the server uses for hide-start-&-end, so a shared
    /// route card is cut where friends' copy is (`trimmedForSharing`).
    /// Optional: without it the route itself seeds the cut.
    var workoutId: String? = nil
    /// A training moment (a HIIT session, a full plan week, a plan goal): adds
    /// its card. With no walk under it (`distanceMiles == nil`) it is the
    /// whole studio.
    var training: ShareTraining? = nil

    var hasRoute: Bool { coordinates.count >= 2 }
    var hasPhoto: Bool { photo != nil }

    /// Which designs this walk can actually draw. Never offer Route for an
    /// indoor walk — an empty canvas reads as the feature being broken.
    var availableDesigns: [MADStoryDesign] {
        var out: [MADStoryDesign] = []
        if hasPhoto { out.append(.photo) }
        if hasRoute { out.append(.route) }
        if (streak ?? 0) > 0 { out.append(.streak) }
        // Never empty: a walk with no photo, no route and no streak still has a
        // distance, and the streak design degrades to that rather than leaving
        // the sheet with nothing to select.
        return out.isEmpty ? [.streak] : out
    }

    /// Photo first when there is one: a face gets engagement, a map doesn't,
    /// and the whole point is that this actually gets posted.
    var defaultDesign: MADStoryDesign { availableDesigns.first ?? .streak }
}

// MARK: - The card

struct MADStoryCard: View {
    let content: MADStoryContent
    let design: MADStoryDesign
    var format: MADStoryFormat = .story
    /// The Share Studio's stat toggle. nil = this card's own default rail.
    var statKinds: [ShareStatKind]? = nil

    var body: some View {
        ZStack {
            backdrop
            layout
        }
        .frame(width: format.size.width, height: format.size.height)
        .clipShape(RoundedRectangle(cornerRadius: format.cornerRadius, style: .continuous))
        .overlay {
            if format == .sticker {
                RoundedRectangle(cornerRadius: format.cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 1.5)
            }
        }
    }

    // MARK: Ground

    private var backdrop: some View {
        ZStack {
            // The app's OWN ground, straight from the token — not a copy of its
            // stops. This was hand-written here and had already drifted a shade
            // darker at the bottom, which is exactly how a share card stops
            // looking like the app it came from.
            MADTheme.Colors.appBackgroundGradient
            RadialGradient(
                colors: [glowColor.opacity(0.36), glowColor.opacity(0.08), .clear],
                center: UnitPoint(x: 0.82, y: 0.08),
                startRadius: 8, endRadius: format.size.height * 0.55
            )
            // The photo's own colours, washed across the whole frame. The photo
            // ITSELF is drawn uncropped in the art zone — see `artZone`.
            if design == .photo, let wash = content.photoWash ?? content.photo {
                Image(uiImage: wash)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: format.size.width, height: format.size.height)
                    .clipped()
                    .opacity(0.55)
                photoScrim
            }
        }
    }

    /// Keeps the washed photo from competing with the text over it. Gentler than
    /// the scrim this replaced, because it no longer has to rescue white type
    /// sitting directly on a photograph — the photo is in its own frame now.
    private var photoScrim: some View {
        LinearGradient(
            stops: [
                .init(color: .black.opacity(0.34), location: 0.00),
                .init(color: .black.opacity(0.44), location: 0.45),
                .init(color: .black.opacity(0.78), location: 1.00),
            ],
            startPoint: .top, endPoint: .bottom
        )
    }

    private var glowColor: Color {
        design == .streak ? MADTheme.Colors.warning : content.routeColor
    }

    // MARK: Layout
    //
    // One skeleton for all three designs: slack at the top, the art, a CAPPED
    // gap, then the bottom block over the lockup. The cap is what stops the
    // streak design — which has less art than the others — from opening a hole
    // in the middle of the card, which is what a plain pair of Spacers did.

    private var layout: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            artZone
            Spacer(minLength: 0)
                .frame(maxHeight: format == .story ? 26 : 18)
            VStack(alignment: .leading, spacing: 0) {
                bottomBlock
                footer
            }
            .padding(.horizontal, format.margin)
            .padding(.bottom, format.margin)
        }
    }

    /// ONE art treatment, shared by the photo and the route.
    ///
    /// The photo used to be full-bleed `scaledToFill` behind the whole card,
    /// which on a 9:16 frame crops a landscape shot to a letterbox slice and
    /// takes the top off a portrait one — people were sharing a photo with the
    /// subject cut out of it. The route, meanwhile, was a 360-wide canvas with
    /// nothing around it, so its dark rectangle met the card's ground in a hard
    /// horizontal seam across the middle of the design.
    ///
    /// Both now sit in the same inset, rounded, hairline-bordered frame, and the
    /// photo's frame ADOPTS THE PHOTO'S OWN ASPECT (`photoBox`) so it is never
    /// cropped and never letterboxed inside its own border. What fills the rest
    /// of the card is the photo's own colours (`backdrop`).
    @ViewBuilder
    private var artZone: some View {
        switch design {
        case .photo:
            if let photo = content.photo {
                Image(uiImage: photo)
                    .resizable()
                    .scaledToFill()
                    .frame(width: photoBox.width, height: photoBox.height)
                    .clipped()
                    .modifier(ArtFrame(cornerRadius: artCorner))
            }
        case .route:
            RouteArtView.still(
                coordinates: content.coordinates,
                routeColor: content.routeColor,
                authorAvatar: content.avatar,
                // Preloaded, keyed the way RouteArtView keys them (the raw
                // imageURL string). Without this the badge draws initials.
                avatarImages: avatarImages,
                showsMileMarkers: format == .story,
                paletteDate: content.date,
                size: routeArtSize
            )
            .frame(width: routeArtSize.width, height: routeArtSize.height)
            .modifier(ArtFrame(cornerRadius: artCorner))
        case .streak:
            streakBlock
        }
    }

    private var avatarImages: [String: UIImage] {
        guard let key = content.avatar?.imageURL, !key.isEmpty,
              let image = content.avatarImage else { return [:] }
        return [key: image]
    }

    /// The art frame's outer bounds. Inset from the card edge so the frame reads
    /// as a card ON the design rather than as the design itself.
    private var artWidth: CGFloat { format.size.width - (format == .story ? 40 : 44) }

    private var artMaxHeight: CGFloat { format == .story ? 340 : 208 }

    private var artCorner: CGFloat { format == .story ? 20 : 16 }

    /// The photo's own aspect, scaled to fit the art bounds — computed rather
    /// than left to `.aspectRatio(.fit)` inside a `.frame`, which sizes the
    /// FRAME to the bounds and letterboxes the image inside it (transparent
    /// bars inside the border, which is the thing this design is avoiding).
    private var photoBox: CGSize {
        let bounds = CGSize(width: artWidth, height: artMaxHeight)
        guard let photo = content.photo,
              photo.size.width > 0, photo.size.height > 0 else { return bounds }
        let aspect = photo.size.width / photo.size.height
        var width = bounds.width
        var height = width / aspect
        if height > bounds.height {
            height = bounds.height
            width = height * aspect
        }
        return CGSize(width: width, height: height)
    }

    private var routeArtSize: CGSize {
        CGSize(width: artWidth, height: format == .story ? 320 : 190)
    }

    @ViewBuilder
    private var bottomBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The streak design already carries its headline number up in the
            // art zone, so repeating a distance hero under it would give the
            // card two competing subjects.
            if design != .streak {
                if let kicker {
                    Text(kicker)
                        .font(.system(size: format == .story ? 11.5 : 10,
                                      weight: .black, design: .rounded))
                        .tracking(2.4)
                        .foregroundColor(.white.opacity(0.45))
                        .lineLimit(1)
                        .padding(.bottom, 10)
                }
                heroRow
            }
            if !stats.isEmpty {
                statRail
                    .padding(.top, design == .streak ? 0 : (format == .story ? 18 : 14))
            }
        }
    }

    private var heroRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(heroValue)
                .font(.system(size: format == .story ? 78 : 58,
                              weight: .black, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.white)
            Text(DistanceUnits.current.abbreviation.uppercased())
                .font(.system(size: format == .story ? 20 : 16,
                              weight: .black, design: .rounded))
                .tracking(1.4)
                .foregroundColor(.white.opacity(0.5))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.55)
    }

    private var streakBlock: some View {
        VStack(spacing: 0) {
            // Sized by `ShareStyleFlame` itself: a dressed Flamey is fitted
            // to his outfit (a square frame here clipped nothing but let a
            // crown or a companion run into the number and off the card).
            heroFlame
                .accessibilityHidden(true)

            Text("\(content.streak ?? 0)")
                .font(.system(size: format == .story ? 116 : 84,
                              weight: .black, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.top, format == .story ? 4 : 2)

            Text("DAY STREAK")
                .font(.system(size: format == .story ? 13 : 11,
                              weight: .black, design: .rounded))
                .tracking(format == .story ? 4.5 : 3.6)
                .foregroundColor(MADTheme.Colors.warning)
                .padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, format.margin)
    }

    private var flameSize: CGFloat { format == .story ? 150 : 106 }

    /// The SAME flame the user's own dashboard draws, so the card they share
    /// looks like the app they opened.
    ///
    /// It was an SF Symbol `flame.fill` under a hand-mixed orange gradient —
    /// which is neither of the app's two flames and belongs to neither style.
    ///
    /// Both get `still: true`. A card is baked by `ImageRenderer`, which drives
    /// no view lifecycle, so the flame's 12 fps flicker/blink would be
    /// snapshotted wherever it happened to land — Flamey mid-blink, baked into
    /// a picture somebody posts. It has to be a parameter: Reduce Motion, which
    /// the flames already branch on, is a READ-ONLY environment value and
    /// cannot be forced from a caller.
    /// The SAME flame the user's own dashboard draws — see `ShareStyleFlame`.
    private var heroFlame: some View {
        ShareStyleFlame(size: flameSize,
                        maxWidth: format.size.width - (format == .story ? 28 : 44),
                        maxHeight: flameSize * (format == .story ? 1.25 : 1.12))
    }

    /// Equal columns under one hairline, split by hairlines. An `HStack` with
    /// fixed spacing let the columns drift with their content, which is what
    /// made the old stat row read as three loose labels rather than a rail.
    private var statRail: some View {
        ShareStatRail(stats: stats, format: format)
    }

    /// The download driver, and the card's only brand lockup.
    private var footer: some View {
        ShareLockup(format: format)
    }

    // MARK: Values

    private var heroValue: String {
        (content.distanceMiles ?? 0).distanceText
    }

    private var kicker: String? {
        let parts = [displayDate, content.activityName?.uppercased()].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Capped at the format's column count, so a sticker never squeezes three
    /// values into 320pt.
    private var stats: [MADStoryStat] {
        if let statKinds {
            return ShareStatKind.rail(statKinds, content: content,
                                      hero: design == .streak ? .streak : .distance,
                                      limit: format.maxStats)
        }
        return Array(allStats.prefix(format.maxStats))
    }

    private var allStats: [MADStoryStat] {
        var out: [MADStoryStat] = []
        switch design {
        case .photo, .route:
            if let pace = content.paceSecondsPerMile, pace > 0 {
                out.append(MADStoryStat(value: paceText(pace), label: "PACE"))
            }
            if let duration = content.durationSeconds, duration > 0 {
                out.append(MADStoryStat(value: RunStatsStickerView.durationText(duration),
                                        label: "TIME"))
            }
            if let streak = content.streak, streak > 0 {
                out.append(MADStoryStat(value: "\(streak)", label: "STREAK",
                                        tint: MADTheme.Colors.warning))
            }
        case .streak:
            if let distance = content.distanceMiles, distance > 0 {
                out.append(MADStoryStat(value: distance.distanceText, label: "TODAY"))
            }
            if let pace = content.paceSecondsPerMile, pace > 0 {
                out.append(MADStoryStat(value: paceText(pace), label: "PACE"))
            }
            if let total = content.totalMiles, total > 0 {
                // Lifetime totals are whole units — two decimals on a four-digit
                // number is false precision and it blows the column's width.
                out.append(MADStoryStat(value: "\(Int(total.inDisplayUnit))", label: "TOTAL"))
            }
        }
        return out
    }

    /// Pace is stored per MILE and shown per display unit, like everywhere else.
    private func paceText(_ secondsPerMile: Double) -> String {
        RunStatsStickerView.paceText(secondsPerMile.pacePerDisplayUnit)
    }

    private var displayDate: String? {
        if let text = content.dateText, !text.isEmpty { return text.uppercased() }
        if let date = content.date { return Self.dateFormatter.string(from: date).uppercased() }
        return nil
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()
}

/// The rounded, hairline-bordered, shadowed frame both art faces wear.
///
/// A `ViewModifier` rather than two copies: the photo and the route drifting
/// apart on corner radius or border is exactly the kind of near-copy this file
/// has already been burned by.
struct ArtFrame: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.5), radius: 18, x: 0, y: 10)
    }
}

/// One column of the stat rail.
struct MADStoryStat {
    let value: String
    let label: String
    var tint: Color = .white
}

// MARK: - Rendering

extension MADStoryCard {
    /// A tiny copy of a photo, for the card's background wash.
    ///
    /// 20pt wide. Drawn back up to card size with high interpolation it IS a
    /// blur — and unlike `.blur()` there is no effect for `ImageRenderer` to
    /// drop, which matters because the render is the only version anyone sees.
    static func wash(from photo: UIImage) -> UIImage? {
        let width: CGFloat = 20
        guard photo.size.width > 0, photo.size.height > 0 else { return nil }
        let size = CGSize(width: width, height: max(1, width * photo.size.height / photo.size.width))
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            photo.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// The image handed to Instagram (or the share sheet).
    ///
    /// Scale 3 over the design size. Opaque for the story frame and transparent
    /// for the sticker — a sticker with a black rectangle behind it is not a
    /// sticker.
    @MainActor
    static func render(content: MADStoryContent,
                       design: MADStoryDesign,
                       format: MADStoryFormat) -> UIImage? {
        let renderer = ImageRenderer(
            content: MADStoryCard(content: content, design: design, format: format)
        )
        renderer.scale = 3.0
        renderer.isOpaque = !format.isTransparent
        return renderer.uiImage
    }
}

// MARK: - Goal celebration

extension GoalCompletionStats {
    /// This DAY, as a story card.
    ///
    /// One construction shared by all three goal celebrations (classic, Modern,
    /// Fun) rather than three copies — the two dashboard heroes forked their
    /// stat line exactly this way and drifted.
    ///
    /// Deliberately no route: a goal celebration is about the day, which can be
    /// several walks, and pinning one walk's line under the day's rollup is the
    /// mismatch `dayRollupStats` exists to avoid. That leaves the Streak design,
    /// which is the one this moment wants anyway.
    ///
    /// This extension lives HERE and not in CelebrationManager.swift, which is
    /// a Watch target member: a dependency added there compiles on iPhone and
    /// fails the Watch with "Cannot find 'MADStoryContent' in scope".
    var storyContent: MADStoryContent {
        var content = MADStoryContent(
            distanceMiles: todaysDistance,
            // `todaysAveragePace` is MINUTES per mile; every consumer that
            // wants seconds multiplies by 60 (RunPostService, SocialFeedView).
            paceSecondsPerMile: todaysAveragePace.map { $0 * 60 },
            durationSeconds: todaysTotalDuration > 0 ? todaysTotalDuration : nil,
            streak: currentStreak,
            totalMiles: totalLifetimeMiles,
            date: Date()
        )
        // A goal celebration only ever fires on a banked goal.
        content.goalMet = true
        content.calories = todaysCalories >= 1 ? todaysCalories : nil
        return content
    }

    /// Where the studio opens from a goal celebration — the Duolingo moment.
    /// A milestone day (the app's own `StreakMilestone` days) opens on the
    /// milestone card; any other day on the flame the user's dashboard draws
    /// (Flamey on Fun, the streak on Modern).
    var shareTemplate: ShareTemplate {
        if streakMilestone != nil || ShareMilestone.isMilestone(currentStreak) { return .streakMilestone }
        return DashboardStylePreference.current == .fun ? .flameyMile : .streakFlame
    }

    /// The celebration's share CTA. "Share your streak" on a milestone, where
    /// the number IS the achievement.
    var shareTitle: String {
        (streakMilestone != nil || ShareMilestone.isMilestone(currentStreak)) ? "Share your streak" : "Share your mile"
    }
}
