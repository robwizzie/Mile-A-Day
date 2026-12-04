import SwiftUI

// MARK: - Flamey pose kit
//
// One call gives a screen a posed Flamey in the runner's OWN look:
//
//     FlameyPosedFigure(look: FlameyFacts.ownLook(mood: .done), pose: .cheer, mood: .done, size: 160)
//
// A pose is a handful of numbers over the dressed stack the hero already
// draws (`FlameyDressedBody`): an arm pose or hand targets (through
// `FlameArmHold`, so mitts and held props keep working), a lean about his
// feet, a turn about his vertical axis, where his eyes look, a hop and a
// squash. Every one is a transform of the WHOLE dressed stack (outfit, shoes,
// hat and all move together), so any outfit works and nothing here edits the
// shared figure files the widgets and Watch copy.
//
// Motion is a loop of beats (`FlameyPose.beats`) drawn from the clock
// (`sample(at:)`), off under Reduce Motion and on `animated: false`
// surfaces. A change of pose blends from what was on screen (`shown`).

struct FlameyPose: Equatable {
    /// The arm pose; `leftHand`/`rightHand` override a side.
    var arms: FlameArmPose = .rest
    /// Where a hand goes, in body units (x from his centre-line, y from his
    /// base, negative is UP), as `FlameArmHold` reads it. nil = `arms`.
    var leftHand: CGPoint? = nil
    var rightHand: CGPoint? = nil
    /// Degrees, about his feet: positive leans to the viewer's right.
    var lean: Double = 0
    /// The angle he is seen from, in degrees about his vertical axis:
    /// positive faces the viewer's right, 0 is head-on, ±45 is the most the
    /// art turns (a three-quarter view). A REAL turn, not a tilted card:
    /// face, shades, hat, chest and arms each move by their own depth.
    var turn: Double = 0
    /// Where his eyes look, as a fraction of `size` (±0.03 is a glance).
    var gaze: CGSize = .zero
    /// How high he is off the floor, as a fraction of `size`.
    var hop: CGFloat = 0
    /// Height at his feet (1 = none; < 1 squats, > 1 stretches). Width
    /// takes the opposite so his volume reads the same.
    var squash: CGFloat = 1
    /// Where each foot is, away from where it stands, in body units (x to
    /// the viewer's right, negative y is UP). His shoes go with it.
    var leftFoot: CGSize = .zero
    var rightFoot: CGSize = .zero
    /// Something big is worn on his hands (set by `fitted(to:)`): a motion
    /// that swings his arms keeps them clear of his feet and face.
    var mitts = false
    var motion: FlameyPoseMotion = .still
}

enum FlameyPoseMotion: Equatable {
    case still
    /// A small breathing bob.
    case bob
    /// Up and down on the spot: squash, spring up, land.
    case hop
    /// Running in place: a real stride. Feet land in front and kick up
    /// behind, the opposite arm swings with each, he rises between steps.
    case jog
    /// Jumping jacks: arms overhead as his feet jump apart, then back.
    case jacks
    /// The raised hand waves.
    case wave
    /// A slow side to side lean.
    case sway
}

