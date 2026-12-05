import SwiftUI
import UIKit

// Year in Miles: the slides built around one big move each (the opener, the
// guess, run vs walk, the longest day, the fastest mile, the type, the crew,
// the map, the closing sheet) and the collectible card made for posting.
// Same rules as every other slide: a 360pt poster, fixed type, nothing that
// awaits, and when baked (`!layout.live`) everything stands at its end state.

// MARK: - Pieces

extension YearFormat {
    /// A distance to one decimal in the display unit ("13.1").
    static func distance1(_ miles: Double) -> String {
        String(format: "%.1f", miles.inDisplayUnit)
    }

    /// "1h 58m" / "42m".
    static func duration(_ seconds: Double) -> String {
        let minutes = max(0, Int((seconds / 60).rounded()))
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}

/// A four-point sparkle. A `Shape`, so it bakes.
struct YearSparkle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let pinch = min(rect.width, rect.height) * 0.09
        path.move(to: CGPoint(x: c.x, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: c.y), control: CGPoint(x: c.x + pinch, y: c.y - pinch))
        path.addQuadCurve(to: CGPoint(x: c.x, y: rect.maxY), control: CGPoint(x: c.x + pinch, y: c.y + pinch))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: c.y), control: CGPoint(x: c.x - pinch, y: c.y + pinch))
        path.addQuadCurve(to: CGPoint(x: c.x, y: rect.minY), control: CGPoint(x: c.x - pinch, y: c.y - pinch))
        path.closeSubpath()
        return path
    }
}

/// A thin rule between rows.
private struct YearRule: View {
    var color: Color = Color.white.opacity(0.22)
    var body: some View {
        Rectangle().fill(color).frame(height: 1.5)
    }
}

/// The home-turf map: the street map (when there is one and it is wanted)
/// with a dot per ~110 m, red where it was mostly runs and blue where it was
/// mostly walks. `reveal` 0→1 lays the dots down hottest first.
struct YearMapView: View, Animatable {
    let render: YearMapRender
    var showsStreets = true
    var reveal: Double = 1
    var animatableData: Double {
        get { reveal }
        set { reveal = newValue }
    }

    var body: some View {
        ZStack {
            if showsStreets, let image = render.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                // Sink the streets a little so the dots carry the picture.
                Color.black.opacity(0.28)
            } else {
                Color.white.opacity(0.05)
            }
            Canvas { context, size in
                let dots = render.dots
                let count = Int((Double(dots.count) * reveal).rounded())
                let scale = size.width / YearMapRender.size.width
                let core = min(max(render.cellPoints * scale * 0.5, 1.7), 5.5)
                for dot in dots.prefix(count) {
                    let r = core * 2.3
                    let p = CGPoint(x: dot.x * size.width, y: dot.y * size.height)
                    context.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                                 with: .color((dot.run ? YearInk.red : YearInk.blue).opacity(0.10 + dot.heat * 0.14)))
                }
                for dot in dots.prefix(count).reversed() {
                    let p = CGPoint(x: dot.x * size.width, y: dot.y * size.height)
                    context.fill(Path(ellipseIn: CGRect(x: p.x - core, y: p.y - core, width: core * 2, height: core * 2)),
                                 with: .color((dot.run ? YearInk.red : YearInk.blue).opacity(0.7 + dot.heat * 0.3)))
                }
            }
        }
        .frame(width: YearMapRender.size.width, height: YearMapRender.size.height)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1.5)
        )
        .accessibilityHidden(true)
    }
}

// MARK: - 1 · Intro

struct YearIntroSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var digits: (String, String) {
        let year = String(content.review.year)
        guard year.count == 4 else { return (year, "") }
        return (String(year.prefix(2)), String(year.suffix(2)))
    }

    private var greeting: String {
        if let name = content.review.firstName?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
            return String(localized: "\(name), this was your year.")
        }
        return String(localized: "This was your year.")
    }

    var body: some View {
        let slide = shown || reduceMotion
        ZStack(alignment: .bottomTrailing) {
            YearColorGround()
            YearSunburstField(color: .white, opacity: 0.07, center: UnitPoint(x: 1.0, y: 1.0), live: layout.live)
            // In a frame as wide as his whole outfit (a companion, a cape
            // reach past his own square), so none of it leaves the card.
            ShareFlamey(size: 128, mood: .party, maxWidth: 190, maxHeight: 190)
                .frame(width: 190)
                .padding(.trailing, 14)
                .padding(.bottom, layout.bottom + 34)
                .yearRise(shown, delay: 0.75, from: 70)
            VStack(alignment: .leading, spacing: 0) {
                YearKicker(text: String(localized: "Mile A Day"), color: YearInk.cream.opacity(0.85))
                    .yearRise(shown)
                Spacer(minLength: 0)
                Text(verbatim: digits.0)
                    .yearFont(172)
                    .tracking(-5)
                    .foregroundColor(YearInk.cream)
                    .offset(x: slide ? 0 : -360)
                    .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.8).delay(0.1), value: shown)
                Text(verbatim: digits.1)
                    .yearFont(172)
                    .tracking(-5)
                    .foregroundColor(YearInk.ground)
                    .padding(.top, -58)
                    .offset(x: slide ? 0 : -360)
                    .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.8).delay(0.22), value: shown)
                Text("Year in Miles")
                    .yearFont(38)
                    .foregroundColor(YearInk.cream)
                    .padding(.top, -14)
                    .yearRise(shown, delay: 0.45)
                Text(greeting)
                    .yearFont(17, .heavy)
                    .foregroundColor(YearInk.cream.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 190, alignment: .leading)
                    .padding(.top, 8)
                    .yearRise(shown, delay: 0.6)
                Spacer(minLength: 0)
                if layout.live {
                    Text("Tap to begin")
                        .yearFont(13, .heavy)
                        .foregroundColor(YearInk.cream.opacity(0.7))
                        .yearRise(shown, delay: 1.1)
                }
            }
            .lineLimit(2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.top, layout.top)
            .padding(.bottom, layout.bottom)
        }
        .frame(width: 360, height: layout.height)
        .yearReveal(layout, $on)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 2 · Guess

