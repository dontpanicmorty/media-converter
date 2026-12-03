import Foundation
import AVFoundation
import CoreImage

/// Renders single frames for thumbnails and the editor's before/after preview.
public enum PreviewRenderer {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// The untouched source frame at `seconds` (orientation applied).
    public static func sourceFrame(url: URL, at seconds: Double, maxSize: CGFloat = 1280) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxSize, height: maxSize)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        return try? await gen.image(at: CMTime(seconds: max(0, seconds), preferredTimescale: 600)).image
    }

    /// The frame at `seconds` as it will look after conversion with these edits and this profile.
    public static func outputFrame(url: URL, at seconds: Double, edits: EditOptions, profile: Profile,
                                   sourceSize: CGSize) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        guard let frame = try? await gen.image(at: CMTime(seconds: max(0, seconds), preferredTimescale: 600)).image else { return nil }
        let video = profile.video ?? VideoSettings(codec: .h264)
        let size = FrameProcessor.outputSize(source: sourceSize, edits: edits, video: video)
        let processor = FrameProcessor(edits: edits, renderSize: size, zoomMode: edits.zoomMode ?? video.zoomMode)
        let out = processor.process(CIImage(cgImage: frame))
        return context.createCGImage(out, from: CGRect(origin: .zero, size: size))
    }
}