extension FlameyPose {
    static let rest = FlameyPose(motion: .bob)
    /// Hello: the right hand up and waving, a little lean and turn into it.
    /// (A hand target, not `.highFive`: the arm layer keeps a reaction
    /// pose's right arm fixed, and the wave has to move it.)
    static let wave = FlameyPose(rightHand: CGPoint(x: 0.42, y: -0.56), lean: -4, turn: 14, gaze: CGSize(width: 0.018, height: -0.004), motion: .wave)
    /// Pointing to the viewer's right (at options, a chart, a button).
    static let pointRight = FlameyPose(rightHand: CGPoint(x: 0.56, y: -0.33), lean: 4, turn: 30,
                                       gaze: CGSize(width: 0.032, height: -0.006), motion: .bob)
    /// Pointing to the viewer's left.
    static let pointLeft = FlameyPose(leftHand: CGPoint(x: -0.56, y: -0.33), lean: -4, turn: -30,
                                      gaze: CGSize(width: -0.032, height: -0.006), motion: .bob)
    /// Both arms up.
    static let cheer = FlameyPose(arms: .cheer, hop: 0.03, motion: .hop)
    /// The champ's salute: long arms over his head, a big hop.
    static let champ = FlameyPose(arms: .champ, hop: 0.05, squash: 1.04, motion: .hop)
    /// Thinking: a hand at his mouth, eyes up and to the side.
    static let think = FlameyPose(arms: .feed, lean: 3, turn: -26, gaze: CGSize(width: -0.026, height: -0.026), motion: .sway)
    /// Nervous: hands on cheeks, a little squashed.
    static let nervous = FlameyPose(arms: .cheeks, squash: 0.96, motion: .bob)
    /// Tired: arms tucked, slumped and leaning.
    static let tired = FlameyPose(arms: .tucked, lean: -7, gaze: CGSize(width: 0, height: 0.016), squash: 0.94)
    /// Running in place, turned into the run.
    static let run = FlameyPose(lean: 7, turn: 38, gaze: CGSize(width: 0.03, height: 0), motion: .jog)
    /// Jumping jacks, facing you.
    static let jacks = FlameyPose(leftHand: CGPoint(x: -0.40, y: -0.10), rightHand: CGPoint(x: 0.40, y: -0.10),
                                  motion: .jacks)
    /// Leaning in from the viewer's right edge (put him half off a card).
    static let peek = FlameyPose(leftHand: CGPoint(x: -0.42, y: -0.42), lean: -14, turn: -34,
                                 gaze: CGSize(width: -0.032, height: 0.004), motion: .sway)
    /// Arms out, presenting something: "here it is".
    static let present = FlameyPose(leftHand: CGPoint(x: -0.5, y: -0.24), rightHand: CGPoint(x: 0.5, y: -0.24),
                                    gaze: CGSize(width: 0, height: -0.006), motion: .bob)
    /// A jump with both arms up.
    static let jump = FlameyPose(arms: .cheer, hop: 0.12, squash: 1.06, motion: .hop)
    /// Standing three-quarter to the viewer's right / left, arms at rest.
    static let threeQuarterRight = FlameyPose(turn: 32, gaze: CGSize(width: 0.016, height: 0), motion: .bob)
    static let threeQuarterLeft = FlameyPose(turn: -32, gaze: CGSize(width: -0.016, height: 0), motion: .bob)
    /// Looking back over his shoulder at the viewer while turned away.
    static let glance = FlameyPose(lean: 3, turn: 42, gaze: CGSize(width: -0.03, height: 0), motion: .sway)

    /// Every named pose, for the Pose Lab.
    static let all: [(String, FlameyPose)] = [
        ("rest", .rest), ("wave", .wave), ("pointRight", .pointRight), ("pointLeft", .pointLeft),
        ("cheer", .cheer), ("champ", .champ), ("jump", .jump), ("present", .present),
        ("think", .think), ("nervous", .nervous), ("tired", .tired), ("run", .run), ("jacks", .jacks), ("peek", .peek),
        ("threeQuarterRight", .threeQuarterRight), ("threeQuarterLeft", .threeQuarterLeft), ("glance", .glance),
    ]

    /// This pose on one beat of its motion (beat false = the rest frame).
    func frame(beat: Bool) -> FlameyPose {
        guard beat else { return self }
        var p = self
        switch motion {
        case .still:
            break
        case .bob:
            p.hop += 0.012
            p.squash *= 1.015
        case .hop:
            p.hop += 0.07
            p.squash *= 1.05
        case .sway:
            p.lean += lean >= 0 ? 5 : -5
        case .wave:
            // The raised hand swings out and back (overriding the pose's
            // right arm with a target a little wider than the high five).
            p.rightHand = CGPoint(x: 0.58, y: -0.44)
            p.lean -= 2
        case .jog:
            p = strideFrames[0]
        case .jacks:
            p = jackFrames[1]
        }
        return p
    }

    /// One step of a pose's motion: the frame to move to, how long the move
    /// takes, and whether it lands with a little spring.
    struct Beat: Equatable {
        var pose: FlameyPose
        var duration: Double
        var springy = false
    }

