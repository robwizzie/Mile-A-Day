import SwiftUI
import UIKit

/// One idea of the year. The story plays them in this order; each is omitted
/// SILENTLY when the year has nothing true to say about it (`slides(for:)`),
/// so nobody is ever shown a zero.
enum YearSlide: String, CaseIterable, Identifiable {
    case intro, guess, miles, versus, split, longest, best, weekday, streak, comeback, calendar, fastest
    case persona, medals, crew, nudges, buddy, compete, rank, ghost, map, flamey, photos, summary
    /// The collectible card: the last thing the story hands over, made to be posted.
    case card
    /// The back of that card: only ever a share card.
    case cardBack
    /// The card's other two looks (`YearCardStyle`): share cards; in the story
    /// they are drawn on `.card`, by the look the user picked.
    case cardMedal, cardTrading

    var id: String { rawValue }

    /// The Share Studio card for this slide; nil for the two that are only a
    /// moment in the story (the opener and the guess).
    var shareTemplate: ShareTemplate? {
        switch self {
        case .intro, .guess: return nil
        case .miles: return .yearMiles
        case .split: return .yearSplit
        case .longest: return .yearLongest
        case .streak: return .yearStreak
        case .calendar: return .yearCalendar
        case .fastest: return .yearFastest
        case .persona: return .yearPersona
        case .medals: return .yearMedals
        case .crew: return .yearCrew
        case .nudges: return .yearNudges
        case .buddy: return .yearBuddy
        case .ghost: return .yearGhost
        case .versus: return .yearVersus
        case .best: return .yearBest
        case .weekday: return .yearWeekday
        case .compete: return .yearCompete
        case .rank: return .yearRank
        case .map: return .yearMap
        case .flamey: return .yearFlamey
        case .photos: return .yearPhotos
        case .summary: return .yearSummary
        case .card: return .yearCard
        case .cardBack: return .yearCardBack
        case .cardMedal: return .yearCardMedal
        case .cardTrading: return .yearCardTrading
        case .comeback: return .yearComeback
        }
    }

    /// The story waits on this slide for the user (no auto-advance).
    var waitsForUser: Bool { self == .guess }

    static func slides(for content: YearShareContent) -> [YearSlide] {
        let r = content.review
        return allCases.filter { slide in
            switch slide {
            case .intro, .summary, .card: return true
            case .cardBack, .cardMedal, .cardTrading: return false
            case .comeback: return (r.comeback?.days ?? 0) >= 1
            case .longest:
                return (r.miles?.longestWorkout?.miles ?? 0) >= 1 || (r.miles?.biggestDay?.miles ?? 0) >= 1
            case .guess: return (r.miles?.total ?? 0) >= 10
            case .miles: return r.miles != nil
            case .split: return (r.miles?.ran ?? 0) >= 1 && (r.miles?.walked ?? 0) >= 1
            case .streak: return (r.streak?.days ?? 0) >= 3
            case .calendar: return !(r.calendar?.days.isEmpty ?? true)
            case .fastest: return (r.fastestMile?.paceSeconds ?? 0) > 0
            case .persona: return r.clock != nil
            case .medals: return !(r.medals?.rarest.isEmpty ?? true)
            case .crew: return (r.crew?.hypesSent ?? 0) + (r.crew?.broughtInAllTime ?? 0) > 0
            case .nudges: return (r.nudges?.sent ?? 0) >= 3
            case .buddy: return (r.buddy?.total ?? 0) >= 1
            case .ghost: return (r.ghost?.wins ?? 0) >= 1
            case .versus: return (r.previous?.miles ?? 0) >= 1 && (r.miles?.total ?? 0) >= 1
            case .best: return (r.miles?.bestWeek?.miles ?? 0) >= 3 && r.miles?.bestMonth != nil
            // Two weeks of days out before a favourite day means anything.
            case .weekday: return (r.weekdays?.days.reduce(0, +) ?? 0) >= 14 && (r.weekdays?.miles.count ?? 0) == 7
            case .compete: return (r.compete?.duelsWon ?? 0) >= 1 || (r.compete?.competitions ?? 0) >= 1
            // Only a place worth saying out loud: the top half, of at least three.
            case .rank:
                guard let rank = r.friendsRank, rank.of >= 3, rank.rank >= 1 else { return false }
                return rank.rank <= max(3, (rank.of + 1) / 2)
            case .map: return (content.map?.dots.count ?? 0) >= 12
            case .flamey: return r.flamey != nil
            case .photos: return !content.photos.isEmpty
            }
        }
    }

