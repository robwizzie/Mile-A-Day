import SwiftUI
import UIKit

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

    func open(year: Int? = nil) {
        pending = Request(year: year)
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

    static func == (lhs: YearShareContent, rhs: YearShareContent) -> Bool {
        lhs.review == rhs.review && lhs.avatars.count == rhs.avatars.count && lhs.photos.count == rhs.photos.count
    }

    /// The people any slide names.
    static func people(in review: YearInReview) -> [YearInReview.Person] {
        var out: [YearInReview.Person] = []
        if let p = review.crew?.topHyped { out.append(p) }
        if let p = review.crew?.topFan { out.append(p) }
        if let p = review.nudges?.topNudged { out.append(p) }
        out += review.buddy?.top ?? []
        return out
    }

    static func load(_ review: YearInReview) async -> YearShareContent {
        var content = YearShareContent(review: review)
        await withTaskGroup(of: (String, UIImage?, Int?).self) { group in
            for person in people(in: review) {
                guard let path = person.profileImageUrl, !path.isEmpty else { continue }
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
        return content
    }
}
