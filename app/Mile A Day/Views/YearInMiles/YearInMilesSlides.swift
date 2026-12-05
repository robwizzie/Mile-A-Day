import SwiftUI
import UIKit

/// One idea of the year. The story plays them in this order; each is omitted
/// SILENTLY when the year has nothing true to say about it (`slides(for:)`),
/// so nobody is ever shown a zero.
enum YearSlide: String, CaseIterable, Identifiable {
    case intro, guess, miles, split, streak, calendar, fastest, persona, medals
    case crew, nudges, buddy, map, flamey, photos, summary

    var id: String { rawValue }

    /// The Share Studio card for this slide; nil for the two that are only a
    /// moment in the story (the opener and the guess).
    var shareTemplate: ShareTemplate? {
        switch self {
        case .intro, .guess: return nil
        case .miles: return .yearMiles
        case .split: return .yearSplit
        case .streak: return .yearStreak
        case .calendar: return .yearCalendar
        case .fastest: return .yearFastest
        case .persona: return .yearPersona
        case .medals: return .yearMedals
        case .crew: return .yearCrew
        case .nudges: return .yearNudges
        case .buddy: return .yearBuddy
        case .map: return .yearMap
        case .flamey: return .yearFlamey
        case .photos: return .yearPhotos
        case .summary: return .yearSummary
        }
    }

    /// The story waits on this slide for the user (no auto-advance).
    var waitsForUser: Bool { self == .guess }

    static func slides(for content: YearShareContent) -> [YearSlide] {
        let r = content.review
        return allCases.filter { slide in
            switch slide {
            case .intro, .summary: return true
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
            case .map: return (r.map?.cells.count ?? 0) >= 12
            case .flamey: return r.flamey != nil
            case .photos: return !content.photos.isEmpty
            }
        }
    }

    /// The three answers the guess offers: the truth and two decoys, all
    /// rounded the same way so the real one doesn't stand out, in an order
    /// fixed per year.
    static func guessOptions(total miles: Double, year: Int) -> [Int] {
        let real = max(1, YearFormat.displayUnits(miles))
        let step = real >= 400 ? 50 : real >= 100 ? 10 : 5
        func snap(_ v: Double) -> Int { max(step, Int((v / Double(step)).rounded()) * step) }
        var options = [snap(Double(real) * 0.55), snap(Double(real)), snap(Double(real) * 1.6)]
        if options[0] == options[1] { options[0] = max(step, options[1] - step) }
        if options[2] == options[1] { options[2] = options[1] + step }
        let turn = abs(year) % 3
        options = Array(options[turn...] + options[..<turn])
        return options
    }

    /// The offered answer nearest the truth.
    static func closestGuess(total miles: Double, year: Int) -> Int {
        let real = YearFormat.displayUnits(miles)
        return guessOptions(total: miles, year: year).min(by: { abs($0 - real) < abs($1 - real) }) ?? real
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
            case .streak: YearStreakSlide(content: content, layout: layout)
            case .calendar: YearCalendarSlide(content: content, layout: layout)
            case .fastest: YearFastestSlide(content: content, layout: layout)
            case .persona: YearPersonaSlide(content: content, layout: layout)
            case .medals: YearMedalsSlide(content: content, layout: layout)
            case .crew: YearCrewSlide(content: content, layout: layout)
            case .nudges: YearNudgesSlide(content: content, layout: layout)
            case .buddy: YearBuddySlide(content: content, layout: layout)
            case .map: YearMapSlide(content: content, layout: layout)
            case .flamey: YearFlameySlide(content: content, layout: layout)
            case .photos: YearPhotosSlide(content: content, layout: layout)
            case .summary: YearSummarySlide(content: content, layout: layout)
            }
        }
        .frame(width: 360, height: layout.height)
        .clipped()
        // A poster: its type is part of the drawing and scales with it.
        .dynamicTypeSize(.large)
        .environment(\.colorScheme, .dark)
    }
}

/// "Has this slide come on yet?" Baked cards are always on.
private struct YearReveal: ViewModifier {
    let live: Bool
    @Binding var on: Bool

    func body(content: Content) -> some View {
        content.onAppear {
            guard live, !on else { return }
            DispatchQueue.main.async { on = true }
        }
    }
}

private extension View {
    func yearReveal(_ layout: YearCardLayout, _ on: Binding<Bool>) -> some View {
        modifier(YearReveal(live: layout.live, on: on))
    }
}