    /// The motion as a loop of beats. A wave is a short burst (up, out, in,
    /// out, in) and then he just breathes for a while: waving without a
    /// pause read as a twitch.
    var beats: [Beat] {
        switch motion {
        case .still:
            return [Beat(pose: self, duration: 0)]
        case .wave:
            var out = self, inn = self, breath = self
            out.rightHand = CGPoint(x: 0.60, y: -0.44)
            out.lean = lean - 3
            inn.rightHand = CGPoint(x: 0.34, y: -0.60)
            inn.lean = lean + 1.5
            breath.hop += 0.012
            breath.squash *= 1.015
            return [Beat(pose: self, duration: 0.45, springy: true),
                    Beat(pose: out, duration: 0.24, springy: true), Beat(pose: inn, duration: 0.24, springy: true),
                    Beat(pose: out, duration: 0.24, springy: true), Beat(pose: inn, duration: 0.24, springy: true),
                    Beat(pose: self, duration: 0.4, springy: true),
                    Beat(pose: breath, duration: 1.1), Beat(pose: self, duration: 1.1),
                    Beat(pose: breath, duration: 1.1), Beat(pose: self, duration: 1.1)]
        case .hop:
            // Key frames of `jump(at:)`, which is what is drawn.
            return [Beat(pose: jump(at: Self.jumpDip), duration: Self.jumpDip),
                    Beat(pose: jump(at: Self.jumpDip + Self.jumpAir / 2), duration: Self.jumpAir / 2),
                    Beat(pose: jump(at: Self.jumpDip + Self.jumpAir), duration: Self.jumpAir / 2),
                    Beat(pose: jump(at: Self.jumpDuration), duration: Self.jumpDuration - Self.jumpDip - Self.jumpAir)]
        case .jog:
            let f = strideFrames
            let d = Self.strideDuration / 4
            return [Beat(pose: f[0], duration: d), Beat(pose: f[1], duration: d),
                    Beat(pose: f[2], duration: d), Beat(pose: f[3], duration: d)]
        case .jacks:
            let f = jackFrames
            return [Beat(pose: f[0], duration: 0.15), Beat(pose: f[1], duration: 0.17), Beat(pose: f[1], duration: 0.08),
                    Beat(pose: f[0], duration: 0.15), Beat(pose: self, duration: 0.17), Beat(pose: self, duration: 0.08)]
        case .bob, .sway:
            return [Beat(pose: self, duration: beatDuration), Beat(pose: frame(beat: true), duration: beatDuration)]
        }
    }

    // A jump: dip, leave the floor, come down, absorb it, breathe.
    static let jumpDip: Double = 0.24
    static let jumpAir: Double = 0.52
    static let jumpLand: Double = 0.12
    static let jumpRecover: Double = 0.26
    static let jumpRest: Double = 0.5
    static var jumpDuration: Double { jumpDip + jumpAir + jumpLand + jumpRecover + jumpRest }

    /// A jump, `time` seconds in. He starts and ends ON THE FLOOR: the
    /// pose's own `hop` is how high this jump goes, not a height he hangs
    /// at (looped around a raised pose he squatted in mid-air). His arms
    /// drive it: down into the dip, thrown up as he leaves the floor. The
    /// champ's salute swings them all the way from his sides.
    func jump(at time: Double) -> FlameyPose {
        var t = time.truncatingRemainder(dividingBy: Self.jumpDuration)
        if t < 0 { t += Self.jumpDuration }
        let height = hop + 0.07
        let swing: CGFloat = arms == .champ ? 0.85 : 0.3
        var p = self
        p.hop = 0
        // 0 = hands where the pose has them, 1 = swung down for the dip.
        var down: CGFloat = 0
        var squat: CGFloat = 0      // 1 = fully dipped
        var stretch: CGFloat = 0    // 1 = fully stretched in the air
        if t < Self.jumpDip {
            let x = Self.ease(CGFloat(t / Self.jumpDip))
            down = x; squat = x
        } else if t < Self.jumpDip + Self.jumpAir {
            let x = CGFloat((t - Self.jumpDip) / Self.jumpAir)
            p.hop = height * 4 * x * (1 - x)
            let launch = Self.ease(min(1, x / 0.3))
            down = 1 - launch
            squat = 1 - launch
            stretch = launch * (1 - Self.ease(max(0, (x - 0.6) / 0.4)))
        } else if t < Self.jumpDip + Self.jumpAir + Self.jumpLand {
            squat = 0.6 * Self.ease(CGFloat((t - Self.jumpDip - Self.jumpAir) / Self.jumpLand))
        } else if t < Self.jumpDuration - Self.jumpRest {
            squat = 0.6 * (1 - Self.ease(CGFloat((t - Self.jumpDip - Self.jumpAir - Self.jumpLand) / Self.jumpRecover)))
        } else {
            // A breath on the floor before the next one.
            let x = CGFloat((t - (Self.jumpDuration - Self.jumpRest)) / Self.jumpRest)
            stretch = 0.25 * sin(.pi * x)
        }
        p.squash = squash * (1 - 0.075 * squat + 0.05 * stretch)
        for side: CGFloat in [-1, 1] {
            let at = hand(side)
            let low = CGPoint(x: side * 0.39, y: -0.11)
            let hand = CGPoint(x: at.x + (low.x - at.x) * swing * down, y: at.y + (low.y - at.y) * swing * down - 0.03 * stretch)
            if side < 0 { p.leftHand = hand } else { p.rightHand = hand }
        }
        return p
    }

