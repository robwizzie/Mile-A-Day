import SwiftUI
import Combine

/// Year in Miles, played as a story: one idea per slide, a segmented bar on
/// top, tap right for the next and left for the last, hold to pause, swipe
/// down to close. Each slide is the SAME `YearCard` the Share Studio bakes, so
/// the Share pill hands over exactly what is on screen.
///
/// Presented from ONE place (`MainTabView`, via `YearInMilesCenter.pending`).
struct YearInMilesStoryView: View {
    /// nil = last year.
    let year: Int?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private enum Phase: Equatable {
        case loading, unavailable, failed
        case ready(YearShareContent)
    }

    @State private var phase: Phase = .loading
    @State private var slides: [YearSlide] = []
    @State private var index = 0
    /// How far through the current slide, 0…1.
    @State private var progress: Double = 0
    @State private var paused = false
    @State private var pressStart: Date?
    @State private var guess: Int?
    @State private var share: MADStoryContent?
    @State private var shareTemplate: ShareTemplate = .yearSummary
    @State private var confetti = false
    @State private var didRecordOpen = false
    /// The user is playing with this slide: no auto-advance until they move on.
    @State private var interacted = false
    /// Drives the story's own open and close (the cover itself is unanimated).
    @State private var opened = false

    private static let tick = 0.05
    private let clock = Timer.publish(every: YearInMilesStoryView.tick, on: .main, in: .common).autoconnect()

    private static func insets(_ reported: EdgeInsets) -> EdgeInsets {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?.safeAreaInsets ?? .zero
        return EdgeInsets(top: max(reported.top, window.top), leading: max(reported.leading, window.left),
                          bottom: max(reported.bottom, window.bottom), trailing: max(reported.trailing, window.right))
    }

    /// Seconds a slide stays up. The ones that count up or draw get longer.
    private func duration(of slide: YearSlide) -> Double {
        switch slide {
        case .intro: return 6
        case .calendar, .map, .summary, .card: return 11
        case .miles, .medals, .photos, .buddy, .crew, .fastest, .longest, .best, .compete, .comeback: return 9
        default: return 8
        }
    }