// MARK: - 1 · Intro

private struct YearIntroSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    var body: some View {
        YearScaffold(layout: layout, alignment: .center) {
            ZStack {
                YearDarkGround(glow: YearInk.red, center: UnitPoint(x: 0.5, y: 0.46), strength: 0.55)
                YearSunburstField(color: YearInk.red, opacity: 0.22, center: UnitPoint(x: 0.5, y: 0.46), live: layout.live)
            }
        } content: {
            Spacer(minLength: 0)
            YearKicker(text: String(localized: "Your"))
                .yearRise(shown)
            Text(verbatim: "\(content.review.year)")
                .yearFont(118)
                .foregroundColor(YearInk.cream)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .scaleEffect(shown || reduceMotion ? 1 : 0.6)
                .opacity(shown ? 1 : 0)
                .animation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.62).delay(0.15), value: shown)
            Text("Year in Miles")
                .yearFont(30)
                .foregroundColor(YearInk.cream)
                .yearRise(shown, delay: 0.35)
            ShareFlamey(size: 150, mood: .party, maxWidth: 300, maxHeight: 200)
                .padding(.top, 18)
                .yearRise(shown, delay: 0.55, from: 60)
            Spacer(minLength: 0)
            if let since = content.review.memberSince, !since.isEmpty {
                YearKicker(text: String(localized: "Member since \(YearFormat.monthYear(since))"),
                           color: .white.opacity(0.6))
                    .yearRise(shown, delay: 0.8)
            }
            if layout.live {
                Text("Tap to begin")
                    .yearFont(13, .heavy)
                    .foregroundColor(.white.opacity(0.5))
                    .padding(.top, 10)
                    .yearRise(shown, delay: 1.1)
            }
        }
        .yearReveal(layout, $on)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 2 · Guess