struct YearGuessSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    let guess: Int?
    let onGuess: ((Int) -> Void)?
    @State private var on = false
    private var shown: Bool { !layout.live || on }

    private var total: Double { content.review.miles?.total ?? 0 }
    private var options: [Int] { YearSlide.guessOptions(total: total, year: content.review.year) }
    private var real: Int { YearSlide.closestGuess(total: total, year: content.review.year) }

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
                .yearFont(32)
                .foregroundColor(YearInk.cream)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
                .yearRise(shown, delay: 0.12)
            VStack(spacing: 10) {
                ForEach(Array(options.enumerated()), id: \.element) { index, option in
                    row(option)
                        .yearRise(shown, delay: 0.3 + Double(index) * 0.08)
                }
            }
            .padding(.top, 24)
            Spacer(minLength: 0)
            Text(guess == nil ? String(localized: "One of these is your real total.")
                 : guess == real ? String(localized: "You called it.") : String(localized: "So close."))
                .yearFont(13, .heavy)
                .foregroundColor(.white.opacity(0.6))
                .yearRise(shown, delay: 0.7)
        }
        .yearReveal(layout, $on)
    }

    private func row(_ option: Int) -> some View {
        // Once answered: the truth turns gold, a wrong pick dims.
        let answered = guess != nil
        let isReal = answered && option == real
        let isMiss = answered && option == guess && option != real
        return Button {
            guard guess == nil else { return }
            MADHaptics.action()
            onGuess?(option)
        } label: {
            HStack {
                Text(verbatim: "\(YearFormat.whole(option)) \(YearFormat.unitWord)")
                    .yearFont(22)
                Spacer()
                Image(systemName: isReal ? "checkmark.circle.fill" : isMiss ? "xmark.circle.fill" : "circle")
                    .font(.system(size: 22, weight: .bold))
                    .accessibilityHidden(true)
            }
            .foregroundColor(isReal ? YearInk.ground : YearInk.cream.opacity(answered && !isReal ? 0.45 : 1))
            .padding(.horizontal, 20)
            .frame(height: 58)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(isReal ? YearInk.gold : Color.white.opacity(0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 1.5)
            )
            .scaleEffect(isReal ? 1.03 : 1)
            .animation(.spring(response: 0.35, dampingFraction: 0.6), value: guess)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 4 · Run vs walk

struct YearSplitSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var ran: Double { content.review.miles?.ran ?? 0 }
    private var walked: Double { content.review.miles?.walked ?? 0 }
    private var share: Double { ran / max(ran + walked, 0.01) }
    /// The run's share of the poster, kept between 30% and 70% so both blocks
    /// can hold their number.
    private var runShare: CGFloat { min(max(CGFloat(share), 0.30), 0.70) }
    /// The line has been pushed from the middle to the year's real split.
    @State private var settled = false
    private var settledNow: Bool { !layout.live || settled }

    private var headline: String {
        if share >= 0.65 { return String(localized: "A runner at heart.") }
        if share <= 0.35 { return String(localized: "A walker through and through.") }
        return String(localized: "A little of both. Perfectly balanced.")
    }

    var body: some View {
        let height = layout.height
        // Two beats: the colours meet in the middle, then the year pushes the
        // line to where it really fell.
        let seam = settledNow ? runShare : 0.5
        let runHeight = height * seam
        let walkHeight = height - runHeight
        let closed = layout.live && !shown && !reduceMotion
        let push: Animation? = layout.live && !reduceMotion ? .spring(response: 0.75, dampingFraction: 0.58) : nil
        ZStack(alignment: .top) {
            YearInk.groundDeep
            VStack(spacing: 0) {
                ZStack(alignment: .bottomTrailing) {
                    YearInk.red
                    Image(systemName: "figure.run")
                        .font(.system(size: 170, weight: .black))
                        .foregroundColor(.white.opacity(0.13))
                        .offset(x: settledNow ? 14 : -330, y: 16)
                        .accessibilityHidden(true)
                }
                .frame(height: runHeight)
                .clipped()
                .offset(x: closed ? -360 : 0)
                ZStack(alignment: .topTrailing) {
                    YearInk.blue
                    Image(systemName: "figure.walk")
                        .font(.system(size: 170, weight: .black))
                        .foregroundColor(.white.opacity(0.13))
                        .offset(x: settledNow ? 14 : 330, y: 12)
                        .accessibilityHidden(true)
                }
                .frame(height: walkHeight)
                .clipped()
                .offset(x: closed ? 360 : 0)
            }
            .animation(layout.live && !reduceMotion ? .timingCurve(0.2, 0.9, 0.2, 1, duration: 0.6) : nil, value: shown)
            .animation(push, value: settledNow)
            // The line between them, and how the year split across it.
            Capsule()
                .fill(YearInk.cream)
                .frame(width: settledNow ? 360 : 0, height: 4)
                .offset(y: runHeight - 2)
                .opacity(shown ? 1 : 0)
                .animation(push, value: settledNow)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                block(label: String(localized: "Ran"), miles: ran, count: content.review.miles?.runs ?? 0,
                      noun: String(localized: "runs"), symbol: "figure.run",
                      percent: share, delay: 0.7)
                    .frame(height: runHeight - layout.top - 14, alignment: .bottomLeading)
                block(label: String(localized: "Walked"), miles: walked, count: content.review.miles?.walks ?? 0,
                      noun: String(localized: "walks"), symbol: "figure.walk",
                      percent: 1 - share, delay: 0.85)
                    .padding(.top, 36)
                Spacer(minLength: 0)
                Text(headline)
                    .yearFont(22)
                    .foregroundColor(YearInk.cream)
                    .fixedSize(horizontal: false, vertical: true)
                    .yearRise(shown, delay: layout.live ? 1.9 : 0)
                if !layout.live { ShareLockup() }
            }
            .padding(.horizontal, 28)
            .padding(.top, layout.top)
            .padding(.bottom, layout.bottom)
            .animation(push, value: settledNow)
        }
        .frame(width: 360, height: height)
        .clipped()
        .yearReveal(layout, $on)
        .onChange(of: on) { _, isOn in
            guard isOn else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0 : 0.65)) {
                if !reduceMotion { MADHaptics.tap() }
                settled = true
            }
        }
    }

    private func block(label: String, miles: Double, count: Int, noun: String, symbol: String,
                       percent: Double, delay: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .black))
                    .accessibilityHidden(true)
                YearKicker(text: label, color: YearInk.cream.opacity(0.9))
            }
            .foregroundColor(YearInk.cream.opacity(0.9))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                YearCount(value: settledNow ? Double(YearFormat.displayUnits(miles)) : 0)
                    .yearFont(82)
                    .foregroundColor(YearInk.cream)
                    .animation(reduceMotion || !layout.live ? nil : .easeOut(duration: 1.1), value: settledNow)
                Text(verbatim: YearFormat.unitWord.uppercased())
                    .yearFont(18)
                    .tracking(2)
                    .foregroundColor(YearInk.ground.opacity(0.8))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            Text(verbatim: "\(YearFormat.whole(count)) \(noun) · \(YearFormat.percent(percent))")
                .yearFont(15, .heavy)
                .foregroundColor(YearInk.cream.opacity(0.85))
        }
        .yearRise(shown, delay: layout.live ? delay : 0)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Longest outing, biggest day

