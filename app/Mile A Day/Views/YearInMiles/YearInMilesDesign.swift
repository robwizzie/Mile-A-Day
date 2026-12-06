import SwiftUI
import UIKit

// Year in Miles: the shared look. Every card is drawn on a 360pt-wide poster
// (640 tall when it is baked for sharing, the screen's own height in the
// story) with FIXED type: the story scales the whole poster to the window, so
// what you watch is exactly what you share.

/// The year's palette: the app's red and walk blue, on its warm near-black,
/// with the orange and gold the flame already burns in.
enum YearInk {
    static let ground = Color(red: 0.078, green: 0.043, blue: 0.055)
    static let groundDeep = Color(red: 0.047, green: 0.027, blue: 0.035)
    static let red = Color(red: 0.925, green: 0.188, blue: 0.278)
    static let redDeep = Color(red: 0.78, green: 0.145, blue: 0.33)
    static let orange = Color(red: 1.0, green: 0.604, blue: 0.18)
    static let gold = Color(red: 0.965, green: 0.769, blue: 0.325)
    static let cream = Color(red: 0.965, green: 0.945, blue: 0.925)
    static let blue = MADTheme.Colors.walkBlue
}

/// Where a card is being drawn: baked (640 tall, lockup at the foot) or live
/// in the story (the window's height, room left for the story's own chrome).
struct YearCardLayout: Equatable {
    var height: CGFloat = 640
    var top: CGFloat = 30
    var bottom: CGFloat = 26
    var live = false
    /// Seconds since the slide came on, for one frame of its share video:
    /// drawn baked (lockup, no chrome) but partway through its entrance
    /// (`YearMotion`). nil everywhere else.
    var clock: Double? = nil

    static let share = YearCardLayout()
}

enum YearFormat {
    private static let grouped: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        return f
    }()

    private static let wire: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static func display(_ template: String) -> DateFormatter {
        let f = DateFormatter()
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.setLocalizedDateFormatFromTemplate(template)
        return f
    }

    private static let monthDay = display("MMMd")
    private static let monthYear = display("MMMy")
    private static let month = display("MMMM")

    static func whole(_ value: Int) -> String {
        grouped.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    /// Miles as a whole number in the display unit, grouped ("1,284").
    static func distance(_ miles: Double) -> String {
        whole(Int(miles.inDisplayUnit.rounded()))
    }

    static func displayUnits(_ miles: Double) -> Int {
        Int(miles.inDisplayUnit.rounded())
    }

    /// The unit word after a distance: "MILES" / "KM".
    static var unitWord: String {
        DistanceUnits.current == .miles ? String(localized: "miles") : DistanceUnits.current.abbreviation
    }

    /// A mile's time, "7:42".
    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    static func day(_ ymd: String) -> String {
        wire.date(from: ymd).map(monthDay.string(from:)) ?? ymd
    }

    static func monthYear(_ ymd: String) -> String {
        wire.date(from: ymd).map(monthYear.string(from:)) ?? ymd
    }

    /// "March" for 3.
    static func monthName(_ month: Int) -> String {
        wire.date(from: String(format: "2001-%02d-15", min(max(month, 1), 12))).map(Self.month.string(from:)) ?? ""
    }

    /// "6 AM" / "18:00", the phone's own way.
    static func hour(_ hour: Int) -> String {
        let f = DateFormatter()
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.setLocalizedDateFormatFromTemplate("j")
        return f.string(from: Date(timeIntervalSince1970: Double(((hour % 24) + 24) % 24) * 3600))
    }

    static func percent(_ share: Double) -> String {
        let p = share * 100
        return p < 1 ? "<1%" : "\(Int(p.rounded()))%"
    }

    /// What a year's distance is LIKE. Real distances, picked by miles
    /// whatever unit is on screen; nil under a marathon (no line is better
    /// than a small one).
    static func comparison(miles: Double) -> String? {
        let table: [(Double, String)] = [
            (2790, String(localized: "That's coast to coast across America.")),
            (2650, String(localized: "That's the whole Pacific Crest Trail.")),
            (2190, String(localized: "That's the entire Appalachian Trail.")),
            (1280, String(localized: "That's New York to Miami. On foot.")),
            (1000, String(localized: "500 miles, and then 500 more.")),
            (770, String(localized: "That's the length of California.")),
            (500, String(localized: "You would walk 500 miles. You did.")),
            (277, String(localized: "That's the length of the Grand Canyon.")),
            (100, String(localized: "That's a hundred-miler, with room to spare.")),
            (52.4, String(localized: "That's two marathons, back to back.")),
            (26.2, String(localized: "That's a full marathon. And then some.")),
        ]
        return table.first(where: { miles >= $0.0 })?.1
    }
}