private struct YearGuessSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    let guess: Int?
    let onGuess: ((Int) -> Void)?
    @State private var on = false
    private var shown: Bool { !layout.live || on }

    private var options: [Int] {
        YearSlide.guessOptions(total: content.review.miles?.total ?? 0, year: content.review.year)
    }

    var body: some View {
        YearScaffold(layout: layout) {
            ZStack {
                YearDarkGround(glow: YearInk.orange, center: UnitPoint(x: 0.2, y: 0.2), strength: 0.3)
                YearSunburstField(color: YearInk.orange, opacity: 0.07, center: UnitPoint(x: 0.2, y: 0.2), live: layout.live)
            }
        } content: {
            Spacer(minLength: 0)
            YearKicker(text: String(localized: "First, a guess"))
                .yearRise(shown)
            Text("How far did your feet take you this year?")
                .yearFont(34)
                .foregroundColor(YearInk.cream)
                .lineSpacing(-2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
                .yearRise(shown, delay: 0.12)
            VStack(spacing: 12) {
                ForEach(Array(options.enumerated()), id: \.element) { index, option in
                    Button {
                        MADHaptics.action()
                        onGuess?(option)
                    } label: {
                        HStack {
                            Text(verbatim: "\(YearFormat.whole(option)) \(YearFormat.unitWord)")
                                .yearFont(22)
                            Spacer()
                            Image(systemName: guess == option ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 22, weight: .bold))
                                .accessibilityHidden(true)
                        }
                        .foregroundColor(guess == option ? YearInk.ground : YearInk.cream)
                        .padding(.horizontal, 20)
                        .frame(height: 62)
                        .background(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(guess == option ? YearInk.gold : Color.white.opacity(0.10))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .yearRise(shown, delay: 0.3 + Double(index) * 0.1)
                }
            }
            .padding(.top, 28)
            Spacer(minLength: 0)
            Text("Pick one to see the real number.")
                .yearFont(13, .heavy)
                .foregroundColor(.white.opacity(0.5))
                .yearRise(shown, delay: 0.7)
        }
        .yearReveal(layout, $on)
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
        if guess == YearSlide.closestGuess(total: total, year: content.review.year) {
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

// MARK: - 4 · Run vs walk

private struct YearSplitSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var ran: Double { content.review.miles?.ran ?? 0 }
    private var walked: Double { content.review.miles?.walked ?? 0 }
    /// The run's share of the poster, kept between 28% and 72% so both blocks
    /// can hold their number.
    private var runShare: CGFloat {
        let total = ran + walked
        guard total > 0 else { return 0.5 }
        return min(max(CGFloat(ran / total), 0.28), 0.72)
    }

    private var headline: String {
        let share = ran / max(ran + walked, 0.01)
        if share >= 0.65 { return String(localized: "A runner at heart.") }
        if share <= 0.35 { return String(localized: "A walker through and through.") }
        return String(localized: "A little of both. Perfectly balanced.")
    }

    var body: some View {
        let blocks = layout.height
        ZStack(alignment: .top) {
            YearInk.blue
            YearInk.red
                .frame(height: shown || reduceMotion ? blocks * runShare : (layout.live ? 0 : blocks * runShare))
                .frame(maxHeight: .infinity, alignment: .top)
                .animation(reduceMotion || !layout.live ? nil : .spring(response: 0.9, dampingFraction: 0.78).delay(0.2), value: shown)
            VStack(alignment: .leading, spacing: 0) {
                block(label: String(localized: "Ran"), miles: ran, count: content.review.miles?.runs ?? 0,
                      noun: String(localized: "runs"), symbol: "figure.run")
                    .frame(height: blocks * runShare - layout.top, alignment: .topLeading)
                    .yearRise(shown, delay: 0.5)
                block(label: String(localized: "Walked"), miles: walked, count: content.review.miles?.walks ?? 0,
                      noun: String(localized: "walks"), symbol: "figure.walk")
                    .padding(.top, 22)
                    .yearRise(shown, delay: 0.8)
                Spacer(minLength: 0)
                Text(headline)
                    .yearFont(22)
                    .foregroundColor(YearInk.cream)
                    .fixedSize(horizontal: false, vertical: true)
                    .yearRise(shown, delay: 1.1)
                if !layout.live { ShareLockup() }
            }
            .padding(.horizontal, 28)
            .padding(.top, layout.top)
            .padding(.bottom, layout.bottom)
        }
        .frame(width: 360, height: layout.height)
        .yearReveal(layout, $on)
    }

    private func block(label: String, miles: Double, count: Int, noun: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .black))
                    .accessibilityHidden(true)
                YearKicker(text: label, color: YearInk.cream.opacity(0.9))
            }
            .foregroundColor(YearInk.cream.opacity(0.9))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(YearFormat.distance(miles))
                    .yearFont(78)
                    .foregroundColor(YearInk.cream)
                Text(verbatim: YearFormat.unitWord.uppercased())
                    .yearFont(18)
                    .tracking(2)
                    .foregroundColor(YearInk.ground.opacity(0.8))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            Text(verbatim: "\(YearFormat.whole(count)) \(noun)")
                .yearFont(15, .heavy)
                .foregroundColor(YearInk.cream.opacity(0.8))
        }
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
            YearDotCalendar(days: Array(cal?.days ?? ""), year: content.review.year, reveal: shown ? 1 : 0)
                .frame(height: min(300, layout.height * 0.44))
                .padding(.top, 14)
                .animation(reduceMotion || !layout.live ? nil : .easeInOut(duration: 2.2), value: shown)
                .accessibilityHidden(true)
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
}

// MARK: - 7 · Fastest mile