    /// The four answers the guess offers: the REAL total and three decoys
    /// that look just as exact (never a round number next to a real one),
    /// lowest first. Where the truth sits in that order changes by year and
    /// total, so it can't be learned.
    static func guessOptions(total miles: Double, year: Int) -> [Int] {
        let real = max(1, YearFormat.displayUnits(miles))
        let sets: [[Double]] = [
            [1, 1.19, 1.43, 1.72],
            [0.77, 1, 1.23, 1.52],
            [0.58, 0.81, 1, 1.29],
            [0.53, 0.69, 0.86, 1],
        ]
        let set = sets[abs(year &+ real) % sets.count]
        var out: [Int] = []
        for factor in set {
            if factor == 1 {
                out.append(real)
                continue
            }
            var value = max(1, Int((Double(real) * factor).rounded()))
            if value % 10 == 0 { value += 3 }
            while value == real || out.contains(value) { value += 1 }
            out.append(value)
        }
        return out.sorted()
    }

    /// The right answer among the options.
    static func closestGuess(total miles: Double, year: Int) -> Int {
        max(1, YearFormat.displayUnits(miles))
    }
}

/// A slide at the poster's size. The SAME view the story plays (`layout.live`)
/// and `ImageRenderer` bakes (`.share`): when baked nothing animates and every
/// figure stands at its final value.
struct YearCard: View {
    let slide: YearSlide
    let content: YearShareContent
    var layout: YearCardLayout = .share
    /// What the user answered on the guess slide, if they did.
    var guess: Int? = nil
    var onGuess: ((Int) -> Void)? = nil

    var body: some View {
        Group {
            switch slide {
            case .intro: YearIntroSlide(content: content, layout: layout)
            case .guess: YearGuessSlide(content: content, layout: layout, guess: guess, onGuess: onGuess)
            case .miles: YearMilesSlide(content: content, layout: layout, guess: guess)
            case .split: YearSplitSlide(content: content, layout: layout)
            case .longest: YearLongestSlide(content: content, layout: layout)
            case .streak: YearStreakSlide(content: content, layout: layout)
            case .calendar: YearCalendarSlide(content: content, layout: layout)
            case .fastest: YearFastestSlide(content: content, layout: layout)
            case .persona: YearPersonaSlide(content: content, layout: layout)
            case .medals: YearMedalsSlide(content: content, layout: layout)
            case .crew: YearCrewSlide(content: content, layout: layout)
            case .nudges: YearNudgesSlide(content: content, layout: layout)
            case .buddy: YearBuddySlide(content: content, layout: layout)
            case .ghost: YearGhostSlide(content: content, layout: layout)
            case .versus: YearVersusSlide(content: content, layout: layout)
            case .best: YearBestSlide(content: content, layout: layout)
            case .weekday: YearWeekdaySlide(content: content, layout: layout)
            case .compete: YearCompeteSlide(content: content, layout: layout)
            case .rank: YearRankSlide(content: content, layout: layout)
            case .map: YearMapSlide(content: content, layout: layout)
            case .flamey: YearFlameySlide(content: content, layout: layout)
            case .photos: YearPhotosSlide(content: content, layout: layout)
            case .summary: YearSummarySlide(content: content, layout: layout)
            case .card:
                // The story offers all three looks; baked, `.card` is the bib.
                if layout.live {
                    YearCardShowcase(content: content, layout: layout)
                } else {
                    YearCollectibleSlide(content: content, layout: layout)
                }
            case .cardMedal: YearMedalCardSlide(content: content, layout: layout)
            case .cardTrading: YearTradingCardSlide(content: content, layout: layout)
            case .cardBack: YearCollectibleSlide(content: content, layout: layout, startsOnBack: true)
            case .comeback: YearComebackSlide(content: content, layout: layout)
            }
        }
        .frame(width: 360, height: layout.height)
        .clipped()
        // A poster: its type is part of the drawing and scales with it.
        .dynamicTypeSize(.large)
        .environment(\.colorScheme, .dark)
    }
}

/// Called by a slide the moment the user starts playing with it (tilting a
/// medal, flipping photos, scrubbing months): the story then stops
/// auto-advancing until they move on themselves.
private struct YearInteractKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    var yearInteract: () -> Void {
        get { self[YearInteractKey.self] }
        set { self[YearInteractKey.self] = newValue }
    }
}

/// "Has this slide come on yet?" Baked cards are always on.
struct YearReveal: ViewModifier {
    let live: Bool
    @Binding var on: Bool

    func body(content: Content) -> some View {
        content.onAppear {
            guard live, !on else { return }
            DispatchQueue.main.async { on = true }
        }
    }
}

extension View {
    func yearReveal(_ layout: YearCardLayout, _ on: Binding<Bool>) -> some View {
        modifier(YearReveal(live: layout.live, on: on))
    }
}

// MARK: - 3 · Miles