struct YearLongestSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var longest: YearInReview.LongestWorkout? { content.review.miles?.longestWorkout }
    private var biggest: YearInReview.DayMiles? { content.review.miles?.biggestDay }

    private var longestLabel: String {
        longest?.workoutType == "running" ? String(localized: "Longest run") : String(localized: "Longest walk")
    }

    /// The biggest day was that one outing and nothing else.
    private var sameThing: Bool {
        guard let longest, let biggest else { return false }
        return longest.date == biggest.date && abs(longest.miles - biggest.miles) < 0.05
    }

    var body: some View {
        let slide = shown || reduceMotion
        YearScaffold(layout: layout) {
            ZStack {
                YearDarkGround(glow: YearInk.orange, center: UnitPoint(x: 0.9, y: 0.3), strength: 0.42)
                YearSunburstField(color: YearInk.orange, opacity: 0.08, center: UnitPoint(x: 0.9, y: 0.3), live: layout.live)
            }
        } content: {
            YearKicker(text: String(localized: "Going the distance"))
                .yearRise(shown)
            Spacer(minLength: 0)
            if let longest, longest.miles >= 1 {
                figure(label: longestLabel, miles: longest.miles, tint: YearInk.cream,
                       detail: YearFormat.day(longest.date), chips: longestChips(longest), delay: 0.5)
                    .offset(x: slide ? 0 : -360)
                    .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.82).delay(0.15), value: shown)
            }
            if let biggest, biggest.miles >= 1 {
                YearRule()
                    .padding(.vertical, 22)
                    .yearRise(shown, delay: 0.4)
                figure(label: String(localized: "Biggest day"), miles: biggest.miles, tint: YearInk.gold,
                       detail: sameThing ? String(localized: "All in one go.") : YearFormat.day(biggest.date),
                       chips: sameThing ? [] : dayChips(biggest), delay: 0.8)
                    .offset(x: slide ? 0 : 360)
                    .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.82).delay(0.45), value: shown)
            }
            Spacer(minLength: 0)
            if let line = YearFormat.comparison(miles: max(longest?.miles ?? 0, biggest?.miles ?? 0)) {
                Text(line)
                    .yearFont(19)
                    .foregroundColor(YearInk.cream)
                    .fixedSize(horizontal: false, vertical: true)
                    .yearRise(shown, delay: layout.live ? 1.0 : 0)
            }
        }
        .yearReveal(layout, $on)
    }

    private func longestChips(_ w: YearInReview.LongestWorkout) -> [(String, String)] {
        var out: [(String, String)] = []
        if w.durationSeconds > 0 {
            out.append(("clock.fill", YearFormat.duration(w.durationSeconds)))
            let units = w.miles.inDisplayUnit
            if units > 0.1 {
                out.append(("speedometer", "\(YearFormat.clock(w.durationSeconds / units)) /\(DistanceUnits.current.abbreviation)"))
            }
        }
        if w.calories >= 1 { out.append(("flame.fill", String(localized: "\(YearFormat.whole(Int(w.calories.rounded()))) cal"))) }
        return out
    }

    private func dayChips(_ day: YearInReview.DayMiles) -> [(String, String)] {
        var out: [(String, String)] = []
        if day.workouts > 1 {
            out.append(("square.stack.3d.up.fill", String(localized: "\(YearFormat.whole(day.workouts)) workouts")))
        }
        if day.durationSeconds > 0 { out.append(("clock.fill", YearFormat.duration(day.durationSeconds))) }
        if day.ran >= 0.1, day.walked >= 0.1 {
            out.append(("figure.run", YearFormat.distance1(day.ran)))
            out.append(("figure.walk", YearFormat.distance1(day.walked)))
        }
        return out
    }

    private func figure(label: String, miles: Double, tint: Color, detail: String,
                        chips: [(String, String)], delay: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            YearKicker(text: label, color: .white.opacity(0.65))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(YearFormat.distance1(miles))
                    .yearFont(88)
                    .foregroundColor(tint)
                Text(verbatim: YearFormat.unitWord.uppercased())
                    .yearFont(18)
                    .tracking(2)
                    .foregroundColor(.white.opacity(0.6))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            Text(detail)
                .yearFont(16, .heavy)
                .foregroundColor(.white.opacity(0.7))
                .lineLimit(1)
            if !chips.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(chips.enumerated()), id: \.offset) { i, chip in
                        HStack(spacing: 5) {
                            Image(systemName: chip.0)
                                .font(.system(size: 10.5, weight: .black))
                                .foregroundColor(tint)
                                .accessibilityHidden(true)
                            Text(verbatim: chip.1)
                                .yearFont(12.5, .heavy)
                                .foregroundColor(YearInk.cream)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 27)
                        .background(Capsule().fill(Color.white.opacity(0.1)))
                        .scaleEffect(shown || reduceMotion ? 1 : 0.5)
                        .opacity(shown ? 1 : 0)
                        .animation(reduceMotion || !layout.live ? nil : .spring(response: 0.45, dampingFraction: 0.6)
                            .delay(delay + Double(i) * 0.09), value: shown)
                    }
                }
                .padding(.top, 9)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 7 · Fastest mile

