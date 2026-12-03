import Foundation

/// Crop rectangle in source pixels, measured from the top-left corner.
public struct CropRect: Codable, Hashable, Sendable {
    public var left: Double, top: Double, width: Double, height: Double
    public init(left: Double, top: Double, width: Double, height: Double) {
        self.left = left; self.top = top; self.width = width; self.height = height
    }
}

public enum WatermarkPosition: String, Codable, CaseIterable, Sendable, Identifiable {
    case topLeft, topRight, bottomLeft, bottomRight, center
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .topLeft: return "Top left"
        case .topRight: return "Top right"
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        case .center: return "Center"
        }
    }
}

public struct Watermark: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case text, image }
    public var kind: Kind = .text
    public var text: String = ""
    public var fontName: String = "Helvetica-Bold"
    /// Font size as a fraction of the output height.
    public var relativeSize: Double = 0.05
    /// RGBA, 0...1.
    public var color: [Double] = [1, 1, 1, 1]
    public var imagePath: String?
    /// Image width as a fraction of the output width.
    public var imageScale: Double = 0.2
    public var position: WatermarkPosition = .bottomRight
    public var opacity: Double = 0.8
    public init() {}
}

/// Per-file editing applied during conversion (trim, crop, rotate, effects, watermark, tracks).
public struct EditOptions: Codable, Hashable, Sendable {
    public var trimStart: Double?
    public var trimEnd: Double?
    public var crop: CropRect?
    /// Overrides the profile's zoom mode (how the picture fits a different output aspect ratio).
    public var zoomMode: ZoomMode?
    /// Clockwise degrees: 0, 90, 180 or 270.
    public var rotation: Int = 0
    public var flipHorizontal = false
    public var flipVertical = false
    /// -1...1, 0 is unchanged.
    public var brightness: Double = 0
    /// 0...2, 1 is unchanged.
    public var contrast: Double = 1
    /// 0...2, 1 is unchanged.
    public var saturation: Double = 1
    /// Degrees, -180...180.
    public var hue: Double = 0
    /// Linear gain, 0...2 (0–200 %).
    public var volume: Double = 1
    public var deinterlace = false
    public var watermark: Watermark?
    /// Index into the source's audio tracks; nil uses the first.
    public var audioTrack: Int?
    /// Copy subtitle / text tracks into MP4, MOV and M4V output.
    public var keepSubtitles = true

    public init() {}

    public var hasVideoEdits: Bool {
        crop != nil || rotation % 360 != 0 || flipHorizontal || flipVertical || brightness != 0 || contrast != 1
            || saturation != 1 || hue != 0 || deinterlace || (watermark.map { !$0.isEmpty } ?? false)
    }
    public var hasTrim: Bool { trimStart != nil || trimEnd != nil }
}

extension Watermark {
    public var isEmpty: Bool {
        switch kind {
        case .text: return text.trimmingCharacters(in: .whitespaces).isEmpty
        case .image: return imagePath == nil
        }
    }
}