private struct YearMilesSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    let guess: Int?
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var miles: YearInReview.Miles? { content.review.miles }
    private var total: Double { miles?.total ?? 0 }

    /// What the guess earns. Never a miss: an over-guess is ambition.
    private var verdict: String? {
        guard layout.live, let guess else { return nil }
        let real = YearFormat.displayUnits(total)
        if guess == real {
            return String(localized: "You called it.")
        }
        return guess < real
            ? String(localized: "Further than you thought.")
            : String(localized: "You aimed high. Here's the real number.")
    }

    private var hours: Int { Int(((miles?.totalDurationSeconds ?? 0) / 3600).rounded()) }

    var body: some View {
        YearScaffold(layout: layout) {
            ZStack {
                YearColorGround()
                YearSunburstField(color: .white, opacity: 0.07, center: UnitPoint(x: 0.85, y: 0.12), live: layout.live)
            }
        } content: {
            YearKicker(text: verdict ?? String(localized: "In \(String(content.review.year)) you went"),
                       color: YearInk.cream.opacity(0.85))
                .yearRise(shown)
            Spacer(minLength: 0)
            YearCount(value: shown ? Double(YearFormat.displayUnits(total)) : 0)
                .yearFont(124)
                .foregroundColor(YearInk.cream)
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .animation(reduceMotion || !layout.live ? nil : .easeOut(duration: 1.8), value: shown)
                .accessibilityLabel(Text(verbatim: "\(YearFormat.distance(total)) \(YearFormat.unitWord)"))
            Text(verbatim: YearFormat.unitWord.uppercased())
                .yearFont(30)
                .tracking(3)
                .foregroundColor(YearInk.ground.opacity(0.85))
                .padding(.top, -10)
            if let line = YearFormat.comparison(miles: total) {
                Text(line)
                    .yearFont(24)
                    .foregroundColor(YearInk.cream)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 22)
                    .yearRise(shown, delay: layout.live ? 1.7 : 0)
            }
            Spacer(minLength: 0)
            HStack(alignment: .top, spacing: 12) {
                YearFact(value: YearFormat.whole(miles?.workouts ?? 0), label: String(localized: "Workouts"))
                if hours > 0 {
                    YearFact(value: YearFormat.whole(hours), label: String(localized: "Hours moving"))
                }
                if let best = miles?.bestMonth {
                    YearFact(value: YearFormat.monthName(best.month), label: String(localized: "Biggest month"))
                }
            }
            .yearRise(shown, delay: layout.live ? 2.1 : 0)
        }
        .yearReveal(layout, $on)
    }
}

// MARK: - 5 · Longest streak

private struct YearStreakSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var streak: YearInReview.Streak? { content.review.streak }

    private var footnote: String? {
        guard let streak else { return nil }
        if streak.isCurrent { return String(localized: "And it's still going.") }
        if streak.beganBeforeYear && streak.fullLength > streak.days {
            return String(localized: "Part of a \(streak.fullLength)-day run that started the year before.")
        }
        return nil
    }

    var body: some View {
        YearScaffold(layout: layout, alignment: .center) {
            ZStack {
                YearDarkGround(glow: YearInk.gold, center: UnitPoint(x: 0.5, y: 0.4), strength: 0.5)
                YearSunburstField(color: YearInk.gold, opacity: 0.2, center: UnitPoint(x: 0.5, y: 0.4), live: layout.live)
            }
        } content: {
            YearKicker(text: String(localized: "Longest streak of \(String(content.review.year))"), color: YearInk.gold)
                .yearRise(shown)
            Spacer(minLength: 0)
            Image(systemName: "flame.fill")
                .font(.system(size: 54, weight: .black))
                .foregroundStyle(LinearGradient(colors: [YearInk.gold, YearInk.orange, YearInk.red],
                                                startPoint: .top, endPoint: .bottom))
                .scaleEffect(shown || reduceMotion ? 1 : 0.3)
                .opacity(shown ? 1 : 0)
                .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.5), value: shown)
                .accessibilityHidden(true)
            YearCount(value: shown ? Double(streak?.days ?? 0) : 0)
                .yearFont(150)
                .foregroundColor(YearInk.cream)
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .animation(reduceMotion || !layout.live ? nil : .easeOut(duration: 1.5).delay(0.2), value: shown)
            Text("days in a row")
                .yearFont(26)
                .foregroundColor(YearInk.gold)
                .padding(.top, -14)
            if let streak {
                Text(verbatim: "\(YearFormat.day(streak.startDate)) – \(YearFormat.day(streak.endDate))")
                    .yearFont(15, .heavy)
                    .foregroundColor(.white.opacity(0.6))
                    .padding(.top, 10)
                    .yearRise(shown, delay: 1.3)
            }
            Spacer(minLength: 0)
            if let footnote {
                Text(footnote)
                    .yearFont(17, .heavy)
                    .foregroundColor(YearInk.cream)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .yearRise(shown, delay: 1.6)
            }
        }
        .yearReveal(layout, $on)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 6 · The year, day by day