    /// How long one full running stride (both feet) takes.
    static let strideDuration: Double = 0.62

    /// Running in place, `phase` radians into the stride. Everything is a
    /// sine of the one phase, so nothing stops and starts: beats eased one
    /// at a time paused at every key frame and read as a twitch.
    ///
    /// Each foot rides the floor backward, then lifts and swings forward
    /// (kicking up behind as it leaves the ground); the two are half a
    /// stride apart. Each arm is a pendulum from its own shoulder, forward
    /// with the opposite foot, so no hand crosses his face. He rises twice a
    /// stride, between foot strikes. "Forward" is the way he faces.
    func stride(at phase: Double) -> FlameyPose {
        var p = self
        let way: CGFloat = turn < 0 ? -1 : 1
        let t = CGFloat(max(-1, min(1, turn / 45)))
        let c = CGFloat(cos(phase)), s = CGFloat(sin(phase))
        func foot(_ c: CGFloat, _ s: CGFloat) -> CGSize {
            let lift = pow(max(0, -s), 0.8)
            return CGSize(width: way * (0.105 * c - 0.025 * lift), height: -0.10 * lift)
        }
        func hand(_ side: CGFloat, swing: CGFloat) -> CGPoint {
            // Gloves and pom-poms ride a short arm on a short swing, low at
            // his sides: on a full arm they reached his shoes, and held up
            // they covered his face.
            let centre: CGFloat = mitts ? 10 : 6, reach: CGFloat = mitts ? 16 : 40
            let length = FlameBuddyArms.armLength * (mitts ? 0.58 : 1.02)
            let a = (centre + reach * swing) * .pi / 180
            return CGPoint(x: FlameBuddyArms.shoulderX(side, turn: t) + way * sin(a) * length,
                           y: FlameBuddyArms.shoulderY + cos(a) * length)
        }
        // near = the side away from where he faces.
        let near = foot(c, s), far = foot(-c, -s)
        if way > 0 {
            p.leftFoot = near; p.rightFoot = far
            p.leftHand = hand(-1, swing: -c); p.rightHand = hand(1, swing: c)
        } else {
            p.rightFoot = near; p.leftFoot = far
            p.rightHand = hand(1, swing: -c); p.leftHand = hand(-1, swing: c)
        }
        let rise = CGFloat(1 - cos(2 * phase)) / 2
        p.hop = hop + 0.026 * rise
        p.squash = squash * (0.985 + 0.03 * rise)
        p.lean = lean + 1.2 * Double(s)
        return p
    }

    private var strideFrames: [FlameyPose] { (0..<4).map { stride(at: Double($0) * .pi / 2) } }

    /// A jumping jack: [in the air on the way, landed wide with arms up].
    private var jackFrames: [FlameyPose] {
        var air = self, wide = self
        air.leftHand = CGPoint(x: -0.54, y: -0.34); air.rightHand = CGPoint(x: 0.54, y: -0.34)
        air.leftFoot = CGSize(width: -0.035, height: -0.03); air.rightFoot = CGSize(width: 0.035, height: -0.03)
        air.hop = hop + 0.045
        air.squash = squash * 1.03
        wide.leftHand = CGPoint(x: -0.36, y: -0.62); wide.rightHand = CGPoint(x: 0.36, y: -0.62)
        wide.leftFoot = CGSize(width: -0.07, height: 0); wide.rightFoot = CGSize(width: 0.07, height: 0)
        return [air, wide]
    }

