import Foundation

/// Output container (file type) the converter can write natively on macOS.
public enum Container: String, Codable, CaseIterable, Sendable, Identifiable {
    case m4a, m4b, m4r, aac, flac, wav, aiff, caf
    case mp4, mov, m4v

    public var id: String { rawValue }
    public var fileExtension: String { rawValue }
    public var isVideo: Bool { [.mp4, .mov, .m4v].contains(self) }
    /// Containers written with AVAssetWriter (the rest use ExtAudioFile).
    public var usesAssetWriter: Bool { ![.aac, .flac].contains(self) }
    /// Containers that carry iTunes-style tags and artwork.
    public var supportsITunesMetadata: Bool { [.m4a, .m4b, .m4r, .mp4, .mov, .m4v].contains(self) }

    public var displayName: String {
        switch self {
        case .m4a: return "M4A"
        case .m4b: return "M4B (audiobook)"
        case .m4r: return "M4R (ringtone)"
        case .aac: return "AAC (ADTS)"
        case .flac: return "FLAC"
        case .wav: return "WAV"
        case .aiff: return "AIFF"
        case .caf: return "CAF"
        case .mp4: return "MP4"
        case .mov: return "MOV"
        case .m4v: return "M4V"
        }
    }

    public var allowedAudioCodecs: [AudioCodec] {
        switch self {
        case .m4a, .m4b, .m4r: return [.matchSource, .aac, .heAAC, .alac]
        case .aac: return [.aac, .heAAC]
        case .flac: return [.flac]
        case .wav, .aiff: return [.pcm]
        case .caf: return [.aac, .alac, .pcm, .opus]
        case .mp4, .m4v: return [.aac, .heAAC]
        case .mov: return [.aac, .alac, .pcm]
        }
    }

    public var allowedVideoCodecs: [VideoCodec] {
        switch self {
        case .mov: return VideoCodec.allCases
        case .mp4, .m4v: return [.h264, .hevc]
        default: return []
        }
    }
}

public enum AudioCodec: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Lossless source -> Apple Lossless, lossy source -> AAC (or untouched copy when already AAC/ALAC).
    case matchSource
    case aac, heAAC, alac, flac, pcm, opus
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .matchSource: return "Match source (lossless → ALAC, lossy → AAC)"
        case .aac: return "AAC"
        case .heAAC: return "HE-AAC"
        case .alac: return "Apple Lossless (ALAC)"
        case .flac: return "FLAC"
        case .pcm: return "PCM (uncompressed)"
        case .opus: return "Opus"
        }
    }
    public var isLossless: Bool { [.alac, .flac, .pcm].contains(self) }
    public var usesBitrate: Bool { [.aac, .heAAC, .opus, .matchSource].contains(self) }
    public var usesBitDepth: Bool { [.alac, .flac, .pcm].contains(self) }
}

public enum VideoCodec: String, Codable, CaseIterable, Sendable, Identifiable {
    case h264, hevc, prores422, prores4444
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .h264: return "H.264"
        case .hevc: return "HEVC (H.265)"
        case .prores422: return "Apple ProRes 422"
        case .prores4444: return "Apple ProRes 4444"
        }
    }
    public var usesBitrate: Bool { self == .h264 || self == .hevc }
}

/// How a picture is fitted when the output aspect ratio differs from the source.
public enum ZoomMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case letterbox, medium, panScan, full
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .letterbox: return "Letterbox"
        case .medium: return "Medium"
        case .panScan: return "Pan & Scan"
        case .full: return "Full (stretch)"
        }
    }
}

public struct AudioSettings: Codable, Hashable, Sendable {
    public var codec: AudioCodec
    /// Bits per second; nil picks a sensible value from the source.
    public var bitrate: Int?
    /// Hz; nil keeps the source rate (clamped to what the codec allows).
    public var sampleRate: Double?
    /// 1 or 2; nil keeps the source layout (mixed down to stereo above 2 channels).
    public var channels: Int?
    /// 16, 24 or 32; nil keeps the source depth.
    public var bitDepth: Int?