// MARK: - Type

extension View {
    /// The year's one typeface: SF Rounded, fixed size (the poster scales).
    func yearFont(_ size: CGFloat, _ weight: Font.Weight = .black) -> some View {
        font(.system(size: size, weight: weight, design: .rounded))
    }

    /// Fade and rise in when `shown` flips. No motion when Reduce Motion is on.
    /// With a `clock` (a share-video frame) it stands where that spring would
    /// be at that moment instead of animating.
    func yearRise(_ shown: Bool, delay: Double = 0, from offset: CGFloat = 18, clock: Double? = nil) -> some View {
        modifier(YearRise(shown: shown, delay: delay, offset: offset, clock: clock))
    }
}

private struct YearRise: ViewModifier {
    let shown: Bool
    let delay: Double
    let offset: CGFloat
    var clock: Double? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        if let clock {
            let p = YearMotion.spring(clock, delay: delay, response: 0.6, damping: 0.82)
            content
                .opacity(YearMotion.unit(p))
                .offset(y: offset * (1 - p))
        } else {
            live(content)
        }
    }

    private func live(_ content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : offset)
            .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.82).delay(delay), value: shown)
    }
}

/// Tracked caps over a slide: the year's label style.
struct YearKicker: View {
    let text: String
    var color: Color = YearInk.orange

    var body: some View {
        Text(text.uppercased())
            .yearFont(12.5, .heavy)
            .tracking(2.6)
            .foregroundColor(color)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

/// A whole number that counts up to itself.
struct YearCount: View, Animatable {
    var value: Double
    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        Text(YearFormat.whole(Int(value.rounded())))
            .monospacedDigit()
    }
}

// MARK: - Grounds

/// The year's motif: rays from one point, as on the mockups. A `Shape`, so it
/// bakes in `ImageRenderer` exactly as it draws on screen.
struct YearSunburst: Shape {
    var rays = 20

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = hypot(rect.width, rect.height)
        let step = 2 * Double.pi / Double(rays * 2)
        for i in 0..<rays {
            let start = Double(i * 2) * step
            path.move(to: center)
            path.addArc(center: center, radius: radius,
                        startAngle: .radians(start), endAngle: .radians(start + step), clockwise: false)
            path.closeSubpath()
        }
        return path
    }
}

/// A sunburst that turns slowly in the story and holds still when baked (or
/// under Reduce Motion).
struct YearSunburstField: View {
    var color: Color
    var opacity: Double = 0.16
    var center: UnitPoint = UnitPoint(x: 0.5, y: 0.42)
    var live = false
    /// A share-video frame: how far it has turned, at the story's own speed.
    var clock: Double? = nil

    @State private var turning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let side = max(geo.size.width, geo.size.height) * 2.4
            YearSunburst()
                .fill(color.opacity(opacity))
                .frame(width: side, height: side)
                .rotationEffect(.degrees(clock.map { $0 * 4 } ?? (turning ? 360 : 0)))
                .position(x: geo.size.width * center.x, y: geo.size.height * center.y)
        }
        .onAppear {
            guard live, !reduceMotion else { return }
            DispatchQueue.main.async {
                withAnimation(.linear(duration: 90).repeatForever(autoreverses: false)) { turning = true }
            }
        }
        .allowsHitTesting(false)
    }
}

/// The dark floor with one glow, as every app card stands on.
struct YearDarkGround: View {
    var glow: Color = YearInk.red
    var center: UnitPoint = UnitPoint(x: 0.5, y: 0.3)
    var strength: Double = 0.42

    var body: some View {
        ZStack {
            LinearGradient(colors: [YearInk.ground, YearInk.groundDeep], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [glow.opacity(strength), glow.opacity(strength * 0.2), .clear],
                           center: center, startRadius: 6, endRadius: 380)
        }
    }
}

/// A full field of one colour, deepening toward the foot.
struct YearColorGround: View {
    var top: Color = YearInk.red
    var bottom: Color = YearInk.redDeep