struct YearFastestSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    /// The month being looked at (0…11); nil = the year's best.
    @State private var picked: Int?
    @Environment(\.yearInteract) private var interact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var fastest: YearInReview.FastestMile? { content.review.fastestMile }
    private var paces: [Double?] { fastest?.byMonth ?? [] }
    private var best: Double { fastest?.paceSeconds ?? 0 }

    private func pace(_ month: Int) -> Double? {
        month >= 0 && month < paces.count ? paces[month] : nil
    }

    private var bestMonth: Int? {
        var out: Int?
        for month in 0..<12 {
            guard let p = pace(month) else { continue }
            if out == nil || p < (pace(out ?? 0) ?? .infinity) { out = month }
        }
        return out
    }

    private var shownPace: Double {
        if let picked, let p = pace(picked) { return p }
        return best
    }

    private var caption: String {
        if let picked { return String(localized: "Best mile in \(YearFormat.monthName(picked + 1))") }
        if let fastest { return YearFormat.day(fastest.date) }
        return ""
    }

    private var note: String? {
        if let picked, let p = pace(picked) {
            let gap = Int((p - best).rounded())
            if gap <= 0 { return String(localized: "Your fastest of the year.") }
            return String(localized: "\(YearFormat.clock(Double(gap))) off your best.")
        }
        guard let fastest, let first = fastest.firstMonth else { return nil }
        let gain = Int((first.paceSeconds - fastest.paceSeconds).rounded())
        guard gain >= 3 else { return nil }
        return String(localized: "\(gain) seconds faster than your best in \(YearFormat.monthName(first.month)).")
    }

    var body: some View {
        let slide = shown || reduceMotion
        YearScaffold(layout: layout) {
            ZStack {
                YearDarkGround(glow: YearInk.blue, center: UnitPoint(x: 0.85, y: 0.25), strength: 0.4)
                // Speed lines: the one slide that leans.
                VStack(spacing: 26) {
                    ForEach(0..<9, id: \.self) { i in
                        Capsule()
                            .fill(Color.white.opacity(0.05))
                            .frame(width: CGFloat(120 + (i * 53) % 190), height: 5)
                            .offset(x: slide ? CGFloat((i * 37) % 120) - 40 : -360)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.7).delay(Double(i) * 0.05), value: shown)
                    }
                }
                .rotationEffect(.degrees(-12))
            }
        } content: {
            YearKicker(text: String(localized: "Your fastest mile"), color: YearInk.blue)
                .yearRise(shown)
            Spacer(minLength: 0)
            Text(YearFormat.clock(shownPace))
                .yearFont(128)
                .italic()
                .monospacedDigit()
                .foregroundColor(picked == nil || picked == bestMonth ? YearInk.cream : YearInk.cream.opacity(0.92))
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.8), value: picked)
                .offset(x: slide ? 0 : 340)
                .animation(reduceMotion ? nil : .spring(response: 0.55, dampingFraction: 0.72).delay(0.2), value: shown)
            Text(caption)
                .yearFont(18, .heavy)
                .foregroundColor(.white.opacity(0.65))
                .lineLimit(1)
                .yearRise(shown, delay: 0.6)
            Text(note ?? " ")
                .yearFont(21)
                .foregroundColor(YearInk.cream)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .frame(height: 56, alignment: .topLeading)
                .padding(.top, 16)
                .yearRise(shown, delay: 0.9)
            Spacer(minLength: 0)
            months
                .yearRise(shown, delay: 1.1)
        }
        .yearReveal(layout, $on)
    }

    /// Best mile each month: a taller bar is a FASTER month. In the story the
    /// bars are a scrubber: touch or drag across them to read each month.
    @ViewBuilder
    private var months: some View {
        let known = paces.compactMap { $0 }
        if known.count >= 2, let slow = known.max(), let fast = known.min() {
            let span = max(slow - fast, 1)
            let chosen = picked ?? bestMonth
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { geo in
                    HStack(alignment: .bottom, spacing: 5) {
                        ForEach(0..<12, id: \.self) { month in
                            let p = pace(month)
                            let height: CGFloat = p.map { 22 + CGFloat((slow - $0) / span) * 74 } ?? 5
                            VStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(barColor(month: month, pace: p, fast: fast, chosen: chosen))
                                    .frame(height: shown || reduceMotion ? height : 5)
                                    .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.7)
                                        .delay(1.1 + Double(month) * 0.04), value: shown)
                                Text(String(YearFormat.monthName(month + 1).prefix(1)))
                                    .yearFont(10.5, .heavy)
                                    .foregroundColor(.white.opacity(month == chosen ? 1 : 0.5))
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let month = min(11, max(0, Int(value.location.x / max(geo.size.width, 1) * 12)))
                                guard pace(month) != nil, month != picked else { return }
                                interact()
                                MADHaptics.tap()
                                picked = month
                            },
                        including: layout.live ? .all : .none
                    )
                }
                .frame(height: 116)
                Text(layout.live ? "Touch a month to see its best mile" : "Best mile, month by month")
                    .yearFont(10.5, .heavy)
                    .tracking(1.4)
                    .textCase(.uppercase)
                    .foregroundColor(.white.opacity(0.6))
            }
            .accessibilityHidden(true)
        }
    }

    private func barColor(month: Int, pace: Double?, fast: Double, chosen: Int?) -> Color {
        guard let pace else { return YearInk.blue.opacity(0.2) }
        if month == chosen { return pace == fast ? YearInk.gold : YearInk.cream }
        return pace == fast ? YearInk.gold.opacity(0.75) : YearInk.blue.opacity(0.8)
    }
}

// MARK: - 8 · Your type