    public init(codec: AudioCodec, bitrate: Int? = nil, sampleRate: Double? = nil, channels: Int? = nil, bitDepth: Int? = nil) {
        self.codec = codec; self.bitrate = bitrate; self.sampleRate = sampleRate
        self.channels = channels; self.bitDepth = bitDepth
    }
}

public struct VideoSettings: Codable, Hashable, Sendable {
    public var codec: VideoCodec
    public var bitrate: Int?
    public var frameRate: Double?
    public var width: Int?
    public var height: Int?
    /// Display aspect ratio such as 16/9; nil keeps the source.
    public var aspectRatio: Double?
    public var zoomMode: ZoomMode

    public init(codec: VideoCodec, bitrate: Int? = nil, frameRate: Double? = nil, width: Int? = nil,
                height: Int? = nil, aspectRatio: Double? = nil, zoomMode: ZoomMode = .letterbox) {
        self.codec = codec; self.bitrate = bitrate; self.frameRate = frameRate
        self.width = width; self.height = height; self.aspectRatio = aspectRatio; self.zoomMode = zoomMode
    }
}

public struct Profile: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var category: String
    public var container: Container
    public var audio: AudioSettings
    public var video: VideoSettings?
    public var isUserDefined: Bool

    public init(id: String, name: String, category: String, container: Container,
                audio: AudioSettings, video: VideoSettings? = nil, isUserDefined: Bool = false) {
        self.id = id; self.name = name; self.category = category; self.container = container
        self.audio = audio; self.video = video; self.isUserDefined = isUserDefined
    }

    public var isVideo: Bool { container.isVideo }

    public static let builtIn: [Profile] = [
        // Audio (lossy)
        Profile(id: "m4a", name: "M4A – Match source (recommended)", category: "Audio", container: .m4a,
                audio: AudioSettings(codec: .matchSource)),
        Profile(id: "m4a-aac-256", name: "M4A – AAC 256 kbps", category: "Audio", container: .m4a,
                audio: AudioSettings(codec: .aac, bitrate: 256_000)),
        Profile(id: "m4a-aac-320", name: "M4A – AAC 320 kbps", category: "Audio", container: .m4a,
                audio: AudioSettings(codec: .aac, bitrate: 320_000)),
        Profile(id: "m4a-aac-128", name: "M4A – AAC 128 kbps", category: "Audio", container: .m4a,
                audio: AudioSettings(codec: .aac, bitrate: 128_000)),
        Profile(id: "m4a-heaac", name: "M4A – HE-AAC 64 kbps", category: "Audio", container: .m4a,
                audio: AudioSettings(codec: .heAAC, bitrate: 64_000)),
        Profile(id: "aac-adts", name: "AAC (.aac) – 256 kbps", category: "Audio", container: .aac,
                audio: AudioSettings(codec: .aac, bitrate: 256_000)),
        Profile(id: "m4b", name: "M4B Audiobook – AAC 96 kbps", category: "Audio", container: .m4b,
                audio: AudioSettings(codec: .aac, bitrate: 96_000)),
        Profile(id: "m4r", name: "M4R iPhone Ringtone", category: "Audio", container: .m4r,
                audio: AudioSettings(codec: .aac, bitrate: 256_000)),
        Profile(id: "caf-opus", name: "CAF – Opus 128 kbps", category: "Audio", container: .caf,
                audio: AudioSettings(codec: .opus, bitrate: 128_000, sampleRate: 48_000)),
        // Audio (lossless)
        Profile(id: "m4a-alac", name: "M4A – Apple Lossless (ALAC)", category: "Lossless Audio", container: .m4a,
                audio: AudioSettings(codec: .alac)),
        Profile(id: "flac", name: "FLAC", category: "Lossless Audio", container: .flac,
                audio: AudioSettings(codec: .flac)),
        Profile(id: "wav", name: "WAV – 16-bit", category: "Lossless Audio", container: .wav,
                audio: AudioSettings(codec: .pcm, bitDepth: 16)),
        Profile(id: "wav-24", name: "WAV – 24-bit", category: "Lossless Audio", container: .wav,
                audio: AudioSettings(codec: .pcm, bitDepth: 24)),
        Profile(id: "aiff", name: "AIFF – 16-bit", category: "Lossless Audio", container: .aiff,
                audio: AudioSettings(codec: .pcm, bitDepth: 16)),
        Profile(id: "caf-alac", name: "CAF – Apple Lossless", category: "Lossless Audio", container: .caf,
                audio: AudioSettings(codec: .alac)),
        // Video
        Profile(id: "mp4-h264-source", name: "MP4 – H.264 (same resolution)", category: "Video", container: .mp4,
                audio: AudioSettings(codec: .aac, bitrate: 192_000),
                video: VideoSettings(codec: .h264)),
        Profile(id: "mp4-h264-1080", name: "MP4 – H.264 1080p", category: "Video", container: .mp4,
                audio: AudioSettings(codec: .aac, bitrate: 192_000),
                video: VideoSettings(codec: .h264, width: 1920, height: 1080)),
        Profile(id: "mp4-h264-720", name: "MP4 – H.264 720p", category: "Video", container: .mp4,
                audio: AudioSettings(codec: .aac, bitrate: 160_000),
                video: VideoSettings(codec: .h264, width: 1280, height: 720)),
        Profile(id: "mp4-h264-480", name: "MP4 – H.264 480p", category: "Video", container: .mp4,
                audio: AudioSettings(codec: .aac, bitrate: 128_000),
                video: VideoSettings(codec: .h264, width: 854, height: 480)),
        Profile(id: "mp4-hevc-source", name: "MP4 – HEVC (same resolution)", category: "Video", container: .mp4,
                audio: AudioSettings(codec: .aac, bitrate: 192_000),
                video: VideoSettings(codec: .hevc)),
        Profile(id: "mp4-hevc-4k", name: "MP4 – HEVC 4K", category: "Video", container: .mp4,
                audio: AudioSettings(codec: .aac, bitrate: 256_000),
                video: VideoSettings(codec: .hevc, width: 3840, height: 2160)),
        Profile(id: "mov-h264", name: "MOV – H.264", category: "Video", container: .mov,
                audio: AudioSettings(codec: .aac, bitrate: 192_000),
                video: VideoSettings(codec: .h264)),
        Profile(id: "mov-prores", name: "MOV – ProRes 422 (editing)", category: "Video", container: .mov,
                audio: AudioSettings(codec: .pcm, bitDepth: 16),
                video: VideoSettings(codec: .prores422)),
        Profile(id: "m4v-h264", name: "M4V – H.264 (iPhone / iPad / Apple TV)", category: "Video", container: .m4v,
                audio: AudioSettings(codec: .aac, bitrate: 160_000),
                video: VideoSettings(codec: .h264, width: 1920, height: 1080)),
    ]
}

/// Stores user-defined profiles as JSON in Application Support.
public final class ProfileStore: @unchecked Sendable {
    public static let shared = ProfileStore()
    private let url: URL

    public init(url: URL? = nil) {
        if let url { self.url = url; return }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Media Converter", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.url = dir.appendingPathComponent("profiles.json")
    }

    public func load() -> [Profile] {
        guard let data = try? Data(contentsOf: url),
              let profiles = try? JSONDecoder().decode([Profile].self, from: data) else { return [] }
        return profiles
    }

    public func save(_ profiles: [Profile]) {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(profiles.filter(\.isUserDefined)) { try? data.write(to: url, options: .atomic) }
    }

    public func all() -> [Profile] { Profile.builtIn + load() }

    public func profile(id: String) -> Profile? { all().first { $0.id == id } }
}