    // MARK: Motion by the clock
    //
    // The arms, face and turn are drawn in Canvases, which SwiftUI cannot
    // interpolate: a `PhaseAnimator` over poses moved the lean and the hop
    // smoothly while the hands jumped, and it kept its old phase list when
    // the pose changed. So the figure is drawn from the clock instead: every
    // frame asks for the pose at that instant, and a change of pose is a
    // short blend from whatever was on screen.

    /// This pose for what `look` has on his hands. Gloves and pom-poms are
    /// far bigger than a bare hand: a hand-to-face pose holds them beside his
    /// face, not on it. Done to the pose itself (before any blending), so a
    /// change of pose carries the glove from where it really was.
    func fitted(to look: FlameyLook) -> FlameyPose {
        guard look.armHold(reach: 0.9)?.mitt != nil else { return self }
        var p = self
        p.mitts = true
        switch arms {
        case .feed:
            p.arms = .rest
            if p.rightHand == nil { p.rightHand = CGPoint(x: 0.40, y: -0.37) }
        case .cheeks:
            for side: CGFloat in [-1, 1] where (side < 0 ? p.leftHand : p.rightHand) == nil {
                var at = FlameBuddyArms.hand(for: arms, side: side)
                at.x += side * 0.24
                if side < 0 { p.leftHand = at } else { p.rightHand = at }
            }
        default:
            break
        }
        return p
    }

    /// Where a hand is, whether the pose names it or its arm pose does.
    func hand(_ side: CGFloat) -> CGPoint {
        (side < 0 ? leftHand : rightHand) ?? FlameBuddyArms.hand(for: arms, side: side)
    }

    /// `a` moving to `b`; t may run a little past 1 (a spring's overshoot).
    static func blend(_ a: FlameyPose, _ b: FlameyPose, _ t: CGFloat) -> FlameyPose {
        if t == 0 || a == b { return a }
        if t == 1 { return b }
        func mix(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * t }
        var p = b
        for side: CGFloat in [-1, 1] {
            let named = side < 0 ? (a.leftHand, b.leftHand) : (a.rightHand, b.rightHand)
            guard a.arms != b.arms || named.0 != named.1 else { continue }
            let x = a.hand(side), y = b.hand(side)
            let at = CGPoint(x: mix(x.x, y.x), y: mix(x.y, y.y))
            if side < 0 { p.leftHand = at } else { p.rightHand = at }
        }
        // Between two arm poses both hands are targets; an arm pose that
        // pins a hand (`.feed`) must not hold it while it travels.
        if a.arms != b.arms { p.arms = .rest }
        p.lean = Double(mix(CGFloat(a.lean), CGFloat(b.lean)))
        p.turn = Double(mix(CGFloat(a.turn), CGFloat(b.turn)))
        p.gaze = CGSize(width: mix(a.gaze.width, b.gaze.width), height: mix(a.gaze.height, b.gaze.height))
        p.hop = mix(a.hop, b.hop)
        p.squash = mix(a.squash, b.squash)
        p.leftFoot = CGSize(width: mix(a.leftFoot.width, b.leftFoot.width), height: mix(a.leftFoot.height, b.leftFoot.height))
        p.rightFoot = CGSize(width: mix(a.rightFoot.width, b.rightFoot.width), height: mix(a.rightFoot.height, b.rightFoot.height))
        return p
    }

    static func ease(_ x: CGFloat) -> CGFloat {
        let c = max(0, min(1, x))
        return c * c * (3 - 2 * c)
    }

    /// Eases in, goes a little past (about 6%) and settles: a soft landing.
    /// It starts from rest, so the first frame of a move is never a jump.
    static func spring(_ x: CGFloat) -> CGFloat {
        let c = max(0, min(1, x))
        return ease(c) + 0.45 * sin(.pi * c) * c * c * c * c
    }