private struct YearFastestSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var fastest: YearInReview.FastestMile? { content.review.fastestMile }

    private var improvement: String? {
        guard let fastest, let first = fastest.firstMonth else { return nil }
        let gain = Int((first.paceSeconds - fastest.paceSeconds).rounded())
        guard gain >= 3 else { return nil }
        return String(localized: "\(gain) seconds faster than your best in \(YearFormat.monthName(first.month)).")
    }

    var body: some View {
        YearScaffold(layout: layout) {
            ZStack {
                YearDarkGround(glow: YearInk.blue, center: UnitPoint(x: 0.85, y: 0.25), strength: 0.4)
                // Speed lines: the one slide that leans.
                VStack(spacing: 26) {
                    ForEach(0..<9, id: \.self) { i in
                        Capsule()
                            .fill(Color.white.opacity(0.05))
                            .frame(width: CGFloat(120 + (i * 53) % 190), height: 5)
                            .offset(x: shown || reduceMotion ? CGFloat((i * 37) % 120) - 40 : -360)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.7).delay(Double(i) * 0.05), value: shown)
                    }
                }
                .rotationEffect(.degrees(-12))
            }
        } content: {
            YearKicker(text: String(localized: "Your fastest mile"), color: YearInk.blue)
                .yearRise(shown)
            Spacer(minLength: 0)
            Text(YearFormat.clock(fastest?.paceSeconds ?? 0))
                .yearFont(128)
                .italic()
                .foregroundColor(YearInk.cream)
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .offset(x: shown || reduceMotion ? 0 : 340)
                .animation(reduceMotion ? nil : .spring(response: 0.55, dampingFraction: 0.72).delay(0.2), value: shown)
            if let fastest {
                Text(verbatim: YearFormat.day(fastest.date))
                    .yearFont(18, .heavy)
                    .foregroundColor(.white.opacity(0.6))
                    .yearRise(shown, delay: 0.6)
            }
            if let improvement {
                Text(improvement)
                    .yearFont(22)
                    .foregroundColor(YearInk.cream)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 20)
                    .yearRise(shown, delay: 0.9)
            }
            Spacer(minLength: 0)
            monthBars
                .yearRise(shown, delay: 1.1)
        }
        .yearReveal(layout, $on)
    }

    /// Best mile each month: a taller bar is a FASTER month.
    @ViewBuilder
    private var monthBars: some View {
        let paces = fastest?.byMonth ?? []
        let known = paces.compactMap { $0 }
        if known.count >= 3, let slow = known.max(), let fast = known.min() {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .bottom, spacing: 6) {
                    ForEach(0..<12, id: \.self) { month in
                        let pace = month < paces.count ? paces[month] : nil
                        let span = max(slow - fast, 1)
                        let height: CGFloat = pace.map { 14 + CGFloat((slow - $0) / span) * 46 } ?? 4
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(pace == fast ? YearInk.gold : YearInk.blue.opacity(pace == nil ? 0.2 : 0.85))
                            .frame(height: shown || reduceMotion ? height : 4)
                            .frame(maxWidth: .infinity)
                            .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.7)
                                .delay(1.1 + Double(month) * 0.04), value: shown)
                    }
                }
                .frame(height: 60, alignment: .bottom)
                Text("Best mile, month by month")
                    .yearFont(10.5, .heavy)
                    .tracking(1.4)
                    .textCase(.uppercase)
                    .foregroundColor(.white.opacity(0.6))
            }
            .accessibilityHidden(true)
        }
    }
}

// MARK: - 8 · Your type

private struct YearPersonaSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var clock: YearInReview.Clock? { content.review.clock }
    private var persona: YearPersona { YearPersona(server: clock?.persona ?? "") }

    private var ground: (Color, Color) {
        switch persona {
        case .earlyBird: return (Color(red: 1.0, green: 0.62, blue: 0.3), Color(red: 0.86, green: 0.25, blue: 0.36))
        case .lunchBreaker: return (Color(red: 0.2, green: 0.6, blue: 0.95), Color(red: 0.13, green: 0.3, blue: 0.7))
        case .goldenHour: return (Color(red: 0.98, green: 0.5, blue: 0.2), Color(red: 0.62, green: 0.16, blue: 0.4))
        case .nightOwl: return (Color(red: 0.2, green: 0.16, blue: 0.5), Color(red: 0.05, green: 0.04, blue: 0.16))
        case .weekendWarrior: return (YearInk.red, Color(red: 0.4, green: 0.08, blue: 0.2))
        case .wildcard: return (Color(red: 0.55, green: 0.25, blue: 0.85), Color(red: 0.86, green: 0.25, blue: 0.36))
        }
    }

    var body: some View {
        YearScaffold(layout: layout, alignment: .center) {
            YearColorGround(top: ground.0, bottom: ground.1)
        } content: {
            YearKicker(text: String(localized: "Your type this year"), color: YearInk.cream.opacity(0.85))
                .yearRise(shown)
            Spacer(minLength: 0)
            ZStack {
                YearClockRing(hours: clock?.hours ?? [], peak: clock?.peakHour ?? 0, grown: shown,
                              size: min(250, layout.height * 0.36))
                Image(systemName: persona.symbol)
                    .font(.system(size: 44, weight: .black))
                    .foregroundColor(YearInk.cream)
                    .scaleEffect(shown || reduceMotion ? 1 : 0.2)
                    .rotationEffect(.degrees(shown || reduceMotion ? 0 : -90))
                    .animation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.55).delay(0.7), value: shown)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            Text(persona.title)
                .yearFont(46)
                .foregroundColor(YearInk.cream)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .yearRise(shown, delay: layout.live ? 1.0 : 0)
            Text(persona.line)
                .yearFont(18, .heavy)
                .foregroundColor(YearInk.cream.opacity(0.9))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
                .yearRise(shown, delay: layout.live ? 1.2 : 0)
            if let clock, clock.workouts > 0 {
                Text("Most often around \(YearFormat.hour(clock.peakHour))")
                    .yearFont(13, .heavy)
                    .foregroundColor(YearInk.cream.opacity(0.7))
                    .padding(.top, 12)
                    .yearRise(shown, delay: layout.live ? 1.4 : 0)
            }
            Spacer(minLength: 8)
        }
        .yearReveal(layout, $on)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 9 · Medals