    var body: some View {
        LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
    }
}

/// Ground + content + (when baked) the brand lockup, at the poster's size.
struct YearScaffold<Ground: View, Content: View>: View {
    let layout: YearCardLayout
    var alignment: HorizontalAlignment = .leading
    @ViewBuilder var ground: () -> Ground
    @ViewBuilder var content: () -> Content

    var body: some View {
        ZStack {
            ground()
            VStack(alignment: alignment, spacing: 0) {
                content()
                if !layout.live {
                    ShareLockup()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment == .center ? .center : .leading)
            .padding(.horizontal, 28)
            .padding(.top, layout.top)
            .padding(.bottom, layout.bottom)
        }
        .frame(width: 360, height: layout.height)
    }
}

// MARK: - Pieces

/// A face, ALREADY DOWNLOADED, or initials. Never fetches: it has to bake.
struct YearAvatar: View {
    let image: UIImage?
    let name: String
    var size: CGFloat = 64
    var ring: Color = YearInk.cream

    private var initials: String {
        let trimmed = name.trimmingCharacters(in: CharacterSet(charactersIn: "@ "))
        return String(trimmed.prefix(1)).uppercased()
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                YearInk.redDeep
                Text(initials)
                    .yearFont(size * 0.42)
                    .foregroundColor(YearInk.cream)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(ring, lineWidth: max(2, size * 0.05)))
        .accessibilityHidden(true)
    }
}

