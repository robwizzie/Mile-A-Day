import SwiftUI
import UIKit
import MapKit

/// Year in Miles: loads a year (`GET /users/:id/year-in-review`) and the list
/// of years that have one (`…/year-in-review/years`).
///
/// A server that predates the endpoint answers 404, and a year that is not
/// over yet 403: both mean "nothing to show", never an error screen. A year
/// can only come from the server — HealthKit history on the phone is clamped
/// (`HistoryWindow`), so there is no local fallback to build one from.
enum YearInMilesService {

    enum LoadError: Error, Equatable {
        /// The year is not out yet, or this server has no such thing.
        case unavailable
        /// Offline, 5xx, an unreadable body.
        case failed
    }

    private static var userId: String? {
        guard let id = UserDefaults.standard.string(forKey: "backendUserId"), !id.isEmpty else { return nil }
        return id
    }

    static func load(year: Int?) async -> Result<YearInReview, LoadError> {
        guard let userId else { return .failure(.unavailable) }
        var endpoint = "/users/\(userId)/year-in-review"
        if let year { endpoint += "?year=\(year)" }
        do {
            let review = try await APIClient.fancyFetch(endpoint: endpoint, responseType: YearInReview.self)
            guard review.year > 0, review.available else { return .failure(.unavailable) }
            return .success(review)
        } catch APIError.notFound {
            return .failure(.unavailable)
        } catch {
            // 403 `year_not_ready`, 400 `invalid_year`, 404 `year_in_review_off`:
            // APIClient surfaces the body's `error` text, not its `code`.
            let text = error.localizedDescription.lowercased()
            if ["january", "out of range", "four-digit", "unavailable"].contains(where: text.contains) {
                return .failure(.unavailable)
            }
            print("[YearInMiles] load failed: \(error.localizedDescription)")
            return .failure(.failed)
        }
    }

    /// The years to list. Empty on any failure: the archive card and the
    /// launch tile simply don't draw.
    static func years() async -> YearInReviewYears? {
        guard TokenStore.hasTokens, let userId else { return nil }
        return try? await APIClient.fancyFetch(
            endpoint: "/users/\(userId)/year-in-review/years",
            responseType: YearInReviewYears.self
        )
    }
}

/// App-wide door to the story and the home for "which years exist": the
/// Dashboard tile, the Profile archive, a push and a deep link all go through
/// here, so the story is presented from ONE node (`MainTabView`).
@MainActor
final class YearInMilesCenter: ObservableObject {
    static let shared = YearInMilesCenter()
    private init() {}

    struct Request: Identifiable, Equatable {
        let id = UUID()
        /// nil = last year.
        let year: Int?
    }

    @Published var pending: Request?
    @Published private(set) var years: [YearInReviewYears.Entry] = []
    @Published private(set) var featuredYear: Int?
    /// Bumped when a year is marked watched, so tiles re-read `hasWatched`.
    @Published private(set) var watchedVersion = 0

    private var loadedAt: Date?
    private var loadedFor: String?

    /// Presented WITHOUT the system's slide-up: the story opens itself, out
    /// of the screen (`YearInMilesStoryView.opened`).
    func open(year: Int? = nil) {
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) { pending = Request(year: year) }
    }

    /// For callers dismissing their own sheet first (the notification inbox).
    func openAfterDismiss(year: Int? = nil) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.open(year: year)
        }
    }

    /// Reads the list at most once an hour per account. Cheap, but both the
    /// Dashboard and the Profile ask.
    func refreshIfStale() async {
        let account = UserDefaults.standard.string(forKey: "backendUserId") ?? ""
        if loadedFor == account, let loadedAt, Date().timeIntervalSince(loadedAt) < 3600 { return }
        guard let result = await YearInMilesService.years() else { return }
        loadedAt = Date()
        loadedFor = account
        years = result.years
        featuredYear = result.featuredYear
    }

    // MARK: Watched

    private func watchedKey(_ year: Int) -> String {
        "MAD_YearInMilesWatched_\(UserDefaults.standard.string(forKey: "backendUserId") ?? "")_\(year)"
    }

    func hasWatched(_ year: Int) -> Bool {
        UserDefaults.standard.bool(forKey: watchedKey(year))
    }

    func markWatched(_ year: Int) {
        guard !hasWatched(year) else { return }
        UserDefaults.standard.set(true, forKey: watchedKey(year))
        watchedVersion += 1
    }
}

/// Everything a Year in Miles card draws that had to be DOWNLOADED first.
/// `ImageRenderer` drives no view lifecycle, so the story loads these once and
/// hands them to every card (and on to the Share Studio); nothing in a card
/// ever awaits.
struct YearShareContent: Equatable {
    var review: YearInReview
    /// Profile pictures by user id.
    var avatars: [String: UIImage] = [:]
    /// The year's top photos, in the server's order (missing ones dropped).
    var photos: [UIImage] = []
    /// The user's own profile picture, for the collectible card.
    var me: UIImage? = nil
    /// The home-turf map: every dot placed, over a street map when one could
    /// be drawn.
    var map: YearMapRender? = nil

    static func == (lhs: YearShareContent, rhs: YearShareContent) -> Bool {
        lhs.review == rhs.review && lhs.avatars.count == rhs.avatars.count && lhs.photos.count == rhs.photos.count
            && (lhs.me == nil) == (rhs.me == nil) && (lhs.map?.image == nil) == (rhs.map?.image == nil)
    }

