import SwiftUI

/// How a club number is written. Miles and paces are stored per mile and
/// converted here, at the formatter, like everywhere else.
enum ClubFormat {
    static func distance(_ miles: Double) -> String {
        let value = miles.inDisplayUnit
        let number = value >= 100 ? String(format: "%.0f", value) : String(format: "%.1f", value)
        return "\(number) \(DistanceUnits.current.abbreviation)"
    }

    static func pace(_ secondsPerMile: Double) -> String {
        guard secondsPerMile > 0, secondsPerMile.isFinite else { return "—" }
        let total = Int((secondsPerMile / DistanceUnits.current.perMile).rounded())
        return String(format: "%d:%02d", total / 60, total % 60) + " " + DistanceUnits.current.paceSuffix
    }

    static func days(_ count: Int) -> String {
        count == 1 ? String(localized: "1 day") : String(localized: "\(count) days")
    }

    static func value(_ value: Double, metric: LeaderboardMetric) -> String {
        switch metric {
        case .milesRan, .milesTotal: return distance(value)
        case .pace: return pace(value)
        case .streak: return days(Int(value))
        }
    }

    private static let dayParser: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let dayPrinter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return f
    }()

    /// "2026-11-29" as "Nov 29" in the reader's language.
    static func day(_ iso: String?) -> String? {
        guard let iso, let date = dayParser.date(from: iso) else { return nil }
        return dayPrinter.string(from: date)
    }
}

// MARK: - Leaderboard

/// The club's leaderboard: its members ranked together, friends or not.
/// Members who keep workouts private aren't ranked (the server leaves them out).
struct ClubLeaderboardSection: View {
    let club: RunClub
    let reloadToken: Int
    let onOpenProfile: (BackendUser) -> Void

    @State private var metric: LeaderboardMetric = .milesTotal
    @State private var period: LeaderboardPeriod = .week
    @State private var page: LeaderboardPage?
    @State private var isLoading = true
    @State private var failed = false

    private var key: String { "\(metric.rawValue)|\(period.rawValue)|\(reloadToken)" }

    var body: some View {
        VStack(spacing: 12) {
            pickers
            if isLoading && page == nil {
                ProgressView().tint(.white).padding(.top, 30)
            } else if failed && page == nil {
                ClubEmptyState(
                    systemImage: "wifi.exclamationmark",
                    title: String(localized: "Couldn't load the leaderboard"),
                    message: String(localized: "Pull down to try again.")
                )
            } else if let page, !page.entries.isEmpty {
                VStack(spacing: 0) {
                    ForEach(page.entries) { entry in
                        row(entry)
                        if entry.id != page.entries.last?.id {
                            Divider().overlay(Color.white.opacity(0.06))
                        }
                    }
                }
                .clubCard()
                if let mine = page.current_user_entry, !page.entries.contains(where: { $0.user_id == mine.user_id }) {
                    row(mine).clubCard()
                }
            } else {
                ClubEmptyState(
                    systemImage: "trophy.fill",
                    title: String(localized: "No one's on the board yet"),
                    message: period.phrase.map { String(localized: "Be the first to log a mile \($0).") }
                        ?? String(localized: "Be the first to log a mile.")
                )
            }
        }
        .task(id: key) { await load() }
    }