private struct YearMedalsSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    /// A finger on the medals tilts them (story only).
    @State private var tilt: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var medals: YearInReview.Medals? { content.review.medals }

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
                    let lead = index == 0
                    MedalView(badge: Badge(id: medal.badgeId, name: medal.name, description: medal.description,
                                           isNew: false),
                              size: lead ? 132 : 100,
                              roll: Double(tilt.width / 60), pitch: Double(-tilt.height / 60),
                              showShimmer: layout.live)
                        .zIndex(lead ? 2 : 1)
                        .rotationEffect(.degrees(rarest.count > 1 ? Double(index - 1) * 8 + (rarest.count == 2 ? 4 : 0) : 0))
                        .offset(y: shown || reduceMotion ? 0 : -260)
                        .opacity(shown ? 1 : 0)
                        .animation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.6)
                            .delay(0.5 + Double(index) * 0.18), value: shown)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { tilt = CGSize(width: max(-60, min(60, $0.translation.width)),
                                               height: max(-60, min(60, $0.translation.height))) }
                    .onEnded { _ in withAnimation(.spring(response: 0.5, dampingFraction: 0.5)) { tilt = .zero } },
                including: layout.live ? .all : .none
            )
            .accessibilityHidden(true)
            Spacer(minLength: 0)
            if let top = rarest.first {
                YearKicker(text: String(localized: "Your rarest"), color: .white.opacity(0.6))
                    .yearRise(shown, delay: layout.live ? 1.2 : 0)
                Text(top.name)
                    .yearFont(26)
                    .foregroundColor(YearInk.cream)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.6)
                    .padding(.top, 4)
                    .yearRise(shown, delay: layout.live ? 1.3 : 0)
                // Rarity is only worth printing when it flatters.
                if top.ownerShare <= 0.25 {
                    Text("Only \(YearFormat.percent(top.ownerShare)) of runners have it.")
                        .yearFont(15, .heavy)
                        .foregroundColor(YearInk.gold)
                        .padding(.top, 6)
                        .yearRise(shown, delay: layout.live ? 1.5 : 0)
                }
            }
            Spacer(minLength: 8)
        }
        .yearReveal(layout, $on)
    }
}

// MARK: - 10 · Crew

