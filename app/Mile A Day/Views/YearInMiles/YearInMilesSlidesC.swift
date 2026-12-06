import SwiftUI
import UIKit

// Year in Miles: the slides that compare. This year against the last one, the
// best seven days and best month, the day of the week, competing, and the
// place among friends. Same rules as every other slide: a 360pt poster, fixed
// type, nothing that awaits, and when baked (`!layout.live`) everything
// stands at its end state. Each one only says something kind: a slide whose
// honest line would be a put-down is left out (`YearSlide.slides(for:)`).

extension YearFormat {
    private static let weekdayNames: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        return f
    }()

    /// "Saturday" for 6 (Sunday = 0), in the phone's language.
    static func weekday(_ index: Int) -> String {
        let names = weekdayNames.standaloneWeekdaySymbols ?? []
        return index >= 0 && index < names.count ? names[index] : ""
    }

    /// "S" for 6.
    static func weekdayLetter(_ index: Int) -> String {
        let names = weekdayNames.veryShortStandaloneWeekdaySymbols ?? []
        return index >= 0 && index < names.count ? names[index] : ""
    }
}

/// A row of bars that grow from the floor, one of them picked out in gold.
private struct YearBars: View {
    let values: [Double]
    let labels: [String]
    let top: Int?
    var height: CGFloat = 120
    var tint: Color = YearInk.cream.opacity(0.85)
    var spacing: CGFloat = 6
    let shown: Bool
    var delay: Double = 0.5
    /// The bar being read (story only), and what a touch on a bar reports.
    /// With `onPick` the bars are a scrubber: touch or drag across them.
    var picked: Int? = nil
    var onPick: ((Int) -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func fill(_ i: Int) -> Color {
        if i == top { return YearInk.gold.opacity(picked == nil || picked == i ? 1 : 0.55) }
        if i == picked { return .white }
        return values[i] > 0 ? tint.opacity(picked == nil ? 1 : 0.6) : Color.white.opacity(0.16)
    }

    var body: some View {
        let most = max(values.max() ?? 1, 0.0001)
        HStack(alignment: .bottom, spacing: spacing) {
            ForEach(values.indices, id: \.self) { i in
                VStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(fill(i))
                        .frame(height: shown || reduceMotion ? 6 + CGFloat(values[i] / most) * (height - 6) : 6)
                        .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.72)
                            .delay(delay + Double(i) * 0.05), value: shown)
                    if i < labels.count {
                        Text(labels[i])
                            .yearFont(10.5, .heavy)
                            .foregroundColor(.white.opacity(i == (picked ?? top) ? 1 : 0.55))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        }
        .frame(height: height + 20, alignment: .bottom)
        .overlay {
            if let onPick, !values.isEmpty {
                GeometryReader { geo in
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let i = Int(value.location.x / max(geo.size.width, 1) * CGFloat(values.count))
                                    let index = min(values.count - 1, max(0, i))
                                    if index != picked { onPick(index) }
                                }
                        )
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The line under a chart the story lets you touch.
private struct YearTouchHint: View {
    let text: String

    var body: some View {
        Text(text)
            .yearFont(10.5, .heavy)
            .tracking(1.4)
            .textCase(.uppercase)
            .foregroundColor(.white.opacity(0.6))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.top, 8)
            .accessibilityHidden(true)
    }
}

// MARK: - Year over year

struct YearVersusSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var review: YearInReview { content.review }
    private var now: Double { review.miles?.total ?? 0 }
    /// Last year, to the same day when this year is still running.
    private var then: Double {
        guard let previous = review.previous else { return 0 }
        if review.isComplete || previous.milesToDate < 1 { return previous.miles }
        return previous.milesToDate
    }
    private var lastYear: String { String(review.previous?.year ?? review.year - 1) }

    private var headline: String {
        let gain = YearFormat.displayUnits(now) - YearFormat.displayUnits(then)
        if gain > 0 {
            return String(localized: "\(YearFormat.whole(gain)) more \(YearFormat.unitWord) than \(lastYear).")
        }
        if gain == 0 { return String(localized: "Step for step with \(lastYear).") }
        // A lighter year still stacks on the last one.
        return String(localized: "\(YearFormat.distance(now + then)) \(YearFormat.unitWord) across two years.")
    }

    var body: some View {
        let most = max(now, then, 0.0001)
        let up = now > then
        YearScaffold(layout: layout) {
            ZStack {
                YearDarkGround(glow: YearInk.red, center: UnitPoint(x: 0.8, y: 0.75), strength: 0.5)
                YearSunburstField(color: YearInk.red, opacity: 0.07, center: UnitPoint(x: 0.8, y: 0.75), live: layout.live)
            }
        } content: {
            YearKicker(text: String(localized: "Year over year"))
                .yearRise(shown)
            Text(headline)
                .yearFont(36)
                .foregroundColor(YearInk.cream)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
                .yearRise(shown, delay: 0.15)
            Spacer(minLength: 18)
            HStack(alignment: .bottom, spacing: 18) {
                column(year: lastYear, miles: then, share: then / most, tint: YearInk.cream.opacity(0.5), delay: 0.45)
                column(year: String(review.year), miles: now, share: now / most,
                       tint: up ? YearInk.gold : YearInk.red, delay: 0.75)
            }
            .frame(height: 300, alignment: .bottom)
            Spacer(minLength: 18)
            HStack(alignment: .top, spacing: 12) {
                if up, then >= 1 {
                    YearFact(value: "+" + YearFormat.percent((now - then) / then),
                             label: String(localized: "On last year"), tint: YearInk.gold)
                }
                if let days = review.calendar?.activeDays, days > 0 {
                    YearFact(value: YearFormat.whole(days), label: String(localized: "Days out in \(String(review.year))"))
                }
                if let days = review.previous?.activeDays, days > 0, review.isComplete {
                    YearFact(value: YearFormat.whole(days), label: String(localized: "Days out in \(lastYear)"))
                }
            }
            .yearRise(shown, delay: layout.live ? 1.4 : 0)
        }
        .yearReveal(layout, $on)
    }

    private func column(year: String, miles: Double, share: Double, tint: Color, delay: Double) -> some View {
        VStack(spacing: 8) {
            Text(YearFormat.distance(miles))
                .yearFont(30)
                .foregroundColor(YearInk.cream)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .yearRise(shown, delay: layout.live ? delay + 0.5 : 0)
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(tint)
                .frame(height: shown || reduceMotion ? 14 + CGFloat(share) * 196 : 14)
                .animation(reduceMotion || !layout.live ? nil : .spring(response: 0.8, dampingFraction: 0.74).delay(delay), value: shown)
            Text(verbatim: year)
                .yearFont(17, .heavy)
                .tracking(1.5)
                .foregroundColor(.white.opacity(0.7))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Best seven days, best month

struct YearBestSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var miles: YearInReview.Miles? { content.review.miles }
    /// The month being read off the bars (story only), 0-based.
    @State private var picked: Int?
    @Environment(\.yearInteract) private var interact

    var body: some View {
        let slide = shown || reduceMotion
        let months = miles?.byMonth ?? []
        let bestMonth = miles?.bestMonth
        // The month the lower block names: the one touched, else the best.
        let other = picked.flatMap { $0 < months.count && $0 + 1 != bestMonth?.month ? $0 : nil }
        YearScaffold(layout: layout) {
            YearDarkGround(glow: YearInk.gold, center: UnitPoint(x: 0.15, y: 0.2), strength: 0.34)
        } content: {
            YearKicker(text: String(localized: "When you were on fire"), color: YearInk.gold)
                .yearRise(shown)
            Spacer(minLength: 0)
            if let week = miles?.bestWeek {
                VStack(alignment: .leading, spacing: 0) {
                    YearKicker(text: String(localized: "Best seven days"), color: .white.opacity(0.65))
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(YearFormat.distance1(week.miles))
                            .yearFont(92)
                            .foregroundColor(YearInk.cream)
                        Text(verbatim: YearFormat.unitWord.uppercased())
                            .yearFont(18)
                            .tracking(2)
                            .foregroundColor(.white.opacity(0.6))
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    Text(verbatim: "\(YearFormat.day(week.startDate)) – \(YearFormat.day(week.endDate))")
                        .yearFont(16, .heavy)
                        .foregroundColor(.white.opacity(0.7))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .offset(x: slide ? 0 : -360)
                .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.82).delay(0.15), value: shown)
            }
            Spacer(minLength: 20)
            if let bestMonth {
                VStack(alignment: .leading, spacing: 2) {
                    YearKicker(text: other == nil ? String(localized: "Best month") : String(content.review.year),
                               color: .white.opacity(0.65))
                    Text(YearFormat.monthName(other.map { $0 + 1 } ?? bestMonth.month))
                        .yearFont(46)
                        .foregroundColor(other == nil ? YearInk.gold : YearInk.cream)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    Text(verbatim: "\(YearFormat.distance(other.map { months[$0] } ?? bestMonth.miles)) \(YearFormat.unitWord)")
                        .yearFont(16, .heavy)
                        .foregroundColor(.white.opacity(0.7))
                }
                .accessibilityElement(children: .combine)
                .yearRise(shown, delay: 0.45)
            }
            if months.count == 12 {
                YearBars(values: months,
                         labels: (1...12).map { String(YearFormat.monthName($0).prefix(1)) },
                         top: bestMonth.map { $0.month - 1 },
                         height: 104, tint: YearInk.red.opacity(0.9), spacing: 5,
                         shown: shown, delay: 0.7,
                         picked: picked,
                         onPick: layout.live && bestMonth != nil ? { month in
                             interact()
                             MADHaptics.tap()
                             picked = month
                         } : nil)
                    .padding(.top, 14)
                if layout.live, bestMonth != nil {
                    YearTouchHint(text: String(localized: "Touch a month to read it"))
                        .yearRise(shown, delay: 1.6)
                }
            }
        }
        .yearReveal(layout, $on)
    }
}

// MARK: - The day of the week

struct YearWeekdaySlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var week: YearInReview.Weekdays? { content.review.weekdays }
    /// The day being read off the bars (story only).
    @State private var picked: Int?
    @Environment(\.yearInteract) private var interact

    var body: some View {
        let miles = week?.miles ?? []
        let days = week?.days ?? []
        let best = week?.top ?? 0
        // The day the slide is naming: the one touched, else the favourite.
        let top = picked.flatMap { $0 < miles.count ? $0 : nil } ?? best
        let total = max(miles.reduce(0, +), 0.0001)
        YearScaffold(layout: layout) {
            ZStack(alignment: .bottomTrailing) {
                YearColorGround(top: Color(red: 0.13, green: 0.42, blue: 0.86), bottom: Color(red: 0.2, green: 0.13, blue: 0.5))
                Image(systemName: "calendar")
                    .font(.system(size: 250, weight: .black))
                    .foregroundColor(.white.opacity(0.08))
                    .rotationEffect(.degrees(shown || reduceMotion ? 10 : 50))
                    .offset(x: 70, y: -150)
                    .animation(reduceMotion ? nil : .spring(response: 0.9, dampingFraction: 0.7).delay(0.1), value: shown)
                    .accessibilityHidden(true)
            }
        } content: {
            YearKicker(text: String(localized: "Your day of the week"), color: YearInk.cream.opacity(0.85))
                .yearRise(shown)
            Spacer(minLength: 0)
            Text(YearFormat.weekday(top))
                .yearFont(64)
                .foregroundColor(YearInk.cream)
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .yearRise(shown, delay: 0.25, from: 40)
            Text("More of your year happened on this day than any other.")
                .yearFont(19, .heavy)
                .foregroundColor(YearInk.cream.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
                // True of the favourite only; it keeps its room for the rest.
                .opacity(top == best ? 1 : 0)
                .yearRise(shown, delay: 0.45)
            Spacer(minLength: 0)
            YearBars(values: miles, labels: (0..<7).map(YearFormat.weekdayLetter), top: best,
                     height: 130, spacing: 9, shown: shown, delay: 0.6,
                     picked: picked,
                     onPick: layout.live ? { day in
                         interact()
                         MADHaptics.tap()
                         picked = day
                     } : nil)
            if layout.live {
                YearTouchHint(text: String(localized: "Touch a day to read it"))
                    .yearRise(shown, delay: 1.5)
            }
            HStack(alignment: .top, spacing: 12) {
                if top < miles.count {
                    YearFact(value: YearFormat.distance(miles[top]), label: YearFormat.unitWord,
                             tint: top == best ? YearInk.gold : YearInk.cream)
                    YearFact(value: YearFormat.percent(miles[top] / total), label: String(localized: "Of your year"))
                }
                if top < days.count, days[top] > 0 {
                    YearFact(value: YearFormat.whole(days[top]), label: String(localized: "Times out"))
                }
            }
            .padding(.top, 18)
            .yearRise(shown, delay: layout.live ? 1.3 : 0)
        }
        .yearReveal(layout, $on)
    }
}

// MARK: - Competing

struct YearCompeteSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var compete: YearInReview.Compete? { content.review.compete }

    var body: some View {
        let won = compete?.duelsWon ?? 0
        let lost = compete?.duelsLost ?? 0
        let tied = compete?.duelsTied ?? 0
        let entered = compete?.competitions ?? 0
        let duelsLead = won >= 1
        // A rival is someone met more than once.
        let rival = compete?.rival.flatMap { $0.won + $0.lost + $0.tied >= 2 ? $0 : nil }
        YearScaffold(layout: layout) {
            ZStack {
                YearDarkGround(glow: YearInk.gold, center: UnitPoint(x: 0.9, y: 0.1), strength: 0.4)
                YearSunburstField(color: YearInk.gold, opacity: 0.06, center: UnitPoint(x: 0.9, y: 0.1), live: layout.live)
            }
        } content: {
            YearKicker(text: String(localized: "Game on"), color: YearInk.gold)
                .yearRise(shown)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                YearCount(value: shown ? Double(duelsLead ? won : entered) : 0)
                    .yearFont(104)
                    .foregroundColor(YearInk.cream)
                    .animation(reduceMotion || !layout.live ? nil : .easeOut(duration: 1.3), value: shown)
                Image(systemName: duelsLead ? "bolt.fill" : "trophy.fill")
                    .font(.system(size: 40, weight: .black))
                    .foregroundColor(YearInk.gold)
                    .scaleEffect(shown || reduceMotion ? 1 : 0.2)
                    .animation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.5).delay(1.1), value: shown)
                    .accessibilityHidden(true)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            Text(duelsLead
                 ? (won == 1 ? "Head-to-Head duel won" : "Head-to-Head duels won")
                 : (entered == 1 ? "Competition finished" : "Competitions finished"))
                .yearFont(20, .heavy)
                .foregroundColor(.white.opacity(0.75))
                .yearRise(shown, delay: 0.3)
            // The bar is drawn only for a record worth drawing.
            if duelsLead, lost > 0, won >= lost {
                record(won: won, lost: lost, tied: tied)
                    .padding(.top, 12)
                    .yearRise(shown, delay: layout.live ? 0.9 : 0)
            }
            Spacer(minLength: 14)
            if let rival {
                rivalTile(rival)
            }
            Spacer(minLength: 14)
            HStack(alignment: .top, spacing: 12) {
                if duelsLead, entered > 0 {
                    YearFact(value: YearFormat.whole(entered), label: String(localized: "Competitions"))
                }
                if let wins = compete?.competitionWins, wins > 0 {
                    YearFact(value: YearFormat.whole(wins), label: String(localized: "Competitions won"), tint: YearInk.gold)
                }
                if let podiums = compete?.podiums, podiums > 0 {
                    YearFact(value: YearFormat.whole(podiums), label: String(localized: "Podium finishes"))
                }
            }
            .yearRise(shown, delay: layout.live ? 1.7 : 0)
        }
        .yearReveal(layout, $on)
    }

