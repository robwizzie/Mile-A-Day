import SwiftUI

/// Home's door to Year in Miles, in January only (`featuredYear`).
///
/// A full tile until the story has been watched once, then a slim row for the
/// rest of the month, then nothing: the year stays on Profile › Stats for good
/// (`YearInMilesArchiveCard`). Draws NOTHING outside that window, so it sits
/// in the Dashboard as one line with no state of its own there.
struct YearInMilesHomeTile: View {
    @ObservedObject private var center = YearInMilesCenter.shared

    init() {
        // An empty body gets no lifecycle, so the first read can't wait for
        // `.task`.
        Task { await YearInMilesCenter.shared.refreshIfStale() }
    }

    var body: some View {
        if let year = center.featuredYear {
            Group {
                if center.hasWatched(year) {
                    slimRow(year)
                } else {
                    fullTile(year)
                }
            }
            .padding(.horizontal, MADTheme.Spacing.md)
            .padding(.top, MADTheme.Spacing.sm)
            // Re-read `hasWatched` when the story marks it.
            .id(center.watchedVersion)
        }
    }

    private func fullTile(_ year: Int) -> some View {
        Button {
            MADHaptics.action()
            center.open(year: year)
        } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Your \(String(year))")
                        .madFont(size: 12, weight: .heavy, design: .rounded, maxScale: 1.4)
                        .tracking(1.6)
                        .textCase(.uppercase)
                        .foregroundColor(YearInk.cream.opacity(0.85))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text("Year in Miles is here")
                        .madFont(size: 24, weight: .black, design: .rounded, maxScale: 1.4)
                        .foregroundColor(YearInk.cream)
                        .madBodyLines(2)
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                            .madFont(size: 11, weight: .black, maxScale: 1.3)
                            .accessibilityHidden(true)
                        Text("Watch it")
                            .madFont(size: 14, weight: .heavy, design: .rounded, maxScale: 1.3)
                            .lineLimit(1)
                    }
                    .foregroundColor(YearInk.ground)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 34)
                    .background(Capsule().fill(Color.white))
                    .padding(.top, 4)
                }
                Spacer(minLength: 0)
                Text(verbatim: "\(year)")
                    .font(.system(size: 54, weight: .black, design: .rounded))
                    .foregroundColor(YearInk.cream.opacity(0.22))
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .accessibilityHidden(true)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ZStack {
                    YearColorGround()
                    YearSunburstField(color: .white, opacity: 0.08, center: UnitPoint(x: 0.9, y: 0.5))
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: DashboardCardSurface.radius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text("Plays your year in review"))
    }

    private func slimRow(_ year: Int) -> some View {
        Button {
            MADHaptics.tap()
            center.open(year: year)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .madFont(size: 14, weight: .bold, maxScale: 1.5)
                    .foregroundColor(YearInk.red)
                    .accessibilityHidden(true)
                Text("Your \(String(year)) Year in Miles")
                    .madFont(size: 14, weight: .bold, design: .rounded)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .madFont(size: 12, weight: .bold, maxScale: 1.5)
                    .foregroundColor(.white.opacity(0.5))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, DashboardCardSurface.padding)
            .frame(minHeight: 48)
            .background(DashboardCardSurface(style: .fun))
        }
        .buttonStyle(.plain)
    }
}

/// Profile › Stats: every year that has a review, newest first, for good.
/// Draws nothing until there is one.
struct YearInMilesArchiveCard: View {
    @ObservedObject private var center = YearInMilesCenter.shared

    init() {
        Task { await YearInMilesCenter.shared.refreshIfStale() }
    }

    var body: some View {
        if !center.years.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ProfileCardLabel(text: "Year in Miles")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(center.years) { entry in
                            tile(entry)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Same inset as every other card on the Stats tab (`ProfileStatsCard`).
            .padding(DashboardCardSurface.padding)
            .profileCard()
        }
    }

    private func tile(_ entry: YearInReviewYears.Entry) -> some View {
        Button {
            MADHaptics.tap()
            center.open(year: entry.year)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "\(entry.year)")
                    .madFont(size: 30, weight: .black, design: .rounded, maxScale: 1.3)
                    .foregroundColor(YearInk.cream)
                    .lineLimit(1)
                Text(verbatim: "\(YearFormat.distance(entry.miles)) \(YearFormat.unitWord)")
                    .madFont(size: 13, weight: .heavy, design: .rounded, maxScale: 1.3)
                    .foregroundColor(YearInk.cream.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                HStack(spacing: 5) {
                    Image(systemName: "play.fill")
                        .madFont(size: 9, weight: .black, maxScale: 1.3)
                        .accessibilityHidden(true)
                    // The running year is only ever listed for a preview.
                    Text(entry.isComplete ? "Watch" : "Preview")
                        .madFont(size: 12, weight: .heavy, design: .rounded, maxScale: 1.3)
                        .lineLimit(1)
                }
                .foregroundColor(YearInk.cream)
                .padding(.top, 6)
            }
            .padding(14)
            .frame(minWidth: 124, alignment: .leading)
            .background(
                ZStack {
                    YearColorGround()
                    YearSunburstField(color: .white, opacity: 0.08, center: UnitPoint(x: 1, y: 0))
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}