private struct YearCalendarSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var calendar: YearInReview.DayCalendar? { content.review.calendar }

    var body: some View {
        let cal = calendar
        YearScaffold(layout: layout) {
            YearDarkGround(glow: YearInk.red, center: UnitPoint(x: 0.9, y: 0.05), strength: 0.3)
        } content: {
            YearKicker(text: String(localized: "You showed up"))
                .yearRise(shown)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                YearCount(value: shown ? Double(cal?.activeDays ?? 0) : 0)
                    .yearFont(92)
                    .foregroundColor(YearInk.cream)
                    .animation(reduceMotion || !layout.live ? nil : .easeOut(duration: 2.2), value: shown)
                Text("of \(cal?.daysElapsed ?? 365) days")
                    .yearFont(20)
                    .foregroundColor(.white.opacity(0.6))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .padding(.top, 2)
            YearDotCalendar(days: Array(cal?.days ?? ""), kinds: Array(cal?.kinds ?? ""),
                            year: content.review.year, reveal: shown ? 1 : 0)
                .frame(height: min(300, layout.height * 0.44))
                .padding(.top, 14)
                .animation(reduceMotion || !layout.live ? nil : .easeInOut(duration: 2.2), value: shown)
                .accessibilityHidden(true)
            if let cal, !cal.kinds.isEmpty {
                legend(cal)
                    .padding(.top, 10)
                    .yearRise(shown, delay: layout.live ? 1.6 : 0)
            }
            Spacer(minLength: 12)
            if let cal, cal.streaksSaved > 0 || cal.assistsGiven > 0 {
                HStack(alignment: .top, spacing: 12) {
                    if cal.streaksSaved > 0 {
                        YearFact(value: YearFormat.whole(cal.streaksSaved),
                                 label: String(localized: "Streaks saved by a token"), tint: YearInk.gold)
                    }
                    if cal.assistsGiven > 0 {
                        YearFact(value: YearFormat.whole(cal.assistsGiven),
                                 label: String(localized: "Friends' streaks you saved"))
                    }
                }
                .yearRise(shown, delay: layout.live ? 2.3 : 0)
            } else {
                Text("Every dot is a day you did it.")
                    .yearFont(18)
                    .foregroundColor(YearInk.cream)
                    .yearRise(shown, delay: layout.live ? 2.3 : 0)
            }
        }
        .yearReveal(layout, $on)
    }

    /// What the dots' colours mean: only the kinds this year has.
    private func legend(_ cal: YearInReview.DayCalendar) -> some View {
        // Only days that count as done are coloured, so only they are named.
        let done = zip(cal.days, cal.kinds).filter { $0.0 == "1" }.map(\.1)
        let ran = done.contains("r")
        let both = done.contains("b")
        let walked = done.contains { $0 == "w" || $0 == "." }
        return HStack(spacing: 14) {
            if ran { key(String(localized: "Run"), left: YearInk.red, right: YearInk.red) }
            if walked { key(String(localized: "Walk"), left: YearInk.blue, right: YearInk.blue) }
            if both { key(String(localized: "Both"), left: YearInk.red, right: YearInk.blue) }
            if cal.coveredDays > 0 { key(String(localized: "Token"), left: YearInk.gold, right: YearInk.gold) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func key(_ label: String, left: Color, right: Color) -> some View {
        HStack(spacing: 5) {
            HStack(spacing: 0) {
                Rectangle().fill(left)
                Rectangle().fill(right)
            }
            .frame(width: 9, height: 9)
            .clipShape(Circle())
            .accessibilityHidden(true)
            Text(label)
                .yearFont(11.5, .heavy)
                .foregroundColor(.white.opacity(0.65))
                .lineLimit(1)
        }
    }
}

// MARK: - 9 · Medals

private struct YearMedalsSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    /// A finger on the medals tilts them (story only).
    @State private var tilt: CGSize = .zero
    /// The medal being read (story only): tap one to bring it forward.
    @State private var picked = 0
    @Environment(\.yearInteract) private var interact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var medals: YearInReview.Medals? { content.review.medals }

    private func rarityWord(_ rarity: String) -> String {
        switch rarity {
        case "legendary": return String(localized: "Legendary")
        case "rare": return String(localized: "Rare")
        default: return String(localized: "Common")
        }
    }

    var body: some View {
        let rarest = Array((medals?.rarest ?? []).prefix(3))
        YearScaffold(layout: layout, alignment: .center) {
            YearDarkGround(glow: YearInk.gold, center: UnitPoint(x: 0.5, y: 0.5), strength: 0.34)
        } content: {
            YearKicker(text: String(localized: "Medals earned"), color: YearInk.gold)
                .yearRise(shown)
            YearCount(value: shown ? Double(medals?.earned ?? 0) : 0)
                .yearFont(104)
                .foregroundColor(YearInk.cream)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .animation(reduceMotion || !layout.live ? nil : .easeOut(duration: 1.2), value: shown)
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: -18) {
                ForEach(Array(rarest.enumerated()), id: \.element.id) { index, medal in
                    let lead = index == picked
                    MedalView(badge: Badge(id: medal.badgeId, name: medal.name, description: medal.description,
                                           isNew: false),
                              size: lead ? 132 : 100,
                              roll: Double(tilt.width / 60), pitch: Double(-tilt.height / 60),
                              showShimmer: layout.live)
                        .zIndex(lead ? 2 : 1)
                        .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.65), value: picked)
                        .onTapGesture {
                            guard layout.live, index != picked else { return }
                            interact()
                            MADHaptics.tap()
                            picked = index
                        }
                        .rotationEffect(.degrees(rarest.count > 1 ? Double(index - 1) * 8 + (rarest.count == 2 ? 4 : 0) : 0))
                        .offset(y: shown || reduceMotion ? 0 : -260)
                        .opacity(shown ? 1 : 0)
                        .animation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.6)
                            .delay(0.5 + Double(index) * 0.18), value: shown)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged {
                        interact()
                        tilt = CGSize(width: max(-60, min(60, $0.translation.width)),
                                      height: max(-60, min(60, $0.translation.height)))
                    }
                    .onEnded { _ in withAnimation(.spring(response: 0.5, dampingFraction: 0.5)) { tilt = .zero } },
                including: layout.live ? .all : .none
            )
            .accessibilityHidden(true)
            Spacer(minLength: 0)
            if let top = rarest.indices.contains(picked) ? rarest[picked] : rarest.first {
                YearKicker(text: picked == 0 ? String(localized: "Your rarest") : rarityWord(top.rarity),
                           color: .white.opacity(0.6))
                    .yearRise(shown, delay: layout.live ? 1.2 : 0)
                Text(top.name)
                    .yearFont(26)
                    .foregroundColor(YearInk.cream)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.6)
                    .padding(.top, 4)
                    .yearRise(shown, delay: layout.live ? 1.3 : 0)
                if !top.description.isEmpty {
                    Text(top.description)
                        .yearFont(14, .heavy)
                        .foregroundColor(.white.opacity(0.7))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.8)
                        .padding(.top, 4)
                        .yearRise(shown, delay: layout.live ? 1.4 : 0)
                }
                // Rarity is only worth printing when it flatters.
                if top.ownerShare <= 0.25 {
                    Text("Only \(YearFormat.percent(top.ownerShare)) of runners have it.")
                        .yearFont(15, .heavy)
                        .foregroundColor(YearInk.gold)
                        .padding(.top, 6)
                        .yearRise(shown, delay: layout.live ? 1.5 : 0)
                } else if !top.earnedOn.isEmpty {
                    Text("Earned \(YearFormat.day(top.earnedOn))")
                        .yearFont(15, .heavy)
                        .foregroundColor(YearInk.gold)
                        .padding(.top, 6)
                        .yearRise(shown, delay: layout.live ? 1.5 : 0)
                }
                if layout.live, rarest.count > 1 {
                    Text("Tap a medal to read it.")
                        .yearFont(12, .heavy)
                        .foregroundColor(.white.opacity(0.5))
                        .padding(.top, 10)
                        .yearRise(shown, delay: 2.0)
                }
            }
            Spacer(minLength: 8)
        }
        .yearReveal(layout, $on)
    }
}

