import SwiftUI
import UIKit

// The collectible card: the last thing the story hands over, made to be
// posted. It comes in three looks (a race bib, a finisher's medal, a trading
// card); the user picks one on the story's last slide and all three are in the
// Share Studio. Each is our own drawing and each can go out as a video.

/// The looks the collectible card comes in.
enum YearCardStyle: String, CaseIterable, Identifiable {
    case bib, medal, trading

    /// Where the look picked on the story's last slide is kept.
    static let storageKey = "yearInMiles.cardStyle"

    var id: String { rawValue }

    /// The slide that draws this look (the bib is the story's own `.card`).
    var slide: YearSlide {
        switch self {
        case .bib: return .card
        case .medal: return .cardMedal
        case .trading: return .cardTrading
        }
    }

    var title: String {
        switch self {
        case .bib: return String(localized: "Bib")
        case .medal: return String(localized: "Medal")
        case .trading: return String(localized: "Card")
        }
    }

    var icon: String {
        switch self {
        case .bib: return "number"
        case .medal: return "medal.fill"
        case .trading: return "rectangle.portrait.fill"
        }
    }

    /// What a tap does to it, said under the card in the story.
    var hint: String {
        switch self {
        case .bib: return String(localized: "Tap the bib to flip it")
        case .medal: return String(localized: "Tap the medal to spin it")
        case .trading: return String(localized: "Tap the card to flip it")
        }
    }

    static var saved: YearCardStyle {
        UserDefaults.standard.string(forKey: storageKey).flatMap(YearCardStyle.init(rawValue:)) ?? .bib
    }
}

/// What every look of the card says: only the lines the year has.
struct YearCardFacts {
    let content: YearShareContent
    private var review: YearInReview { content.review }

    var name: String {
        if let name = review.firstName?.trimmingCharacters(in: .whitespaces), !name.isEmpty { return name }
        return String(localized: "My year")
    }

    /// Their type this year, or the feature's own name without one.
    var tag: String {
        review.clock.map { YearPersona(server: $0.persona).title } ?? String(localized: "Year in Miles")
    }

    /// Every mile of the year, in the user's unit.
    var total: Int { YearFormat.displayUnits(review.miles?.total ?? 0) }

    /// The three numbers a card has room for: the first three the year has.
    var stats: [(String, String)] {
        var out: [(String, String)] = []
        if let streak = review.streak, streak.days >= 3 {
            out.append((YearFormat.whole(streak.days), String(localized: "Day streak")))
        }
        if let days = review.calendar?.activeDays, days > 0 {
            out.append((YearFormat.whole(days), String(localized: "Active days")))
        }
        if let pace = review.fastestMile?.paceSeconds, pace > 0 {
            out.append((YearFormat.clock(pace), String(localized: "Fastest mile")))
        }
        if let medals = review.medals?.earned, medals > 0 {
            out.append((YearFormat.whole(medals), String(localized: "Medals")))
        }
        if let workouts = review.miles?.workouts, workouts > 0 {
            out.append((YearFormat.whole(workouts), String(localized: "Workouts")))
        }
        return Array(out.prefix(3))
    }

    /// Everything the front had no room for, as a results sheet.
    var backRows: [(String, String)] {
        var out: [(String, String)] = []
        if let m = review.miles {
            if m.totalDurationSeconds >= 3600 {
                out.append((String(localized: "Time on your feet"), String(localized: "\(YearFormat.whole(Int(m.totalDurationSeconds / 3600))) hours")))
            }
            if m.workouts > 0 { out.append((String(localized: "Workouts"), YearFormat.whole(m.workouts))) }
            if let long = m.longestWorkout, long.miles >= 1 {
                out.append((String(localized: "Longest outing"), "\(YearFormat.distance1(long.miles)) \(DistanceUnits.current.abbreviation)"))
            }
            if let month = m.bestMonth { out.append((String(localized: "Best month"), YearFormat.monthName(month.month))) }
        }
        if let week = review.weekdays, week.miles.count == 7 {
            out.append((String(localized: "Favourite day"), YearFormat.weekday(week.top)))
        }
        if let medals = review.medals?.earned, medals > 0 { out.append((String(localized: "Medals"), YearFormat.whole(medals))) }
        if let hypes = review.crew?.hypesSent, hypes > 0 { out.append((String(localized: "Hypes sent"), YearFormat.whole(hypes))) }
        if let nudges = review.nudges?.sent, nudges > 0 { out.append((String(localized: "Nudges sent"), YearFormat.whole(nudges))) }
        if let buddy = review.buddy?.total, buddy > 0 { out.append((String(localized: "Buddy sessions"), YearFormat.whole(buddy))) }
        if let won = review.compete?.duelsWon, won > 0 { out.append((String(localized: "Duels won"), YearFormat.whole(won))) }
        if let ghost = review.ghost?.wins, ghost > 0 { out.append((String(localized: "Ghosts outrun"), YearFormat.whole(ghost))) }
        if let rank = review.friendsRank, rank.of >= 3, rank.rank <= max(3, (rank.of + 1) / 2) {
            out.append((String(localized: "Among friends"), "#\(rank.rank)"))
        }
        return Array(out.prefix(9))
    }
}