    private var pickers: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LeaderboardMetric.allCases) { option in
                        chip(option.shortName, isOn: metric == option) { metric = option }
                    }
                }
            }
            if metric.usesPeriod {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(LeaderboardPeriod.allCases) { option in
                            chip(option.displayName, isOn: period == option) { period = option }
                        }
                    }
                }
            }
        }
    }

    private func chip(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button {
            MADHaptics.tap()
            action()
        } label: {
            Text(title)
                .madFont(size: 13, weight: .semibold, design: .rounded, maxScale: 1.3)
                .lineLimit(1)
                .foregroundColor(isOn ? .white : .white.opacity(0.7))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Capsule().fill(isOn ? MADTheme.Colors.madRed : Color.white.opacity(0.07)))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func row(_ entry: LeaderboardEntry) -> some View {
        Button {
            guard !entry.is_current_user else { return }
            onOpenProfile(BackendUser(
                user_id: entry.user_id, username: entry.username, email: nil,
                first_name: entry.first_name, last_name: entry.last_name, bio: nil,
                profile_image_url: entry.profile_image_url, apple_id: nil, auth_provider: nil, role: nil
            ))
        } label: {
            HStack(spacing: 12) {
                Text("\(entry.rank)")
                    .madFont(size: 14, weight: .heavy, design: .rounded, maxScale: 1.3)
                    .foregroundColor(entry.rank <= 3 ? MADTheme.Colors.madRed : .white.opacity(0.5))
                    .frame(minWidth: 24)
                    .lineLimit(1)
                AvatarView(name: entry.fullName, imageURL: entry.profile_image_url, size: 36)
                Text(entry.is_current_user ? String(localized: "You") : entry.fullName)
                    .madFont(size: 15, weight: .semibold, design: .rounded)
                    .foregroundColor(.white)
                    .madNameLines()
                Spacer(minLength: 6)
                Text(ClubFormat.value(entry.value, metric: metric))
                    .madFont(size: 14, weight: .bold, design: .rounded, monospacedDigit: true)
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(1)
            }
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let result = try await ClubService.leaderboard(clubId: club.club_id, metric: metric, period: period)
            guard !Task.isCancelled else { return }
            page = result
            failed = false
        } catch {
            guard !Task.isCancelled else { return }
            page = nil
            failed = true
        }
    }
}

// MARK: - Stats

/// Roll call, club miles, the club's streak, its records and last week's awards.
struct ClubStatsSection: View {
    let club: RunClub
    let reloadToken: Int
    let onOpenProfile: (BackendUser) -> Void

    @State private var stats: ClubStats?
    @State private var isLoading = true
    @State private var failed = false

    var body: some View {
        VStack(spacing: 12) {
            if let stats {
                rollCall(stats.roll_call)
                totals(stats)
                if let records = stats.records { recordsCard(records) }
                if let awards = stats.awards { awardsCard(awards) }
            } else if isLoading {
                ProgressView().tint(.white).padding(.top, 30)
            } else if failed {
                ClubEmptyState(
                    systemImage: "wifi.exclamationmark",
                    title: String(localized: "Couldn't load the stats"),
                    message: String(localized: "Pull down to try again.")
                )
            }
        }
        .task(id: reloadToken) { await load() }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .madFont(size: 13, weight: .semibold, design: .rounded)
            .foregroundColor(.white.opacity(0.6))
    }

