import SwiftUI

// A plan day's segments as numbered steps ("1. 0.5 mi at 5.1 mph"), with a
// run of identical reps folded into one "Repeat 4×" step. Shared by the plan
// home's day card (`RunPlanStepList`) and the live plan card
// (`PlanRunLiveStepList`), so both number and word a day the same way.

/// One numbered step: a single segment, or a repeated block of segments.
struct PlanRunStep: Equatable, Identifiable {
    /// Positions (into the list `PlanRunSteps.group` was given) this step covers.
    let positions: Range<Int>
    /// One rep's segments (a single step: just that segment).
    let pattern: [PlanRunSegment]
    /// Times the pattern runs. 1 = a single step.
    let count: Int
    /// The last rep stops short of the full pattern (no jog after the final rep).
    let lastRepShort: Bool

    var id: Int { positions.lowerBound }
    var isRepeat: Bool { count > 1 }
}

enum PlanRunSteps {
    /// Folds repeating runs of segments (period 1–3, at least two reps) into
    /// one step each. A final partial rep that matches the pattern's start
    /// (work without its trailing recovery) joins the block.
    static func group(_ segments: [PlanRunSegment]) -> [PlanRunStep] {
        var steps: [PlanRunStep] = []
        var i = 0
        while i < segments.count {
            var best: (period: Int, reps: Int, extra: Int)?
            for period in 1...3 where i + period * 2 <= segments.count + 1 {
                let pattern = Array(segments[i..<min(i + period, segments.count)])
                guard pattern.count == period, pattern.contains(where: { $0.isWork }) || period == 1 else { continue }
                var reps = 1
                while i + (reps + 1) * period <= segments.count,
                      zip(pattern, segments[(i + reps * period)..<(i + (reps + 1) * period)]).allSatisfy({ same($0, $1) }) {
                    reps += 1
                }
                // A trailing partial rep: the next few segments match the
                // pattern's first ones (the last interval, no jog after it).
                var extra = 0
                let tail = i + reps * period
                while extra < period - 1, tail + extra < segments.count, same(pattern[extra], segments[tail + extra]) {
                    extra += 1
                }
                let fullReps = reps + (extra > 0 ? 1 : 0)
                guard fullReps >= 2 else { continue }
                // Single segments repeating is only a repeat for reps (a run of
                // identical steady miles stays one long step, never "Repeat 3×").
                if period == 1, !pattern[0].isWork { continue }
                let covered = reps * period + extra
                if best == nil || covered > best!.reps * best!.period + best!.extra {
                    best = (period, reps, extra)
                }
            }
            if let best {
                let covered = best.reps * best.period + best.extra
                steps.append(PlanRunStep(
                    positions: i..<(i + covered),
                    pattern: Array(segments[i..<(i + best.period)]),
                    count: best.reps + (best.extra > 0 ? 1 : 0),
                    lastRepShort: best.extra > 0))
                i += covered
            } else {
                steps.append(PlanRunStep(positions: i..<(i + 1), pattern: [segments[i]], count: 1, lastRepShort: false))
                i += 1
            }
        }
        return steps
    }

    /// Same block for folding: kind, length and target.
    private static func same(_ a: PlanRunSegment, _ b: PlanRunSegment) -> Bool {
        func r(_ v: Double?) -> Int? { v.map { Int(($0 * 1000).rounded()) } }
        return a.kind == b.kind
            && r(a.distanceMiles) == r(b.distanceMiles)
            && r(a.durationSeconds) == r(b.durationSeconds)
            && r(a.quotedPace) == r(b.quotedPace)
            && r(a.speedMph) == r(b.speedMph)
            && r(a.hrHigh) == r(b.hrHigh)
    }

    // MARK: Words

    /// "0.5 mi", "400 m", "2 min", "" for open-ended.
    static func length(_ segment: PlanRunSegment) -> String {
        if segment.isDistanceBased, let mi = segment.distanceMiles {
            if mi < 0.95 {
                if DistanceUnits.current == .miles, mi >= 0.2 {
                    return String(localized: "\(RPV2Format.number(mi)) \(DistanceUnits.current.abbreviation)")
                }
                return String(localized: "\(Int((mi * 1609.344 / 50).rounded() * 50)) m")
            }
            return mi.distanceFormatted
        }
        if segment.isDurationBased, let t = segment.durationSeconds {
            let s = Int(t.rounded())
            if s >= 60, s % 60 == 0 { return String(localized: "\(s / 60) min") }
            return PlanRunFormat.clock(t)
        }
        return ""
    }

    /// The target to run it at: belt speed on a treadmill, else pace (or the
    /// pace band), else "easy".
    static func target(_ segment: PlanRunSegment, treadmill: Bool) -> String {
        if treadmill, let mph = PlanRunLines.speed(of: segment) {
            return PlanRunLines.speedText(mph)
        }
        if let low = segment.paceLow, let high = segment.paceHigh, high > low {
            return "\(PlanRunLines.paceClock(low))–\(PlanRunLines.paceClock(high))\(DistanceUnits.current.paceSuffix)"
        }
        if let pace = segment.quotedPace {
            return "\(PlanRunLines.paceClock(pace))\(DistanceUnits.current.paceSuffix)"
        }
        return segment.isWalk ? String(localized: "walk") : String(localized: "easy")
    }