/// Draws `content` at its design height, shrunk to the room there is (a short
/// phone, the story's chrome) and never enlarged.
private struct YearFit<Content: View>: View {
    let height: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        GeometryReader { geo in
            content
                .frame(height: height)
                .scaleEffect(min(1, geo.size.height / height))
                .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

private struct YearDottedLine: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return p
    }
}

/// One line of a results sheet: a label, a dotted leader, the number.
private struct YearLeaderRow: View {
    let label: String
    let value: String
    var gold = false
    var labelSize: CGFloat = 13.5
    var valueSize: CGFloat = 16

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label)
                .yearFont(labelSize, .heavy)
                .foregroundColor(YearInk.cream.opacity(0.75))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            YearDottedLine()
                .stroke(Color.white.opacity(0.25), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [0.1, 5]))
                .frame(height: 2)
                .offset(y: -3)
            Text(verbatim: value)
                .yearFont(valueSize)
                .foregroundColor(gold ? YearInk.gold : YearInk.cream)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

/// The back of a card that flips: the year's small print.
private struct YearCardResultsBack: View {
    let content: YearShareContent

    var body: some View {
        let facts = YearCardFacts(content: content)
        let rows = facts.backRows
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: String(localized: "Official results").uppercased())
                    .yearFont(13, .heavy)
                    .tracking(2.2)
                Spacer(minLength: 4)
                Text(verbatim: String(content.review.year))
                    .yearFont(22)
            }
            .foregroundColor(YearInk.ground)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 34)
            .frame(height: 48)
            .frame(maxWidth: .infinity)
            .background(YearInk.gold)
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                    YearLeaderRow(label: row.0, value: row.1, gold: i % 2 == 1)
                        .frame(maxHeight: .infinity)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            Text(verbatim: "\(facts.name.uppercased()) · \(facts.tag.uppercased())")
                .yearFont(10.5, .heavy)
                .tracking(1.6)
                .foregroundColor(YearInk.cream.opacity(0.6))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 30)
                .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(colors: [Color(red: 0.16, green: 0.09, blue: 0.11), YearInk.groundDeep],
                           startPoint: .top, endPoint: .bottom)
        )
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(YearInk.gold.opacity(0.6), lineWidth: 1.5))
        .accessibilityElement(children: .combine)
    }
}

/// A band of light that crosses a card once it has settled. `progress` 0 → 1.
private struct YearSheen: View {
    let progress: Double
    var reach: CGFloat = 260

    var body: some View {
        LinearGradient(colors: [.white.opacity(0), .white.opacity(0.5), .white.opacity(0)],
                       startPoint: .leading, endPoint: .trailing)
            .frame(width: 90)
            .rotationEffect(.degrees(18))
            .scaleEffect(y: 1.6)
            .offset(x: -reach + 2 * reach * CGFloat(progress))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - The story's last slide

/// The card in the story: the look the user picked, and the three to pick from.
struct YearCardShowcase: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @AppStorage(YearCardStyle.storageKey) private var raw = YearCardStyle.bib.rawValue
    @Environment(\.yearInteract) private var interact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var style: YearCardStyle { YearCardStyle(rawValue: raw) ?? .bib }

    /// The card's own layout: the picker and the hint take the foot.
    private var inner: YearCardLayout {
        var out = layout
        out.bottom += 50
        return out
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch style {
                case .bib: YearCollectibleSlide(content: content, layout: inner)
                case .medal: YearMedalCardSlide(content: content, layout: inner)
                case .trading: YearTradingCardSlide(content: content, layout: inner)
                }
            }
            // A new look makes its own entrance.
            .id(style)
            .transition(.opacity)
            VStack(spacing: 8) {
                Text(style.hint)
                    .yearFont(12, .heavy)
                    .foregroundColor(.white.opacity(0.6))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .id(style)
                picker
            }
            .padding(.horizontal, 28)
            .padding(.bottom, max(0, layout.bottom - 26))
        }
        .frame(width: 360, height: layout.height)
    }

    private var picker: some View {
        HStack(spacing: 4) {
            ForEach(YearCardStyle.allCases) { option in
                let selected = option == style
                Button {
                    guard !selected else { return }
                    interact()
                    MADHaptics.tap()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { raw = option.rawValue }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: option.icon)
                            .font(.system(size: 11, weight: .black))
                            .accessibilityHidden(true)
                        Text(option.title)
                            .yearFont(13, .heavy)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .foregroundColor(selected ? YearInk.ground : .white.opacity(0.8))
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .background(Capsule().fill(selected ? YearInk.cream : Color.clear))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.white.opacity(0.14)))
        .frame(width: 264)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Card style"))
    }
}