// MARK: - 11 · Nudges

private struct YearNudgesSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    /// Taps on Flamey (story only): each one pokes him.
    @State private var pokes = 0
    /// The face last tapped on a leaderboard (story only): it hops.
    @State private var hopped: String?
    @Environment(\.yearInteract) private var interact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var nudges: YearInReview.Nudges? { content.review.nudges }

    private var nudged: [YearInReview.Person] { Array((nudges?.topNudgedList ?? []).prefix(5)) }
    private var nudgers: [YearInReview.Person] { Array((nudges?.topNudgers ?? []).prefix(5)) }
    /// Two leaderboards, once there are names for them. An older server
    /// sends one name at most: the slide then closes the way it always has.
    private var hasBoards: Bool { nudged.count + nudgers.count >= 2 }

    private var title: String {
        let sent = nudges?.sent ?? 0
        if sent >= 100 { return String(localized: "Certified nudge machine.") }
        if sent >= 25 { return String(localized: "The friend who doesn't let it slide.") }
        return String(localized: "A gentle push goes a long way.")
    }

    var body: some View {
        YearScaffold(layout: layout) {
            YearColorGround(top: Color(red: 0.45, green: 0.2, blue: 0.78), bottom: Color(red: 0.2, green: 0.08, blue: 0.42))
        } content: {
            YearKicker(text: String(localized: "Nudges sent"), color: YearInk.gold)
                .yearRise(shown)
            HStack(alignment: .center, spacing: 0) {
                YearCount(value: shown ? Double(nudges?.sent ?? 0) : 0)
                    .yearFont(hasBoards ? 84 : 120)
                    .foregroundColor(YearInk.cream)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .animation(reduceMotion || !layout.live ? nil : .easeOut(duration: 1.3), value: shown)
                Spacer(minLength: 8)
                Image(systemName: "hand.point.right.fill")
                    .font(.system(size: hasBoards ? 40 : 50, weight: .black))
                    .foregroundColor(YearInk.gold)
                    .offset(x: reduceMotion ? 0 : (pokes % 2 == 1 ? 14 : (shown ? 0 : -30)))
                    .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.4), value: pokes)
                    .animation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.5).delay(0.9), value: shown)
                    .accessibilityHidden(true)
            }
            Text(title)
                .yearFont(24)
                .foregroundColor(YearInk.cream)
                .fixedSize(horizontal: false, vertical: true)
                .yearRise(shown, delay: layout.live ? 1.0 : 0)
            Spacer(minLength: 0)
            HStack {
                Spacer(minLength: 0)
                ShareFlamey(size: hasBoards ? 78 : 120, mood: .nervous, maxWidth: 240, maxHeight: hasBoards ? 104 : 160)
                    .frame(width: 240)
                    .rotationEffect(.degrees(reduceMotion ? 0 : (pokes % 2 == 1 ? 9 : 0)), anchor: .bottom)
                    .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.35), value: pokes)
                    .onTapGesture {
                        guard layout.live else { return }
                        MADHaptics.tap()
                        interact()
                        pokes += 1
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { pokes += 1 }
                    }
                Spacer(minLength: 0)
            }
            .yearRise(shown, delay: layout.live ? 1.2 : 0, from: 50)
            if layout.live {
                Text("Go on, poke him.")
                    .yearFont(12, .heavy)
                    .foregroundColor(.white.opacity(0.5))
                    .frame(maxWidth: .infinity)
                    .yearRise(shown, delay: 1.8)
            }
            Spacer(minLength: 0)
            if hasBoards {
                if let landed = nudges?.landed, landed > 0 {
                    Text("\(landed) times, they got moving after.")
                        .yearFont(16)
                        .foregroundColor(YearInk.cream)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 10)
                        .yearRise(shown, delay: layout.live ? 1.4 : 0)
                }
                HStack(alignment: .top, spacing: 10) {
                    if !nudged.isEmpty {
                        board(title: String(localized: "You nudged"), people: nudged, tint: YearInk.gold, delay: 1.5)
                    }
                    if !nudgers.isEmpty {
                        board(title: String(localized: "Nudged you"), people: nudgers, tint: YearInk.cream, delay: 1.7)
                    }
                }
            } else {
                closing
            }
        }
        .yearReveal(layout, $on)
    }

    /// A leaderboard: place, face, name and how many.
    private func board(title: String, people: [YearInReview.Person], tint: Color, delay: Double) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            YearKicker(text: title, color: tint)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(Array(people.enumerated()), id: \.element.userId) { i, person in
                let key = title + person.userId
                HStack(spacing: 6) {
                    Text(verbatim: "\(i + 1)")
                        .yearFont(12)
                        .foregroundColor(i == 0 ? tint : .white.opacity(0.5))
                        .frame(width: 10)
                    YearAvatar(image: content.avatars[person.userId], name: person.displayName, size: 26,
                               ring: i == 0 ? tint : YearInk.cream.opacity(0.7))
                        .offset(y: hopped == key ? -8 : 0)
                        .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.35), value: hopped)
                    Text(person.displayName)
                        .yearFont(12.5, .heavy)
                        .foregroundColor(YearInk.cream)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Spacer(minLength: 0)
                    Text(verbatim: YearFormat.whole(person.count))
                        .yearFont(12.5)
                        .foregroundColor(i == 0 ? tint : .white.opacity(0.75))
                        .fixedSize()
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    guard layout.live else { return }
                    interact()
                    MADHaptics.tap()
                    hopped = key
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { if hopped == key { hopped = nil } }
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1.5))
        .yearRise(shown, delay: layout.live ? delay : 0, from: 30)
        .accessibilityElement(children: .combine)
    }

    /// How the slide closes without leaderboards.
    @ViewBuilder
    private var closing: some View {
        Group {
            if let received = nudges?.received, received > 0 {
                Text("And \(YearFormat.whole(received)) came back your way.")
                    .yearFont(15, .heavy)
                    .foregroundColor(YearInk.gold)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 6)
                    .yearRise(shown, delay: layout.live ? 1.4 : 0)
            }
            if let landed = nudges?.landed, landed > 0 {
                Text("\(landed) times, they got moving after.")
                    .yearFont(19)
                    .foregroundColor(YearInk.cream)
                    .fixedSize(horizontal: false, vertical: true)
                    .yearRise(shown, delay: layout.live ? 1.5 : 0)
            }
            if let top = nudges?.topNudged {
                HStack(spacing: 10) {
                    YearAvatar(image: content.avatars[top.userId], name: top.displayName, size: 34)
                    Text("\(top.displayName) got the most: \(top.count)")
                        .yearFont(14, .heavy)
                        .foregroundColor(YearInk.cream.opacity(0.8))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .padding(.top, 10)
                .yearRise(shown, delay: layout.live ? 1.7 : 0)
            }
        }
    }
}