struct YearPersonaSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    /// The hour being looked at (story only); nil = the peak.
    @State private var picked: Int?
    @Environment(\.yearInteract) private var interact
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
        let hours = clock?.hours ?? []
        let peak = clock?.peakHour ?? 0
        let top = CGFloat(max(hours.max() ?? 1, 1))
        YearScaffold(layout: layout) {
            ZStack(alignment: .topTrailing) {
                YearColorGround(top: ground.0, bottom: ground.1)
                // The type's mark, huge and faint, turning in behind the words.
                Image(systemName: persona.symbol)
                    .font(.system(size: 230, weight: .black))
                    .foregroundColor(.white.opacity(0.13))
                    .rotationEffect(.degrees(shown || reduceMotion ? -12 : -70))
                    .offset(x: 70, y: layout.top + 10)
                    .animation(reduceMotion ? nil : .spring(response: 0.9, dampingFraction: 0.7).delay(0.1), value: shown)
                    .accessibilityHidden(true)
            }
        } content: {
            YearKicker(text: String(localized: "Your type this year"), color: YearInk.cream.opacity(0.85))
                .yearRise(shown)
            Spacer(minLength: 0)
            Text(persona.title)
                .yearFont(62)
                .foregroundColor(YearInk.cream)
                .lineLimit(2)
                .minimumScaleFactor(0.5)
                .fixedSize(horizontal: false, vertical: true)
                .yearRise(shown, delay: 0.25, from: 40)
            Text(persona.line)
                .yearFont(19, .heavy)
                .foregroundColor(YearInk.cream.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
                .yearRise(shown, delay: 0.45)
            Spacer(minLength: 0)
            // The day, midnight to midnight: when the year's workouts began.
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(0..<24, id: \.self) { hour in
                        let count = hour < hours.count ? CGFloat(hours[hour]) : 0
                        Capsule()
                            .fill(hour == (picked ?? peak)
                                  ? YearInk.gold
                                  : YearInk.cream.opacity(count > 0 ? (picked == nil ? 0.9 : 0.6) : 0.25))
                            .frame(height: shown || reduceMotion ? 6 + (count / top) * 104 : 6)
                            .frame(maxWidth: .infinity)
                            .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.72)
                                .delay(0.6 + Double(hour) * 0.03), value: shown)
                    }
                }
                .frame(height: 110, alignment: .bottom)
                .contentShape(Rectangle())
                .overlay {
                    // The day is a scrubber: drag across it to read each hour.
                    GeometryReader { geo in
                        Color.clear
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        let hour = min(23, max(0, Int(value.location.x / max(geo.size.width, 1) * 24)))
                                        guard hour != picked else { return }
                                        interact()
                                        MADHaptics.tap()
                                        picked = hour
                                    },
                                including: layout.live ? .all : .none
                            )
                    }
                }
                HStack(spacing: 0) {
                    ForEach([0, 6, 12, 18], id: \.self) { hour in
                        Text(YearFormat.hour(hour))
                            .yearFont(10.5, .heavy)
                            .foregroundColor(YearInk.cream.opacity(0.7))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .accessibilityHidden(true)
            if let clock, clock.workouts > 0 {
                Text(pickedLine(hours) ?? String(localized: "Most often around \(YearFormat.hour(clock.peakHour))"))
                    .yearFont(15, .heavy)
                    .foregroundColor(YearInk.cream)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: picked)
                    .padding(.top, 14)
                    .yearRise(shown, delay: layout.live ? 1.5 : 0)
            }
        }
        .yearReveal(layout, $on)
        .accessibilityElement(children: .combine)
    }

    private func pickedLine(_ hours: [Int]) -> String? {
        guard let picked else { return nil }
        let count = picked < hours.count ? hours[picked] : 0
        if count == 0 { return String(localized: "\(YearFormat.hour(picked)): never once.") }
        return String(localized: "\(YearFormat.hour(picked)): started \(YearFormat.whole(count)) times")
    }
}

// MARK: - 10 · Crew

struct YearCrewSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    /// The face last tapped (story only): it hops.
    @State private var poked: String?
    @Environment(\.yearInteract) private var interact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var crew: YearInReview.Crew? { content.review.crew }

    var body: some View {
        let sent = crew?.hypesSent ?? 0
        let received = crew?.hypesReceived ?? 0
        let hyped = Array((crew?.hyped ?? []).prefix(3))
        let fans = Array((crew?.fans ?? []).filter { $0.count >= 2 }.prefix(3))
        YearScaffold(layout: layout) {
            ZStack {
                YearDarkGround(glow: YearInk.orange, center: UnitPoint(x: 0.1, y: 0.05), strength: 0.45)
                // Hypes going up, like the ones on the feed.
                ForEach(0..<7, id: \.self) { i in
                    Image(systemName: "flame.fill")
                        .font(.system(size: CGFloat(18 + (i * 11) % 26), weight: .black))
                        .foregroundColor((i % 2 == 0 ? YearInk.orange : YearInk.red).opacity(0.22))
                        .position(x: CGFloat(34 + (i * 97) % 300),
                                  y: shown || reduceMotion ? CGFloat(70 + (i * 61) % 190) : layout.height + 40)
                        .animation(reduceMotion || !layout.live ? nil : .easeOut(duration: 1.6).delay(Double(i) * 0.12), value: shown)
                }
                .accessibilityHidden(true)
            }
        } content: {
            YearKicker(text: String(localized: "You hyped your crew"))
                .yearRise(shown)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                YearCount(value: shown ? Double(sent) : 0)
                    .yearFont(96)
                    .foregroundColor(YearInk.cream)
                    .animation(reduceMotion || !layout.live ? nil : .easeOut(duration: 1.4), value: shown)
                Text("times")
                    .yearFont(24)
                    .foregroundColor(.white.opacity(0.6))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            if sent + received > 0 {
                balance(sent: sent, received: received)
                    .padding(.top, 4)
                    .yearRise(shown, delay: layout.live ? 0.9 : 0)
            }
            Spacer(minLength: 12)
            HStack(alignment: .top, spacing: 10) {
                if !hyped.isEmpty {
                    column(title: String(localized: "You hyped most"), people: hyped, tint: YearInk.orange, delay: 1.1)
                }
                if !fans.isEmpty {
                    column(title: String(localized: "Your biggest fans"), people: fans, tint: YearInk.gold, delay: 1.3)
                }
            }
            Spacer(minLength: 12)
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(facts.prefix(3).enumerated()), id: \.offset) { _, fact in
                    YearFact(value: fact.0, label: fact.1, tint: fact.2)
                }
            }
            .yearRise(shown, delay: layout.live ? 1.9 : 0)
        }
        .yearReveal(layout, $on)
    }

    /// The small numbers under the faces: the first three that have one.
    private var facts: [(String, String, Color)] {
        var out: [(String, String, Color)] = []
        if let people = crew?.peopleHyped, people > 1 {
            out.append((YearFormat.whole(people), String(localized: "People hyped"), YearInk.cream))
        }
        if let day = crew?.biggestDay, day.count >= 3 {
            out.append((YearFormat.whole(day.count), String(localized: "Hypes on \(YearFormat.day(day.date))"), YearInk.orange))
        }
        if let made = crew?.friendsMade, made > 0 {
            out.append((YearFormat.whole(made), String(localized: "New friends"), YearInk.cream))
        }
        if let brought = crew?.broughtInAllTime, brought > 0 {
            out.append((YearFormat.whole(brought), String(localized: "People you brought in"), YearInk.gold))
        }
        if let hypers = crew?.peopleWhoHyped, hypers > 1 {
            out.append((YearFormat.whole(hypers), String(localized: "People hyped you"), YearInk.cream))
        }
        return out
    }

    /// Given against received, as one bar.
    private func balance(sent: Int, received: Int) -> some View {
        let share = CGFloat(sent) / CGFloat(max(sent + received, 1))
        return VStack(spacing: 7) {
            GeometryReader { geo in
                HStack(spacing: 3) {
                    Capsule().fill(YearInk.orange)
                        .frame(width: max(10, (geo.size.width - 3) * (shown || reduceMotion ? share : 0.5)))
                    Capsule().fill(YearInk.cream)
                }
                .animation(reduceMotion || !layout.live ? nil : .spring(response: 0.8, dampingFraction: 0.8).delay(1.0), value: shown)
            }
            .frame(height: 12)
            HStack {
                Text("\(YearFormat.whole(sent)) given")
                    .foregroundColor(YearInk.orange)
                Spacer(minLength: 8)
                Text("\(YearFormat.whole(received)) received")
                    .foregroundColor(YearInk.cream)
            }
            .yearFont(13, .heavy)
            .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    /// A podium of faces: the first one large, the next two beside their counts.
    private func column(title: String, people: [YearInReview.Person], tint: Color, delay: Double) -> some View {
        VStack(spacing: 0) {
            YearKicker(text: title, color: tint)
            if let first = people.first {
                face(first, size: 76, ring: tint, delay: delay)
                    .padding(.top, 12)
                Text(first.displayName)
                    .yearFont(18)
                    .foregroundColor(YearInk.cream)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.top, 8)
                Text(verbatim: "× \(YearFormat.whole(first.count))")
                    .yearFont(13, .heavy)
                    .foregroundColor(tint)
            }
            ForEach(Array(people.dropFirst().enumerated()), id: \.element.userId) { i, person in
                HStack(spacing: 8) {
                    face(person, size: 34, ring: YearInk.cream.opacity(0.7), delay: delay + 0.15 * Double(i + 1))
                    Text(person.displayName)
                        .yearFont(13.5, .heavy)
                        .foregroundColor(YearInk.cream)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Spacer(minLength: 2)
                    Text(verbatim: "× \(YearFormat.whole(person.count))")
                        .yearFont(12.5, .heavy)
                        .foregroundColor(.white.opacity(0.65))
                        .fixedSize()
                }
                .padding(.top, i == 0 ? 12 : 8)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.white.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1.5))
        .yearRise(shown, delay: layout.live ? delay - 0.1 : 0, from: 30)
        .accessibilityElement(children: .combine)
    }

    private func face(_ person: YearInReview.Person, size: CGFloat, ring: Color, delay: Double) -> some View {
        YearAvatar(image: content.avatars[person.userId], name: person.displayName, size: size, ring: ring)
            .scaleEffect(shown || reduceMotion ? 1 : 0.4)
            .animation(reduceMotion ? nil : .spring(response: 0.55, dampingFraction: 0.6).delay(delay), value: shown)
            .offset(y: poked == person.userId + "\(size)" ? -10 : 0)
            .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.35), value: poked)
            .onTapGesture {
                guard layout.live else { return }
                interact()
                MADHaptics.tap()
                let key = person.userId + "\(size)"
                poked = key
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { if poked == key { poked = nil } }
            }
    }
}