    var body: some View {
        GeometryReader { geo in
            // This view ignores the safe area (it scales open from the whole
            // screen), so the reader can report none: the window's own insets
            // are the floor, or the bars sit under the Dynamic Island.
            let insets = Self.insets(geo.safeAreaInsets)
            let own = geo.safeAreaInsets
            let full = CGSize(width: geo.size.width + own.leading + own.trailing,
                              height: geo.size.height + own.top + own.bottom)
            // The poster is 360 wide; a short or wide window (landscape, an
            // unfolded Duo) fits by height instead and gets dark side bars.
            let scale = max(0.1, min(full.width / 360, full.height / 600))
            let layout = YearCardLayout(height: full.height / scale,
                                        top: insets.top / scale + 62,
                                        bottom: insets.bottom / scale + 96,
                                        live: true)
            ZStack {
                YearInk.groundDeep
                switch phase {
                case .ready(let content):
                    player(content, layout: layout, scale: scale, full: full)
                case .loading:
                    status(title: String(localized: "Adding up your year…"), spinner: true)
                case .unavailable:
                    status(title: String(localized: "Your Year in Miles isn't ready yet."),
                           detail: String(localized: "It arrives on January 1, once the year is in the books."))
                case .failed:
                    status(title: String(localized: "Couldn't load your year."),
                           detail: String(localized: "Check your connection and try again."), retry: true)
                }
                // The story's own chrome, inset by hand: this whole stack
                // runs edge to edge, so nothing here gets the safe area for free.
                VStack(spacing: 0) {
                    topChrome
                    Spacer(minLength: 0)
                    bottomChrome
                }
                .padding(.top, insets.top)
                .padding(.bottom, insets.bottom)
                .padding(.leading, insets.leading)
                .padding(.trailing, insets.trailing)
                ConfettiView(isShowing: $confetti, duration: 3.5)
                    .allowsHitTesting(false)
            }
            .frame(width: full.width, height: full.height)
            .ignoresSafeArea()
        }
        .background(YearInk.groundDeep.ignoresSafeArea())
        // Opens out of the screen and closes back into it, instead of the
        // system's slide-up sheet (`YearInMilesCenter.open` presents unanimated).
        .clipShape(RoundedRectangle(cornerRadius: opened ? 0 : 44, style: .continuous))
        .scaleEffect(opened || reduceMotion ? 1 : 0.86)
        .opacity(opened ? 1 : 0)
        .ignoresSafeArea()
        .presentationBackground(.clear)
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .task { await load() }
        .onReceive(clock) { _ in advanceClock() }
        .onAppear {
            CelebrationManager.shared.setObscured("yearInMiles", true)
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 0.86)) {
                opened = true
            }
        }
        .onDisappear {
            CelebrationManager.shared.setObscured("yearInMiles", false)
            markWatchedIfSeen()
        }
        .sheet(item: $share) { content in
            ShareStudioView(content: content, initialTemplate: shareTemplate)
        }
    }

    // MARK: Player

    private func player(_ content: YearShareContent, layout: YearCardLayout, scale: CGFloat, full: CGSize) -> some View {
        let slide = slides.indices.contains(index) ? slides[index] : .summary
        return YearCard(slide: slide, content: content, layout: layout, guess: guess, onGuess: { answer in
            guess = answer
            // Long enough to see which one was right before the number lands.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                if slides.indices.contains(index), slides[index] == .guess { go(to: index + 1) }
            }
        })
        .environment(\.yearInteract, { interacted = true })
        .id(slide)
        .transition(reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 1.05)),
            removal: .opacity
        ))
        .scaleEffect(scale)
        .frame(width: full.width, height: full.height)
        .contentShape(Rectangle())
        // A plain `.gesture`: a slide's own buttons and drags win over it.
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if pressStart == nil { pressStart = Date() }
                }
                .onEnded { value in
                    let held = Date().timeIntervalSince(pressStart ?? Date())
                    pressStart = nil
                    let wasPaused = paused
                    paused = false
                    if value.translation.height > 110, abs(value.translation.width) < 90 {
                        close()
                    } else if value.translation.width < -60 {
                        go(to: index + 1)
                    } else if value.translation.width > 60 {
                        go(to: index - 1)
                    } else if held < 0.3, !wasPaused {
                        go(to: value.location.x < full.width * 0.3 ? index - 1 : index + 1)
                    }
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: Text("Next")) { go(to: index + 1) }
        .accessibilityAction(named: Text("Previous")) { go(to: index - 1) }
    }

    private func go(to target: Int) {
        guard !slides.isEmpty else { return }
        let clamped = min(max(target, 0), slides.count - 1)
        guard clamped != index else {
            if target >= slides.count { progress = 1 }
            return
        }
        MADHaptics.tap()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { index = clamped }
        progress = 0
        interacted = false
        if clamped == slides.count - 1 {
            if let year = shownYear { YearInMilesCenter.shared.markWatched(year) }
            if !reduceMotion {
                MADHaptics.success()
                confetti = true
            }
        }
    }

    private func advanceClock() {
        guard case .ready = phase, slides.indices.contains(index), share == nil else { return }
        if let pressStart, Date().timeIntervalSince(pressStart) > 0.25 { paused = true }
        // VoiceOver reads at its own pace; the guess waits for an answer.
        guard !paused, !interacted, !voiceOver, !slides[index].waitsForUser else { return }
        let step = Self.tick / duration(of: slides[index])
        if progress + step >= 1 {
            if index < slides.count - 1 { go(to: index + 1) } else { progress = 1 }
        } else {
            progress += step
        }
    }

    // MARK: Chrome

    private var shownYear: Int? {
        if case .ready(let content) = phase { return content.review.year }
        return year
    }

    private var topChrome: some View {
        VStack(spacing: 10) {
            if !slides.isEmpty {
                HStack(spacing: 4) {
                    ForEach(slides.indices, id: \.self) { i in
                        GeometryReader { bar in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.28))
                                Capsule().fill(Color.white)
                                    .frame(width: bar.size.width * (i < index ? 1 : i == index ? progress : 0))
                            }
                        }
                        .frame(height: 3)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel(Text("Slide \(index + 1) of \(slides.count)"))
            }
            HStack(spacing: 8) {
                MADLogoMark(size: 22, shadow: false)
                Text(verbatim: shownYear.map { String(localized: "Year in Miles") + " · \($0)" }
                     ?? String(localized: "Year in Miles"))
                    .madFont(size: 13, weight: .heavy, design: .rounded, maxScale: 1.3)
                    .foregroundColor(.white.opacity(0.9))
                    .lineLimit(1)
                if paused {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 11, weight: .black))
                        .foregroundColor(.white.opacity(0.7))
                        .accessibilityLabel(Text("Paused"))
                }
                Spacer(minLength: 8)
                Button { close() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .heavy))
                        .foregroundColor(.white)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.black.opacity(0.28)))
                        .frame(width: 44, height: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                        .accessibilityLabel(Text("Close"))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }

    @ViewBuilder
    private var bottomChrome: some View {
        if case .ready(let content) = phase, slides.indices.contains(index),
           let template = slides[index].shareTemplate {
            Button {
                MADHaptics.action()
                // The last slide shares the look of the card that is showing.
                shareTemplate = slides[index] == .card ? (YearCardStyle.saved.slide.shareTemplate ?? template) : template
                share = MADStoryContent(year: content)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 14, weight: .heavy))
                        .accessibilityHidden(true)
                    Text(slides[index] == .card ? "Share your year" : "Share this")
                        .madFont(size: 15, weight: .heavy, design: .rounded, maxScale: 1.3)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .foregroundColor(YearInk.ground)
                .padding(.horizontal, 22)
                .frame(minHeight: 46)
                .background(Capsule().fill(Color.white))
            }
            .buttonStyle(.plain)
            .padding(.bottom, 14)
            .transition(.opacity)
        }
    }

    private func status(title: String, detail: String? = nil, spinner: Bool = false, retry: Bool = false) -> some View {
        ZStack {
            YearDarkGround(glow: YearInk.red, center: UnitPoint(x: 0.5, y: 0.42), strength: 0.45)
            YearSunburstField(color: YearInk.red, opacity: 0.16, center: UnitPoint(x: 0.5, y: 0.42), live: spinner)
            VStack(spacing: 12) {
                if spinner {
                    ProgressView().tint(.white)
                }
                Text(title)
                    .madFont(size: 22, weight: .black, design: .rounded, maxScale: 1.4)
                    .foregroundColor(YearInk.cream)
                    .multilineTextAlignment(.center)
                if let detail {
                    Text(detail)
                        .madFont(size: 15, weight: .semibold, design: .rounded, maxScale: 1.4)
                        .foregroundColor(.white.opacity(0.65))
                        .multilineTextAlignment(.center)
                }
                if retry {
                    Button {
                        Task { await load() }
                    } label: {
                        Text("Try again")
                            .madFont(size: 15, weight: .heavy, design: .rounded, maxScale: 1.3)
                            .foregroundColor(YearInk.ground)
                            .padding(.horizontal, 22)
                            .frame(minHeight: 44)
                            .background(Capsule().fill(Color.white))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 8)
                }
            }
            .padding(.horizontal, 36)
        }
    }

    /// Fold the story back into the screen, then drop the cover without the
    /// system's slide-down.
    private func close() {
        withAnimation(.easeIn(duration: 0.22)) { opened = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0.05 : 0.22)) {
            var quiet = Transaction()
            quiet.disablesAnimations = true
            withTransaction(quiet) { YearInMilesCenter.shared.pending = nil }
        }
    }

    // MARK: Data

    private func load() async {
        phase = .loading
        switch await YearInMilesService.load(year: year) {
        case .success(let review):
            let content = await YearShareContent.load(review)
            slides = YearSlide.slides(for: content)
            index = 0
            progress = 0
            phase = .ready(content)
            if !didRecordOpen {
                didRecordOpen = true
                TelemetryService.record(ShareTelemetry.yearInMilesOpened)
            }
        case .failure(.unavailable):
            phase = .unavailable
        case .failure(.failed):
            phase = .failed
        }
    }

    /// Closed partway still counts once most of it was seen.
    private func markWatchedIfSeen() {
        guard let year = shownYear, !slides.isEmpty, index >= slides.count / 2 else { return }
        YearInMilesCenter.shared.markWatched(year)
    }
}