    /// This pose `time` seconds into its motion loop.
    func sample(at time: Double) -> FlameyPose {
        let beats = self.beats
        let total = beats.reduce(0) { $0 + $1.duration }
        guard motion != .still, total > 0 else { return self }
        if motion == .jog { return stride(at: time / Self.strideDuration * 2 * .pi) }
        if motion == .hop { return jump(at: time) }
        var t = time.truncatingRemainder(dividingBy: total)
        if t < 0 { t += total }
        var last = beats[beats.count - 1].pose
        for beat in beats {
            if t < beat.duration {
                let x = CGFloat(t / beat.duration)
                return .blend(last, beat.pose, beat.springy ? Self.spring(x) : Self.ease(x))
            }
            t -= beat.duration
            last = beat.pose
        }
        return last
    }

    /// How long a change of pose takes.
    static let changeDuration: Double = 0.42

    /// What is on screen: `pose`, `time` into its loop, still arriving from
    /// `from` if the pose changed `sinceChange` seconds ago.
    static func shown(_ pose: FlameyPose, time: Double, from: FlameyPose?, sinceChange: Double) -> FlameyPose {
        let live = pose.sample(at: time)
        guard let from, sinceChange < changeDuration else { return live }
        return blend(from, live, spring(CGFloat(sinceChange / changeDuration)))
    }

    /// How long one beat takes.
    var beatDuration: Double {
        switch motion {
        case .still: return 0
        case .bob: return 1.1
        case .hop: return 0.32
        case .sway: return 1.4
        case .wave: return 0.28
        case .jog: return 0.16
        case .jacks: return 0.16
        }
    }
}

/// A posed Flamey in `look`. The figure, outfit and arms are the dressed
/// stack every surface draws; the pose moves all of it together.
struct FlameyPosedFigure: View {
    let look: FlameyLook
    var pose: FlameyPose
    /// The mood's props (sparkles, sweat drop, confetti) and closed eyes.
    /// The look should already be resolved with the mood's props (shades,
    /// party hat), as `FlameyFacts.ownLook(mood:)` does.
    var mood: FlameMoodKind? = nil
    let size: CGFloat
    var health: FlameHealth = .healthy
    /// false = always the rest frame (share cards, renders, widgets).
    var animated: Bool = true
    /// How far the surface lets his outfit spread sideways (`FlameyArt`): the
    /// default is the hero's tight fit, which tucks a trail in beside him so
    /// nothing spills over a card edge. 0.9 gives a share card's full spread.
    var reach: CGFloat = 0.62

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// When the current pose's loop began.
    @State private var started = Date()
    /// What was on screen when the pose last changed (nil once he has
    /// arrived), and when that was.
    @State private var from: FlameyPose?
    @State private var changed = Date.distantPast

    private func shown(_ pose: FlameyPose, at date: Date) -> FlameyPose {
        FlameyPose.shown(pose.fitted(to: look), time: date.timeIntervalSince(started), from: from,
                         sinceChange: date.timeIntervalSince(changed))
    }

    var body: some View {
        Group {
            if animated, !reduceMotion {
                // A still pose that has arrived needs no frames.
                TimelineView(.animation(paused: pose.motion == .still && from == nil)) { context in
                    posed(shown(pose, at: context.date))
                }
                .onChange(of: pose) { old, _ in
                    // Leave from wherever he is right now, mid-motion or
                    // mid-change, and start the new pose's loop at its top.
                    let now = Date()
                    from = shown(old, at: now)
                    changed = now
                    started = now
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: UInt64((FlameyPose.changeDuration + 0.05) * 1_000_000_000))
                        if changed == now { from = nil }
                    }
                }
            } else {
                posed(pose)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityHidden(true)
    }

    private func posed(_ pose: FlameyPose) -> some View {
        let p = pose.fitted(to: look)
        let asleep = mood?.eyesShut() ?? false
        let t = CGFloat(max(-1, min(1, p.turn / 45)))
        var figure = FlameyDressedBody.figure(look: look, health: health, size: size, scale: 1, asleep: asleep)
        figure.gaze = p.gaze
        figure.turn = t
        figure.leftFoot = p.leftFoot
        figure.rightFoot = p.rightFoot
        return ZStack {
            // Head-on with both feet planted is the stack every surface
            // draws; a turn or a moved foot needs the layers apart.
            if t == 0, p.leftFoot == .zero, p.rightFoot == .zero {
                FlameyDressedBody(look: look, arms: p.arms, hold: hold(for: p), reach: reach, figure: figure)
            } else {
                turned(p, t: t, figure: figure)
            }
            if let mood {
                FlameMoodProps(kind: mood, eyesShut: asleep, size: size, scale: 1, still: !animated,
                               drawsWornProps: false, lift: look.bodyLift, peak: !animated)
            }
        }
        .scaleEffect(look.detail == .compact ? 1 / (1 + look.standLift) : 1, anchor: .bottom)
        .scaleEffect(x: 2 - p.squash, y: p.squash, anchor: .bottom)
        .rotationEffect(.degrees(p.lean), anchor: .bottom)
        .offset(y: -p.hop * size)
    }