// MARK: - Ghost races

struct YearGhostSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    /// Taps (story only): each one re-runs the race.
    @State private var races = 0
    @Environment(\.yearInteract) private var interact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var ghost: YearInReview.Ghost? { content.review.ghost }

    private var margin: String {
        let seconds = ghost?.bestMarginSeconds ?? 0
        return seconds >= 60 ? YearFormat.clock(seconds) : String(localized: "\(Int(seconds.rounded())) sec")
    }

    var body: some View {
        let wins = ghost?.wins ?? 0
        // Off the line together; you finish clear of it.
        let finished = (shown || reduceMotion) && races % 2 == 0
        YearScaffold(layout: layout) {
            YearColorGround(top: Color(red: 0.16, green: 0.14, blue: 0.3), bottom: Color(red: 0.05, green: 0.04, blue: 0.12))
        } content: {
            YearKicker(text: String(localized: "Ghost races"), color: YearInk.blue)
                .yearRise(shown)
            Text(wins == 1 ? "You outran your ghost." : "You outran your ghost \(wins) times.")
                .yearFont(34)
                .foregroundColor(YearInk.cream)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
                .yearRise(shown, delay: 0.15)
            Spacer(minLength: 0)
            ZStack(alignment: .bottomLeading) {
                Capsule().fill(Color.white.opacity(0.14)).frame(height: 4)
                // The ghost: you, a little behind and see-through.
                Image(systemName: "figure.run")
                    .font(.system(size: 92, weight: .black))
                    .foregroundColor(YearInk.cream.opacity(0.28))
                    .offset(x: finished ? 70 : -110, y: -8)
                    .animation(reduceMotion || !layout.live ? nil : .easeOut(duration: 1.5).delay(0.35), value: finished)
                Image(systemName: "figure.run")
                    .font(.system(size: 92, weight: .black))
                    .foregroundColor(YearInk.gold)
                    .offset(x: finished ? 196 : -110, y: -8)
                    .animation(reduceMotion || !layout.live ? nil : .spring(response: 1.1, dampingFraction: 0.78).delay(0.35), value: finished)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 116)
            .contentShape(Rectangle())
            .onTapGesture {
                guard layout.live, !reduceMotion else { return }
                MADHaptics.tap()
                interact()
                races += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { races += 1 }
            }
            .accessibilityHidden(true)
            if layout.live {
                Text("Tap to race it again.")
                    .yearFont(12, .heavy)
                    .foregroundColor(.white.opacity(0.5))
                    .padding(.top, 8)
                    .yearRise(shown, delay: 1.9)
            }
            Spacer(minLength: 0)
            HStack(alignment: .top, spacing: 12) {
                YearFact(value: margin, label: String(localized: "Biggest win"), tint: YearInk.gold)
                if let ghost, !ghost.bestDate.isEmpty {
                    YearFact(value: YearFormat.day(ghost.bestDate), label: String(localized: "On"))
                }
                if let ghost, ghost.friendWins > 0 {
                    YearFact(value: YearFormat.whole(ghost.friendWins), label: String(localized: "Friends' ghosts beaten"))
                }
            }
            .yearRise(shown, delay: layout.live ? 1.6 : 0)
        }
        .yearReveal(layout, $on)
    }
}

// MARK: - 13 · The map