    /// Won against lost, as one bar.
    private func record(won: Int, lost: Int, tied: Int) -> some View {
        let share = CGFloat(won) / CGFloat(max(won + lost, 1))
        return VStack(spacing: 7) {
            GeometryReader { geo in
                HStack(spacing: 3) {
                    Capsule().fill(YearInk.gold)
                        .frame(width: max(10, (geo.size.width - 3) * (shown || reduceMotion ? share : 0.5)))
                    Capsule().fill(Color.white.opacity(0.3))
                }
                .animation(reduceMotion || !layout.live ? nil : .spring(response: 0.8, dampingFraction: 0.8).delay(1.0), value: shown)
            }
            .frame(height: 12)
            HStack {
                Text("\(YearFormat.whole(won)) won")
                    .foregroundColor(YearInk.gold)
                Spacer(minLength: 8)
                if tied > 0 {
                    Text("\(YearFormat.whole(tied)) tied")
                        .foregroundColor(.white.opacity(0.6))
                    Spacer(minLength: 8)
                }
                Text("\(YearFormat.whole(lost)) lost")
                    .foregroundColor(.white.opacity(0.75))
            }
            .yearFont(13, .heavy)
            .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private func rivalTile(_ rival: YearInReview.Rival) -> some View {
        HStack(spacing: 16) {
            YearAvatar(image: content.avatars[rival.person.userId], name: rival.person.displayName, size: 84, ring: YearInk.gold)
                .scaleEffect(shown || reduceMotion ? 1 : 0.4)
                .animation(reduceMotion ? nil : .spring(response: 0.55, dampingFraction: 0.6).delay(1.25), value: shown)
            VStack(alignment: .leading, spacing: 3) {
                YearKicker(text: String(localized: "Biggest rival"), color: YearInk.gold)
                Text(rival.person.displayName)
                    .yearFont(26)
                    .foregroundColor(YearInk.cream)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text("You \(rival.won) · Them \(rival.lost)")
                    .yearFont(14, .heavy)
                    .foregroundColor(.white.opacity(0.7))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.white.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1.5))
        .yearRise(shown, delay: layout.live ? 1.15 : 0, from: 30)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Among friends

struct YearRankSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    /// The friend last tapped (story only): their face hops.
    @State private var hopped: String?
    @Environment(\.yearInteract) private var interact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private typealias Friend = YearInReview.FriendsRank.Friend
    /// Rows on screen at once (the story scrolls the rest).
    private static let rowsShown = 5
    private static let rowHeight: CGFloat = 38
    private static let rowGap: CGFloat = 6

    private var friends: [Friend] { content.review.friendsRank?.friends ?? [] }
    /// The list replaces the staircase once the server names the friends.
    private var hasList: Bool { friends.count >= 2 && friends.contains(where: \.isMe) }
    /// What a baked card shows: the rows around the user's own.
    private var window: [Friend] {
        let all = friends
        guard all.count > Self.rowsShown, let me = all.firstIndex(where: \.isMe) else { return all }
        let start = min(max(0, me - Self.rowsShown / 2), all.count - Self.rowsShown)
        return Array(all[start..<start + Self.rowsShown])
    }

    private var rank: Int { max(1, content.review.friendsRank?.rank ?? 1) }
    private var of: Int { max(rank, content.review.friendsRank?.of ?? 1) }

    /// Up to twelve steps of a staircase stand for everyone; this is yours.
    private var steps: Int { min(of, 12) }
    private var mine: Int {
        guard of > 1 else { return 0 }
        return of <= 12 ? rank - 1 : Int((Double(rank - 1) / Double(of - 1) * 11).rounded())
    }

    var body: some View {
        let risen = shown || reduceMotion
        YearScaffold(layout: layout) {
            ZStack {
                YearDarkGround(glow: YearInk.orange, center: UnitPoint(x: 0.5, y: 0.32), strength: 0.5)
                YearSunburstField(color: YearInk.gold, opacity: 0.09, center: UnitPoint(x: 0.5, y: 0.32), live: layout.live)
            }
        } content: {
            YearKicker(text: String(localized: "Among your friends"), color: YearInk.gold)
                .yearRise(shown)
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(verbatim: "#")
                    .yearFont(hasList ? 44 : 70)
                    .foregroundColor(YearInk.gold.opacity(0.8))
                Text(YearFormat.whole(rank))
                    .yearFont(hasList ? 100 : 168)
                    .foregroundColor(YearInk.gold)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.4)
            .scaleEffect(risen ? 1 : 0.3, anchor: .bottomLeading)
            .opacity(shown ? 1 : 0)
            .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.58).delay(0.25), value: shown)
            Text("in \(YearFormat.unitWord), out of \(YearFormat.whole(of)) of you.")
                .yearFont(22)
                .foregroundColor(YearInk.cream)
                .fixedSize(horizontal: false, vertical: true)
                .yearRise(shown, delay: 0.6)
            Spacer(minLength: 0)
            if hasList {
                friendList
            } else {
                staircase(risen: risen)
            }
            Text(rank == 1
                 ? String(localized: "Nobody in your crew went further.")
                 : String(localized: "Further than \(YearFormat.whole(of - rank)) of your friends."))
                .yearFont(17, .heavy)
                .foregroundColor(.white.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)
                .yearRise(shown, delay: layout.live ? 1.6 : 0)
        }
        .yearReveal(layout, $on)
    }