// MARK: - 12 · Buddy walks and runs

private struct YearBuddySlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var buddy: YearInReview.Buddy? { content.review.buddy }

    var body: some View {
        let top = Array((buddy?.top ?? []).prefix(3))
        YearScaffold(layout: layout) {
            ZStack {
                YearColorGround(top: Color(red: 0.1, green: 0.42, blue: 0.82), bottom: Color(red: 0.07, green: 0.2, blue: 0.5))
                YearSunburstField(color: .white, opacity: 0.05, center: UnitPoint(x: 0.5, y: 1.0), live: layout.live)
            }
        } content: {
            YearKicker(text: String(localized: "Better together"), color: YearInk.cream.opacity(0.85))
                .yearRise(shown)
            // The number, then its words on one line under it: nothing hangs
            // off the side of a three-digit count.
            YearCount(value: shown ? Double(buddy?.total ?? 0) : 0)
                .yearFont(112)
                .foregroundColor(YearInk.cream)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .animation(reduceMotion || !layout.live ? nil : .easeOut(duration: 1.2), value: shown)
            Text((buddy?.total ?? 0) == 1 ? "buddy session" : "buddy sessions")
                .yearFont(26)
                .foregroundColor(YearInk.cream.opacity(0.8))
                .lineLimit(1)
                .padding(.top, -12)
                .yearRise(shown, delay: 0.3)
            HStack(spacing: 10) {
                if (buddy?.walks ?? 0) > 0 {
                    pill(symbol: "figure.walk", text: String(localized: "\(buddy?.walks ?? 0) walks"))
                }
                if (buddy?.runs ?? 0) > 0 {
                    pill(symbol: "figure.run", text: String(localized: "\(buddy?.runs ?? 0) runs"))
                }
            }
            .padding(.top, 12)
            .yearRise(shown, delay: 0.6)
            Spacer(minLength: 14)
            if !top.isEmpty {
                YearKicker(text: top.count == 1 ? String(localized: "Your go-to buddy") : String(localized: "Your go-to buddies"),
                           color: YearInk.gold)
                    .yearRise(shown, delay: 0.9)
                VStack(spacing: 12) {
                    ForEach(Array(top.enumerated()), id: \.element.id) { index, person in
                        HStack(spacing: 14) {
                            Text(verbatim: "\(index + 1)")
                                .yearFont(22)
                                .foregroundColor(YearInk.cream.opacity(0.5))
                                .frame(width: 18)
                            YearAvatar(image: content.avatars[person.userId], name: person.displayName,
                                       size: index == 0 ? 60 : 48, ring: index == 0 ? YearInk.gold : YearInk.cream)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(person.displayName)
                                    .yearFont(index == 0 ? 22 : 18)
                                    .foregroundColor(YearInk.cream)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.6)
                                Text("\(person.count) together")
                                    .yearFont(13, .heavy)
                                    .foregroundColor(YearInk.cream.opacity(0.7))
                            }
                            Spacer(minLength: 0)
                        }
                        .offset(x: shown || reduceMotion ? 0 : 360)
                        .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.78)
                            .delay(1.0 + Double(index) * 0.15), value: shown)
                    }
                }
                .padding(.top, 12)
            }
            Spacer(minLength: 14)
            if let miles = buddy?.milesTogether, miles >= 1 {
                Text("\(YearFormat.distance(miles)) \(YearFormat.unitWord) side by side.")
                    .yearFont(19)
                    .foregroundColor(YearInk.cream)
                    .yearRise(shown, delay: layout.live ? 1.6 : 0)
            }
        }
        .yearReveal(layout, $on)
    }

    private func pill(symbol: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .black))
                .accessibilityHidden(true)
            Text(text)
                .yearFont(14)
        }
        .foregroundColor(YearInk.cream)
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(Capsule().fill(Color.white.opacity(0.16)))
    }
}