struct YearMapSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    var body: some View {
        if let render = content.map, let map = content.review.map {
            let known = map.runRoutes + map.walkRoutes > 0
            YearScaffold(layout: layout) {
                YearDarkGround(glow: YearInk.blue, center: UnitPoint(x: 0.5, y: 0.5), strength: 0.22)
            } content: {
                YearKicker(text: String(localized: "Your turf"))
                    .yearRise(shown)
                Text("Where your miles happened")
                    .yearFont(26)
                    .foregroundColor(YearInk.cream)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.top, 4)
                    .yearRise(shown, delay: 0.12)
                Spacer(minLength: 10)
                // The street map is on the shared card too: it is the home-turf
                // window at city scale, never a single route.
                YearMapView(render: render, showsStreets: true, reveal: shown ? 1 : 0)
                    .animation(reduceMotion || !layout.live ? nil : .easeOut(duration: 2.4).delay(0.4), value: shown)
                    .scaleEffect(shown || reduceMotion ? 1 : 0.94)
                    .opacity(shown ? 1 : 0)
                    .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.85).delay(0.2), value: shown)
                Spacer(minLength: 10)
                HStack(spacing: 16) {
                    if known {
                        key(color: YearInk.red, text: String(localized: "\(YearFormat.whole(map.runRoutes)) runs"))
                        key(color: YearInk.blue, text: String(localized: "\(YearFormat.whole(map.walkRoutes)) walks"))
                    } else {
                        key(color: YearInk.red, text: String(localized: "\(YearFormat.whole(map.routes)) routes"))
                    }
                    Spacer(minLength: 0)
                    if map.places > 1 {
                        Text("\(YearFormat.whole(map.places)) places")
                            .yearFont(14, .heavy)
                            .foregroundColor(YearInk.gold)
                            .lineLimit(1)
                    }
                }
                .yearRise(shown, delay: layout.live ? 2.2 : 0)
            }
            .yearReveal(layout, $on)
        }
    }

    private func key(color: Color, text: String) -> some View {
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 11, height: 11)
            Text(text)
                .yearFont(14, .heavy)
                .foregroundColor(YearInk.cream)
                .lineLimit(1)
        }
    }
}

// MARK: - 16 · The closing sheet