    /// Friends in order, the user's own row in gold: a place, a face and the
    /// year's distance. The story scrolls it; a baked card shows
    /// the rows around the user's own.
    @ViewBuilder
    private var friendList: some View {
        let height = CGFloat(Self.rowsShown) * (Self.rowHeight + Self.rowGap) - Self.rowGap
        if layout.live {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: Self.rowGap) {
                        ForEach(Array(friends.enumerated()), id: \.element.id) { i, friend in
                            row(friend, index: i).id(friend.id)
                        }
                    }
                }
                .frame(height: min(height, CGFloat(friends.count) * (Self.rowHeight + Self.rowGap) - Self.rowGap))
                .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in interact() })
                .onAppear {
                    if let me = friends.first(where: \.isMe) { proxy.scrollTo(me.id, anchor: .center) }
                }
            }
            if friends.count > Self.rowsShown {
                YearTouchHint(text: String(localized: "Scroll to see everyone"))
                    .yearRise(shown, delay: 1.8)
            }
        } else {
            VStack(spacing: Self.rowGap) {
                ForEach(Array(window.enumerated()), id: \.element.id) { i, friend in
                    row(friend, index: i)
                }
            }
        }
    }

    private func row(_ friend: Friend, index: Int) -> some View {
        let name = friend.isMe ? String(localized: "You") : friend.person.displayName
        return HStack(spacing: 10) {
            Text(verbatim: "\(friend.rank)")
                .yearFont(15)
                .foregroundColor(friend.isMe ? YearInk.gold : .white.opacity(0.6))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: 24)
            YearAvatar(image: friend.isMe ? content.me : content.avatars[friend.person.userId],
                       name: friend.isMe ? (content.review.firstName ?? name) : name,
                       size: 28, ring: friend.isMe ? YearInk.gold : YearInk.cream.opacity(0.8))
                .offset(y: hopped == friend.id ? -6 : 0)
                .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.35), value: hopped)
            Text(name)
                .yearFont(16, friend.isMe ? .black : .heavy)
                .foregroundColor(friend.isMe ? YearInk.gold : YearInk.cream)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Spacer(minLength: 6)
            if let miles = friend.isMe ? (friend.miles ?? content.review.miles?.total) : friend.miles, miles > 0 {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(verbatim: YearFormat.distance(miles))
                        .yearFont(16)
                        .monospacedDigit()
                    Text(verbatim: DistanceUnits.current.abbreviation)
                        .yearFont(11, .heavy)
                        .opacity(0.7)
                }
                .foregroundColor(friend.isMe ? YearInk.gold : YearInk.cream)
                .lineLimit(1)
                .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Self.rowHeight)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(friend.isMe ? YearInk.gold.opacity(0.2) : Color.white.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(friend.isMe ? YearInk.gold.opacity(0.8) : Color.clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture {
            guard layout.live else { return }
            interact()
            MADHaptics.tap()
            let key = friend.id
            hopped = key
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { if hopped == key { hopped = nil } }
        }
        .yearRise(shown, delay: layout.live ? 0.8 + Double(min(index, 8)) * 0.06 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [
            "\(friend.rank). \(name)",
            friend.miles.map { "\(YearFormat.distance($0)) \(DistanceUnits.current.abbreviation)" },
        ].compactMap { $0 }.joined(separator: ", ")))
    }

    private func staircase(risen: Bool) -> some View {
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(0..<steps, id: \.self) { i in
                    let tall = 26 + CGFloat(steps - 1 - i) / CGFloat(max(steps - 1, 1)) * 104
                    VStack(spacing: 6) {
                        if i == mine {
                            Text("You")
                                .yearFont(11, .heavy)
                                .foregroundColor(YearInk.gold)
                                .fixedSize()
                                .opacity(shown ? 1 : 0)
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.3).delay(1.5), value: shown)
                        }
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(i == mine ? YearInk.gold : Color.white.opacity(0.2))
                            .frame(height: risen ? tall : 6)
                            .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.72)
                                .delay(0.8 + Double(i) * 0.05), value: shown)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
            }
            .frame(height: 156, alignment: .bottom)
            .accessibilityHidden(true)
    }
}