    private func rollCall(_ roll: ClubStats.RollCall) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            label(String(localized: "Today's roll call"))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(roll.done)")
                    .madFont(size: 34, weight: .heavy, design: .rounded, maxScale: 1.4)
                    .foregroundColor(.white)
                Text("of \(roll.of) got their mile")
                    .madFont(size: 15, weight: .semibold, design: .rounded)
                    .foregroundColor(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
            let faces = roll.faces ?? []
            if !faces.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: -8) {
                        ForEach(faces) { person in
                            Button {
                                if person.is_current_user != true { onOpenProfile(person.asBackendUser) }
                            } label: {
                                AvatarView(name: person.displayName, imageURL: person.profile_image_url, size: 34)
                                    .overlay(Circle().strokeBorder(Color.black.opacity(0.6), lineWidth: 2))
                                    .accessibilityLabel(person.displayName)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            if roll.viewer_done == false {
                Text("You haven't got yours yet today.")
                    .madFont(size: 13, weight: .medium, design: .rounded)
                    .foregroundColor(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .clubCard()
    }

    private func totals(_ stats: ClubStats) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            label(String(localized: "Club miles"))
            HStack(alignment: .top, spacing: 8) {
                figure(ClubFormat.distance(stats.miles.week), String(localized: "This week"))
                figure(ClubFormat.distance(stats.miles.month), String(localized: "This month"))
                figure(ClubFormat.distance(stats.miles.since_joining), String(localized: "All time"))
            }
            if let streak = stats.club_streak, streak.days > 0 {
                Divider().overlay(Color.white.opacity(0.06))
                HStack(spacing: 8) {
                    Image(systemName: "flame.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.orange)
                        .accessibilityHidden(true)
                    Text(streak.at_least == true
                         ? String(localized: "Club streak: more than \(ClubFormat.days(streak.days))")
                         : String(localized: "Club streak: \(ClubFormat.days(streak.days))"))
                        .madFont(size: 15, weight: .bold, design: .rounded)
                        .foregroundColor(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Days in a row at least one member got their mile.")
                    .madFont(size: 12, weight: .medium, design: .rounded)
                    .foregroundColor(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .clubCard()
    }

    private func figure(_ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .madFont(size: 18, weight: .heavy, design: .rounded, maxScale: 1.3)
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(caption)
                .madFont(size: 12, weight: .medium, design: .rounded, maxScale: 1.3)
                .foregroundColor(.white.opacity(0.55))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func recordsCard(_ records: ClubStats.Records) -> some View {
        if records.longest_workout != nil || records.fastest_mile != nil || records.longest_streak != nil {
            VStack(alignment: .leading, spacing: 4) {
                label(String(localized: "Club records"))
                if let r = records.longest_workout {
                    holder(r, "ruler.fill", String(localized: "Longest workout"), ClubFormat.distance(r.value))
                }
                if let r = records.fastest_mile {
                    holder(r, "stopwatch.fill", String(localized: "Fastest mile"), ClubFormat.pace(r.value))
                }
                if let r = records.longest_streak {
                    holder(r, "flame.fill", String(localized: "Longest streak"), ClubFormat.days(Int(r.value)))
                }
            }
            .clubCard()
        }
    }

    private func awardsCard(_ awards: ClubStats.Awards) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                label(String(localized: "Last week's awards"))
                Spacer(minLength: 6)
                if let from = ClubFormat.day(awards.week_starts_on), let to = ClubFormat.day(awards.week_ends_on) {
                    Text("\(from) – \(to)")
                        .madFont(size: 12, weight: .medium, design: .rounded, maxScale: 1.3)
                        .foregroundColor(.white.opacity(0.5))
                        .lineLimit(1)
                }
            }
            if awards.isEmpty {
                Text("No awards yet. They're handed out after each full week.")
                    .madFont(size: 14, weight: .medium, design: .rounded)
                    .foregroundColor(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
            if let a = awards.most_miles {
                holder(a, "trophy.fill", String(localized: "Most miles"), ClubFormat.distance(a.value))
            }
            if let a = awards.biggest_jump {
                holder(a, "arrow.up.right", String(localized: "Biggest jump"), "+" + ClubFormat.distance(a.value))
            }
            if let a = awards.early_bird {
                holder(a, "sunrise.fill", String(localized: "Early bird"),
                       String(localized: "\(Int(a.value)) early starts"))
            }
            if let a = awards.most_hype {
                holder(a, "hands.clap.fill", String(localized: "Most hype"),
                       String(localized: "\(Int(a.value)) hypes"))
            }
        }
        .clubCard()
    }

    private func holder(_ holder: ClubStats.Holder, _ icon: String, _ title: String, _ value: String) -> some View {
        Button {
            if holder.user.is_current_user != true { onOpenProfile(holder.user.asBackendUser) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(MADTheme.Colors.madRed)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .madFont(size: 12, weight: .medium, design: .rounded)
                        .foregroundColor(.white.opacity(0.55))
                        .lineLimit(1)
                    Text(holder.user.displayName)
                        .madFont(size: 15, weight: .semibold, design: .rounded)
                        .foregroundColor(.white)
                        .madNameLines()
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(value)
                        .madFont(size: 14, weight: .bold, design: .rounded, monospacedDigit: true)
                        .foregroundColor(.white.opacity(0.9))
                        .lineLimit(1)
                    if let day = ClubFormat.day(holder.on) {
                        Text(day)
                            .madFont(size: 11, weight: .medium, design: .rounded, maxScale: 1.3)
                            .foregroundColor(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                }
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            stats = try await ClubService.stats(clubId: club.club_id)
            failed = false
        } catch {
            failed = stats == nil
        }
    }
}
