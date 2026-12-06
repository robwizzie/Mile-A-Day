import SwiftUI
import AVFoundation
import CoreVideo

/// Bakes a share card that moves into a short H.264 MP4, one frame at a time.
///
/// Offline and exact: every frame is the SAME view `ImageRenderer` bakes for a
/// still, drawn at a time the caller names (`frame(seconds)`), so the video is
/// frame-perfect at any phone's speed and nothing is ever captured off the
/// screen (no story chrome, no dropped frames). The card must therefore draw
/// from an explicit clock, never from implicit animations: `ImageRenderer`
/// sees only a view's final state (`YearCardLayout.clock`, `YearMotion`).
@MainActor
enum ShareVideoExporter {
    enum Failure: Error { case setup, frame, encode }

    /// - Parameters:
    ///   - pointSize: the card's design size (360×640 for a story).
    ///   - scale: pixels per point (3 → 1080×1920).
    ///   - frame: the card at `seconds` into the video (0 ..< duration).
    ///   - progress: 0…1 as frames are written.
    static func export<Card: View>(to url: URL,
                                   duration: Double,
                                   fps: Int = 30,
                                   pointSize: CGSize,
                                   scale: CGFloat = 3,
                                   progress: @escaping (Double) -> Void = { _ in },
                                   frame: (Double) -> Card) async throws {
        // H.264 wants even dimensions.
        let width = Int((pointSize.width * scale).rounded()) / 2 * 2
        let height = Int((pointSize.height * scale).rounded()) / 2 * 2
        let frames = max(1, Int((duration * Double(fps)).rounded()))

        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                // Flat colour and hard type: generous, so no edge goes soft.
                AVVideoAverageBitRateKey: 10_000_000,
                AVVideoMaxKeyFrameIntervalKey: fps,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ])
        guard writer.canAdd(input) else { throw Failure.setup }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Failure.setup }
        writer.startSession(atSourceTime: .zero)

        func sized(_ seconds: Double) -> some View {
            frame(seconds).frame(width: pointSize.width, height: pointSize.height)
        }
        let renderer = ImageRenderer(content: sized(0))
        renderer.scale = scale
        renderer.isOpaque = true
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        do {
            for index in 0..<frames {
                try Task.checkCancellation()
                renderer.content = sized(Double(index) / Double(fps))
                guard let image = renderer.cgImage, let pool = adaptor.pixelBufferPool else { throw Failure.frame }

                var made: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
                guard let buffer = made else { throw Failure.frame }
                CVPixelBufferLockBaseAddress(buffer, [])
                let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer),
                                        width: width, height: height, bitsPerComponent: 8,
                                        bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                            | CGBitmapInfo.byteOrder32Little.rawValue)
                context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                CVPixelBufferUnlockBaseAddress(buffer, [])
                guard context != nil else { throw Failure.frame }

                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { throw writer.error ?? Failure.encode }
                    try await Task.sleep(nanoseconds: 4_000_000)
                }
                guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps)))
                else { throw writer.error ?? Failure.encode }
                progress(Double(index + 1) / Double(frames))
                // Let the screen draw (the progress bar) between frames.
                await Task.yield()
            }
        } catch {
            input.markAsFinished()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }

        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(fps)))
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: url)
            throw writer.error ?? Failure.encode
        }
    }
}