// MARK: - Injury mode: the comeback

/// Only for someone who used injury mode this year (`review.comeback`); for
/// everyone else the story never mentions it. Told as what it was: a pause
/// to heal, and a streak that waited.
struct YearComebackSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    /// The pause has turned back into play (story only; baked = already has).
    @State private var resumed = false
    /// Flamey rocks and the crosses drift (story only).
    @State private var drifting = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }
    private var moves: Bool { layout.live && !reduceMotion }

    private static let crosses: [(x: CGFloat, y: CGFloat, size: CGFloat, opacity: Double)] = [
        (-112, -58, 16, 0.5), (-86, 18, 10, 0.32), (104, -70, 12, 0.4), (122, -18, 8, 0.28),
    ]

    private var comeback: YearInReview.Comeback? { content.review.comeback }
    private var healing: Bool { comeback?.stillPaused ?? false }
    private var playing: Bool { !healing && (!layout.live || resumed || reduceMotion) }

    private var headline: String {
        healing ? String(localized: "You hit pause to heal.") : String(localized: "You hit pause to heal. Then you came back.")
    }

    var body: some View {
        let days = comeback?.days ?? 0
        let streak = comeback?.frozenStreak ?? 0
        YearScaffold(layout: layout) {
            ZStack {
                YearColorGround(top: Color(red: 0.06, green: 0.5, blue: 0.47), bottom: Color(red: 0.04, green: 0.2, blue: 0.3))
                YearSunburstField(color: .white, opacity: 0.05, center: UnitPoint(x: 0.5, y: 0.36), live: layout.live)
            }
        } content: {
            YearKicker(text: String(localized: "The comeback"), color: YearInk.cream.opacity(0.85))
                .yearRise(shown)
            Text(headline)
                .yearFont(30)
                .foregroundColor(YearInk.cream)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
                .yearRise(shown, delay: 0.15)
            Spacer(minLength: 0)
            // Flamey as he was all that time: head wrapped, on his crutches.
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [YearInk.cream.opacity(0.22), YearInk.cream.opacity(0)],
                                         center: .center, startRadius: 0, endRadius: 124))
                    .frame(width: 248, height: 248)
                Ellipse()
                    .fill(Color.black.opacity(0.22))
                    .frame(width: 136, height: 14)
                    .offset(y: 72)
                // Getting better: little crosses drifting up around him.
                ForEach(Array(Self.crosses.enumerated()), id: \.offset) { i, cross in
                    Image(systemName: "cross.fill")
                        .font(.system(size: cross.size, weight: .black))
                        .foregroundColor(YearInk.cream.opacity(cross.opacity))
                        .offset(x: cross.x, y: cross.y + (moves ? (drifting ? -7 : 7) : 0))
                        .animation(moves ? .easeInOut(duration: 1.7 + Double(i) * 0.35).repeatForever(autoreverses: true) : nil,
                                   value: drifting)
                        .yearRise(shown, delay: layout.live ? 0.7 + Double(i) * 0.12 : 0)
                }
                InjuredFlameBuddyView(size: 150, look: FlameyFacts.look())
                    // Rocking on his crutches, a little impatient.
                    .rotationEffect(.degrees(moves ? (drifting ? 2.5 : -2.5) : 0), anchor: .bottom)
                    .animation(moves ? .easeInOut(duration: 1.4).repeatForever(autoreverses: true) : nil, value: drifting)
                // Paused, and (for someone who came back) pressed play again.
                ZStack {
                    Circle().fill(Color(red: 0.04, green: 0.22, blue: 0.3))
                    Circle().strokeBorder(playing ? YearInk.gold : YearInk.cream.opacity(0.9), lineWidth: 3)
                    Image(systemName: "pause.fill")
                        .font(.system(size: 24, weight: .black))
                        .foregroundColor(YearInk.cream)
                        .scaleEffect(playing ? 0.2 : 1)
                        .opacity(playing ? 0 : 1)
                    Image(systemName: "play.fill")
                        .font(.system(size: 24, weight: .black))
                        .foregroundColor(YearInk.gold)
                        .offset(x: 2)
                        .scaleEffect(playing ? 1 : 0.2)
                        .opacity(playing ? 1 : 0)
                }
                .frame(width: 58, height: 58)
                .scaleEffect(playing && layout.live ? 1.12 : 1)
                .rotationEffect(.degrees(8))
                .shadow(color: .black.opacity(0.3), radius: 8, x: 0, y: 5)
                .offset(x: 84, y: 44)
                .animation(reduceMotion || !layout.live ? nil : .spring(response: 0.5, dampingFraction: 0.5), value: resumed)
            }
            .frame(height: 210)
            .scaleEffect(shown || reduceMotion ? 1 : 0.5)
            .opacity(shown ? 1 : 0)
            .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.65).delay(0.3), value: shown)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                YearCount(value: shown ? Double(days) : 0)
                    .yearFont(84)
                    .foregroundColor(YearInk.cream)
                    .animation(reduceMotion || !layout.live ? nil : .easeOut(duration: 1.2).delay(0.5), value: shown)
                Text(days == 1 ? "day on the mend" : "days on the mend")
                    .yearFont(20)
                    .foregroundColor(YearInk.cream.opacity(0.75))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            if streak > 0 {
                Text(healing
                     ? "Your \(YearFormat.whole(streak))-day streak is waiting for you."
                     : "Your \(YearFormat.whole(streak))-day streak waited for you.")
                    .yearFont(19, .heavy)
                    .foregroundColor(YearInk.gold)
                    .fixedSize(horizontal: false, vertical: true)
                    .yearRise(shown, delay: layout.live ? 1.5 : 0)
            }
            HStack(alignment: .top, spacing: 12) {
                if let back = comeback?.backOn, !back.isEmpty, !healing {
                    YearFact(value: YearFormat.day(back), label: String(localized: "Back on"), tint: YearInk.gold)
                }
                if let moved = comeback?.daysMoved, moved > 0 {
                    YearFact(value: YearFormat.whole(moved), label: String(localized: "Days you still moved"))
                }
                if let miles = comeback?.miles, miles >= 1 {
                    YearFact(value: YearFormat.distance(miles), label: String(localized: "\(YearFormat.unitWord) while healing"))
                }
            }
            .padding(.top, 16)
            .yearRise(shown, delay: layout.live ? 1.9 : 0)
        }
        .yearReveal(layout, $on)
        .onChange(of: on) { _, isOn in
            if isOn, moves { drifting = true }
            guard isOn, !healing else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                if !reduceMotion { MADHaptics.success() }
                resumed = true
            }
        }
    }
}