/// One number over its label, for the rows of small facts.
struct YearFact: View {
    let value: String
    let label: String
    var tint: Color = YearInk.cream

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .yearFont(28)
                .foregroundColor(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(label.uppercased())
                .yearFont(10.5, .heavy)
                .tracking(1.4)
                .foregroundColor(.white.opacity(0.6))
                .lineLimit(2)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The year, drawn day by day: twelve rows of dots. Lit = the mile (or the
/// steps) happened, gold = a token covered it. `reveal` 0→1 lights them in
/// order, so the year fills in front of you.
struct YearDotCalendar: View, Animatable {
    let days: [Character]
    /// What was done each day (`r` ran, `w` walked, `b` both): a done day is
    /// red, blue or half and half. Empty when the server sent none.
    var kinds: [Character] = []
    let year: Int
    var reveal: Double = 1
    var animatableData: Double {
        get { reveal }
        set { reveal = newValue }
    }

    private static let labels: [String] = {
        let f = DateFormatter()
        return f.veryShortStandaloneMonthSymbols ?? f.veryShortMonthSymbols ?? []
    }()

    private var monthLengths: [Int] {
        let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        return [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    }

    var body: some View {
        let lengths = monthLengths
        let lit = Int((Double(days.count) * reveal).rounded())
        Canvas { context, size in
            let labelWidth: CGFloat = 20
            let cell = (size.width - labelWidth) / 31
            let row = size.height / 12
            let dot = min(cell, row) * 0.78
            var index = 0
            for month in 0..<12 {
                let y = row * (CGFloat(month) + 0.5)
                if month < Self.labels.count {
                    context.draw(
                        Text(Self.labels[month])
                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                            .foregroundColor(.white.opacity(0.5)),
                        at: CGPoint(x: 6, y: y)
                    )
                }
                for day in 0..<lengths[month] {
                    let mark: Character = index < days.count ? days[index] : "."
                    let rect = CGRect(x: labelWidth + cell * CGFloat(day) + (cell - dot) / 2,
                                      y: y - dot / 2, width: dot, height: dot)
                    let color: Color
                    var both = false
                    if index >= lit || mark == "0" || mark == "." {
                        color = .white.opacity(mark == "." ? 0.06 : 0.13)
                    } else if mark == "2" {
                        color = YearInk.gold
                    } else if kinds.isEmpty {
                        color = YearInk.red
                    } else {
                        // A done day with no run in it was walked (steps count).
                        let kind: Character = index < kinds.count ? kinds[index] : "."
                        both = kind == "b"
                        color = kind == "r" || both ? YearInk.red : YearInk.blue
                    }
                    context.fill(Path(ellipseIn: rect), with: .color(color))
                    if both {
                        // Ran and walked: the right half is the walk's.
                        var half = context
                        half.clip(to: Path(CGRect(x: rect.midX, y: rect.minY, width: rect.width / 2, height: rect.height)))
                        half.fill(Path(ellipseIn: rect), with: .color(YearInk.blue))
                    }
                    index += 1
                }
            }
        }
    }
}

/// Where the year happened: one glowing dot per ~110 m the routes crossed,
/// hotter where they crossed more. No map under it and no labels: the shape
/// of the miles, not an address.
struct YearHeatMap: View, Animatable {
    let map: YearInReview.HeatMap
    var reveal: Double = 1
    var animatableData: Double {
        get { reveal }
        set { reveal = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let cells = map.cells
            guard !cells.isEmpty else { return }
            let midLat = (map.minLat + map.maxLat) / 2
            let squeeze = max(0.2, cos(midLat * .pi / 180))
            // Half a cell of margin so a one-street year isn't a line on the edge.
            let spanX = max((map.maxLng - map.minLng) * squeeze, 0.004)
            let spanY = max(map.maxLat - map.minLat, 0.004)
            let scale = min(size.width / spanX, size.height / spanY) * 0.92
            let originX = (size.width - spanX * scale) / 2
            let originY = (size.height - spanY * scale) / 2
            let dot = min(max(0.001 * scale * 1.15, 2.2), 9)
            let count = Int((Double(cells.count) * reveal).rounded())

            func point(_ cell: [Double]) -> CGPoint {
                CGPoint(x: originX + (cell[1] - map.minLng) * squeeze * scale,
                        y: originY + (map.maxLat - cell[0]) * scale)
            }
            // Glow first, so cores sit on top of every halo.
            for cell in cells.prefix(count) {
                let heat = cell[2]
                let r = dot * (1.6 + heat * 2.2)
                let p = point(cell)
                context.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                             with: .color(YearInk.red.opacity(0.10 + heat * 0.16)))
            }
            for cell in cells.prefix(count).reversed() {
                let heat = cell[2]
                let p = point(cell)
                let r = dot * (0.42 + heat * 0.3)
                let color: Color = heat > 0.75 ? YearInk.cream : heat > 0.45 ? YearInk.gold : YearInk.orange
                context.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                             with: .color(color.opacity(0.55 + heat * 0.45)))
            }
        }
    }
}

/// When the year's workouts started: 24 bars round a clock face.
struct YearClockRing: View {
    let hours: [Int]
    let peak: Int
    var grown: Bool = true
    var size: CGFloat = 250

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let top = CGFloat(max(hours.max() ?? 1, 1))
        ZStack {
            Circle()
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1.5)
                .frame(width: size * 0.5, height: size * 0.5)
            ForEach(0..<24, id: \.self) { hour in
                let count = hour < hours.count ? CGFloat(hours[hour]) : 0
                let length = 6 + (grown ? (count / top) * size * 0.2 : 0)
                Capsule()
                    .fill(hour == peak ? YearInk.gold : YearInk.cream.opacity(count > 0 ? 0.85 : 0.2))
                    .frame(width: 6, height: length)
                    .offset(y: -(size * 0.27 + length / 2))
                    .rotationEffect(.degrees(Double(hour) * 15))
                    .animation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.7)
                        .delay(Double(hour) * 0.025), value: grown)
            }
            ForEach([0, 6, 12, 18], id: \.self) { hour in
                Text(YearFormat.hour(hour))
                    .yearFont(10, .heavy)
                    .foregroundColor(.white.opacity(0.5))
                    // Turned back first, so every label reads upright.
                    .rotationEffect(.degrees(-Double(hour) * 15))
                    .offset(y: -(size * 0.27 - 14))
                    .rotationEffect(.degrees(Double(hour) * 15))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A photo in a white frame, tilted.
struct YearPolaroid: View {
    let image: UIImage
    var width: CGFloat = 190
    var caption: String? = nil

    var body: some View {
        VStack(spacing: 0) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: width - 18, height: (width - 18) * 1.12)
                .clipped()
            Text(caption ?? " ")
                .yearFont(11, .heavy)
                .foregroundColor(.black.opacity(0.6))
                .lineLimit(1)
                .frame(height: 30)
        }
        .padding(.top, 9)
        .frame(width: width)
        .background(YearInk.cream)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        // A drawn shadow, not `.shadow`: it has to survive `ImageRenderer`.
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.black.opacity(0.32))
                .offset(x: 3, y: 7)
        )
    }
}