struct YearSummarySlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var review: YearInReview { content.review }

    /// Everything but the miles (they are the headline), best first.
    private var facts: [(String, String)] {
        var out: [(String, String)] = []
        if let streak = review.streak, streak.days >= 3 {
            out.append((YearFormat.whole(streak.days), String(localized: "Longest streak")))
        }
        if let days = review.calendar?.activeDays, days > 0 {
            out.append((YearFormat.whole(days), String(localized: "Active days")))
        }
        if let fastest = review.fastestMile, fastest.paceSeconds > 0 {
            out.append((YearFormat.clock(fastest.paceSeconds), String(localized: "Fastest mile")))
        }
        if let medals = review.medals?.earned, medals > 0 {
            out.append((YearFormat.whole(medals), String(localized: "Medals")))
        }
        if let buddy = review.buddy?.total, buddy > 0 {
            out.append((YearFormat.whole(buddy), String(localized: "Buddy sessions")))
        }
        if let hypes = review.crew?.hypesSent, hypes > 0 {
            out.append((YearFormat.whole(hypes), String(localized: "Hypes sent")))
        }
        // An even grid: four, or six when the year earned them.
        return Array(out.prefix(out.count >= 6 ? 6 : out.count >= 4 ? 4 : 2))
    }

    var body: some View {
        let persona = review.clock.map { YearPersona(server: $0.persona) }
        let rows = (facts.count + 1) / 2
        YearScaffold(layout: layout) {
            ZStack {
                YearColorGround()
                YearSunburstField(color: .white, opacity: 0.06, center: UnitPoint(x: 1.0, y: 0.0), live: layout.live)
            }
        } content: {
            HStack(alignment: .firstTextBaseline) {
                YearKicker(text: String(localized: "My year in miles"), color: YearInk.cream.opacity(0.9))
                Spacer(minLength: 8)
                Text(verbatim: "\(review.year)")
                    .yearFont(15)
                    .tracking(1.5)
                    .foregroundColor(YearInk.cream)
            }
            .yearRise(shown)
            Spacer(minLength: 0)
            YearCount(value: shown ? Double(YearFormat.displayUnits(review.miles?.total ?? 0)) : 0)
                .yearFont(118)
                .foregroundColor(YearInk.cream)
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .animation(reduceMotion || !layout.live ? nil : .easeOut(duration: 1.2), value: shown)
            Text(verbatim: YearFormat.unitWord.uppercased())
                .yearFont(26)
                .tracking(3)
                .foregroundColor(YearInk.ground.opacity(0.85))
                .padding(.top, -12)
            Spacer(minLength: 0)
            VStack(spacing: 0) {
                ForEach(0..<rows, id: \.self) { row in
                    YearRule(color: YearInk.cream.opacity(0.3))
                    HStack(alignment: .top, spacing: 12) {
                        cell(row * 2)
                        cell(row * 2 + 1)
                    }
                    .padding(.vertical, 13)
                    .yearRise(shown, delay: layout.live ? 0.5 + Double(row) * 0.14 : 0)
                }
                YearRule(color: YearInk.cream.opacity(0.3))
            }
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: 10) {
                if let persona {
                    HStack(spacing: 6) {
                        Image(systemName: persona.symbol)
                            .font(.system(size: 13, weight: .black))
                            .accessibilityHidden(true)
                        Text(persona.title)
                            .yearFont(15)
                            .lineLimit(1)
                    }
                    .foregroundColor(YearInk.red)
                    .padding(.horizontal, 13)
                    .frame(height: 32)
                    .background(Capsule().fill(YearInk.cream))
                }
                Spacer(minLength: 0)
                if layout.live {
                    Text("That was your year.")
                        .yearFont(14, .heavy)
                        .foregroundColor(YearInk.cream.opacity(0.85))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .yearRise(shown, delay: layout.live ? 1.1 : 0)
        }
        .yearReveal(layout, $on)
    }

    @ViewBuilder
    private func cell(_ index: Int) -> some View {
        if index < facts.count {
            VStack(alignment: .leading, spacing: 2) {
                Text(facts[index].0)
                    .yearFont(34)
                    .foregroundColor(YearInk.cream)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text(facts[index].1.uppercased())
                    .yearFont(10.5, .heavy)
                    .tracking(1.4)
                    .foregroundColor(YearInk.cream.opacity(0.75))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
        }
    }
}

// MARK: - The collectible card

/// The one made to be posted: the year as a card you would keep. A portrait,
/// a name, two numbers, and the year down the spine. Never a slide of the
/// story; it is the first card the Share Studio offers.
struct YearCollectibleSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    /// A finger on the card tilts it; a tap spins it (story only).
    @State private var tilt: CGSize = .zero
    @State private var spins = 0.0
    @Environment(\.yearInteract) private var interact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }

    private var review: YearInReview { content.review }

    private var name: String {
        if let name = review.firstName?.trimmingCharacters(in: .whitespaces), !name.isEmpty { return name }
        return String(localized: "My year")
    }

    private var tag: String {
        review.clock.map { YearPersona(server: $0.persona).title } ?? String(localized: "Year in Miles")
    }

    /// Sparkles, fixed: (x, y, size, gold?) on the 360-wide poster.
    private static let sparkles: [(CGFloat, CGFloat, CGFloat, Bool)] = [
        (46, 118, 30, true), (316, 96, 54, false), (30, 330, 44, false),
        (334, 356, 22, true), (300, 548, 50, true), (58, 560, 24, false), (182, 70, 16, false),
    ]

    var body: some View {
        ZStack {
            YearDarkGround(glow: YearInk.redDeep, center: UnitPoint(x: 0.5, y: 0.46), strength: 0.6)
            VStack(spacing: 0) {
                Text(tag)
                    .yearFont(24)
                    .italic()
                    .foregroundColor(YearInk.gold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .yearRise(shown, delay: layout.live ? 0.9 : 0)
                Spacer(minLength: 12)
                card
                    // Dealt onto the table: it turns over as it lands, then
                    // follows a finger like something you can hold.
                    .rotation3DEffect(.degrees((shown || reduceMotion ? 0 : -180) + spins + Double(tilt.width / 5)),
                                      axis: (x: 0, y: 1, z: 0), perspective: 0.5)
                    .rotation3DEffect(.degrees(Double(-tilt.height / 6)), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
                    .scaleEffect(shown || reduceMotion ? 1 : 0.5)
                    .opacity(shown ? 1 : 0)
                    .animation(reduceMotion ? nil : .spring(response: 0.9, dampingFraction: 0.68).delay(0.15), value: shown)
                    .gesture(
                        DragGesture(minimumDistance: 8)
                            .onChanged {
                                interact()
                                tilt = CGSize(width: max(-90, min(90, $0.translation.width)),
                                              height: max(-90, min(90, $0.translation.height)))
                            }
                            .onEnded { _ in withAnimation(.spring(response: 0.5, dampingFraction: 0.5)) { tilt = .zero } },
                        including: layout.live && !reduceMotion ? .all : .none
                    )
                    .onTapGesture {
                        guard layout.live, !reduceMotion else { return }
                        interact()
                        MADHaptics.tap()
                        withAnimation(.spring(response: 0.8, dampingFraction: 0.7)) { spins += 360 }
                    }
                Spacer(minLength: 12)
                if !layout.live { ShareLockup() }
            }
            .padding(.horizontal, 28)
            .padding(.top, layout.top + 4)
            .padding(.bottom, layout.bottom)
            // Over the card's edges, as if scattered on it.
            ForEach(0..<Self.sparkles.count, id: \.self) { i in
                let s = Self.sparkles[i]
                YearSparkle()
                    .fill(s.3 ? YearInk.gold : YearInk.cream)
                    .frame(width: s.2, height: s.2)
                    .position(x: s.0, y: s.1 * layout.height / 640)
                    .scaleEffect(shown || reduceMotion ? 1 : 0.01)
                    .rotationEffect(.degrees(shown || reduceMotion ? 0 : -90))
                    .animation(reduceMotion || !layout.live ? nil : .spring(response: 0.5, dampingFraction: 0.5)
                        .delay(0.9 + Double(i) * 0.09), value: shown)
            }
            .accessibilityHidden(true)
        }
        .frame(width: 360, height: layout.height)
        .yearReveal(layout, $on)
    }

    private var card: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                portrait
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 10)
                Text(name)
                    .yearFont(42)
                    .foregroundColor(YearInk.cream)
                    .lineLimit(1)
                    .minimumScaleFactor(0.45)
                YearRule(color: YearInk.cream.opacity(0.55))
                    .padding(.top, 12)
                HStack(alignment: .top, spacing: 10) {
                    stat(String(localized: "Miles"), YearFormat.distance(review.miles?.total ?? 0))
                    if let streak = review.streak, streak.days >= 3 {
                        stat(String(localized: "Longest streak"), YearFormat.whole(streak.days))
                    } else if let days = review.calendar?.activeDays, days > 0 {
                        stat(String(localized: "Active days"), YearFormat.whole(days))
                    }
                }
                .padding(.top, 12)
            }
            .padding(.leading, 20)
            .padding(.trailing, 14)
            .padding(.vertical, 20)
            spine
        }
        .frame(width: 300, height: 452)
        .background(
            LinearGradient(
                colors: [YearInk.gold, YearInk.orange, YearInk.red, Color(red: 0.42, green: 0.14, blue: 0.46)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .strokeBorder(Color.white.opacity(0.35), lineWidth: 1.5)
        )
    }

    private var portrait: some View {
        ZStack {
            Circle().fill(YearInk.ground.opacity(0.35))
            if let me = content.me {
                Image(uiImage: me)
                    .resizable()
                    .scaledToFill()
            } else {
                ShareFlamey(size: 120, mood: .party, maxWidth: 170, maxHeight: 170)
            }
        }
        .frame(width: 206, height: 206)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(YearInk.cream, lineWidth: 4))
        .accessibilityHidden(true)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label.uppercased())
                .yearFont(10.5, .heavy)
                .tracking(1.2)
                .foregroundColor(YearInk.cream.opacity(0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(value)
                .yearFont(32)
                .foregroundColor(YearInk.cream)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// The year, read down the card's right edge.
    private var spine: some View {
        ZStack {
            Color.black.opacity(0.16)
            VStack(spacing: 0) {
                Text(verbatim: "\(review.year) " + String(localized: "Year in Miles").uppercased())
                    .yearFont(21)
                    .italic()
                    .foregroundColor(YearInk.ground)
                    .fixedSize()
                    .rotationEffect(.degrees(90))
                    .frame(width: 46, height: 250)
                Spacer(minLength: 0)
                Text(verbatim: "MILE A DAY")
                    .yearFont(11, .heavy)
                    .tracking(2)
                    .foregroundColor(YearInk.cream.opacity(0.9))
                    .fixedSize()
                    .rotationEffect(.degrees(90))
                    .frame(width: 46, height: 110)
            }
            .padding(.vertical, 22)
        }
        .frame(width: 46)
    }
}