// MARK: - 1 · The bib

/// A race bib with the year's miles as its number, held up by Flamey. Tidy on
/// purpose: Flamey, a bib, a number.
struct YearCollectibleSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    /// Baked showing its back (the Share Studio's "Bib · back").
    var startsOnBack = false
    @State private var on = false
    /// Turned over by a tap (story only): the year's small print is on the back.
    @State private var flipped = false
    private var showsBack: Bool { startsOnBack != flipped }
    /// A finger on the bib tilts it; a tap on Flamey makes him hop (story only).
    @State private var tilt: CGSize = .zero
    @State private var hops = 0
    /// The light that crosses the bib once it has settled (story only).
    @State private var swept = false
    @Environment(\.yearInteract) private var interact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }
    private var moves: Bool { layout.live && !reduceMotion }

    /// How far one piece of the entrance has come, 0 → 1. In the story that
    /// is `flag` (the implicit animation beside it does the moving); on a
    /// share-video frame it is read off the clock with the same timing.
    private func progress(_ flag: Bool, _ clocked: (Double) -> Double) -> Double {
        layout.clock.map(clocked) ?? (flag ? 1 : 0)
    }

    private var facts: YearCardFacts { YearCardFacts(content: content) }

    var body: some View {
        let up = shown || reduceMotion
        let bibIn = progress(up) { YearMotion.spring($0, delay: 0.1, response: 0.75, damping: 0.6) }
        let flameyIn = progress(up) { YearMotion.spring($0, delay: 0.75, response: 0.55, damping: 0.55) }
        // In the video Flamey breathes once he is up, and hops once at the end.
        let videoHop = layout.clock.map {
            YearMotion.spring($0, delay: 3.9, response: 0.28, damping: 0.4)
                - YearMotion.spring($0, delay: 4.1, response: 0.28, damping: 0.4)
        } ?? 0
        let breath = layout.clock.map { CGFloat(sin($0 * 2.2)) * 2.5 * CGFloat(YearMotion.unit(flameyIn)) } ?? 0
        ZStack {
            YearDarkGround(glow: YearInk.red, center: UnitPoint(x: 0.5, y: 0.3), strength: 0.6)
            VStack(spacing: 0) {
                YearFit(height: 524) {
                    VStack(spacing: 0) {
                        // Flamey first, the bib over his feet: he is holding it up.
                        ShareFlamey(size: 138, mood: .party, maxWidth: 300, maxHeight: 166)
                            .frame(width: 300)
                            .offset(y: 170 * CGFloat(1 - flameyIn) + (hops % 2 == 1 ? -30 : 0) - 30 * CGFloat(videoHop) + breath)
                            .animation(moves ? .spring(response: 0.55, dampingFraction: 0.55).delay(hops == 0 ? 0.75 : 0) : nil, value: shown)
                            .animation(moves ? .spring(response: 0.28, dampingFraction: 0.4) : nil, value: hops)
                            .zIndex(0)
                            .onTapGesture {
                                guard moves else { return }
                                interact()
                                MADHaptics.tap()
                                hops += 1
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { hops += 1 }
                            }
                        bib
                            .modifier(YearFlipFace(angle: showsBack ? 180 : 0, front: true))
                            .overlay { YearCardResultsBack(content: content).modifier(YearFlipFace(angle: showsBack ? 180 : 0, front: false)) }
                            .animation(moves ? .spring(response: 0.7, dampingFraction: 0.72) : nil, value: flipped)
                            .onTapGesture {
                                guard layout.live else { return }
                                interact()
                                MADHaptics.action()
                                flipped.toggle()
                            }
                            .padding(.top, -28)
                            .zIndex(1)
                            // Pinned on: it swings in from the top and settles,
                            // then follows a finger like something you can hold.
                            .rotationEffect(.degrees(-16 * (1 - bibIn)), anchor: .top)
                            .offset(y: -layout.height * CGFloat(1 - bibIn))
                            .animation(moves ? .spring(response: 0.75, dampingFraction: 0.6).delay(0.1) : nil, value: shown)
                            .rotation3DEffect(.degrees(Double(tilt.width / 5)), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
                            .rotation3DEffect(.degrees(Double(-tilt.height / 6)), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
                        // Their type: one quiet line under the bib.
                        Text(verbatim: facts.tag.uppercased())
                            .yearFont(12)
                            .tracking(3)
                            .foregroundColor(YearInk.gold)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .frame(height: 16)
                            .padding(.top, 20)
                            .yearRise(shown, delay: layout.live || layout.clock != nil ? 2.1 : 0, from: 10, clock: layout.clock)
                    }
                }
                if !layout.live {
                    ShareLockup()
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, layout.top)
            .padding(.bottom, layout.bottom)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged {
                        interact()
                        tilt = CGSize(width: max(-90, min(90, $0.translation.width)),
                                      height: max(-90, min(90, $0.translation.height)))
                    }
                    .onEnded { _ in withAnimation(.spring(response: 0.5, dampingFraction: 0.5)) { tilt = .zero } },
                including: moves ? .all : .none
            )
        }
        .frame(width: 360, height: layout.height)
        .yearReveal(layout, $on)
        .onChange(of: on) { _, isOn in
            guard isOn, moves else { return }
            // The bib lands, each number is stamped, then the light crosses.
            let beats: [Double] = [0.55] + facts.stats.indices.map { 1.55 + Double($0) * 0.18 }
            for beat in beats {
                DispatchQueue.main.asyncAfter(deadline: .now() + beat) { MADHaptics.tap() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.3) {
                withAnimation(.easeInOut(duration: 0.9)) { swept = true }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var bib: some View {
        let stats = facts.stats
        return VStack(spacing: 0) {
            // The event, across the top like a race's name.
            HStack(spacing: 8) {
                Text(verbatim: String(localized: "Year in Miles").uppercased())
                    .yearFont(13)
                    .tracking(2.4)
                Spacer(minLength: 4)
                Text(verbatim: String(content.review.year))
                    .yearFont(22)
            }
            .foregroundColor(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 34)
            .frame(height: 48)
            .frame(maxWidth: .infinity)
            .background(YearInk.red)
            VStack(spacing: 0) {
                // Whose it is: a small straight photo by the name.
                HStack(spacing: 8) {
                    if let me = content.me {
                        let pop: (Double) -> Double = { YearMotion.spring($0, delay: 1.25, response: 0.4, damping: 0.5) }
                        Image(uiImage: me)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 26, height: 26)
                            .clipShape(Circle())
                            .scaleEffect(max(0, progress(shown || reduceMotion, pop)))
                            .animation(moves ? .spring(response: 0.4, dampingFraction: 0.5).delay(1.25) : nil, value: shown)
                            .accessibilityHidden(true)
                    }
                    Text(facts.name.uppercased())
                        .yearFont(15)
                        .tracking(3)
                        .foregroundColor(YearInk.ground)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
                .frame(height: 26)
                .padding(.top, 18)
                // The bib number: every mile of the year.
                YearCount(value: Double(facts.total) * progress(shown) { YearMotion.curve($0, delay: 0.7, duration: 1.3) })
                    .yearFont(128)
                    .tracking(-4)
                    .foregroundColor(YearInk.ground)
                    .lineLimit(1)
                    .minimumScaleFactor(0.3)
                    .frame(height: 128)
                    .padding(.top, 2)
                    .animation(moves ? .easeOut(duration: 1.3).delay(0.7) : nil, value: shown)
                Text(verbatim: YearFormat.unitWord.uppercased())
                    .yearFont(19)
                    .tracking(7)
                    .foregroundColor(YearInk.red)
                    .lineLimit(1)
                    .padding(.leading, 7)
                    .padding(.top, 2)
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(stats.enumerated()), id: \.offset) { i, stat in
                        let stamp: (Double) -> Double = {
                            YearMotion.spring($0, delay: 1.5 + Double(i) * 0.18, response: 0.35, damping: 0.55)
                        }
                        VStack(spacing: 5) {
                            Text(verbatim: stat.0)
                                .yearFont(22)
                                .foregroundColor(YearInk.ground)
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                            Text(stat.1.uppercased())
                                .yearFont(9.5, .heavy)
                                .tracking(1.1)
                                .foregroundColor(YearInk.ground.opacity(0.6))
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                        }
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity)
                        // Stamped on, one after another.
                        .scaleEffect(1 + 0.8 * (1 - progress(shown || reduceMotion, stamp)))
                        .opacity(YearMotion.unit(progress(shown, stamp)))
                        .animation(moves ? .spring(response: 0.35, dampingFraction: 0.55).delay(1.5 + Double(i) * 0.18) : nil, value: shown)
                        .overlay(alignment: .leading) {
                            if i > 0 {
                                Rectangle().fill(YearInk.ground.opacity(0.14)).frame(width: 1.5)
                            }
                        }
                    }
                }
                .padding(.top, 24)
                .padding(.bottom, 26)
            }
            .padding(.horizontal, 14)
        }
        .frame(width: 304)
        .background(YearInk.cream)
        // The light that crosses it once, after it lands.
        .overlay {
            if (layout.live && !reduceMotion) || layout.clock != nil {
                YearSheen(progress: progress(swept) { YearMotion.curve($0, delay: 2.3, duration: 0.9, .easeInOut) })
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        // Four punched holes: what makes it a bib.
        .overlay {
            GeometryReader { geo in
                ForEach(0..<4, id: \.self) { i in
                    Circle()
                        .fill(YearInk.groundDeep)
                        .frame(width: 10, height: 10)
                        .position(x: i % 2 == 0 ? 17 : geo.size.width - 17,
                                  y: i < 2 ? 17 : geo.size.height - 17)
                }
            }
            .accessibilityHidden(true)
        }
    }
}

// MARK: - 2 · The finisher's medal

/// A gold medal on the app's ribbon, the year's miles struck into it.
struct YearMedalCardSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    /// Spun by a tap; swung by a finger (story only).
    @State private var spins = 0
    @State private var swing: CGFloat = 0
    @State private var swept = false
    @Environment(\.yearInteract) private var interact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }
    private var moves: Bool { layout.live && !reduceMotion }

    private func progress(_ flag: Bool, _ clocked: (Double) -> Double) -> Double {
        layout.clock.map(clocked) ?? (flag ? 1 : 0)
    }

    private var facts: YearCardFacts { YearCardFacts(content: content) }

    private static let engraved = Color(red: 0.29, green: 0.173, blue: 0.024)
    private static let foil = LinearGradient(stops: [
        .init(color: Color(red: 1, green: 0.94, blue: 0.745), location: 0),
        .init(color: YearInk.gold, location: 0.35),
        .init(color: Color(red: 0.79, green: 0.54, blue: 0.13), location: 0.7),
        .init(color: YearInk.gold, location: 1),
    ], startPoint: .topLeading, endPoint: .bottomTrailing)

    /// The words round the rim.
    private var rim: String {
        let year = String(content.review.year)
        return "MILE A DAY ★ \(String(localized: "Year in Miles").uppercased()) ★ \(String(localized: "\(year) finisher").uppercased()) ★ "
    }

    /// The line under the name: the streak when there is one, then their type.
    private var sub: (String?, String) {
        let streak = content.review.streak.flatMap { $0.days >= 3 ? String(localized: "\($0.days)-day streak") : nil }
        return (streak, facts.tag)
    }

    var body: some View {
        let up = shown || reduceMotion
        // It drops in on its ribbon and swings until it hangs still.
        let fall = progress(up) { YearMotion.spring($0, delay: 0.1, response: 0.6, damping: 0.85) }
        let hang = progress(up) { YearMotion.spring($0, delay: 0.1, response: 1.0, damping: 0.32) }
        // In the video it keeps swaying a little, and turns once near the end.
        let sway = layout.clock.map { sin($0 * 1.5) * 1.2 * YearMotion.unit(fall) } ?? 0
        let videoSpin = layout.clock.map { YearMotion.curve($0, delay: 3.5, duration: 0.9, .easeInOut) * 360 } ?? 0
        ZStack {
            LinearGradient(colors: [YearInk.ground, YearInk.groundDeep], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Color(red: 0.36, green: 0.19, blue: 0.1), Color(red: 0.36, green: 0.19, blue: 0.1).opacity(0)],
                           center: UnitPoint(x: 0.5, y: 0.5), startRadius: 10, endRadius: 330)
            VStack(spacing: 0) {
                YearFit(height: 400) {
                    VStack(spacing: 0) {
                        medal(spin: Double(spins) * 360 + videoSpin)
                            .rotationEffect(.degrees(-30 * (1 - hang) + sway + Double(swing / 6)),
                                            anchor: UnitPoint(x: 0.5, y: -1.6))
                            .animation(moves ? .spring(response: 1.0, dampingFraction: 0.32).delay(0.1) : nil, value: shown)
                            .offset(y: -layout.height * CGFloat(1 - fall))
                            .animation(moves ? .spring(response: 0.6, dampingFraction: 0.85).delay(0.1) : nil, value: shown)
                            .padding(.top, 60)
                        HStack(spacing: 10) {
                            if let me = content.me {
                                Image(uiImage: me)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 34, height: 34)
                                    .clipShape(Circle())
                                    .accessibilityHidden(true)
                            }
                            Text(facts.name.uppercased())
                                .yearFont(30)
                                .tracking(1)
                                .foregroundColor(YearInk.cream)
                                .lineLimit(1)
                                .minimumScaleFactor(0.4)
                        }
                        .frame(height: 38)
                        .padding(.top, 28)
                        .yearRise(shown, delay: layout.live || layout.clock != nil ? 1.5 : 0, clock: layout.clock)
                        (Text(verbatim: sub.0.map { "\($0) · " } ?? "").foregroundColor(YearInk.gold)
                         + Text(verbatim: sub.1).foregroundColor(YearInk.cream.opacity(0.62)))
                            .yearFont(13.5, .heavy)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .padding(.top, 10)
                            .yearRise(shown, delay: layout.live || layout.clock != nil ? 1.75 : 0, clock: layout.clock)
                        Spacer(minLength: 0)
                    }
                }
                if !layout.live {
                    ShareLockup()
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, layout.top)
            .padding(.bottom, layout.bottom)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged {
                        interact()
                        swing = max(-140, min(140, $0.translation.width))
                    }
                    .onEnded { _ in withAnimation(.spring(response: 0.9, dampingFraction: 0.28)) { swing = 0 } },
                including: moves ? .all : .none
            )
        }
        .frame(width: 360, height: layout.height)
        .yearReveal(layout, $on)
        .onChange(of: on) { _, isOn in
            guard isOn, moves else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MADHaptics.action() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.1) {
                withAnimation(.easeInOut(duration: 0.9)) { swept = true }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The ribbon, the loop it hangs from and the disc, 240 across. The
    /// ribbon runs on up past the top of the card.
    private func medal(spin: Double) -> some View {
        let count = progress(shown) { YearMotion.curve($0, delay: 0.8, duration: 1.3) }
        return ZStack {
            // Two tails of the ribbon, crossing into the loop.
            YearMedalRibbon(side: 1)
                .stroke(YearInk.redDeep, style: StrokeStyle(lineWidth: 58))
            YearMedalRibbon(side: 1)
                .stroke(YearInk.gold, style: StrokeStyle(lineWidth: 14))
            YearMedalRibbon(side: -1)
                .stroke(YearInk.red, style: StrokeStyle(lineWidth: 58))
            YearMedalRibbon(side: -1)
                .stroke(YearInk.gold, style: StrokeStyle(lineWidth: 14))
            Circle()
                .strokeBorder(Self.foil, lineWidth: 7)
                .frame(width: 37, height: 37)
                .offset(y: -118)
            ZStack {
                Circle().fill(Self.foil)
                Circle()
                    .fill(RadialGradient(colors: [Color(red: 0.984, green: 0.847, blue: 0.451), Color(red: 0.878, green: 0.647, blue: 0.192)],
                                         center: UnitPoint(x: 0.4, y: 0.35), startRadius: 0, endRadius: 150))
                    .overlay(Circle().strokeBorder(Color(red: 0.71, green: 0.478, blue: 0.11), lineWidth: 2))
                    .frame(width: 180, height: 180)
                YearRingText(text: rim, radius: 105)
                    .foregroundColor(Self.engraved)
                VStack(spacing: -4) {
                    ZStack {
                        // Struck in: a lit edge under the dark figure.
                        YearCount(value: Double(facts.total) * count)
                            .foregroundColor(Color(red: 1, green: 0.94, blue: 0.745).opacity(0.7))
                            .offset(y: 1.5)
                        YearCount(value: Double(facts.total) * count)
                            .foregroundColor(Self.engraved)
                    }
                    .yearFont(80)
                    .tracking(-2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.3)
                    .frame(width: 150, height: 84)
                    .animation(moves ? .easeOut(duration: 1.3).delay(0.8) : nil, value: shown)
                    Text(verbatim: YearFormat.unitWord.uppercased())
                        .yearFont(15)
                        .tracking(5)
                        .foregroundColor(Self.engraved)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.leading, 5)
                        .frame(width: 150)
                }
                .offset(y: 4)
                if (layout.live && !reduceMotion) || layout.clock != nil {
                    YearSheen(progress: progress(swept) { YearMotion.curve($0, delay: 2.1, duration: 0.9, .easeInOut) }, reach: 220)
                }
            }
            .clipShape(Circle())
            .rotation3DEffect(.degrees(spin), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
            .animation(moves ? .spring(response: 0.9, dampingFraction: 0.7) : nil, value: spins)
            .onTapGesture {
                guard moves else { return }
                interact()
                MADHaptics.action()
                spins += 1
            }
        }
        .frame(width: 240, height: 240)
    }
}

/// One tail of the medal's ribbon: from the loop at the top of the disc up and
/// out, far past the top of the card.
private struct YearMedalRibbon: Shape {
    /// +1 leans right, -1 left.
    let side: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let foot = CGPoint(x: rect.midX + side * 8, y: rect.minY + 6)
        p.move(to: foot)
        p.addLine(to: CGPoint(x: foot.x + side * 58 * 4, y: foot.y - 246 * 4))
        return p
    }
}

/// Words set round a circle, starting at the top and reading clockwise.
private struct YearRingText: View {
    let text: String
    let radius: CGFloat

    var body: some View {
        let letters = Array(text)
        // Sized so the line closes on itself whatever the language's length.
        let size = min(12.5, 2 * .pi * radius / CGFloat(max(1, letters.count)) * 0.86)
        ZStack {
            ForEach(letters.indices, id: \.self) { i in
                Text(verbatim: String(letters[i]))
                    .font(.system(size: size, weight: .black, design: .rounded))
                    .offset(y: -radius)
                    .rotationEffect(.degrees(Double(i) / Double(letters.count) * 360))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - 3 · The trading card

/// The user's own Flamey as a foil collector's card: the miles on the corner
/// tab, their type as his, three numbers underneath.
struct YearTradingCardSlide: View {
    let content: YearShareContent
    let layout: YearCardLayout
    @State private var on = false
    @State private var flipped = false
    @State private var tilt: CGSize = .zero
    @State private var swept = false
    @Environment(\.yearInteract) private var interact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: Bool { !layout.live || on }
    private var moves: Bool { layout.live && !reduceMotion }

    private func progress(_ flag: Bool, _ clocked: (Double) -> Double) -> Double {
        layout.clock.map(clocked) ?? (flag ? 1 : 0)
    }

    private var facts: YearCardFacts { YearCardFacts(content: content) }

    private static let inside = Color(red: 0.106, green: 0.059, blue: 0.075)

    /// The foil edge. A tilt slides the light along it.
    private var foil: LinearGradient {
        let shift = tilt.width / 220
        return LinearGradient(stops: [
            .init(color: Color(red: 0.984, green: 0.878, blue: 0.557), location: 0),
            .init(color: YearInk.gold, location: 0.3),
            .init(color: Color(red: 0.71, green: 0.478, blue: 0.11), location: 0.55),
            .init(color: YearInk.gold, location: 0.75),
            .init(color: Color(red: 1, green: 0.94, blue: 0.745), location: 1),
        ], startPoint: UnitPoint(x: shift, y: 0), endPoint: UnitPoint(x: 1 + shift, y: 1))
    }

    var body: some View {
        let up = shown || reduceMotion
        // Dealt onto the table: up from below, turning to face you.
        let deal = progress(up) { YearMotion.spring($0, delay: 0.1, response: 0.8, damping: 0.68) }
        // In the video it rocks a little once it is down, so the foil moves.
        let rock = layout.clock.map { sin($0 * 1.4) * 5 * YearMotion.unit(deal) } ?? 0
        ZStack {
            LinearGradient(colors: [YearInk.ground, YearInk.groundDeep], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [YearInk.redDeep.opacity(0.3), YearInk.redDeep.opacity(0)],
                           center: UnitPoint(x: 0.5, y: 0.42), startRadius: 10, endRadius: 340)
            VStack(spacing: 0) {
                YearFit(height: 478) {
                    card
                        .modifier(YearFlipFace(angle: flipped ? 180 : 0, front: true))
                        .overlay {
                            YearCardResultsBack(content: content)
                                .padding(8)
                                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(foil))
                                .modifier(YearFlipFace(angle: flipped ? 180 : 0, front: false))
                        }
                        .animation(moves ? .spring(response: 0.7, dampingFraction: 0.72) : nil, value: flipped)
                        .onTapGesture {
                            guard layout.live else { return }
                            interact()
                            MADHaptics.action()
                            flipped.toggle()
                        }
                        .rotation3DEffect(.degrees(70 * (1 - deal) + rock), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
                        .rotationEffect(.degrees(-10 * (1 - deal)))
                        .scaleEffect(0.7 + 0.3 * CGFloat(deal))
                        .offset(y: layout.height * CGFloat(1 - deal))
                        .animation(moves ? .spring(response: 0.8, dampingFraction: 0.68).delay(0.1) : nil, value: shown)
                        .rotation3DEffect(.degrees(Double(tilt.width / 5)), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
                        .rotation3DEffect(.degrees(Double(-tilt.height / 6)), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
                }
                if !layout.live {
                    ShareLockup()
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, layout.top)
            .padding(.bottom, layout.bottom)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged {
                        interact()
                        tilt = CGSize(width: max(-90, min(90, $0.translation.width)),
                                      height: max(-90, min(90, $0.translation.height)))
                    }
                    .onEnded { _ in withAnimation(.spring(response: 0.5, dampingFraction: 0.5)) { tilt = .zero } },
                including: moves ? .all : .none
            )
        }
        .frame(width: 360, height: layout.height)
        .yearReveal(layout, $on)
        .onChange(of: on) { _, isOn in
            guard isOn, moves else { return }
            // It lands, the tab is stamped, each line arrives, the light crosses.
            let beats: [Double] = [0.6, 1.15] + facts.stats.indices.map { 1.55 + Double($0) * 0.18 }
            for beat in beats {
                DispatchQueue.main.asyncAfter(deadline: .now() + beat) { MADHaptics.tap() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.3) {
                withAnimation(.easeInOut(duration: 0.9)) { swept = true }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var card: some View {
        let stats = facts.stats
        let timed = layout.live || layout.clock != nil
        let flameyUp = progress(shown || reduceMotion) { YearMotion.spring($0, delay: 0.7, response: 0.5, damping: 0.55) }
        let stamp: (Double) -> Double = { YearMotion.spring($0, delay: 1.1, response: 0.35, damping: 0.55) }
        return VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(facts.name.uppercased())
                    .yearFont(20)
                    .tracking(1)
                    .foregroundColor(YearInk.cream)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Spacer(minLength: 4)
                Text(verbatim: String(localized: "\(String(content.review.year)) season").uppercased())
                    .yearFont(13)
                    .foregroundColor(YearInk.gold)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 16)
            .frame(height: 42)
            // The picture: Flamey, in what he is wearing today.
            ZStack {
                RadialGradient(colors: [Color(red: 1, green: 0.878, blue: 0.54), YearInk.orange, YearInk.redDeep],
                               center: UnitPoint(x: 0.5, y: 0.78), startRadius: 0, endRadius: 215)
                YearSunburst(rays: 18)
                    .fill(Color.white.opacity(0.14))
                    .frame(width: 640, height: 640)
                    .rotationEffect(.degrees(layout.clock.map { $0 * 5 } ?? 0))
                    .offset(y: 40)
                ShareFlamey(size: 122, mood: .party, maxWidth: 240, maxHeight: 176)
                    .frame(width: 240)
                    .scaleEffect(0.4 + 0.6 * CGFloat(flameyUp), anchor: .bottom)
                    .offset(y: 8 + 190 * CGFloat(1 - flameyUp))
                    .animation(moves ? .spring(response: 0.5, dampingFraction: 0.55).delay(0.7) : nil, value: shown)
            }
            .frame(width: 256, height: 206)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            // Whose card it is.
            .overlay(alignment: .bottomTrailing) {
                if let me = content.me {
                    Image(uiImage: me)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 44, height: 44)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(Self.inside, lineWidth: 3))
                        .padding(8)
                        .accessibilityHidden(true)
                }
            }
            // The corner tab: every mile of the year.
            .overlay(alignment: .topLeading) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: YearFormat.whole(facts.total))
                        .yearFont(24)
                    Text(verbatim: DistanceUnits.current.abbreviation.uppercased())
                        .yearFont(10)
                        .tracking(1.5)
                }
                .foregroundColor(.white)
                .lineLimit(1)
                .fixedSize()
                .padding(.leading, 10)
                .padding(.trailing, 12)
                .padding(.vertical, 6)
                .background(
                    UnevenRoundedRectangle(topLeadingRadius: 9, bottomLeadingRadius: 0,
                                           bottomTrailingRadius: 12, topTrailingRadius: 0, style: .continuous)
                        .fill(YearInk.red)
                )
                .scaleEffect(1 + 0.8 * (1 - progress(shown || reduceMotion, stamp)), anchor: .topLeading)
                .opacity(YearMotion.unit(progress(shown, stamp)))
                .animation(moves ? .spring(response: 0.35, dampingFraction: 0.55).delay(1.1) : nil, value: shown)
            }
            // His type, as on any collector's card.
            Text(verbatim: facts.tag.uppercased())
                .yearFont(12.5)
                .tracking(3)
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 10)
                .frame(width: 256, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(LinearGradient(colors: [YearInk.red, YearInk.orange], startPoint: .leading, endPoint: .trailing))
                )
                .padding(.top, 8)
                .yearRise(shown, delay: timed ? 1.3 : 0, from: 10, clock: layout.clock)
            VStack(spacing: 14) {
                ForEach(Array(stats.enumerated()), id: \.offset) { i, stat in
                    YearLeaderRow(label: stat.1, value: stat.0, gold: i == 1, labelSize: 12.5, valueSize: 19)
                        .yearRise(shown, delay: timed ? 1.5 + Double(i) * 0.18 : 0, from: 10, clock: layout.clock)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            Spacer(minLength: 0)
            Text(verbatim: "\(String(localized: "Year in Miles").uppercased()) · No. \(facts.total)/\(String(content.review.year))")
                .yearFont(8.5, .heavy)
                .tracking(2)
                .foregroundColor(YearInk.cream.opacity(0.4))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 12)
                .padding(.bottom, 11)
        }
        .frame(width: 280, height: 454)
        .background(Self.inside)
        .overlay {
            if (layout.live && !reduceMotion) || layout.clock != nil {
                YearSheen(progress: progress(swept) { YearMotion.curve($0, delay: 2.3, duration: 0.9, .easeInOut) }, reach: 250)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(foil))
    }
}
