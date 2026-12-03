import Foundation
import AVFoundation
import AudioToolbox

public struct AudioTrackInfo: Sendable, Hashable, Identifiable {
    public var id: Int { index }
    public var index: Int
    public var codec: String
    public var sampleRate: Double
    public var channels: Int
    public var bitrate: Double
    public var language: String?
    public var isLossless: Bool
    public var formatID: AudioFormatID
    public var summary: String {
        let khz = String(format: "%g", (sampleRate / 100).rounded() / 10)
        var s = "\(codec) · \(khz) kHz · \(channels == 1 ? "mono" : channels == 2 ? "stereo" : "\(channels) ch")"
        if bitrate > 0, !isLossless { s += " · \(Int((bitrate / 1000).rounded())) kbps" }
        if let language, !language.isEmpty, language != "und" { s += " · \(language)" }
        return s
    }
}

public struct MediaInfo: Sendable {
    public var url: URL
    public var duration: Double
    public var hasVideo: Bool
    public var videoSize: CGSize
    public var frameRate: Double
    public var videoCodec: String?
    public var audioTracks: [AudioTrackInfo]
    public var subtitleTrackCount: Int
    public var fileSize: Int64

    public var formatSummary: String {
        var parts: [String] = [url.pathExtension.uppercased()]
        if hasVideo { parts.append("\(Int(videoSize.width))×\(Int(videoSize.height))\(videoCodec.map { " \($0)" } ?? "")") }
        if let a = audioTracks.first { parts.append(a.summary) }
        return parts.joined(separator: " · ")
    }
}

public enum MediaError: LocalizedError {
    case unreadable(String)
    case noAudio
    case noVideo
    case unsupported(String)
    case failed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .unreadable(let s): return "Can't read this file: \(s)"
        case .noAudio: return "The file has no audio track."
        case .noVideo: return "The file has no video track, so it can't be converted to a video format. Pick an audio format."
        case .unsupported(let s): return s
        case .failed(let s): return s
        case .cancelled: return "Cancelled"
        }
    }
}

public enum MediaProbe {
    public static let audioExtensions: Set<String> = ["mp3", "m4a", "m4b", "m4r", "aac", "adts", "flac", "wav", "wave",
        "aif", "aiff", "aifc", "caf", "ac3", "eac3", "ec3", "amr", "3ga", "snd", "au", "mp2", "opus"]
    public static let videoExtensions: Set<String> = ["mp4", "m4v", "mov", "qt", "3gp", "3g2", "mts", "m2ts", "ts", "mpg", "mpeg", "dv"]
    public static var mediaExtensions: Set<String> { audioExtensions.union(videoExtensions) }

    public static func isMedia(_ url: URL) -> Bool { mediaExtensions.contains(url.pathExtension.lowercased()) }

    public static func probe(_ url: URL) async throws -> MediaInfo {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let playable: Bool
        let tracks: [AVAssetTrack]
        let duration: CMTime
        do {
            (playable, tracks, duration) = try await asset.load(.isReadable, .tracks, .duration)
        } catch {
            throw MediaError.unreadable(error.localizedDescription)
        }
        guard playable else { throw MediaError.unreadable("macOS has no decoder for this format") }
        var info = MediaInfo(url: url, duration: duration.seconds.isFinite ? duration.seconds : 0, hasVideo: false,
                             videoSize: .zero, frameRate: 0, videoCodec: nil, audioTracks: [], subtitleTrackCount: 0,
                             fileSize: (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0)
        var audioIndex = 0
        for t in tracks {
            switch t.mediaType {
            case .video:
                guard !info.hasVideo else { continue }
                let (size, transform, fps, fds) = try await t.load(.naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions)
                let r = CGRect(origin: .zero, size: size).applying(transform)
                info.hasVideo = true
                info.videoSize = CGSize(width: abs(r.width), height: abs(r.height))
                info.frameRate = Double(fps)
                if let fd = fds.first { info.videoCodec = fourCCName(CMFormatDescriptionGetMediaSubType(fd)) }
            case .audio:
                let (fds, rate, lang) = try await t.load(.formatDescriptions, .estimatedDataRate, .languageCode)
                guard let fd = fds.first, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee else { continue }
                info.audioTracks.append(AudioTrackInfo(
                    index: audioIndex, codec: codecName(asbd.mFormatID), sampleRate: asbd.mSampleRate,
                    channels: Int(asbd.mChannelsPerFrame), bitrate: Double(rate), language: lang,
                    isLossless: isLossless(asbd.mFormatID), formatID: asbd.mFormatID))
                audioIndex += 1
            case .subtitle, .text, .closedCaption:
                info.subtitleTrackCount += 1
            default:
                break
            }
        }
        if !info.hasVideo && info.audioTracks.isEmpty { throw MediaError.unreadable("no audio or video tracks") }
        return info
    }

    static func isLossless(_ id: AudioFormatID) -> Bool {
        [kAudioFormatLinearPCM, kAudioFormatAppleLossless, kAudioFormatFLAC].contains(id)
    }

    static func codecName(_ id: AudioFormatID) -> String {
        switch id {
        case kAudioFormatMPEGLayer3: return "MP3"
        case kAudioFormatMPEGLayer2: return "MP2"
        case kAudioFormatMPEG4AAC: return "AAC"
        case kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: return "HE-AAC"
        case kAudioFormatAppleLossless: return "ALAC"
        case kAudioFormatFLAC: return "FLAC"
        case kAudioFormatLinearPCM: return "PCM"
        case kAudioFormatAC3: return "AC-3"
        case kAudioFormatEnhancedAC3: return "E-AC-3"
        case kAudioFormatOpus: return "Opus"
        default: return fourCCName(id)
        }
    }

    static func fourCCName(_ v: FourCharCode) -> String {
        switch v {
        case kCMVideoCodecType_H264: return "H.264"
        case kCMVideoCodecType_HEVC: return "HEVC"
        case kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes422HQ, kCMVideoCodecType_AppleProRes422LT: return "ProRes"
        default:
            let bytes = withUnsafeBytes(of: v.bigEndian) { Array($0) }
            return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? "\(v)"
        }
    }

    /// Bit depth of lossless sources (FLAC / ALAC / PCM); 16 when unknown.
    static func sourceBitDepth(url: URL, asbd: AudioStreamBasicDescription) -> Int {
        if asbd.mFormatID == kAudioFormatLinearPCM, asbd.mBitsPerChannel > 0 { return Int(asbd.mBitsPerChannel) }
        switch asbd.mFormatFlags {
        case 1: return 16
        case 2: return 20
        case 3: return 24
        case 4: return 32
        default: break
        }
        var fileID: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &fileID) == noErr, let fileID else { return 16 }
        defer { AudioFileClose(fileID) }
        var depth: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        if AudioFileGetProperty(fileID, kAudioFilePropertySourceBitDepth, &size, &depth) == noErr, depth > 0 {
            return Int(depth)
        }
        return 16
    }
}