private struct YearCrewSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var crew: YearInReview.Crew? { content.review.crew }

    var body: some View {
        YearScaffold(layout: layout) {
            ZStack {
                YearDarkGround(glow: YearInk.orange, center: UnitPoint(x: 0.1, y: 0.1), strength: 0.4)
                // Hype sparks drifting up the right edge.
                ForEach(0..<7, id: \.self) { i in
                    Image(systemName: "flame.fill")
                        .font(.system(size: CGFloat(16 + (i * 7) % 20), weight: .black))
                        .foregroundColor(YearInk.orange.opacity(0.16))
                        .offset(x: CGFloat(60 + (i * 29) % 100), y: shown || reduceMotion
                            ? CGFloat(-260 + i * 80) : 420)
                        .animation(reduceMotion ? nil : .easeOut(duration: 1.6).delay(Double(i) * 0.09), value: shown)
                }
            }
        } content: {
            YearKicker(text: String(localized: "You hyped your crew"))
                .yearRise(shown)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                YearCount(value: shown ? Double(crew?.hypesSent ?? 0) : 0)
                    .yearFont(108)
                    .foregroundColor(YearInk.cream)
                    .animation(reduceMotion || !layout.live ? nil : .easeOut(duration: 1.4), value: shown)
                Text("times")
                    .yearFont(24)
                    .foregroundColor(.white.opacity(0.6))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            if let top = crew?.topHyped {
                personRow(top, line: String(localized: "Most hyped: \(top.displayName)"),
                          detail: String(localized: "\(top.count) hypes from you"))
                    .padding(.top, 18)
                    .yearRise(shown, delay: layout.live ? 1.3 : 0)
            }
            if let fan = crew?.topFan, fan.count >= 2 {
                personRow(fan, line: String(localized: "Biggest fan: \(fan.displayName)"),
                          detail: String(localized: "\(fan.count) hypes for you"))
                    .padding(.top, 12)
                    .yearRise(shown, delay: layout.live ? 1.5 : 0)
            }
            Spacer(minLength: 12)
            HStack(alignment: .top, spacing: 12) {
                if let received = crew?.hypesReceived, received > 0 {
                    YearFact(value: YearFormat.whole(received), label: String(localized: "Hypes received"))
                }
                if let made = crew?.friendsMade, made > 0 {
                    YearFact(value: YearFormat.whole(made), label: String(localized: "New friends"))
                }
                if let brought = crew?.broughtInAllTime, brought > 0 {
                    YearFact(value: YearFormat.whole(brought), label: String(localized: "People you brought in"),
                             tint: YearInk.gold)
                }
            }
            .yearRise(shown, delay: layout.live ? 1.8 : 0)
        }
        .yearReveal(layout, $on)
    }

    private func personRow(_ person: YearInReview.Person, line: String, detail: String) -> some View {
        HStack(spacing: 14) {
            YearAvatar(image: content.avatars[person.userId], name: person.displayName, size: 58)
            VStack(alignment: .leading, spacing: 2) {
                Text(line)
                    .yearFont(19)
                    .foregroundColor(YearInk.cream)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(detail)
                    .yearFont(13.5, .heavy)
                    .foregroundColor(.white.opacity(0.6))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 11 · Nudges

private struct YearNudgesSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    /// Taps on Flamey (story only): each one pokes him.
    @State private var pokes = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var nudges: YearInReview.Nudges? { content.review.nudges }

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
                    .yearFont(120)
                    .foregroundColor(YearInk.cream)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .animation(reduceMotion || !layout.live ? nil : .easeOut(duration: 1.3), value: shown)
                Spacer(minLength: 8)
                Image(systemName: "hand.point.right.fill")
                    .font(.system(size: 50, weight: .black))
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
                ShareFlamey(size: 120, mood: .nervous, maxWidth: 240, maxHeight: 160)
                    .rotationEffect(.degrees(reduceMotion ? 0 : (pokes % 2 == 1 ? 9 : 0)), anchor: .bottom)
                    .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.35), value: pokes)
                    .onTapGesture {
                        guard layout.live else { return }
                        MADHaptics.tap()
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
        .yearReveal(layout, $on)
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
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                YearCount(value: shown ? Double(buddy?.total ?? 0) : 0)
                    .yearFont(112)
                    .foregroundColor(YearInk.cream)
                    .animation(reduceMotion || !layout.live ? nil : .easeOut(duration: 1.2), value: shown)
                Text("buddy\nsessions")
                    .yearFont(20)
                    .foregroundColor(YearInk.cream.opacity(0.75))
                    .lineSpacing(-3)
            }
            .lineLimit(2)
            .minimumScaleFactor(0.5)
            HStack(spacing: 10) {
                pill(symbol: "figure.walk", text: String(localized: "\(buddy?.walks ?? 0) walks"))
                pill(symbol: "figure.run", text: String(localized: "\(buddy?.runs ?? 0) runs"))
            }
            .padding(.top, 4)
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

// MARK: - 13 · Heat map

private struct YearMapSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    var body: some View {
        if let map = content.review.map {
            YearScaffold(layout: layout) {
                ZStack {
                    LinearGradient(colors: [Color(red: 0.04, green: 0.03, blue: 0.06), YearInk.groundDeep],
                                   startPoint: .top, endPoint: .bottom)
                    YearHeatMap(map: map, reveal: shown ? 1 : 0)
                        .padding(.horizontal, 14)
                        .padding(.top, layout.top + 96)
                        .padding(.bottom, layout.bottom + (layout.live ? 96 : 130))
                        .animation(reduceMotion || !layout.live ? nil : .easeOut(duration: 2.6).delay(0.3), value: shown)
                        .accessibilityHidden(true)
                }
            } content: {
                YearKicker(text: String(localized: "Your turf"))
                    .yearRise(shown)
                Text("Where your miles happened")
                    .yearFont(30)
                    .foregroundColor(YearInk.cream)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                    .yearRise(shown, delay: 0.15)
                Spacer(minLength: 0)
                HStack(alignment: .top, spacing: 12) {
                    YearFact(value: YearFormat.whole(map.routes), label: String(localized: "Routes mapped"))
                    if map.places > 1 {
                        YearFact(value: YearFormat.whole(map.places), label: String(localized: "Different places"),
                                 tint: YearInk.gold)
                    }
                }
                .yearRise(shown, delay: layout.live ? 2.4 : 0)
                Text("Brighter where you went most.")
                    .yearFont(12, .heavy)
                    .foregroundColor(.white.opacity(0.5))
                    .padding(.top, 10)
                    .yearRise(shown, delay: layout.live ? 2.6 : 0)
            }
            .yearReveal(layout, $on)
        }
    }
}