// MARK: - 14 · Flamey

private struct YearFlameySlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @State private var hops = 0
    @Environment(\.yearInteract) private var interact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var flamey: YearInReview.Flamey? { content.review.flamey }
    private var name: String {
        if let name = flamey?.name, !name.isEmpty { return name }
        return "Flamey"
    }

    var body: some View {
        YearScaffold(layout: layout, alignment: .center) {
            ZStack {
                YearDarkGround(glow: YearInk.orange, center: UnitPoint(x: 0.5, y: 0.42), strength: 0.5)
                YearSunburstField(color: YearInk.orange, opacity: 0.12, center: UnitPoint(x: 0.5, y: 0.42), live: layout.live)
            }
        } content: {
            YearKicker(text: String(localized: "With you every mile"))
                .yearRise(shown)
            Text(name)
                .yearFont(48)
                .foregroundColor(YearInk.cream)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.top, 4)
                .yearRise(shown, delay: 0.15)
            Spacer(minLength: 0)
            ShareFlamey(size: 190, mood: .done, maxWidth: 304, maxHeight: 250)
                .frame(width: 304)
                .offset(y: reduceMotion ? 0 : (hops % 2 == 1 ? -34 : 0))
                .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.45), value: hops)
                .scaleEffect(shown || reduceMotion ? 1 : 0.4)
                .opacity(shown ? 1 : 0)
                .animation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.55).delay(0.3), value: shown)
                .onTapGesture {
                    guard layout.live else { return }
                    MADHaptics.tap()
                    interact()
                    hops += 1
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { hops += 1 }
                }
            Spacer(minLength: 0)
            HStack(alignment: .top, spacing: 12) {
                if let flamey, flamey.unlockedThisYear > 0 {
                    YearFact(value: YearFormat.whole(flamey.unlockedThisYear),
                             label: String(localized: "Closet items unlocked"), tint: YearInk.gold)
                }
                if let flamey, flamey.outfitChanges > 0 {
                    YearFact(value: YearFormat.whole(flamey.outfitChanges), label: String(localized: "Outfit changes"))
                } else if let flamey, flamey.closetItems > 0 {
                    YearFact(value: YearFormat.whole(flamey.closetItems), label: String(localized: "Items in the closet"))
                }
                if let flamey, flamey.savedOutfits > 0 {
                    YearFact(value: YearFormat.whole(flamey.savedOutfits), label: String(localized: "Saved outfits"))
                }
            }
            .yearRise(shown, delay: layout.live ? 1.0 : 0)
        }
        .yearReveal(layout, $on)
    }
}

