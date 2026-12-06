import SwiftUI

/// A slide's entrance as a function of TIME, for the share video.
///
/// The story animates implicitly (`.animation(_, value: shown)`), which
/// `ImageRenderer` cannot see: it bakes a view's final state. A slide that can
/// be shared as a video therefore also draws from `YearCardLayout.clock`
/// (seconds since it came on): each moving property is a progress 0 → 1 read
/// from here with the SAME spring or curve and delay the story uses, so the
/// video is the story's entrance, frame for frame, with no animation running.
enum YearMotion {
    /// Where a spring toward 1 stands `time` seconds in. Overshoots past 1
    /// exactly as the story's spring does.
    static func spring(_ time: Double, delay: Double = 0, response: Double, damping: Double) -> Double {
        let local = time - delay
        guard local > 0 else { return 0 }
        return Spring(response: response, dampingRatio: damping).value(target: 1.0, initialVelocity: 0, time: local)
    }

    /// A timed curve, 0 before its delay and 1 after its duration.
    static func curve(_ time: Double, delay: Double = 0, duration: Double, _ curve: UnitCurve = .easeOut) -> Double {
        guard duration > 0 else { return time >= delay ? 1 : 0 }
        return curve.value(at: min(1, max(0, (time - delay) / duration)))
    }

    /// An opacity from a progress that may overshoot.
    static func unit(_ progress: Double) -> Double { min(1, max(0, progress)) }
}

extension YearSlide {
    /// What this slide's share video is: nil when it has none (it is shared
    /// as a still). Only slides whose entrance draws from
    /// `YearCardLayout.clock` may return one.
    var video: YearSlideVideo? {
        switch self {
        case .card, .cardMedal, .cardTrading: return YearSlideVideo(lead: 0.3, duration: 5)
        default: return nil
        }
    }
}

struct YearSlideVideo: Equatable {
    /// Seconds of the entrance skipped, so the first frame (the one Photos
    /// and Instagram show as the cover) already has something in it.
    var lead: Double
    /// Seconds of video.
    var duration: Double

    /// The slide's clock `seconds` into the video.
    func clock(at seconds: Double) -> Double { lead + seconds }
}