    /// "Warm up", "Tempo", "Fast", "Jog", "Cool down", "Walk", "Steady".
    static func name(_ segment: PlanRunSegment, dayKind: String?) -> String {
        switch segment.kind {
        case "warmup": return String(localized: "Warm up")
        case "cooldown": return String(localized: "Cool down")
        case "recover": return String(localized: "Jog")
        case "walk": return String(localized: "Walk")
        case "work":
            switch dayKind ?? "" {
            case "tempo": return String(localized: "Tempo")
            case "race": return String(localized: "Race")
            case "calibration": return String(localized: "Test")
            default: return String(localized: "Fast")
            }
        default:
            return segment.quotedPace == nil ? String(localized: "Easy") : String(localized: "Steady")
        }
    }

    /// "HR under 145", "HR 160–172", nil without a band.
    static func heartRate(_ segment: PlanRunSegment) -> String? {
        if let low = segment.hrLow, let high = segment.hrHigh, high > low {
            return String(localized: "HR \(Int(low))–\(Int(high))")
        }
        if let high = segment.hrHigh { return String(localized: "HR under \(Int(high))") }
        return nil
    }

    /// "0.5 mi at 5.1 mph" / "2 min jog, easy".
    static func line(_ segment: PlanRunSegment, treadmill: Bool) -> String {
        let length = Self.length(segment)
        let target = Self.target(segment, treadmill: treadmill)
        if length.isEmpty { return target.capitalized }
        return String(localized: "\(length) at \(target)")
    }

    /// The step's colour, as the live card tints segments.
    static func tint(_ segment: PlanRunSegment) -> Color {
        switch segment.kind {
        case "work": return RPV2Colors.gold
        case "warmup", "cooldown": return RPV2Colors.blue
        default: return RPV2Colors.green
        }
    }
}

// MARK: - The plan home's step list

/// "Steps" on a day card: numbered, repeats grouped ("Repeat 4×" with one
/// rep's parts indented), the target and heart-rate band under each.
struct RunPlanStepList: View {
    let segments: [PlanRunSegment]
    let dayKind: String?
    /// Belt speeds (mph) instead of paces.
    var treadmill = false

    var body: some View {
        let steps = PlanRunSteps.group(segments)
        if !steps.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(String(localized: "Steps"))
                    .madFont(size: 11, weight: .black, design: .rounded, maxScale: 1.3)
                    .tracking(1)
                    .textCase(.uppercase)
                    .foregroundStyle(.white.opacity(0.5))
                ForEach(Array(steps.enumerated()), id: \.element.id) { n, step in
                    row(number: n + 1, step: step)
                }
            }
        }
    }

    private func row(number: Int, step: PlanRunStep) -> some View {
        let lead = step.pattern.first(where: \.isWork) ?? step.pattern[0]
        return HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .madFont(size: 12, weight: .black, design: .rounded, maxScale: 1.15)
                .foregroundStyle(.black)
                .frame(width: 24, height: 24)
                .background(Circle().fill(PlanRunSteps.tint(lead)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if step.isRepeat {
                    Text(String(localized: "Repeat \(step.count)×"))
                        .madFont(size: 15, weight: .black, design: .rounded)
                        .foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(step.pattern.enumerated()), id: \.offset) { _, segment in
                            part(segment)
                        }
                        if step.lastRepShort {
                            Text(String(localized: "No jog after the last one"))
                                .madFont(size: 12, weight: .bold, design: .rounded)
                                .foregroundStyle(.white.opacity(0.5))
                        }
                    }
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(PlanRunSteps.tint(lead).opacity(0.5)).frame(width: 2)
                    }
                } else {
                    Text(PlanRunSteps.line(lead, treadmill: treadmill))
                        .madFont(size: 15, weight: .heavy, design: .rounded)
                        .foregroundStyle(.white)
                        .madBodyLines(2)
                    Text(detail(lead))
                        .madFont(size: 12, weight: .bold, design: .rounded)
                        .foregroundStyle(.white.opacity(0.55))
                        .madBodyLines(2)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func part(_ segment: PlanRunSegment) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(PlanRunSteps.line(segment, treadmill: treadmill))
                .madFont(size: 14, weight: .heavy, design: .rounded)
                .foregroundStyle(.white.opacity(0.9))
                .madBodyLines(2)
            Text(detail(segment))
                .madFont(size: 12, weight: .bold, design: .rounded)
                .foregroundStyle(.white.opacity(0.5))
                .madBodyLines(2)
        }
    }

    /// "Tempo · HR 160–172".
    private func detail(_ segment: PlanRunSegment) -> String {
        [PlanRunSteps.name(segment, dayKind: dayKind), PlanRunSteps.heartRate(segment)]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}