// MARK: - 15 · Photos

private struct YearPhotosSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    /// Which photo is on top; a tap on the stack deals the next (story only).
    @State private var front = 0
    @Environment(\.yearInteract) private var interact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private static let tilts: [Double] = [-7, 5, -3, 8]

    var body: some View {
        let photos = Array(content.photos.prefix(4))
        let dates = (content.review.photos?.top ?? []).map { YearFormat.day($0.date) }
        YearScaffold(layout: layout, alignment: .center) {
            YearDarkGround(glow: YearInk.red, center: UnitPoint(x: 0.5, y: 0.55), strength: 0.36)
        } content: {
            YearKicker(text: String(localized: "Caught on camera"))
                .yearRise(shown)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(YearFormat.whole(content.review.photos?.count ?? photos.count))
                    .yearFont(64)
                    .foregroundColor(YearInk.cream)
                Text("photos posted")
                    .yearFont(20)
                    .foregroundColor(.white.opacity(0.6))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .yearRise(shown, delay: 0.15)
            Spacer(minLength: 0)
            ZStack {
                ForEach(Array(photos.enumerated()), id: \.offset) { index, image in
                    // 0 = on top; the deck rotates as `front` advances.
                    let depth = ((index - front) % photos.count + photos.count) % photos.count
                    YearPolaroid(image: image, width: min(210, layout.height * 0.3),
                                 caption: index < dates.count ? dates[index] : nil)
                        .rotationEffect(.degrees(Self.tilts[index % Self.tilts.count]))
                        .offset(x: CGFloat(depth) * (index % 2 == 0 ? -14 : 14), y: CGFloat(depth) * -10)
                        .scaleEffect(1 - CGFloat(depth) * 0.05)
                        .zIndex(Double(photos.count - depth))
                        .offset(y: shown || reduceMotion ? 0 : 520)
                        .animation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.72)
                            .delay(0.3 + Double(photos.count - 1 - index) * 0.16), value: shown)
                        .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.7), value: front)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard layout.live, photos.count > 1 else { return }
                MADHaptics.tap()
                interact()
                front = (front + 1) % photos.count
            }
            .accessibilityHidden(true)
            Spacer(minLength: 0)
            if layout.live, photos.count > 1 {
                Text("Tap the stack to flip through.")
                    .yearFont(12, .heavy)
                    .foregroundColor(.white.opacity(0.5))
                    .yearRise(shown, delay: 1.4)
            }
        }
        .yearReveal(layout, $on)
    }
}