    /// The people any slide names.
    static func people(in review: YearInReview) -> [YearInReview.Person] {
        var out: [YearInReview.Person] = []
        out += review.crew?.hyped ?? []
        out += review.crew?.fans ?? []
        if let p = review.nudges?.topNudged { out.append(p) }
        out += review.nudges?.topNudgedList ?? []
        out += review.nudges?.topNudgers ?? []
        out += (review.friendsRank?.friends ?? []).filter { !$0.isMe }.map(\.person)
        out += (review.ghost?.races ?? []).compactMap(\.friend)
        out += review.buddy?.top ?? []
        if let p = review.compete?.rival?.person { out.append(p) }
        return out
    }

    static func load(_ review: YearInReview) async -> YearShareContent {
        var content = YearShareContent(review: review)
        await withTaskGroup(of: (String, UIImage?, Int?).self) { group in
            // A person several slides name is downloaded once.
            var asked = Set<String>()
            for person in people(in: review) {
                guard let path = person.profileImageUrl, !path.isEmpty, asked.insert(person.userId).inserted else { continue }
                group.addTask { (person.userId, await RouteAvatarImageLoader.loadImage(for: path), nil) }
            }
            for (index, photo) in (review.photos?.top ?? []).prefix(4).enumerated() {
                group.addTask { (photo.postId, await RouteAvatarImageLoader.loadImage(for: photo.mediaUrl), index) }
            }
            var photos: [Int: UIImage] = [:]
            for await (key, image, index) in group {
                guard let image else { continue }
                if let index { photos[index] = image } else { content.avatars[key] = image }
            }
            content.photos = photos.keys.sorted().compactMap { photos[$0] }
        }
        // The user's own picture: the signed-in profile's, else the one the
        // server put on their own row of the friends list (the local profile
        // can be stale or not loaded yet when the story opens).
        let local = await MainActor.run(body: { UserManager.shared.currentUser.profileImageUrl })
        let listed = review.friendsRank?.friends.first(where: \.isMe)?.person.profileImageUrl
        for path in [local, listed].compactMap({ $0 }).filter({ !$0.isEmpty }) where content.me == nil {
            content.me = await RouteAvatarImageLoader.loadImage(for: path)
        }
        if let map = review.map {
            content.map = await YearMapRender.make(map)
        }
        return content
    }
}

/// The home-turf map, ready to draw: each ~110 m cell as a point in the map's
/// own 0…1 space, and (when MapKit could draw one) the street map under them.
/// Built once by the story, because a card can never await.
struct YearMapRender {
    struct Dot {
        var x: CGFloat
        var y: CGFloat
        var heat: Double
        /// More of this cell's workouts were runs than walks.
        var run: Bool
    }

    /// Width over height of the map space (and of `image`).
    static let size = CGSize(width: 304, height: 380)

    var image: UIImage?
    /// Hottest first.
    var dots: [Dot]
    /// Points per ~110 m cell at `size`, to size the dots.
    var cellPoints: CGFloat

    static func make(_ map: YearInReview.HeatMap) async -> YearMapRender? {
        guard !map.cells.isEmpty else { return nil }
        let midLat = (map.focusMinLat + map.focusMaxLat) / 2
        let midLng = (map.focusMinLng + map.focusMaxLng) / 2
        let squeeze = max(0.2, cos(midLat * .pi / 180))
        // Grow the focus window to the map's shape, with a margin.
        var latSpan = max(map.focusMaxLat - map.focusMinLat, 0.012) * 1.18
        var lngSpan = max(map.focusMaxLng - map.focusMinLng, 0.012 / squeeze) * 1.18
        let aspect = Double(size.width / size.height)
        if (lngSpan * squeeze) / latSpan > aspect {
            latSpan = (lngSpan * squeeze) / aspect
        } else {
            lngSpan = (latSpan * aspect) / squeeze
        }
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: midLat, longitude: midLng),
            span: MKCoordinateSpan(latitudeDelta: latSpan, longitudeDelta: lngSpan)
        )
        let run: (Int) -> Bool = { index in
            index < map.runShare.count ? map.runShare[index] >= 0.5 : true
        }

        let options = MKMapSnapshotter.Options()
        options.region = region
        options.size = size
        options.traitCollection = UITraitCollection { traits in
            traits.userInterfaceStyle = .dark
            traits.displayScale = 3
        }
        let style = MKStandardMapConfiguration(emphasisStyle: .muted)
        style.pointOfInterestFilter = .excludingAll
        style.showsTraffic = false
        options.preferredConfiguration = style

        if let snapshot = try? await MKMapSnapshotter(options: options).start() {
            var dots: [Dot] = []
            for (index, cell) in map.cells.enumerated() {
                let p = snapshot.point(for: CLLocationCoordinate2D(latitude: cell[0], longitude: cell[1]))
                let x = p.x / size.width
                let y = p.y / size.height
                guard x > -0.02, x < 1.02, y > -0.02, y < 1.02 else { continue }
                dots.append(Dot(x: x, y: y, heat: cell[2], run: run(index)))
            }
            let a = snapshot.point(for: CLLocationCoordinate2D(latitude: midLat, longitude: midLng))
            let b = snapshot.point(for: CLLocationCoordinate2D(latitude: midLat + 0.001, longitude: midLng))
            return YearMapRender(image: snapshot.image, dots: dots, cellPoints: max(abs(a.y - b.y), 1))
        }
        // Offline: the same dots, placed by hand, on no map at all.
        var dots: [Dot] = []
        for (index, cell) in map.cells.enumerated() {
            let x = 0.5 + (cell[1] - midLng) / lngSpan
            let y = 0.5 - (cell[0] - midLat) / latSpan
            guard x > -0.02, x < 1.02, y > -0.02, y < 1.02 else { continue }
            dots.append(Dot(x: CGFloat(x), y: CGFloat(y), heat: cell[2], run: run(index)))
        }
        return YearMapRender(image: nil, dots: dots, cellPoints: max(size.height * CGFloat(0.001 / latSpan), 1))
    }
}