    /// The dressed stack seen from an angle. Same layers as
    /// `FlameyDressedBody`, split by depth: what is on the FRONT of him (face,
    /// shades, hat, chest) slides the way he faces, each by how far forward
    /// it sits; his far arm goes behind his body and the near one in front,
    /// both shoulders coming in; what trails behind him slides the other way.
    @ViewBuilder
    private func turned(_ p: FlameyPose, t: CGFloat, figure: FlameBuddyFigure) -> some View {
        let scale = figure.effectiveBodyScale
        let u = size * scale
        let face = FlameBuddyFigure.turnFaceShift * size * t
        let hold = hold(for: p)
        let far: CGFloat = t > 0 ? 1 : -1
        // Nearly head-on both arms are in front of him, as on every other
        // surface: an arm that went behind his body whenever a foot moved
        // (a jumping jack) flickered front to back.
        let tucked = abs(t) >= 0.3
        ZStack {
            behind(look.trimmed(removing: [.back]), scale: scale)
                .offset(x: -t * 0.035 * u)
            wings(t: t, u: u, scale: scale)
            if look.showsArms {
                if tucked { FlameBuddyArms(figure: figure, pose: p.arms, hold: hold, only: far) }
            }
            figure
            // On his body, low: shoes, a costume, shorts. They stay put.
            // A colour's own topper (December's tree star, October's stem) is
            // drawn only while he wears no hat or costume. That rule reads the
            // WHOLE look, so the colour joins this group only when it holds:
            // drawn from a look without his hat, the star came back and poked
            // out of the hat.
            front(keeping: FlameyArt.monthCrown(of: look) != nil ? [.waist, .color, .aura] : [.waist, .aura])
            shoes(p, t: t, u: u)
            // A whole-body costume is his whole outline: slid sideways it
            // showed a second silhouette beside him, so it stays on his body.
            front(keeping: [.costume])
            // Chest pieces wrap around him: only their front moves.
            front(keeping: [.chest])
                .offset(x: face * 0.45)
            front(keeping: [.eyes])
                .scaleEffect(x: 1 - 0.10 * abs(t))
                .offset(x: face)
            // A hat sits on his tip, which is on the axis he turns about:
            // it stays seated there and only swings a touch with his face.
            // Facing the other way a hat with a side to it (a cap's brim, the
            // Santa hat's droop) faces that way too.
            front(keeping: [.head])
                .scaleEffect(x: t < -0.2 ? -1 : 1)
                .offset(x: face * 0.16)
            front(keeping: [.held, .companion])
            if look.showsArms {
                FlameBuddyArms(figure: figure, pose: p.arms, hold: hold, only: tucked ? -far : nil)
            }
        }
        .frame(width: size, height: size)
    }

    /// Everything on one side of his middle, however far past his own frame
    /// the art reaches (wings and banners stand well outside it).
    private func half(_ side: CGFloat, soft: Bool = false) -> some View {
        // A soft edge for shoes: a hard one cut their glow in a straight
        // line, a dark seam under his feet once they moved apart.
        let edge = soft ? 0.006 : 0
        return Rectangle()
            .fill(LinearGradient(stops: [.init(color: .clear, location: 0.5 - edge), .init(color: .black, location: 0.5 + edge)],
                                 startPoint: side > 0 ? .leading : .trailing, endPoint: side > 0 ? .trailing : .leading))
            .frame(width: size * 6, height: size * 6)
    }

    private func behind(_ part: FlameyLook, scale: CGFloat) -> some View {
        FlameyOutfitLayer(look: part, size: size, scale: scale, side: .behind, still: true, reach: reach)
            .offset(y: -(look.bodyLift - part.bodyLift) * size)
    }