// MARK: - 14 · Flamey

private struct YearFlameySlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @State private var hops = 0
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
                .offset(y: reduceMotion ? 0 : (hops % 2 == 1 ? -34 : 0))
                .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.45), value: hops)
                .scaleEffect(shown || reduceMotion ? 1 : 0.4)
                .opacity(shown ? 1 : 0)
                .animation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.55).delay(0.3), value: shown)
                .onTapGesture {
                    guard layout.live else { return }
                    MADHaptics.tap()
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

// MARK: - 16 · Summary

private struct YearSummarySlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var review: YearInReview { content.review }

    private var facts: [(String, String)] {
        var out: [(String, String)] = []
        if let miles = review.miles {
            out.append((YearFormat.distance(miles.total), YearFormat.unitWord.capitalized))
        }
        if let streak = review.streak, streak.days >= 3 {
            out.append((YearFormat.whole(streak.days), String(localized: "Longest streak")))
        }
        if let fastest = review.fastestMile, fastest.paceSeconds > 0 {
            out.append((YearFormat.clock(fastest.paceSeconds), String(localized: "Fastest mile")))
        }
        if let days = review.calendar?.activeDays, days > 0 {
            out.append((YearFormat.whole(days), String(localized: "Active days")))
        }
        if let medals = review.medals?.earned, medals > 0 {
            out.append((YearFormat.whole(medals), String(localized: "Medals")))
        }
        if let hypes = review.crew?.hypesSent, hypes > 0 {
            out.append((YearFormat.whole(hypes), String(localized: "Hypes sent")))
        }
        return Array(out.prefix(out.count >= 6 ? 6 : 4))
    }

    var body: some View {
        let persona = review.clock.map { YearPersona(server: $0.persona) }
        YearScaffold(layout: layout) {
            ZStack {
                YearDarkGround(glow: YearInk.red, center: UnitPoint(x: 0.78, y: 0.16), strength: 0.5)
                YearSunburstField(color: YearInk.red, opacity: 0.16, center: UnitPoint(x: 0.78, y: 0.16), live: layout.live)
            }
        } content: {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    YearKicker(text: String(localized: "My year in miles"))
                    Text(verbatim: "\(review.year)")
                        .yearFont(84)
                        .foregroundColor(YearInk.cream)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    if let persona {
                        HStack(spacing: 6) {
                            Image(systemName: persona.symbol)
                                .font(.system(size: 13, weight: .black))
                                .accessibilityHidden(true)
                            Text(persona.title)
                                .yearFont(15)
                        }
                        .foregroundColor(YearInk.ground)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(Capsule().fill(YearInk.gold))
                    }
                }
                Spacer(minLength: 0)
                ShareFlamey(size: 104, mood: .party, maxWidth: 140, maxHeight: 150)
            }
            .yearRise(shown)
            Spacer(minLength: 16)
            let columns = facts.count
            VStack(spacing: 18) {
                ForEach(0..<((columns + 1) / 2), id: \.self) { row in
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(0..<2, id: \.self) { col in
                            let index = row * 2 + col
                            if index < columns {
                                YearFact(value: facts[index].0, label: facts[index].1,
                                         tint: index == 0 ? YearInk.gold : YearInk.cream)
                                    .scaleEffect(1.25, anchor: .leading)
                                    .padding(.trailing, 20)
                            } else {
                                Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                            }
                        }
                    }
                    .yearRise(shown, delay: 0.3 + Double(row) * 0.15)
                }
            }
            Spacer(minLength: 16)
            if layout.live {
                Text("That was your year. Share it.")
                    .yearFont(20)
                    .foregroundColor(YearInk.cream)
                    .yearRise(shown, delay: 1.0)
            }
        }
        .yearReveal(layout, $on)
    }
}