    /// What is on his back (wings, a cape, a banner) from an angle. It is
    /// fixed to the middle of his back, which swings away from the way he
    /// faces: the half on that side opens toward you and the other half
    /// tucks in behind his body.
    @ViewBuilder
    private func wings(t: CGFloat, u: CGFloat, scale: CGFloat) -> some View {
        let back = behind(look.trimmed(removing: FlameySlot.allCases.filter { $0 != .back }), scale: scale)
        let a = abs(t)
        if look[.back]?.rawValue == "victory_banner" {
            // One flag on one pole, not a pair: it never folds. It stands on
            // the far side of his back, so it changes side when he faces right.
            back.scaleEffect(x: t > 0.45 ? -1 : 1)
                .offset(x: -t * 0.04 * u)
        } else {
            ZStack {
                // Viewer's left half, then right half, each about his spine.
                back.mask { half(-1) }
                    .scaleEffect(x: t > 0 ? 1 + 0.10 * a : 1 - 0.34 * a, anchor: .center)
                back.mask { half(1) }
                    .scaleEffect(x: t > 0 ? 1 - 0.34 * a : 1 + 0.10 * a, anchor: .center)
            }
            .offset(x: -t * 0.06 * u)
        }
    }

    /// His shoes from an angle. The art is one picture of a pair, toes out;
    /// turned far enough, both shoes are the one that already points the way
    /// he faces, each on its own foot (the feet come together, the far one
    /// a touch higher, exactly as `FlameBuddyFigure` draws his legs).
    @ViewBuilder
    private func shoes(_ p: FlameyPose, t: CGFloat, u: CGFloat) -> some View {
        let pair = front(keeping: [.feet])
        let spread = FlameBuddyFigure.legSpread * u
        let k = FlameBuddyFigure.turnedLegSpread(t)
        let l = p.leftFoot, r = p.rightFoot
        if abs(t) < 0.45 {
            if l == .zero, r == .zero {
                pair
            } else {
                // Each shoe goes with its foot.
                pair.mask { half(-1, soft: true) }.offset(x: l.width * u, y: l.height * u)
                pair.mask { half(1, soft: true) }.offset(x: r.width * u, y: r.height * u)
            }
        } else if look[.feet] == .wingedSandals {
            // The wings stand out from each ankle: two copies of one sandal
            // pile them up between his feet. The pair just comes together.
            pair.mask { half(-1) }.offset(x: spread * (1 - k) + l.width * u, y: l.height * u)
            pair.mask { half(1) }.offset(x: -spread * (1 - k) + r.width * u, y: r.height * u)
        } else {
            let facing: CGFloat = t > 0 ? 1 : -1
            let one = pair.mask { half(facing) }
            // The far foot (smaller, a touch higher), then the near one over it.
            let far = facing > 0 ? r : l, near = facing > 0 ? l : r
            one.scaleEffect(0.93, anchor: .bottom)
                .offset(x: -facing * spread * (1 - k) + far.width * u,
                        y: -FlameBuddyFigure.turnedFootRise(t, side: facing) * u + far.height * u)
            one.offset(x: -facing * spread * (1 + k) + near.width * u, y: near.height * u)
        }
    }

    /// The front outfit layer with only `slots` on. Shoes set how high he
    /// stands, so a layer drawn without them is lifted back to where the full
    /// look puts it.
    private func front(keeping slots: Set<FlameySlot>) -> some View {
        let part = look.trimmed(removing: FlameySlot.allCases.filter { !slots.contains($0) })
        return FlameyOutfitLayer(look: part, size: size, scale: 1, side: .front, still: true, reach: reach,
                                 companionPose: pose.arms)
            .offset(y: -(look.bodyLift - part.bodyLift) * size)
    }

    /// The pose's hand targets merged into the look's own hold. A held prop
    /// keeps its hand (the flag stays in his grip); a mitt rides every pose.
    private func hold(for p: FlameyPose) -> FlameArmHold? {
        let own = look.armHold(reach: 0.9)
        var h = own ?? FlameArmHold()
        if h.left == nil, let l = p.leftHand { h.left = l }
        if h.right == nil, let r = p.rightHand { h.right = r }
        return h == FlameArmHold() ? own : h
    }
}
